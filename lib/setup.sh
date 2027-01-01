# shellcheck shell=bash
# lib/setup.sh — `quarantine setup`: from an empty server to a web panel.
# install.sh --setup runs it. Needs lib/common.sh, lib/cloudflare.sh and
# lib/orgtemplate.sh sourced first; setup_report also lib/sealed.sh.
#
# It goes through SETUP_STEPS. Each one is written to setup.json when it is
# done, so after a problem it is run again and goes on where it stopped.
# setup.json never holds the Cloudflare token or the recovery key: until the
# token is in the encrypted secrets, a new run asks for it again.
#
# A second server (--join <panel>) gets no panel: another server's panel shows
# it. Everything else is its own: its key, passwords and accounts.
#
# Questions and secrets go through the terminal itself, not stdin and stdout:
# stdin is the script in `curl … | bash`, and stdout may be a log.

SETUP_STEPS=(check ask dns key files panel start join "done")

_setup_dir() { dirname "$QUARANTINE_CONFIG_FILE"; }

# setup_get <key> — one value of setup.json, or "".
setup_get() {
  [[ -f "$(_setup_dir)/setup.json" ]] || return 0
  KEY="$1" yq -p json -o yaml '.[strenv(KEY)] // ""' "$(_setup_dir)/setup.json" || die "$(_setup_dir)/setup.json is damaged"
}

setup_put() {
  local file tmp
  file="$(_setup_dir)/setup.json"
  tmp="$(mktemp "${file}.XXXXXX")" || die "could not write to $(_setup_dir)"
  { if [[ -f "$file" ]]; then cat "$file"; else echo '{}'; fi; } \
    | KEY="$1" VALUE="$2" yq -p json -o json '.[strenv(KEY)] = strenv(VALUE)' > "$tmp" || die "could not write ${file}"
  chmod 600 "$tmp" && mv "$tmp" "$file" || die "could not write ${file}"
}

# _setup_is_done <step> — setup.json holds the last finished step.
_setup_is_done() {
  local s last
  last="$(setup_get step)"
  [[ -n "$last" ]] || return 1
  for s in "${SETUP_STEPS[@]}"; do
    [[ "$s" != "$1" ]] || return 0
    [[ "$s" != "$last" ]] || return 1
  done
  return 1
}

# setup_report — how far the first setup is, for the web panel (setup.get).
# Never the backup's address: it can hold a password.
setup_report() {
  local fresh=false git repository="" app="" email=false backup recipient
  [[ ! -f "$(_setup_dir)/setup.json" ]] || fresh=true
  recipient="$(sealed_recipient)" || return 1
  local -a in_repo=(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO")
  git="$(_github_state)"
  repository="$("${in_repo[@]}" config remote.origin.url)" || repository=""
  if [[ -n "$repository" ]]; then
    # Only owner/name: the address can hold a password too.
    if [[ "$repository" =~ [:/]([A-Za-z0-9_-]+/[A-Za-z0-9._-]+)$ ]]; then repository="${BASH_REMATCH[1]%.git}"; else repository=""; fi
  fi
  app="$(setup_get github_app)"
  [[ "$fresh" != true || "$(_zitadel mail-get </dev/null)" != '{"on":true}' ]] || email=true # it takes a moment, and only a new server's list shows it
  backup="$(backup_report)" || return 1
  FRESH="$fresh" GIT="$git" REPO="$repository" MAIL="$email" BACKUP="$backup" KEY="$recipient" APP="$app" JOB="$(job_report)" yq -n -o json -I0 '
    {"fresh": env(FRESH), "git": strenv(GIT), "app": strenv(APP), "repository": strenv(REPO), "email": env(MAIL),
     "backup": (strenv(BACKUP) | @jsond), "job": (strenv(JOB) | @jsond), "recipient": strenv(KEY)}'
}

# --- the terminal -------------------------------------------------------------

_setup_open_terminal() {
  local in="${QUARANTINE_SETUP_IN:-/dev/tty}" to="${QUARANTINE_SETUP_OUT:-/dev/tty}"
  { exec {SETUP_IN}< "$in" {SETUP_OUT}>> "$to"; } 2>/dev/null || die "setup asks questions, so it needs a terminal (with ssh and a command: ssh -t)"
}

_say() { printf '%s\n' "$*" >&"$SETUP_OUT"; }

# setup_ask <VAR> <question> [check] — asks until `check <answer>` accepts it.
# The check prints what is wrong. SETUP_HIDDEN=1: don't show the typing.
setup_ask() {
  local _answer _why
  while :; do
    printf ' %-20s ' "$2" >&"$SETUP_OUT"
    if [[ -n "${SETUP_HIDDEN:-}" ]]; then
      IFS= read -r -s -u "$SETUP_IN" _answer || _setup_closed
      printf '\n' >&"$SETUP_OUT"
    else
      IFS= read -r -u "$SETUP_IN" _answer || _setup_closed
    fi
    _answer="${_answer//[[:space:]]/}"
    if [[ -z "${3:-}" ]] || _why="$("$3" "$_answer")"; then
      printf -v "$1" '%s' "$_answer"
      return 0
    fi
    _say " ✗ ${_why}"
  done
}

_setup_closed() { die "no answer. Run 'quarantine setup' again and it goes on here"; }

_check_domain() {
  [[ "${1,,}" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]] || { echo "a domain looks like qualisoft.example"; return 1; }
  [[ "https://panel.${1,,}" != "${join:-}" ]] || { echo "that is the panel's own server; this one needs another name, such as dev.${1,,}"; return 1; }
}
_check_email() {
  [[ "$1" =~ ^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,180}\.[A-Za-z]{2,}$ ]] || { echo "an email address looks like alice@qualisoft.example"; return 1; }
}

