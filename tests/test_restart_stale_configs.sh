# shellcheck shell=bash
# `quarantine start` must recreate a container whose mounted config file
# changed after it started. Compose does not notice a changed file, and a
# running container keeps reading the old copy.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

eval "$(sed -n '/^restart_stale_configs() {/,/^}/p' "$root/bin/quarantine")"
declare -F restart_stale_configs >/dev/null || fail "restart_stale_configs not found in bin/quarantine"

repo="$HARNESS_TMP/repo"
mkdir -p "$repo/config" "$HARNESS_TMP/data"
touch -d "2026-11-30T08:00:00Z" "$repo/config/new.yaml" "$HARNESS_TMP/data/new.db"
touch -d "2026-11-29T08:00:00Z" "$repo/config/old.yaml"
mkdir -p "$repo/dir"; touch -d "2026-11-30T08:00:00Z" "$repo/dir"

calls="$HARNESS_TMP/stale-calls"
logged="$HARNESS_TMP/stale-log"
log() { echo "$*" >> "$logged"; }
qcompose() { shift; echo "$*" >> "$calls"; }

# Every container started at 00:47 on 2026-11-30.
docker() {
  case "$1" in
    ps) printf '%s\n' "c1 ingester" "c2 signoz" "c3 traefik" "c4 runner-platform-deploy" ;;
    inspect)
      echo "2026-11-30T00:47:28.580128068Z"
      case "${*: -1}" in
        c1) printf '%s\n' "$repo/config/old.yaml" "$repo/config/new.yaml" ;;
        c2) printf '%s\n' "$repo/config/old.yaml" "$HARNESS_TMP/data/new.db" "$repo/dir" ;;
        c3) printf '%s\n' "/var/run/docker.sock" ;;
        c4) printf '%s\n' "$repo/config/new.yaml" ;;
      esac ;;
  esac
}

: > "$calls"
QUARANTINE_SKIP_RUNNER=true restart_stale_configs "$repo" dev "$repo"
assert_eq "--profile * up -d --no-deps --force-recreate ingester" "$(cat "$calls")" \
  "only the container with a newer repo file is recreated; data, folders, sockets and the runner are not"

: > "$calls"
QUARANTINE_SKIP_RUNNER=false restart_stale_configs "$repo" dev "$repo"
assert_eq "--profile * up -d --no-deps --force-recreate ingester runner-platform-deploy" "$(cat "$calls")" \
  "without QUARANTINE_SKIP_RUNNER the runner is recreated too"

touch -d "2026-11-29T08:00:00Z" "$repo/config/new.yaml"
: > "$calls"
restart_stale_configs "$repo" dev "$repo"
assert_eq "" "$(cat "$calls")" "nothing changed: compose is not called"

# Core and org in different folders: a changed file in the core folder
# (where infra/ configs live) counts too, and the log names it relative to
# the core folder.
core="$HARNESS_TMP/core"
mkdir -p "$core/infra"
touch -d "2026-11-30T08:00:00Z" "$core/infra/ingester.yaml"
docker() {
  case "$1" in
    ps) printf '%s\n' "c1 ingester" ;;
    inspect) echo "2026-11-30T00:47:28.580128068Z"; printf '%s\n' "$core/infra/ingester.yaml" ;;
  esac
}
: > "$calls"; : > "$logged"
restart_stale_configs "$repo" dev "$core"
assert_eq "--profile * up -d --no-deps --force-recreate ingester" "$(cat "$calls")" \
  "a changed file in the core folder marks the service stale"
assert_contains "$(cat "$logged")" "ingester: infra/ingester.yaml changed" "the log names the core file relative to the core folder"

assert_fails "the core root is required" restart_stale_configs "$repo" dev
