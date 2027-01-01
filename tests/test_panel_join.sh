#!/usr/bin/env bash
# Tests for `quarantine panel join`, `leave` and `list`.
# shellcheck source=tests/panel_fakes.sh
source "$(dirname "$0")/panel_fakes.sh"

CODE="ABCD-EFGH-JKLM-NPQR"
ID="0b6e2c1a-1111-4222-8333-444455556666"
TOKEN="tok_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
export FAKE_REPLY="{\"id\":\"$ID\",\"token\":\"$TOKEN\"}"

join() { printf '%s\n' "$CODE" | "$q" panel join "$1" --code-stdin 2>&1; }
pj() { yq -p json -o json -I0 "$1" "$file"; }
curled() { grep -c '^curl' "$CALLS"; }

test_panel_join_local() {
  fresh
  local out; out="$(FAKE_PANEL_IP=172.18.0.9 join https://panel.dev.example.test)" || fail "join: $out"
  assert_contains "$(grep '^curl' "$CALLS")" "http://172.18.0.9:8080/agent/v1/join" "asks the container"
  assert_eq "[{\"id\":\"$ID\",\"panel\":\"https://panel.dev.example.test\",\"url\":\"http://quarantine-panel:8080\",\"token\":\"$TOKEN\"}]" "$(pj .)" "entry"
  assert_eq 640 "$(mode "$file")" "file mode"
  assert_contains "$(cat "$CALLS")" "chgrp quarantine-panel $QUARANTINE_PANEL_DIR/.panels.json" "the agent's group can read it"
  assert_contains "$(grep -B99 '^curl' "$CALLS")" "flock -w 5 9" "locked before the code is used"
  assert_contains "$(grep '^docker' "$CALLS")" ".State.Running" "only a running panel"
  assert_eq "{\"code\":\"$CODE\",\"environment\":\"dev\",\"domain\":\"dev.example.test\"}" "$(cat "$CURL_BODY")" "body"
}

# The panel's own address, but no panel here: do not ask anyone else.
test_panel_join_local_not_running() {
  fresh
  local out; out="$(join https://panel.dev.example.test)" && fail "joined"
  assert_contains "$out" "not running" "says so"
  assert_eq 0 "$(curled)" "nothing sent"
}

test_panel_join_remote() {
  fresh
  local out; out="$(join https://panel.example.test/)" || fail "join: $out"
  assert_eq '"https://panel.example.test"' "$(pj '.[0].url')" "url without the slash"
  assert_contains "$(grep '^curl' "$CALLS")" "https://panel.example.test/agent/v1/join" "asks the panel"
  assert_contains "$(grep '^curl' "$CALLS")" "--proto =https" "https only"
  [[ "$(grep '^curl' "$CALLS")" != *" -L"* && "$(grep '^curl' "$CALLS")" != *--location* ]] || fail "follows redirects"
}

test_panel_join_prod_only_local() {
  fresh
  use_env prod example.test
  local out; out="$(join https://panel.dev.example.test)" && fail "prod joined another server's panel"
  assert_contains "$out" "prod can only join the panel on its own server" "message"
  assert_eq 0 "$(curled)" "nothing sent"
  [[ ! -e "$file" ]] || fail "file written"
  out="$(FAKE_PANEL_IP=172.18.0.9 join https://panel.example.test)" || fail "prod's own panel: $out"
}

test_panel_join_bad_urls() {
  fresh
  local u
  for u in http://panel.example.test panel.example.test https:// 'https://panel.example.test/x' 'https://a@panel.example.test' 'https://panel.example.test?x' ''; do
    assert_fails "refuses '$u'" "$q" panel join "$u" --code-stdin <<< "$CODE"
  done
  assert_eq 0 "$(curled)" "nothing sent"
}

test_panel_join_refused_code() {
  fresh
  join https://panel.example.test >/dev/null
  local before out; before="$(cat "$file")"
  out="$(FAKE_REPLY='{"error":"no"}' FAKE_STATUS=403 join https://panel.example.test)" && fail "403 accepted"
  assert_contains "$out" "the code is wrong, used or expired" "403"
  FAKE_REPLY='{"error":"no"}' FAKE_STATUS=403 join https://panel.example.test >/dev/null
  assert_eq 4 "$?" "setup can tell it from other failures"
  out="$(FAKE_STATUS=500 join https://panel.example.test)" && fail "500 accepted"
  out="$(FAKE_CURL_FAIL=1 join https://panel.example.test)" && fail "no connection accepted"
  out="$(FAKE_REPLY='<html>' join https://panel.example.test)" && fail "a page that is not a panel accepted"
  out="$(FAKE_REPLY="{\"id\":\"x\",\"token\":\"a\\nb\"}" join https://panel.example.test)" && fail "a bad token accepted"
  assert_eq "$before" "$(cat "$file")" "file unchanged"
  out="$(printf 'no good\n' | "$q" panel join https://panel.example.test --code-stdin 2>&1)" && fail "malformed code accepted"
  assert_fails "a code needs a terminal or --code-stdin" "$q" panel join https://panel.example.test </dev/null
}

test_panel_join_twice_and_two() {
  fresh
  join https://panel.example.test >/dev/null
  FAKE_REPLY="{\"id\":\"$ID\",\"token\":\"tok_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\"}" join https://panel.example.test >/dev/null
  assert_eq 1 "$(pj length)" "same panel: one entry"
  assert_eq '"tok_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"' "$(pj '.[0].token')" "the new token"
  FAKE_PANEL_IP=172.18.0.9 join https://panel.dev.example.test >/dev/null
  assert_eq 2 "$(pj length)" "another panel: two"
  local out; out="$("$q" panel list 2>&1)"
  assert_contains "$out" "https://panel.example.test" "list"
  assert_contains "$out" "https://panel.dev.example.test" "list"
  [[ "$out" != *tok_* ]] || fail "list prints a token"
  "$q" panel leave https://panel.example.test >/dev/null 2>&1 || fail "leave"
  assert_eq '["https://panel.dev.example.test"]' "$(pj '[.[].panel]')" "the other stays"
  assert_fails "leaving a panel that was not joined" "$q" panel leave https://panel.example.test
}

test_panel_join_keeps_secrets_quiet() {
  fresh
  local out; out="$(join https://panel.example.test)"
  [[ "$out$(cat "$CALLS")" != *"$CODE"* ]] || fail "the code shows"
  [[ "$out$(cat "$CALLS")" != *tok_* ]] || fail "the token shows"
  assert_fails "a code as an argument" "$q" panel join https://panel.example.test "$CODE"
}

test_panel_join_damaged_file() {
  fresh
  echo '{broken' > "$file"
  local out; out="$(join https://panel.example.test)" && fail "wrote over a damaged file"
  assert_eq '{broken' "$(cat "$file")" "left as it was"
  assert_eq 0 "$(curled)" "the code is not used up"
}

test_panel_join_needs_setup() {
  fresh
  local out sub
  for sub in join leave list; do
    out="$(QUARANTINE_IN_CONTAINER=1 "$q" panel "$sub" https://panel.example.test 2>&1 </dev/null)" && fail "$sub ran in a container"
    assert_contains "$out" "run it on the server" "$sub in a container"
  done
  out="$(FAKE_UID=1000 join https://panel.example.test)" && fail "join as non-root"
  fresh bare
  out="$(join https://panel.example.test)" && fail "join before install"
  assert_contains "$out" "quarantine panel install" "says what to run first"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_panel_join'); do "$t"; done