# --- the steps ------------------------------------------------------------------

_step_check() {
  # install.sh has just done it, before it installed anything.
  [[ -z "${QUARANTINE_HOST_CHECKED:-}" ]] || return 0
  # A subshell: install.sh has its own log and die.
  # shellcheck source=../install.sh
  ( source "${QUARANTINE_CORE}/install.sh" && install_check_host ) >&"$SETUP_OUT" 2>&1 \
    || die "fix this first, then run 'quarantine setup' again; nothing was changed"
}

_ask_domain() {
  setup_ask domain "${1:-Domain:}" _check_domain
  domain="${domain,,}"
}

# _setup_token — asks for the token until it opens the domain's zone. Sets
# CF_TOKEN and zone. Enter alone asks for another domain.
_setup_token() {
  local rc
  while :; do
    # shellcheck disable=SC2034  # read by lib/cloudflare.sh
    SETUP_HIDDEN=1 setup_ask CF_TOKEN "Cloudflare token:"
    if [[ -z "$CF_TOKEN" ]]; then
      _ask_domain
      setup_put domain "$domain"
      continue
    fi
    rc=0
    zone="$(cf_zone "$domain")" || rc=$?
    case "$rc" in
      0) _say " ✓ works for ${domain}"; return 0 ;;
      1) _say " ✗ this token can't see ${domain}. Type another token, or press Enter alone for another domain" ;;
      3) _say " ✗ Cloudflare refused this token" ;;
      *) _say " ✗ Cloudflare doesn't answer; try again" ;;
    esac
  done
}

_step_ask() {
  local email
  _say ""
  if [[ -n "$domain" ]]; then _say " Domain:              ${domain}"; else _ask_domain; fi
  setup_ask email "Your email:" _check_email
  setup_put domain "$domain"
  setup_put email "$email"
  _setup_token
}

_setup_public_ip() {
  local ip url
  for url in https://ifconfig.me https://api.ipify.org; do
    ip="$(curl -4 -fsSL --max-time 5 "$url" 2>/dev/null)" || continue
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && { printf '%s' "$ip"; return 0; }
  done
  return 1
}

