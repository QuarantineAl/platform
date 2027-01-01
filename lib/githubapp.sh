# shellcheck shell=bash
# lib/githubapp.sh — this server's own app on GitHub. With it the server
# reads the organization's repository and registers its runners. It replaces
# a deploy key and a personal token. The web panel has another app.
# Needs lib/common.sh, lib/panel.sh, lib/setup.sh and lib/job.sh.
#
#   github_app_create <organization>  takes the code GitHub gave the browser
#       from fd 3 and fetches the app's key with it. Prints {"slug"}, or
#       {"code"} and fails.
#   github_app_files <plaintext secrets>  writes the two files below. `start`
#       calls it, so a rebuilt server has them again.
#   github_app_token [repository]     a token for one hour that can only read.
#   github_credential                 git's credential helper.
#   _job_github_connect               connects this server (lib/job.sh).
#
# The id and the key are in the encrypted secrets (core.github_app), and in
#   keys/github-app.pem   the key
#   keys/github-app.env   what the runner's compose file loads
# The key, the code and tokens are never arguments or in a log.

GITHUB_APP_API_VERSION=2026-03-10
_GITHUB_NAME_RE='^[A-Za-z0-9][A-Za-z0-9-]{0,38}$'

_github_pem() { printf '%s/github-app.pem' "$QUARANTINE_KEYS_DIR"; }
_github_env() { printf '%s/github-app.env' "$QUARANTINE_KEYS_DIR"; }
_github_app_get() { sed -n "s/^$1=//p" "$(_github_env)" 2>/dev/null; }

# _github <method> <path> <token or ""> [json] — prints the reply. Returns
# 1 when there is no such thing, 2 when GitHub doesn't answer, 3 when it
# refuses. The address goes in on stdin too: it can hold the code.
_github() {
  local reply status
  reply="$({ printf 'url = "https://api.github.com%s"\n' "$2"
      [[ -z "$3" ]] || printf 'header = "Authorization: Bearer %s"\n' "$3"
    } | curl -sS --max-time 20 -K - -X "$1" -H 'Accept: application/vnd.github+json' -H "X-GitHub-Api-Version: ${GITHUB_APP_API_VERSION}" \
        -A quarantine ${4:+--data "$4"} --write-out '\n%{http_code}' 2>/dev/null)" || return 2
  status="${reply##*$'\n'}"
  case "$status" in
    20[01]) printf '%s' "${reply%$'\n'*}" ;;
    404) return 1 ;;
    429|5*) return 2 ;;
    *) return 3 ;;
  esac
}

# _github_write <file> — stdin to a file of root's only, in one go.
_github_write() {
  local tmp
  ( umask 077; mkdir -p "$QUARANTINE_KEYS_DIR" ) && tmp="$(mktemp "$1.XXXXXX")" && cat > "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$1" \
    || die "could not write $1"
}

github_app_files() {
  local id login key
  id="$(secrets_get "$1" '.core.github_app.id')" key="$(secrets_get "$1" '.core.github_app.private_key')"
  if [[ -z "$id" || -z "$key" ]]; then
    rm -f "$(_github_env)" # else the runners would use both
    return 0
  fi
  login="$(secrets_get "$1" '.core.github_app.organization')"
  [[ "$id" =~ ^[0-9]{1,20}$ && "$login" =~ $_GITHUB_NAME_RE ]] || die "core.github_app in the secrets is not complete"
  [[ "$(cat "$(_github_pem)" 2>/dev/null)" == "$key" ]] || printf '%s\n' "$key" | _github_write "$(_github_pem)"
  printf 'APP_ID=%s\nAPP_LOGIN=%s\nAPP_PRIVATE_KEY_FILE=%s\n' "$id" "$login" "$(_github_pem)" | _github_write "$(_github_env)"
}

