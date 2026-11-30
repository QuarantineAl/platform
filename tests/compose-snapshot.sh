#!/usr/bin/env bash
# Print the fully rendered compose config for one environment, keys sorted.
# Run before and after a change: no diff means behaviour is unchanged.
# Usage: tests/compose-snapshot.sh <dev|prod|test|_template>
set -euo pipefail

env_name="${1:?usage: compose-snapshot.sh <env>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# The core's defaults.env first, then dummy values: the core's, then the
# organization's own when it has them. A later file wins.
env_files=(--env-file defaults.env --env-file tests/fixtures/ci.env)
[[ -f extensions/tests/ci.env ]] && env_files+=(--env-file extensions/tests/ci.env)

docker compose \
  -f "environments/$env_name/compose.yaml" \
  "${env_files[@]}" \
  --profile '*' \
  config | yq -P 'sort_keys(..)'
