# shellcheck shell=bash
# lib/people.sh — what the web panel can read and change about people. Used
# by provisioners/zitadel.sh, which sources it and sets what it needs:
# provisioner_pat, plaintext_file, own_org_id, CATALOG_FILE, org_root, env.
#
# Each function prints one line of JSON. A change that a rule refuses prints
# {"code":"<why>"} and exits with status 3, before anything was changed.
# Anything else that goes wrong dies, with the reason on stderr. The codes
# are listed in docs/superpowers/plans/2026-12-30-panel-stage-2-people.md.
#
#   people_list <team|apps> <offset> <limit>   the search text on stdin
#   people_apps                                apps and the roles they have
#   people_signup                              may anyone sign up by themselves
#   person_add|person_invite|person_remove     the arguments as JSON on stdin
#   person_role add|take                       the same

# Set by the script that sources this file.
# shellcheck disable=SC2154


# zitadel_calls — several requests in one curl container, because starting
# the container is the slow part. One request per line on stdin: method,
# path, body ("-" for none) and optionally the organization to act in,
# separated by tabs. Prints one answer per line. Stops at the first request
# that fails, prints its error and returns 1. Everything goes in on
# stdin: arguments are visible to every process on the server.
zitadel_calls() {
  local method path body org config="" want=0 out
  while IFS=$'\t' read -r method path body org; do
    (( want++ )) && config+=$'next\n'
    config+="$(printf 'silent\nshow-error\nfail-with-body\nfail-early\nmax-time = 20\nurl = "http://zitadel-api:8080%s"\nrequest = "%s"\nheader = "Authorization: Bearer %s"\nheader = "Host: auth.%s"\nheader = "Content-Type: application/json"\nwrite-out = "\\n"' \
      "$path" "$method" "$provisioner_pat" "$DOMAIN")"$'\n'
    [[ -z "$org" ]] || config+="header = \"x-zitadel-orgid: ${org}\""$'\n'
    if [[ "$body" != - ]]; then
      body="${body//\\/\\\\}"
      config+="data = \"${body//\"/\\\"}\""$'\n'
    fi
  done
  out="$(printf '%s' "$config" | docker run --rm -i --network "$ZITADEL_NETWORK" "$CURL_IMAGE" -K -)" \
    || { _zitadel_error "$out"; return 1; }
  out="$(printf '%s\n' "$out" | yq -p json -o json -I0 '.')" || return 1
  [[ "$(printf '%s\n' "$out" | wc -l)" -eq "$want" ]] || return 1
  printf '%s\n' "$out"
}

# _zitadel_error <what curl printed> — only the last answer's error. The good
# answers before it hold people's names, and this ends up in the journal.
_zitadel_error() {
  printf '%s\n' "$1" | yq -p json -o json -I0 '{"code": .code, "message": .message, "id": .details[0].id}' 2>/dev/null | tail -n 1 | grep . \
    || echo "no answer that can be read"
}

_ZITADEL_ROLES=/zitadel.project.v2.ProjectService/ListProjectRoles
_ZITADEL_GRANTS=/zitadel.authorization.v2.AuthorizationService/ListAuthorizations
_ZITADEL_ADMINS=/zitadel.internal_permission.v2.InternalPermissionService/ListAdministrators

_people_refuse() {
  printf '{"code":"%s"}\n' "$1"
  exit 3
}

# _people_line <n> <text>
_people_line() { sed -n "${1}p" <<<"$2"; }

# _people_projects — [{"app","project","org"}]: which Zitadel project, in
# which organization, belongs to which app.
_people_projects() {
  yq -o json -I0 '[(.apps // {}) | to_entries | .[] | select(.value.zitadel_project_id)
    | {"app": .key, "project": (.value.zitadel_project_id | tostring), "org": (.value.zitadel_org_id // "" | tostring)}]' "$plaintext_file"
}

# _people_about <ids as JSON> — the two requests that say what these people
# may do: their roles in apps, and what they are in Zitadel itself.
_people_about() {
  printf 'POST\t%s\t{"pagination":{"limit":1000},"filters":[{"inUserIds":{"ids":%s}}]}\n' "$_ZITADEL_GRANTS" "$1"
  printf 'POST\t%s\t{"pagination":{"limit":1000},"filters":[{"inUserIdsFilter":{"ids":%s}}]}\n' "$_ZITADEL_ADMINS" "$1"
}

# _people_with_email <emails as JSON> — the request that finds every account
# with one of these addresses, in any organization.
_people_with_email() {
  printf 'POST\t/v2/users\t%s\n' "$(EMAILS="$1" yq -n -o json -I0 '{"query": {"limit": 1000}, "queries": [{"typeQuery": {"type": "TYPE_HUMAN"}},
    {"orQuery": {"queries": [(strenv(EMAILS) | @jsond)[] | {"emailQuery": {"emailAddress": ., "method": "TEXT_QUERY_METHOD_EQUALS_IGNORE_CASE"}}]}}]}')"
}

