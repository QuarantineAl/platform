#!/usr/bin/env bash
# Tests for setting up backups from the panel (lib/panelbackup.sh): the
# address of the storage, the job, and the first backup. docker (restic) and
# systemd are fakes; age, sops and ssh-keygen are real.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
fakes="$base/fakes"; mkdir -p "$fakes"
export QUARANTINE_IN_CONTAINER=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# restic: $STORE is the storage; it exists once it was made. FAKE_RESTIC: why
# it can't be used. FAKE_UPLOAD_FAILS: the backup itself fails.
cat > "$fakes/docker" <<'F'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in volume|inspect) exit 0 ;; esac
case "$*" in
  *restic/restic*)
    echo "$RESTIC_REPOSITORY" >> "$SEEN"
    if [[ -n "${FAKE_RESTIC:-}" ]]; then echo "Fatal: create repository at ${RESTIC_REPOSITORY} failed: ${FAKE_RESTIC}" >&2; exit 1; fi
    case "$*" in
      *"cat config") [[ -e "$STORE" ]] ;;
      *" init") [[ -z "${FAKE_OTHERS:-}" ]] || { echo "Fatal: create repository at x failed: config file already exists" >&2; exit 1; }; touch "$STORE" ;;
      *" backup "*) [[ -z "${FAKE_UPLOAD_FAILS:-}" ]] ;;
    esac ;;
