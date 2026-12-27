# shellcheck shell=bash
# Container and Postgres metrics come from a second, small collector (the
# metrics agent), so a Docker or Postgres it can't reach never stops the
# ingester and every app's traces and logs. It reads Docker only through an
# allowlist proxy, and Postgres with a read-only role whose password is
# derived from the admin password.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
dir="$root/infra/observability/otel-collector"
agent="$dir/config/metrics-agent.yaml"
ingester="$dir/config/ingester.yaml"

# The ingester: memory_limiter first in every pipeline that takes app data,
# then resourcedetection (env), which never overrides an app's own values.
for p in logs metrics traces; do
  assert_eq "memory_limiter" "$(yq ".service.pipelines.$p.processors[0]" "$ingester")" "$p: memory_limiter comes first"
  assert_eq "resourcedetection" "$(yq ".service.pipelines.$p.processors[1]" "$ingester")" "$p: resourcedetection comes second"
done
assert_eq "false" "$(yq '.processors.resourcedetection.override' "$ingester")" "an app's own resource values win"
assert_eq "false" "$(yq '.service.pipelines.metrics.receivers | contains(["docker_stats"])' "$ingester")" \
  "the ingester itself never reads Docker"

# The agent: Docker through the proxy, Postgres with the monitor role, OTLP to the ingester.
assert_eq "tcp://docker-socket-proxy:2375" "$(yq '.receivers.docker_stats.endpoint' "$agent")" "docker_stats goes through the proxy"
assert_eq "quarantine_monitor" "$(yq '.receivers.postgresql.username' "$agent")" "postgresql uses the read-only role"
assert_eq '${env:POSTGRES_MONITOR_PASSWORD}' "$(yq '.receivers.postgresql.password' "$agent")" "its password comes from the environment"
# WAL archiving and pg_wal's size, with the same role and password.
assert_contains "$(yq '.receivers."sqlquery/postgres".datasource' "$agent")" 'user=quarantine_monitor password=${env:POSTGRES_MONITOR_PASSWORD}' "sqlquery uses the read-only role too"
assert_contains "$(yq '.receivers."sqlquery/postgres".queries[].metrics[].metric_name' "$agent")" "postgresql.archiver.failed" "archiver failures are a metric"
assert_contains "$(yq '.receivers."sqlquery/postgres".queries[].metrics[].metric_name' "$agent")" "postgresql.wal.directory.size" "so is the size of pg_wal"
assert_contains "$(yq '.service.pipelines."metrics/postgres".receivers[]' "$agent")" "sqlquery/postgres" "both go out with the other Postgres metrics"
assert_eq "signoz-ingester:4317" "$(yq '.exporters.otlp.endpoint' "$agent")" "the agent sends to the ingester"
for p in metrics/containers metrics/postgres; do
  assert_eq "memory_limiter" "$(yq ".service.pipelines.\"$p\".processors[0]" "$agent")" "$p: memory_limiter comes first"
  assert_contains "$(yq ".service.pipelines.\"$p\".processors[]" "$agent")" "resource/host" "$p: named after the server"
done

# The monitor password: derived, stable, hex, and not the admin password.
eval "$(sed -n '/^postgres_monitor_password() {/,/^}/p' "$root/bin/quarantine")"
declare -F postgres_monitor_password >/dev/null || fail "postgres_monitor_password not found in bin/quarantine"
a="$(postgres_monitor_password admin-secret)"
assert_eq "$a" "$(postgres_monitor_password admin-secret)" "the same admin password gives the same monitor password"
[[ "$a" =~ ^[0-9a-f]{64}$ ]] || fail "monitor password is 64 hex characters, got '$a'"
[[ "$a" != "$(postgres_monitor_password other-secret)" ]] || fail "another admin password gives another monitor password"
assert_contains "$(sed -n '/^PLATFORM_FIXED_ENV_KEYS=(/,/)/p' "$root/lib/envfile.sh")" "POSTGRES_MONITOR_PASSWORD" \
  "the generated .env lists POSTGRES_MONITOR_PASSWORD"

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  rendered="$(env -i PATH="$PATH" HOME="$HOME" DOMAIN=example.test QUARANTINE_ENV=dev POSTGRES_MONITOR_PASSWORD=x \
    docker compose -f "$dir/compose.yaml" --env-file "$root/defaults.env" --profile observability config --format json 2>/dev/null)"
  assert_eq "host.name=example.test,deployment.environment=dev" \
    "$(yq -p json '.services.ingester.environment.OTEL_RESOURCE_ATTRIBUTES' <<< "$rendered")" "the ingester's defaults name the server"
  assert_eq "observability" "$(yq -p json '.services."metrics-agent".profiles[]' <<< "$rendered")" "the agent starts with observability"
  assert_eq "observability" "$(yq -p json '.services."docker-socket-proxy".profiles[]' <<< "$rendered")" "the proxy starts with observability"
  # Only the proxy holds the socket, read-only, and only the agent can reach it.
  assert_eq "/var/run/docker.sock:true" \
    "$(yq -p json '.services."docker-socket-proxy".volumes[] | .source + ":" + (.read_only | tostring)' <<< "$rendered")" \
    "the proxy mounts the socket read-only"
  assert_eq "" "$(yq -p json '.services."metrics-agent".volumes[] | select(.source == "/var/run/docker.sock") | .source' <<< "$rendered")" \
    "the agent never mounts the socket"
  assert_eq "docker-api" "$(yq -p json '.services."docker-socket-proxy".networks | keys | .[]' <<< "$rendered")" \
    "the proxy is only on the docker-api network"
  assert_eq "true" "$(yq -p json '.networks."docker-api".internal' <<< "$rendered")" "docker-api is internal"
  assert_eq "ALL" "$(yq -p json '.services."docker-socket-proxy".cap_drop[]' <<< "$rendered")" "the proxy has no capabilities"
  proxy_cmd="$(yq -p json '.services."docker-socket-proxy".command[]' <<< "$rendered")"
  assert_contains "$proxy_cmd" '-allowGET=^/(v[0-9.]+/)?(_ping|version|events|containers/json|containers/[a-zA-Z0-9_.-]+/(json|stats))$' \
    "the proxy allows only docker_stats' reads"
  if grep -q -- '-allowPOST\|-allowDELETE\|-allowPUT' <<< "$proxy_cmd"; then fail "the proxy allows no writes"; fi
else
  echo "  skip: docker compose not available, compose file not checked"
fi
