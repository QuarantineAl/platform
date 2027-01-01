#!/usr/bin/env bash
# Tests for the server's own app on GitHub: creating it with a code from the
# browser, its tokens, and connecting the server to the repository.
# GitHub, docker and systemd are fakes; git, sops and openssl are real.
source "$(dirname "$0")/helpers.sh"
# shellcheck source=tests/setup_fakes.sh
source "$(dirname "$0")/setup_fakes.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export GIT_CONFIG_GLOBAL="$base/gitconfig" GIT_CONFIG_NOSYSTEM=1 QUARANTINE_IN_CONTAINER=0 PEM="$base/app.pem" SEEN="$base/seen"
openssl genrsa -out "$PEM" 2048 2>/dev/null
openssl rsa -in "$PEM" -pubout -out "$PEM.pub" 2>/dev/null
version="$(tr -d '[:space:]' < "$root/VERSION")"

# GitHub. FAKE_GH: down, gone. FAKE_OWNER, FAKE_RIGHTS, FAKE_SELECTED and
# FAKE_REPOS change its answers. Any address but GitHub's fails.
cat > "$fakes/curl" <<'F'
#!/usr/bin/env bash
echo "curl $*" >> "$CALLS"
method=GET data=""; args=("$@")
for i in "${!args[@]}"; do case "${args[$i]}" in -X) method="${args[$((i + 1))]}" ;; --data) data="${args[$((i + 1))]}" ;; esac; done
config="$(cat)"
url="$(sed -n 's/^url = "\(.*\)"$/\1/p' <<< "$config")" token="$(sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p' <<< "$config")"
echo "$method $url $data" >> "$SEEN"
answer() { printf '%s\n%s' "$2" "$1"; exit 0; }
[[ "${FAKE_GH:-}" != down ]] || exit 7
b64() { local s; s="$(tr -- '-_' '+/' <<< "$1")"; while (( ${#s} % 4 )); do s+="="; done; openssl base64 -d -A <<< "$s"; }
is_app() {
  IFS=. read -r head body sign <<< "$token"
  b64 "$sign" > "$SEEN.sig"
  printf '%s' "$head.$body" | openssl dgst -sha256 -verify "$PEM.pub" -signature "$SEEN.sig" >/dev/null 2>&1 || answer 401 '{"message":"bad jwt"}'
  [[ "$(b64 "$body")" == *'"iss":"4711"'* ]] || answer 401 '{"message":"wrong app"}'
}
case "$method ${url#https://api.github.com}" in
  "POST /app-manifests/good-code/conversions")
    [[ -z "$token" && ! -e "$SEEN.used" ]] || answer 404 '{"message":"Not Found"}'
    touch "$SEEN.used"
    answer 201 "$(KEY="$(cat "$PEM")" OWNER="${FAKE_OWNER:-QualiSoft}" yq -n -o json '{"id":4711,"slug":"qualisoft-prod","owner":{"login":strenv(OWNER)},"pem":strenv(KEY),"client_secret":"geheim","webhook_secret":null}')" ;;
  "GET /orgs/QualiSoft/installation") is_app
    [[ "${FAKE_GH:-}" != gone ]] || answer 404 '{"message":"Not Found"}'
    answer 200 "{\"id\":77,\"suspended_at\":null,\"repository_selection\":\"${FAKE_SELECTED:-selected}\",\"permissions\":${FAKE_RIGHTS:-{\"metadata\":\"read\",\"contents\":\"read\",\"organization_self_hosted_runners\":\"write\"\}}}" ;;
  "POST /app/installations/77/access_tokens") is_app; answer 201 '{"token":"ghs_4711_short.lived-token"}' ;;
  "GET /installation/repositories?per_page=2")
    [[ "$token" == ghs_* ]] || answer 401 '{}'
    answer 200 "${FAKE_REPOS:-{\"total_count\":1,\"repositories\":[{\"full_name\":\"QualiSoft/platform\",\"private\":true\}]\}}" ;;
