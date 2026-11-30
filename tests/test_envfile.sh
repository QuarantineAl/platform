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
eval "$(sed -n '/^QUARANTINE_CORE=/,/^export QUARANTINE_CORE/p; /^req_secret() {/,/^}/p; /^traefik_tracing() {/,/^}/p; /^generate_env_file() {/,/^}/p' "$root/bin/quarantine")"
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
printf 'OIDC_CLIENT_ID_DEMO=mine\n' > "$org/environments/dev/settings.env"
out="$(gen_env || true)"
assert_contains "$out" "OIDC_CLIENT_ID_DEMO is set by the platform and cannot be overridden" \
  "settings.env may not change a generated value"
