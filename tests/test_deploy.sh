#!/usr/bin/env bash
# `quarantine deploy` in the pinned layout: the org repo pins one core
# release; deploy fetches it into core/<version>/, runs its check and start,
# then points core/current at it. In the fork layout (repo: in the server
# config) deploy is the same as upgrade.
#
# The "core source" here is a local bare repo with tags v1.0.0 and v1.1.0.
# Each tag holds a stub bin/quarantine that writes "<version> <command>" to
# $STUB_LOG and fails when the file $STUB_FAIL_DIR/<version>-<command> exists.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
cli="$root/bin/quarantine"
base="$(cd -P "$HARNESS_TMP" && pwd)"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@" >/dev/null 2>&1; }

export STUB_LOG="$base/stub.log" STUB_FAIL_DIR="$base/fail"
mkdir -p "$STUB_FAIL_DIR"

# --- the core source: tags v1.0.0 and v1.1.0 -------------------------------
src_work="$base/core-work"
g init "$src_work"
mkdir -p "$src_work/bin"
for v in 1.0.0 1.1.0; do
  cat > "$src_work/bin/quarantine" <<EOF
#!/usr/bin/env bash
echo "$v \$1" >> "\$STUB_LOG"
[[ -e "\$STUB_FAIL_DIR/$v-\$1" ]] && exit 1
exit 0
EOF
  chmod +x "$src_work/bin/quarantine"
  printf '%s\n' "$v" > "$src_work/VERSION"
  g -C "$src_work" add -A
  g -C "$src_work" commit -m "core $v"
  g -C "$src_work" tag -a "v$v" -m "v$v"
done
g clone --bare "$src_work" "$base/core.git"
source_url="file://$base/core.git"
c100="$(git -C "$src_work" rev-parse 'v1.0.0^{commit}')"
c110="$(git -C "$src_work" rev-parse 'v1.1.0^{commit}')"