_step_dns() {
  local ip plan answer rc
  ip="$(_setup_public_ip)" || die "could not find this server's own address; is it online?"
  while :; do
    [[ -n "$CF_TOKEN" && -n "$zone" ]] || _setup_token
    rc=0
    plan="$(cf_plan "$zone" "$domain" "$ip")" || rc=$?
    case "$rc" in
      0) ;;
      3) _say " ✗ Cloudflare refused this token"; CF_TOKEN=""; continue ;;
      *) die "Cloudflare doesn't answer. Run 'quarantine setup' again in a moment" ;;
    esac
    _say ""
    _say " These names will point to this server, ${ip}:"
    sed -e $'s/^new\t\\(.*\\)\t$/   \\1   new/' -e $'s/^same\t\\(.*\\)\t$/   \\1   already right/' \
      -e $'s/^other\t\\(.*\\)\t\\(.*\\)$/ ✗ \\1   now: \\2/' <<< "$plan" >&"$SETUP_OUT"
    if grep -q '^other' <<< "$plan"; then
      _say " The names marked ✗ point somewhere else, and setup never changes a record."
      _say " Delete them on Cloudflare and press Enter, or type another name, such as dev.${domain}"
      setup_ask answer "Name:" _check_domain_or_none
      if [[ -n "$answer" ]]; then
        domain="${answer,,}" zone=""
        setup_put domain "$domain"
        # The same token usually works for the new name.
        zone="$(cf_zone "$domain")" || zone=""
      fi
      continue
    fi
    setup_ask answer "Add them? [Y/n]" _check_yes_no
    [[ "${answer,,}" != n* ]] || die "nothing was added; run 'quarantine setup' again when you want to go on"
    cf_apply "$zone" "$domain" "$ip" <<< "$plan" 2>&"$SETUP_OUT" || rc=$?
    case "$rc" in
      0) _say " ✓ Names"; return 0 ;;
      3) CF_TOKEN="" ;;
      *) die "Cloudflare did not add the names. Run 'quarantine setup' again in a moment" ;;
    esac
  done
}
_check_domain_or_none() { [[ -z "$1" ]] || _check_domain "$1"; }
_check_yes_no() { [[ -z "$1" || "${1,,}" =~ ^(y|yes|n|no)$ ]] || { echo "type y or n"; return 1; }; }

_step_key() {
  # shellcheck disable=SC2034  # typed: only its check matters
  local file secret typed
  file="$(age_key_path "$env")"
  if [[ ! -s "$file" ]]; then
    ( umask 077; mkdir -p "$QUARANTINE_KEYS_DIR" && rm -f "${file}.new" && age-keygen -o "${file}.new" 2>/dev/null && mv "${file}.new" "$file" ) \
      || die "could not make the recovery key"
  fi
  secret="$(grep '^AGE-SECRET-KEY-' "$file")" || die "${file} holds no key"
  _say ""
  _say " Your recovery key. Without it, nobody can open this server's passwords:"
  _say "   ${secret}"
  _say " Save it in your password manager, then type its last 6 characters."
  setup_ask typed "Last 6:" _check_key_end
  # Clears the screen and what can be scrolled back to.
  printf '\033[H\033[2J\033[3J' >&"$SETUP_OUT"
  _say " ✓ Recovery key saved. The screen was cleared; some terminals keep a longer history."
}
_check_key_end() {
  [[ "${1^^}" == "${secret: -6}" ]] || { echo "these are not the last 6 characters of the key above"; return 1; }
}

# _setup_run <what> <command...> — its output goes to setup.log; the terminal
# shows what is being started, and the end of the log when it fails. With
# SETUP_ASKS=1 it returns 4 when the command does: then an answer was wrong,
# and the caller asks again.
_setup_run() {
  local what="$1" log rc=0
  shift
  log="$(_setup_dir)/setup.log"
  ( umask 077; : >> "$log" )
  printf '\n--- %s\n' "$what" >> "$log"
  { "$@" 2>&1 | tee -a "$log" | sed -un 's/^\[quarantine\] starting /   · /p' >&"$SETUP_OUT"; } || rc=$?
  if (( rc == 0 )); then
    _say " ✓ ${what}"
    return 0
  fi
  [[ "$rc" != 4 || -z "${SETUP_ASKS:-}" ]] || return 4
  _say " ✗ ${what}: it stopped. The last lines:"
  tail -n 12 "$log" | sed 's/^/   /' >&"$SETUP_OUT"
  die "see ${log}. When the reason is gone, run 'quarantine setup' again; it goes on here"
}
_q() { "$BASH" "${QUARANTINE_HOME}/bin/quarantine" "$@"; }