esac
answer 404 '{"message":"no route"}'
F
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakes/flock"
printf '#!/usr/bin/env bash\necho "${FAKE_UID:-0}"\n' > "$fakes/id"
printf '#!/usr/bin/env bash\necho "docker $*" >> "$CALLS"\n[[ "$*" != *" up "* || -z "${FAKE_DOCKER_FAILS:-}" ]]\n' > "$fakes/docker"
printf '#!/usr/bin/env bash\necho "systemctl $*" >> "$CALLS"\n[[ "$*" != *is-active* || -n "${FAKE_ACTIVE:-}" ]]\n' > "$fakes/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakes/chgrp"
# Runs the unit at once. FAKE_UNIT=lost: it dies at once; no: systemd refuses.
cat > "$fakes/systemd-run" <<'F'
#!/usr/bin/env bash
echo "systemd-run $*" >> "$CALLS"
[[ "${FAKE_UNIT:-}" != no ]] || exit 1
[[ "${FAKE_UNIT:-}" != lost ]] || exit 0
while [[ "$1" == --* ]]; do shift; done
"$@" 2>> "$JOURNAL" || true
F
chmod +x "$fakes"/*

core="$base/core"
mkdir -p "$core/environments"
for f in bin lib templates infra apps provisioners catalog.yaml components.yaml defaults.env VERSION .sops.yaml .gitignore install.sh; do cp -R "$root/$f" "$core/"; done
cp -R "$root/environments/_template" "$core/environments/"
# Zitadel isn't there; only setup.get asks it.
printf '#!/usr/bin/env bash\necho "{\\"on\\":false}"\n' > "$core/provisioners/zitadel.sh"
git -C "$core" init -q && git -C "$core" add -A && git -C "$core" -c user.name=t -c user.email=t@example.test commit -qm core
q="$core/bin/quarantine"
template() { ( source "$root/lib/common.sh"; source "$root/lib/orgtemplate.sh"; QUARANTINE_CORE="$core"; org_template_write "$1" "$version" "$(git -C "$core" rev-parse HEAD)" ); }
commit() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.test commit -qm "$2"; }

# One server as `quarantine setup` leaves it; each test gets a copy.
srv="$base/first"; mkdir -p "$srv"
export QUARANTINE_ROOT="$srv" QUARANTINE_CONFIG_FILE="$srv/quarantine.yaml" QUARANTINE_KEYS_DIR="$srv/keys"
template "$srv/org"; git -c init.defaultBranch=main init -q "$srv/org"; commit "$srv/org" "First files"
"$q" init --domain qualisoft.example --env prod --email alice@qualisoft.example --org-dir "$srv/org" --cf-token-stdin <<< "$GOOD_TOKEN" >/dev/null 2>&1 || fail "init"
echo '{"step":"done","env":"prod"}' > "$srv/setup.json"

# fresh — a new server, and a new repository from the template on GitHub.
fresh() {
  local new; new="$(mktemp -d "$base/srv.XXXXXX")"
  cp -R "$srv/." "$new/"
  export QUARANTINE_ROOT="$new" QUARANTINE_CONFIG_FILE="$new/quarantine.yaml" QUARANTINE_KEYS_DIR="$new/keys" QUARANTINE_PANEL_DIR="$new/panel" \
    CALLS="$new/calls" JOURNAL="$new/journal" SEEN="$new/seen"
  org="$new/org" laptop="$new/laptop" state="$new/setup.json"
  sed -i.bak "s|$srv|$new|" "$QUARANTINE_CONFIG_FILE"
  mkdir -p "$QUARANTINE_PANEL_DIR"; echo manage > "$QUARANTINE_PANEL_DIR/access"
  : > "$CALLS"; : > "$JOURNAL"; : > "$SEEN"
  template "$laptop"; echo "# QualiSoft" >> "$laptop/README.md"
  git -c init.defaultBranch=main init -q "$laptop"; commit "$laptop" "Initial commit"
  git clone -q --bare "$laptop" "$new/platform.git"; git -C "$laptop" remote add origin "$new/platform.git"
  printf '[url "%s"]\n\tinsteadOf = https://github.com/QualiSoft/platform.git\n' "$new/platform.git" > "$GIT_CONFIG_GLOBAL"
}
push() { commit "$laptop" "$1" && git -C "$laptop" push -q origin main; }
ask() { # ask <op> [args]
  local args="${2:-}"
  [[ -n "$args" ]] || args='{}'
  printf '{"op":"%s","id":"%s","expires_at":%s,"actor":"alice","args":%s}\n' "$1" "$(uuidgen | tr '[:upper:]' '[:lower:]')" "$(( $(date +%s) + 60 ))" "$args" | "$q" panel api 2>> "$JOURNAL"
}
create() { ask github.create "{\"organization\":\"qualisoft\",\"code\":\"${1:-good-code}\"}"; }
field() { ask setup.get | yq -p json -o json -I0 ".result$1"; }
secret() { ( cd "$org" && SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-prod.txt" sops -d --extract "$1" environments/prod/secrets.sops.yaml ); }
nowhere() { # nowhere <text> <what> — in no log, argument, answer or plain file
  ! grep -rqF -- "$1" "$CALLS" "$JOURNAL" "$state" "$QUARANTINE_PANEL_DIR" "$org/environments" || fail "$2 got out"
}
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

test_create() {
  fresh
  assert_eq '"local"' "$(field .git)" "before"
  assert_eq '{"ok":true,"result":{"slug":"qualisoft-prod"}}' "$(create)" "created"
  assert_eq '"app" "qualisoft-prod"' "$(field .git) $(field .app)" "the panel hears of it"
  assert_eq "4711 QualiSoft" "$(secret '["core"]["github_app"]["id"]') $(secret '["core"]["github_app"]["organization"]')" "saved with the secrets"
  assert_eq "$(cat "$PEM")" "$(secret '["core"]["github_app"]["private_key"]')" "the key too"
  assert_eq "$(cat "$PEM")" "$(cat "$QUARANTINE_KEYS_DIR/github-app.pem")" "and as a file"
  assert_eq "600 600" "$(mode "$QUARANTINE_KEYS_DIR/github-app.pem") $(mode "$QUARANTINE_KEYS_DIR/github-app.env")" "root's only"
  assert_eq "APP_ID=4711
APP_LOGIN=QualiSoft
APP_PRIVATE_KEY_FILE=$QUARANTINE_KEYS_DIR/github-app.pem" "$(cat "$QUARANTINE_KEYS_DIR/github-app.env")" "what the runners load"
  nowhere "$(sed -n 5p "$PEM")" "the app's key"; nowhere good-code "the code"; nowhere geheim "the client secret"
  # Created, but the browser was closed: again is fine.
  rm "$SEEN.used"
  assert_eq true "$(create | yq -p json .ok)" "a second app takes the first one's place"
}

test_create_refused() {
  fresh
  assert_eq github_owner "$(FAKE_OWNER=SomeoneElse create | yq -p json .code)" "another organization's app"
  assert_eq github_code "$(create | yq -p json .code)" "a used code"
  assert_eq github_down "$(FAKE_GH=down create | yq -p json .code)" "no answer"
  assert_eq bad_request "$(create 'x"\nurl = \"https://evil.example' | yq -p json .code)" "not a code"
  assert_eq '"local"' "$(field .git)" "nothing was kept"
  [[ ! -e "$QUARANTINE_KEYS_DIR/github-app.pem" ]] || fail "a refused app's key was kept"
  echo people > "$QUARANTINE_PANEL_DIR/access"
  assert_eq not_allowed "$(create | yq -p json .code)" "needs the level manage"
  echo manage > "$QUARANTINE_PANEL_DIR/access"
  git -C "$org" remote add origin git@github.com:QualiSoft/platform.git
  : > "$SEEN"
  assert_eq already_connected "$(create | yq -p json .code)" "connected by hand"
  git -C "$org" remote remove origin; mv "$state" "$state.away"
  assert_eq already_connected "$(create | yq -p json .code)" "a server that was not made with setup"
  assert_eq "" "$(cat "$SEEN")" "GitHub was not asked"
}

test_token() {
  fresh; create >/dev/null
  local out
  out="$(printf 'protocol=https\nhost=github.com\n\n' | "$q" github credential get 2>/dev/null)"
  assert_eq $'username=x-access-token\npassword=ghs_4711_short.lived-token' "$out" "git gets a token"
  assert_contains "$(cat "$SEEN")" '{"permissions":{"contents":"read"}}' "that can only read"
  : > "$SEEN"
  assert_eq "" "$(printf 'protocol=https\nhost=evil.example\n\n' | "$q" github credential get 2>/dev/null)" "another address gets nothing"
  assert_eq "" "$(printf 'protocol=http\nhost=github.com\n\n' | "$q" github credential get 2>/dev/null)" "nor one without TLS"
  assert_eq "" "$(printf 'protocol=https\nhost=github.com\n\n' | "$q" github credential store 2>/dev/null)" "git can't store anything here"
  assert_eq "" "$(cat "$SEEN")" "GitHub was not asked"
  nowhere ghs_4711 "a token"
}

connect() { ask github.connect; }
failed() { # failed <text> <what> — connecting fails, says so, and changes nothing that counts
  assert_eq '{"ok":true,"result":{"job":"github.connect"}}' "$(connect)" "$2: starts"
  assert_eq failed "$(field .job | yq -p json .state)" "$2: fails"
  assert_contains "$(field .job)" "$1" "$2: says why"
  assert_eq '"app"' "$(field .git)" "$2: not connected"
}

test_connect() {
  fresh
  assert_eq already_connected "$(connect | yq -p json .code)" "nothing to connect yet"
  create >/dev/null
  rules="$(cat "$org/.sops.yaml")"; secrets="$(cat "$org/environments/prod/secrets.sops.yaml")"
  assert_eq '{"ok":true,"result":{"job":"github.connect"}}' "$(connect)" "starts"
  assert_eq '{"name":"github.connect","state":"done","step":"","error":""}' "$(field .job)" "done: $(tail -3 "$JOURNAL")"
  assert_eq '"connected" "QualiSoft/platform"' "$(field .git) $(field .repository)" "connected"
  assert_eq "$(git -C "$laptop" rev-parse HEAD)" "$(git -C "$org" rev-parse HEAD)" "on the repository's main"
  assert_contains "$(cat "$org/README.md")" "# QualiSoft" "with its files"
  assert_eq "$rules" "$(cat "$org/.sops.yaml")" "this server's rule stays"
  assert_eq "$secrets" "$(cat "$org/environments/prod/secrets.sops.yaml")" "and its secrets"
  assert_eq " M .sops.yaml
?? environments/" "$(git -C "$org" status --porcelain)" "only its own files are not in git"
  assert_contains "$(cat "$org/environments/prod/settings.env")" "ORG_NAME=QualiSoft" "the runners' organization"
  assert_eq true "$(yq .runner "$org/environments/prod/manifest.yaml")" "the runners are on"
  assert_contains "$(cat "$org/environments/prod/compose.generated.yaml")" "github-runner" "and in the compose file"
  assert_eq "up -d runner runner-platform-deploy" "$(grep -o 'up -d.*' "$CALLS")" "only they are started"
  assert_eq "GH_RUNNER_PAT=" "$(grep GH_RUNNER_PAT "$org/environments/prod/.env")" "without a personal token"
  assert_contains "$(grep systemd-run "$CALLS")" "--unit=quarantine-job" "as a unit of its own"
  # Later, git finds the token by itself, through core/current.
  mkdir -p "$QUARANTINE_ROOT/core"; ln -s "$core" "$QUARANTINE_ROOT/core/current"
  assert_contains "$(printf 'protocol=https\nhost=github.com\n\n' | GIT_TERMINAL_PROMPT=0 git -C "$org" credential fill 2>&1)" "password=ghs_4711" "the folder's own helper"
  echo more >> "$laptop/README.md"; push later
  git -C "$org" fetch -q origin || fail "a later fetch"
  assert_eq "$(git -C "$laptop" rev-parse HEAD)" "$(git -C "$org" rev-parse origin/main)" "gets main"
  assert_eq already_connected "$(connect | yq -p json .code)" "only once"
  nowhere ghs_4711 "a token"
}

test_connect_app_refused() {
  fresh; create >/dev/null
  FAKE_GH=gone failed "isn't installed yet" "not installed"
  FAKE_SELECTED=all failed "on all repositories" "all repositories"
  FAKE_REPOS='{"total_count":2,"repositories":[]}' failed "more than one repository" "two repositories"
  FAKE_REPOS='{"total_count":1,"repositories":[{"full_name":"QualiSoft/platform","private":false}]}' failed "is public" "a public one"
  FAKE_RIGHTS='{"contents":"write","metadata":"read","organization_self_hosted_runners":"write"}' failed "other rights" "more rights"
  FAKE_GH=down failed "doesn't answer" "no answer"
  assert_eq "First files" "$(git -C "$org" log -1 --format=%s)" "its folder is as before"
}

test_connect_repository_refused() {
  fresh; create >/dev/null
  git -C "$laptop" rm -q quarantine.yaml; push "no pin"
  failed "has no quarantine.yaml" "not from the template"
  git -C "$laptop" revert --no-edit HEAD >/dev/null 2>&1 || git -C "$laptop" -c user.name=t -c user.email=t@example.test revert --no-edit HEAD >/dev/null
  sed -i.bak 's/version: .*/version: 1.2.3/' "$laptop/quarantine.yaml"; rm "$laptop/quarantine.yaml.bak"; push older
  failed "pins platform 1.2.3" "an older release"
  sed -i.bak 's/version: .*/version: 99.0.0/' "$laptop/quarantine.yaml"; rm "$laptop/quarantine.yaml.bak"
  mkdir -p "$laptop/environments/prod"; echo x > "$laptop/environments/prod/manifest.yaml"; push "a server"
  failed "already has a server named prod" "a name that is taken"
  assert_eq "First files" "$(git -C "$org" log -1 --format=%s)" "its folder is as before"
  # A newer release is fine: the first deploy moves to it. So is another server.
  git -C "$laptop" mv environments/prod environments/dev; push "another one"
  connect >/dev/null; assert_eq '"connected"' "$(field .git)" "a newer release: $(tail -2 "$JOURNAL")"
}

