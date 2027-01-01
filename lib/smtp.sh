# shellcheck shell=bash
# lib/smtp.sh — the mail server that Zitadel sends its emails through:
# invitations, forgotten passwords. Needs lib/common.sh sourced first.
#
# Its address, name and sender are in the environment's settings.env
# (ZITADEL_SMTP_HOST, _PORT, _USER, _FROM, _NAME), its password in
# secrets.sops.yaml (.core.smtp.password). Without ZITADEL_SMTP_HOST the
# platform leaves Zitadel's mail server alone: someone may have set it there
# by hand.
#
#   smtp_start <org_root> <env> <plaintext secrets>
#       `quarantine start`: brings Zitadel in line with those files. Never
#       stops a start; a server without email still has to run.
#   smtp_reason <code>   what one of the codes below means, for a person.
#
# For provisioners/zitadel.sh, with the arguments as JSON on stdin; needs
# lib/people.sh too. The password is never printed. What the mail server
# refuses is {"code":"mail_..."} and status 3.
#
#   smtp_set   {host, port, user, password, from, name}
#   smtp_try   the same with `to`: sends a test message, saves nothing
#   smtp_test  {email}: sends one through the mail server that is on

# What Zitadel's list shows for the one that the platform made.
_SMTP_MARK="Set by quarantine"
_SMTP_KEYS=(ZITADEL_SMTP_HOST ZITADEL_SMTP_PORT ZITADEL_SMTP_USER ZITADEL_SMTP_FROM ZITADEL_SMTP_NAME)

smtp_reason() {
  case "$1" in
    mail_login) echo "the mail server refused the name or the password" ;;
    mail_unreachable) echo "the mail server can't be reached at this address and port" ;;
    mail_tls) echo "the mail server offers no encryption on this port" ;;
    mail_sender) echo "the mail server doesn't send for this sender address" ;;
    mail_recipient) echo "the mail server refused the address of the test message" ;;
    mail_refused) echo "the mail server refused the test message" ;;
    no_mail_server) echo "no mail server is set up" ;;
    *) echo "the test message could not be sent" ;;
  esac
}

# _smtp_body <description> — Zitadel's words for it, from ours on stdin. With
# tls it also takes STARTTLS, so port 465 and 587 both work.
_smtp_body() {
  MARK="$1" yq -p json -o json -I0 '{"host": .host + ":" + (.port | tostring), "user": .user, "password": .password,
    "senderAddress": .from, "senderName": .name, "tls": true, "description": strenv(MARK)}'
}

smtp_set() {
  local input mark body list now id changed
  input="$(cat)"
  # Zitadel never tells the password, so the description says which one it
  # has: a part of a hash that nobody can undo without the masterkey.
  # shellcheck disable=SC2154 # set by provisioners/zitadel.sh
  mark="${_SMTP_MARK} ($(printf '%s\n%s' "$(yq '.core.zitadel.masterkey' "$plaintext_file")" "$(yq -p json '.password' <<<"$input")" | sha256sum | cut -c1-16))"
  body="$(_smtp_body "$mark" <<<"$input")" || die "the mail server's settings can't be read"
  list="$(printf 'POST\t/admin/v1/smtp/_search\t{}\n' | zitadel_calls)" || die "could not ask Zitadel for its mail servers"
  now="$(MARK="$_SMTP_MARK" yq -p json -o json -I0 '[(.result // [])[] | select((.description // "") | contains(strenv(MARK)))] | .[0] // {}' <<<"$list")"
  id="$(yq -p json '.id // ""' <<<"$now")"
  changed="$(NOW="$now" yq -p json '(strenv(NOW) | @jsond) as $now | [.host == $now.host, .user == $now.user, .senderAddress == $now.senderAddress, .senderName == $now.senderName, $now.tls == true, .description == $now.description] | all | not' <<<"$body")"
  if [[ -z "$id" ]]; then
    now="$(printf 'POST\t/admin/v1/smtp\t%s\n' "$body" | zitadel_calls)" || die "Zitadel did not take the mail server: ${now}"
    id="$(yq -p json '.id // ""' <<<"$now")"
  elif [[ "$changed" == true ]]; then
    list="$(printf 'PUT\t/admin/v1/smtp/%s\t%s\n' "$id" "$body" | zitadel_calls)" || die "Zitadel did not take the mail server: ${list}"
  elif [[ "$(yq -p json '.state' <<<"$now")" == SMTP_CONFIG_ACTIVE ]]; then
    echo '{"changed":false}'
    return
  fi
  [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || die "Zitadel did not say which mail server it made"
  if [[ "$(yq -p json '.state // ""' <<<"$now")" != SMTP_CONFIG_ACTIVE ]]; then
    list="$(printf 'POST\t/admin/v1/smtp/%s/_activate\t{}\n' "$id" | zitadel_calls)" || die "Zitadel did not switch the mail server on: ${list}"
  fi
  echo '{"changed":true}'
}

# _smtp_send — one request to send a test message, on stdin. Zitadel gives only
# an id for most things that go wrong; the id says at which step.
_smtp_send() {
  local answer code
  if answer="$(zitadel_calls)"; then echo '{}'; return; fi
  case "$answer" in
    *EMAIL-s9kfs*) code=mail_login ;;
    *EMAIL-skwos*|*EMAIL-sl39s*|*EMAIL-skwi4*|*EMAIL-spR56*) code=mail_unreachable ;;
    *EMAIL-guvsQ*) code=mail_tls ;;
    *EMAIL-s5is5*) code=mail_sender ;;
    *EMAIL-s6is6*) code=mail_recipient ;;
    *) code=mail_refused ;;
  esac
  warn "the test message was not sent: ${answer}"
  printf '{"code":"%s"}\n' "$code"
  exit 3
}

