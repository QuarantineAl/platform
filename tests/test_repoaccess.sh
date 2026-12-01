#!/usr/bin/env bash
# lib/repoaccess.sh and `quarantine repo use-deploy-key`: reading a private
# repo with a deploy key. Nothing here touches /opt/quarantine, ~/.ssh or the
# network: the keys dir is a temp dir, ssh-keygen is a stub, and `git
# ls-remote` is answered by a stub while every other git command is real.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$root/lib/common.sh"
# shellcheck source=../lib/repoaccess.sh
source "$root/lib/repoaccess.sh"

d="$(mktemp -d "$HARNESS_TMP/repoaccess.XXXXXX")"
export TMPDIR="$HARNESS_TMP"
real_git="$(command -v git)"

# --- repo_ssh_command ---------------------------------------------------------
assert_eq "ssh -i /k -o IdentitiesOnly=yes -o UserKnownHostsFile=/h -o StrictHostKeyChecking=yes" \
  "$(repo_ssh_command /k /h)" "the exact ssh command"
assert_contains "$(repo_ssh_command /k /h)" "-o IdentitiesOnly=yes" "only the given key is offered"
assert_fails "a relative key path is refused" repo_ssh_command k /h
assert_fails "a path with a space is refused" repo_ssh_command "/a b/k" /h
assert_fails "a path with a shell character is refused" repo_ssh_command '/k;rm' /h
assert_fails "a relative known_hosts path is refused" repo_ssh_command /k h

# --- repo_check_key -----------------------------------------------------------
printf 'x\n' > "$d/key600"; chmod 600 "$d/key600"
printf 'x\n' > "$d/key644"; chmod 644 "$d/key644"
printf 'x\n' > "$d/key640"; chmod 640 "$d/key640"
printf 'x\n' > "$d/key400"; chmod 400 "$d/key400"
( repo_check_key "$d/key600" ) || fail "a mode 600 key owned by the caller is accepted"
assert_fails "a key readable by others is refused" repo_check_key "$d/key644"
assert_fails "a key readable by the group is refused" repo_check_key "$d/key640"
assert_fails "mode must be exactly 600" repo_check_key "$d/key400"
assert_fails "a missing key is refused" repo_check_key "$d/nope"
out="$( (repo_check_key "$d/key644") 2>&1)"
assert_contains "$out" "$d/key644 must be mode 600 and owned by root" "the message names the file and the rule"
# Owned by someone other than the caller: refused. The caller is root on
# every server, so in production this means "owned by root".
out="$( (REPO_KEY_OWNER_UID=4242 repo_check_key "$d/key600") 2>&1)" && fail "a key owned by another uid is refused"
assert_contains "$out" "owned by root" "wrong owner gives the same message"

# On the Linux servers GNU stat answers `-c '%a %u'` with e.g. "600 0" (no
# leading zero). A stub stands in for it here, since tests run on macOS too.
gstubs="$d/gnu-stat"; mkdir -p "$gstubs"
cat > "$gstubs/stat" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == -c && "$2" == '%a %u' ]] || exit 1
echo "$STUB_STAT"
EOF
chmod +x "$gstubs/stat"
( PATH="$gstubs:$PATH" STUB_STAT="600 0" REPO_KEY_OWNER_UID=0 repo_check_key "$d/key600" ) \
  || fail "GNU stat: mode 600 owned by root is accepted"
for got in "644 0" "640 0" "400 0" "4600 0" "600 1000" "0600 0" ""; do
  ( PATH="$gstubs:$PATH" STUB_STAT="$got" REPO_KEY_OWNER_UID=0 repo_check_key "$d/key600" ) >/dev/null 2>&1 \
    && fail "GNU stat: '$got' is refused"
done
# A symlink to a key: stat looks at the link itself, not the key, so it is
# refused rather than followed.
ln -s "$d/key600" "$d/keylink"
assert_fails "a symlinked key is refused" repo_check_key "$d/keylink"

