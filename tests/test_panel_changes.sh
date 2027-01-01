#!/usr/bin/env bash
# Tests for the changes a panel may ask for: who allows them, what is
# refused, and that each runs once. provisioners/zitadel.sh is a fake that
# writes down its calls; the rules inside it are in test_zitadel_people_rules.sh.
# shellcheck source=tests/panel_fakes.sh
source "$(dirname "$0")/panel_fakes.sh"

mkdir -p "$repo/provisioners" "$d/keys"
export ASKED="$d/asked" QUARANTINE_KEYS_DIR="$d/keys"
cat > "$repo/provisioners/zitadel.sh" <<'FAKE'
#!/usr/bin/env bash
mode="$1"; shift 4
echo "$mode $* $(cat)" >> "$ASKED"
echo "a detail for the journal" >&2
case "$mode" in
  people-signup) echo "{\"open\":true,\"switchable\":${FAKE_SWITCHABLE:-true}}" ;;
  signup-set) echo "sign-up: changed" ;;
  *) [[ -z "${FAKE_OUT:-}" ]] || echo "$FAKE_OUT" ;;
esac
exit "${FAKE_EXIT:-0}"
FAKE
chmod +x "$repo/provisioners/zitadel.sh"
printf '#!/usr/bin/env bash\necho "apps: {}"\n' > "$fakes/sops"; chmod +x "$fakes/sops"
command -v sha256sum >/dev/null || { printf '#!/usr/bin/env bash\nshasum -a 256\n' > "$fakes/sha256sum"; chmod +x "$fakes/sha256sum"; }
touch "$d/keys/age-dev.txt" "$repo/environments/dev/secrets.sops.yaml" "$repo/.sops.yaml"
export FAKE_OUT='{}'

ID=0b6e2c1a-1111-4222-8333-444455556666
OTHER=0b6e2c1a-1111-4222-8333-444455557777
PERSON='"user_id":"11","email":"ana@example.com"'
soon() { echo $(( $(date +%s) + 600 )); } # a busy machine needs its time
# change <op> <args> [id] [expires_at] [actor as JSON]
change() { printf '{"op":"%s","id":"%s","expires_at":%s,"actor":%s,"args":%s}' "$1" "${3:-$ID}" "${4:-$(soon)}" "${5:-\"alice@example.com\"}" "$2"; }
api() { printf '%s\n' "$1" | "$q" panel api 2>"$d/journal"; }
code() { yq -p json '.code // "ok"' <<<"$1"; }
begin() { fresh; : > "$ASKED"; [[ -z "${1:-}" ]] || printf '%s\n' "$1" > "$QUARANTINE_PANEL_DIR/access"; }
asked() { wc -l < "$ASKED" | tr -d ' '; }

ALL_CHANGES="$(change person.add '{"email":"new@example.com","given_name":"N","family_name":"W","roles":[]}')
$(change person.invite "{$PERSON}")
$(change person.grant "{$PERSON,\"app\":\"n8n\",\"role\":\"n8n:access\"}")
$(change person.revoke "{$PERSON,\"app\":\"n8n\",\"role\":\"n8n:access\"}")
$(change person.remove "{$PERSON}")
$(change signup.set '{"open":true}')"
MACHINE='"user_id":"21","name":"report-bot"'
MACHINE_CHANGES="$(change machine.grant "{$MACHINE,\"app\":\"n8n\",\"role\":\"n8n:access\"}")
$(change machine.revoke "{$MACHINE,\"app\":\"n8n\",\"role\":\"n8n:access\"}")
$(change machine.remove "{$MACHINE}")"

test_panel_changes_smtp() {
  local out
  begin people
  assert_eq not_allowed "$(code "$(api "$(change smtp.test '{"email":"ana@example.com"}')")")" "a test message needs manage"
  begin manage
  assert_eq ok "$(code "$(api "$(change smtp.test '{"email":"ana@example.com"}')")")" "a test message"
  assert_eq 'smtp-test  {"email":"ana@example.com"}' "$(cat "$ASKED")" "what Zitadel's script gets"
  out="$(FAKE_EXIT=3 FAKE_OUT='{"code":"mail_login"}' api "$(change smtp.test '{"email":"ana@example.com"}' "$OTHER")")"
  assert_eq mail_login "$(code "$out")" "what the mail server refused"
  assert_eq bad_request "$(code "$(api "$(change smtp.test '{"email":"ana"}')")")" "not an address"
}

