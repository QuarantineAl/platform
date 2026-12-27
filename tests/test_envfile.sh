#!/usr/bin/env bash
# Tests for lib/envfile.sh: settings.env checks and edits.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/../lib/common.sh"
source "$(dirname "$0")/../lib/envfile.sh"

d="$(mktemp -d "$HARNESS_TMP/envfile.XXXXXX")"; target="$d/.env"; src="$d/settings.env"
printf 'DOMAIN=example.test\n' > "$target"

envfile_append "$d/missing.env" "$target" "settings.env"
assert_eq "DOMAIN=example.test" "$(cat "$target")" "missing file changes nothing"

printf '# our org\n\nORG_NAME=QualiSoft\nEMPTY=\n' > "$src"
envfile_append "$src" "$target" "settings.env"
assert_contains "$(cat "$target")" "ORG_NAME=QualiSoft" "valid lines are appended"
assert_contains "$(cat "$target")" "EMPTY=" "an empty value is allowed"

for bad in 'ORG_NAME = x' 'export ORG_NAME=x' 'lower=x' $'ORG_NAME=x\r'; do
  printf 'DOMAIN=example.test\n' > "$target"
  printf 'GOOD=1\n%s\n' "$bad" > "$src"
  assert_fails "rejects: $bad" envfile_append "$src" "$target" "settings.env"
  assert_eq "DOMAIN=example.test" "$(cat "$target")" "nothing appended when any line is bad"
done

printf 'GOOD=1\nORG_NAME = x\n' > "$src"
out="$( (envfile_append "$src" "$target" "settings.env") 2>&1 || true)"
assert_contains "$out" "settings.env:2: expected KEY=value" "syntax error gives file and line"

printf 'DOMAIN=evil.test\n' > "$src"
out="$( (envfile_append "$src" "$target" "settings.env") 2>&1 || true)"
assert_contains "$out" "settings.env:1" "collision error gives file and line"
assert_contains "$out" "DOMAIN" "collision error names the key"

# settings_set: edit one KEY=value line in place.
f="$d/s.env"
settings_set "$f" ORG_NAME QualiSoft
assert_eq "ORG_NAME=QualiSoft" "$(cat "$f")" "creates the file"
printf '# keep me\nORG_NAME=Old\nOTHER=1\n' > "$f"
settings_set "$f" ORG_NAME QualiSoft
assert_eq $'# keep me\nORG_NAME=QualiSoft\nOTHER=1' "$(cat "$f")" "replaces in place, keeps the rest"
settings_set "$f" ORG_NAME QualiSoft
assert_eq "1" "$(grep -c '^ORG_NAME=' "$f")" "setting twice does not duplicate"
settings_set "$f" RUNNER_GROUP 'a/b&c\d'
assert_eq 'RUNNER_GROUP=a/b&c\d' "$(grep '^RUNNER_GROUP=' "$f")" "special characters are written as is"
assert_fails "rejects a bad key" settings_set "$f" "org name" x
assert_fails "rejects a newline in the value" settings_set "$f" ORG_NAME $'a\nb'

# The same key twice in settings.env stops, naming both lines.
printf 'DOMAIN=example.test\n' > "$target"
printf 'ORG_NAME=a\n# note\nORG_NAME=b\n' > "$src"
out="$( (envfile_append "$src" "$target" "settings.env") 2>&1 || true)"
assert_contains "$out" "settings.env:3: ORG_NAME is already set on line 1" "a duplicate key is an error"
assert_eq "DOMAIN=example.test" "$(cat "$target")" "nothing appended on a duplicate key"

# settings_set keeps the file's permissions (mktemp alone would make it 600).
printf 'ORG_NAME=Old\n' > "$f"; chmod 644 "$f"
settings_set "$f" ORG_NAME New
assert_eq "-rw-r--r--" "$(ls -l "$f" | cut -c1-10)" "permissions are kept"
assert_eq "" "$(find "$d" -name 's.env.*')" "no temp file is left behind"