# --- repo_validate_url --------------------------------------------------------
( repo_validate_url "git@github.com:example-org/platform.git" ) || fail "an SSH github.com URL is accepted"
( repo_validate_url "git@github.com:example-org/platform" ) || fail "an SSH URL without .git is accepted"
for bad in \
  "https://github.com/example-org/platform.git" \
  "git@gitlab.com:example-org/platform.git" \
  "ssh://git@github.com/example-org/platform.git" \
  "git@github.com:example-org/plat form.git" \
  'git@github.com:example-org/platform.git;id' \
  'git@github.com:example-org/$(id).git' \
  "git@github.com:example-org/../x.git" \
  "git@github.com:example-org" \
  ""; do
  assert_fails "refused: '$bad'" repo_validate_url "$bad"
done
out="$( (repo_validate_url "https://github.com/example-org/platform.git") 2>&1)"
assert_contains "$out" "git@github.com:<org>/<repo>.git" "the message shows the expected form"
assert_contains "$out" "github.com only" "the message says only github.com is supported"

# --- pinned host keys ---------------------------------------------------------
kh="$(repo_github_known_hosts)"
assert_eq "3" "$(grep -c '^github\.com ' <<< "$kh")" "three pinned github.com host keys"
assert_eq "ecdsa-sha2-nistp256 ssh-ed25519 ssh-rsa" "$(awk '{print $2}' <<< "$kh" | sort | xargs)" "ed25519, ecdsa and rsa"
# The keys parse and have GitHub's published fingerprints (api.github.com/meta,
# ssh_key_fingerprints). Uses the real ssh-keygen; it only reads.
if command -v ssh-keygen >/dev/null 2>&1; then
  printf '%s\n' "$kh" > "$d/kh"
  fps="$(ssh-keygen -lf "$d/kh" | awk '{print $2}' | sort | xargs)"
  assert_eq "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s" \
    "$fps" "the pinned keys match GitHub's published fingerprints"
fi
# install.sh runs before any checkout exists, so it has its own copy.
assert_eq "$kh" "$(grep '^github\.com ' "$root/install.sh")" "install.sh's pinned host keys match lib/repoaccess.sh"

