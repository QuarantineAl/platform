#!/usr/bin/env bash
# Tests for `quarantine panel api`: one request line in, one reply line out.
# shellcheck source=tests/panel_fakes.sh
source "$(dirname "$0")/panel_fakes.sh"

api() { printf '%s\n' "$1" | "$q" panel api 2>/dev/null; }
field() { printf '%s' "$1" | yq -p json "$2"; }
one_line() {
  assert_eq 1 "$(printf '%s\n' "$1" | wc -l | tr -d ' ')" "$2: one line"
  printf '%s' "$1" | yq -p json -e '. | type == "!!map"' >/dev/null 2>&1 || fail "$2: not a JSON object: $1"
}

test_panel_api_status() {
  fresh
  local out; out="$(api '{"op":"status"}')"
  one_line "$out" status
  assert_eq true "$(field "$out" .ok)" "ok"
  assert_eq dev "$(field "$out" .status.environment)" "environment"
  assert_eq traefik "$(field "$out" '.status.components[0].name')" "components"
  out="$(printf '{"op":"status"}' | "$q" panel api 2>/dev/null)"
  assert_eq true "$(field "$out" .ok)" "a request without a newline"
}

test_panel_api_bad_requests() {
  fresh
  local req out big
  big="{\"op\":\"status\",\"x\":\"$(head -c 70000 /dev/zero | tr '\0' a)\"}"
  for req in 'not json' '' '[]' '{"op":"status"} {"op":"status"}' '{"op":5}' '{"op":"a","op":"status"}' "$big"; do
    out="$(api "$req")"
    one_line "$out" "${req:0:30}"
    assert_eq "false bad_request" "$(field "$out" '(.ok | tostring) + " " + .code')" "${req:0:30}"
  done
  out="$(api '{"op":"nope"}')"
  assert_eq "false unknown_op" "$(field "$out" '(.ok | tostring) + " " + .code')" "unknown op"
  [[ "$(cat "$CALLS")" != *"docker ps"* ]] || fail "a bad request reached Docker"
}

test_panel_api_failures() {
  fresh
  local out
  out="$(FAKE_DOCKER_DOWN=1 api '{"op":"status"}')"
  one_line "$out" "docker down"
  assert_eq "false internal" "$(field "$out" '(.ok | tostring) + " " + .code')" "docker down"
  assert_eq null "$(field "$out" .status)" "no partial report"
  out="$(QUARANTINE_CONFIG_FILE="$d/none.yaml" api '{"op":"status"}')"
  one_line "$out" "no config"
  assert_eq internal "$(field "$out" .code)" "no config"
  out="$(printf '{"op":"status"}\n' | QUARANTINE_CONFIG_FILE="$d/none.yaml" "$q" panel api 2>&1 >/dev/null)"
  assert_contains "$out" "no config at" "the journal says why"
}

test_panel_api_settings() {
  fresh
  local out bad
  printf 'POSTGRES_MAX_CONNECTIONS=200\n' > "$repo/environments/dev/settings.env"
  out="$(api '{"op":"settings.get","args":{"app":"postgres"}}')"
  one_line "$out" settings
  assert_eq "POSTGRES_MAX_CONNECTIONS 200 100" "$(field "$out" '.result.settings[0] | .key + " " + .value + " " + .default')" "what is set, and the default"
  assert_eq null "$(field "$out" '.result.settings[1].value')" "not set"
  assert_eq '[] ' "$(field "$out" '.result | (.secrets | @json) + " " + .recipient')" "and no secrets"
  for bad in '{}' '{"app":"../x"}' '{"app":5}'; do
    assert_eq bad_request "$(field "$(api "{\"op\":\"settings.get\",\"args\":$bad}")" .code)" "$bad"
  done
  assert_eq internal "$(field "$(api '{"op":"settings.get","args":{"app":"nothere"}}')" .code)" "an app nobody knows"
  rm "$repo/environments/dev/settings.env"
}

test_panel_api_in_container() {
  fresh
  local sub out
  for sub in api install access; do
    # shellcheck disable=SC2086 # words on purpose
    out="$(QUARANTINE_IN_CONTAINER=1 "$q" panel $sub 2>&1 </dev/null)" && fail "panel $sub ran in a container"
    assert_contains "$out" "run it on the server" "panel $sub in a container"
  done
}

for t in $(declare -F | awk '{print $3}' | grep '^test_panel_api'); do "$t"; done