# defaults.env: core values an organization may change in settings.env.
# These run the real generate_env_file, cut out of bin/quarantine (which
# cannot be sourced), the same way as tests/test_hook_env.sh.
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/extensions.sh"
source "$root/lib/catalog.sh"
# shellcheck disable=SC2034 # read by the code cut out of bin/quarantine
QUARANTINE_HOME="$root"
eval "$(sed -n '/^QUARANTINE_CORE=/,/^export QUARANTINE_CORE/p; /^req_secret() {/,/^}/p; /^traefik_tracing() {/,/^}/p; /^traefik_otlp_logs() {/,/^}/p; /^postgres_monitor_password() {/,/^}/p; /^generate_env_file() {/,/^}/p' "$root/bin/quarantine")"
declare -F generate_env_file >/dev/null || fail "generate_env_file not found in bin/quarantine"

org="$(mk_repo)"
printf 'apps:\n  - name: demo\n    needs_oidc: true\n' > "$org/catalog.yaml"
printf 'apps: []\n' > "$org/environments/dev/manifest.yaml"
cat > "$HARNESS_TMP/secrets.yaml" <<'YAML'
core:
  traefik: {cloudflare_api_token: t}
  postgres: {admin_password: p}
  zitadel: {masterkey: m, admin_password: a, db_password: d}
  oauth2_proxy: {cookie_secret: c}
YAML
# shellcheck disable=SC2034 # read by generate_env_file
DOMAIN=example.test ACME_EMAIL=ops@example.test
QUARANTINE_CATALOG_FILE="$org/catalog.yaml"
gen_env() {
  ( generate_env_file "$org" dev "$HARNESS_TMP/secrets.yaml" "$org/environments/dev/manifest.yaml" ) 2>&1
}
env_out="$org/environments/dev/.env"

