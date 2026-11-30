#!/usr/bin/env bash
# Print the fully rendered compose config for one environment, keys sorted.
# Run before and after a change: no diff means behaviour is unchanged.
# Usage: tests/compose-snapshot.sh <dev|prod|test|_template>
set -euo pipefail

env_name="${1:?usage: compose-snapshot.sh <env>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# The same env files as `quarantine check`: defaults.env, then dummy values
# (lib/assemble.sh, compose_env_files).
# shellcheck source=../lib/assemble.sh
source lib/assemble.sh
env_files=()
while IFS= read -r f; do env_files+=(--env-file "$f"); done < <(compose_env_files "$root" "$root")

docker compose \
  -f "environments/$env_name/compose.yaml" \
  "${env_files[@]}" \
  --profile '*' \
  config | yq -P 'sort_keys(..)'
