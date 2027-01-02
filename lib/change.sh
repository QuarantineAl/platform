# shellcheck shell=bash
# lib/change.sh — `quarantine change`: turn an app from the platform's
# catalog, SigNoz or the VPN on or off, or change an app's version, through
# git. Workflows run these
# (change-component.yml, save-secrets.yml), and the web panel starts them.
# Needs lib/common.sh, lib/catalog.sh, lib/status.sh, lib/panel.sh and
# lib/orgfile.sh.
#
#   change_allow <action> <app> <version> <asked-at> <data>
#       on the server: may a panel ask for this here? Dies with the reason.
#   change_prepare <action> <app> <folder> <data>
#       on the server. For a secret: opens it, and puts main's copy of the
#       app's secrets file with the new value into the folder. For a machine
#       user: creates it in Zitadel, and does the same with its password.
#   change_write <env> <action> <app> <version> <expected commit> <data> <id> <folder>
#       in a clone of the organization's repository: changes the one entry in
#       the manifest, checks it, commits and pushes. Prints the commit.
#       <folder>: what change_prepare made.
#   change_unsaved <folder>
#       on the server: when it generated secrets that git does not have,
#       copies the secrets file there. Prints true or false.
#   change_save <env> <folder>
#       in a clone: commits and pushes what change_unsaved copied.
#   change_pending
#       on the server: what is merged and not deployed here, as JSON.
#
# <action> is on, off, version, set, secret, secret-undo, machine-add,
# email or first-save (see "a new server" below; its app is always panel). An
# empty version is the platform's default. <data> is JSON, and empty for the
# first three:
#   set   {"values": {"POSTGRES_MAX_CONNECTIONS": "200", "OTHER": null}}
#         null takes the setting back to its default (lib/settings.sh).
#   secret       {"key": "SHOP_API_KEY", "sealed": "..."} (lib/sealed.sh)
#   secret-undo  {"key": "SHOP_API_KEY", "change": "<id of that change>"}
#   machine-add  {"name": "report-bot", "app": "shop", "role": "shop:read"}
#         The <app> of the change is the one that uses it and gets its
#         password, or "zitadel" for a program that runs somewhere else.
#   email        {"values": {"ZITADEL_SMTP_HOST": "...", ...}, "sealed": "..."}
#         The mail server (lib/smtp.sh); its <app> is zitadel.
# <id> is the panel's own for this change. It goes into the commit, and the
# server reports the ids it has (lib/status.sh): that is how the panel sees
# that a change which failed arrived later after all.
#
# Writing happens in a clone, on GitHub's own machines unless the
# organization chose its servers (writes-on-server in the workflows).

CHANGE_VALID_S=900 # how long a request counts
CHANGE_TRIES=5
_CHANGE_NAME_RE='^[a-z][a-z0-9-]{0,62}$'
_CHANGE_VERSION_RE='^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$'
_CHANGE_ID_RE='^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
_CHANGE_SECRETS=secrets.sops.yaml
_CHANGE_NEW=app.sops.env
_CHANGE_MACHINE_RE='^[a-z][a-z0-9-]{0,62}$'

# change_lock <app> — why a panel may not change it: always (the platform
# needs it), platform (part of it), own (the organization's own app: only off
# and on again, its own deploys do the rest), bucket (an app keeps files in it: can't be turned
# off), or nothing.
change_lock() {
  local manifest="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml" components
  components="$(_status_components "$manifest")" || die "could not read the component lists"
  [[ "$(NAME="$1" yq -p json '[.[] | select(.name == strenv(NAME))] | length' <<<"$components")" != 0 ]] \
    || die "'$1' is not in the platform's catalog"
  NAME="$1" yq -p json '.[] | select(.name == strenv(NAME)) | .lock' <<<"$components"
}

# _change_switch <name> — the manifest key that turns this part of the
# platform on (observability, vpn), or nothing for an app.
_change_switch() {
  NAME="$1" yq '.components[] | select(.name == strenv(NAME)) | .wanted' "${QUARANTINE_CORE}/components.yaml"
}

# _change_valid <action> <app> <version> <data> — what may be asked at all.
_change_valid() {
  local lock
  [[ "$1" =~ ^(on|off|version|set|secret|secret-undo|machine-add|email|first-save)$ ]] || die "unknown change '$1' (on, off, version, set, secret, secret-undo, machine-add, email or first-save)"
  [[ "$2" =~ $_CHANGE_NAME_RE ]] || die "'$2' is not an app's name"
  if [[ "$1" == first-save ]]; then
    [[ "$2" == panel && -z "$3$4" ]] || die "first-save takes only the app panel, and no version or data"
    return
  fi
  if [[ "$1" == set ]]; then
    [[ -z "$3" ]] || die "settings take no version"
    _change_set_valid "$2" "$4"
    return
  fi
  if [[ "$1" == secret* ]]; then
    [[ -z "$3" ]] || die "a secret takes no version"
    _change_secret_valid "$@"
    return
  fi
  if [[ "$1" == machine-add ]]; then
    [[ -z "$3" ]] || die "a machine user takes no version"
    _change_machine_valid "$2" "$4"
    return
  fi
  if [[ "$1" == email ]]; then
    [[ "$2" == zitadel && -z "$3" ]] || die "email takes only the app zitadel, and no version"
    _change_email_valid "$4"
    return
  fi
  [[ -z "$3" || "$3" =~ $_CHANGE_VERSION_RE ]] || die "'$3' is not a version"
  [[ "$1" != off || -z "$3" ]] || die "turning off takes no version"
  [[ -z "$4" ]] || die "'$1' takes no data"
  lock="$(change_lock "$2")" || exit 1
  case "$lock" in
    "") ;;
    bucket) [[ "$1" != off ]] || die "'$2' can't be turned off: an app keeps files in it" ;;
    own) _change_own_valid "$1" "$2" "$3" ;;
    *) die "'$2' is part of the platform and can't be changed from a panel" ;;
  esac
  [[ -z "$(_change_switch "$2")" || ( "$1" != version && -z "$3" ) ]] || die "'$2' has no version of its own"
}

