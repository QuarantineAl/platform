#!/usr/bin/env bash
# ensure_signup_roles (provisioners/zitadel.sh) puts the app's sign-up action
# on the Post Creation trigger of both the Internal Authentication flow
# (Register form) and the External Authentication flow (first sign-in with
# an identity provider such as Google), keeps actions already there, and
# takes it off both when the app no longer lists zitadel_signup_roles.
# With zitadel_signup_role_choices it checks the list (never an admin role)
# and the generated script, run under node with a fake ctx and api, grants
# only a listed role, and otherwise the default.
# Zitadel is replaced by a fake zitadel_call.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/helpers.sh
source "$root/tests/helpers.sh"

eval "$(sed -n '/^FLOW_EXTERNAL_AUTHENTICATION=/,/^# --- the project id/p' "$root/provisioners/zitadel.sh")"

# Read by ensure_signup_roles.
# shellcheck disable=SC2034
name="shop" project_id="p1" CATALOG_FILE="$HARNESS_TMP/catalog.yaml"
# shellcheck disable=SC2034
org_root="$HARNESS_TMP/org" env="dev"
settings="$org_root/environments/dev/settings.env"
mkdir -p "$(dirname "$settings")"
calls="$HARNESS_TMP/calls"
body_file="$HARNESS_TMP/action_body"
log() { echo "LOG $*" >>"$calls"; }
warn() { echo "WARN $*" >>"$calls"; }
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
    "POST /management/v1/actions") echo "CREATE" >>"$calls"; printf '%s' "$3" >"$body_file"; printf '{"id":"new1"}' ;;
    "PUT /management/v1/actions/"*) echo "UPDATE ${2##*/}" >>"$calls"; printf '%s' "$3" >"$body_file" ;;
    "DELETE /management/v1/actions/"*) echo "DELETE ${2##*/}" >>"$calls" ;;
    "GET /management/v1/flows/3") flow_json "$FLOW3" ;;
    "GET /management/v1/flows/1") flow_json "$FLOW1" ;;
    "POST /management/v1/flows/"*"/trigger/3") echo "SET flow ${2#/management/v1/flows/} $3" >>"$calls" ;;
    *) echo "UNEXPECTED $1 $2" >>"$calls"; return 1 ;;
  esac
}

run() { : >"$calls" >"$body_file"; (ensure_signup_roles client1); cat "$calls"; }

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

# --- the script for an app without choices is unchanged ---------------------
# Existing installs must not see their action rewritten by this release.
cat >"$CATALOG_FILE" <<'YAML'
apps:
  - name: shop
    zitadel_roles: ["shop:user", "shop:admin"]
    zitadel_signup_roles: ["shop:user"]
YAML
ACTION_ID="" FLOW3='[]' FLOW1='[]'
run >/dev/null
expected_script='// Managed by the platform'"'"'s provisioners/zitadel.sh (catalog.yaml
// zitadel_signup_roles for '"'"'shop'"'"'). Changes made here are overwritten.
function signupRoles_shop(ctx, api) {
  var request = ctx.v1.authRequest;
  if (!request || request.applicationId !== "client1") {
    return;
  }
  api.v1.appendUserGrant({ projectID: "p1", roles: ["shop:user"] });
}'
assert_eq "$expected_script" "$(yq -p json '.script' <"$body_file")" "the script without choices is byte-for-byte the old one"

# --- choices: the catalog is checked -----------------------------------------
# check_catalog <zitadel_roles> <zitadel_signup_role_choices> — runs with an
# action already in place and prints what happened.
check_catalog() {
  printf 'apps:\n  - name: shop\n    zitadel_roles: %s\n    zitadel_signup_roles: ["shop:client"]\n    zitadel_signup_role_choices: %s\n' "$1" "$2" >"$CATALOG_FILE"
  ACTION_ID="a1" FLOW3='["a1"]' FLOW1='["a1"]'
  run
}
roles='["shop:client", "shop:pro", "shop:admin", "shop:admin_super", "shop:Admin-Billing", "shop:x"]'

out="$(check_catalog "$roles" '["shop:pro", "shop:missing"]')"
assert_contains "$out" "DIE zitadel_signup_role_choices for 'shop' lists 'shop:missing', which is not in its zitadel_roles" "refuses a choice not in zitadel_roles"
out="$(check_catalog "$roles" '["shop:pro"]')"
assert_contains "$out" "needs at least two roles" "refuses a single choice"
out="$(check_catalog "$roles" '["shop:pro", "shop:pro"]')"
assert_contains "$out" "lists a role twice" "refuses a repeated choice"
for admin in shop:admin shop:admin_super shop:Admin-Billing; do
  out="$(check_catalog "$roles" "[\"shop:pro\", \"${admin}\"]")"
  assert_contains "$out" "lists '${admin}', an admin role" "refuses the admin role ${admin}"
