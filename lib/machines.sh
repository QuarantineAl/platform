# shellcheck shell=bash
# lib/machines.sh — accounts for programs ("machine users"), as the web panel
# sees and changes them. Used by provisioners/zitadel.sh, like lib/people.sh,
# which must be sourced first: the same rules for output and refusals.
#
#   machine_list            every machine user, on stdout as JSON
#   machine_make            {"name","app","role"} on stdin: creates one with
#                           this role. Prints its password: {"user_id","secret"}
#   machine_role add|take   {"user_id","name","app","role"} on stdin
#   machine_drop            {"user_id","name"} on stdin: deletes one
#
# The platform's own machine users, and any that has rights in Zitadel
# itself, are locked: nothing here changes them.

# Set by the script that sources this file.
# shellcheck disable=SC2154

MACHINES_OURS="quarantine-provisioner login-client"
MACHINES_MAX=500

# _machines_find <one more condition as JSON> — the request that finds them.
_machines_find() {
  printf 'POST\t/v2/users\t{"query":{"limit":%s,"asc":true},"sortingColumn":"USER_FIELD_NAME_USER_NAME","queries":[{"typeQuery":{"type":"TYPE_MACHINE"}}%s]}\n' "$MACHINES_MAX" "${1:+,$1}"
}
_machines_named() { _machines_find "{\"userNameQuery\":{\"userName\":\"$1\",\"method\":\"TEXT_QUERY_METHOD_EQUALS\"}}"; }