# _change_own_valid <action> <app> <version> — an organization's own app can go
# off and on again. Everything else about it is its own deploys' business.
_change_own_valid() {
  local manifest="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml"
  [[ "$1" != version ]] || die "'$2' is your own app: its own deploys set its version"
  _change_is_on "$2" "$manifest" || die "'$2' is not on here. It is your own app: its first deploy turns it on"
  [[ -z "$3" || "$3" == "$(NAME="$2" yq '.apps[] | select(.name == strenv(NAME)) | .version' "$manifest")" ]] \
    || die "'$2' is your own app: its own deploys set its version"
}

# _change_set_valid <app> <data> — every value must be for a setting that this
# app declares, and fit it.
_change_set_valid() {
  local declared entry key setting value why
  # The names first: yq reads a * or ? in one as "any", also when it deletes.
  (( ${#2} <= 20000 )) && yq -p json -e '(type == "!!map") and (length == 1) and has("values") and ((.values | type) == "!!map") and ((.values | length) > 0) and ((.values | length) <= 30)
      and ([.values | keys | .[] | tostring | test("^[A-Za-z][A-Za-z0-9_]{0,99}$")] | all_c(.))
      and ([.values[] | type] | all_c(. == "!!str" or . == "!!null"))' <<<"$2" >/dev/null 2>&1 || die "these settings can't be read"
  declared="$(settings_of "$1")" || exit 1
  while read -r entry; do
    key="$(yq -p json '.key' <<<"$entry")"
    setting="$(KEY="$key" yq -p json -o json -I0 '.[] | select(.key == strenv(KEY))' <<<"$declared")"
    [[ -n "$setting" ]] || die "'${key}' of '$1' can't be changed from a panel: its catalog entry doesn't declare it"
    [[ "$(yq -p json '.type' <<<"$setting")" != secret ]] || die "'${key}' is a secret, not a setting"
    [[ "$(yq -p json '.value | type' <<<"$entry")" != '!!null' ]] || continue
    # A line break at the end would get lost in $(...), and be let through.
    value="$(yq -p json -r '.value' <<<"$entry"; echo .)"; value="${value%$'\n'.}"
    why="$(setting_misfit "$setting" "$value")"
    [[ -z "$why" ]] || die "$(yq -p json '.title' <<<"$setting"): ${why}"
  done < <(yq -p json -o json -I0 '.values | to_entries | .[]' <<<"$2")
}

# _change_secret_valid <action> <app> "" <data>
_change_secret_valid() {
  local key declared second=sealed
  [[ "$1" == secret ]] || second=change
  (( ${#4} <= 70000 )) && SECOND="$second" yq -p json -e '(type == "!!map") and (length == 2) and ((.key | type) == "!!str") and ((.[strenv(SECOND)] | type) == "!!str")' <<<"$4" >/dev/null 2>&1 \
    || die "this secret can't be read"
  key="$(yq -p json '.key' <<<"$4")"
  [[ "$1" == secret || "$(yq -p json '.change' <<<"$4")" =~ $_CHANGE_ID_RE ]] || die "that is not the id of a change"
  [[ "$(NAME="$2" yq '[.components[] | select(.name == strenv(NAME))] | length' "${QUARANTINE_CORE}/components.yaml")" == 0 ]] || die "'$2' is part of the platform; its secrets can't be changed from a panel"
  declared="$(settings_of "$2")" || exit 1
  [[ "$key" =~ $_ENVFILE_KEY_RE && "$(KEY="$key" yq -p json '.[] | select(.key == strenv(KEY)) | .key' <<<"$declared")" == "$key" ]] \
    || die "'${key}' of '$2' can't be changed from a panel: its catalog entry doesn't declare it"
  [[ "$(KEY="$key" yq -p json '.[] | select(.key == strenv(KEY)) | .type' <<<"$declared")" == secret ]] || die "'${key}' is not a secret"
}

# change_machine_users — the apps here that a machine user can be for.
change_machine_users() {
  local app list=""
  while read -r app; do
    [[ -z "$app" ]] || ! _change_machine_user "$app" || list+="${app} "
  done < <(yq '(.apps // [])[].name' "${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml")
  printf '%s\n' "$list"
}
_change_machine_user() {
  [[ "$(NAME="$1" yq '[.components[] | select(.name == strenv(NAME))] | length' "${QUARANTINE_CORE}/components.yaml")" == 0 ]] \
    && _change_is_on "$1" "${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml" && secrets_loaded "$1" 2>/dev/null
}

# _change_machine_valid <app that uses it> <data>
_change_machine_valid() {
  (( ${#2} <= 1000 )) && yq -p json -e '(type == "!!map") and (length == 3) and ([.name, .app, .role] | all_c((. | type) == "!!str")) and ([.name, .app, .role] | all_c((. | test("[[:cntrl:]]")) == false))' <<<"$2" >/dev/null 2>&1 || die "this machine user can't be read"
  [[ "$(yq -p json '.name' <<<"$2")" =~ $_CHANGE_MACHINE_RE ]] || die "a machine user's name has only small letters, digits and hyphens"
  [[ "$(yq -p json '.app' <<<"$2")" =~ $_CHANGE_NAME_RE && "$(yq -p json '.role' <<<"$2")" =~ ^[A-Za-z0-9._:-]{1,100}$ ]] || die "that is not a role"
  [[ "$(yq -p json '.role' <<<"$2")" != panel:admin ]] || die "a program can't be an admin of the panel"
  # shellcheck disable=SC2016 # these are lines for a compose file
  [[ "$1" == zitadel ]] || _change_machine_user "$1" || die "'$1' would not get the password: it must be on, and its compose file must load, under the service,
    env_file:
      - path: ../../../environments/\${QUARANTINE_ENV}/apps/$1.env
        required: false"
}

# _change_email_valid <data> — the mail server. The password is always sent
# along: with only a new address, the old one would go to another server. The
# values go into settings.env, so nothing that means something there.
_change_email_valid() {
  (( ${#1} <= 70000 )) && yq -p json -e '(type == "!!map") and (length == 2) and ((.sealed | type) == "!!str") and ((.values | type) == "!!map") and ((.values | length) == 5)
      and ([.values[] | type] | all_c(. == "!!str"))' <<<"$1" >/dev/null 2>&1 || die "this mail server can't be read"
  _change_email_is "$1" HOST '^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$' || die "that is not a mail server's address, like smtp.example.com"
  _change_email_is "$1" PORT '^([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$' || die "that is not a port. Most mail servers use 587 or 465"
  _change_email_is "$1" USER '^[A-Za-z0-9@._+=/~:-]{1,200}$' || die "the name for the mail server has a space or another character that can't be used"
  _change_email_is "$1" FROM '^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,180}\.[A-Za-z]{2,}$' || die "the sender is not an email address"
  _change_email_is "$1" NAME '^[^ "$\\#`'"'"'[:cntrl:]]([^"$\\#`'"'"'[:cntrl:]]{0,98}[^ "$\\#`'"'"'[:cntrl:]])?$' || die "the sender's name is empty, too long, or has a quote or another character that can't be used"
}
_change_email_is() { KEY="ZITADEL_SMTP_$2" RE="$3" yq -p json -e '.values[strenv(KEY)] // "" | test(strenv(RE))' <<<"$1" >/dev/null 2>&1; }

change_allow() {
  local now level
  _change_valid "$1" "$2" "$3" "$5"
  level="$(panel_level)" || exit 1
  [[ "$level" == manage ]] \
    || die "this server doesn't let panels change components. To allow it, on the server: quarantine panel access manage"
  now="$(date +%s)"
  [[ "$4" =~ ^[0-9]{10}$ ]] || die "the time of the request is missing"
  (( now - $4 <= CHANGE_VALID_S && $4 - now <= 300 )) \
    || die "this request is older than 15 minutes, so nothing was changed. Ask again"
  [[ "$1" != first-save || "$(_github_state)" != saved ]] || die "this server's files are already in git"
  [[ "$1 $2" != "on vpn" || -f "${VPN_DIR}/server.key" ]] \
    || die "the VPN was never installed on this server. Do that once, as root: quarantine vpn install"
  if [[ "$1" == email ]]; then
    # Whoever has the mail server gets the codes for forgotten passwords, also
    # of the admins that a panel may not touch. So a panel sets the first one
    # of a new server, and never replaces one.
    [[ -f "$(_setup_dir)/setup.json" ]] || die "a panel sets the mail server only on a server that was made with 'quarantine setup'"
    now="$(_zitadel mail-get </dev/null)" || die "could not ask Zitadel whether it has a mail server"
    [[ "$now" != '{"on":true}' ]] || die "this server already sends email. Change its mail server in settings.env and secrets.sops.yaml, or on the server"
    [[ "$now" == '{"on":false}' ]] || die "Zitadel did not say whether it has a mail server"
  fi
  [[ "$1" != email ]] || sealed_open zitadel SMTP_PASSWORD "$(yq -p json '.sealed' <<<"$5")" >/dev/null
  if [[ "$1" == secret ]]; then
    sealed_open "$2" "$(yq -p json '.key' <<<"$5")" "$(yq -p json '.sealed' <<<"$5")" >/dev/null
    # shellcheck disable=SC2016 # these are lines for a compose file
    secrets_loaded "$2" || die "'$2' would not get this secret: its compose file must load it, under the service, with
    env_file:
      - path: ../../../environments/\${QUARANTINE_ENV}/apps/$2.env
        required: false"
  fi
  log "allowed: $1 $2${3:+ }$3"
}

# _change_fetch_main — main as it is now, on a server. Prints a ref of its
# own: a deploy may be fetching origin/main right now.
_change_fetch_main() {
  git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" fetch --quiet --no-write-fetch-head --refmap= origin "+refs/heads/main:refs/quarantine/$1" \
    || die "could not ask the repository what is new"
  echo "refs/quarantine/$1"
}

# _change_copy <ref> <file> <KEY> <to> — that file as it is in git. A secrets
# file of an app that doesn't exist yet is made, with an empty KEY: sops can
# only change a value in a file.
_change_copy() {
  local git=(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO") rules
  if "${git[@]}" cat-file -e "$1:$2" 2>/dev/null; then
    "${git[@]}" show "$1:$2" > "$4" || die "could not read $2"
    return
  fi
  [[ "$2" == *.sops.env ]] || die "there is no $2"
  rules="$(dirname "$4")/.sops.yaml"
  "${git[@]}" show "$1:.sops.yaml" > "$rules" || die "there is no .sops.yaml"
  printf '%s=\n' "$3" | sops --config "$rules" -e --input-type dotenv --output-type dotenv --filename-override "$2" /dev/stdin > "$4" 2>/dev/null \
    || die "could not make $2 (does .sops.yaml have a rule for environments/${QUARANTINE_ENV}?)"
  rm -f "${rules:?}"
}

# _change_put <file> <where> — the value, as JSON, comes in on stdin, and
# sops's errors are dropped: neither a process list nor a log may show it.
_change_put() {
  local -a type=()
  [[ "$1" != *.env ]] || type=(--input-type dotenv --output-type dotenv)
  SOPS_AGE_KEY_FILE="$(age_key_path "$QUARANTINE_ENV")" sops set --value-stdin "${type[@]}" "$1" "$2" >/dev/null 2>&1
}

# _change_unprepare <folder> — nothing half done stays there.
_change_unprepare() { rm -f "${1:?}/${_CHANGE_NEW:?}" "${1:?}/${_CHANGE_SECRETS:?}"; }

change_prepare() {
  local action="$1" app="$2" folder="$3" data="$4" key value ref file
  [[ "$action" == secret || "$action" == machine-add || "$action" == email || "$action" == first-save ]] || die "'${action}' needs no preparing"
  _change_valid "$action" "$app" "" "$data"
  if [[ "$action" == first-save ]]; then _change_prepare_first "$folder"; return; fi
  mkdir -p "$folder" && _change_unprepare "$folder" || die "could not write to ${folder}"
  ref="$(_change_fetch_main prepare)" || exit 1
  if [[ "$action" == email ]]; then _change_prepare_email "$folder" "$data" "$ref"; return; fi
  file="environments/${QUARANTINE_ENV}/apps/${app}.sops.env"
  if [[ "$action" == machine-add ]]; then _change_prepare_machine "$app" "$folder" "$data" "$ref" "$file"; return; fi
  key="$(yq -p json '.key' <<<"$data")"
  value="$(sealed_open "$app" "$key" "$(yq -p json '.sealed' <<<"$data")")" || exit 1
  _change_copy "$ref" "$file" "$key" "${folder}/${_CHANGE_NEW}"
  _change_put "${folder}/${_CHANGE_NEW}" "[\"${key}\"]" <<<"$value" || { _change_unprepare "$folder"; die "could not put the secret into ${file}"; }
  log "prepared ${file}"
}

# _change_prepare_email <folder> <data> <ref> — first a real message, to this
# server's owner: a mail server that doesn't work never gets into git.
_change_prepare_email() {
  local value json out file="environments/${QUARANTINE_ENV}/${_CHANGE_SECRETS}"
  value="$(sealed_open zitadel SMTP_PASSWORD "$(yq -p json '.sealed' <<<"$2")")" || exit 1
  json="$(VALUE="$value" TO="$ACME_EMAIL" yq -p json -o json -I0 '.values as $v | {"host": $v.ZITADEL_SMTP_HOST, "port": $v.ZITADEL_SMTP_PORT, "user": $v.ZITADEL_SMTP_USER, "from": $v.ZITADEL_SMTP_FROM, "name": $v.ZITADEL_SMTP_NAME,
    "password": (strenv(VALUE) | @jsond), "to": strenv(TO)}' <<<"$2")" || die "this mail server can't be read"
  out="$(_zitadel smtp-try <<<"$json")" || die "$(smtp_reason "$(yq -p json '.code // ""' <<<"$out" 2>/dev/null)"), so nothing was changed"
  _change_copy "$3" "$file" "" "$1/${_CHANGE_SECRETS}"
  _change_put "$1/${_CHANGE_SECRETS}" '["core"]["smtp"]["password"]' <<<"$value" || { _change_unprepare "$1"; die "could not put the password into ${file}"; }
  log "sent a test message, and prepared ${file}"
}

# The two lines in the app's file, as `quarantine machine onboard
# --deliver-to` names them.
_change_machine_keys() { local var; var="$(tr '[:lower:]-' '[:upper:]_' <<<"$1")"; echo "MACHINE_CLIENT_ID_${var} MACHINE_CLIENT_SECRET_${var}"; }

# _change_prepare_machine <app> <folder> <data> <ref> <app's file> — first
# everything that can go wrong, then the account.
_change_prepare_machine() {
  local app="$1" folder="$2" data="$3" name id_key secret_key made code user_id now
  name="$(yq -p json '.name' <<<"$data")"
  read -r id_key secret_key <<<"$(_change_machine_keys "$name")"
  _change_copy "$4" "environments/${QUARANTINE_ENV}/${_CHANGE_SECRETS}" "" "${folder}/${_CHANGE_SECRETS}"
  if [[ "$app" != zitadel ]]; then
    _change_copy "$4" "$5" "$id_key" "${folder}/${_CHANGE_NEW}"
    now="$(SOPS_AGE_KEY_FILE="$(age_key_path "$QUARANTINE_ENV")" sops -d --input-type dotenv --output-type dotenv "${folder}/${_CHANGE_NEW}" 2>/dev/null)" || die "could not open $5"
    now="$(sed -n "s/^${id_key}=//p" <<<"$now")"
    # a.b and a-b share one variable: never replace another's password.
    [[ -z "$now" || "$now" == "$name" ]] || { _change_unprepare "$folder"; die "${app} already uses the machine user '${now}', whose variable has the same name. Choose another name"; }
  fi
  if ! made="$(_zitadel machine-make <<<"$data")"; then
    _change_unprepare "$folder"
    code="$(yq -p json '.code // ""' <<<"$made" 2>/dev/null)" || code=""
    case "$code" in
      exists) die "there is a machine user named '${name}' already. Remove it first, or choose another name" ;;
      unknown_role) die "$(yq -p json '.app' <<<"$data") has no role $(yq -p json '.role' <<<"$data") any more" ;;
      *) die "the machine user was not made" ;;
    esac
  fi
  user_id="$(yq -p json '.user_id' <<<"$made")"
  if ! _change_machine_put "$app" "$folder" "$name" "$made"; then
    _change_unprepare "$folder"
    printf '{"user_id":"%s","name":"%s"}' "$user_id" "$name" | _zitadel machine-drop >/dev/null || die "could not save the password of '${name}', nor delete it again. Remove it first"
    die "could not save the password of '${name}', so it was deleted again"
  fi
  log "made the machine user ${name}"
}
_change_machine_put() {
  local id_key secret_key secret
  read -r id_key secret_key <<<"$(_change_machine_keys "$3")"
  secret="$(yq -p json -o json -I0 -e '.secret | select(type == "!!str" and length >= 16)' <<<"$4" 2>/dev/null)" || return 1
  _change_put "$2/${_CHANGE_SECRETS}" "[\"machines\"][\"$3\"][\"client_secret\"]" <<<"$secret" || return 1
  [[ "$1" != zitadel ]] || return 0
  _change_put "$2/${_CHANGE_NEW}" "[\"${id_key}\"]" <<<"\"$3\"" && _change_put "$2/${_CHANGE_NEW}" "[\"${secret_key}\"]" <<<"$secret"
}

# --- in a clone of the organization's repository -----------------------------

# _change_env_new <new> <now> <secrets.sops.yaml> <KEY>... — may the app's
# secrets file that a server prepared (new) replace the one in git (now, which
# may not exist)? Only these keys may differ, and they must be encrypted. A
# server that was broken into can't use this for anything else. Dies if not.
_change_env_new() {
  local new="$1" now="$2" people="$3" key keys rest
  shift 3
  [[ -f "$new" ]] || die "there is no new secrets file"
  (( $(wc -c < "$new") <= 1000000 )) || die "the secrets file is too big"
  for key in "$@"; do
    [[ "$(grep -c "^${key}=" "$new")" == 1 ]] && LC_ALL=C grep -qE "^${key}=ENC\\[AES256_GCM,data:[A-Za-z0-9+/=]+,iv:[A-Za-z0-9+/=]+,tag:[A-Za-z0-9+/=]+,type:str\\]\$" "$new" \
      || die "the new value of ${key} is not encrypted"
  done
  # sops writes these three again each time.
  keys="^($(IFS='|'; echo "$*")|sops_(mac|lastmodified|version))="
  rest="$(grep -vE "$keys" "$new")" || true
  if [[ -f "$now" ]]; then
    [[ "$rest" == "$(grep -vE "$keys" "$now")" ]] || die "something else in the app's secrets file is not as in git. If someone just changed it, try again"
    return 0
  fi
  [[ -z "$(grep -vE '^sops_(unencrypted_suffix=_unencrypted|age__list_[0-9]+__map_(enc|recipient)=.*)$' <<<"$rest")" ]] || die "something else is in the app's new secrets file"
  [[ "$(sed -nE 's/^sops_age__list_[0-9]+__map_recipient=//p' <<<"$rest" | sort)" == "$(yq '.sops.age[].recipient' "$people" | sort)" ]] \
    || die "the app's new secrets file is encrypted for someone else than secrets.sops.yaml"
}

# _change_undo_file <file> <change id> — that file as it was before the change.
_change_undo_file() {
  local commit now before
  # GitHub's checkout has only the newest commit.
  [[ "$(_change_git rev-parse --is-shallow-repository)" != true ]] || _change_git fetch --quiet --unshallow origin main || die "could not read the repository"
  commit="$(_change_git log -n 1 --format=%H --fixed-strings --grep="Change-Id: $2" HEAD -- "$1")" || die "could not read the repository"
  [[ -n "$commit" ]] || die "that change is not in git, so there is nothing to undo"
  now="$(_change_git rev-parse --verify --quiet "HEAD:$1" || true)"
  before="$(_change_git rev-parse --verify --quiet "${commit}^:$1" || true)"
  [[ "$now" != "$before" ]] || return 0
  [[ "$now" == "$(_change_git rev-parse --verify --quiet "${commit}:$1" || true)" ]] || die "the app's secrets file changed since, so it was not put back. Type the old value instead"
  if [[ -n "$before" ]]; then _change_git show "$before" > "${QUARANTINE_REPO}/$1"; else rm "${QUARANTINE_REPO}/$1"; fi
}

# _change_is_on <app> <manifest>
_change_is_on() {
  [[ "$(NAME="$1" yq '[(.apps // [])[] | select(.name == strenv(NAME))] | length' "$2")" != 0 ]]
}

# _change_edit <action> <app> <version> <manifest>
_change_edit() {
  local key; key="$(_change_switch "$2")"
  if [[ -n "$key" ]]; then
    # Never on and to be turned off: nothing to write.
    [[ "$1" == on || "$(KEY="$key" yq '.[strenv(KEY)]' "$4")" != null ]] || return 0
    KEY="$key" ON="$([[ "$1" == on ]] && echo true || echo false)" yq -i '.[strenv(KEY)] = env(ON)' "$4"
    return
  fi
  # An own app's entry stays, or its next deploy would turn it on again. Its
  # version is not this change's business.
  if [[ "$(change_lock "$2")" == own ]]; then
    _app_set_stopped "$([[ "$1" == off ]] && echo stop || echo start)" "$2" "$4"
    return
  fi
  case "$1" in
    off) NAME="$2" yq -i 'del(.apps[] | select(.name == strenv(NAME)))' "$4" ;;
    *)
      [[ "$1" != on ]] || _app_set_stopped start "$2" "$4" || return 1
      if ! _change_is_on "$2" "$4"; then
        [[ "$1" == on ]] || die "'$2' is off; turn it on first"
        NAME="$2" yq -i '.apps += [{"name": strenv(NAME)}]' "$4" || return 1
      fi
      if [[ -n "$3" ]]; then
        NAME="$2" VERSION="$3" yq -i '(.apps[] | select(.name == strenv(NAME)) | .version) = strenv(VERSION)' "$4"
      elif [[ "$1" == version ]]; then
        NAME="$2" yq -i 'del(.apps[] | select(.name == strenv(NAME)) | .version)' "$4"
      fi ;;
  esac
}

# _change_edit_set <app> <data> <environment's folder>
_change_edit_set() {
  local declared entry key value null manifest
  declared="$(settings_of "$1")" || return 1
  while read -r entry; do
    { read -r key; read -r null; read -r value; } < <(yq -p json -r '.key, .value == null, .value // ""' <<<"$entry")
    manifest="$(KEY="$key" yq -p json '.[] | select(.key == strenv(KEY)) | .manifest' <<<"$declared")"
    case "${manifest} ${null}" in
      "true true") KEY="$key" yq -i 'del(.[strenv(KEY)])' "$3/manifest.yaml" ;;
      "true false") KEY="$key" ON="$value" yq -i '.[strenv(KEY)] = env(ON)' "$3/manifest.yaml" ;;
      "false true") settings_unset "$3/settings.env" "$key" ;;
      *) settings_set "$3/settings.env" "$key" "$value" ;;
    esac || return 1
  done < <(yq -p json -o json -I0 '.values | to_entries | .[]' <<<"$2")
  [[ "$1" != postgres ]] || _change_postgres_fits "$3/settings.env"
}

# Two settings that only make sense together: a cache as big as the memory
# limit gets Postgres stopped, and with it every app.
_change_postgres_fits() {
  local key value
  local -a mb=()
  for key in POSTGRES_SHARED_BUFFERS POSTGRES_MEM_LIMIT; do
    value="$(cat "$1" "${QUARANTINE_CORE}/defaults.env" 2>/dev/null | sed -n "s/^${key}=//p" | head -n 1)"
    [[ "$value" =~ ^([0-9]+)([mMgG])[bB]?$ ]] || return 0 # written by hand, in another way
    if [[ "${BASH_REMATCH[2]}" == [gG] ]]; then mb+=($(( BASH_REMATCH[1] * 1024 ))); else mb+=("${BASH_REMATCH[1]}"); fi
  done
  (( mb[0] * 2 <= mb[1] )) || die "Postgres's cache can be at most half of its memory limit (${mb[1]} MB now)"
}

# _change_image <app> <version> — the image this version would run.
_change_image() {
  local file var image
  file="${QUARANTINE_CORE}/$(catalog_field "$1" compose_path)"
  var="$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')_VERSION"
  image="$(grep -oE "image:[[:space:]]*[^[:space:]]+\\\$\{${var}:-[^}]+\}" "$file" | head -n 1 | sed -E 's/^image:[[:space:]]*//')"
  [[ -n "$image" ]] || die "the version of '$1' can't be changed: the platform decides it"
  printf '%s\n' "${image%%\$\{*}$2"
}

_change_git() { git -C "$QUARANTINE_REPO" "$@"; }

# _change_push <subject> <id or ""> <file...> — commits these files. Fails when
# someone else pushed in the meantime.
_change_push() {
  local -a message=(-m "$1")
  [[ -z "$2" ]] || message+=(-m "Change-Id: $2")
  shift 2
  _change_git add -- "$@" || die "could not commit"
  _change_git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit --quiet "${message[@]}" || die "could not commit"
  _change_git push --quiet origin HEAD:main
}

# _change_newest — main as it is now, without anything left from a try before.
_change_newest() {
  _change_git fetch --quiet origin main || die "could not read the repository"
  _change_git checkout --quiet --force --detach FETCH_HEAD || die "could not read the repository"
}

change_write() {
  local env="$1" action="$2" app="$3" version="$4" expect="$5" data="$6" id="$7" prepared="$8" file="environments/$1/manifest.yaml" subject try head needs compose image
  local -a files=("$file")
  local key="" keys="" secrets="environments/$1/apps/$3.sops.env"
  [[ -z "$id" || "$id" =~ $_CHANGE_ID_RE ]] || die "that is not the id of the change"
  QUARANTINE_ENV="$env"
  if [[ "$action" == first-save ]]; then
    _change_valid "$action" "$app" "$version" "$data"
    _change_write_first "$env" "$id" "$prepared"
    return
  fi
  for ((try = 1; try <= CHANGE_TRIES; try++)); do
    _change_newest
    head="$(_change_git rev-parse HEAD)"
    [[ -z "$expect" || "$head" == "$expect" ]] \
      || die "something was merged since you looked at the list, so nothing was changed. Look at it again"
    [[ -f "${QUARANTINE_REPO}/${file}" ]] || die "there is no ${file}"
    unset QUARANTINE_CATALOG_FILE # read again: it is another commit now
    catalog_init "$QUARANTINE_CORE" "$QUARANTINE_REPO"
    _change_valid "$action" "$app" "$version" "$data"
    if [[ "$action" == on || "$action" == version ]] && [[ -z "$(_change_switch "$app")" ]]; then
      needs="$(APP="$app" yq '.apps[] | select(.name == strenv(APP)) | .needs_bucket // false' "$(catalog_file "$QUARANTINE_CORE" "$QUARANTINE_REPO")")"
      [[ "$needs" != true ]] || { _change_is_on garage "${QUARANTINE_REPO}/${file}" && ! app_stopped "${QUARANTINE_REPO}/${file}" garage; } \
        || die "'${app}' keeps files, so it needs Garage: turn that on first"
      # Without its line there, it would run nothing, and say nothing.
      compose="${QUARANTINE_REPO}/environments/${env}/compose.yaml"
      [[ ! -f "$compose" ]] || _env_includes "$compose" "${QUARANTINE_REPO}/$(catalog_field "$app" compose_path)" \
        || die "environments/${env}/compose.yaml is written by hand and does not include '${app}'; add it there"
    fi
    case "$action" in
      on) subject="Turn on ${app} on ${env}" ;;
      off) subject="Turn off ${app} on ${env}" ;;
      version) if [[ -n "$version" ]]; then subject="Run ${app} ${version} on ${env}"; else subject="Run the default version of ${app} on ${env}"; fi ;;
      set) subject="Change the settings of ${app} on ${env}" ;;
      machine-add) key="$(yq -p json '.name' <<<"$data")"; keys="$(_change_machine_keys "$key")"; subject="Add the machine user ${key} on ${env}" ;;
      email) subject="Set the mail server of ${env}" ;;
      secret*) key="$(yq -p json '.key' <<<"$data")"; files=("$secrets")
        if [[ "$action" == secret ]]; then subject="Set the secret ${key} of ${app} on ${env}"; else subject="Put back the secret ${key} of ${app} on ${env}"; fi ;;
    esac
    if [[ "$action" == set ]]; then
      files=("$file" "environments/${env}/settings.env")
      [[ -f "${QUARANTINE_REPO}/${files[1]}" ]] || : > "${QUARANTINE_REPO}/${files[1]}"
      _change_edit_set "$app" "$data" "${QUARANTINE_REPO}/environments/${env}" || die "could not change the settings"
    elif [[ "$action" == secret ]]; then
      _change_env_new "${prepared}/${_CHANGE_NEW}" "${QUARANTINE_REPO}/${secrets}" "${QUARANTINE_REPO}/environments/${env}/${_CHANGE_SECRETS}" "$key"
      mkdir -p "$(dirname "${QUARANTINE_REPO}/${secrets}")" && cat "${prepared}/${_CHANGE_NEW}" > "${QUARANTINE_REPO}/${secrets}" || die "could not write ${secrets}"
    elif [[ "$action" == machine-add ]]; then
      files=("environments/${env}/${_CHANGE_SECRETS}")
      _change_secrets_one "${prepared}/${_CHANGE_SECRETS}" "${QUARANTINE_REPO}/${files[0]}" "[\"machines\",\"${key}\",\"client_secret\"]"
      cat "${prepared}/${_CHANGE_SECRETS}" > "${QUARANTINE_REPO}/${files[0]}" || die "could not write ${files[0]}"
      if [[ "$app" != zitadel ]]; then
        files+=("$secrets")
        # shellcheck disable=SC2086 # two words on purpose
        _change_env_new "${prepared}/${_CHANGE_NEW}" "${QUARANTINE_REPO}/${secrets}" "${QUARANTINE_REPO}/${files[0]}" $keys
        mkdir -p "$(dirname "${QUARANTINE_REPO}/${secrets}")" && cat "${prepared}/${_CHANGE_NEW}" > "${QUARANTINE_REPO}/${secrets}" || die "could not write ${secrets}"
      fi
    elif [[ "$action" == email ]]; then
      files=("environments/${env}/${_CHANGE_SECRETS}" "environments/${env}/settings.env")
      _change_secrets_one "${prepared}/${_CHANGE_SECRETS}" "${QUARANTINE_REPO}/${files[0]}" '["core","smtp","password"]'
      cat "${prepared}/${_CHANGE_SECRETS}" > "${QUARANTINE_REPO}/${files[0]}" || die "could not write ${files[0]}"
      for key in "${_SMTP_KEYS[@]}"; do settings_set "${QUARANTINE_REPO}/${files[1]}" "$key" "$(KEY="$key" yq -p json '.values[strenv(KEY)]' <<<"$data")"; done
    elif [[ "$action" == secret-undo ]]; then
      _change_undo_file "$secrets" "$(yq -p json '.change' <<<"$data")"
    else
      _change_edit "$action" "$app" "$version" "${QUARANTINE_REPO}/${file}" || die "could not change ${file}"
    fi
    if [[ -z "$(_change_git status --porcelain -- "${files[@]}")" ]]; then
      # Also when this step is repeated: go on to the deploy.
      log "git already says so"
      printf '%s\n' "$head"
      return 0
    fi
    if (( try == 1 )); then
      if [[ -n "$version" && "$(change_lock "$app")" != own ]]; then
        image="$(_change_image "$app" "$version")" || exit 1
        docker manifest inspect "$image" >/dev/null 2>&1 || die "there is no image ${image}"
      fi
    fi
    check_org "$QUARANTINE_CORE" "$QUARANTINE_REPO" "$env" >&2 || die "the platform can't run this, so nothing was changed"
    if _change_push "$subject" "$id" "${files[@]}"; then
      log "$subject"
      _change_git rev-parse HEAD
      return 0
    fi
    warn "could not push (try ${try}); looking at what is there now"
  done
  die "could not write to the repository. If its main branch is protected, let GitHub Actions push to it"
}