# _github_state — local, app (created, not connected), connected or saved
# (this server's files are on main).
_github_state() {
  local -a git=(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO")
  if "${git[@]}" config --get remote.origin.url >/dev/null 2>&1; then
    if "${git[@]}" cat-file -e "HEAD:environments/${QUARANTINE_ENV}/secrets.sops.yaml" 2>/dev/null; then echo saved; else echo connected; fi
  elif [[ -f "$(_github_env)" ]]; then echo app; else echo local; fi
}

_github_refuse() { printf '{"code":"%s"}' "$1"; return 1; }

# The runners of the connected organization are root here. Until there is one,
# whoever took over the panel could connect their own. So it can be connected
# only within a week after root allowed it, which setup does.
github_window() { setup_put github_until "$(( $(date +%s) + 7 * 86400 ))"; }
github_window_open() {
  local until
  until="$(setup_get github_until)"
  [[ "$until" =~ ^[0-9]{10}$ ]] && (( $(date +%s) < until ))
}

github_app_create() {
  local code="" reply rc=0 id slug login key plaintext
  IFS= read -r code <&3 || true
  [[ "$1" =~ $_GITHUB_NAME_RE && "$code" =~ ^[A-Za-z0-9_-]{1,100}$ ]] || { _github_refuse github_code; return; }
  # Only a server made with setup: others have their own way to git.
  [[ -f "$(_setup_dir)/setup.json" && "$(_github_state)" =~ ^(local|app)$ ]] || { _github_refuse already_connected; return; }
  github_window_open || { _github_refuse github_closed; return; }
  ! _job_alive || { _github_refuse busy; return; } # it connects the app from before
  reply="$(_github POST "/app-manifests/${code}/conversions" "")" || rc=$?
  case "$rc" in
    0) ;;
    2) _github_refuse github_down; return ;;
    *) _github_refuse github_code; return ;;
  esac
  { read -r id; read -r slug; read -r login; } < <(yq -p json -r '.id, .slug, .owner.login' <<< "$reply" 2>/dev/null)
  key="$(yq -p json -r '.pem // ""' <<< "$reply" 2>/dev/null)"
  [[ "$id" =~ ^[0-9]{1,20}$ && "$slug" =~ ^[a-z0-9-]{1,100}$ && "$login" =~ $_GITHUB_NAME_RE && "$key" == -----BEGIN*KEY-----* ]] \
    || { _github_refuse github_down; return; }
  [[ "${login,,}" == "${1,,}" ]] || { _github_refuse github_owner; return; }

  secrets_set "$QUARANTINE_REPO" "$QUARANTINE_ENV" .core.github_app.id "$id" >&2 \
    && secrets_set "$QUARANTINE_REPO" "$QUARANTINE_ENV" .core.github_app.organization "$login" >&2 \
    && secrets_set "$QUARANTINE_REPO" "$QUARANTINE_ENV" .core.github_app.private_key "$key" >&2 \
    || die "could not save the app's key"
  plaintext="$(secrets_decrypt_to_tmpfs "$QUARANTINE_REPO" "$QUARANTINE_ENV")" || die "could not read the secrets"
  trap_add "shred_file '${plaintext}'"
  github_app_files "$plaintext"
  shred_file "$plaintext"
  setup_put github_app "$slug"
  log "this server has its own app on GitHub: ${slug}"
  printf '{"slug":"%s"}\n' "$slug"
}

# --- asking as the app ----------------------------------------------------------

_github_b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# _github_jwt — proves that this is the app. Valid for nine minutes, from a
# minute ago: clocks differ.
_github_jwt() {
  local now part sign
  now="$(date +%s)"
  part="$(printf '{"alg":"RS256","typ":"JWT"}' | _github_b64).$(printf '{"iat":%s,"exp":%s,"iss":"%s"}' "$((now - 60))" "$((now + 480))" "$(_github_app_get APP_ID)" | _github_b64)"
  sign="$(printf '%s' "$part" | openssl dgst -sha256 -sign "$(_github_pem)" -binary 2>/dev/null | _github_b64)" && [[ -n "$sign" ]] || return 3
  printf '%s.%s' "$part" "$sign"
}

_github_installation() { local jwt; jwt="$(_github_jwt)" && _github GET "/orgs/$(_github_app_get APP_LOGIN)/installation" "$jwt"; }

# _github_token_of <installation id>
_github_token_of() {
  local jwt reply token
  jwt="$(_github_jwt)" && reply="$(_github POST "/app/installations/$1/access_tokens" "$jwt" '{"permissions":{"contents":"read"}}')" || return
  token="$(yq -p json -r '.token // ""' <<< "$reply")"
  [[ "$token" =~ ^[A-Za-z0-9._-]+$ ]] || return 2
  printf '%s\n' "$token"
}

github_app_token() {
  local found id
  found="$(_github_installation)" || return
  id="$(yq -p json '.id' <<< "$found")"
  [[ "$id" =~ ^[0-9]{1,20}$ ]] || return 2
  _github_token_of "$id"
}

# git asks for a name and a password, and says for which address. Saying
# nothing means: not mine.
github_credential() {
  local line protocol="" host="" token
  [[ "${1:-}" == get ]] || return 0
  while IFS= read -r line && [[ -n "$line" ]]; do
    case "$line" in protocol=*) protocol="${line#*=}" ;; host=*) host="${line#*=}" ;; esac
  done
  [[ "$protocol://$host" == https://github.com && -f "$(_github_env)" ]] || return 0
  token="$(github_app_token)" || die "GitHub gave no access to this server's app; was it deleted or suspended?"
  printf 'username=x-access-token\npassword=%s\n' "$token"
}

# --- connecting -----------------------------------------------------------------

_github_may() {
  case "$1" in
    1) die "the app isn't installed yet. Install it on GitHub, on your platform repository only" ;;
    2) die "GitHub doesn't answer. Try again in a moment" ;;
    *) die "GitHub refused this server's app. Was it deleted? Then create it again" ;;
  esac
}

