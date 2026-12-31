# shellcheck shell=bash
# lib/change.sh — `quarantine change`: turn an app from the platform's
# catalog, SigNoz or the VPN on or off, or change an app's version, through
# git. Workflows run these
# (change-component.yml, save-secrets.yml), and the web panel starts them.
# Needs lib/common.sh, lib/catalog.sh, lib/status.sh, lib/panel.sh and
# lib/orgfile.sh.
#
#   change_allow <action> <app> <version> <asked-at> <data>
#       on the server: may a panel ask for this here? Dies with the reason.
#   change_write <env> <action> <app> <version> <expected commit> <data> <id>
#       in a clone of the organization's repository: changes the one entry in
#       the manifest, checks it, commits and pushes. Prints the commit.
#   change_unsaved <folder>
#       on the server: when it generated secrets that git does not have,
#       copies the secrets file there. Prints true or false.
#   change_save <env> <folder>
#       in a clone: commits and pushes what change_unsaved copied.
#   change_pending
#       on the server: what is merged and not deployed here, as JSON.
#
# <action> is on, off, version or set. An empty version is the platform's
# default. <data> is JSON, and empty for the first three:
#   set   {"values": {"POSTGRES_MAX_CONNECTIONS": "200", "OTHER": null}}
#         null takes the setting back to its default (lib/settings.sh).
# <id> is the panel's own for this change. It goes into the commit, and the
# server reports the ids it has (lib/status.sh): that is how the panel sees
# that a change which failed arrived later after all.
#
# Writing happens in a clone, on GitHub's own machines unless the
# organization chose its servers (writes-on-server in the workflows).

CHANGE_VALID_S=900 # how long a request counts
CHANGE_TRIES=5
_CHANGE_NAME_RE='^[a-z][a-z0-9-]{0,62}$'
_CHANGE_VERSION_RE='^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$'
_CHANGE_ID_RE='^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
_CHANGE_SECRETS=secrets.sops.yaml

# change_lock <app> — why a panel may not change it: always (the platform
# needs it), platform (part of it), own (the organization's own app, which
# its own deploys add), bucket (an app keeps files in it: can't be turned
# off), or nothing.
change_lock() {
  local manifest="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml" components
  components="$(_status_components "$manifest")" || die "could not read the component lists"
  [[ "$(NAME="$1" yq -p json '[.[] | select(.name == strenv(NAME))] | length' <<<"$components")" != 0 ]] \
    || die "'$1' is not in the platform's catalog"
  NAME="$1" yq -p json '.[] | select(.name == strenv(NAME)) | .lock' <<<"$components"
}

# _change_switch <name> — the manifest key that turns this part of the
# platform on (observability, vpn), or nothing for an app.
_change_switch() {
  NAME="$1" yq '.components[] | select(.name == strenv(NAME)) | .wanted' "${QUARANTINE_CORE}/components.yaml"
}

# _change_valid <action> <app> <version> <data> — what may be asked at all.
_change_valid() {
  local lock
  [[ "$1" =~ ^(on|off|version|set)$ ]] || die "unknown change '$1' (on, off, version or set)"
  [[ "$2" =~ $_CHANGE_NAME_RE ]] || die "'$2' is not an app's name"
  if [[ "$1" == set ]]; then
    [[ -z "$3" ]] || die "settings take no version"
    _change_set_valid "$2" "$4"
    return
  fi
  [[ -z "$3" || "$3" =~ $_CHANGE_VERSION_RE ]] || die "'$3' is not a version"
  [[ "$1" != off || -z "$3" ]] || die "turning off takes no version"
  [[ -z "$4" ]] || die "'$1' takes no data"
  lock="$(change_lock "$2")" || exit 1
  case "$lock" in
    "") ;;
    bucket) [[ "$1" != off ]] || die "'$2' can't be turned off: an app keeps files in it" ;;
    own) die "'$2' is your own app: its own deploys turn it on and set its version" ;;
    *) die "'$2' is part of the platform and can't be changed from a panel" ;;
  esac
  [[ -z "$(_change_switch "$2")" || ( "$1" != version && -z "$3" ) ]] || die "'$2' has no version of its own"
}

