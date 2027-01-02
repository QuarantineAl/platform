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
#   panel_access [view|people|manage]  prints or sets what panels may do here.
#   panel_join <url> <code>    joins the panel at <url>. 4: the code is no good.
#   panel_leave <url>          stops posting to it.
#   panel_list                 the joined panels, one address per line.
#   panel_api                  one request from stdin, one reply on stdout.
#
# State lives in $PANEL_DIR (0750, group quarantine-panel; files 0640), not
# in git and not in backups: `access` (view, people or manage), panels.json (the
# joined panels with this server's token for each) and ops/ (the changes of the
# last day, for root only).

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
  log "ready; what panels may do here: $(panel_level)"
  log "next: quarantine panel join https://panel.<domain>"
}

# panel_level — "people" or "manage" only when the file says exactly that.
# Dies when the folder is closed to this user: "view" would be a guess.
panel_level() {
  local level=""
  [[ ! -d "$PANEL_DIR" || -x "$PANEL_DIR" ]] || die "cannot read ${PANEL_DIR}; run this as root"
  [[ ! -f "${PANEL_DIR}/access" ]] || level="$(cat "${PANEL_DIR}/access" 2>/dev/null)"
  case "$level" in
    people|manage) echo "$level" ;;
    *) echo view ;;
  esac
}

panel_access() {
  _panel_root access
  if [[ $# -eq 0 ]]; then
    panel_level
    return
  fi
  case "$1" in
    view|people|manage) ;;
    *) die "usage: quarantine panel access [view|people|manage]" ;;
  esac
  _panel_installed
  _panel_write access "$1"
  # A new server that isn't connected to GitHub yet: see github_window.
  [[ "$1" != manage || ! -f "$(_setup_dir)/setup.json" ]] || github_window
  case "$1" in
    view) log "panels may now only look at this server" ;;
    people) log "panels may now also add and remove people on this server, and change their roles" ;;
    manage) log "panels may now make every change on this server that they know" ;;
  esac
}

# --- joining panels: join, leave, list --------------------------------------
# panels.json: [{"id", "panel", "url", "token"}]. `panel` is the address
# people use, `url` where the agent posts, `token` this server's own.

# The lock fd closes when the shell that took it exits, so callers take it
# inside a subshell.
_panel_lock() {
  exec 9>"${PANEL_DIR}/.lock" || die "could not write to ${PANEL_DIR}"
  flock -w 5 9 || die "another 'quarantine panel' command is running; try again"
}

# _panel_url <url> — the address without a slash at the end. Only https and
# a host name (and port): anything else is a typo or a trick.
_panel_url() {
  [[ "$1" =~ ^https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?/?$ ]] \
    || die "'$1' is not a panel address (like https://panel.example.com)"
  printf '%s' "${1%/}"
}

_panel_joined() {
  [[ -f "${PANEL_DIR}/panels.json" ]] || { echo '[]'; return 0; }
  yq -p json -o json -I0 -e 'select(type == "!!seq")' "${PANEL_DIR}/panels.json" 2>/dev/null \
    || die "${PANEL_DIR}/panels.json is damaged; move it away and join again"
}

