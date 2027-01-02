#!/usr/bin/env bash
# `quarantine component stop`: the last step after SigNoz or the VPN was
# turned off from the panel. A fake compose writes down what it is asked.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
eval "$(sed -n '/^profile_services() {/,/^}/p; /^cmd_component() {/,/^}/p; /^component_services() {/,/^}/p' "$root/bin/quarantine")"
declare -F cmd_component component_services >/dev/null || fail "cmd_component or component_services not found in bin/quarantine"

export QUARANTINE_CORE="$root" QUARANTINE_REPO="$HARNESS_TMP/org" QUARANTINE_ENV=dev
mkdir -p "$QUARANTINE_REPO/environments/dev"
manifest="$QUARANTINE_REPO/environments/dev/manifest.yaml"
calls="$HARNESS_TMP/component-calls"
load_config() { :; }
acquire_lock() { :; }
log() { :; }
cmd_vpn() { echo "vpn $*" >> "$calls"; }
qcompose() {
  shift # env
  case "$*" in
    "config --services") printf '%s\n' traefik postgres runner ;;
    "--profile observability config --services") printf '%s\n' traefik postgres runner ingester signoz-signoz-0 ;;
    "--profile kuma config --services") printf '%s\n' traefik postgres runner kuma ;;
    *) echo "$*" >> "$calls" ;;
  esac
}
stop() { : > "$calls"; out="$( (cmd_component stop "$@") 2>&1)"; }

echo 'observability: true' > "$manifest"
stop signoz && fail "still wanted: it must not stop"
assert_contains "$out" "observability" "says which line keeps it"
assert_eq "" "$(cat "$calls")" "and stops nothing"

echo 'observability: false' > "$manifest"
stop signoz || fail "$out"
assert_eq "--profile observability rm --stop --force ingester signoz-signoz-0" "$(cat "$calls")" \
  "names its own services only, and keeps the volumes"
stop vpn || fail "$out"
assert_eq "vpn down" "$(cat "$calls")" "the VPN has its own way down"
for name in postgres runner uptime-kuma '' '../x'; do
  stop "$name" && fail "'$name' must be refused"
  assert_eq "" "$(cat "$calls")" "'$name': stops nothing"
done

# What a deploy waits for after a change.
printf 'apps:\n  - name: kuma\nobservability: false\n' > "$manifest"
assert_eq "kuma" "$(component_services dev kuma)" "an app: its profile"
yq -i '.apps[0].stopped = true' "$manifest"
assert_eq "" "$(component_services dev kuma)" "an app that is stopped: nothing"
yq -i 'del(.apps[0].stopped)' "$manifest"
assert_eq "postgres" "$(component_services dev postgres)" "always on: its file"
assert_eq "" "$(component_services dev signoz)" "off: nothing"
assert_eq "" "$(component_services dev n8n)" "an app that is off: nothing"
echo 'observability: true' > "$manifest"
assert_contains "$(component_services dev signoz)" "signoz-signoz-0" "SigNoz: both files"
assert_contains "$(component_services dev signoz)" "ingester" "SigNoz: both files"