# --- use-deploy-key, through the library -------------------------------------
# Stubs: ssh-keygen writes a fake key pair; git answers ls-remote with
# $STUB_LSREMOTE_RC and logs it, and runs the real git for everything else.
stubs="$d/stubs"; mkdir -p "$stubs"
export STUB_LOG="$d/calls.log" STUB_LSREMOTE_RC=0 REAL_GIT="$real_git"
: > "$STUB_LOG"
cat > "$stubs/ssh-keygen" <<'EOF'
#!/usr/bin/env bash
echo "ssh-keygen $* umask=$(umask)" >> "$STUB_LOG"
f=""; while [[ $# -gt 0 ]]; do [[ "$1" == -f ]] && f="$2"; shift; done
[[ -e "$f" ]] && { echo "would overwrite $f" >&2; exit 1; }
# Not a real key, and no PEM header: the core export check would flag one.
printf 'FAKE-PRIVATE-KEY-MATERIAL\n' > "$f"
printf 'ssh-ed25519 AAAAPUBLICKEY test\n' > "$f.pub"
EOF
cat > "$stubs/git" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
  if [[ "$a" == ls-remote ]]; then
    echo "ls-remote $* GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-}" >> "$STUB_LOG"
    # STUB_LSREMOTE_RC_CONFIG: the answer when the checkout's own settings
    # are used (no GIT_SSH_COMMAND), to fail only the last check.
    [[ -z "${GIT_SSH_COMMAND:-}" && -n "${STUB_LSREMOTE_RC_CONFIG:-}" ]] && exit "$STUB_LSREMOTE_RC_CONFIG"
    exit "$STUB_LSREMOTE_RC"
  fi
done
exec "$REAL_GIT" "$@"
EOF
chmod +x "$stubs"/*
export PATH="$stubs:$PATH"

https_url="https://github.com/example-org/platform.git"
ssh_url="git@github.com:example-org/platform.git"

# new_checkout: a scratch git repo with an https origin. Prints its path.
new_checkout() {
  local r
  r="$(mktemp -d "$HARNESS_TMP/checkout.XXXXXX")"
  "$real_git" -C "$r" init -q
  "$real_git" -C "$r" remote add origin "$https_url"
  printf '%s\n' "$r"
}

repo="$(new_checkout)"
keys="$d/keys"
key="$keys/repo_deploy_key"
out="$d/out"; err="$d/err"

# First run: creates the key, prints only the public key, changes no remote.
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) > "$out" 2> "$err" \
  || fail "first run succeeds: $(cat "$err")"
[[ -f "$key" ]] || fail "the key is created"
assert_eq "600" "$(_repo_stat_mode_uid "$key" | awk '{print $1}')" "the new key is mode 600"
assert_contains "$(cat "$STUB_LOG")" "-t ed25519 -N  " "ssh-keygen makes an ed25519 key with no passphrase"
assert_contains "$(cat "$STUB_LOG")" "umask=0077" "ssh-keygen runs with umask 077"
assert_eq "ssh-ed25519 AAAAPUBLICKEY test" "$(cat "$out")" "stdout is the public key alone"
assert_contains "$(cat "$err")" "read-only deploy key" "says to add it as a read-only deploy key"
assert_contains "$(cat "$err")" "run the same command again" "says to run it again"
grep -q PRIVATE "$out" "$err" && fail "the private key is never printed"
assert_eq "$https_url" "$("$real_git" -C "$repo" remote get-url origin)" "remote unchanged until the key is added"
assert_eq "" "$("$real_git" -C "$repo" config --get core.sshCommand)" "no core.sshCommand until the key is added"
grep -q ls-remote "$STUB_LOG" && fail "the first run does not try the key yet"
[[ -e "$keys/known_hosts" ]] && fail "the first run writes no known_hosts"

# Second run, key not added on GitHub yet: ls-remote fails, nothing changes.
cp "$key" "$d/key.before"
STUB_LSREMOTE_RC=128
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) > "$out" 2> "$err" \
  && fail "a failing ls-remote fails the command"
assert_eq "$https_url" "$("$real_git" -C "$repo" remote get-url origin)" "a failing ls-remote leaves the remote as it was"
assert_eq "" "$("$real_git" -C "$repo" config --get core.sshCommand)" "a failing ls-remote sets no core.sshCommand"
assert_contains "$(cat "$err")" "nothing was changed" "says nothing was changed"
assert_contains "$(cat "$err")" "$key.pub" "points at the public key file"
assert_eq "" "$(diff "$d/key.before" "$key")" "an existing key is never overwritten"
grep -q PRIVATE "$out" "$err" && fail "the private key is never printed on failure"

# A failing ls-remote also keeps an existing core.sshCommand.
"$real_git" -C "$repo" config core.sshCommand "ssh -i /old"
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) >/dev/null 2>&1 && fail "still failing"
assert_eq "ssh -i /old" "$("$real_git" -C "$repo" config --get core.sshCommand)" "an existing core.sshCommand is kept on failure"
"$real_git" -C "$repo" config --unset core.sshCommand

# The key works but the last check (the checkout's own settings) fails:
# origin and core.sshCommand are put back, unset when there was none.
STUB_LSREMOTE_RC=0
export STUB_LSREMOTE_RC_CONFIG=128
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) >/dev/null 2> "$err" \
  && fail "a failing last check fails the command"
assert_contains "$(cat "$err")" "put the old ones back" "says the old settings are back"
assert_eq "$https_url" "$("$real_git" -C "$repo" remote get-url origin)" "a failing last check puts origin back"
"$real_git" -C "$repo" config --get core.sshCommand >/dev/null && fail "a failing last check unsets a core.sshCommand that was not there"
"$real_git" -C "$repo" config core.sshCommand "ssh -i /old"
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) >/dev/null 2>&1 && fail "still failing the last check"
assert_eq "ssh -i /old" "$("$real_git" -C "$repo" config --get core.sshCommand)" "a failing last check restores the old core.sshCommand"
assert_eq "$https_url" "$("$real_git" -C "$repo" remote get-url origin)" "origin is put back again"
"$real_git" -C "$repo" config --unset core.sshCommand
unset STUB_LSREMOTE_RC_CONFIG

# Second run, key added: known_hosts written, test passes, remote switched.
STUB_LSREMOTE_RC=0
: > "$STUB_LOG"
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) > "$out" 2> "$err" \
  || fail "second run succeeds: $(cat "$err")"
want_cmd="ssh -i $key -o IdentitiesOnly=yes -o UserKnownHostsFile=$keys/known_hosts -o StrictHostKeyChecking=yes"
assert_eq "$ssh_url" "$("$real_git" -C "$repo" remote get-url origin)" "origin is the SSH address"
assert_eq "$want_cmd" "$("$real_git" -C "$repo" config --get core.sshCommand)" "core.sshCommand uses the key and the pinned known_hosts"
assert_eq "$kh" "$(cat "$keys/known_hosts")" "known_hosts holds the pinned keys"
assert_contains "$(head -n1 "$STUB_LOG")" "ls-remote $ssh_url" "the key is tested against the new address"
assert_contains "$(head -n1 "$STUB_LOG")" "GIT_SSH_COMMAND=$want_cmd" "the test uses the deploy key"
assert_eq "" "$(sed -n 2p "$STUB_LOG" | grep -o 'GIT_SSH_COMMAND=.*' | sed 's/GIT_SSH_COMMAND=//')" "the last check uses the stored config, not GIT_SSH_COMMAND"
grep -q ssh-keygen "$STUB_LOG" && fail "an existing key is not made again"
assert_eq "" "$(cat "$out")" "nothing on stdout once the key works"
grep -q PRIVATE "$out" "$err" && fail "the private key is never printed on success"

# Third run, already on the SSH address: still fine, nothing changes.
cp "$repo/.git/config" "$d/config.before"
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) >/dev/null 2>&1 || fail "running again succeeds"
assert_eq "" "$(diff "$d/config.before" "$repo/.git/config")" "running again changes nothing"

# The key must be private: a readable key stops before any test.
chmod 644 "$key"
: > "$STUB_LOG"
( repo_use_deploy_key "$repo" "$ssh_url" "$key" "$keys/known_hosts" ) >/dev/null 2>&1 && fail "a readable key is refused"
grep -q ls-remote "$STUB_LOG" && fail "a readable key is refused before git is run"
chmod 600 "$key"

# A bad URL changes nothing and makes no key.
repo2="$(new_checkout)"
( repo_use_deploy_key "$repo2" "$https_url" "$d/keys2/k" "$d/keys2/known_hosts" ) >/dev/null 2>&1 && fail "an https URL is refused"
[[ -e "$d/keys2/k" ]] && fail "no key is made for a bad URL"

# --- the CLI command ----------------------------------------------------------
# Through bin/quarantine copied into a scratch repo: flags, lock, defaults.
crepo="$(mk_repo)"
mkdir -p "$crepo/bin" "$crepo/lib"
cp "$root/bin/quarantine" "$crepo/bin/"
cp "$root"/lib/*.sh "$crepo/lib/"
"$real_git" -C "$crepo" init -q
"$real_git" -C "$crepo" remote add origin "$https_url"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
export QUARANTINE_KEYS_DIR="$d/cli-keys"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$crepo" > "$QUARANTINE_CONFIG_FILE"
q="$crepo/bin/quarantine"

"$q" repo use-deploy-key --url "$ssh_url" > "$out" 2> "$err" || fail "CLI first run: $(cat "$err")"
[[ -f "$QUARANTINE_KEYS_DIR/repo_deploy_key" ]] || fail "the default key is <keys dir>/repo_deploy_key"
assert_eq "ssh-ed25519 AAAAPUBLICKEY test" "$(cat "$out")" "CLI prints the public key"
"$q" repo use-deploy-key --url "$ssh_url" >/dev/null 2> "$err" || fail "CLI second run: $(cat "$err")"
assert_eq "$ssh_url" "$("$real_git" -C "$crepo" remote get-url origin)" "CLI switches origin"
assert_contains "$("$real_git" -C "$crepo" config --get core.sshCommand)" "UserKnownHostsFile=$QUARANTINE_KEYS_DIR/known_hosts" "CLI uses <keys dir>/known_hosts"

# --key picks another file.
"$q" repo use-deploy-key --url "$ssh_url" --key "$d/other/key" >/dev/null 2>&1 || fail "CLI --key"
[[ -f "$d/other/key" ]] || fail "--key makes the key there"

assert_fails "CLI: --url is required" "$q" repo use-deploy-key
out="$("$q" repo use-deploy-key --url 2>&1)" && fail "CLI: --url with no value fails"
assert_contains "$out" "--url requires a value" "CLI: --url with no value says so"
assert_fails "CLI: an https URL is refused" "$q" repo use-deploy-key --url "$https_url"
assert_fails "CLI: a relative --key is refused" "$q" repo use-deploy-key --url "$ssh_url" --key rel/key
assert_fails "CLI: unknown option" "$q" repo use-deploy-key --url "$ssh_url" --bogus
assert_fails "CLI: unknown subcommand" "$q" repo frob

# The environment lock is taken: with it held, the command stops.
mkdir -p "$crepo/.quarantine-locks"
(
  exec 9>"$crepo/.quarantine-locks/dev.lock"
  flock -n 9 || exit 0
  "$q" repo use-deploy-key --url "$ssh_url" > /dev/null 2> "$err" && fail "CLI runs while the lock is held"
  assert_contains "$(cat "$err")" "already running" "CLI reports the held lock"
)

# --- install.sh's own copy of the checks --------------------------------------
# install.sh runs through `curl | sudo bash` before any checkout exists, so it
# cannot source lib/repoaccess.sh. Its two check functions are pulled out and
# run here on their own.
fn_src() { sed -n "/^$1() {/,/^}/p" "$root/install.sh"; }
for fn in install_check_ssh_url install_check_deploy_key; do
  [[ -n "$(fn_src "$fn")" ]] || fail "install.sh defines $fn"
done
install_fns="$(fn_src install_check_ssh_url; fn_src install_check_deploy_key)
die() { echo \"ERROR: \$*\" >&2; exit 1; }"
inst() { bash -c "$install_fns"$'\n'"$*" 2>&1; }

inst install_check_ssh_url "$ssh_url" >/dev/null || fail "install.sh accepts an SSH github.com URL"
out="$(inst install_check_ssh_url "$https_url")" && fail "install.sh refuses an https URL with a deploy key"
assert_contains "$out" "QUARANTINE_REPO_URL" "the message names QUARANTINE_REPO_URL"
assert_contains "$out" "git@github.com:<org>/<repo>.git" "the message shows the SSH form"
inst install_check_ssh_url "'git@github.com:example-org/x.git;id'" >/dev/null && fail "install.sh refuses shell characters"

inst install_check_deploy_key "$d/key600" >/dev/null || fail "install.sh accepts a mode 600 key"
out="$(inst install_check_deploy_key "$d/key644")" && fail "install.sh refuses a world-readable key"
assert_contains "$out" "must be mode 600 and owned by root" "install.sh says why"
assert_contains "$out" "chmod 600" "install.sh says how to fix it"
inst install_check_deploy_key "$d/key640" >/dev/null && fail "install.sh refuses a group-readable key"
inst install_check_deploy_key "$d/nope" >/dev/null && fail "install.sh refuses a missing key"
inst install_check_deploy_key rel/key >/dev/null && fail "install.sh refuses a relative key path"

# With QUARANTINE_DEPLOY_KEY unset, install.sh clones exactly as before:
# a shallow clone of QUARANTINE_REPO_URL into QUARANTINE_INSTALL_DIR.
assert_contains "$(cat "$root/install.sh")" '  install_clone "$QUARANTINE_REPO_URL" "$QUARANTINE_INSTALL_DIR" --depth 1' "the fork install is a shallow clone"
assert_contains "$(cat "$root/install.sh")" '    git clone "$@" "$url" "$dir"' "plain clone is unchanged"
# The deploy key checks run before anything is installed (main's order).
first_apt="$(grep -n '^  install_deps$' "$root/install.sh" | head -n1 | cut -d: -f1)"
first_check="$(grep -n '^    install_check_deploy_key ' "$root/install.sh" | head -n1 | cut -d: -f1)"
[[ -n "$first_check" && -n "$first_apt" && "$first_check" -lt "$first_apt" ]] \
  || fail "install.sh checks the deploy key before installing anything"

# The whole install.sh, with id, apt-get, git, curl and docker as stubs that
# only log: a readable key or an https URL stops it before anything runs.
istubs="$d/install-stubs"; mkdir -p "$istubs"
export INSTALL_LOG="$d/install.log"
printf '#!/usr/bin/env bash\necho 0\n' > "$istubs/id"
for c in apt-get git curl docker; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$INSTALL_LOG"\n' "$c" > "$istubs/$c"
done
chmod +x "$istubs"/*
run_install() {
  : > "$INSTALL_LOG"
  env PATH="$istubs:$PATH" QUARANTINE_INSTALL_DIR="$d/install/repo" QUARANTINE_KEYS_DIR="$d/install/keys" \
    QUARANTINE_BIN_LINK="$d/install/bin" "$@" bash "$root/install.sh" 2>&1
}
out="$(run_install QUARANTINE_DEPLOY_KEY="$d/key644" QUARANTINE_REPO_URL="$ssh_url")" \
  && fail "install.sh stops on a world-readable key"
assert_contains "$out" "$d/key644 must be mode 600 and owned by root" "install.sh says the key is not private"
assert_eq "" "$(cat "$INSTALL_LOG")" "nothing is installed or cloned with a readable key"
out="$(run_install QUARANTINE_DEPLOY_KEY="$d/key600" QUARANTINE_REPO_URL="$https_url")" \
  && fail "install.sh stops on an https URL with a deploy key"
assert_contains "$out" "QUARANTINE_REPO_URL must look like git@github.com:<org>/<repo>.git" "install.sh says the URL must be SSH"
assert_eq "" "$(cat "$INSTALL_LOG")" "nothing is installed or cloned with an https URL"
# The same check for the org address of the pinned layout.
out="$(run_install QUARANTINE_DEPLOY_KEY="$d/key600" QUARANTINE_ORG_URL="$https_url")" \
  && fail "install.sh stops on an https org URL with a deploy key"
assert_contains "$out" "the org address (--org or QUARANTINE_ORG_URL) must look like git@github.com:<org>/<repo>.git" "install.sh says the org URL must be SSH"
assert_eq "" "$(cat "$INSTALL_LOG")" "nothing is installed or cloned with an https org URL"
# The keys dir ends up in core.sshCommand unquoted, so it is checked too.
out="$(run_install QUARANTINE_DEPLOY_KEY="$d/key600" QUARANTINE_REPO_URL="$ssh_url" QUARANTINE_KEYS_DIR="$d/my keys")" \
  && fail "install.sh stops on a keys dir with a space"
assert_contains "$out" "QUARANTINE_KEYS_DIR must be an absolute path" "install.sh says the keys dir is not plain"
assert_eq "" "$(cat "$INSTALL_LOG")" "nothing is installed or cloned with a bad keys dir"

# install.sh's URL and path rules are copies of lib/repoaccess.sh's: the
# regex text must be the same in both files.
url_re() { grep -o '\^git@github[^ ]*\$' "$1" | sort -u; }
path_re() { grep -o '\^/\[A-Za-z0-9\._/-\]+\$' "$1" | sort -u; }
assert_eq "$(url_re "$root/lib/repoaccess.sh")" "$(url_re "$root/install.sh")" "install.sh's URL rule matches lib/repoaccess.sh"
assert_eq "1" "$(url_re "$root/install.sh" | wc -l | tr -d ' ')" "one URL rule in install.sh"
assert_eq "$(path_re "$root/lib/repoaccess.sh")" "$(path_re "$root/install.sh")" "install.sh's path rule matches lib/repoaccess.sh"
assert_eq "1" "$(path_re "$root/install.sh" | wc -l | tr -d ' ')" "one path rule in install.sh"
