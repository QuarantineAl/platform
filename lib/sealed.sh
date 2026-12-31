# shellcheck shell=bash
# lib/sealed.sh — a secret on its way from the web panel to an app's file
# (environments/<env>/apps/<app>.sops.env, see lib/appenv.sh).
#
# The browser encrypts it with age, for this server's public key. The panel,
# its database and GitHub pass it on and can't open it. Inside is:
#   {"app": "billing", "key": "BILLING_API_KEY", "environment": "dev",
#    "at": <seconds since 1970>, "value": "<the secret>"}
# so that it is good for one place only, and not for long.
#
# Needs lib/common.sh, lib/catalog.sh and lib/settings.sh sourced first.
#
#   sealed_recipient                  this server's public key
#   sealed_open <app> <KEY> <sealed>  checks it and prints the value, as a
#                                     JSON string. No error names the value.
#   secrets_now <app>                 the declared secrets, as JSON:
#                                     {key, title, help, set}
#   secrets_loaded <app>              fails when the app's compose file does
#                                     not load the app's secrets file

SEALED_VALID_S=900

sealed_recipient() { age-keygen -y "$(age_key_path "$QUARANTINE_ENV")"; }

sealed_open() {
  local plain bare app key environment at now
  (( ${#3} <= 60000 )) && [[ "$3" =~ ^[A-Za-z0-9+/]+=*$ ]] || die "the secret can't be read"
  plain="$(base64 -d <<<"$3" 2>/dev/null | age -d -i "$(age_key_path "$QUARANTINE_ENV")" 2>/dev/null)" \
    || die "the secret can't be opened: it was encrypted for another server"
  yq -p json -e '(type == "!!map") and ((.value | type) == "!!str") and ((.at | type) == "!!int")' <<<"$plain" >/dev/null 2>&1 || die "the secret can't be read"
  { read -r app; read -r key; read -r environment; read -r at; } < <(yq -p json -r '.app, .key, .environment, .at' <<<"$plain")
  [[ "$app $key $environment" == "$1 $2 $QUARANTINE_ENV" ]] || die "the secret was encrypted for something else than $2 of $1 on ${QUARANTINE_ENV}"
  now="$(date +%s)"
  [[ "$at" =~ ^[0-9]{10}$ ]] && (( now - at <= SEALED_VALID_S && at - now <= 300 )) || die "the secret was sent more than 15 minutes ago. Type it again"
  plain="$(yq -p json -o json -I0 '.value' <<<"$plain")"
  bare="${plain//\\\\/}" # without escaped backslashes: what is left of \r and \u0001 are control characters
  # sops writes a line break as \n, so a \n that someone typed would come out
  # as a line break.
  if (( ${#plain} < 3 || ${#plain} > 40000 )) || [[ "$plain" == *'\\n'* || "$plain" == *$'\x7f'* || "$bare" =~ \\([rbf]|u00[01]) ]]; then
    die "this can't be saved as a secret: it is empty, too long, or has a \\n or another character that this file can't hold"
  fi
  printf '%s\n' "$plain"
}

_secrets_file() { printf '%s/environments/%s/apps/%s.sops.env' "$QUARANTINE_REPO" "$QUARANTINE_ENV" "$1"; }

secrets_now() {
  local list file set=""
  list="$(settings_of "$1")" || return 1
  file="$(_secrets_file "$1")"
  [[ ! -f "$file" ]] || set="$(sed -nE 's/^([A-Z][A-Z0-9_]*)=.+/\1/p' "$file")"
  SET="$set" yq -p json -o json -I0 '(strenv(SET) | split("\n")) as $set
    | map(select(.type == "secret")) | map(. as $s | {"key": .key, "title": .title, "help": .help, "set": ([$set[] | select(. == $s.key)] | length > 0)})' <<<"$list"
}

secrets_loaded() {
  local path
  path="$(catalog_field "$1" compose_path)" || return 1
  [[ -n "$path" ]] || return 1
  [[ "$path" == /* ]] || { [[ -f "${QUARANTINE_REPO}/${path}" ]] && path="${QUARANTINE_REPO}/${path}" || path="${QUARANTINE_CORE}/${path}"; }
  grep -vE '^[[:space:]]*#' "$path" | grep -E "apps/$1(\\$\{QUARANTINE_PREVIEW[^}]*\})?\.env" >/dev/null
}
