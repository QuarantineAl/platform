# shellcheck shell=bash
# What the web panel reads about people (lib/people.sh).
# shellcheck source=tests/people_fakes.sh
source "$(dirname "$0")/people_fakes.sh"

# --- the list ----------------------------------------------------------------
reset
TOTAL=60 PEOPLE="$(list "$(person 11 ana@example.com 1)" "$(person 12 bo@example.com 1 "O'Brien \"Bo\" <b>")" "$(person 13 zoe@example.com 2 Zoë)")"
SAME="$(list "$(person 11 Ana@example.com 1)" "$(person 12 bo@example.com 1)" "$(person 77 BO@example.com 2)")"
GRANTS="$(list "$(grant 501 11 200 1 n8n:access n8n:admin)" "$(grant 502 11 300 2 my-shop:admin)" "$(grant 503 13 999 1 gone:role)")"
ADMINS="$(list "$(admin 11 IAM_OWNER)" "$(admin 12 PROJECT_OWNER)")"
out="$(ask people_list team 50 25 </dev/null)" || fail "people_list failed: $(cat "$errors")"
assert_eq 1 "$(wc -l <<<"$out" | tr -d ' ')" "one line"
assert_eq "60 3" "$(field "$out" '[.total, (.people | length)] | join(" ")')" "total and page"
assert_eq "n8n n8n:access,n8n n8n:admin,my-shop my-shop:admin" "$(field "$out" '[.people[0].roles[] | .app + " " + .role] | join(",")')" "roles in two organizations"
assert_eq "true false false" "$(field "$out" '[.people[].zitadel_admin | tostring] | join(" ")')" "only IAM and ORG roles make a Zitadel admin"
assert_eq "false true false" "$(field "$out" '[.people[].shared_email | tostring] | join(" ")')" "an address used twice, also outside this page"
assert_eq "true true false" "$(field "$out" '[.people[].team | tostring] | join(" ")')" "team"
assert_eq "O'Brien \"Bo\" <b>" "$(field "$out" '.people[1].name')" "a name with quotes"
assert_eq "Zoë" "$(field "$out" '.people[2].name')" "a name with accents"
assert_eq "0" "$(field "$out" '.people[2].roles | length')" "a role in a project of no app is left out"
assert_eq "active" "$(field "$out" '.people[0].state')" "state"
first="$(head -1 "$calls")"
assert_contains "$first" '"offset":"50"' "offset"
assert_contains "$first" '"limit":25' "limit"
assert_contains "$first" '{"organizationIdQuery":{"organizationId":"1"}}]' "the team is one organization"

ADMINS="$(admin 13 ORG_OWNER)"
assert_eq "true" "$(field "$(ask people_list team 0 50 </dev/null)" '.people[2].zitadel_admin')" "ORG_OWNER"

reset
out="$(printf '%s' 'a"},{"x' | ask people_list apps 0 50)" || fail "a search with quotes failed"
request="$(head -1 "$calls" | cut -d' ' -f3-)"
assert_contains "$request" '{"notQuery":{"query":{"organizationIdQuery"' "customers are everyone else"
assert_eq 'a"},{"x a"},{"x' "$(yq -p json '[.queries[] | .orQuery.queries[]? | (.emailQuery.emailAddress // .displayNameQuery.displayName)] | join(" ")' <<<"$request")" "the search stays text"

reset
PEOPLE=""
assert_eq '{"total":0,"people":[]}' "$(ask people_list team 0 50 </dev/null)" "nobody"
assert_eq 1 "$(wc -l < "$calls" | tr -d ' ')" "nobody: nothing more is asked"

for BROKEN in /v2/users ListAuthorizations ListAdministrators; do
  broken="$BROKEN"; reset; BROKEN="$broken"
  out="$(ask people_list team 0 50 </dev/null)" && fail "$broken fails: succeeded"
  assert_eq "" "$out" "$broken fails: prints nothing"
done

# --- the apps ----------------------------------------------------------------
reset
out="$(ask people_apps)" || fail "people_apps failed: $(cat "$errors")"
assert_eq "panel n8n my-shop" "$(field "$out" '[.apps[].app] | join(" ")')" "apps of this environment that have a login"
assert_eq "Panel n8n My shop" "$(field "$out" '[.apps[].title] | join(" ")')" "titles"
assert_eq "false false true" "$(field "$out" '[.apps[].open | tostring] | join(" ")')" "open to everyone"
assert_eq "Also asks for its own login." "$(field "$out" '.apps[1].note')" "the note"
assert_eq "n8n:access Admin n8n:extra" "$(field "$out" '[.apps[1].roles[].title] | join(" ")')" "roles, with one added by hand"
reset; BROKEN=ListProjectRoles
out="$(ask people_apps)" && fail "people_apps succeeded although Zitadel failed"
assert_eq "" "$out" "a failure prints nothing"

# --- sign-up -----------------------------------------------------------------
policy() {
  _fake_answer() {
    case "$2" in
      /admin/*) printf '{"policy":%s}\n' "$ALL" ;;
      *) printf '{"policy":%s}\n' "$OWN" ;;
    esac
  }
  ask people_signup
}
ALL='{"allowRegister":true}' OWN='{"isDefault":true,"allowRegister":true}'
assert_eq '{"open":true,"switchable":true}' "$(policy)" "on"
ALL='{}' OWN='{"isDefault":true}'
assert_eq '{"open":false,"switchable":true}' "$(policy)" "off"
ALL='{}' OWN='{"allowRegister":true}'
assert_eq '{"open":true,"switchable":false}' "$(policy)" "the organization's own policy counts: on"
ALL='{"allowRegister":true}' OWN='{}'
assert_eq '{"open":false,"switchable":false}' "$(policy)" "the organization's own policy counts: off"

# --- email -------------------------------------------------------------------
_fake_answer() { printf '%s\n' "$MAIL"; }
MAIL='{"result":[{"id":"1"}]}'; assert_eq '{"on":true}' "$(ask people_mail)" "a mail server"
MAIL='{}'; assert_eq '{"on":false}' "$(ask people_mail)" "none"

test_zitadel_calls_errors() {
  # The real function, with a curl that fails at the second request.
  local out
  out="$(
    # shellcheck source=../lib/people.sh
    source "$root/lib/people.sh"
    # Read by zitadel_calls.
    # shellcheck disable=SC2034
    provisioner_pat=secret-pat ZITADEL_NETWORK=n CURL_IMAGE=c
    docker() { cat > "$HARNESS_TMP/config"; printf '%s\n' "$FAKE_CURL"; return 22; }
    FAKE_CURL=$'{"result":[{"displayName":"Findme"}]}\n{"code":14,"message":"down","details":[{"id":"X-1","name":"Findme"}]}'
    printf 'GET\t/a\t-\nGET\t/b\t-\n' | zitadel_calls && echo "went on"
    FAKE_CURL='{"displayName":"Findme'
    printf 'GET\t/a\t-\n' | zitadel_calls && echo "went on"
  )"
  assert_eq $'{"code":14,"message":"down","id":"X-1"}\nno answer that can be read' "$out" "only the error, nobody's name"
  assert_contains "$(cat "$HARNESS_TMP/config")" "max-time = 20" "it never waits for ever"
}
test_zitadel_calls_errors
