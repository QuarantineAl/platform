# shellcheck shell=bash
# Every `quarantine user` command finds the person by email
# (provisioners/zitadel.sh). Zitadel's search covers all organizations, so
# two people can have the same address: then nothing may happen to either.
# With no or one match the commands do what they always did.
# Zitadel is replaced by a fake zitadel_call.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/helpers.sh
source "$root/tests/helpers.sh"

# The user functions and the modes that use them, as written.
eval "$(sed -n '/^USER_PROJECTION=/,/^# The machine counterpart/p' "$root/provisioners/zitadel.sh")"
modes="$(sed -n '/^# user-list \/ user-show$/,/^# machine-list \/ machine-show/p' "$root/provisioners/zitadel.sh")"

calls="$HARNESS_TMP/calls"
log() { echo "LOG $*"; }
warn() { echo "WARN $*" >&2; }
die() { echo "DIE $*" >&2; exit 1; }
issue_invite() { echo "INVITE $1" >>"$calls"; }

# The fake finds $USERS and records every call that changes something.
zitadel_call() {
  case "$1 $2" in
    "POST /v2/users")
      [[ "$USERS" != broken ]] || return 1
      printf '%s' "$USERS" ;;
    "POST /management/v1/projects/p1/roles/_search") printf '{"result":[{"key":"notify:member"}]}' ;;
    "POST /management/v1/users/grants/_search") printf '%s' "$GRANTS" ;;
    "POST /v2/users/human") echo "$1 $2" >>"$calls"; printf '{"userId":"new1"}' ;;
    *) echo "$1 $2" >>"$calls" ;;
  esac
}

zitadel_call_private() { echo "PRIVATE $1 $2 $3" >>"$calls"; }
gen_password_complex() { echo 'New"Pass-1'; }
_json_escape_string() { printf '%s' "${1//\"/\\\"}"; }

# run <mode> — the command for ana@example.com, the way the script runs it.
# Prints what it says and then the changing calls. Read its status from $?
# afterwards: behind && or ||, bash would ignore the set -e inside.
run() {
  : >"$calls"
  (
    set -e
    # Read by the modes.
    # shellcheck disable=SC2034
    MODE="$1" email="ana@example.com" role="notify:member" name="notify" \
      project_id="p1" PROJECT_NAME="notify" org_id="o1" DOMAIN="example.test" \
      want_json="${JSON:-false}" want_invite=false want_password_stdin=false \
      given_name="" family_name="" list_query=""
    eval "$modes"
  ) 2>&1
  local status=$?
  cat "$calls"
  return "$status"
}

# user <id> <organization> — one entry of the search result.
user() {
  printf '{"userId":"%s","details":{"resourceOwner":"%s"},"username":"login-%s","state":"USER_STATE_ACTIVE","human":{"profile":{"givenName":"Given%s","familyName":"Family%s","displayName":"Display%s"},"email":{"email":"ana@example.com","isVerified":true}}}' \
    "$1" "$2" "$1" "$1" "$1" "$1"
}
NOBODY='{"details":{"totalResult":"0"}}'
ONE="{\"details\":{\"totalResult\":\"1\"},\"result\":[$(user u1 o1)]}"
TWO="{\"details\":{\"totalResult\":\"2\"},\"result\":[$(user u1 o1),$(user u2 o2)]}"
NO_GRANT='{}'
GRANT='{"result":[{"id":"g1","roleKeys":["notify:member"]}]}'

# --- two people have the address: refuse, change nothing ---------------------
USERS="$TWO" GRANTS="$GRANT"
for mode in user-show user-add user-invite user-password user-remove user-grant user-revoke; do
  out="$(run "$mode")"
  [[ $? -ne 0 ]] || fail "$mode: succeeded with two people for one address"
  assert_contains "$out" "DIE more than one Zitadel user has the email 'ana@example.com'" "$mode: says why"
  assert_contains "$out" "user u1 in organization o1" "$mode: lists the first"
  assert_contains "$out" "user u2 in organization o2" "$mode: lists the second"
  assert_contains "$out" "https://auth.example.test/ui/console" "$mode: says where to go on"
  assert_eq "1" "$(grep -c '^DIE' <<<"$out")" "$mode: one error"
  assert_eq "0" "$(grep -c -E '^(POST|PUT|DELETE) |^INVITE|no Zitadel user' <<<"$out" || true)" "$mode: nothing else happens"
  assert_eq "0" "$(grep -c -E 'Given|Family|Display|login-' <<<"$out" || true)" "$mode: no names"