people_list() {
  local search request users ids emails answers projects
  search="$(cat)"
  projects="$(_people_projects)" || die "could not read the apps' Zitadel projects"
  request="$(GROUP="$1" OFFSET="$2" LIMIT="$3" SEARCH="$search" ORG="$own_org_id" yq -n -o json -I0 '
    {"organizationIdQuery": {"organizationId": strenv(ORG)}} as $own
    | {"query": {"offset": strenv(OFFSET), "limit": env(LIMIT), "asc": true}, "sortingColumn": "USER_FIELD_NAME_EMAIL",
       "queries": ([
         {"on": true, "is": {"typeQuery": {"type": "TYPE_HUMAN"}}},
         {"on": strenv(GROUP) == "team", "is": $own},
         {"on": strenv(GROUP) == "apps", "is": {"notQuery": {"query": $own}}},
         {"on": strenv(SEARCH) != "", "is": {"orQuery": {"queries": [
           {"emailQuery": {"emailAddress": strenv(SEARCH), "method": "TEXT_QUERY_METHOD_CONTAINS_IGNORE_CASE"}},
           {"displayNameQuery": {"displayName": strenv(SEARCH), "method": "TEXT_QUERY_METHOD_CONTAINS_IGNORE_CASE"}}]}}}
       ] | map(select(.on)) | map(.is))}')" || die "could not build the search"
  users="$(printf 'POST\t/v2/users\t%s\n' "$request" | zitadel_calls)" || die "could not search Zitadel's users: ${users}"
  ids="$(yq -p json -o json -I0 '[(.result // [])[].userId]' <<<"$users")"
  if [[ "$ids" == '[]' ]]; then
    yq -p json -o json -I0 '{"total": (.details.totalResult // "0" | to_number), "people": []}' <<<"$users"
    return
  fi
  emails="$(yq -p json -o json -I0 '[(.result // [])[].human.email.email // "" | select(. != "")]' <<<"$users")"
  answers="$( { _people_about "$ids"; _people_with_email "$emails"; } | zitadel_calls)" \
    || die "could not read what these people may do: ${answers}"
  printf '{"own":"%s","users":%s,"grants":%s,"admins":%s,"same":%s,"projects":%s}' "$own_org_id" "$users" \
    "$(_people_line 1 "$answers")" "$(_people_line 2 "$answers")" "$(_people_line 3 "$answers")" "$projects" \
    | yq -p json -o json -I0 '. as $r
      | {"total": ($r.users.details.totalResult // "0" | to_number), "people": [$r.users.result[] | . as $u | {
          "user_id": .userId, "email": (.human.email.email // ""), "email_verified": (.human.email.isVerified // false),
          "name": (.human.profile.displayName // ""), "state": (.state // "" | sub("^USER_STATE_", "") | downcase),
          "team": (.details.resourceOwner == $r.own),
          "zitadel_admin": ([($r.admins.administrators // [])[] | select(.user.id == $u.userId) | (.roles // [])[] | select(test("^(IAM|ORG)_"))] | length > 0),
          "shared_email": ([($r.same.result // [])[] | select((.human.email.email | downcase) == ($u.human.email.email | downcase))] | length > 1),
          "roles": ([($r.grants.authorizations // [])[] | select(.user.id == $u.userId and .state != "STATE_INACTIVE") | . as $g
            | $r.projects[] | select(.project == $g.project.id) | .app as $app | $g.roles[] | {"app": $app, "role": .key}] | map(select(.app != null)))
        }]}'
}

people_apps() {
  local projects apps roles="[]" manifest="${org_root}/environments/${env}/manifest.yaml"
  projects="$(_people_projects)" || die "could not read the apps' Zitadel projects"
  apps="$(MANIFEST="$manifest" PROJECTS="$projects" yq -o json -I0 '(load(strenv(MANIFEST)) // {}) as $m
    | (strenv(PROJECTS) | @jsond) as $p
    | [(.apps // [])[] | select(.needs_oidc == true) | . as $a
       | select([($m.apps // [])[] | select(.name == $a.name)] | length > 0)
       | [$p[] | select(.app == $a.name)] as $mine | select(($mine | length) > 0)
       | {"app": .name,
          "title": ([(.title // "" | tostring), (.name | sub("-", " ") | (match("^.").string | upcase) + sub("^.", ""))] | map(select(. != "")) | .[0]),
          "open": (.zitadel_role_check == false), "note": (.access_note // "" | tostring), "project": $mine[0].project}]' "$CATALOG_FILE")" \
    || die "could not read the catalog"
  if [[ "$apps" != '[]' ]]; then
    roles="$(yq -p json '.[].project' <<<"$apps" | while read -r project; do
      printf 'POST\t%s\t{"projectId":"%s","pagination":{"limit":1000}}\n' "$_ZITADEL_ROLES" "$project"
    done | zitadel_calls)" || die "could not read the apps' roles: ${roles}"
    roles="[$(paste -sd, - <<<"$roles")]"
  fi
  printf '{"apps":%s,"roles":%s}' "$apps" "$roles" | yq -p json -o json -I0 '.roles as $roles
    | {"apps": [.apps | to_entries | .[] | .key as $i | .value | {"app": .app, "title": .title, "open": .open, "note": .note,
        "roles": [($roles[$i].projectRoles // [])[] | {"key": .key, "title": (.displayName // .key)}]}]}'
}

# What applies to the platform's own organization, and whether the
# platform's switch (`quarantine signup`) reaches it: an organization with a
# login policy of its own ignores the switch.
people_signup() {
  local answers
  answers="$(printf 'GET\t/admin/v1/policies/login\t-\nGET\t/management/v1/policies/login\t-\n' | zitadel_calls)" \
    || die "could not read the login policies: ${answers}"
  printf '{"all":%s,"own":%s}' "$(_people_line 1 "$answers")" "$(_people_line 2 "$answers")" | yq -p json -o json -I0 '
    (.own.policy.isDefault == true) as $switchable
    | {"open": (($switchable and .all.policy.allowRegister == true) or ($switchable == false and .own.policy.allowRegister == true)), "switchable": $switchable}'
}

# --- changes -----------------------------------------------------------------

# _person_args — reads the arguments; `_person_arg <name>` gives one of them.
_person_args() { PERSON_ARGS="$(cat)"; }
_person_arg() { NAME="$1" yq -p json '.[strenv(NAME)] // "" | tostring' <<<"$PERSON_ARGS"; }

# _person_find [extra request] — looks up the person of the arguments, and
# refuses when the id and the email are not one account any more. Sets
# PERSON_ID, PERSON_EMAIL, PERSON_ORG, PERSON_GRANTS, PERSON_ADMIN (true or
# false) and PERSON_EXTRA, the answer to the extra request.
# shellcheck disable=SC2120 # person_role passes one
_person_find() {
  local answers users found id
  PERSON_ID="$(_person_arg user_id)" PERSON_EMAIL="$(_person_arg email)"
  [[ "$PERSON_ID" =~ ^[0-9]{1,30}$ ]] || die "not a Zitadel user id"
  id="[\"${PERSON_ID}\"]"
  answers="$( { _people_with_email "$(EMAIL="$PERSON_EMAIL" yq -n -o json -I0 '[strenv(EMAIL)]')"; _people_about "$id"
    [[ -z "${1:-}" ]] || printf '%s\n' "$1"; } | zitadel_calls)" || die "could not look the person up: ${answers}"
  users="$(_people_line 1 "$answers")"
  found="$(yq -p json '(.result // []) | length' <<<"$users")"
  (( found <= 1 )) || _people_refuse shared_email
  [[ "$found" == 1 && "$(yq -p json '.result[0].userId' <<<"$users")" == "$PERSON_ID" ]] || _people_refuse changed
  PERSON_ORG="$(yq -p json '.result[0].details.resourceOwner' <<<"$users")"
  PERSON_GRANTS="$(_people_line 2 "$answers")"
  PERSON_ADMIN="$(yq -p json '[(.administrators // [])[].roles[] | select(test("^(IAM|ORG)_"))] | length > 0' <<<"$(_people_line 3 "$answers")")"
  PERSON_EXTRA="$(_people_line 4 "$answers")"
  [[ "$PERSON_ADMIN" == true || "$PERSON_ADMIN" == false ]] || die "could not tell whether the person is a Zitadel admin"
}

# _project_of <app> — sets PROJECT and PROJECT_ORG, or refuses.
_project_of() {
  local entry
  entry="$(_people_projects | APP="$1" yq -p json -o json -I0 '[.[] | select(.app == strenv(APP))][0]')"
  PROJECT="$(yq -p json '.project // ""' <<<"$entry")"
  PROJECT_ORG="$(yq -p json '.org // ""' <<<"$entry")"
  [[ "$PROJECT" =~ ^[0-9]+$ ]] || _people_refuse unknown_role
  [[ -n "$PROJECT_ORG" ]] || PROJECT_ORG="$own_org_id"
}

_roles_request() { printf 'POST\t%s\t{"projectId":"%s","pagination":{"limit":1000}}' "$_ZITADEL_ROLES" "$1"; }
_has_role() { ROLE="$2" yq -p json -e '[(.projectRoles // [])[] | select(.key == strenv(ROLE))] | length > 0' <<<"$1" >/dev/null 2>&1; }

# people_mail — can this Zitadel send email? {"on"}
people_mail() {
  local answer
  answer="$(printf 'POST\t/admin/v1/smtp/_search\t{}\n' | zitadel_calls)" || return 1
  yq -p json -o json -I0 '{"on": ([(.result // [])[] | select(.state != "SMTP_CONFIG_INACTIVE")] | length > 0)}' <<<"$answer"
}

# send_invite <user_id> — asks Zitadel to email a link for setting a
# password. 0: Zitadel took it. 4: the person has a password. 1: no email.
# Never asks for the code itself, so it can't end up anywhere.
send_invite() {
  local answer
  answer="$(people_mail)" || return 1
  [[ "$answer" == '{"on":true}' ]] || { warn "this Zitadel has no mail server set up"; return 1; }
  answer="$(printf 'POST\t/v2/users/%s/invite_code\t{"sendCode":{}}\n' "$1" | zitadel_calls)" && return 0
  # Zitadel's own id for "already initialised".
  [[ "$answer" != *COMMAND-EF34g* ]] || return 4
  warn "Zitadel did not send the email: ${answer}"
  return 1
}

person_add() {
  local count i app role answers email given family body id sent=true roles keys failed='[]' line
  local -A project=() org=() wanted=()
  local -a apps=()
  _person_args
  email="$(_person_arg email)" given="$(_person_arg given_name)" family="$(_person_arg family_name)"
  count="$(yq -p json '(.roles // []) | length' <<<"$PERSON_ARGS")"
  for (( i = 0; i < count; i++ )); do
    app="$(I="$i" yq -p json '.roles[env(I)].app' <<<"$PERSON_ARGS")"
    role="$(I="$i" yq -p json '.roles[env(I)].role' <<<"$PERSON_ARGS")"
    [[ "$role" != panel:admin ]] || _people_refuse panel_admin
    if [[ -z "${project[$app]:-}" ]]; then
      _project_of "$app"
      project[$app]="$PROJECT" org[$app]="$PROJECT_ORG" apps+=("$app")
    fi
    wanted[$app]+="${role}"$'\n'
  done
  answers="$( { _people_with_email "$(EMAIL="$email" yq -n -o json -I0 '[strenv(EMAIL)]')"
    for app in "${apps[@]}"; do _roles_request "${project[$app]}"; echo; done; } | zitadel_calls)" \
    || die "could not check the new account: ${answers}"
  [[ "$(yq -p json '(.result // []) | length' <<<"$(_people_line 1 "$answers")")" == 0 ]] || _people_refuse exists
  for i in "${!apps[@]}"; do
    roles="$(_people_line $((i + 2)) "$answers")"
    while read -r role; do
      [[ -z "$role" ]] || _has_role "$roles" "$role" || _people_refuse unknown_role
    done <<<"${wanted[${apps[i]}]}"
  done

  body="$(EMAIL="$email" GIVEN="$given" FAMILY="$family" ORG="$own_org_id" yq -n -o json -I0 '{"username": strenv(EMAIL), "organization": {"orgId": strenv(ORG)},
    "profile": {"givenName": strenv(GIVEN), "familyName": strenv(FAMILY)}, "email": {"email": strenv(EMAIL), "sendCode": {}}}')"
  answers="$(printf 'POST\t/v2/users/human\t%s\n' "$body" | zitadel_calls)" || die "Zitadel did not create the account: ${answers}"
  id="$(yq -p json '.userId // ""' <<<"$answers")"
  [[ "$id" =~ ^[0-9]+$ ]] || die "Zitadel gave no id for the new account"
  send_invite "$id" || sent=false
  # One grant per project, with all the roles in it.
  for app in "${apps[@]}"; do
    keys="$(KEYS="${wanted[$app]}" yq -n -o json -I0 'strenv(KEYS) | split("\n") | map(select(. != "")) | unique')"
    line="$(printf 'POST\t/management/v1/users/%s/grants\t{"projectId":"%s","roleKeys":%s}\t%s' "$id" "${project[$app]}" "$keys" "${org[$app]}")"
    if ! answers="$(zitadel_calls <<<"$line")"; then
      warn "the new account did not get its roles in ${app}: ${answers}"
      failed="$(FAILED="$failed" KEYS="$keys" APP="$app" yq -n -o json -I0 '(strenv(FAILED) | @jsond) + [(strenv(KEYS) | @jsond)[] | {"app": strenv(APP), "role": .}]')"
    fi
  done
  printf '{"user_id":"%s","email_sent":%s,"roles_failed":%s}\n' "$id" "$sent" "$failed"
}

person_invite() {
  local status=0
  _person_args
  _person_find
  [[ "$PERSON_ADMIN" == false ]] || _people_refuse zitadel_admin
  send_invite "$PERSON_ID" || status=$?
  case "$status" in
    0) echo '{}' ;;
    4) _people_refuse has_password ;;
    *) _people_refuse email_failed ;;
  esac
}

# person_role add|take [what finds the account]
person_role() {
  local how="$1" find="${2:-_person_find}" app role grant current new line answer
  _person_args
  app="$(_person_arg app)" role="$(_person_arg role)"
  [[ "$role" != panel:admin ]] || _people_refuse panel_admin
  _project_of "$app"
  "$find" "$(_roles_request "$PROJECT")"
  _has_role "$PERSON_EXTRA" "$role" || _people_refuse unknown_role
  grant="$(PROJECT="$PROJECT" yq -p json -o json -I0 '[(.authorizations // [])[] | select(.project.id == strenv(PROJECT))][0] // {}' <<<"$PERSON_GRANTS")"
  current="$(yq -p json -o json -I0 '[(.roles // [])[].key] | sort' <<<"$grant")"
  if [[ "$how" == add ]]; then
    new="$(ROLE="$role" yq -p json -o json -I0 '. + [strenv(ROLE)] | unique | sort' <<<"$current")"
  else
    new="$(ROLE="$role" yq -p json -o json -I0 'map(select(. != strenv(ROLE)))' <<<"$current")"
  fi
  if [[ "$new" != "$current" ]]; then
    line="/management/v1/users/${PERSON_ID}/grants"
    if [[ "$current" == '[]' ]]; then
      line="$(printf 'POST\t%s\t{"projectId":"%s","roleKeys":%s}\t%s' "$line" "$PROJECT" "$new" "$PROJECT_ORG")"
    else
      line+="/$(yq -p json '.id' <<<"$grant")" PROJECT_ORG="$(yq -p json '.organization.id' <<<"$grant")"
      if [[ "$new" == '[]' ]]; then
        line="$(printf 'DELETE\t%s\t-\t%s' "$line" "$PROJECT_ORG")"
      else
        line="$(printf 'PUT\t%s\t{"roleKeys":%s}\t%s' "$line" "$new" "$PROJECT_ORG")"
      fi
    fi
    answer="$(zitadel_calls <<<"$line")" || die "Zitadel did not change the role: ${answer}"
  fi
  echo '{}'
}

person_remove() {
  local answer panel
  _person_args
  _person_find
  [[ "$PERSON_ADMIN" == false ]] || _people_refuse zitadel_admin
  panel="$(_people_projects | yq -p json '[.[] | select(.app == "panel")][0].project // ""')" || die "could not read the apps' Zitadel projects"
  [[ "$(PANEL="$panel" yq -p json '[(.authorizations // [])[] | select(.project.id == strenv(PANEL)) | (.roles // [])[] | select(.key == "panel:admin")] | length' <<<"$PERSON_GRANTS")" == 0 ]] \
    || _people_refuse panel_admin
  [[ "$PERSON_ORG" == "$own_org_id" ]] || _people_refuse customer
  answer="$(printf 'DELETE\t/v2/users/%s\t-\n' "$PERSON_ID" | zitadel_calls)" || die "Zitadel did not delete the account: ${answer}"
  echo '{}'
}