# --- a new server: its own files go to git for the first time ------------------
# `quarantine setup` made them on the server. Only these four leave it, and
# its rule in .sops.yaml is made again from the key that its secrets name.

_change_first_name() { if [[ "$1" == gitignore ]]; then echo .gitignore; else echo "$1"; fi; } # GitHub's artifacts leave out hidden files
_CHANGE_FIRST=(gitignore manifest.yaml settings.env secrets.sops.yaml)

_change_prepare_first() {
  local file dir="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}"
  mkdir -p "$1" || die "could not write to $1"
  for file in "${_CHANGE_FIRST[@]}"; do
    cp "${dir}/$(_change_first_name "$file")" "$1/${file}" || die "could not copy environments/${QUARANTINE_ENV}/$(_change_first_name "$file")"
  done
}

# _change_first_ok <folder> — they come from a server, so nothing in them is
# trusted. Dies if something is wrong. Prints the server's public key.
_change_first_ok() {
  local file keys
  for file in "${_CHANGE_FIRST[@]}"; do
    [[ -f "$1/${file}" && ! -L "$1/${file}" ]] || die "$(_change_first_name "$file") is missing"
    (( $(wc -c < "$1/${file}") <= 1000000 )) || die "$(_change_first_name "$file") is too big"
  done
  keys="$(_change_values "$1/secrets.sops.yaml")" && [[ -n "$keys" ]] || die "secrets.sops.yaml can't be read"
  ! cut -f2- <<<"$keys" | grep -vE '^(ENC\[AES256_GCM,data:[^]]*\])?$' >/dev/null || die "secrets.sops.yaml has a value that is not encrypted"
  keys="$(yq -o json -I0 '[(.sops.age // [])[].recipient, (.sops | to_entries | .[] | select((.value | type) == "!!seq" and .key != "age" and (.value | length) > 0) | .key)]' "$1/secrets.sops.yaml")"
  [[ "$keys" =~ ^\[\"(age1[a-z0-9]{50,80})\"\]$ ]] || die "secrets.sops.yaml is encrypted for more than one key, or for none"
  keys="${BASH_REMATCH[1]}"
  for file in gitignore manifest.yaml settings.env; do
    ! _change_looks_secret "$1/${file}" || die "$(_change_first_name "$file") has something that looks like a secret, so nothing was saved. Secrets belong in secrets.sops.yaml"
  done
  printf '%s\n' "$keys"
}

# A known kind of key, a setting with such a name, or a long random word.
_change_looks_secret() {
  grep -qE 'AGE-SECRET-KEY-|-----BEGIN|gh[a-z]_[A-Za-z0-9]{20}|github_pat_|^[A-Z0-9_]*(PASSWORD|SECRET|TOKEN|PRIVATE_KEY|API_KEY)=.' "$1" \
    || grep -oE '[A-Za-z0-9_-]{32,}' "$1" | grep '[a-z]' | grep '[A-Z]' | grep -q '[0-9]'
}

# _change_first_same <folder> <env> <public key> — git has exactly these: a
# run before this one saved them, and its deploy never began.
_change_first_same() {
  local file dir="${QUARANTINE_REPO}/environments/$2"
  for file in "${_CHANGE_FIRST[@]}"; do
    cmp -s "$1/${file}" "${dir}/$(_change_first_name "$file")" || return 1
  done
  [[ "$(RE="environments/$2/.*" yq '[(.creation_rules // [])[] | select(.path_regex == strenv(RE)) | .age] | join(" ")' "${QUARANTINE_REPO}/.sops.yaml")" == "$3" ]]
}

_change_write_first() {
  local env="$1" id="$2" from="$3" dir="environments/$1" recipient file try
  recipient="$(_change_first_ok "$from")" || exit 1
  for ((try = 1; try <= CHANGE_TRIES; try++)); do
    _change_newest
    _change_git clean -ffdq -- "$dir" # from a try before
    if [[ -e "${QUARANTINE_REPO}/${dir}" ]]; then
      _change_first_same "$from" "$env" "$recipient" || die "the repository already has a server named ${env}"
      log "the files of ${env} are in git already; going on with the deploy"
      _change_git rev-parse HEAD
      return 0
    fi
    mkdir -p "${QUARANTINE_REPO}/${dir}" || die "could not write ${dir}"
    for file in "${_CHANGE_FIRST[@]}"; do
      cat "${from}/${file}" > "${QUARANTINE_REPO}/${dir}/$(_change_first_name "$file")" || die "could not write ${dir}"
    done
    ensure_sops_rule "$QUARANTINE_REPO" "$env" "$recipient"
    unset QUARANTINE_CATALOG_FILE
    check_org "$QUARANTINE_CORE" "$QUARANTINE_REPO" "$env" >&2 || die "the platform can't run this, so nothing was changed"
    if _change_push "Save the files of ${env}" "$id" .sops.yaml "$dir"; then
      log "saved the files of ${env}"
      _change_git rev-parse HEAD
      return 0
    fi
    warn "could not push (try ${try}); looking at what is there now"
  done
  die "could not write to the repository. If its main branch is protected, let GitHub Actions push to it"
}

# --- secrets that a server generated -------------------------------------------

change_unsaved() {
  local file="environments/${QUARANTINE_ENV}/${_CHANGE_SECRETS}"
  _change_git update-index -q --refresh || true
  if ! _change_git cat-file -e "HEAD:${file}" 2>/dev/null || _change_git diff --quiet HEAD -- "$file"; then
    echo false
    return 0
  fi
  mkdir -p "$1" && cp "${QUARANTINE_REPO}/${file}" "$1/new.yaml" \
    || die "could not copy ${file}"
  echo true
}

# _change_values <file> — one line for each secret: its path, a tab, its value.
_change_values() {
  yq -r 'del(.sops) | .. | select(kind == "scalar") | (path | @json) + "	" + (. | tostring)' "$1" | LC_ALL=C sort
}
# _change_keys <file> — who can decrypt it, without what changes on each save.
_change_keys() { yq -o json -I0 '.sops | del(.mac, .lastmodified, .version) | sort_keys(..)' "$1"; }

# _change_secrets_new <new> <now> — may the server's file (new) replace the
# one in git (now)? Dies if not; returns 1 if it has nothing that git lacks.
# The file comes from a server, so nothing in it is trusted. A server only
# adds secrets: one that was broken into could else replace another's.
_change_secrets_new() {
  local new now wrong
  (( $(wc -c < "$1") <= 1000000 )) || die "the secrets file is too big"
  new="$(_change_values "$1")" && [[ -n "$new" ]] || die "the secrets file can't be read"
  now="$(_change_values "$2")" || die "the secrets file in git can't be read"
  wrong="$(cut -f2- <<<"$new" | grep -cvE '^(ENC\[AES256_GCM,data:[^]]*\])?$')" || true
  [[ "$wrong" == 0 ]] || die "the secrets file has a value that is not encrypted"
  [[ "$(_change_keys "$1")" == "$(_change_keys "$2")" ]] || die "the secrets file is encrypted for someone else than the one in git"
  # One line for each secret that differs: what is wrong, and its path.
  wrong="$(awk -F'\t' '
    NR == FNR { now[$1] = $2; next }
    { seen[$1] }
    !($1 in now) || (now[$1] == "" && $2 != "") { print "new\t" $1; next }
    now[$1] != $2 { print "other\t" $1 }
    END { for (path in now) if (!(path in seen)) print "lacks\t" path }
  ' <(printf '%s\n' "$now") <(printf '%s\n' "$new"))" || die "could not compare the secrets"
  now="$(awk -F'\t' '$1 == "other" { print $2; exit }' <<<"$wrong")"
  [[ -z "$now" ]] || die "${now} on the server is not the one in git. If someone changed it there on purpose, commit it through a pull request"
  grep -c '^new' <<<"$wrong" >/dev/null || return 1
  now="$(awk -F'\t' '$1 == "lacks" { print $2; exit }' <<<"$wrong")"
  [[ -z "$now" ]] || die "the server's secrets file lacks ${now}, which git has. Bring them together through a pull request"
}

# _change_secrets_one <new> <now> <path as JSON> — may the file that a server
# prepared (new) replace the one in git (now)? Only this one value may differ,
# and it must be encrypted. Dies if not.
_change_secrets_one() {
  local new now
  [[ -f "$1" ]] || die "there is no new secrets file"
  (( $(wc -c < "$1") <= 1000000 )) || die "the secrets file is too big"
  new="$(_change_values "$1")" && now="$(_change_values "$2")" || die "the secrets file can't be read"
  [[ "$(WHERE="$3" awk -F'\t' '$1 == ENVIRON["WHERE"] { print $2 }' <<<"$new")" =~ ^ENC\[AES256_GCM,data:[^]]+\]$ ]] || die "the new password is not encrypted"
  [[ "$(WHERE="$3" awk -F'\t' '$1 != ENVIRON["WHERE"]' <<<"$new")" == "$(WHERE="$3" awk -F'\t' '$1 != ENVIRON["WHERE"]' <<<"$now")" ]] \
    || die "something else in the secrets file is not as in git. If someone just changed it, try again"
  [[ "$(_change_keys "$1")" == "$(_change_keys "$2")" ]] || die "the secrets file is encrypted for someone else than the one in git"
}

change_save() {
  local env="$1" from="$2" file="environments/$1/${_CHANGE_SECRETS}" try
  [[ -f "$from/new.yaml" ]] || die "no secrets file in ${from}"
  for ((try = 1; try <= CHANGE_TRIES; try++)); do
    _change_newest
    [[ -f "${QUARANTINE_REPO}/${file}" ]] || die "there is no ${file}"
    _change_secrets_new "$from/new.yaml" "${QUARANTINE_REPO}/${file}" || { log "git already has these secrets"; return 0; }
    cat "$from/new.yaml" > "${QUARANTINE_REPO}/${file}"
    if _change_push "Save the secrets that ${env} generated" "" "$file"; then log "saved the secrets of ${env}"; return 0; fi
    warn "could not push (try ${try}); looking at what is there now"
  done
  die "could not write to the repository. If its main branch is protected, let GitHub Actions push to it"
}

# --- what a deploy would bring -------------------------------------------------

change_pending() {
  local ref list
  ref="$(_change_fetch_main pending)" || exit 1
  list="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" log --first-parent -n 51 --format='%H %s' "HEAD..${ref}")" || die "could not read the commits"
  BASE="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" rev-parse HEAD)" \
  TIP="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" rev-parse "$ref")" LIST="$list" yq -n -o json -I0 '
    (strenv(LIST) | split("\n") | map(select(. != ""))) as $all
    | {"base": strenv(BASE), "head": strenv(TIP), "more": ($all | length > 50),
       "commits": ($all | .[0:50] | map({"sha": sub(" .*", ""), "title": (sub("^[0-9a-f]+ ", "") | .[0:200])}))}'
}
