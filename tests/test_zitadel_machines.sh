#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154 # what the fake reads, and what it sets
# What the web panel sees and changes about machine users (lib/machines.sh).
# shellcheck source=tests/people_fakes.sh
source "$(dirname "$0")/people_fakes.sh"

BOT='{"user_id":"21","name":"report-bot","app":"n8n","role":"n8n:access"}'
NEW='{"name":"new-bot","app":"n8n","role":"n8n:access"}'
OK='{"user_id":"77","secret":"0123456789abcdef-XYZ"}'
begin() { reset; MACHINES="$(list "$(machine 21 report-bot)" "$(machine 22 empty-bot)" "$(machine 23 login-client)" "$(machine 24 helper)")"; ADMINS="$(admin 24 ORG_USER_DELETER)"; }
# refused <code> <what> <arguments> <function...>
refused() {
  local code="$1" what="$2" args="$3" out status
  shift 3
  out="$(ask "$@" <<<"$args")"; status=$?
  assert_eq "3 {\"code\":\"$code\"}" "$status $out" "$what"
  assert_eq "" "$(changes)" "$what: nothing was changed"
}
as() { yq -p json -o json -I0 ". + $1" <<<"$BOT"; }

# --- the list ----------------------------------------------------------------
begin; GRANTS="$(list "$(grant 501 21 200 1 n8n:access n8n:admin)" "$(grant 502 22 999 1 other:role)")"
out="$(ask machine_list)" || fail "the list: $(cat "$errors")"
assert_eq '{"user_id":"21","name":"report-bot","locked":false,"saved":true,"roles":[{"app":"n8n","role":"n8n:access"},{"app":"n8n","role":"n8n:admin"}]}' \
  "$(yq -p json -o json -I0 '.machines[0]' <<<"$out")" "a machine user"
assert_eq '{"user_id":"22","name":"empty-bot","locked":false,"saved":false,"roles":[]}' "$(yq -p json -o json -I0 '.machines[1]' <<<"$out")" "no password, and a role of another project"
assert_eq "false false true true" "$(field "$out" '[.machines[].locked] | join(" ")')" "ours, and one with rights in Zitadel, are locked"
[[ "$out" != *hunter2* ]] || fail "the list has a password in it"
begin; MACHINES=""; assert_eq '{"machines":[]}' "$(ask machine_list)" "none"
begin; BROKEN=ListAdministrators; ask machine_list >/dev/null && fail "without knowing who is locked"

# --- changes -----------------------------------------------------------------
for f in machine_drop "machine_role add" "machine_role take"; do
  # shellcheck disable=SC2086 # words on purpose
  {
    begin; refused locked "$f: one of ours" "$(as '{"user_id":"23","name":"login-client"}')" $f
    begin; refused locked "$f: one with rights in Zitadel" "$(as '{"user_id":"24","name":"helper"}')" $f
    begin; refused changed "$f: the name is another account now" "$(as '{"user_id":"22"}')" $f
    begin; refused changed "$f: gone" "$(as '{"name":"gone"}')" $f
    begin; BROKEN=ListAdministrators; ask $f <<<"$BOT" >/dev/null && fail "$f: rights unknown"; assert_eq "" "$(changes)" "$f: rights unknown"
  }
done
begin; assert_eq '{}' "$(ask machine_drop <<<"$BOT")" "remove"
assert_eq 'DELETE /v2/users/21 - ' "$(changes)" "deletes it"
begin; assert_eq '{}' "$(ask machine_role add <<<"$BOT")" "give a role ($(cat "$errors"))"
assert_eq 'POST /management/v1/users/21/grants {"projectId":"200","roleKeys":["n8n:access"]} 1' "$(changes)" "gives it"
begin; refused panel_admin "the panel's admin" "$(as '{"app":"panel","role":"panel:admin"}')" machine_role add
begin; refused unknown_role "a role that is not there" "$(as '{"role":"n8n:nope"}')" machine_role add

# --- a new one ---------------------------------------------------------------
begin; assert_eq "$OK" "$(ask machine_make <<<"$NEW")" "a new one ($(cat "$errors"))"
assert_eq 3 "$(changes | wc -l | tr -d ' ')" "the account, its role, its password"
assert_contains "$(changes | head -n 1)" 'ACCESS_TOKEN_TYPE_JWT' "with tokens that apps can check"
grep -q 0123456789 "$errors" && fail "the password is in the log"
begin; refused exists "a name that is taken" '{"name":"report-bot","app":"n8n","role":"n8n:access"}' machine_make
begin; refused unknown_role "a role that is not there" '{"name":"new-bot","app":"n8n","role":"n8n:nope"}' machine_make
begin; refused panel_admin "the panel's admin" '{"name":"new-bot","app":"panel","role":"panel:admin"}' machine_make
for what in grants secret short; do
  begin; if [[ "$what" == short ]]; then SECRET=x; else BROKEN="/$what"; fi
  out="$(ask machine_make <<<"$NEW")" && fail "$what broke: must fail"
  assert_eq "" "$out" "$what broke: nothing on stdout"
  assert_eq 'DELETE /v2/users/77 - ' "$(changes | tail -n 1)" "$what broke: deleted again"
done