done
for out in "$(check_catalog "$roles" '["shop:pro", "shop:admin"]')" "$(check_catalog "$roles" '["shop:pro"]')"; do
  case "$out" in *UPDATE*|*CREATE*|*SET*|*DELETE*) fail "wrote to Zitadel although the catalog is invalid (got: $out)" ;; esac
done
# Names that only look like admin are fine.
out="$(check_catalog '["shop:client", "shop:administrator_trainee", "shop:pro"]' '["shop:pro", "shop:administrator_trainee"]')"
case "$out" in *DIE*) fail "refused a role that is not an admin role (got: $out)" ;; esac

# --- choices without a default still keep the action -------------------------
cat >"$CATALOG_FILE" <<'YAML'
apps:
  - name: shop
    zitadel_roles: ["shop:pro", "shop:client"]
    zitadel_signup_role_choices: ["shop:pro", "shop:client"]
YAML
ACTION_ID="a1" FLOW3='["a1"]' FLOW1='["a1"]'
out="$(run)"
case "$out" in *DELETE*|*DIE*) fail "removed or refused the action of an app with only choices (got: $out)" ;; esac
assert_contains "$out" "UPDATE a1" "rewrites the action with the choices"

# --- choices: what the generated script grants -------------------------------
cat >"$CATALOG_FILE" <<'YAML'
apps:
  - name: shop
    zitadel_roles: ["shop:client", "shop:pro", "shop:supplier", "shop:admin"]
    zitadel_signup_roles: ["shop:client"]
    zitadel_signup_role_choices: ["shop:pro", "shop:supplier", "shop:client"]
YAML
ACTION_ID="" FLOW3='[]' FLOW1='[]'
out="$(run)"
assert_contains "$out" "CREATE" "creates the action with choices"
assert_contains "$out" 'SET flow 3/trigger/3 {"actionIds":["new1"]}' "puts it on Internal Authentication"
assert_contains "$out" 'SET flow 1/trigger/3 {"actionIds":["new1"]}' "puts it on External Authentication"
yq -p json '.script' <"$body_file" >"$HARNESS_TMP/action.js"

if ! command -v node >/dev/null 2>&1; then
  echo "  skip: node not available, the generated script was not run"
