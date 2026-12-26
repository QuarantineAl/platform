#!/usr/bin/env bash
# The org's extensions/hooks/env.sh runs while .env is generated. It must be
# able to read QUARANTINE_CORE, so it can reach files that ship with the core.
# generate_env_file lives in bin/quarantine (which cannot be sourced), so the
# functions under test are cut out of it, along with the lines that export
# QUARANTINE_CORE.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/envfile.sh"
source "$root/lib/extensions.sh"
source "$root/lib/catalog.sh"

# shellcheck disable=SC2034 # read by the code eval'd from bin/quarantine
QUARANTINE_HOME="$root"
eval "$(sed -n '/^QUARANTINE_CORE=/,/^export QUARANTINE_CORE/p; /^req_secret() {/,/^}/p; /^traefik_tracing() {/,/^}/p; /^traefik_otlp_logs() {/,/^}/p; /^generate_env_file() {/,/^}/p' "$root/bin/quarantine")"
declare -F generate_env_file >/dev/null || fail "generate_env_file not found in bin/quarantine"

org="$(mk_repo)"
mkdir -p "$org/extensions/hooks"
# shellcheck disable=SC2016 # expanded when the hook runs
echo 'echo "HOOK_SAW_CORE=$QUARANTINE_CORE"' > "$org/extensions/hooks/env.sh"
: > "$org/environments/dev/settings.env"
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
( generate_env_file "$org" dev "$HARNESS_TMP/secrets.yaml" "$org/environments/dev/manifest.yaml" ) >/dev/null 2>&1 \
  || fail "generate_env_file failed"
assert_contains "$(cat "$org/environments/dev/.env")" "HOOK_SAW_CORE=$root" "the env hook sees QUARANTINE_CORE"