smtp_try() {
  local input body
  input="$(cat)"
  body="$(_smtp_body "" <<<"$input" | TO="$(yq -p json '.to' <<<"$input")" yq -p json -o json -I0 'del(.description) | .receiverAddress = strenv(TO)')" || die "the mail server's settings can't be read"
  printf 'POST\t/admin/v1/smtp/_test\t%s\n' "$body" | _smtp_send
}

smtp_test() {
  local to list id
  to="$(yq -p json -o json -I0 '{"receiverAddress": .email}')" || die "there is no address for the test message"
  list="$(printf 'POST\t/admin/v1/smtp/_search\t{}\n' | zitadel_calls)" || die "could not ask Zitadel for its mail servers"
  id="$(yq -p json '[(.result // [])[] | select(.state == "SMTP_CONFIG_ACTIVE") | .id] | .[0] // ""' <<<"$list")"
  if [[ ! "$id" =~ ^[A-Za-z0-9_-]+$ ]]; then echo '{"code":"no_mail_server"}'; exit 3; fi
  printf 'POST\t/admin/v1/smtp/%s/_test\t%s\n' "$id" "$to" | _smtp_send
}

# _smtp_json <settings.env> — the settings as JSON, without the password.
_smtp_json() {
  LINES_NOW="$(grep -E '^ZITADEL_SMTP_[A-Z]+=' "$1" 2>/dev/null)" yq -n -o json -I0 '(strenv(LINES_NOW) | split("\n")) as $lines
    | {"host": "HOST", "port": "PORT", "user": "USER", "from": "FROM", "name": "NAME"}
    | map_values(. as $key | [$lines[] | select(test("^ZITADEL_SMTP_" + $key + "=")) | sub("^[^=]*=", "")] | .[0] // "")'
}

smtp_start() {
  local settings="$1/environments/$2/settings.env" json password
  grep -qE '^ZITADEL_SMTP_HOST=.' "$settings" 2>/dev/null || return 0
  password="$(secrets_get "$3" '.core.smtp.password')"
  if [[ -z "$password" ]]; then
    warn "email is not set up: ZITADEL_SMTP_HOST is in settings.env, but core.smtp.password is not in secrets.sops.yaml"
    return 0
  fi
  json="$(_smtp_json "$settings" | PASSWORD="$password" yq -p json -o json -I0 '.password = strenv(PASSWORD)')"
  "${QUARANTINE_CORE}/provisioners/zitadel.sh" smtp-set "$1" "$2" "$3" <<<"$json" >/dev/null \
    || warn "email is not set up: Zitadel did not take the mail server. The rest goes on"
}
