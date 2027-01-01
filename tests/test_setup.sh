#!/usr/bin/env bash
# Tests for `quarantine setup`: the questions, the steps, and going on after
# it was stopped. Answers come from a file instead of the terminal, and the
# commands that touch a server (docker, start, panel, user) are fakes.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/setup_fakes.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 QUARANTINE_IN_CONTAINER=0

cat > "$fakes/id" <<'F'
#!/usr/bin/env bash
echo "${FAKE_UID:-0}"
F
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakes/flock"
cat > "$fakes/docker" <<'F'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
[[ "$*" != "exec quarantine-panel"* ]] || echo "${FAKE_CODE:-ABCD-EFGH-JKLM-NPQR}"
F
chmod +x "$fakes"/*

# A core with the real files, committed: setup pins this commit. In its CLI,
# the commands that need a real server only write down that they ran.
core="$base/core"
mkdir -p "$core/environments"
for f in bin lib templates infra apps provisioners catalog.yaml components.yaml defaults.env VERSION .sops.yaml .gitignore install.sh; do cp -R "$root/$f" "$core/"; done
cp -R "$root/environments/_template" "$core/environments/"
python3 - "$core/bin/quarantine" <<'P'
import sys
p = sys.argv[1]; s = open(p).read()
fake = '''
_fake() { echo "quarantine $*" >> "$CALLS"; [[ " ${FAKE_FAILS:-} " != *" $1 "* ]] || die "$1 broke"; }
cmd_start() { _fake start "wait=${QUARANTINE_WAIT_FOR_APP:-}"; }
cmd_user() { _fake user "$@"; }
cmd_panel() {
  local code=""; [[ "$1" != join ]] || IFS= read -r code
  [[ "$1" != join || "$code" != WRNG-* ]] || { warn "the code is wrong, used or expired"; exit 4; }
  _fake "panel-$1" "${@:2}" $code
  [[ "$1" != list ]] || cat "$SETUP_ROOT/joined" 2>/dev/null || true
  [[ "$1" != join ]] || echo "$2" > "$SETUP_ROOT/joined"
}
main "$@"
'''
assert s.rstrip().endswith('main "$@"')
open(p, 'w').write(s.rstrip()[:-len('main "$@"')] + fake)
P
git -C "$core" init -q && git -C "$core" add -A && git -C "$core" -c user.name=t -c user.email=t@example.test commit -qm core
version="$(tr -d '[:space:]' < "$root/VERSION")"

# fresh — a new, empty server.
fresh() {
  SETUP_ROOT="$(mktemp -d "$base/srv.XXXXXX")"
  export SETUP_ROOT
  export QUARANTINE_CONFIG_FILE="$SETUP_ROOT/quarantine.yaml" QUARANTINE_KEYS_DIR="$SETUP_ROOT/keys" QUARANTINE_PANEL_DIR="$SETUP_ROOT/panel"
  export QUARANTINE_HOST_CHECKED=1 QUARANTINE_SETUP_IN="$SETUP_ROOT/in" QUARANTINE_SETUP_OUT="$SETUP_ROOT/out"
  key="$QUARANTINE_KEYS_DIR/age-prod.txt" state="$SETUP_ROOT/setup.json" org="$SETUP_ROOT/org"
  export CALLS="$SETUP_ROOT/calls" CF_RECORDS="$SETUP_ROOT/records"
  : > "$CALLS"; : > "$CF_RECORDS"
}

# setup <answer>... — runs it; sets $out (the log side), $rc and $screen (the
# terminal). "KEY6" stands for the last 6 characters of the recovery key,
# which does not exist before setup makes it.
setup() {
  local a
  rm -f "$QUARANTINE_SETUP_IN"; mkfifo "$QUARANTINE_SETUP_IN"; : > "$QUARANTINE_SETUP_OUT"
  # shellcheck disable=SC2030
  ( for a in "$@"; do
      if [[ "$a" == KEY6 ]]; then
        for _ in $(seq 300); do compgen -G "$QUARANTINE_KEYS_DIR/age-*.txt" >/dev/null && break; sleep 0.1; done
        a="$(grep -h AGE-SECRET "$QUARANTINE_KEYS_DIR"/age-*.txt | tail -c 7)"
      fi
      printf '%s\n' "$a"
    done > "$QUARANTINE_SETUP_IN" ) 2>/dev/null &
  rc=0
  out="$(bash "$core/bin/quarantine" setup ${SETUP_ARGS:-} 2>&1 < /dev/null)" || rc=$?
  kill $! 2>/dev/null; wait $! 2>/dev/null
  screen="$(cat "$QUARANTINE_SETUP_OUT")"
}
step() { yq -p json -o yaml '.step // ""' "$state"; }
d=qualisoft.example
all=("$d" alice@$d "$GOOD_TOKEN" y KEY6)

# --- from nothing to a link ---------------------------------------------------
test_whole() {
fresh
setup "${all[@]}"
assert_eq 0 "$rc" "a whole run: $out"
assert_contains "$screen" "https://panel.$d" "the link"
assert_contains "$screen" "admin" "the name"
password="$(cd "$org" && SOPS_AGE_KEY_FILE="$key" sops -d --extract '["core"]["zitadel"]["admin_password"]' environments/prod/secrets.sops.yaml)"
assert_contains "$screen" "$password" "the first password"
assert_eq done "$(step)" "all steps"
assert_eq "panel panel-agent" "$(yq '.apps[].name' "$org/environments/prod/manifest.yaml" | xargs)" "the panel is on"
assert_contains "$(cat "$org/environments/prod/settings.env")" "ZITADEL_ADMIN_PASSWORD_CHANGE_REQUIRED=true" "the first password must be changed"
assert_eq "$version $(git -C "$core" rev-parse HEAD)" "$(yq '.core.version + " " + .core.commit' "$org/quarantine.yaml")" "pins this release"
assert_eq "org: $org
env: prod
domain: $d
email: alice@$d" "$(cat "$QUARANTINE_CONFIG_FILE")" "server config"
assert_eq "$GOOD_TOKEN" "$(cd "$org" && SOPS_AGE_KEY_FILE="$key" sops -d --extract '["core"]["traefik"]["cloudflare_api_token"]' environments/prod/secrets.sops.yaml)" "the token is in the secrets"
assert_eq 600 "$(stat -c %a "$state" 2>/dev/null || stat -f %Lp "$state")" "answers are root's only"
order="$(grep '^quarantine' "$CALLS")"
assert_eq "quarantine panel-install
quarantine panel-access manage
quarantine start wait=panel
quarantine user grant alice@$d panel panel:admin
quarantine panel-list
quarantine panel-join https://panel.$d --code-stdin ABCD-EFGH-JKLM-NPQR" "$order" "what ran, in this order"
# Secrets: on the terminal only, never in a log, the answers or an argument.
secret_key="$(grep AGE-SECRET "$key")"
assert_contains "$screen" "$secret_key" "the key is shown"
assert_contains "$screen" $'\033[2J' "the screen is cleared after it"
assert_contains "$screen" "longer history" "says that the terminal may remember it"
for s in "$secret_key" "$GOOD_TOKEN" "$password"; do
  ! grep -rqF -- "$s" "$state" "$SETUP_ROOT/setup.log" "$CALLS" <(printf '%s' "$out") || fail "a secret got out: ${s:0:6}…"
done
! grep -qF "$GOOD_TOKEN" "$QUARANTINE_SETUP_OUT" || fail "the token was shown"

# --- again, after it is done ---------------------------------------------------
before="$(cat "$state" "$org/quarantine.yaml")"; : > "$CALLS"
setup "${all[@]}"
assert_eq 0 "$rc" "again: $out"
assert_contains "$out$screen" "already set up" "says so"
assert_contains "$out$screen" "quarantine user password admin" "a lost password"
assert_eq "" "$(grep -v "compose version" "$CALLS")" "nothing ran"
assert_eq "$before" "$(cat "$state" "$org/quarantine.yaml")" "nothing changed"
}

# --- stopped, and run again -----------------------------------------------------
test_stopped() {
fresh
setup "$d" alice@$d "$GOOD_TOKEN" n
[[ "$rc" != 0 ]] || fail "went on without the records"
assert_eq "ask" "$(step)" "stopped before dns"
assert_eq "" "$(cat "$CF_RECORDS")" "nothing added without a yes"
setup "$GOOD_TOKEN" y                      # the terminal closes at the key
[[ "$rc" != 0 ]] || fail "went on without the key being saved"
assert_eq dns "$(step)" "stopped at the key"
first="$(cat "$key")"
[[ ! -d "$org" ]] || fail "files before the key was saved"
setup abcdef KEY6                           # wrong, then right; stops for the token
assert_eq "$first" "$(cat "$key")" "the same key"
assert_contains "$screen" "not the last 6" "a wrong answer"
assert_eq key "$(step)" "stopped at the token"
FAKE_FAILS=start setup "$GOOD_TOKEN"
[[ "$rc" != 0 ]] || fail "start broke and setup went on"
assert_contains "$screen$out" "start broke" "shows why"
assert_contains "$screen$out" "quarantine setup" "how to go on"
assert_eq panel "$(step)" "stopped at start"
FAKE_FAILS=panel-join setup
assert_eq start "$(step)" "stopped at join, no question asked again"
setup
assert_eq "0 done" "$rc $(step)" "goes on to the end: $out"
assert_eq "$first" "$(cat "$key")" "still the same key"
assert_eq 2 "$(wc -l < "$CF_RECORDS" | xargs)" "each record once"
assert_eq "panel panel-agent" "$(yq '.apps[].name' "$org/environments/prod/manifest.yaml" | xargs)" "each app once"
assert_eq 1 "$(grep -c PASSWORD_CHANGE "$org/environments/prod/settings.env")" "each setting once"

# Killed while the key was being made.
fresh; mkdir -p "$QUARANTINE_KEYS_DIR"; echo half > "$key.new"
setup "${all[@]}"
assert_eq "0 done" "$rc $(step)" "the key is made again: $out"

# Its own panel refuses the code it gave: setup says so.
fresh
FAKE_CODE=WRNG-EFGH-JKLM-NPQR setup "${all[@]}"
[[ "$rc" != 0 ]] || fail "went on without its panel"
assert_contains "$screen$out" "run 'quarantine setup' again" "not without a word"
setup
assert_eq "0 done" "$rc $(step)" "and again: $out"

# Stopped while the files were being written.
fresh
setup "${all[@]:0:4}" KEY6 >/dev/null
rm "$org/environments/prod/manifest.yaml" "$org/environments/prod/secrets.sops.yaml" "$QUARANTINE_CONFIG_FILE"
STEP=key yq -p json -o json -i '.step = strenv(STEP)' "$state"
setup "$GOOD_TOKEN"
assert_eq "0 done" "$rc $(step)" "half-written files are written again: $out"
}

# --- answers that can't be right ------------------------------------------------
test_answers() {
fresh
setup "https://$d" nodots "$(tr a-z A-Z <<< "$d")" alice alice@$d wrong-token-0123456789abcdef "$GOOD_TOKEN" y KEY6
assert_eq "0 done" "$rc $(step)" "asks again after each: $out"
assert_eq "$d" "$(yq '.domain' "$QUARANTINE_CONFIG_FILE")" "capital letters don't matter"
# Another domain after the records were added: they are added for it too.
fresh
setup "$d" alice@$d "$GOOD_TOKEN" y
setup KEY6
assert_eq key "$(step)" "stopped where the token is asked for again"
setup "" "dev.$d" "$GOOD_TOKEN" y
assert_eq "0 dev.$d" "$rc $(yq '.domain' "$QUARANTINE_CONFIG_FILE")" "another domain: $out"
assert_contains "$(cat "$CF_RECORDS")" "\"name\":\"*.dev.$d\"" "its records are added"
fresh
setup other.example alice@$d "$GOOD_TOKEN" "" "$d" "$GOOD_TOKEN" y KEY6
assert_contains "$screen" "other.example" "the token is for another domain"
assert_eq "0 $d" "$rc $(yq '.domain' "$QUARANTINE_CONFIG_FILE")" "Enter alone: another domain"
}

# --- records that exist ----------------------------------------------------------
test_records() {
fresh; record A "$d" 198.51.100.7; before="$(cat "$CF_RECORDS")"
setup "$d" alice@$d "$GOOD_TOKEN" ""
[[ "$rc" != 0 ]] || fail "went on over someone's record"
assert_contains "$screen" "A 198.51.100.7" "shows the record"
assert_eq "$before" "$(cat "$CF_RECORDS")" "and leaves it"
fresh; record A "$d" 198.51.100.7
setup "$d" alice@$d "$GOOD_TOKEN" "dev.$d" y KEY6
assert_eq "0 dev.$d" "$rc $(yq '.domain' "$QUARANTINE_CONFIG_FILE")" "another name instead: $out"
}

# --- where it must not run ----------------------------------------------------------
test_refused() {
fresh; printf 'org: /x\n' > "$QUARANTINE_CONFIG_FILE"
setup "${all[@]}"
[[ "$rc" != 0 ]] || fail "ran on a server in use"
assert_contains "$out" "already in use" "why"
assert_eq "org: /x" "$(cat "$QUARANTINE_CONFIG_FILE")" "untouched"
[[ ! -e "$state" ]] || fail "left something behind"
fresh; mkdir -p "$org"; echo mine > "$org/file"
setup "${all[@]}"; [[ "$rc" != 0 ]] || fail "ran over an organization's folder"
fresh; FAKE_UID=1000 setup "${all[@]}"; assert_contains "$out" "as root" "needs root"
fresh; SETUP_ARGS="--env staging" setup "${all[@]}"; assert_contains "$out" "dev or prod" "other names"
fresh; SETUP_ARGS="--env dev" setup "${all[@]}" ; assert_eq dev "$(yq '.env' "$QUARANTINE_CONFIG_FILE" 2>/dev/null)" "--env dev" 
fresh
out="$(QUARANTINE_SETUP_IN=/no/such/terminal bash "$core/bin/quarantine" setup 2>&1 < /dev/null)" && fail "ran without a terminal"
assert_contains "$out" "terminal" "says that it needs one"
}

# --- a second server, which another server's panel shows ------------------------------
test_second() {
local up="https://panel.$d" code=ABCD-EFGH-JKLM-NPQR
fresh; key="$QUARANTINE_KEYS_DIR/age-dev.txt"
SETUP_ARGS="--join $up --domain dev.$d" setup alice@$d "$GOOD_TOKEN" y KEY6 abc WRNG-EFGH-JKLM-NPQR "${code,,}"
assert_eq "0 done" "$rc $(step)" "a whole run: $out"
assert_eq "dev dev.$d" "$(yq '.env + " " + .domain' "$QUARANTINE_CONFIG_FILE")" "dev, without asking"
assert_eq "panel-agent" "$(yq '.apps[].name' "$org/environments/dev/manifest.yaml" | xargs)" "no panel of its own"
assert_contains "$screen" "looks like ABCD-" "something that is no code"
assert_contains "$screen" "wrong, used or expired" "a code that doesn't work: asks again"
assert_eq "quarantine panel-install
quarantine panel-access manage
quarantine start wait=panel-agent
quarantine panel-list
quarantine panel-join $up --code-stdin $code" "$(grep '^quarantine' "$CALLS")" "what ran: nobody gets a role for a panel that isn't here"
password="$(cd "$org" && SOPS_AGE_KEY_FILE="$key" sops -d --extract '["core"]["zitadel"]["admin_password"]' environments/dev/secrets.sops.yaml)"
assert_contains "$screen" "$up/?server=dev" "where to go on"
assert_contains "$screen" "https://auth.dev.$d" "its own sign-in"
assert_contains "$screen" "$password" "its own first password"
! grep -qi "$code" "$state" "$SETUP_ROOT/setup.log" || fail "the code was written down"

# Stopped at the code (the terminal closes), and again without any option.
fresh; key="$QUARANTINE_KEYS_DIR/age-dev.txt"
SETUP_ARGS="--join $up --domain dev.$d" setup alice@$d "$GOOD_TOKEN" y KEY6 WRNG-EFGH-JKLM-NPQR
assert_eq start "$(step)" "a wrong code keeps everything else: $out"
first="$(cat "$key")"
SETUP_ARGS="--join https://panel.other.example" setup "$code"
[[ "$rc" != 0 ]] || fail "changed its panel half way"
SETUP_ARGS="" setup "$code"
assert_eq "0 done" "$rc $(step)" "goes on: $out"
assert_eq "$first" "$(cat "$key")" "the same key"
assert_contains "$(cat "$CALLS")" "panel-join $up" "the same panel"

# The address had a mistake, and the panel made a new command.
fresh; key="$QUARANTINE_KEYS_DIR/age-dev.txt"
SETUP_ARGS="--join $up --domain test.$d" setup alice@$d "$GOOD_TOKEN" n
assert_eq ask "$(step)" "stopped before the records"
SETUP_ARGS="--join $up --domain dev.$d" setup "$GOOD_TOKEN" y
assert_eq "dns dev.$d" "$(step) $(yq -p json .domain "$state")" "takes the new one: $out"
SETUP_ARGS="--join $up --domain other.$d" setup KEY6
[[ "$rc" != 0 ]] || fail "ignored another --domain"
assert_contains "$out" "setup began with --domain dev.$d" "says so, once there are records"

# The panel can't be joined like this: said before anything is asked.
local args
for args in "--join $up --env prod" "--join http://panel.$d" "--join $up --domain $d" "--domain nodots"; do
  fresh; SETUP_ARGS="$args" setup "$d"
  [[ "$rc" != 0 ]] || fail "accepted: $args"
  [[ ! -e "$state" && -z "$(grep -v "compose version" "$CALLS")" ]] || fail "$args: something was done"
done
fresh; SETUP_ARGS="--join $up" setup "$d" "dev.$d" alice@$d "$GOOD_TOKEN" y KEY6 "$code"
assert_contains "$screen" "the panel's own" "the first server's name, typed"
assert_eq "0 dev.$d" "$rc $(yq '.domain' "$QUARANTINE_CONFIG_FILE")" "asks when --domain is missing: $out"
}

# --- the certificate is late -----------------------------------------------------------
test_certificate() {
fresh; FAKE_NO_CERT=1 QUARANTINE_CERT_WAIT=1 setup "${all[@]}"
assert_eq "0 done" "$rc $(step)" "a late certificate stops nothing: $out"
assert_contains "$screen" "80 and 443" "but it says what to look at"
}

# Each has its own server folder, so they run at the same time.
for t in whole stopped answers records refused second certificate; do "test_$t" & done
wait