_panel_join_locked() {
  local panel="$1" code="$2" base="$1" url="$1" proto='=https' ip joined reply status body id token
  joined="$(_panel_joined)" || exit 1

  # This server's own panel is asked directly, over Docker's network, so
  # joining works before DNS and certificates do.
  if [[ "$panel" == "https://panel.${DOMAIN}" ]]; then
    ip="$(docker container inspect --format '{{if .State.Running}}{{with index .NetworkSettings.Networks "edge"}}{{.IPAddress}}{{end}}{{end}}' quarantine-panel 2>/dev/null)" || ip=""
    [[ -n "$ip" ]] || die "the panel is not running on this server; add it with: quarantine app add panel"
    base="http://${ip}:8080"
    url="http://quarantine-panel:8080"
    proto='=http'
  elif [[ "$QUARANTINE_ENV" == prod ]]; then
    die "prod can only join the panel on its own server (https://panel.${DOMAIN}); otherwise a break-in on another server could reach prod"
  fi

  # The code goes in on stdin: arguments are visible to everyone in `ps`.
  # The status comes on a line of its own, after the reply. No redirects.
  reply="$(CODE="$code" yq -n -o json -I0 '{"code": strenv(CODE), "environment": strenv(QUARANTINE_ENV), "domain": strenv(DOMAIN)}' \
    | curl -sS --max-time 10 --noproxy "${ip:-}" --proto "$proto" -H 'Content-Type: application/json' \
        --data-binary @- --write-out '\n%{http_code}' "${base}/agent/v1/join")" \
    || die "could not reach the panel at ${panel}"
  status="${reply##*$'\n'}"
  body="${reply%$'\n'*}"
  case "$status" in
    200) ;;
    403) warn "the code is wrong, used or expired; make a new one on the panel's Servers page"; exit 4 ;;
    *) die "the panel at ${panel} answered with status ${status}" ;;
  esac
  id="$(printf '%s' "$body" | yq -p json '.id' 2>/dev/null)" || id=""
  token="$(printf '%s' "$body" | yq -p json '.token' 2>/dev/null)" || token=""
  [[ "$id" =~ ^[0-9a-f-]{36}$ && "$token" =~ ^[A-Za-z0-9_-]{20,200}$ ]] \
    || die "${panel} did not answer like a panel"

  joined="$(printf '%s' "$joined" | ID="$id" PANEL="$panel" URL="$url" TOKEN="$token" yq -p json -o json -I0 \
    'map(select(.panel != strenv(PANEL))) + [{"id": strenv(ID), "panel": strenv(PANEL), "url": strenv(URL), "token": strenv(TOKEN)}]')" \
    || die "could not update panels.json"
  _panel_write panels.json "$joined"
  log "joined ${panel}; what it may do here: $(panel_level)"
}

panel_join() {
  local panel code="$2"
  _panel_root join
  _panel_installed
  panel="$(_panel_url "$1")" || exit 1
  [[ "$code" =~ ^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$ ]] || die "a join code looks like ABCD-EFGH-JKLM-NPQR"
  ( _panel_lock && _panel_join_locked "$panel" "$code" ) || exit $?
}

_panel_leave_locked() {
  local joined left
  joined="$(_panel_joined)" || exit 1
  left="$(printf '%s' "$joined" | PANEL="$1" yq -p json -o json -I0 'map(select(.panel != strenv(PANEL)))')" \
    || die "could not update panels.json"
  [[ "$left" != "$joined" ]] || die "this server has not joined $1 (see: quarantine panel list)"
  _panel_write panels.json "$left"
  log "left $1; remove this server on its Servers page too"
}

panel_leave() {
  local panel
  _panel_root leave
  _panel_installed
  panel="$(_panel_url "$1")" || exit 1
  ( _panel_lock && _panel_leave_locked "$panel" ) || exit $?
}

panel_list() {
  local joined
  _panel_root list
  _panel_installed
  joined="$(_panel_joined)" || exit 1
  printf '%s' "$joined" | yq -p json -r '.[].panel'
}

# --- the local API: panel api -----------------------------------------------
# Runs as root behind quarantine-panel-api.socket, one process per connection.
# Reads one line of JSON (at most 65536 bytes), writes one line:
#
#   {"op":"status"}  -> {"ok":true,"status":<as `quarantine status --json`>}
#   another read     {"op","args"}  -> {"ok":true,"result":{...}}
#   a change         {"op","id","expires_at","actor","args"}  -> the same
#   failure          -> {"ok":false,"code":"<why>","error":"<message>"}
#
# Every operation, its arguments and the codes are listed under "The messages"
# in docs/superpowers/plans/2026-12-30-panel-stage-2-people.md.
#
# This is the security boundary: whoever takes over the panel or the agent
# can do what is here and nothing else. So the rules are checked here and in
# lib/people.sh, never only in the panel. Details of an internal failure go
# to the journal, not to the panel.