# _change_set_valid <app> <data> — every value must be for a setting that this
# app declares, and fit it.
_change_set_valid() {
  local declared entry key setting value why
  (( ${#2} <= 20000 )) && yq -p json -e '(type == "!!map") and (length == 1) and has("values") and ((.values | type) == "!!map") and ((.values | length) > 0) and ((.values | length) <= 30)
      and ([.values[] | type] | all_c(. == "!!str" or . == "!!null"))' <<<"$2" >/dev/null 2>&1 || die "these settings can't be read"
  declared="$(settings_of "$1")" || exit 1
  while read -r entry; do
    key="$(yq -p json '.key' <<<"$entry")"
    setting="$(KEY="$key" yq -p json -o json -I0 '.[] | select(.key == strenv(KEY))' <<<"$declared")"
    [[ -n "$setting" ]] || die "'${key}' of '$1' can't be changed from a panel: its catalog entry doesn't declare it"
    [[ "$(yq -p json '.type' <<<"$setting")" != secret ]] || die "'${key}' is a secret, not a setting"
    [[ "$(yq -p json '.value | type' <<<"$entry")" != '!!null' ]] || continue
    # A line break at the end would get lost in $(...), and be let through.
    value="$(yq -p json -r '.value' <<<"$entry"; echo .)"; value="${value%$'\n'.}"
    why="$(setting_misfit "$setting" "$value")"
    [[ -z "$why" ]] || die "$(yq -p json '.title' <<<"$setting"): ${why}"
  done < <(yq -p json -o json -I0 '.values | to_entries | .[]' <<<"$2")
}

change_allow() {
  local now level
  _change_valid "$1" "$2" "$3" "$5"
  level="$(panel_level)" || exit 1
  [[ "$level" == manage ]] \
    || die "this server doesn't let panels change components. To allow it, on the server: quarantine panel access manage"
  now="$(date +%s)"
  [[ "$4" =~ ^[0-9]{10}$ ]] || die "the time of the request is missing"
  (( now - $4 <= CHANGE_VALID_S && $4 - now <= 300 )) \
    || die "this request is older than 15 minutes, so nothing was changed. Ask again"
  [[ "$1 $2" != "on vpn" || -f "${VPN_DIR}/server.key" ]] \
    || die "the VPN was never installed on this server. Do that once, as root: quarantine vpn install"
  log "allowed: $1 $2${3:+ }$3"
}

# --- in a clone of the organization's repository -----------------------------

# _change_is_on <app> <manifest>
_change_is_on() {
  [[ "$(NAME="$1" yq '[(.apps // [])[] | select(.name == strenv(NAME))] | length' "$2")" != 0 ]]
}

# _change_edit <action> <app> <version> <manifest>
_change_edit() {
  local key; key="$(_change_switch "$2")"
  if [[ -n "$key" ]]; then
    # Never on and to be turned off: nothing to write.
    [[ "$1" == on || "$(KEY="$key" yq '.[strenv(KEY)]' "$4")" != null ]] || return 0
    KEY="$key" ON="$([[ "$1" == on ]] && echo true || echo false)" yq -i '.[strenv(KEY)] = env(ON)' "$4"
    return
  fi
  case "$1" in
    off) NAME="$2" yq -i 'del(.apps[] | select(.name == strenv(NAME)))' "$4" ;;
    *)
      if ! _change_is_on "$2" "$4"; then
        [[ "$1" == on ]] || die "'$2' is off; turn it on first"
        NAME="$2" yq -i '.apps += [{"name": strenv(NAME)}]' "$4" || return 1
      fi
      if [[ -n "$3" ]]; then
        NAME="$2" VERSION="$3" yq -i '(.apps[] | select(.name == strenv(NAME)) | .version) = strenv(VERSION)' "$4"
      elif [[ "$1" == version ]]; then
        NAME="$2" yq -i 'del(.apps[] | select(.name == strenv(NAME)) | .version)' "$4"
      fi ;;
  esac
}

# _change_edit_set <app> <data> <environment's folder>
_change_edit_set() {
  local declared entry key value null manifest
  declared="$(settings_of "$1")" || return 1
  while read -r entry; do
    { read -r key; read -r null; read -r value; } < <(yq -p json -r '.key, .value == null, .value // ""' <<<"$entry")
    manifest="$(KEY="$key" yq -p json '.[] | select(.key == strenv(KEY)) | .manifest' <<<"$declared")"
    case "${manifest} ${null}" in
      "true true") KEY="$key" yq -i 'del(.[strenv(KEY)])' "$3/manifest.yaml" ;;
      "true false") KEY="$key" ON="$value" yq -i '.[strenv(KEY)] = env(ON)' "$3/manifest.yaml" ;;
      "false true") settings_unset "$3/settings.env" "$key" ;;
      *) settings_set "$3/settings.env" "$key" "$value" ;;
    esac || return 1
  done < <(yq -p json -o json -I0 '.values | to_entries | .[]' <<<"$2")
  [[ "$1" != postgres ]] || _change_postgres_fits "$3/settings.env"
}

