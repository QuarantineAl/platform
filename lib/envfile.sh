# shellcheck shell=bash
# lib/envfile.sh — environments/<env>/settings.env, the organization's own
# plain (non-secret) settings, such as ORG_NAME for the GitHub runners.
#
# settings.env is a list of KEY=value lines. Nothing else is allowed (no
# `export`, no spaces around `=`, no Windows line endings), so a typo stops
# `quarantine start` instead of quietly doing the wrong thing.
#
# Needs lib/common.sh (die) sourced first.
#
#   envfile_defaults <defaults_file> <target_env>
#                     checks the core's defaults.env, then writes its lines
#                     to the start of the generated .env.
#   envfile_append <source> <target_env> <label> [<defaults_file>]
#                     checks <source>, then appends its lines to the
#                     generated .env. <label> is the name used in errors.
#                     A key listed in <defaults_file> may be changed: its
#                     old line is dropped, so the key is written once.
#   settings_set <file> <KEY> <value>
#                     sets one KEY=value line, keeping everything else.
#
# The names of the keys `quarantine start` writes into .env itself (one
# place, used by generate_env_file in bin/quarantine and by `quarantine
# check`):
#   app_env_var <app>  an app name as part of a variable name:
#                     uptime-kuma -> UPTIME_KUMA.
#   env_oidc_apps <catalog> / env_bucket_apps <catalog>
#                     catalog apps with needs_oidc / needs_bucket, one per line.
#   env_generated_secrets <catalog> <manifest>
#                     "app|key|env|generator" for each generated_secrets
#                     entry of the manifest's apps (env is empty when the
#                     entry has none). Read it with IFS='|': a tab would
#                     merge an empty field into the next.
#   env_pinned_versions <manifest>
#                     "<APP>_VERSION<TAB>version" for each manifest app with
#                     a version. A missing or empty version is not pinned.
#   platform_env_keys <catalog> <manifest>
#                     every key name above, plus PLATFORM_FIXED_ENV_KEYS.
#   settings_check <defaults_file> <settings_file> <label> <catalog> <manifest> <scratch_file>
#                     checks settings.env without secrets: the same rule as
#                     `quarantine start`, against dummy platform values.

_ENVFILE_LINE_RE='^[A-Z][A-Z0-9_]*=.*$'
_ENVFILE_KEY_RE='^[A-Z][A-Z0-9_]*$'

envfile_defaults() {
  local src="$1" target="$2" line n=0
  [[ -f "$src" ]] || die "${src} is missing; it ships with the core"
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == *$'\r'* || ! "$line" =~ $_ENVFILE_LINE_RE ]]; then
      die "defaults.env:${n}: expected KEY=value"
    fi
    printf '%s\n' "$line" >> "$target"
  done < "$src"
}

