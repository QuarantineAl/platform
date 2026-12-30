# shellcheck shell=bash
# What the web panel may change about people, and what it may not
# (lib/people.sh). A refusal must come before any change.
# shellcheck source=tests/people_fakes.sh
source "$(dirname "$0")/people_fakes.sh"

ANA='{"user_id":"11","email":"ana@example.com"}'
with() { yq -p json -o json -I0 ". + $1" <<<"$ANA"; }

# refused <code> <what> <arguments> <function...>
refused() {
  local code="$1" what="$2" args="$3" out status
  shift 3
  out="$(ask "$@" <<<"$args")"; status=$?
  assert_eq "3 {\"code\":\"$code\"}" "$status $out" "$what"
  assert_eq "" "$(changes)" "$what: nothing was changed"
}
# done_with <expected output> <what> <arguments> <function...>
done_with() {
  local want="$1" what="$2" args="$3" out status
  shift 3
  : > "$calls"
  out="$(ask "$@" <<<"$args")"; status=$?
  assert_eq "0 $want" "$status $out" "$what ($(cat "$errors"))"
}

# --- Zitadel admins ----------------------------------------------------------
for role in IAM_OWNER ORG_OWNER IAM_ADMIN_IMPERSONATOR; do
  reset; ADMINS="$(admin 11 "$role")"
  refused zitadel_admin "remove an $role" "$ANA" person_remove
  refused zitadel_admin "invite an $role" "$ANA" person_invite
done
reset; BROKEN=ListAdministrators
out="$(ask person_remove <<<"$ANA")" && fail "removed someone although the admins could not be read"
assert_eq " " "$out $(changes)" "admins unknown: nothing happens"
grep -q '^DIE' "$errors" || fail "admins unknown: no reason given"

# --- panel admins ------------------------------------------------------------
reset; GRANTS="$(grant 501 11 100 1 panel:admin)"
refused panel_admin "remove a panel admin" "$ANA" person_remove
refused panel_admin "take panel:admin" "$(with '{"app":"panel","role":"panel:admin"}')" person_role take
reset
refused panel_admin "give panel:admin" "$(with '{"app":"panel","role":"panel:admin"}')" person_role add
refused panel_admin "give panel:admin through another app" "$(with '{"app":"n8n","role":"panel:admin"}')" person_role add
PEOPLE=""
refused panel_admin "add with panel:admin" '{"email":"new@example.com","given_name":"N","family_name":"W","roles":[{"app":"n8n","role":"n8n:access"},{"app":"panel","role":"panel:admin"}]}' person_add

# --- the wrong account -------------------------------------------------------
for f in person_remove person_invite "person_role add" "person_role take"; do
  args="$(with '{"app":"n8n","role":"n8n:access"}')"
  # shellcheck disable=SC2086 # words on purpose
  {
    reset; PEOPLE="$(person 12 ana@example.com 1)"; refused changed "$f: the email moved to another account" "$args" $f
    reset; PEOPLE=""; refused changed "$f: nobody has the email" "$args" $f
    reset; PEOPLE="$(list "$(person 11 ana@example.com 1)" "$(person 12 ana@example.com 2)")"; refused shared_email "$f: two accounts" "$args" $f
  }
done

# --- customers ---------------------------------------------------------------
reset; PEOPLE="$(person 11 ana@example.com 2)"
refused customer "remove an app's customer" "$ANA" person_remove
done_with '{}' "give a customer a role" "$(with '{"app":"my-shop","role":"my-shop:admin"}')" person_role add
assert_eq 'POST /management/v1/users/11/grants {"projectId":"300","roleKeys":["my-shop:admin"]} 2' "$(changes)" "in the app's own organization"

# --- roles -------------------------------------------------------------------
reset
refused unknown_role "a role that is not there" "$(with '{"app":"n8n","role":"n8n:nope"}')" person_role add
refused unknown_role "an app that is not there" "$(with '{"app":"nope","role":"n8n:access"}')" person_role add
GRANTS="$(grant 501 11 200 1 n8n:access n8n:extra)"
done_with '{}' "give a third role" "$(with '{"app":"n8n","role":"n8n:admin"}')" person_role add
assert_eq 'PUT /management/v1/users/11/grants/501 {"roleKeys":["n8n:access","n8n:admin","n8n:extra"]} 1' "$(changes)" "keeps the other two"
done_with '{}' "take one of two" "$(with '{"app":"n8n","role":"n8n:extra"}')" person_role take
assert_eq 'PUT /management/v1/users/11/grants/501 {"roleKeys":["n8n:access"]} 1' "$(changes)" "keeps the other"
done_with '{}' "give a role they have" "$(with '{"app":"n8n","role":"n8n:access"}')" person_role add
assert_eq "" "$(changes)" "nothing to do"
done_with '{}' "take a role they don't have" "$(with '{"app":"n8n","role":"n8n:admin"}')" person_role take
assert_eq "" "$(changes)" "nothing to do"
GRANTS="$(grant 501 11 200 1 n8n:access)"
done_with '{}' "take the last role" "$(with '{"app":"n8n","role":"n8n:access"}')" person_role take
assert_eq 'DELETE /management/v1/users/11/grants/501 - 1' "$(changes)" "the grant goes too"