# --- a fresh server: org origin, laptop clone, server clone ------------------
# new_server: a new QUARANTINE_ROOT with the org at $QUARANTINE_ROOT/org,
# pinned to 1.0.0 (nothing fetched yet), and a server config naming it.
n=0
new_server() {
  n=$((n + 1))
  export QUARANTINE_ROOT="$base/srv$n"
  laptop="$base/laptop$n"
  mkdir -p "$QUARANTINE_ROOT"
  g init "$laptop"
  pin 1.0.0 "$c100"
  g clone --bare "$laptop" "$base/org$n.git"
  g -C "$laptop" remote add origin "$base/org$n.git"
  g -C "$laptop" fetch origin
  g -C "$laptop" branch -u origin/main
  g clone "$base/org$n.git" "$QUARANTINE_ROOT/org"
  export QUARANTINE_CONFIG_FILE="$QUARANTINE_ROOT/quarantine.yaml"
  printf 'org: %s\nenv: dev\ndomain: example.test\n' "$QUARANTINE_ROOT/org" > "$QUARANTINE_CONFIG_FILE"
  : > "$STUB_LOG"
  rm -f "$STUB_FAIL_DIR"/*
}
# pin <version> <commit>: commit a new pin on the laptop and push it.
pin() {
  printf 'schema: 1\ncore:\n  version: %s\n  commit: %s\n  source: %s\n' "$1" "$2" "$source_url" > "$laptop/quarantine.yaml"
  g -C "$laptop" add -A
  g -C "$laptop" commit -m "pin core $1"
  git -C "$laptop" remote | grep -q origin && g -C "$laptop" push origin main
  return 0
}
current() { readlink "$QUARANTINE_ROOT/core/current" 2>/dev/null || echo none; }
deploy() { "$cli" deploy "$@" 2>&1; }

# fetches_and_switches
new_server
out="$(deploy)" || fail "first deploy fails: $out"
assert_eq 1.0.0 "$(current)" "current points at 1.0.0"
assert_eq "$c100" "$(git -C "$QUARANTINE_ROOT/core/1.0.0" rev-parse HEAD)" "1.0.0 is the pinned commit"
assert_eq $'1.0.0 check\n1.0.0 start' "$(cat "$STUB_LOG")" "the new core checks, then starts"
pin 1.1.0 "$c110"
: > "$STUB_LOG"
sha="$(git -C "$laptop" rev-parse HEAD)"
out="$(deploy --ref "$sha")" || fail "deploy --ref fails: $out"
assert_eq 1.1.0 "$(current)" "current moves to 1.1.0"
assert_eq "$sha" "$(git -C "$QUARANTINE_ROOT/org" rev-parse HEAD)" "the org is at --ref"
assert_eq $'1.1.0 check\n1.1.0 start' "$(cat "$STUB_LOG")" "1.1.0 checks, then starts"
[[ -d "$QUARANTINE_ROOT/core/1.0.0" ]] || fail "the previous core stays for a rollback"
[[ -z "$(find "$QUARANTINE_ROOT/core" -maxdepth 1 -name '.*' ! -name . )" ]] || fail "no temporary files are left in core/"

# refuses_moved_tag: the pin says 1.1.0 but names 1.0.0's commit.
new_server
deploy >/dev/null || fail "first deploy fails"
pin 1.1.0 "$c100"
: > "$STUB_LOG"
out="$(deploy)" && fail "a moved tag must fail the deploy"
assert_contains "$out" "$c110" "the message names the tag's commit"
assert_contains "$out" "$c100" "the message names the pinned commit"
assert_eq 1.0.0 "$(current)" "current is unchanged after a moved tag"
[[ ! -e "$QUARANTINE_ROOT/core/1.1.0" ]] || fail "a moved tag leaves no core/1.1.0"
assert_eq "" "$(cat "$STUB_LOG")" "nothing is checked or started after a moved tag"

# refuses_existing_folder_at_another_commit: a core/<version> already there
# is trusted only at the pinned commit.
new_server
deploy >/dev/null || fail "first deploy fails"
g clone --branch v1.0.0 "$base/core.git" "$QUARANTINE_ROOT/core/1.1.0"
pin 1.1.0 "$c110"
out="$(deploy)" && fail "a core folder at the wrong commit must fail the deploy"
assert_contains "$out" "$c100" "the message names the folder's commit"
assert_contains "$out" "$c110" "the message names the pinned commit"
assert_eq 1.0.0 "$(current)" "current is unchanged when the folder is wrong"

# failed_fetch_leaves_no_folder: no tag v2.0.0 in the source.
new_server
deploy >/dev/null || fail "first deploy fails"
pin 2.0.0 "$c110"
out="$(deploy)" && fail "a missing tag must fail the deploy"
[[ ! -e "$QUARANTINE_ROOT/core/2.0.0" ]] || fail "a failed fetch leaves no core/2.0.0"
[[ -z "$(find "$QUARANTINE_ROOT/core" -maxdepth 1 -name '.*' ! -name . )" ]] || fail "a failed fetch leaves no temporary folder"
assert_eq 1.0.0 "$(current)" "current is unchanged after a failed fetch"

# failed_check_changes_nothing
new_server
deploy >/dev/null || fail "first deploy fails"
pin 1.1.0 "$c110"
: > "$STUB_LOG"
touch "$STUB_FAIL_DIR/1.1.0-check"
out="$(deploy)" && fail "a failed check must fail the deploy"
assert_eq "1.1.0 check" "$(cat "$STUB_LOG")" "nothing starts after a failed check"
assert_eq 1.0.0 "$(current)" "current is unchanged after a failed check"

# failed_start_rolls_back
new_server
deploy >/dev/null || fail "first deploy fails"
pin 1.1.0 "$c110"
: > "$STUB_LOG"
touch "$STUB_FAIL_DIR/1.1.0-start"
"$cli" deploy >/dev/null 2>&1
assert_eq 1 "$?" "a failed start exits 1"
assert_eq $'1.1.0 check\n1.1.0 start\n1.0.0 start' "$(cat "$STUB_LOG")" "the previous core starts again"
assert_eq 1.0.0 "$(current)" "current is unchanged after a failed start"

# failed_first_start_has_nothing_to_roll_back
new_server
touch "$STUB_FAIL_DIR/1.0.0-start"
out="$(deploy)" && fail "a failed first start must fail the deploy"
assert_contains "$out" "no previous core" "a failed first start says there is nothing to go back to"
assert_eq none "$(current)" "a failed first start sets no current"

# refuses_non_fast_forward: nothing changes when the org cannot fast-forward.
new_server
deploy >/dev/null || fail "first deploy fails"
pin 1.1.0 "$c110"
printf 'local\n' > "$QUARANTINE_ROOT/org/local.txt"
g -C "$QUARANTINE_ROOT/org" add -A
g -C "$QUARANTINE_ROOT/org" commit -m "a commit made on the server"
: > "$STUB_LOG"
out="$(deploy)" && fail "a non-fast-forward must fail the deploy"
assert_eq "" "$(cat "$STUB_LOG")" "nothing runs after a non-fast-forward"
[[ ! -e "$QUARANTINE_ROOT/core/1.1.0" ]] || fail "nothing is fetched after a non-fast-forward"
assert_eq 1.0.0 "$(current)" "current is unchanged after a non-fast-forward"

# keeps_two_versions: an older core folder goes; current and the one before stay.
new_server
mkdir -p "$QUARANTINE_ROOT/core"
g clone --branch v1.0.0 "$base/core.git" "$QUARANTINE_ROOT/core/0.9.0"
deploy >/dev/null || fail "deploy 1.0.0 fails"
pin 1.1.0 "$c110"
deploy >/dev/null || fail "deploy 1.1.0 fails"
assert_eq $'1.0.0\n1.1.0\ncurrent' "$(ls "$QUARANTINE_ROOT/core")" "keeps two versions"
# Back to 1.0.0 (a downgrade): 1.1.0 is the one switched from, so it stays.
pin 1.0.0 "$c100"
deploy >/dev/null || fail "deploy back to 1.0.0 fails"
assert_eq 1.0.0 "$(current)" "current moves back to 1.0.0"
assert_eq $'1.0.0\n1.1.0\ncurrent' "$(ls "$QUARANTINE_ROOT/core")" "a downgrade keeps both"

# fork_layout_is_upgrade: repo: in the server config. The checkout holds the
# real CLI; deploy fast-forwards it like upgrade, then re-runs start (which
# stops early here: the environment does not exist).
fork_origin="$base/fork.git"
fork_work="$base/fork-work"
g init "$fork_work"
mkdir -p "$fork_work/bin" "$fork_work/lib" "$fork_work/provisioners"
cp "$root/bin/quarantine" "$fork_work/bin/"
cp "$root"/lib/*.sh "$fork_work/lib/"
cp "$root"/provisioners/*.sh "$fork_work/provisioners/"
printf 'apps: []\n' > "$fork_work/catalog.yaml"
g -C "$fork_work" add -A
g -C "$fork_work" commit -m one
g clone --bare "$fork_work" "$fork_origin"
fork="$base/fork"
g clone "$fork_origin" "$fork"
printf 'two\n' > "$fork_work/two.txt"
g -C "$fork_work" add -A
g -C "$fork_work" commit -m two
g -C "$fork_work" push "$fork_origin" main
export QUARANTINE_CONFIG_FILE="$base/fork.yaml"
export QUARANTINE_ROOT="$base/fork-root"
printf 'repo: %s\nenv: nope\ndomain: example.test\n' "$fork" > "$QUARANTINE_CONFIG_FILE"
out="$("$fork/bin/quarantine" deploy 2>&1)" && fail "fork deploy should stop at start here"
assert_eq "$(git -C "$fork_work" rev-parse HEAD)" "$(git -C "$fork" rev-parse HEAD)" "fork deploy fast-forwards the checkout"
assert_contains "$out" "fetching latest 'main'" "fork deploy runs upgrade"
assert_contains "$out" "environment 'nope' not found" "fork deploy then runs start"
[[ ! -e "$QUARANTINE_ROOT" ]] || fail "fork deploy touches no pinned folders"