test_connect_again() {
  fresh; create >/dev/null
  FAKE_DOCKER_FAILS=1 failed "could not start the runners" "halfway"
  assert_eq runners "$(field .job | yq -p json .step)" "says where"
  connect >/dev/null
  assert_eq '"connected"' "$(field .git)" "again, and it works"
}

test_job() {
  fresh; create >/dev/null
  assert_eq null "$(field .job)" "none yet"
  FAKE_UNIT=lost connect >/dev/null
  assert_eq running "$(field .job | yq -p json .state)" "it has just started"
  assert_eq '{"ok":true,"result":{"job":"github.connect"}}' "$(FAKE_UNIT=lost connect)" "pressed twice"
  assert_eq 1 "$(grep -c ^systemd-run "$CALLS")" "is one job"
  yq -p json -o json -i '.at -= 60' "$QUARANTINE_PANEL_DIR/job.json"
  assert_eq running "$(FAKE_ACTIVE=1 field .job | yq -p json .state)" "a slow one"
  yq -p json -o json -i '.name = "other"' "$QUARANTINE_PANEL_DIR/job.json"
  assert_eq busy "$(FAKE_ACTIVE=1 connect | yq -p json .code)" "one at a time"
  assert_contains "$(field .job)" '"state":"failed"' "a job that was killed"
  FAKE_UNIT=no connect >/dev/null
  assert_contains "$(field .job)" "could not be started" "systemd refuses"
}