PANEL_API_MAX=65536
# What this server can do for a panel; `quarantine status --json` reports it.
PANEL_READS="status people.list people.apps signup.get deploy.pending settings.get machine.list setup.get"
PANEL_CHANGES="person.add person.invite person.grant person.revoke person.remove signup.set machine.grant machine.revoke machine.remove github.create github.connect smtp.test backup.set app.restart"

panel_operations() {
  LIST="${PANEL_READS} ${PANEL_CHANGES}" yq -n -o json -I0 'strenv(LIST) | split(" ")'
}

_panel_api_error() {
  CODE="$1" MSG="$2" yq -n -o json -I0 '{"ok": false, "code": strenv(CODE), "error": strenv(MSG)}'
}

# _panel_args_ok <op> <request> — are the arguments what the operation takes?
# Only these get further, so nothing odd reaches Zitadel or the journal.
_panel_args_ok() {
  # Letters are counted, not bytes: .{1,100} and not length.
  local email='(.email | (type == "!!str" and test("^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,180}\.[A-Za-z]{2,}$")))'
  local person="(.user_id | (type == \"!!str\" and test(\"^[0-9]{1,30}\$\"))) and ${email}"
  local role='((.app | (type == "!!str" and test("^[a-z][a-z0-9-]{0,62}$"))) and (.role | (type == "!!str" and test("^[A-Za-z0-9._:-]{1,100}$"))))'
  local machine='(.user_id | (type == "!!str" and test("^[0-9]{1,30}$"))) and (.name | (type == "!!str" and test("^[A-Za-z0-9._-]{1,200}$")))'
  local text='type == "!!str" and (test("[[:cntrl:]]") | not)'
  local expr
  case "$1" in
    people.apps|signup.get|deploy.pending|machine.list|setup.get) return 0 ;;
    app.restart) expr='(length == 1) and (.app | (type == "!!str" and test("^[a-z][a-z0-9-]{0,62}$")))' ;;
    settings.get) expr='.app | (type == "!!str" and test("^[a-z][a-z0-9-]{0,62}$"))' ;;
    people.list) expr="(.group == \"team\" or .group == \"apps\") and (.search | (${text} and test(\"^.{0,100}\$\")))
      and (.offset | (type == \"!!int\" and . >= 0 and . <= 1000000)) and (.limit | (type == \"!!int\" and . >= 1 and . <= 50))" ;;
    person.add) expr="${email} and ([.given_name, .family_name] | all_c(${text} and test(\"[^ ]\") and test(\"^.{1,100}\$\")))
      and (.roles | (type == \"!!seq\" and length <= 10 and all_c(${role})))" ;;
    person.invite|person.remove) expr="$person" ;;
    person.grant|person.revoke) expr="${person} and ${role}" ;;
    machine.remove) expr="$machine" ;;
    machine.grant|machine.revoke) expr="${machine} and ${role}" ;;
    signup.set) expr='(.open | type) == "!!bool"' ;;
    github.create) expr='(.organization | (type == "!!str" and test("^[A-Za-z0-9][A-Za-z0-9-]{0,38}$"))) and (.code | (type == "!!str" and test("^[A-Za-z0-9_-]{1,100}$")))' ;;
    github.connect) expr='length == 0' ;;
    smtp.test) expr="$email" ;;
    backup.set) expr='(length == 0) or ((length == 1) and (.sealed | (type == "!!str" and test("^[A-Za-z0-9+/]+=*$"))))' ;;
    *) return 1 ;;
  esac
  yq -p json -e "(.args | type == \"!!map\") and (.args | (${expr}))" <<<"$2" >/dev/null 2>&1
}