else
  # grants <ctx.v1.authRequest as JSON> — the roles the script grants, as
  # JSON ("none" when it grants nothing).
  grants() {
    node -e '
      const fs = require("fs");
      const fn = new Function(fs.readFileSync(process.argv[1], "utf8") + "\nreturn signupRoles_shop;")();
      const out = [];
      fn({ v1: { authRequest: JSON.parse(process.argv[2]) } },
         { v1: { appendUserGrant: (g) => out.push(g) } });
      if (out.length === 0) { console.log("none"); }
      else if (out.length > 1 || out[0].projectID !== "p1") { console.log("BAD " + JSON.stringify(out)); }
      else { console.log(JSON.stringify(out[0].roles)); }
    ' "$HARNESS_TMP/action.js" "$1"
  }
  R="urn:zitadel:iam:org:project:role:"
  req() { printf '{"applicationId":"%s","request":{"oidc":{"scopes":%s}}}' "$1" "$2"; }

  assert_eq '["shop:pro"]' "$(grants "$(req client1 "[\"openid\",\"email\",\"${R}shop:pro\"]")")" "a listed choice is granted, alone"
  assert_eq '["shop:supplier"]' "$(grants "$(req client1 "[\"${R}shop:supplier\"]")")" "another listed choice"
  assert_eq '["shop:client"]' "$(grants "$(req client1 '["openid","email"]')")" "no choice: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"openid\",\"${R}shop:client\",\"${R}shop:pro\",\"${R}shop:supplier\",\"${R}shop:admin\"]")")" \
    "every role scope (Zitadel's own role assertion): the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}shop:pro\",\"${R}shop:supplier\"]")")" "two choices: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}shop:pro\",\"${R}shop:pro\"]")")" "the same choice twice: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}shop:admin\"]")")" "a forged admin role: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}other:pro\"]")")" "another project's role: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}shop:pro \"]")")" "a near miss: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}SHOP:PRO\"]")")" "another case: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}\"]")")" "an empty role: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}constructor\"]")")" "a prototype name: the default"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[{\"toString\":1},\"${R}shop:pro\",\"${R}shop:admin\"]")")" "non-string scopes do not count as a choice"
  assert_eq '["shop:client"]' "$(grants "$(req client1 '"urn:zitadel:iam:org:project:role:shop:pro"')")" "scopes as a string, not a list: the default"
  assert_eq '["shop:client"]' "$(grants '{"applicationId":"client1"}')" "no request at all: the default"
  assert_eq '["shop:client"]' "$(grants '{"applicationId":"client1","request":{"oidc":null}}')" "no OIDC request: the default"
  assert_eq 'none' "$(grants "$(req other-client "[\"${R}shop:pro\"]")")" "another app's sign-up: nothing"
  assert_eq 'none' "$(grants 'null')" "no auth request: nothing"

  # Without a default, no valid choice means no role.
  cat >"$CATALOG_FILE" <<'YAML'
apps:
  - name: shop
    zitadel_roles: ["shop:pro", "shop:client"]
    zitadel_signup_role_choices: ["shop:pro", "shop:client"]
YAML
  ACTION_ID="" FLOW3='[]' FLOW1='[]'
  run >/dev/null
  yq -p json '.script' <"$body_file" >"$HARNESS_TMP/action.js"
  assert_eq '["shop:client"]' "$(grants "$(req client1 "[\"${R}shop:client\"]")")" "without a default, a choice is still granted"
  assert_eq 'none' "$(grants "$(req client1 "[\"${R}shop:admin\"]")")" "without a default, a forged role gets nothing"
fi

# --- a second client, such as a phone app (zitadel_signup_extra_clients) -----
# with_extra <settings.env content> [<more catalog lines>]: runs with SHOP_APP_CLIENT_ID as the extra.
with_extra() {
  printf '%s\n' "$1" >"$settings"
  printf 'apps:\n  - name: shop\n    zitadel_roles: ["shop:client", "shop:pro"]\n    zitadel_signup_roles: ["shop:client"]\n    zitadel_signup_extra_clients: ["SHOP_APP_CLIENT_ID"]\n%s\n' "${2:-}" >"$CATALOG_FILE"
  ACTION_ID="" FLOW3='[]' FLOW1='[]'
  run
}
script() { yq -p json '.script' <"$body_file"; }

# Not filled in yet: the script is the one for a single client.
out="$(with_extra 'SHOP_APP_CLIENT_ID=')"
assert_contains "$(script)" 'request.applicationId !== "client1"' "an empty setting adds no client"
case "$out" in *WARN*|*DIE*) fail "complained about a setting that is still empty (got: $out)" ;; esac
out="$(with_extra 'OTHER=1')"
assert_contains "$out" "WARN zitadel_signup_extra_clients for 'shop' names SHOP_APP_CLIENT_ID" "warns when the setting is missing"
assert_contains "$(script)" 'request.applicationId !== "client1"' "a missing setting adds no client"

# A value that could end the text in the script is refused, before any write.
out="$(with_extra 'SHOP_APP_CLIENT_ID=1"];evil();["')"
assert_contains "$out" "DIE SHOP_APP_CLIENT_ID in environments/dev/settings.env is not a Zitadel client ID" "refuses a value that is not a client ID"
case "$out" in *CREATE*|*UPDATE*) fail "wrote to Zitadel although the client ID is invalid (got: $out)" ;; esac

if command -v node >/dev/null 2>&1; then
  for more in "" '    zitadel_signup_role_choices: ["shop:pro", "shop:client"]'; do
    with_extra 'SHOP_APP_CLIENT_ID=4242' "$more" >/dev/null
    script >"$HARNESS_TMP/action.js"
    assert_eq '["shop:client"]' "$(grants "$(req client1 '["openid"]')")" "the app's own client still gives the role (choices: '${more}')"
    assert_eq '["shop:client"]' "$(grants "$(req 4242 '["openid"]')")" "the extra client gives the role too (choices: '${more}')"
    assert_eq 'none' "$(grants "$(req 424 '["openid"]')")" "part of a client ID gives nothing (choices: '${more}')"
    assert_eq 'none' "$(grants "$(req other-client '["openid"]')")" "another app still gives nothing (choices: '${more}')"
    assert_eq 'none' "$(grants 'null')" "no auth request: nothing (choices: '${more}')"
  done
  assert_eq '["shop:pro"]' "$(grants "$(req 4242 "[\"${R}shop:pro\"]")")" "a choice works from the extra client"
fi
