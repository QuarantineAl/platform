# shellcheck shell=bash
# Shared setup for the tests of lib/people.sh: a Zitadel made of variables.
# `ask <function> [args]` runs one function the way provisioners/zitadel.sh
# does, with stdin passed on. Every request is written to $calls.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/helpers.sh
source "$root/tests/helpers.sh"
# shellcheck source=../lib/people.sh
source "$root/lib/people.sh"
# shellcheck source=../lib/machines.sh
source "$root/lib/machines.sh"

calls="$HARNESS_TMP/calls"
log() { echo "LOG $*" >&2; }
warn() { echo "WARN $*" >&2; }
die() { echo "DIE $*" >&2; exit 1; }

repo="$(mk_repo)"
# Read by lib/people.sh.
# shellcheck disable=SC2034
org_root="$repo" env=dev own_org_id=1 DOMAIN=example.test CATALOG_FILE="$repo/catalog.yaml" plaintext_file="$repo/secrets.yaml"
cat > "$repo/catalog.yaml" <<'YAML'
apps:
  - {name: panel, needs_oidc: true}
  - {name: n8n, title: n8n, needs_oidc: true, access_note: "Also asks for its own login."}
  - {name: my-shop, needs_oidc: true, zitadel_role_check: false}
  - {name: searxng}
  - {name: listmonk, needs_oidc: true}
YAML
cat > "$repo/environments/dev/manifest.yaml" <<'YAML'
apps: [{name: panel}, {name: n8n}, {name: my-shop}, {name: searxng}]
YAML
cat > "$repo/secrets.yaml" <<'YAML'
apps:
  panel: {zitadel_project_id: "100"}
  n8n: {zitadel_project_id: 200}
  my-shop: {zitadel_project_id: "300", zitadel_org_id: "2"}
  listmonk: {zitadel_project_id: "400"}
machines:
  report-bot: {client_secret: hunter2}
  empty-bot: {client_secret: CHANGEME}
YAML

# person <id> <email> <organization> [name] — one of Zitadel's users.
person() {
  ID="$1" EMAIL="$2" ORG="$3" NAME="${4:-Name $1}" yq -n -o json -I0 '{"userId": strenv(ID), "details": {"resourceOwner": strenv(ORG)}, "state": "USER_STATE_ACTIVE",
    "human": {"profile": {"displayName": strenv(NAME)}, "email": {"email": strenv(EMAIL), "isVerified": true}}}'
}
# machine <id> <name> [organization]
machine() { printf '{"userId":"%s","username":"%s","details":{"resourceOwner":"%s"},"machine":{"name":"%s"}}' "$1" "$2" "${3:-1}" "$2"; }
# grant <id> <user> <project> <organization> <role...>
grant() {
  local id="$1" user="$2" project="$3" org="$4" keys
  shift 4
  keys="$(printf '{"key":"%s"},' "$@")"
  printf '{"id":"%s","user":{"id":"%s"},"project":{"id":"%s"},"organization":{"id":"%s"},"state":"STATE_ACTIVE","roles":[%s]}' "$id" "$user" "$project" "$org" "${keys%,}"
}
admin() { printf '{"user":{"id":"%s"},"instance":true,"roles":["%s"]}' "$1" "$2"; }
list() { local IFS=,; printf '%s' "$*"; }

reset() {
  : > "$calls"
  PEOPLE="$(person 11 ana@example.com 1)" SAME="" TOTAL="" GRANTS="" ADMINS="" SMTP='{"id":"s"}' BROKEN="" INVITE=ok MACHINES="" SECRET=0123456789abcdef-XYZ
}
_fake_answer() {
  local method="$1" path="$2" body="$3" n
  [[ -z "$BROKEN" || "$path" != *$BROKEN* ]] || { echo '{"message":"broken"}'; return 1; }
  case "$method $path" in
    "POST /v2/users")
      if [[ "$body" == *TYPE_MACHINE* ]]; then
        # shellcheck disable=SC2016
        ONLY="$(yq -p json '.queries[1].userNameQuery.userName // ""' <<<"$body")" yq -p json -o json -I0 '{"result": map(select(strenv(ONLY) == "" or .username == strenv(ONLY)))}' <<<"[$MACHINES]"
        return
      fi
      if [[ "$body" == *EQUALS_IGNORE_CASE* && -n "$SAME" ]]; then PEOPLE="$SAME"; fi
      n="$(yq -p json length <<<"[$PEOPLE]")"
      printf '{"details":{"totalResult":"%s"},"result":[%s]}\n' "${TOTAL:-$n}" "$PEOPLE" ;;
    *ListAuthorizations) printf '{"authorizations":[%s]}\n' "$GRANTS" ;;
    *ListAdministrators) IDS="$body" yq -p json -o json -I0 '((strenv(IDS) | @jsond) | .filters[0].inUserIdsFilter.ids) as $ids | {"administrators": map(select(.user.id as $id | $ids | contains([$id])))}' <<<"[$ADMINS]" ;;
    *ListProjectRoles)
      case "$body" in
        *'"100"'*) echo '{"projectRoles":[{"key":"panel:admin","displayName":"panel:admin"}]}' ;;
        *'"200"'*) echo '{"projectRoles":[{"key":"n8n:access"},{"key":"n8n:admin","displayName":"Admin"},{"key":"n8n:extra"}]}' ;;
        *'"300"'*) echo '{"projectRoles":[{"key":"my-shop:admin"}]}' ;;
        *) echo '{}' ;;
      esac ;;
    "POST /admin/v1/smtp/_search") printf '{"result":[%s]}\n' "$SMTP" ;;
    "POST /v2/users/human") echo '{"userId":"99","emailCode":"ABC123"}' ;;
    "POST /v2/users/new") echo '{"id":"77"}' ;;
    */secret) printf '{"clientSecret":"%s"}\n' "$SECRET" ;;
    */invite_code)
      case "$INVITE" in
        ok) echo '{}' ;;
        has_password) echo '{"code":9,"message":"already initialised (COMMAND-EF34g)"}'; return 1 ;;
        *) echo '{"code":13,"message":"no channel"}'; return 1 ;;
      esac ;;
    *) echo '{}' ;;
  esac
}
zitadel_calls() {
  local method path body org
  while IFS=$'\t' read -r method path body org; do
    printf '%s %s %s %s\n' "$method" "$path" "$body" "$org" >> "$calls"
    [[ "$body" == - ]] || yq -p json '.' <<<"$body" >/dev/null 2>&1 || { echo "not JSON: $body" >> "$calls"; return 1; }
    _fake_answer "$method" "$path" "$body" || return 1
  done
}

# ask — prints what the function prints; $? is its status; stderr is in $errors.
errors="$HARNESS_TMP/errors"
ask() { ( set -euo pipefail; "$@" ) 2>"$errors"; }
field() { yq -p json "$2" <<<"$1"; }
# The requests that change something.
changes() { grep -E '^(PUT|DELETE) |^POST (/v2/users/human|/v2/users/new|/v2/users/[0-9]|/management)' "$calls" || true; }