# A server with a token instead of an app: the same runners as before.
test_runner_compose() {
  local file="$root/infra/ci/github-runner/compose.yaml" before
  fresh
  before="$(yq 'del(.services[].env_file)' "$file")"
  command -v /usr/local/bin/docker >/dev/null || command -v "$real_docker" >/dev/null || return 0
  assert_eq "$(ORG_NAME=x GH_RUNNER_PAT=t "$real_docker" compose -p x -f - config <<< "$before")" \
    "$(ORG_NAME=x GH_RUNNER_PAT=t "$real_docker" compose -p x -f - config <<< "$(sed 's|/opt/quarantine/keys/github-app.env|/nowhere/github-app.env|' "$file")")" "nothing changes without an app"
  create >/dev/null
  out="$(ORG_NAME=x GH_RUNNER_PAT='' "$real_docker" compose -p x -f - config <<< "$(sed "s|/opt/quarantine/keys/github-app.env|$QUARANTINE_KEYS_DIR/github-app.env|" "$file")")"
  assert_eq '4711 QualiSoft ""' "$(yq '.services.runner-platform-deploy.environment | .APP_ID + " " + .APP_LOGIN + " \"" + .ACCESS_TOKEN + "\""' <<< "$out")" "with an app"
}

real_docker="$(PATH="${PATH#"$fakes:"}" command -v docker || true)"
for t in ${ONLY:-$(declare -F | awk '{print $3}' | grep '^test_')}; do "$t"; done