test_panel_changes_machines() {
  local level req out
  for level in "" view people; do
    begin "$level"
    while read -r req; do assert_eq not_allowed "$(code "$(api "$req")")" "'$level': ${req:0:22}"; done <<<"$MACHINE_CHANGES"
    assert_eq 0 "$(asked)" "'$level': nothing reached Zitadel"
  done
  while read -r req; do
    begin manage
    assert_eq ok "$(code "$(api "$req")")" "manage: ${req:0:22}"
  done <<<"$MACHINE_CHANGES"
  assert_contains "$(cat "$ASKED")" "machine-drop" "the last one"
  assert_contains "$(cat "$d/journal")" "machine.remove report-bot" "the journal names it"
  begin manage
  for req in '{"user_id":"21"}' '{"user_id":"21","name":"a b"}' '{"user_id":21,"name":"x"}'; do
    assert_eq bad_request "$(code "$(api "$(change machine.remove "$req")")")" "$req"
  done
  assert_eq 0 "$(asked)" "nothing reached Zitadel"
  out="$(FAKE_OUT='{"machines":[]}' api '{"op":"machine.list","args":{}}')"
  assert_eq '{"ok":true,"result":{"machines":[],"users":[]}}' "$out" "the list, on any level"
}

test_panel_changes_level() {
  local level req
  for level in "" view peoples; do
    begin "$level"
    while read -r req; do assert_eq not_allowed "$(code "$(api "$req")")" "'$level': ${req:0:22}"; done <<<"$ALL_CHANGES"
    assert_eq 0 "$(asked)" "'$level': nothing reached Zitadel"
    [[ ! -e "$QUARANTINE_PANEL_DIR/ops" ]] || fail "'$level': a refused change left a record"
  done
  for level in people manage; do
    while read -r req; do
      begin "$level"
      assert_eq ok "$(code "$(api "$req")")" "$level: ${req:0:22}"
    done <<<"$ALL_CHANGES"
  done
}

test_panel_changes_reads() {
  begin view
  local out
  out="$(FAKE_OUT='{"total":0,"people":[]}' api '{"op":"people.list","args":{"group":"team","search":"a \"b\" ü","offset":50,"limit":25}}')"
  assert_eq '{"ok":true,"result":{"total":0,"people":[]}}' "$out" "people.list at view"
  assert_eq 'people-list team 50 25 a "b" ü' "$(cat "$ASKED")" "people.list: what was asked"
  assert_eq ok "$(code "$(api '{"op":"people.apps"}')")" "people.apps"
  assert_eq '{"ok":true,"result":{"open":true,"switchable":true}}' "$(api '{"op":"signup.get"}')" "signup.get"
  assert_eq internal "$(code "$(FAKE_EXIT=1 api '{"op":"people.apps"}')")" "a read that fails"
}

