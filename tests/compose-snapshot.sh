#!/usr/bin/env bash
# Print the fully rendered compose config for one environment, keys sorted.
# Run before and after a change: no diff means behaviour is unchanged.
# An environment without compose.yaml is assembled into a temp file, the
# way `quarantine check` does, so the two layouts can be compared.
# Usage: tests/compose-snapshot.sh <dev|prod|test|_template>
set -euo pipefail

env_name="${1:?usage: compose-snapshot.sh <env>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# The same env files as `quarantine check`: defaults.env, then dummy values
# (lib/assemble.sh, compose_env_files).
# shellcheck source=../lib/common.sh
source lib/common.sh
# shellcheck source=../lib/catalog.sh
source lib/catalog.sh
# shellcheck source=../lib/envfile.sh
source lib/envfile.sh
# shellcheck source=../lib/assemble.sh
source lib/assemble.sh
env_files=()
while IFS= read -r f; do env_files+=(--env-file "$f"); done < <(compose_env_files "$root" "$root")

# compose.yaml as it is. Without one, assemble into a temp folder, and name
# the project after the environment, as compose does for compose.yaml.
compose=(-f "environments/$env_name/compose.yaml")
if [[ ! -f "environments/$env_name/compose.yaml" ]]; then
  # Assembling needs bash 4.4; on macOS's bash 3.2 it printed an error and
  # still exited 0. (A compose.yaml needs no assembling, so any bash works.)
  require_bash4
  tmp="$(mktemp -d)"
  trap_add "rm -rf '${tmp}'"
  catalog_init "$root" "$root" >/dev/null
  assemble_compose "$root" "$root" "$env_name" "$tmp/compose.yaml" >/dev/null || exit 1
  compose=(-p "$env_name" -f "$tmp/compose.yaml")
fi

docker compose \
  "${compose[@]}" \
  "${env_files[@]}" \
  --profile '*' \
  config | yq -P 'sort_keys(..)'