_step_files() {
  local org dir new was="$domain"
  org="$(_setup_dir)/org" dir="$(_setup_dir)/org/environments/${env}"
  if [[ ! -e "$org" ]]; then
    new="$(mktemp -d "${org}.XXXXXX")" || die "could not write to $(_setup_dir)"
    chmod 755 "$new"
    org_template_write "$new" "$(tr -d '[:space:]' < "${QUARANTINE_CORE}/VERSION")" "$(git -C "$QUARANTINE_CORE" rev-parse HEAD)"
    { git -c init.defaultBranch=main init -q "$new" && git -C "$new" add -A \
      && git -C "$new" -c user.name=quarantine -c user.email=quarantine@localhost commit -qm "First files"; } \
      || die "could not make the organization's folder"
    mv "$new" "$org" || die "could not make ${org}"
  fi
  if [[ ! -f "${dir}/secrets.sops.yaml" ]]; then
    [[ -f "${dir}/manifest.yaml" ]] || rm -rf "$dir" # stopped while it was being made
    [[ -n "$CF_TOKEN" ]] || _setup_token
    [[ "$domain" == "$was" ]] || _step_dns # another one was typed there
  fi
  _setup_run "Files" _setup_init "$org" "$dir"
}
_setup_init() {
  local settings="$2/settings.env"
  _q init --domain "$domain" --env "$env" --email "$(setup_get email)" --org-dir "$1" --cf-token-stdin <<< "$CF_TOKEN" || return
  grep -qs '^ZITADEL_ADMIN_PASSWORD_CHANGE_REQUIRED=' "$settings" || echo 'ZITADEL_ADMIN_PASSWORD_CHANGE_REQUIRED=true' >> "$settings" || return
  [[ -n "$join" ]] || _q app add panel || return
  _q app add panel-agent
}

_step_panel() {
  _setup_run "Panel's access" _q panel install
  _setup_run "Panel may set this server up" _q panel access manage
}

_step_start() {
  _say " Starting. This takes about five minutes:"
  QUARANTINE_WAIT_FOR_APP="$([[ -n "$join" ]] && echo panel-agent || echo panel)" _setup_run "Platform" _q start
}

_step_join() {
  if [[ -n "$join" ]]; then
    _setup_join_other
    return
  fi
  _setup_run "Your account" _q user grant "$(setup_get email)" panel panel:admin
  _setup_run "Panel" _setup_join "https://panel.${domain}"
  _setup_certificate
}
_setup_join() {
  local code
  ! _q panel list 2>/dev/null | grep -qxF "$1" || return 0
  code="$(docker exec quarantine-panel node join-code.ts)" || return
  _q panel join "$1" --code-stdin <<< "$code"
}

# The code is asked for here and not in the command, so that it isn't in the
# shell's history.
_setup_join_other() {
  local code rc
  if ! _q panel list 2>/dev/null | grep -qxF "$join"; then
    _say ""
    _say " The code is on the panel, next to the command you pasted. It works once, for an hour."
    while :; do
      setup_ask code "Join code:" _check_code
      rc=0
      SETUP_ASKS=1 _setup_run "Panel" _setup_join_with "$code" || rc=$?
      (( rc != 0 )) || break
      _say " ✗ the code is wrong, used or expired. Make a new one on ${join}/servers"
    done
  fi
  _setup_certificate auth
}
_check_code() { [[ "${1^^}" =~ ^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$ ]] || { echo "a code looks like ABCD-EFGH-JKLM-NPQR"; return 1; }; }
_setup_join_with() { _q panel join "$join" --code-stdin <<< "${1^^}"; }

# _setup_certificate [name] — waits for the one of panel.<domain>, or of another name.
_setup_certificate() {
  local waited=0 name="${1:-panel}.${domain}"
  while ! curl -fsS --max-time 5 -o /dev/null --resolve "${name}:443:127.0.0.1" "https://${name}/" 2>/dev/null; do
    if (( waited >= ${QUARANTINE_CERT_WAIT:-180} )); then
      _say " ! The certificate isn't there yet; it can take a few minutes more."
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done
  _say " ✓ Certificate"
}