# It changes nothing that stops it from running again, and sets origin last:
# until then the server doesn't count as connected.
_job_github_connect() {
  local found token rc=0 repositories repository org="$QUARANTINE_REPO" env="$QUARANTINE_ENV"
  [[ "$(_github_state)" == app ]] || die "there is no new app to connect"
  github_window_open || die "a server can be connected only within a week. To allow it again, on the server: sudo quarantine panel access manage"

  job_step app
  found="$(_github_installation)" || _github_may $?
  yq -p json -e '.suspended_at == null' <<< "$found" >/dev/null 2>&1 || die "the app is suspended on GitHub. Switch it on again there"
  [[ "$(yq -p json -o json -I0 '.permissions | sort_keys(.)' <<< "$found")" == '{"contents":"read","metadata":"read","organization_self_hosted_runners":"write"}' ]] \
    || die "the app has other rights on GitHub than the ones it was created with. Delete it there and create it again"
  [[ "$(yq -p json '.repository_selection' <<< "$found")" == selected ]] \
    || die "the app is installed on all repositories. On GitHub, choose only your platform repository"
  token="$(_github_token_of "$(yq -p json '.id' <<< "$found")")" || _github_may $?
  repositories="$(_github GET '/installation/repositories?per_page=2' "$token")" || _github_may $?
  [[ "$(yq -p json '.total_count' <<< "$repositories")" == 1 ]] \
    || die "the app is installed on more than one repository. On GitHub, choose only your platform repository"
  yq -p json -e '.repositories[0].private == true' <<< "$repositories" >/dev/null 2>&1 \
    || die "the repository is public. Make it private on GitHub first: it describes your servers"
  repository="$(yq -p json '.repositories[0].full_name' <<< "$repositories")"
  [[ "$repository" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || die "GitHub's answer can't be read"

  job_step repository
  _github_take_main "$repository"

  job_step runners
  _github_start_runners

  git -C "$org" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*' \
    && git -C "$org" config branch.main.remote origin && git -C "$org" config branch.main.merge refs/heads/main \
    && git -C "$org" config credential.https://github.com.helper "!$(core_base)/current/bin/quarantine github credential" \
    && git -C "$org" config remote.origin.url "https://github.com/${repository}.git" \
    || die "could not write to ${org}/.git"
  log "connected to ${repository}"
}

# _github_take_main <repository> — this server's folder goes on from the
# repository's main. Its own files stay, and are not in git yet.
_github_take_main() {
  local org="$QUARANTINE_REPO" env="$QUARANTINE_ENV" ref=refs/remotes/origin/main pinned here
  GIT_TERMINAL_PROMPT=0 git -C "$org" -c credential.helper= -c "credential.https://github.com.helper=!'${QUARANTINE_HOME}/bin/quarantine' github credential" \
    fetch --quiet "https://github.com/$1.git" "+refs/heads/main:${ref}" \
    || die "could not read $1. Does it have a main branch? Create it from the template, which makes one"
  git -C "$org" cat-file -e "${ref}:quarantine.yaml" 2>/dev/null || die "$1 has no quarantine.yaml. Create the repository from the template"
  ! git -C "$org" cat-file -e "${ref}:environments/${env}" 2>/dev/null \
    || die "$1 already has a server named ${env}. Use an empty repository; to rebuild that server, see the guide"
  pinned="$(git -C "$org" show "${ref}:quarantine.yaml" | yq '.core.version // ""')"
  here="$(tr -d '[:space:]' < "${QUARANTINE_CORE}/VERSION")"
  [[ "$pinned" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "quarantine.yaml in $1 names no release of the platform"
  [[ "$(printf '%s\n' "$here" "$pinned" | sort -V | tail -n 1)" == "$pinned" ]] \
    || die "$1 pins platform ${pinned}, and this server runs ${here}. Pin ${here} there first (quarantine.yaml and both workflows)"

  acquire_lock "$org" "$env"
  # Only the index moves; then every file of main is written. What is here
  # and not on main, such as environments/, is not touched.
  [[ "$(git -C "$org" symbolic-ref --short -q HEAD)" == main ]] || die "${org} is not on its main branch"
  { git -C "$org" reset --quiet "$ref" && git -C "$org" checkout-index --force --all; } || die "could not write to ${org}"
  ensure_sops_rule "$org" "$env" "$(sealed_recipient)"
}

_github_start_runners() {
  local org="$QUARANTINE_REPO" env="$QUARANTINE_ENV" manifest plaintext
  manifest="${org}/environments/${env}/manifest.yaml"
  settings_set "${org}/environments/${env}/settings.env" ORG_NAME "$(_github_app_get APP_LOGIN)"
  [[ "$(yq '.runner' "$manifest")" == true ]] || yq -i '.runner = true' "$manifest" || die "could not write ${manifest}"
  ensure_env_compose "$QUARANTINE_CORE" "$org" "$env" >/dev/null || die "could not write the compose file"
  plaintext="$(secrets_decrypt_to_tmpfs "$org" "$env")" || die "could not read the secrets"
  trap_add "shred_file '${plaintext}'"
  generate_env_file "$org" "$env" "$plaintext" "$manifest"
  qcompose "$env" up -d runner runner-platform-deploy || die "could not start the runners"
  shred_file "$plaintext"
}

cmd_github() {
  [[ "${1:-}" == credential && $# -eq 2 ]] || die "usage: quarantine github credential get (git runs it)"
  github_credential "$2"
}