# defaults_present_without_settings
rm -f "$org/environments/dev/settings.env"
gen_env >/dev/null || fail "generate_env_file failed without settings.env"
[[ -f "$root/defaults.env" ]] || fail "defaults.env is missing from the core"
while IFS= read -r line; do
  [[ -z "$line" || "$line" == \#* ]] && continue
  assert_contains "$(cat "$env_out")" "$line" "defaults: .env has ${line%%=*}"
done < "$root/defaults.env"

# settings_may_override_a_default
printf 'TRAEFIK_HTTPS_PORT=3202\n' > "$org/environments/dev/settings.env"
gen_env >/dev/null || fail "generate_env_file failed when settings.env changes a default"
assert_eq "TRAEFIK_HTTPS_PORT=3202" "$(grep '^TRAEFIK_HTTPS_PORT=' "$env_out")" \
  "settings.env may change a default, and the key is written once"

# settings_may_not_override_generated
before="$(cat "$env_out")"
printf 'OIDC_CLIENT_ID_DEMO=mine\n' > "$org/environments/dev/settings.env"
out="$(gen_env || true)"
assert_contains "$out" "OIDC_CLIENT_ID_DEMO is set by the platform and cannot be overridden" \
  "settings.env may not change a generated value"
assert_eq "$before" "$(cat "$env_out")" "a refused settings.env leaves .env as it was"

# The env hook may change a default too, like settings.env.
mkdir -p "$org/extensions/hooks"
echo 'echo TRAEFIK_LOG_LEVEL=DEBUG' > "$org/extensions/hooks/env.sh"
rm -f "$org/environments/dev/settings.env"
gen_env >/dev/null || fail "generate_env_file failed when the env hook changes a default"
assert_eq "TRAEFIK_LOG_LEVEL=DEBUG" "$(grep '^TRAEFIK_LOG_LEVEL=' "$env_out")" \
  "the env hook may change a default, and the key is written once"

# The hook and settings.env set the same default: settings.env comes last and wins.
printf 'TRAEFIK_LOG_LEVEL=WARN\n' > "$org/environments/dev/settings.env"
gen_env >/dev/null || fail "generate_env_file failed when the hook and settings.env set the same key"
assert_eq "TRAEFIK_LOG_LEVEL=WARN" "$(grep '^TRAEFIK_LOG_LEVEL=' "$env_out")" \
  "settings.env wins over the env hook, and the key is written once"
rm -rf "$org/extensions" "$org/environments/dev/settings.env"

# A missing or broken defaults.env stops start (it ships with the core).
t="$d/defaults-target.env"
: > "$t"
out="$( (envfile_defaults "$d/no-defaults.env" "$t") 2>&1 || true)"
assert_contains "$out" "no-defaults.env is missing" "a missing defaults.env is an error"
printf 'GOOD=1\nbad line\n' > "$d/bad-defaults.env"
out="$( (envfile_defaults "$d/bad-defaults.env" "$t") 2>&1 )" && fail "a bad defaults.env line must fail"
assert_contains "$out" "defaults.env:2: expected KEY=value" "a bad defaults.env line names the line"

# --- platform_env_keys: one list of the key names .env gets ---------------
# app_env_var is the one name rule.
assert_eq "UPTIME_KUMA" "$(app_env_var uptime-kuma)" "app_env_var: upper case, - becomes _"

# The fixed keys must be the ones generate_env_file writes by name.
want="$(sed -n '/^generate_env_file() {/,/^}/p' "$root/bin/quarantine" \
  | grep -oE "printf '[A-Z][A-Z0-9_]*=" | sed -E "s/printf '//; s/=$//" | sort -u | xargs)"
[[ -n "$want" ]] || fail "found no keys in generate_env_file"
assert_eq "$want" "$(printf '%s\n' "${PLATFORM_FIXED_ENV_KEYS[@]}" | sort -u | xargs)" \
  "PLATFORM_FIXED_ENV_KEYS matches generate_env_file"

# A fixture with one app of each kind, and every secret filled, so
# generate_env_file never has to generate (and never calls secrets_set).
kinds="$(mk_repo)"
cat > "$kinds/catalog.yaml" <<'YAML'
apps:
  - name: demo-app
    needs_oidc: true
  - name: files
    needs_bucket: true
  - name: keyed
    generated_secrets:
      - {key: secret_key, env: KEYED_SECRET, generator: hex32}
      - {key: no_env_key, generator: hex32}
  - name: pinned
  - name: blank
YAML
cat > "$kinds/environments/dev/manifest.yaml" <<'YAML'
apps:
  - name: keyed
  - name: pinned
    version: "1.2.3"
  - name: blank
    version: ""
YAML
cat > "$HARNESS_TMP/kinds-secrets.yaml" <<'YAML'
core:
  traefik: {cloudflare_api_token: t}
  postgres: {admin_password: p}
  zitadel: {masterkey: m, admin_password: a, db_password: d, project_id: pid}
  oauth2_proxy: {cookie_secret: c}
  github_runner: {pat: gh}
apps:
  demo-app: {oidc_client_id: oid, oidc_client_secret: osec, zitadel_project_id: zp, zitadel_org_id: zo}
  files: {s3_access_key_id: ak, s3_secret_access_key: sk}
  keyed: {secret_key: ks, no_env_key: nk}
YAML
kinds_env="$kinds/environments/dev/.env"
(
  QUARANTINE_CATALOG_FILE="$kinds/catalog.yaml"
  secrets_set() { echo "secrets_set must not run" >&2; exit 1; }
  generate_env_file "$kinds" dev "$HARNESS_TMP/kinds-secrets.yaml" "$kinds/environments/dev/manifest.yaml"
) >/dev/null 2>&1 || fail "generate_env_file failed on the fixture with every kind of app"

# The keys in .env are exactly defaults.env plus platform_env_keys.
env_keys="$(cut -d= -f1 "$kinds_env" | sort | xargs)"
expected_keys="$( { grep -oE '^[A-Z][A-Z0-9_]*' "$root/defaults.env"
  platform_env_keys "$kinds/catalog.yaml" "$kinds/environments/dev/manifest.yaml"; } | sort | xargs)"
