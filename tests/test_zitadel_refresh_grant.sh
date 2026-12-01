#!/usr/bin/env bash
# ensure_refresh_grant (provisioners/zitadel.sh) adds the refresh-token
# grant to an existing Zitadel Application that lacks it, and leaves one
# that has it alone. Zitadel is replaced by a fake zitadel_call.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/helpers.sh
source "$root/tests/helpers.sh"

eval "$(sed -n '/^ensure_refresh_grant() {/,/^}/p' "$root/provisioners/zitadel.sh")"

# Read by ensure_refresh_grant.
# shellcheck disable=SC2034
project_id="p1" PROJECT_NAME="lazzaretto"
calls="$HARNESS_TMP/calls"
log() { echo "LOG $*" >>"$calls"; }
die() { echo "DIE $*" >>"$calls"; exit 1; }

# The fake answers ListApplications with $LIST_RESPONSE and records every
# UpdateApplication body.
zitadel_call() {
  case "$2" in
    */ListApplications) printf '%s' "$LIST_RESPONSE" ;;
    */UpdateApplication) echo "UPDATE $3" >>"$calls" ;;
    *) echo "UNEXPECTED $2" >>"$calls"; return 1 ;;
  esac
}

run() { : >"$calls"; (ensure_refresh_grant lazzaretto); cat "$calls"; }

# Missing: the grant is added, the existing one kept.
LIST_RESPONSE='{"applications":[{"applicationId":"a1","oidcConfiguration":{"grantTypes":["OIDC_GRANT_TYPE_AUTHORIZATION_CODE"]}}]}'
out="$(run)"
assert_contains "$out" 'UPDATE {"applicationId":"a1","projectId":"p1","oidcConfiguration":{"grantTypes":["OIDC_GRANT_TYPE_AUTHORIZATION_CODE","OIDC_GRANT_TYPE_REFRESH_TOKEN"]}}' "adds the refresh grant"
assert_contains "$out" "LOG allowed refresh tokens" "says what it changed"

# Already there: no update.
LIST_RESPONSE='{"applications":[{"applicationId":"a1","oidcConfiguration":{"grantTypes":["OIDC_GRANT_TYPE_AUTHORIZATION_CODE","OIDC_GRANT_TYPE_REFRESH_TOKEN"]}}]}'
assert_eq "" "$(run)" "leaves an app that has it alone"

# No grant types listed at all: only the refresh grant is added.
LIST_RESPONSE='{"applications":[{"applicationId":"a1","oidcConfiguration":{}}]}'
assert_contains "$(run)" '"grantTypes":["OIDC_GRANT_TYPE_REFRESH_TOKEN"]' "handles a missing grantTypes field"

# No such application: nothing to do.
LIST_RESPONSE='{"applications":[]}'
assert_eq "" "$(run)" "does nothing when the app is not found"

# A failed update stops the run.
LIST_RESPONSE='{"applications":[{"applicationId":"a1","oidcConfiguration":{"grantTypes":["OIDC_GRANT_TYPE_AUTHORIZATION_CODE"]}}]}'
zitadel_call() {
  case "$2" in
    */ListApplications) printf '%s' "$LIST_RESPONSE" ;;
    *) return 1 ;;
  esac
}
assert_contains "$(run)" "DIE failed to allow refresh tokens" "fails loudly when Zitadel refuses"