# _panel_ask <zitadel mode> <stdin> [args...] — prints the reply.
_panel_ask() {
  local mode="$1" input="$2" out status=0
  shift 2
  out="$(printf '%s' "$input" | _zitadel "$mode" "$@")" || status=$?
  if [[ "$status" == 0 && -n "$out" && "$out" != *$'\n'* ]]; then
    printf '{"ok":true,"result":%s}' "$out"
  elif [[ "$status" == 3 && "$out" =~ ^\{\"code\":\"([a-z_]+)\"\}$ ]]; then
    _panel_api_error "${BASH_REMATCH[1]}" "refused"
  else
    _panel_api_error internal "it did not work; the server's journal says why"
  fi
}

_panel_read() {
  local op="$1" req="$2" reply
  local -a page
  case "$op" in
    people.list)
      mapfile -t page < <(yq -p json '.args | (.group, .offset, .limit)' <<<"$req")
      _panel_ask people-list "$(yq -p json '.args.search' <<<"$req")" "${page[@]}" ;;
    people.apps) _panel_ask people-apps "" ;;
    signup.get) _panel_ask people-signup "" ;;
    machine.list) _panel_machines ;;
    setup.get)
      if reply="$(setup_report)" && [[ -n "$reply" ]]; then printf '{"ok":true,"result":%s}' "$reply"; else _panel_api_error internal "could not tell how far the setup is"; fi ;;
    settings.get)
      if reply="$(_panel_settings "$(yq -p json '.args.app' <<<"$req")")" && [[ -n "$reply" ]]; then printf '{"ok":true,"result":%s}' "$reply"
      else _panel_api_error internal "could not read the settings"; fi ;;
    deploy.pending)
      if reply="$(change_pending)" && [[ -n "$reply" ]]; then printf '{"ok":true,"result":%s}' "$reply"; else _panel_api_error internal "could not tell what is new"; fi ;;
  esac
}

_panel_signup_set() {
  local now want=off
  now="$(_panel_ask people-signup "")"
  case "$now" in
    *'"switchable":false'*) _panel_api_error not_switchable "this organization has a login policy of its own"; return ;;
    '{"ok":false'*) printf '%s' "$now"; return ;;
  esac
  [[ "$(yq -p json '.args.open' <<<"$1")" != true ]] || want=on
  if _zitadel signup-set "$want" >&2; then
    # Reading it again would only add a way to fail: it is switched.
    printf '{"ok":true,"result":{"open":%s,"switchable":true}}' "$([[ "$want" == on ]] && echo true || echo false)"
  else
    _panel_api_error internal "it did not work; the server's journal says why"
  fi
}

