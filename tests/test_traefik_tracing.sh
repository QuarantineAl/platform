# shellcheck shell=bash
# Traefik traces requests only where observability is on: the generated
# .env says TRAEFIK_TRACING=true there, false everywhere else, and the
# Traefik compose file turns tracing on the HTTPS entrypoint from it.
# Its logs follow TRAEFIK_OTLP_LOGS the same way (bottom of this file).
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

# Traefik's logs go to the collector only with observability AND
# traefik_logs: without the collector the access log would go nowhere.
eval "$(sed -n '/^traefik_otlp_logs() {/,/^}/p' "$root/bin/quarantine")"
declare -F traefik_otlp_logs >/dev/null || fail "traefik_otlp_logs not found in bin/quarantine"
printf 'observability: true\ntraefik_logs: true\napps: []\n' > "$manifest"
assert_eq "true" "$(traefik_otlp_logs "$manifest")" "observability and traefik_logs: logs go to SigNoz"
printf 'observability: true\napps: []\n' > "$manifest"
assert_eq "false" "$(traefik_otlp_logs "$manifest")" "observability alone: logs stay in the container output"
printf 'observability: false\ntraefik_logs: true\napps: []\n' > "$manifest"
assert_eq "false" "$(traefik_otlp_logs "$manifest")" "traefik_logs without observability: no collector, logs stay"

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  off="$(traefik_command)"
  assert_contains "$off" "--accesslog.otlp=false" "access log not sent when TRAEFIK_OTLP_LOGS is not set"
  assert_contains "$off" "--log.otlp=false" "Traefik's log not sent when TRAEFIK_OTLP_LOGS is not set"
  assert_contains "$off" "--accesslog=true" "the access log still goes to the container output"
  on="$(traefik_command TRAEFIK_OTLP_LOGS=true)"
  assert_contains "$on" "--experimental.otlplogs=true" "OpenTelemetry logs switched on in Traefik"
  assert_contains "$on" "--accesslog.otlp=true" "access log sent when TRAEFIK_OTLP_LOGS=true"
  assert_contains "$on" "--accesslog.otlp.http.endpoint=http://otel-collector:4318/v1/logs" "access log goes to the collector"
  assert_contains "$on" "--log.otlp=true" "Traefik's log sent when TRAEFIK_OTLP_LOGS=true"
fi