assert_eq "$expected_keys" "$env_keys" ".env keys = defaults.env + platform_env_keys"
assert_eq "0" "$(grep -c '^null=' "$kinds_env")" "a generated secret with no env gives no key"
assert_eq "0" "$(grep -c '^BLANK_VERSION=' "$kinds_env")" 'version: "" is not pinned'

# The exact file, the same as before the key names moved to lib/envfile.sh.
assert_eq "$(cat <<'ENV'
DOMAIN=example.test
QUARANTINE_ENV=dev
ACME_EMAIL=ops@example.test
CF_DNS_API_TOKEN=t
POSTGRES_ADMIN_PASSWORD=p
POSTGRES_MONITOR_PASSWORD=56203167fbff71be5041bdeddb81b532072fd0f2fd9b5d23ed1ae4c3bfe87529
ZITADEL_MASTERKEY=m
ZITADEL_ADMIN_PASSWORD=a
ZITADEL_DATABASE_POSTGRES_DSN=postgresql://zitadel:d@postgres:5432/zitadel?sslmode=disable
ZITADEL_PROJECT_ID=pid
OAUTH2_PROXY_COOKIE_SECRET=c
GH_RUNNER_PAT=gh
RUNNER_LABELS=self-hosted,quarantine-dev
TRAEFIK_TRACING=false
TRAEFIK_OTLP_LOGS=false
OIDC_CLIENT_ID_DEMO_APP=oid
OIDC_CLIENT_SECRET_DEMO_APP=osec
ZITADEL_PROJECT_ID_DEMO_APP=zp
ZITADEL_ORG_ID_DEMO_APP=zo
S3_BUCKET_FILES=files
S3_ACCESS_KEY_ID_FILES=ak
S3_SECRET_ACCESS_KEY_FILES=sk
KEYED_SECRET=ks
PINNED_VERSION=1.2.3
ENV
)" "$(grep -vxFf <(grep -E '^[A-Z]' "$root/defaults.env") "$kinds_env")" ".env content is unchanged"

# settings_check: the settings.env rule with dummy platform values, no secrets.
printf 'KEYED_SECRET=x\n' > "$kinds/environments/dev/settings.env"
out="$( (settings_check "$root/defaults.env" "$kinds/environments/dev/settings.env" settings.env \
  "$kinds/catalog.yaml" "$kinds/environments/dev/manifest.yaml" "$HARNESS_TMP/check.env") 2>&1 )" \
  && fail "settings_check must refuse a generated secret's key"
assert_contains "$out" "KEYED_SECRET is set by the platform" "settings_check names the key"
printf 'TRAEFIK_HTTPS_PORT=3202\nBLANK_VERSION=1\n' > "$kinds/environments/dev/settings.env"
( settings_check "$root/defaults.env" "$kinds/environments/dev/settings.env" settings.env \
  "$kinds/catalog.yaml" "$kinds/environments/dev/manifest.yaml" "$HARNESS_TMP/check.env" ) 2>/dev/null \
  || fail "settings_check allows a default and an unpinned app's version"

# QUARANTINE_PREVIEW is set only by `quarantine sandbox up`: in .env it
# would make the app's own deployment load its previews' secrets file.
preview_target="$(mktemp "$HARNESS_TMP/env.XXXXXX")"
preview_src="$(mktemp "$HARNESS_TMP/settings.XXXXXX")"
printf 'DOMAIN=x\n' > "$preview_target"
printf 'QUARANTINE_PREVIEW=pr-1-shop\n' > "$preview_src"
out="$( (envfile_append "$preview_src" "$preview_target" settings.env) 2>&1 )" && fail "settings.env may not set QUARANTINE_PREVIEW"
assert_contains "$out" "QUARANTINE_PREVIEW is set only for PR previews" "says why QUARANTINE_PREVIEW is refused"
