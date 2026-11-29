# shellcheck shell=bash
# `quarantine start` must start the observability services by name. With no
# names, Compose also replaces other containers it thinks are out of date,
# such as the CI runner that a deploy is running on.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

# Load only the two functions under test, with compose replaced by a fake.
eval "$(sed -n '/^profile_services() {/,/^}/p; /^start_observability() {/,/^}/p' "$root/bin/quarantine")"
declare -F start_observability >/dev/null || fail "start_observability not found in bin/quarantine"

calls="$HARNESS_TMP/observability-calls"
log() { :; }
qcompose() {
  shift # env
  if [[ "$*" == "config --services" ]]; then
    printf '%s\n' traefik postgres runner runner-platform-deploy
  elif [[ "$*" == "--profile observability config --services" ]]; then
    printf '%s\n' traefik postgres runner runner-platform-deploy "${FAKE_OBS[@]}"
  else
    echo "$*" >> "$calls"
  fi
}

FAKE_OBS=(ingester signoz-signoz-0)
: > "$calls"
start_observability dev
assert_eq "--profile observability up -d ingester signoz-signoz-0" "$(cat "$calls")" \
  "up names the observability services and no others"

FAKE_OBS=()
: > "$calls"
start_observability dev
assert_eq "" "$(cat "$calls")" "no observability services: compose is not called"