_panel_github_create() {
  local out
  if out="$(github_app_create "$(yq -p json '.args.organization' <<<"$1")" 3< <(yq -p json '.args.code' <<<"$1"))"; then
    printf '{"ok":true,"result":%s}' "$out"
  elif [[ "$out" =~ ^\{\"code\":\"([a-z_]+)\"\}$ ]]; then
    _panel_api_error "${BASH_REMATCH[1]}" "refused"
  else
    _panel_api_error internal "it did not work; the server's journal says why"
  fi
}

_panel_app_restart() {
  local out status=0
  out="$(app_restart "$(yq -p json '.args.app' <<<"$1")")" || status=$?
  if [[ "$status" == 0 ]]; then printf '{"ok":true,"result":{}}'
  elif [[ "$status" == 3 && "$out" =~ ^\{\"code\":\"([a-z_]+)\"\}$ ]]; then _panel_api_error "${BASH_REMATCH[1]}" "refused"
  else _panel_api_error internal "it did not work; the server's journal says why"; fi
}

# _panel_job <name> [data] — starts it (lib/job.sh); setup.get says how it goes.
_panel_job() {
  if job_start "$@"; then printf '{"ok":true,"result":{"job":"%s"}}' "$1"; else _panel_api_error busy "another job is running"; fi
}

# _panel_change <op> <request> — runs a change once. Its id is written down
# before it starts and its reply when it ends, so the same request sent again
# gets the first reply, or "unconfirmed" when the first run never ended.
_panel_change() {
  local op="$1" req="$2" id expires hash dir="${PANEL_DIR}/ops" file reply level wait=5
  if ! yq -p json -e '(.id | (type == "!!str" and test("^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"))) and (.expires_at | type == "!!int")
      and (.actor | (type == "!!str" and length <= 200))' <<<"$req" >/dev/null 2>&1; then
    _panel_api_error bad_request "a change needs id, expires_at and actor"
    return
  fi
  id="$(yq -p json '.id' <<<"$req")" expires="$(yq -p json '.expires_at' <<<"$req")"
  [[ -d "$PANEL_DIR" ]] || { _panel_api_error not_allowed "the panel is not set up on this server"; return; }
  exec 8>"${PANEL_DIR}/.changes.lock" || { _panel_api_error internal "could not take the lock"; return; }
  # Asked again while it still runs (the agent restarted): wait for its end.
  # "busy" would say that nothing happened.
  file="${dir}/${id}.json"
  [[ ! -e "$file" ]] || wait=60
  if ! flock -w "$wait" 8; then
    if [[ -e "$file" ]]; then _panel_api_error unconfirmed "it is still running"; else _panel_api_error busy "another change is running"; fi
    return
  fi
  level="$(panel_level)" || level=view
  [[ "$level" == people || "$level" == manage ]] \
    || { _panel_api_error not_allowed "this server lets panels only look"; return; }
  [[ "$op" == person.* || "$op" == signup.* || "$level" == manage ]] \
    || { _panel_api_error not_allowed "this server lets panels change people only"; return; }

  ( umask 077; mkdir -p "$dir" ) || { _panel_api_error internal "could not write to ${dir}"; return; }
  find "$dir" -type f -mmin +1440 -delete
  hash="$(yq -p json -o json -I0 '{"op": .op, "args": .args} | sort_keys(..)' <<<"$req" | sha256sum | cut -d' ' -f1)"
  if [[ -e "$file" ]]; then
    if [[ "$(yq -p json '.hash' "$file" 2>/dev/null)" != "$hash" ]]; then
      _panel_api_error bad_request "this id belongs to another change"
    elif reply="$(yq -p json -o json -I0 -e '.reply' "$file" 2>/dev/null)"; then
      printf '%s' "$reply"
    else
      _panel_api_error unconfirmed "it began and never finished"
    fi
    return
  fi
  (( expires > $(date +%s) )) || { _panel_api_error expired "it arrived too late"; return; }
  ( umask 077; printf '{"hash":"%s","reply":null}\n' "$hash" > "$file" ) \
    || { _panel_api_error internal "could not write to ${dir}"; return; }

  _panel_log_change "$op" "$req" '{"ok":false,"code":"started"}'
  case "$op" in
    person.*) reply="$(_panel_ask "person-${op#person.}" "$(yq -p json -o json -I0 '.args' <<<"$req")")" ;;
    signup.set) reply="$(_panel_signup_set "$req")" ;;
    github.create) reply="$(_panel_github_create "$req")" ;;
    github.connect)
      if [[ "$(_github_state)" == app ]]; then reply="$(_panel_job github.connect)"
      else reply="$(_panel_api_error already_connected "there is no new app to connect")"; fi ;;
    smtp.test) reply="$(_panel_ask smtp-test "$(yq -p json -o json -I0 '.args' <<<"$req")")" ;;
    backup.set) reply="$(_panel_backup_set "$req")" ;;
    app.restart) reply="$(_panel_app_restart "$req")" ;;
    machine.*) reply="$(_panel_ask "$(case "$op" in *.grant) echo machine-role-add ;; *.revoke) echo machine-role-take ;; *) echo machine-drop ;; esac)" \
      "$(yq -p json -o json -I0 '.args' <<<"$req")")" ;;
  esac
  # It broke off, maybe after Zitadel did it: nobody can say "not done".
  if [[ -z "$reply" || "$reply" == *'"code":"internal"'* ]]; then
    reply="$(_panel_api_error unconfirmed "it broke off; the server's journal says why")"
  fi
  ( umask 077; printf '{"hash":"%s","reply":%s}\n' "$hash" "$reply" > "${file}.new" && mv "${file}.new" "$file" ) \
    || warn "could not write down the reply of ${id}"
  printf '%s' "$reply"
}

