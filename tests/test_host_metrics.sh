# shellcheck shell=bash
# The collector reports the server itself (CPU, memory, disks, network):
# the hostmetrics receiver reads the host's / mounted read-only at /hostfs,
# and its metrics are named after the server's domain, not the container.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
config="$root/infra/observability/otel-collector/config/ingester.yaml"

assert_eq "/hostfs" "$(yq '.receivers.hostmetrics.root_path' "$config")" "host metrics read the host's filesystem"
for scraper in cpu memory disk filesystem network load; do
  assert_eq "true" "$(yq ".receivers.hostmetrics.scrapers | has(\"$scraper\")" "$config")" "host metrics scrape $scraper"
done
assert_eq "true" "$(yq '.receivers.hostmetrics.scrapers.filesystem.metrics."system.filesystem.utilization".enabled' "$config")" \
  "disk use is also reported as a share, for alerts"
assert_contains "$(yq '.receivers.hostmetrics.scrapers.filesystem.exclude_mount_points.mount_points[]' "$config")" "/var/lib/docker/.*" \
  "Docker's own mounts are not reported as disks"
assert_eq "hostmetrics" "$(yq '.service.pipelines."metrics/host".receivers[]' "$config")" "host metrics have their own pipeline"
assert_contains "$(yq '.service.pipelines."metrics/host".processors[]' "$config")" "resource/host" \
  "host metrics are named after the server"
assert_eq '${env:HOST_NAME}' "$(yq '.processors."resource/host".attributes[] | select(.key == "host.name") | .value' "$config")" \
  "host.name comes from the environment"

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  rendered="$(env -i PATH="$PATH" HOME="$HOME" DOMAIN=example.test QUARANTINE_ENV=dev \
    docker compose -f "$root/infra/observability/otel-collector/compose.yaml" \
    --env-file "$root/defaults.env" --profile observability config --format json 2>/dev/null)"
  assert_contains "$(yq -p json '.services.ingester.volumes[] | .source + ":" + .target + ":" + (.read_only | tostring)' <<< "$rendered")" \
    "/:/hostfs:true" "the host's / is mounted read-only"
  assert_eq "example.test" "$(yq -p json '.services.ingester.environment.HOST_NAME' <<< "$rendered")" "HOST_NAME is the domain"
  assert_eq "dev" "$(yq -p json '.services.ingester.environment.DEPLOYMENT_ENVIRONMENT' <<< "$rendered")" \
    "DEPLOYMENT_ENVIRONMENT is the environment"
else
  echo "  skip: docker compose not available, compose file not checked"
fi
