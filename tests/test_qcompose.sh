#!/usr/bin/env bash
# qcompose reads the core's defaults.env before the environment's .env, so
# an .env written before a core update added keys still renders, and a value
# in .env (from settings.env) still wins. Renders with Docker (no daemon).
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"

export QUARANTINE_CORE="$root"
org="$(mk_repo)"
export QUARANTINE_REPO="$org"
dev="$org/environments/dev"

# An old .env: the dummy values, but none of the defaults.env keys.
grep -vE "^($(grep -oE '^[A-Z][A-Z0-9_]*' "$root/defaults.env" | paste -sd'|' -))=" "$root/tests/fixtures/ci.env" > "$dev/.env"
printf 'include:\n  - path: "%s"\n' "$root/infra/edge/traefik/compose.yaml" > "$dev/compose.yaml"

out="$(qcompose dev config 2>&1)" || fail "an .env without the defaults.env keys still renders: $out"
assert_contains "$out" "mem_limit: \"268435456\"" "the default memory cap comes from defaults.env"

# A defaults.env key in .env wins.
printf 'TRAEFIK_MEM_LIMIT=300m\n' >> "$dev/.env"
out="$(qcompose dev config 2>&1)" || fail "renders with a changed default: $out"
assert_contains "$out" "mem_limit: \"314572800\"" "the .env value wins over defaults.env"

# Without QUARANTINE_CORE, only .env is passed (as before).
docker() { printf '%s\n' "$@"; }
args="$(unset QUARANTINE_CORE; qcompose dev ps | xargs)"
assert_eq "1" "$(grep -o -- '--env-file' <<< "$args" | wc -l | xargs)" "without QUARANTINE_CORE, one --env-file"
assert_contains "$args" "--env-file $dev/.env" "the .env is always passed"
args="$(qcompose dev ps | xargs)"
assert_contains "$args" "--env-file $root/defaults.env --env-file $dev/.env" "defaults.env comes before .env"
unset -f docker