machine_list() {
  local users ids answers projects saved
  projects="$(_people_projects)" || die "could not read the apps' Zitadel projects"
  saved="$(yq -o json -I0 '[(.machines // {}) | to_entries | .[] | {"key": .key, "secret": (.value.client_secret // "" | tostring)}] | map(select(.secret != "" and (.secret | test("^CHANGEME") | not)) | .key)' "$plaintext_file")" \
    || die "could not read which passwords are saved"
  users="$(_machines_find "" | zitadel_calls)" || die "could not search Zitadel's machine users: ${users}"
  ids="$(yq -p json -o json -I0 '[(.result // [])[].userId]' <<<"$users")"
  [[ "$ids" != '[]' ]] || { echo '{"machines":[]}'; return; }
  answers="$(_people_about "$ids" | zitadel_calls)" || die "could not read what the machine users may do: ${answers}"
  printf '{"users":%s,"grants":%s,"admins":%s,"projects":%s,"saved":%s}' "$users" \
    "$(_people_line 1 "$answers")" "$(_people_line 2 "$answers")" "$projects" "$saved" \
    | OURS="$MACHINES_OURS" yq -p json -o json -I0 '. as $r | (strenv(OURS) | split(" ")) as $ours
      | {"machines": [$r.users.result[] | . as $u | {
          "user_id": .userId, "name": .username,
          "locked": (([$ours[] | select(. == $u.username)] | length > 0) or ([($r.admins.administrators // [])[] | select(.user.id == $u.userId)] | length > 0)),
          "saved": ([$r.saved[] | select(. == $u.username)] | length > 0),
          "roles": ([($r.grants.authorizations // [])[] | select(.user.id == $u.userId and .state != "STATE_INACTIVE") | . as $g
            | $r.projects[] | select(.project == $g.project.id) | .app as $app | $g.roles[] | {"app": $app, "role": .key}] | map(select(.app != null)))
        }]}'
}

# _machine_find [extra request] — like _person_find, for a machine user. The
# id and the name must still be one account, and it must not be locked.
# shellcheck disable=SC2034,SC2120 # person_role calls it, and reads these
_machine_find() {
  local answers users
  PERSON_ID="$(_person_arg user_id)" MACHINE_NAME="$(_person_arg name)"
  [[ "$PERSON_ID" =~ ^[0-9]{1,30}$ ]] || die "not a Zitadel user id"
  [[ "$MACHINE_NAME" =~ ^[A-Za-z0-9._-]{1,200}$ ]] || die "not a machine user's name"
  answers="$( { _machines_named "$MACHINE_NAME"; _people_about "[\"${PERSON_ID}\"]"
    [[ -z "${1:-}" ]] || printf '%s\n' "$1"; } | zitadel_calls)" || die "could not look the machine user up: ${answers}"
  users="$(_people_line 1 "$answers")"
  [[ "$(ID="$PERSON_ID" NAME="$MACHINE_NAME" yq -p json '[(.result // [])[] | select(.userId == strenv(ID) and .username == strenv(NAME))] | length' <<<"$users")" == 1 ]] || _people_refuse changed
  PERSON_GRANTS="$(_people_line 2 "$answers")"
  [[ " ${MACHINES_OURS} " != *" ${MACHINE_NAME} "* ]] || _people_refuse locked
  [[ "$(yq -p json '(.administrators // []) | length' <<<"$(_people_line 3 "$answers")")" == 0 ]] || _people_refuse locked
  PERSON_EXTRA="$(_people_line 4 "$answers")"
}

machine_role() { person_role "$1" _machine_find; }

machine_drop() {
  local answer
  _person_args
  _machine_find
  answer="$(printf 'DELETE\t/v2/users/%s\t-\n' "$PERSON_ID" | zitadel_calls)" || die "Zitadel did not delete the machine user: ${answer}"
  echo '{}'
}

machine_make() {
  local name app role answers id secret=""
  _person_args
  name="$(_person_arg name)" app="$(_person_arg app)" role="$(_person_arg role)"
  [[ "$name" =~ ^[A-Za-z0-9._-]{1,200}$ ]] || die "not a machine user's name"
  [[ "$role" != panel:admin ]] || _people_refuse panel_admin
  _project_of "$app"
  answers="$( { _machines_named "$name"; _roles_request "$PROJECT"; echo; } | zitadel_calls)" || die "could not check the new machine user: ${answers}"
  [[ "$(yq -p json '(.result // []) | length' <<<"$(_people_line 1 "$answers")")" == 0 ]] || _people_refuse exists
  _has_role "$(_people_line 2 "$answers")" "$role" || _people_refuse unknown_role

  # The same account as `quarantine machine add` makes.
  answers="$(printf 'POST\t/v2/users/new\t{"organizationId":"%s","username":"%s","machine":{"name":"%s","description":"quarantine-managed automation account","accessTokenType":"ACCESS_TOKEN_TYPE_JWT"}}\n' \
    "$own_org_id" "$name" "$name" | zitadel_calls)" || die "Zitadel did not create the machine user: ${answers}"
  id="$(yq -p json '.userId // .id // ""' <<<"$answers")"
  [[ "$id" =~ ^[0-9]+$ ]] || die "Zitadel gave no id for the new machine user"
  # From here on, a half-made one is deleted again.
  if answers="$(printf 'POST\t/management/v1/users/%s/grants\t{"projectId":"%s","roleKeys":["%s"]}\t%s\nPOST\t/v2/users/%s/secret\t{}\n' \
      "$id" "$PROJECT" "$role" "$PROJECT_ORG" "$id" | zitadel_calls)"; then
    secret="$(yq -p json '.clientSecret // ""' <<<"$(_people_line 2 "$answers")")"
  else
    warn "Zitadel said: ${answers}"
  fi
  if [[ ! "$secret" =~ ^[[:graph:]]+$ ]] || (( ${#secret} < 16 || ${#secret} > 500 )); then
    printf 'DELETE\t/v2/users/%s\t-\n' "$id" | zitadel_calls >/dev/null || die "the machine user was only half made, and could not be deleted again. Remove it first"
    die "Zitadel did not finish the machine user, so it was deleted again"
  fi
  ID="$id" SECRET="$secret" yq -n -o json -I0 '{"user_id": strenv(ID), "secret": strenv(SECRET)}'
}
