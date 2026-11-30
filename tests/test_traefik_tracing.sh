# shellcheck shell=bash
# Traefik traces requests only where observability is on: the generated
# .env says TRAEFIK_TRACING=true there, false everywhere else, and the
# Traefik compose file turns tracing on the HTTPS entrypoint from it.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=lib/common.sh
source "$root/lib/common.sh"
eval "$(sed -n '/^traefik_tracing() {/,/^}/p' "$root/bin/quarantine")"
declare -F traefik_tracing >/dev/null || fail "traefik_tracing not found in bin/quarantine"

manifest="$HARNESS_TMP/manifest.yaml"
printf 'observability: true\napps: []\n' > "$manifest"
assert_eq "true" "$(traefik_tracing "$manifest")" "observability on: Traefik traces"
printf 'observability: false\napps: []\n' > "$manifest"
assert_eq "false" "$(traefik_tracing "$manifest")" "observability off: Traefik does not trace"
printf 'apps: []\n' > "$manifest"
assert_eq "false" "$(traefik_tracing "$manifest")" "no observability line: Traefik does not trace"

# The compose file: off unless TRAEFIK_TRACING=true, and never on port 80.
traefik_command() {
  env -i PATH="$PATH" HOME="$HOME" "$@" docker compose -f "$root/infra/edge/traefik/compose.yaml" \
    --env-file "$root/defaults.env" --env-file "$root/tests/fixtures/ci.env" config --format json 2>/dev/null \
    | yq -p json -o tsv '.services.traefik.command[]'
}
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  assert_contains "$(traefik_command)" "--entrypoints.websecure.observability.tracing=false" \
    "tracing is off when TRAEFIK_TRACING is not set"
  assert_contains "$(traefik_command TRAEFIK_TRACING=true)" "--entrypoints.websecure.observability.tracing=true" \
    "tracing is on when TRAEFIK_TRACING=true"
  assert_contains "$(traefik_command TRAEFIK_TRACING=true)" "--entrypoints.web.observability.tracing=false" \
    "port 80 is never traced"
else
  echo "  skip: docker compose not available, compose file not checked"
fi