# --- adding ------------------------------------------------------------------
NEW='{"email":"new@example.com","given_name":"Bo \"B\"","family_name":"Zoë","roles":[{"app":"n8n","role":"n8n:access"},{"app":"n8n","role":"n8n:admin"},{"app":"my-shop","role":"my-shop:admin"}]}'
reset
refused exists "add an address that has an account" "$NEW" person_add
reset; PEOPLE=""
refused unknown_role "add with a role that is not there" "${NEW/n8n:admin/n8n:nope}" person_add
done_with '{"user_id":"99","email_sent":true,"roles_failed":[]}' "add" "$NEW" person_add
created="$(changes | head -1)"
assert_eq 'Bo "B" Zoë 1' "$(cut -d' ' -f3- <<<"$created" | yq -p json '.profile.givenName + " " + .profile.familyName + " " + .organization.orgId')" "the name arrives unchanged"
assert_contains "$(changes)" 'POST /management/v1/users/99/grants {"projectId":"200","roleKeys":["n8n:access","n8n:admin"]} 1' "both roles of one app at once"
assert_contains "$(changes)" 'POST /management/v1/users/99/grants {"projectId":"300","roleKeys":["my-shop:admin"]} 2' "the other app"
done_with '{"user_id":"99","email_sent":true,"roles_failed":[]}' "add without roles" '{"email":"new@example.com","given_name":"N","family_name":"W","roles":[]}' person_add
real="$(declare -f _fake_answer)"
eval "${real/_fake_answer/_first_answer}"
_fake_answer() { [[ "$1 $3" != POST*'"300","roleKeys"'* ]] || { echo '{}'; return 1; }; _first_answer "$@"; }
done_with '{"user_id":"99","email_sent":true,"roles_failed":[{"app":"my-shop","role":"my-shop:admin"}]}' "one app refuses the role" "$NEW" person_add
eval "$real"

# --- the email ---------------------------------------------------------------
no_code() {
  ! grep -q ABC123 "$errors" || fail "$1: the code is in the log"
  ! grep -q -E 'returnCode|/resend' "$calls" || fail "$1: a code was asked for, or the wrong address used"
}
for kind in no-server refused; do
  reset; PEOPLE=""
  if [[ "$kind" == no-server ]]; then SMTP=""; else INVITE=broken; fi
  done_with '{"user_id":"99","email_sent":false,"roles_failed":[]}' "add, $kind" '{"email":"new@example.com","given_name":"N","family_name":"W","roles":[]}' person_add
  no_code "add, $kind"
  PEOPLE="$(person 11 ana@example.com 1)"
  out="$(ask person_invite <<<"$ANA")"
  assert_eq '3 {"code":"email_failed"}' "$? $out" "invite, $kind"
  no_code "invite, $kind"
done
reset
done_with '{}' "invite" "$ANA" person_invite
assert_eq 'POST /v2/users/11/invite_code {"sendCode":{}} ' "$(changes)" "invite"
INVITE=has_password
out="$(ask person_invite <<<"$ANA")"
assert_eq '3 {"code":"has_password"}' "$? $out" "invite someone who has a password"

# --- removing ----------------------------------------------------------------
reset; GRANTS="$(grant 501 11 200 1 n8n:access)"
done_with '{}' "remove" "$ANA" person_remove
assert_eq 'DELETE /v2/users/11 - ' "$(changes)" "remove"

# --- `quarantine user invite` ------------------------------------------------
issue="$(sed -n '/^issue_invite() {/,/^}/p' "$root/provisioners/zitadel.sh")"
eval "$issue"
smtp_configured() { return 0; }
zitadel_call() { echo "$1 $2 ${3:-}" >> "$calls"; }
: > "$calls"
issue_invite 11 ana@example.com 2>/dev/null
assert_eq 'POST /v2/users/11/invite_code {"sendCode":{}}' "$(cat "$calls")" "the CLI emails again too, also after a code was shown"