envfile_append() {
  local src="$1" target="$2" label="$3" defaults="${4:-}"
  local line key n=0
  local -a keep=() replace=()
  local -A seen=()

  # No settings file is fine: there is just nothing to add.
  [[ -f "$src" ]] || return 0

  # Check every line first, so a bad file appends nothing.
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" == *$'\r'* || ! "$line" =~ $_ENVFILE_LINE_RE ]]; then
      die "${label}:${n}: expected KEY=value"
    fi
    key="${line%%=*}"
    # Set only by `quarantine sandbox up`, for a preview's compose project.
    # In .env it would make the app's own deployment load its previews'
    # secrets file instead of its own.
    [[ "$key" != QUARANTINE_PREVIEW ]] \
      || die "${label}:${n}: QUARANTINE_PREVIEW is set only for PR previews (by quarantine sandbox up) and cannot be set here"
    # A key from defaults.env may be changed. Any other value the platform
    # set (DOMAIN, secrets, ...) always wins.
    if grep -q "^${key}=" "$target"; then
      if [[ -n "$defaults" && -f "$defaults" ]] && grep -q "^${key}=" "$defaults"; then
        replace+=("$key")
      else
        die "${label}:${n}: ${key} is set by the platform and cannot be overridden"
      fi
    fi
    # The same key twice is almost always a mistake; say which line won't count.
    [[ -z "${seen[$key]:-}" ]] || die "${label}:${n}: ${key} is already set on line ${seen[$key]}"
    seen[$key]="$n"
    keep+=("$line")
  done < "$src"

  # Drop the default lines being changed, so each key is in .env once.
  # Rewritten in place: no second copy of the secrets in a temp file.
  if (( ${#replace[@]} > 0 )); then
    local -a rest=()
    while IFS= read -r line || [[ -n "$line" ]]; do
      key="${line%%=*}"
      [[ " ${replace[*]} " == *" ${key} "* ]] || rest+=("$line")
    done < "$target"
    printf '%s\n' "${rest[@]}" > "$target"
  fi
  (( ${#keep[@]} == 0 )) || printf '%s\n' "${keep[@]}" >> "$target"
}

settings_set() {
  local file="$1" key="$2" value="$3" tmp
  [[ "$key" =~ $_ENVFILE_KEY_RE ]] || die "invalid setting name '${key}' (use A-Z, 0-9 and _)"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || die "the value for ${key} must be a single line"

  [[ -f "$file" ]] || : > "$file"
  tmp="$(mktemp "${file}.XXXXXX")"
  # cp -p first so the new file keeps the old one's permissions (mktemp
  # makes it 600). Values go through ENVIRON, not -v, so awk does not touch
  # backslashes.
  if ! cp -p "$file" "$tmp" || ! SET_KEY="$key" SET_VALUE="$value" awk '
      BEGIN { k = ENVIRON["SET_KEY"]; line = k "=" ENVIRON["SET_VALUE"]; done = 0 }
      index($0, k "=") == 1 { if (!done) { print line; done = 1 }; next }
      { print }
      END { if (!done) print line }
    ' "$file" > "$tmp"; then
    rm -f "$tmp"
    die "failed to update ${file}"
  fi
  mv "$tmp" "$file"
}

# ---------------------------------------------------------------------------
# Key names the platform writes into .env
# ---------------------------------------------------------------------------

# The keys generate_env_file always writes, whatever the catalog holds.
# tests/test_envfile.sh checks this list against generate_env_file.
PLATFORM_FIXED_ENV_KEYS=(
  DOMAIN QUARANTINE_ENV ACME_EMAIL CF_DNS_API_TOKEN POSTGRES_ADMIN_PASSWORD
  POSTGRES_MONITOR_PASSWORD
  ZITADEL_MASTERKEY ZITADEL_ADMIN_PASSWORD ZITADEL_DATABASE_POSTGRES_DSN
  ZITADEL_PROJECT_ID OAUTH2_PROXY_COOKIE_SECRET GH_RUNNER_PAT RUNNER_LABELS
  TRAEFIK_TRACING TRAEFIK_OTLP_LOGS
)

app_env_var() { printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_'; }

env_oidc_apps() {
  yq '.apps[] | select(.needs_oidc == true) | .name' "$1" \
    || die "failed to read the catalog for needs_oidc apps — check for syntax errors"
}

env_bucket_apps() {
  yq '.apps[] | select(.needs_bucket == true) | .name' "$1" \
    || die "failed to read the catalog for needs_bucket apps — check for syntax errors"
}

env_generated_secrets() {
  local catalog="$1" manifest="$2" apps app
  apps="$(yq '(.apps // [])[] | .name | select(. != null and . != "")' "$manifest")" \
    || die "failed to read ${manifest} — check for syntax errors"
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    APP="$app" yq '.apps[] | select(.name == strenv(APP)) | (.generated_secrets // [])[]
        | select(.key != null and .key != "")
        | [strenv(APP), .key, (.env // ""), (.generator // "")] | join("|")' "$catalog" \
      || die "failed to read generated_secrets for '${app}' in the catalog"
  done <<< "$apps"
}

env_pinned_versions() {
  local manifest="$1" lines name version
  lines="$(yq '(.apps // [])[] | select(.name != null and .name != "" and .version != null and .version != "")
      | [.name, .version] | @tsv' "$manifest")" || die "failed to read ${manifest} — check for syntax errors"
  while IFS=$'\t' read -r name version; do
    [[ -z "$name" ]] && continue
    printf '%s_VERSION\t%s\n' "$(app_env_var "$name")" "$version"
  done <<< "$lines"
}

platform_env_keys() {
  local catalog="$1" manifest="$2" list app var _app _key env _gen
  printf '%s\n' "${PLATFORM_FIXED_ENV_KEYS[@]}"
  list="$(env_oidc_apps "$catalog")" || exit 1
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    var="$(app_env_var "$app")"
    printf '%s\n' "OIDC_CLIENT_ID_${var}" "OIDC_CLIENT_SECRET_${var}" "ZITADEL_PROJECT_ID_${var}" "ZITADEL_ORG_ID_${var}"
  done <<< "$list"
  list="$(env_bucket_apps "$catalog")" || exit 1
  while IFS= read -r app; do
    [[ -z "$app" ]] && continue
    var="$(app_env_var "$app")"
    printf '%s\n' "S3_BUCKET_${var}" "S3_ACCESS_KEY_ID_${var}" "S3_SECRET_ACCESS_KEY_${var}"
  done <<< "$list"
  [[ -f "$manifest" ]] || return 0
  list="$(env_generated_secrets "$catalog" "$manifest")" || exit 1
  while IFS='|' read -r _app _key env _gen; do
    if [[ -n "$env" ]]; then printf '%s\n' "$env"; fi
  done <<< "$list"
  list="$(env_pinned_versions "$manifest")" || exit 1
  while IFS=$'\t' read -r var _; do
    if [[ -n "$var" ]]; then printf '%s\n' "$var"; fi
  done <<< "$list"
  return 0
}

# settings_unset <file> <KEY> — removes that key's lines; comments stay.
settings_unset() {
  local file="$1" key="$2" tmp
  grep -q "^${key}=" "$file" 2>/dev/null || return 0
  tmp="$(mktemp "${file}.XXXXXX")"
  if ! cp -p "$file" "$tmp" || ! SET_KEY="$key" awk 'index($0, ENVIRON["SET_KEY"] "=") != 1' "$file" > "$tmp"; then
    rm -f "$tmp"
    die "failed to update ${file}"
  fi
  mv "$tmp" "$file"
}

settings_check() {
  local defaults="$1" settings="$2" label="$3" catalog="$4" manifest="$5" target="$6"
  local keys key
  keys="$(platform_env_keys "$catalog" "$manifest")" || exit 1
  : > "$target"
  envfile_defaults "$defaults" "$target"
  for key in $keys; do printf '%s=dummy\n' "$key" >> "$target"; done
  envfile_append "$settings" "$target" "$label" "$defaults"
}