# _panel_log_change <op> <request> <reply> — a line in the journal when a
# change starts and one with how it ended, also for a refused one. The server can't check who asked for it.
_panel_log_change() {
  local line
  line="$(OP="$1" REPLY="$3" yq -p json '"panel change: " + strenv(OP) + " " + ([.args.email, .args.name, .args.app, .args.role, .args.open, ((.args.roles // [])[] | .role)] | map(select(. != null) | tostring) | join(" "))
    + ": " + ((strenv(REPLY) | @jsond) as $r | ({"true": "done", "false": ($r.code // "?")} | .[$r.ok | tostring]))
    + " (asked by " + (.actor | tostring) + ", as the panel says)"' <<<"$2" 2>/dev/null)" || line="panel change: ${1}: could not be described"
  log "$(printf '%s' "$line" | tr -d '[:cntrl:]' | cut -c1-1000)"
}

# The machine users, and the apps that can get a new one's password: those
# that are on here and load their own secrets file.
_panel_machines() {
  local reply users
  reply="$(_panel_ask machine-people "")"
  [[ "$reply" == '{"ok":true'* ]] || { printf '%s' "$reply"; return; }
  users="$(change_machine_users)" || { _panel_api_error internal "could not read the apps"; return; }
  USERS="$users" yq -p json -o json -I0 '.result.users = (strenv(USERS) | split(" ") | map(select(. != "")))' <<<"$reply"
}

# _panel_settings <app> — what can be set, and which secrets have a value.
_panel_settings() {
  local settings secrets recipient="" problem=""
  settings="$(settings_now "$1")" && secrets="$(secrets_now "$1")" || return 1
  if [[ "$secrets" != '[]' ]]; then
    recipient="$(sealed_recipient)" || return 1
    secrets_loaded "$1" || problem=not_loaded
  fi
  printf '{"settings":%s,"secrets":%s,"recipient":"%s","problem":"%s"}' "$settings" "$secrets" "$recipient" "$problem"
}

_panel_api_handle() {
  local req="$1" op status reply
  # Exactly one JSON object, with no key given twice.
  if [[ -z "$req" ]] || ! printf '%s' "$req" | yq ea -p json -e \
      '[.] | ((length == 1) and (.[0] | type == "!!map") and ((.[0] | keys | length) == (.[0] | keys | unique | length)))' \
      >/dev/null 2>&1; then
    _panel_api_error bad_request "the request must be one JSON object"
    return
  fi
  op="$(printf '%s' "$req" | yq -p json -e '.op | select(type == "!!str")' 2>/dev/null)" \
    || { _panel_api_error bad_request "op must be a string"; return; }
  if [[ "$op" == status ]]; then
    if status="$(status_json)" && [[ -n "$status" ]]; then
      printf '{"ok":true,"status":%s}' "$status"
    else
      _panel_api_error internal "could not read the status"
    fi
    return
  fi
  if [[ "$op" == *[!a-z.]* || " ${PANEL_READS} ${PANEL_CHANGES} " != *" ${op} "* ]]; then
    _panel_api_error unknown_op "this server does not know that operation"
  elif ! _panel_args_ok "$op" "$req"; then
    _panel_api_error bad_request "these are not the arguments of ${op}"
  elif [[ " ${PANEL_READS} " == *" ${op} "* ]]; then
    _panel_read "$op" "$req"
  else
    reply="$(_panel_change "$op" "$req")"
    [[ -n "$reply" ]] || reply="$(_panel_api_error internal "no reply")"
    _panel_log_change "$op" "$req" "$reply"
    printf '%s' "$reply"
  fi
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