done
out="$(JSON=true run user-show)"
[[ $? -ne 0 ]] || fail "user-show --json: succeeded with two people for one address"
assert_eq "0" "$(grep -c '"user"' <<<"$out" || true)" "user-show --json: prints no user"

# --- Zitadel counts two but returns one --------------------------------------
USERS="{\"details\":{\"totalResult\":\"2\"},\"result\":[$(user u1 o1)]}" GRANTS="$GRANT"
for mode in user-show user-add user-invite user-remove user-grant user-revoke; do
  out="$(run "$mode")"
  [[ $? -ne 0 ]] || fail "$mode: succeeded although Zitadel counts two"
  assert_contains "$out" "DIE more than one Zitadel user has the email 'ana@example.com'" "$mode: two counted, one returned"
  assert_eq "0" "$(grep -c -E '^(POST|PUT|DELETE) |^INVITE' <<<"$out" || true)" "$mode: two counted, nothing changes"
done

# --- one person: as before ---------------------------------------------------
USERS="$ONE" GRANTS="$NO_GRANT"
assert_contains "$(run user-show)" "userId: u1" "show"
assert_eq "u1" "$(JSON=true run user-show | yq -p json '.user.userId')" "show --json"
assert_contains "$(run user-add)" "already exists (u1)" "add leaves an existing user alone"
assert_eq "INVITE u1" "$(run user-invite)" "invite"
assert_contains "$(run user-remove)" "DELETE /v2/users/u1" "remove"
assert_contains "$(run user-grant)" "POST /management/v1/users/u1/grants" "grant"
GRANTS="$GRANT"
assert_contains "$(run user-revoke)" "DELETE /management/v1/users/u1/grants/g1" "revoke"

# --- nobody: as before -------------------------------------------------------
USERS="$NOBODY" GRANTS="$NO_GRANT"
assert_contains "$(run user-add)" "POST /v2/users/human" "add creates the user"
out="$(run user-remove)"
[[ $? -eq 0 ]] || fail "remove of nobody must succeed"
assert_contains "$out" "nothing to do" "remove of nobody"
out="$(run user-show)"
[[ $? -ne 0 ]] || fail "show of nobody succeeded"
assert_contains "$out" "DIE no Zitadel user with email 'ana@example.com'" "show of nobody"
for mode in user-invite user-grant user-revoke; do
  out="$(run "$mode")"
  [[ $? -ne 0 ]] || fail "$mode of nobody succeeded"
  assert_contains "$out" "quarantine user add ana@example.com --invite" "$mode of nobody"
done

# --- a search that fails is not "nobody" -------------------------------------
USERS=broken
for mode in user-add user-remove user-grant; do
  out="$(run "$mode")"
  [[ $? -ne 0 ]] || fail "$mode: succeeded although the search failed"
  assert_contains "$out" "failed to search Zitadel users" "$mode: says the search failed"
  assert_eq "0" "$(grep -c -E '^(POST|PUT|DELETE) |nothing to do|no Zitadel user' <<<"$out" || true)" "$mode: nothing else"
done

# --- a new first password -----------------------------------------------------
USERS="$ONE"
out="$(run user-password)" || fail "user-password: $out"
assert_contains "$out" 'New"Pass-1' "prints the new password"
assert_contains "$out" 'PRIVATE POST /v2/users/u1/password {"newPassword":{"password":"New\"Pass-1","changeRequired":true}}' "sent the private way, and must be changed"
USERS="$NOBODY"
out="$(run user-password)"
[[ $? -ne 0 ]] || fail "user-password for nobody"
assert_contains "$out" "no Zitadel user" "says who is missing"
assert_eq 0 "$(grep -c 'New"Pass' <<<"$out")" "no password then"
