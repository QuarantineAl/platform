#!/usr/bin/env bash
# ensure_signup_roles (provisioners/zitadel.sh) puts the app's sign-up action
# on the Post Creation trigger of both the Internal Authentication flow
# (Register form) and the External Authentication flow (first sign-in with
# an identity provider such as Google), keeps actions already there, and
# takes it off both when the app no longer lists zitadel_signup_roles.
# Zitadel is replaced by a fake zitadel_call.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/helpers.sh
source "$root/tests/helpers.sh"

eval "$(sed -n '/^FLOW_EXTERNAL_AUTHENTICATION=/,/^# --- the project id/p' "$root/provisioners/zitadel.sh")"

# Read by ensure_signup_roles.
# shellcheck disable=SC2034
name="shop" project_id="p1" CATALOG_FILE="$HARNESS_TMP/catalog.yaml"
calls="$HARNESS_TMP/calls"
log() { echo "LOG $*" >>"$calls"; }
die() { echo "DIE $*" >>"$calls"; exit 1; }

# The fake knows the action named in $ACTION_ID (none when empty) and the
# Post Creation trigger of flow 3 ($FLOW3) and flow 1 ($FLOW1), as JSON
# arrays of action ids. It records every write.
flow_json() {
  printf '{"flow":{"triggerActions":[{"triggerType":{"id":"3"},"actions":%s}]}}' \
    "$(printf '%s' "$1" | yq -p json -o json -I0 '[.[] | {"id": .}]')"
}
zitadel_call() {
  case "$1 $2" in
    "POST /management/v1/actions/_search")
      if [[ -n "$ACTION_ID" ]]; then
        printf '{"result":[{"id":"%s","script":"old"}]}' "$ACTION_ID"
      else
        printf '{}'
      fi ;;
    "POST /management/v1/actions") echo "CREATE" >>"$calls"; printf '{"id":"new1"}' ;;
    "PUT /management/v1/actions/"*) echo "UPDATE ${2##*/}" >>"$calls" ;;
    "DELETE /management/v1/actions/"*) echo "DELETE ${2##*/}" >>"$calls" ;;
    "GET /management/v1/flows/3") flow_json "$FLOW3" ;;
    "GET /management/v1/flows/1") flow_json "$FLOW1" ;;
    "POST /management/v1/flows/"*"/trigger/3") echo "SET flow ${2#/management/v1/flows/} $3" >>"$calls" ;;
    *) echo "UNEXPECTED $1 $2" >>"$calls"; return 1 ;;
  esac
}

run() { : >"$calls"; (ensure_signup_roles client1); cat "$calls"; }

cat >"$CATALOG_FILE" <<'YAML'
apps:
  - name: shop
    zitadel_roles: ["shop:user", "shop:admin"]
    zitadel_signup_roles: ["shop:user"]
YAML

# New action: created, then added to both flows next to what is there.
ACTION_ID="" FLOW3='["other"]' FLOW1='[]'
out="$(run)"
assert_contains "$out" "CREATE" "creates the action"
assert_contains "$out" 'SET flow 3/trigger/3 {"actionIds":["other","new1"]}' "adds it to Internal Authentication, keeping the others"
assert_contains "$out" 'SET flow 1/trigger/3 {"actionIds":["new1"]}' "adds it to External Authentication"
assert_contains "$out" "now runs after every self sign-up (External Authentication / Post Creation)" "says so for the provider flow"

# Existing install, on the Register flow only: only the provider flow is set.
ACTION_ID="a1" FLOW3='["a1"]' FLOW1='["x"]'
out="$(run)"
case "$out" in *"SET flow 3/"*) fail "set Internal Authentication again although a1 is on it (got: $out)" ;; esac
assert_contains "$out" 'SET flow 1/trigger/3 {"actionIds":["x","a1"]}' "adds an existing action to External Authentication"

# Already on both: no trigger writes.
ACTION_ID="a1" FLOW3='["a1"]' FLOW1='["a1"]'
case "$(run)" in *SET*) fail "wrote a trigger although the action is on both" ;; esac

# No sign-up roles any more: taken off both flows, others kept, then deleted.
cat >"$CATALOG_FILE" <<'YAML'
apps:
  - name: shop
    zitadel_roles: ["shop:user"]
YAML
ACTION_ID="a1" FLOW3='["a1","other"]' FLOW1='["a1"]'
out="$(run)"
assert_contains "$out" 'SET flow 3/trigger/3 {"actionIds":["other"]}' "removes it from Internal Authentication"
assert_contains "$out" 'SET flow 1/trigger/3 {"actionIds":[]}' "removes it from External Authentication"
assert_contains "$out" "DELETE a1" "deletes the action"