_step_done() {
  local password
  password="$(SOPS_AGE_KEY_FILE="$(age_key_path "$env")" sops --config "$(_setup_dir)/org/.sops.yaml" -d \
    --extract '["core"]["zitadel"]["admin_password"]' "$(_setup_dir)/org/environments/${env}/secrets.sops.yaml")" \
    || die "could not read the first password"
  _say ""
  if [[ -n "$join" ]]; then
    _say " Go on at ${join}/?server=${env}"
    _say ""
    _say " This server has accounts of its own, for the apps on it: https://auth.${domain}"
    _say " Name: admin   First password: ${password}"
    _say " You choose your own password when you sign in there."
  else
    _say " Open https://panel.${domain}"
    _say " Name: admin   First password: ${password}"
    _say ""
    _say " You choose your own password when you sign in. The page then helps you with the rest."
  fi
  _say " If it doesn't open: ports 80 and 443 must be open to the internet, at your"
  _say " provider's firewall or your router. Setup can't check that from inside."
}

cmd_setup() {
  local env="" domain="" join="" zone="" step why at CF_TOKEN="" usage="usage: quarantine setup [--env dev|prod] [--domain <name>] [--join <panel>]"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env) env="${2:?--env requires a value}"; shift 2 ;;
      --domain) domain="${2:?--domain requires a value}"; domain="${domain,,}"; shift 2 ;;
      --join) join="$(_panel_url "${2:?--join requires a value}")" || exit 1; shift 2 ;;
      -h|--help) echo "U${usage#u}"; return 0 ;;
      *) die "unknown argument to setup: $1 (${usage})" ;;
    esac
  done
  [[ "$(id -u)" == 0 ]] || die "setup must run as root (try: sudo quarantine setup)"
  [[ -z "$env" || "$env" == dev || "$env" == prod ]] || die "--env is dev or prod"
  [[ -z "$join" || "$env" != prod ]] || die "prod keeps a panel of its own, so only a dev server can join another one's"
  [[ -z "$domain" ]] || why="$(_check_domain "$domain")" || die "--domain ${domain}: ${why}"
  mkdir -p "$(_setup_dir)" || die "could not create $(_setup_dir)"
  if [[ ! -f "$(_setup_dir)/setup.json" ]]; then
    [[ ! -e "$QUARANTINE_CONFIG_FILE" && ! -e "$(_setup_dir)/org" && ! -e "$(_setup_dir)/repo" ]] \
      || die "this server is already in use ($(_setup_dir) has files); setup is only for an empty one, and nothing was changed"
  fi
  if _setup_is_done "done"; then
    at="$(setup_get panel)"
    log "this server is already set up: ${at:-https://panel.$(setup_get domain)}"
    log "lost the first password? quarantine user password admin"
    return 0
  fi
  exec {SETUP_LOCK}> "$(_setup_dir)/.setup.lock" && flock -n "$SETUP_LOCK" || die "setup is already running in another terminal"
  _setup_open_terminal

  if [[ -n "$(setup_get step)" ]]; then
    [[ -z "$env" || "$env" == "$(setup_get env)" ]] || die "setup began with --env $(setup_get env); go on without --env"
    [[ -z "$join" || "$join" == "$(setup_get panel)" ]] || die "setup began without --join ${join}; go on with: quarantine setup"
    at="$(setup_get domain)"
    if [[ -z "$domain" ]]; then domain="$at"
    elif [[ "$domain" != "$at" ]]; then
      ! _setup_is_done dns || die "setup began with --domain ${at}, and its DNS records are there; go on with: quarantine setup"
      setup_put domain "$domain"
    fi
    env="$(setup_get env)" join="$(setup_get panel)"
    _say " Going on where it stopped."
  fi
  env="${env:-${join:+dev}}" env="${env:-prod}"
  for step in "${SETUP_STEPS[@]}"; do
    ! _setup_is_done "$step" || continue
    "_step_${step}"
    setup_put env "$env"
    setup_put domain "$domain"
    setup_put panel "$join"
    setup_put version "$(tr -d '[:space:]' < "${QUARANTINE_CORE}/VERSION")"
    setup_put step "$step"
  done
}