# Two settings that only make sense together: a cache as big as the memory
# limit gets Postgres stopped, and with it every app.
_change_postgres_fits() {
  local key value
  local -a mb=()
  for key in POSTGRES_SHARED_BUFFERS POSTGRES_MEM_LIMIT; do
    value="$(cat "$1" "${QUARANTINE_CORE}/defaults.env" 2>/dev/null | sed -n "s/^${key}=//p" | head -n 1)"
    [[ "$value" =~ ^([0-9]+)([mMgG])[bB]?$ ]] || return 0 # written by hand, in another way
    if [[ "${BASH_REMATCH[2]}" == [gG] ]]; then mb+=($(( BASH_REMATCH[1] * 1024 ))); else mb+=("${BASH_REMATCH[1]}"); fi
  done
  (( mb[0] * 2 <= mb[1] )) || die "Postgres's cache can be at most half of its memory limit (${mb[1]} MB now)"
}

# _change_image <app> <version> — the image this version would run.
_change_image() {
  local file var image
  file="${QUARANTINE_CORE}/$(catalog_field "$1" compose_path)"
  var="$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')_VERSION"
  image="$(grep -oE "image:[[:space:]]*[^[:space:]]+\\\$\{${var}:-[^}]+\}" "$file" | head -n 1 | sed -E 's/^image:[[:space:]]*//')"
  [[ -n "$image" ]] || die "the version of '$1' can't be changed: the platform decides it"
  printf '%s\n' "${image%%\$\{*}$2"
}

_change_git() { git -C "$QUARANTINE_REPO" "$@"; }

# _change_push <subject> <id or ""> <file...> — commits these files. Fails when
# someone else pushed in the meantime.
_change_push() {
  local -a message=(-m "$1")
  [[ -z "$2" ]] || message+=(-m "Change-Id: $2")
  shift 2
  _change_git add -- "$@" || die "could not commit"
  _change_git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit --quiet "${message[@]}" || die "could not commit"
  _change_git push --quiet origin HEAD:main
}

# _change_newest — main as it is now, without anything left from a try before.
_change_newest() {
  _change_git fetch --quiet origin main || die "could not read the repository"
  _change_git checkout --quiet --force --detach FETCH_HEAD || die "could not read the repository"
}