esac
F
printf '#!/usr/bin/env bash\necho "systemctl $*" >> "$CALLS"\n[[ "$*" != *is-active* ]]\n' > "$fakes/systemctl"
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$fakes/timeout"
for c in flock chgrp; do printf '#!/usr/bin/env bash\nexit 0\n' > "$fakes/$c"; done
printf '#!/usr/bin/env bash\necho 0\n' > "$fakes/id"
cat > "$fakes/systemd-run" <<'F'
#!/usr/bin/env bash
echo "systemd-run $*" >> "$CALLS"
while [[ "$1" == --* ]]; do shift; done
"$@" 2>> "$JOURNAL" || true
F
chmod +x "$fakes"/*; export PATH="$fakes:$PATH"
core="$base/core"; mkdir "$core"
( cd "$root" && cp -R ./*.yaml ./*.env VERSION bin lib infra apps provisioners .sops.yaml "$core/" ); mkdir -p "$core/environments"; cp -R "$root/environments/_template" "$core/environments/"
printf '#!/usr/bin/env bash\necho "{\\"on\\":false}"\n' > "$core/provisioners/zitadel.sh"
q="$core/bin/quarantine"

fresh() {
  w="$(mktemp -d "$base/w.XXXXXX")"; mkdir -p "$w/org/environments/dev" "$w/panel" "$w/keys" "$w/host/run/systemd/system" "$w/host/etc/systemd/system"
  export CALLS="$w/calls" SEEN="$w/seen" STORE="$w/store" JOURNAL="$w/journal" QUARANTINE_CONFIG_FILE="$w/quarantine.yaml" QUARANTINE_PANEL_DIR="$w/panel" \
    QUARANTINE_KEYS_DIR="$w/keys" QUARANTINE_BACKUP_DIR="$w/backups" QUARANTINE_HOST_ROOT="$w/host"
  : > "$CALLS"; : > "$SEEN"; : > "$JOURNAL"; echo manage > "$w/panel/access"
  printf 'org: %s\nenv: dev\ndomain: example.test\nemail: a@example.test\n' "$w/org" > "$QUARANTINE_CONFIG_FILE"
  age-keygen -o "$w/keys/age-dev.txt" 2>/dev/null; pub="$(age-keygen -y "$w/keys/age-dev.txt")"
  printf 'creation_rules:\n  - path_regex: environments/dev/.*\n    age: %s\n' "$pub" > "$w/org/.sops.yaml"
  printf 'apps: []\n' > "$w/org/environments/dev/manifest.yaml"
  S="$w/org/environments/dev/secrets.sops.yaml"
  printf 'core: {backup: {password: from-the-first-day}}\n' | sops --config "$w/org/.sops.yaml" -e --input-type yaml --output-type yaml --filename-override environments/dev/secrets.sops.yaml /dev/stdin > "$S"
  echo '{"step":"done"}' > "$w/setup.json"
}
seal() { VALUE="$1" yq -n -o json -I0 '{"app": "backup", "key": "BACKUP_REPOSITORY", "environment": "dev", "at": '"$(date +%s)"', "value": strenv(VALUE)}' | age -r "$pub" | base64 | tr -d '\n'; }
ask() { printf '{"op":"%s","id":"%s","expires_at":%s,"actor":"alice","args":%s}\n' "$1" "$(uuidgen | tr '[:upper:]' '[:lower:]')" "$(( $(date +%s) + 60 ))" "$2" | "$q" panel api 2>> "$JOURNAL"; }
backup() { ask backup.set "{\"sealed\":\"$(seal "$1")\"}"; }
code() { yq -p json '.code // "ok"'; }
field() { ask setup.get '{}' | yq -p json -o json -I0 ".result$1"; }
saved() { yq '.backup.repository // ""' "$QUARANTINE_CONFIG_FILE"; }
REST='rest:https://alice:p%24ss-hunter2@backup.example.com:8000/dev'
nowhere() { ! grep -rqF -- "$1" "$CALLS" "$JOURNAL" "$w/panel" || fail "$2: $1 got out ($(grep -rlF -- "$1" "$CALLS" "$JOURNAL" "$w/panel"))"; }

test_rest() {
  fresh
  assert_eq '{"state":"off","last":"","public_key":""}' "$(field .backup)" "before"
  assert_eq '{"ok":true,"result":{"job":"backup.set"}}' "$(backup "$REST")" "starts"
  assert_eq '{"name":"backup.set","state":"done","step":"","error":""}' "$(field .job)" "done: $(tail -3 "$JOURNAL")"
  assert_eq "$REST" "$(saved)" "the address is on the server"
  assert_eq "$REST" "$(sort -u "$SEEN")" "restic gets it whole"
  assert_eq on "$(field .backup | yq -p json .state)" "on"
  [[ "$(field .backup | yq -p json .last)" == 20*Z ]] || fail "the first backup ran at once"
  assert_contains "$(cat "$CALLS")" "systemctl enable --now quarantine-backup.timer" "and every night"
  nowhere hunter2 "the password"; nowhere "backup.example.com:8000/dev\"" "the address"
  [[ "$(ask setup.get '{}')" != *backup.example.com* ]] || fail "the address is in the answer"
  assert_eq already_on "$(backup "$REST" | code)" "another storage is not for the page"
  local said
  said="$("$q" backup status 2>&1)"
  [[ "$said" != *hunter2* ]] || fail "status prints the password"
  assert_contains "$said" "alice:***@backup.example.com" "status still says where"
}

test_refused() {
  local a
  fresh
  for a in /srv/backups ./x s3:s3.example.com/b 'rest:ftp://x/y' 'rest:https://' 'rest:https://a b/c' $'rest:https://h/c\nkeep_daily: 1' 'rest:https://h/"x"' 'rest:https://h/$(id)' 'sftp:-oProxyCommand=id@h:/x' 'sftp:u@-oProxyCommand=id:/x' 'sftp:u@h' ''; do
    assert_eq bad_address "$(backup "$a" | code)" "'$a'"
  done
  assert_eq bad_address "$(ask backup.set '{"sealed":"aaaa"}' | code)" "can't be opened"
  assert_eq bad_request "$(ask backup.set '{"repository":"rest:https://h/x"}' | code)" "not sealed"
  assert_eq no_storage "$(ask backup.set '{}' | code)" "nothing to try again"
  echo people > "$w/panel/access"; assert_eq not_allowed "$(backup "$REST" | code)" "needs manage"
  assert_eq "" "$(saved)$(grep -c systemd-run "$CALLS" | grep -v '^0$')" "nothing was started or saved"
}

test_rest_fails() {
  fresh
  FAKE_RESTIC="server response unexpected: 401 Unauthorized (401)" backup "$REST" >/dev/null
  assert_eq "failed storage" "$(field .job | yq -p json '.state + " " + .step')" "fails at the storage"
  assert_contains "$(field .job)" "401 Unauthorized" "in the storage's words"
  nowhere hunter2 "a failed one"
  assert_eq off "$(field .backup | yq -p json .state)" "nothing is kept"
  FAKE_OTHERS=1 backup "$REST" >/dev/null
  assert_contains "$(field .job)" "already has backups" "someone else's backups"
  FAKE_UPLOAD_FAILS=1 backup "$REST" >/dev/null
  assert_eq "failed backup" "$(field .job | yq -p json '.state + " " + .step')" "the first backup fails"
  assert_eq "on \"\"" "$(field .backup | yq -p json .state) $(field .backup.last)" "it is on, without a backup yet"
  ask backup.set '{}' >/dev/null
  assert_eq "done" "$(field .job | yq -p json .state)" "again: $(tail -3 "$JOURNAL")"
}

test_sftp() {
  local key
  fresh
  FAKE_RESTIC="Permission denied (publickey)" backup sftp:backup@10.0.0.1:/srv/backups/dev >/dev/null
  assert_eq "done" "$(field .job | yq -p json .state)" "a storage that doesn't know this server yet is no failure"
  key="$(field .backup.public_key)"
  assert_eq '"waiting"' "$(field .backup.state)" "waits"
  assert_eq "\"$(cat "$w/keys/backup-ssh/id_ed25519.pub")\"" "$key" "with the key to add there"
  [[ "$key" == '"ssh-ed25519 '* ]] || fail "a public key"
  ask backup.set '{}' >/dev/null
  assert_eq '{"state":"on"}' "$(field '.backup | pick(["state"])')" "let in: on"
  assert_eq '""' "$(field .backup.public_key)" "the key is not needed any more"
  [[ "$(field .backup.last)" != '""' ]] || fail "and the first backup ran"
}

# The password is made with the other secrets, on the first day. Made later,
# it would be on this server only until the next deploy.
test_password_first_day() {
  local srv="$base/init"
  fresh
  mkdir -p "$srv"; cp -R "$root/templates/org" "$srv/org"; cp "$root/.sops.yaml" "$srv/org/"
  sed -i.bak -e 's/__VERSION__/1.0.0/' -e "s/__COMMIT__/$(printf 'a%.0s' {1..40})/" "$srv/org/quarantine.yaml"; rm "$srv/org/quarantine.yaml.bak"
  QUARANTINE_CONFIG_FILE="$srv/quarantine.yaml" QUARANTINE_KEYS_DIR="$srv/keys" "$q" init --domain example.test --env dev --email a@example.test --org-dir "$srv/org" --cf-token-stdin <<< token-0123456789 >/dev/null 2>"$base/err" || fail "init: $(cat "$base/err")"
  [[ "$(SOPS_AGE_KEY_FILE="$srv/keys/age-dev.txt" sops -d --extract '["core"]["backup"]["password"]' "$srv/org/environments/dev/secrets.sops.yaml")" =~ ^[A-Za-z0-9]{48}$ ]] || fail "no backup password"
}
for t in $(compgen -A function | grep '^test_'); do "$t"; done