test_panel_changes_once() {
  begin people
  local req first
  req="$(change person.remove "{$PERSON}")"
  first="$(FAKE_OUT='{"n":1}' api "$req")"
  assert_eq '{"ok":true,"result":{"n":1}}' "$first" "first"
  assert_eq "$first" "$(FAKE_OUT='{"n":2}' api "$req")" "the same request gets the first reply"
  assert_eq 1 "$(asked)" "and runs once"
  # Late, but it is a repeat: the answer is known.
  assert_eq "$first" "$(api "$(change person.remove "{$PERSON}" "$ID" 5)")" "a late repeat"
  assert_eq bad_request "$(code "$(api "$(change person.invite "{$PERSON}")")")" "the id of another change"
  assert_eq 1 "$(asked)" "still once"
  assert_eq 700 "$(mode "$QUARANTINE_PANEL_DIR/ops")" "the agent can't read the records"
  ! grep -q ana@ "$QUARANTINE_PANEL_DIR/ops"/* || fail "a record holds an email"
  assert_eq zitadel_admin "$(code "$(FAKE_OUT='{"code":"zitadel_admin"}' FAKE_EXIT=3 api "$(change person.remove "{$PERSON}" "$OTHER")")")" "a refusal"
  assert_eq zitadel_admin "$(code "$(api "$(change person.remove "{$PERSON}" "$OTHER")")")" "and the refusal again"
}

test_panel_changes_cut_off() {
  begin people
  local req; req="$(change person.remove "{$PERSON}")"
  # The server stopped after the start was written down.
  api "$req" >/dev/null
  yq -i -p json -o json '.reply = null' "$QUARANTINE_PANEL_DIR/ops/$ID.json"
  assert_eq unconfirmed "$(code "$(api "$req")")" "began and never finished"
  : > "$QUARANTINE_PANEL_DIR/ops/$OTHER.json"
  assert_eq bad_request "$(code "$(api "$(change person.remove "{$PERSON}" "$OTHER")")")" "an empty record: never run again"
  assert_eq 1 "$(asked)" "not run a second time"
}

test_panel_changes_time() {
  begin people
  assert_eq expired "$(code "$(api "$(change person.remove "{$PERSON}" "$ID" $(( $(date +%s) - 1 )))")")" "too late"
  assert_eq 0 "$(asked)" "too late: nothing done"
  api "$(change person.remove "{$PERSON}")" >/dev/null
  local dir="$QUARANTINE_PANEL_DIR/ops" ago
  for ago in 23 25; do
    echo '{}' > "$dir/$ago.json"
    touch -d "$ago hours ago" "$dir/$ago.json" 2>/dev/null || touch -t "$(date -v-${ago}H +%Y%m%d%H%M)" "$dir/$ago.json"
  done
  api "$(change person.invite "{$PERSON}" "$OTHER")" >/dev/null
  [[ -e "$dir/23.json" && ! -e "$dir/25.json" ]] || fail "records are kept for a day: $(ls "$dir")"
}

test_panel_changes_bad_requests() {
  begin people
  local req long; long="$(head -c 101 /dev/zero | tr '\0' a)"
  while read -r req; do
    [[ -z "$req" ]] || assert_eq bad_request "$(code "$(api "$req")")" "${req:0:150}"
  done <<EOF2
{"op":"person.remove","args":{$PERSON}}
$(change person.remove "{$PERSON}" not-an-id)
$(change person.remove "{$PERSON}" ../../../etc/x)
$(change person.remove "{$PERSON}" "$ID" '"soon"')
$(change person.remove "{$PERSON}" "$ID" null)
$(change person.remove "{$PERSON}" "$ID" "$(soon)" 5)
$(change person.remove '{"user_id":"11"}')
$(change person.remove '{"user_id":11,"email":"ana@example.com"}')
$(change person.remove '{"user_id":"11/x","email":"ana@example.com"}')
$(change person.remove '{"user_id":"11","email":"ana@example"}')
$(change person.remove '{"user_id":"11","email":"a\"b@example.com"}')
$(change person.remove '{"user_id":"11","email":"ana@example.com\nx"}')
$(change person.remove '[]')
$(change person.grant "{$PERSON,\"app\":\"n8n\"}")
$(change person.grant "{$PERSON,\"app\":\"N8N\",\"role\":\"a\"}")
$(change person.grant "{$PERSON,\"app\":\"n8n\",\"role\":\"a b\"}")
$(change person.add '{"email":"new@example.com","given_name":"","family_name":"W","roles":[]}')
$(change person.add '{"email":"new@example.com","given_name":" ","family_name":"W","roles":[]}')
$(change person.add '{"email":"new@example.com","given_name":"a\nb","family_name":"W","roles":[]}')
$(change person.add "{\"email\":\"new@example.com\",\"given_name\":\"$long\",\"family_name\":\"W\",\"roles\":[]}")
$(change person.add '{"email":"new@example.com","given_name":"N","family_name":"W"}')
$(change person.add '{"email":"new@example.com","given_name":"N","family_name":"W","roles":[{"app":"n8n"}]}')
$(change person.add "{\"email\":\"new@example.com\",\"given_name\":\"N\",\"family_name\":\"W\",\"roles\":[$(for i in 1 2 3 4 5 6 7 8 9 10; do printf '{"app":"a","role":"r%s"},' "$i"; done){\"app\":\"a\",\"role\":\"b\"}]}")
$(change signup.set '{"open":"yes"}')
{"op":"people.list","args":{"group":"all","search":"","offset":0,"limit":50}}
{"op":"people.list","args":{"group":"team","search":"","offset":0,"limit":51}}
{"op":"people.list","args":{"group":"team","search":"","offset":-1,"limit":50}}
{"op":"people.list","args":{"group":"team","search":"$long","offset":0,"limit":50}}
{"op":"people.list"}
EOF2
  assert_eq 0 "$(asked)" "nothing reached Zitadel"
  assert_eq unknown_op "$(code "$(api '{"op":"person.*"}')")" "not a pattern"
  assert_eq unknown_op "$(code "$(api '{"op":"status people.list"}')")" "not two at once"
}

test_panel_changes_letters() {
  begin people
  local name; name="$(printf 'Ж%.0s' {1..100})"
  assert_eq ok "$(code "$(api "$(change person.add "{\"email\":\"new@example.com\",\"given_name\":\"$name\",\"family_name\":\"W\",\"roles\":[]}")")")" "100 letters of two bytes"
  assert_eq ok "$(code "$(api "{\"op\":\"people.list\",\"args\":{\"group\":\"team\",\"search\":\"$name\",\"offset\":0,\"limit\":50}}")")" "and in a search"
  assert_eq bad_request "$(code "$(api "{\"op\":\"people.list\",\"args\":{\"group\":\"team\",\"search\":\"${name}Ж\",\"offset\":0,\"limit\":50}}")")" "101 are too many"
}

test_panel_changes_replies() {
  begin people
  local out
  out="$(FAKE_EXIT=1 FAKE_OUT="" api "$(change person.remove "{$PERSON}")")"
  assert_eq unconfirmed "$(code "$out")" "it broke off: nobody knows how far it came"
  [[ "$out" != *"a detail"* ]] || fail "the panel sees the journal's detail"
  assert_contains "$(cat "$d/journal")" "a detail for the journal" "the journal has it"
  assert_eq unconfirmed "$(code "$(FAKE_OUT=$'{}\n{}' api "$(change person.remove "{$PERSON}" "$OTHER")")")" "an answer of two lines"
  begin people
  assert_eq not_switchable "$(code "$(FAKE_SWITCHABLE=false api "$(change signup.set '{"open":false}')")")" "sign-up set elsewhere"
  ! grep -q signup-set "$ASKED" || fail "sign-up was changed"
  begin people
  assert_eq '{"ok":true,"result":{"open":false,"switchable":true}}' "$(api "$(change signup.set '{"open":false}')")" "sign-up"
  assert_eq "signup-set off " "$(tail -n 1 "$ASKED")" "nothing after the switch can fail"
  assert_contains "$(cat "$ASKED")" "signup-set off" "sign-up: off"
  # Asked again while the first is still at work: nobody knows yet.
  begin people
  mkdir "$QUARANTINE_PANEL_DIR/ops"; echo '{"hash":"x","reply":null}' > "$QUARANTINE_PANEL_DIR/ops/$ID.json"
  printf '#!/usr/bin/env bash\necho "$*" > "%s"\nexit 1\n' "$d/flock" > "$fakes/flock"
  assert_eq unconfirmed "$(code "$(api "$(change person.remove "{$PERSON}")")")" "still running"
  assert_eq "-w 60 8" "$(cat "$d/flock")" "it waited for the first"
  # No room for a second change at the same time.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$fakes/flock"
  begin people
  assert_eq busy "$(code "$(api "$(change person.remove "{$PERSON}")")")" "busy"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fakes/flock"
}

test_panel_changes_journal() {
  begin people
  api "$(change person.grant "{$PERSON,\"app\":\"n8n\",\"role\":\"n8n:admin\"}")" >/dev/null
  assert_contains "$(cat "$d/journal")" "panel change: person.grant ana@example.com n8n n8n:admin: started (asked by alice@example.com, as the panel says)" "it says so before it begins"
  assert_contains "$(cat "$d/journal")" "panel change: person.grant ana@example.com n8n n8n:admin: done (asked by alice@example.com, as the panel says)" "a change"
  api "$(change person.remove "{$PERSON}" "$OTHER" "$(soon)" '"a\nroot: fake line"')" >/dev/null
  assert_eq 0 "$(grep -c '^root: fake' "$d/journal")" "an actor can't add a line"
  begin view
  api "$(change person.remove "{$PERSON}")" >/dev/null
  assert_contains "$(cat "$d/journal")" "panel change: person.remove ana@example.com: not_allowed" "a refusal"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_panel_changes'); do "$t"; done
