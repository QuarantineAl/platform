#!/usr/bin/env bash
# An app with `zitadel_org` in its catalog entry lives in that Zitadel
# organization. ensure_app_org_id (provisioners/zitadel.sh) finds the org by
# name or creates it, and zitadel_call sends the org header only when one is
# set. Zitadel and docker are replaced by fakes.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/helpers.sh
source "$root/tests/helpers.sh"

eval "$(sed -n '/^ensure_app_org_id() {/,/^}/p' "$root/provisioners/zitadel.sh")"
real_zitadel_call="$(sed -n '/^zitadel_call() {/,/^}/p' "$root/provisioners/zitadel.sh")"

calls="$HARNESS_TMP/calls"
log() { echo "LOG $*" >>"$calls"; }
die() { echo "DIE $*" >>"$calls"; exit 1; }

# The fake answers the org search with $SEARCH_RESPONSE and records creates.
zitadel_call() {
  case "$1 $2" in
    "POST /v2/organizations/_search") echo "SEARCH $3" >>"$calls"; printf '%s' "$SEARCH_RESPONSE" ;;
    "POST /v2/organizations") echo "CREATE $3" >>"$calls"; printf '{"organizationId":"new1"}' ;;
    *) echo "UNEXPECTED $1 $2" >>"$calls"; return 1 ;;
  esac
}

run() { : >"$calls"; local id; id="$(ensure_app_org_id "$1")"; echo "ID $id" >>"$calls"; cat "$calls"; }

# Found by name: its id, nothing created.
SEARCH_RESPONSE='{"result":[{"id":"o42","name":"Wishora"}]}'
out="$(run Wishora)"
assert_contains "$out" 'SEARCH {"queries":[{"nameQuery":{"name":"Wishora","method":"TEXT_QUERY_METHOD_EQUALS"}}]}' "searches by exact name"
assert_contains "$out" "ID o42" "returns the existing org's id"
case "$out" in *CREATE*) fail "created an org that already exists" ;; esac

# Missing: created once, its new id returned.
SEARCH_RESPONSE='{"result":[]}'
out="$(run Wishora)"
assert_contains "$out" 'CREATE {"name":"Wishora"}' "creates the missing org"
assert_contains "$out" "ID new1" "returns the new org's id"
assert_contains "$out" "LOG created Zitadel organization 'Wishora'" "says what it created"

# A missing result field reads as "not found".
SEARCH_RESPONSE='{}'
assert_contains "$(run Wishora)" "ID new1" "an empty search response means create"

# Names that could break the JSON body are refused before any call.
out="$(run 'Bad"Org')"
assert_contains "$out" "DIE invalid zitadel_org" "refuses a quote in the name"
case "$out" in *SEARCH*|*CREATE*) fail "called Zitadel with an invalid org name" ;; esac
assert_contains "$(run 'a/b')" "DIE invalid zitadel_org" "refuses a slash in the name"

# A failed search stops the run.
zitadel_call() { return 1; }
assert_contains "$(run Wishora)" "DIE failed to search Zitadel organizations" "fails when the search fails"

# zitadel_call adds x-zitadel-orgid only when ZITADEL_ORG_HEADER is set.
eval "$real_zitadel_call"
docker() { cat >/dev/null; printf '%s\n' "$@"; }
# Read by zitadel_call.
# shellcheck disable=SC2034
DOMAIN="example.test" ZITADEL_NETWORK="edge" CURL_IMAGE="curl" provisioner_pat="pat"
ZITADEL_ORG_HEADER=""
case "$(zitadel_call GET /x)" in *x-zitadel-orgid*) fail "sent the org header with none set" ;; esac
ZITADEL_ORG_HEADER="o42"
assert_contains "$(zitadel_call GET /x)" "x-zitadel-orgid: o42" "sends the org header when set"
