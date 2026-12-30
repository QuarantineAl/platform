# shellcheck shell=bash
# lib/panel.sh — this server's side of the web panel (`quarantine panel`).
# Needs lib/common.sh and lib/status.sh sourced first.
#
# The panel is a web page that shows an organization's servers. On each
# server the panel-agent container asks `quarantine panel api` for the status
# and posts it to the panels this server has joined. The agent can do only
# what the API below offers, and the API obeys the access level stored here.
#
#   panel_install              one-time setup, as root: group, folder, socket.
#   panel_access [view|manage] prints or sets what panels may do here.
#   panel_api                  one request from stdin, one reply on stdout.
#
# State lives in $PANEL_DIR (0750, group quarantine-panel; files 0640), not
# in git and not in backups: `access` (view or manage) and panels.json (the
# joined panels with this server's token for each).

# The panel-agent container joins this group by number.
PANEL_GID=64710

_panel_root() {
  [[ "$(id -u)" == 0 ]] || die "panel $1 must run as root (try: sudo quarantine panel $1)"
}

_panel_installed() {
  [[ -d "$PANEL_DIR" ]] || die "the panel is not set up on this server; run once, as root: quarantine panel install"
}

# _panel_write <name> <text> — a file in $PANEL_DIR: temp file, then rename.
# Closed to others from the start, since panels.json holds tokens.
_panel_write() {
  local tmp
  tmp="$(mktemp "${PANEL_DIR}/.${1}.XXXXXX")" || die "could not write to ${PANEL_DIR}"
  if ! { printf '%s\n' "$2" > "$tmp" && chgrp quarantine-panel "$tmp" && chmod 640 "$tmp" && mv "$tmp" "${PANEL_DIR}/${1}"; }; then
    rm -f "$tmp"
    die "could not write ${PANEL_DIR}/${1}"
  fi
}

panel_install() {
  local units="${QUARANTINE_HOST_ROOT:-}/etc/systemd/system" src="${QUARANTINE_CORE}/infra/panel/systemd" unit gid changed=0
  _panel_root install
  [[ -d "$src" ]] || die "no systemd units in ${src}"

  if gid="$(getent group quarantine-panel | cut -d: -f3)" && [[ -n "$gid" ]]; then
    [[ "$gid" == "$PANEL_GID" ]] \
      || die "group quarantine-panel has GID ${gid}, but the panel needs ${PANEL_GID} (panel-agent joins it by number); fix it with: groupmod -g ${PANEL_GID} quarantine-panel"
  else
    groupadd -g "$PANEL_GID" quarantine-panel \
      || die "could not add group quarantine-panel with GID ${PANEL_GID} (is that GID taken?)"
  fi

  { ( umask 077; mkdir -p "$PANEL_DIR" ) && chgrp quarantine-panel "$PANEL_DIR" && chmod 750 "$PANEL_DIR"; } \
    || die "could not create ${PANEL_DIR}"

  log "installing the systemd units"
  mkdir -p "$units" || die "could not create ${units}"
  cmp -s "${src}/quarantine-panel-api.socket" "${units}/quarantine-panel-api.socket" || changed=1
  for unit in quarantine-panel-api.socket quarantine-panel-api@.service; do
    install -m 0644 "${src}/${unit}" "${units}/${unit}" || die "could not install ${unit}"
  done
  systemctl daemon-reload || die "systemctl daemon-reload failed"
  # A running socket keeps its old settings until it is restarted.
  if (( changed )) && systemctl is-active --quiet quarantine-panel-api.socket; then
    systemctl restart quarantine-panel-api.socket || die "could not restart quarantine-panel-api.socket"
  fi
  systemctl enable --now quarantine-panel-api.socket || die "could not start quarantine-panel-api.socket"
  log "ready; panels may $(panel_level) this server"
  log "next: quarantine panel join https://panel.<domain>"
}

# panel_level — "manage" only when the file says exactly that.
panel_level() {
  if [[ -f "${PANEL_DIR}/access" && "$(cat "${PANEL_DIR}/access" 2>/dev/null)" == manage ]]; then
    echo manage
  else
    echo view
  fi
}

panel_access() {
  if [[ $# -eq 0 ]]; then
    panel_level
    return
  fi
  case "$1" in
    view|manage) ;;
    *) die "usage: quarantine panel access [view|manage]" ;;
  esac
  _panel_root access
  _panel_installed
  _panel_write access "$1"
  log "panels may now ${1} this server"
}

# --- the local API: panel api -----------------------------------------------
# Runs as root behind quarantine-panel-api.socket, one process per connection.
# Reads one line of JSON (at most 65536 bytes), writes one line:
#
#   {"op":"status"} -> {"ok":true,"status":<as `quarantine status --json`>}
#   failure         -> {"ok":false,"code":"bad_request|unknown_op|internal","error":"<message>"}
#
# Details of an internal failure go to the journal, not to the panel.

PANEL_API_MAX=65536

_panel_api_error() {
  CODE="$1" MSG="$2" yq -n -o json -I0 '{"ok": false, "code": strenv(CODE), "error": strenv(MSG)}'
}

_panel_api_handle() {
  local req="$1" op status
  # Exactly one JSON object, with no key given twice.
  if [[ -z "$req" ]] || ! printf '%s' "$req" | yq ea -p json -e \
      '[.] | ((length == 1) and (.[0] | type == "!!map") and ((.[0] | keys | length) == (.[0] | keys | unique | length)))' \
      >/dev/null 2>&1; then
    _panel_api_error bad_request "the request must be one JSON object"
    return
  fi
  op="$(printf '%s' "$req" | yq -p json -e '.op | select(type == "!!str")' 2>/dev/null)" \
    || { _panel_api_error bad_request "op must be a string"; return; }
  case "$op" in
    status)
      if status="$(status_json)" && [[ -n "$status" ]]; then
        printf '{"ok":true,"status":%s}' "$status"
      else
        _panel_api_error internal "could not read the status"
      fi
      ;;
    *) _panel_api_error unknown_op "this server does not know that operation" ;;
  esac
}

# panel_api — anything but the reply goes to stderr (the journal).
panel_api() {
  # C locale: lengths and read -n count bytes, not characters.
  local LC_ALL=C line="" reply
  exec 3>&1 1>&2
  # Up to the first newline, at most one byte past the limit, for 10 s.
  IFS= read -r -t 10 -n $((PANEL_API_MAX + 1)) line || true
  if (( ${#line} > PANEL_API_MAX )); then
    reply="$(_panel_api_error bad_request "the request is longer than ${PANEL_API_MAX} bytes")"
  else
    reply="$(_panel_api_handle "$line")"
  fi
  [[ -n "$reply" ]] || reply='{"ok":false,"code":"internal","error":"no reply"}'
  printf '%s\n' "$reply" >&3
}