change_write() {
  local env="$1" action="$2" app="$3" version="$4" expect="$5" data="$6" id="$7" file="environments/$1/manifest.yaml" subject try head needs compose image
  local -a files=("$file")
  [[ -z "$id" || "$id" =~ $_CHANGE_ID_RE ]] || die "that is not the id of the change"
  QUARANTINE_ENV="$env"
  for ((try = 1; try <= CHANGE_TRIES; try++)); do
    _change_newest
    head="$(_change_git rev-parse HEAD)"
    [[ -z "$expect" || "$head" == "$expect" ]] \
      || die "something was merged since you looked at the list, so nothing was changed. Look at it again"
    [[ -f "${QUARANTINE_REPO}/${file}" ]] || die "there is no ${file}"
    unset QUARANTINE_CATALOG_FILE # read again: it is another commit now
    catalog_init "$QUARANTINE_CORE" "$QUARANTINE_REPO"
    _change_valid "$action" "$app" "$version" "$data"
    if [[ "$action" == on || "$action" == version ]] && [[ -z "$(_change_switch "$app")" ]]; then
      needs="$(APP="$app" yq '.apps[] | select(.name == strenv(APP)) | .needs_bucket // false' "$(catalog_file "$QUARANTINE_CORE" "$QUARANTINE_REPO")")"
      [[ "$needs" != true ]] || _change_is_on garage "${QUARANTINE_REPO}/${file}" \
        || die "'${app}' keeps files, so it needs Garage: turn that on first"
      # Without its line there, it would run nothing, and say nothing.
      compose="${QUARANTINE_REPO}/environments/${env}/compose.yaml"
      [[ ! -f "$compose" ]] || _env_includes "$compose" "${QUARANTINE_REPO}/$(catalog_field "$app" compose_path)" \
        || die "environments/${env}/compose.yaml is written by hand and does not include '${app}'; add it there"
    fi
    case "$action" in
      on) subject="Turn on ${app} on ${env}" ;;
      off) subject="Turn off ${app} on ${env}" ;;
      version) if [[ -n "$version" ]]; then subject="Run ${app} ${version} on ${env}"; else subject="Run the default version of ${app} on ${env}"; fi ;;
      set) subject="Change the settings of ${app} on ${env}" ;;
    esac
    if [[ "$action" == set ]]; then
      files=("$file" "environments/${env}/settings.env")
      [[ -f "${QUARANTINE_REPO}/${files[1]}" ]] || : > "${QUARANTINE_REPO}/${files[1]}"
      _change_edit_set "$app" "$data" "${QUARANTINE_REPO}/environments/${env}" || die "could not change the settings"
    else
      _change_edit "$action" "$app" "$version" "${QUARANTINE_REPO}/${file}" || die "could not change ${file}"
    fi
    if _change_git diff --quiet -- "${files[@]}" && [[ -z "$(_change_git status --porcelain -- "${files[@]}")" ]]; then
      # Also when this step is repeated: go on to the deploy.
      log "git already says so"
      printf '%s\n' "$head"
      return 0
    fi
    if (( try == 1 )); then
      if [[ -n "$version" ]]; then
        image="$(_change_image "$app" "$version")" || exit 1
        docker manifest inspect "$image" >/dev/null 2>&1 || die "there is no image ${image}"
      fi
    fi
    check_org "$QUARANTINE_CORE" "$QUARANTINE_REPO" "$env" >&2 || die "the platform can't run this, so nothing was changed"
    if _change_push "$subject" "$id" "${files[@]}"; then
      log "$subject"
      _change_git rev-parse HEAD
      return 0
    fi
    warn "could not push (try ${try}); looking at what is there now"
  done
  die "could not write to the repository. If its main branch is protected, let GitHub Actions push to it"
}

# --- secrets that a server generated -------------------------------------------

change_unsaved() {
  local file="environments/${QUARANTINE_ENV}/${_CHANGE_SECRETS}"
  _change_git update-index -q --refresh || true
  if ! _change_git cat-file -e "HEAD:${file}" 2>/dev/null || _change_git diff --quiet HEAD -- "$file"; then
    echo false
    return 0
  fi
  mkdir -p "$1" && cp "${QUARANTINE_REPO}/${file}" "$1/new.yaml" \
    || die "could not copy ${file}"
  echo true
}

# _change_values <file> — one line for each secret: its path, a tab, its value.
_change_values() {
  yq -r 'del(.sops) | .. | select(kind == "scalar") | (path | @json) + "	" + (. | tostring)' "$1" | LC_ALL=C sort
}
# _change_keys <file> — who can decrypt it, without what changes on each save.
_change_keys() { yq -o json -I0 '.sops | del(.mac, .lastmodified, .version) | sort_keys(..)' "$1"; }

