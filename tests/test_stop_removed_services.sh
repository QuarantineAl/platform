#!/usr/bin/env bash
# In an environment without compose.yaml, the generated compose file holds
# only the manifest's apps. An app taken out of the manifest is then not in
# the file at all, so `quarantine start` stops and removes its containers by
# their compose labels instead. docker and qcompose are stubs here.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

eval "$(sed -n '/^stop_removed_services() {/,/^}/p' "$root/bin/quarantine")"
if ! declare -F stop_removed_services >/dev/null; then
  fail "stop_removed_services not found in bin/quarantine"
  exit 1
fi

org="$HARNESS_TMP/org"
mkdir -p "$org/environments/dev"
calls="$HARNESS_TMP/calls"
logged="$HARNESS_TMP/log"
log() { echo "$*" >> "$logged"; }
warn() { echo "WARN $*" >> "$logged"; }

# The generated file has these services (all profiles).
services="traefik
postgres
uptime-kuma
runner"
qcompose() { shift; [[ "$*" == "--profile * config --services" ]] && printf '%s\n' "$services"; }

# Running containers. The filter must name exactly this env's project.
docker() {
  echo "docker $*" >> "$calls"
  case "$1" in
    ps)
      [[ "$*" == *"label=com.docker.compose.project=quarantine-dev"* ]] || return 0
      # Stopped containers too: they are listed only with -a.
      [[ "$*" == *" -a "* ]] || return 0
      printf '%s\n' "c1 running traefik" "c2 running uptime-kuma" "c3 running n8n" \
        "c4 running oauth2-proxy-n8n" "c5 running runner-platform-deploy" \
        "c6 exited vaultwarden" "c7 exited postgres" "c8 exited runner" \
        "c9 paused portainer" "c10 restarting searxng" "c11 created garage" ;;
  esac
}

: > "$calls"; : > "$logged"
QUARANTINE_SKIP_RUNNER=true stop_removed_services "$org" dev
assert_eq "docker stop c3
docker rm c3
docker stop c4
docker rm c4
docker rm c6
docker stop c9
docker rm c9
docker stop c10
docker rm c10
docker rm c11" "$(grep -v '^docker ps' "$calls")" "containers of services not in the compose file are stopped and removed (paused and restarting ones too), a stopped one only removed; the runner is skipped"
assert_contains "$(cat "$logged")" "stopping 'n8n' (no longer in the compose file)" "says what it stops"
assert_contains "$(cat "$logged")" "removing stopped 'vaultwarden'" "says what it removes"
assert_contains "$(grep '^docker ps' "$calls")" "label=com.docker.compose.project=quarantine-dev" "only this environment's compose project is listed"

: > "$calls"
QUARANTINE_SKIP_RUNNER=false stop_removed_services "$org" dev
assert_contains "$(cat "$calls")" "docker stop c5" "without QUARANTINE_SKIP_RUNNER a removed runner pool is stopped too"

# A hand-written compose.yaml: nothing here runs (the profile path handles it).
: > "$org/environments/dev/compose.yaml"
: > "$calls"
stop_removed_services "$org" dev
assert_eq "" "$(cat "$calls")" "with compose.yaml, docker is not called"
rm -f "$org/environments/dev/compose.yaml"

# If the service list cannot be read, stop nothing (an empty list would
# otherwise mean every container).
services=""
: > "$calls"; : > "$logged"
stop_removed_services "$org" dev
assert_eq "" "$(grep -v '^docker ps' "$calls")" "no service list: nothing is stopped"
assert_contains "$(cat "$logged")" "WARN" "no service list: a warning"