# _change_secrets_new <new> <now> — may the server's file (new) replace the
# one in git (now)? Dies if not; returns 1 if it has nothing that git lacks.
# The file comes from a server, so nothing in it is trusted. A server only
# adds secrets: one that was broken into could else replace another's.
_change_secrets_new() {
  local new now wrong
  (( $(wc -c < "$1") <= 1000000 )) || die "the secrets file is too big"
  new="$(_change_values "$1")" && [[ -n "$new" ]] || die "the secrets file can't be read"
  now="$(_change_values "$2")" || die "the secrets file in git can't be read"
  wrong="$(cut -f2- <<<"$new" | grep -cvE '^(ENC\[AES256_GCM,data:[^]]*\])?$')" || true
  [[ "$wrong" == 0 ]] || die "the secrets file has a value that is not encrypted"
  [[ "$(_change_keys "$1")" == "$(_change_keys "$2")" ]] || die "the secrets file is encrypted for someone else than the one in git"
  # One line for each secret that differs: what is wrong, and its path.
  wrong="$(awk -F'\t' '
    NR == FNR { now[$1] = $2; next }
    { seen[$1] }
    !($1 in now) || (now[$1] == "" && $2 != "") { print "new\t" $1; next }
    now[$1] != $2 { print "other\t" $1 }
    END { for (path in now) if (!(path in seen)) print "lacks\t" path }
  ' <(printf '%s\n' "$now") <(printf '%s\n' "$new"))" || die "could not compare the secrets"
  now="$(awk -F'\t' '$1 == "other" { print $2; exit }' <<<"$wrong")"
  [[ -z "$now" ]] || die "${now} on the server is not the one in git. If someone changed it there on purpose, commit it through a pull request"
  grep -c '^new' <<<"$wrong" >/dev/null || return 1
  now="$(awk -F'\t' '$1 == "lacks" { print $2; exit }' <<<"$wrong")"
  [[ -z "$now" ]] || die "the server's secrets file lacks ${now}, which git has. Bring them together through a pull request"
}

change_save() {
  local env="$1" from="$2" file="environments/$1/${_CHANGE_SECRETS}" try
  [[ -f "$from/new.yaml" ]] || die "no secrets file in ${from}"
  for ((try = 1; try <= CHANGE_TRIES; try++)); do
    _change_newest
    [[ -f "${QUARANTINE_REPO}/${file}" ]] || die "there is no ${file}"
    _change_secrets_new "$from/new.yaml" "${QUARANTINE_REPO}/${file}" || { log "git already has these secrets"; return 0; }
    cat "$from/new.yaml" > "${QUARANTINE_REPO}/${file}"
    if _change_push "Save the secrets that ${env} generated" "" "$file"; then log "saved the secrets of ${env}"; return 0; fi
    warn "could not push (try ${try}); looking at what is there now"
  done
  die "could not write to the repository. If its main branch is protected, let GitHub Actions push to it"
}

# --- what a deploy would bring -------------------------------------------------

change_pending() {
  local ref=refs/quarantine/pending list
  # A ref of its own: a deploy may be fetching origin/main right now.
  git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" fetch --quiet --no-write-fetch-head --refmap= origin "+refs/heads/main:${ref}" \
    || die "could not ask the repository what is new"
  list="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" log --first-parent -n 51 --format='%H %s' "HEAD..${ref}")" || die "could not read the commits"
  BASE="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" rev-parse HEAD)" \
  TIP="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" rev-parse "$ref")" LIST="$list" yq -n -o json -I0 '
    (strenv(LIST) | split("\n") | map(select(. != ""))) as $all
    | {"base": strenv(BASE), "head": strenv(TIP), "more": ($all | length > 50),
       "commits": ($all | .[0:50] | map({"sha": sub(" .*", ""), "title": (sub("^[0-9a-f]+ ", "") | .[0:200])}))}'
}
