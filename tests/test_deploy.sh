#!/usr/bin/env bash
# `quarantine deploy` in the pinned layout: the org repo pins one core
# release; deploy fetches it into core/<version>/, runs its check and start,
# then points core/current at it. In the fork layout (repo: in the server
# config) deploy is the same as upgrade.
# The server they run on is in deploy_helpers.sh.
# shellcheck source=tests/deploy_helpers.sh
source "$(dirname "$0")/deploy_helpers.sh"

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
assert_eq "" "$(leftovers)" "no temporary files are left in core/"
assert_contains "$out" "deploying org commit $sha" "deploy logs the org commit"

# installs_new_core_tools_before_check: on a pin bump, the new core's
# install-deps.sh runs before its check, so its pinned tools are in place.
new_server
deploy >/dev/null || fail "first deploy fails"
pin 1.1.0 "$c110"
: > "$STUB_LOG.order"
out="$(deploy)" || fail "deploy 1.1.0 fails: $out"
assert_eq $'1.1.0 install-deps\n1.1.0 check\n1.1.0 start' "$(cat "$STUB_LOG.order")" "the new core installs its tools, then checks"

# failed_install_deps_changes_nothing
new_server
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
pin 1.1.0 "$c110"
: > "$STUB_LOG.order"
touch "$STUB_FAIL_DIR/1.1.0-install-deps"
out="$(deploy)" && fail "a failed install-deps must fail the deploy"
assert_contains "$out" "could not install its tools" "a failed install-deps says so"
assert_eq "$old" "$(org_head)" "a failed install-deps puts the org back"
assert_eq "1.1.0 install-deps" "$(cat "$STUB_LOG.order")" "nothing is checked after a failed install-deps"
assert_eq 1.0.0 "$(current)" "current is unchanged after a failed install-deps"

# refuses_moved_tag: the pin says 1.1.0 but names 1.0.0's commit.
new_server
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
pin 1.1.0 "$c100"
: > "$STUB_LOG"
out="$(deploy)" && fail "a moved tag must fail the deploy"
assert_eq "$old" "$(org_head)" "a moved tag puts the org back"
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
assert_eq "" "$(leftovers)" "a failed fetch leaves no temporary folder"
assert_eq 1.0.0 "$(current)" "current is unchanged after a failed fetch"

# failed_check_changes_nothing
new_server
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
pin 1.1.0 "$c110"
: > "$STUB_LOG"
touch "$STUB_FAIL_DIR/1.1.0-check"
out="$(deploy)" && fail "a failed check must fail the deploy"
assert_eq "$old" "$(org_head)" "a failed check puts the org back"
assert_eq "1.1.0 check" "$(cat "$STUB_LOG")" "nothing starts after a failed check"
assert_eq 1.0.0 "$(current)" "current is unchanged after a failed check"

# failed_start_rolls_back
new_server
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
pin 1.1.0 "$c110"
new="$(git -C "$laptop" rev-parse HEAD)"
: > "$STUB_LOG"
: > "$STUB_LOG.heads"
touch "$STUB_FAIL_DIR/1.1.0-start"
"$cli" deploy >/dev/null 2>&1
assert_eq 1 "$?" "a failed start exits 1"
assert_eq "$old" "$(org_head)" "a failed start puts the org back"
assert_eq $'1.1.0 check '"$new"$'\n1.1.0 start '"$new"$'\n1.0.0 start '"$old" "$(cat "$STUB_LOG.heads")" "the org is put back before the previous core starts"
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

# same_core_starts_old_org_again: an org-only change whose start fails. The
# core is the same, so start runs again with it on the org as it was, to put
# the services back on the old org's config. The deploy still fails.
new_server
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
printf 'x\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "an org change"
g -C "$laptop" push origin main
new="$(git -C "$laptop" rev-parse HEAD)"
: > "$STUB_LOG"
: > "$STUB_LOG.heads"
touch "$STUB_FAIL_DIR/1.0.0-start-once"
out="$("$cli" deploy 2>&1)"
assert_eq 1 "$?" "a failed start with the same core exits 1"
assert_eq "$old" "$(org_head)" "same core puts the org back"
assert_eq $'1.0.0 check '"$new"$'\n1.0.0 start '"$new"$'\n1.0.0 start '"$old" "$(cat "$STUB_LOG.heads")" "same core starts again on the old org"
assert_contains "$out" "started again with core 1.0.0 on org $old" "same core says the old org was started again"
assert_eq 1.0.0 "$(current)" "same core leaves current alone"

# waits_for_the_changed_app: only the first start does. Going back must also
# work when that app was down before.
new_server
deploy >/dev/null || fail "first deploy fails"
printf 'x\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "an org change"
g -C "$laptop" push origin main
: > "$STUB_LOG"
touch "$STUB_FAIL_DIR/1.0.0-start-once"
out="$(QUARANTINE_WAIT_FOR_APP=kuma deploy)" && fail "an app that does not stay up must fail the deploy"
assert_eq $'1.0.0 check\n1.0.0 start\n1.0.0 waits for kuma\n1.0.0 start' "$(cat "$STUB_LOG")" "going back does not wait for the app"

# same_core_second_start_fails_too
new_server
deploy >/dev/null || fail "first deploy fails"
printf 'x\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "an org change"
g -C "$laptop" push origin main
: > "$STUB_LOG"
touch "$STUB_FAIL_DIR/1.0.0-start"
out="$(deploy)" && fail "a failed start with the same core must fail the deploy"
assert_eq $'1.0.0 check\n1.0.0 start\n1.0.0 start' "$(cat "$STUB_LOG")" "same core tries start once more"
assert_contains "$out" "failed again on the old org" "a second failed start says so"

# org_restore_fails_starts_nothing: putting the org back fails (a tracked
# file that differs between the two commits was changed during start). The
# previous core must not start on the new org.
new_server
printf 'one\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "a note"
g -C "$laptop" push origin main
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
printf 'two\n' > "$laptop/note.txt"
pin 1.1.0 "$c110"
new="$(git -C "$laptop" rev-parse HEAD)"
: > "$STUB_LOG.order"
touch "$STUB_FAIL_DIR/1.1.0-start"
echo note.txt > "$STUB_FAIL_DIR/1.1.0-start-dirty"
out="$(deploy)" && fail "a failed org restore must fail the deploy"
assert_eq $'1.1.0 install-deps\n1.1.0 check\n1.1.0 start' "$(cat "$STUB_LOG.order")" "no core starts after a failed org restore"
assert_contains "$out" "start with core 1.1.0 failed; could not put $QUARANTINE_ROOT/org back at $old" "a failed restore names the failure and old_head"
assert_contains "$out" "it is at $new" "a failed restore names the current HEAD"
assert_contains "$out" "Fix the org checkout by hand" "a failed restore says what to do"
assert_contains "$out" "That start already ran, so services may be half-started" "a failed restore after start says the start ran"
assert_contains "$out" "then run 'quarantine start': it uses core 1.0.0" "a failed restore after start points at start with the previous core"
case "$out" in *"run 'quarantine deploy' again"*) fail "a failed restore after start must not say to deploy again" ;; esac
assert_eq 1.0.0 "$(current)" "a failed restore leaves current alone"

# org_restore_fails_after_check: the same, but check failed, so nothing
# started: deploy again is the way on.
new_server
printf 'one\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "a note"
g -C "$laptop" push origin main
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
printf 'two\n' > "$laptop/note.txt"
pin 1.1.0 "$c110"
: > "$STUB_LOG.order"
touch "$STUB_FAIL_DIR/1.1.0-check"
echo note.txt > "$STUB_FAIL_DIR/1.1.0-check-dirty"
"$cli" deploy > "$base/out.txt" 2>&1
assert_eq 1 "$?" "check path: a failed restore exits 1"
out="$(cat "$base/out.txt")"
assert_eq $'1.1.0 install-deps\n1.1.0 check' "$(cat "$STUB_LOG.order")" "check path: nothing starts after a failed restore"
assert_contains "$out" "core 1.1.0 check failed; nothing was started and core/current is unchanged; could not put $QUARANTINE_ROOT/org back at $old" "check path: the message names the failure and old_head"
assert_contains "$out" "Nothing was started. Fix the org checkout by hand" "check path: says nothing started"
assert_contains "$out" "then run 'quarantine deploy' again" "check path: points at deploy"

# org_restore_fails_first_deploy: start failed on a first deploy and the org
# cannot be put back. There is no previous core to start.
new_server
printf 'one\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "a note"
g -C "$laptop" push origin main
touch "$STUB_FAIL_DIR/1.0.0-start"
echo note.txt > "$STUB_FAIL_DIR/1.0.0-start-dirty"
printf 'two\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "another note"
g -C "$laptop" push origin main
: > "$STUB_LOG.order"
out="$(deploy)" && fail "first deploy: a failed restore must fail"
assert_contains "$out" "That start already ran, so services may be half-started, and there is no previous core to go back to" "first deploy: a failed restore says there is nothing to go back to"
assert_contains "$out" "then run 'quarantine deploy' again" "first deploy: a failed restore points at deploy"
assert_eq none "$(current)" "first deploy: a failed restore sets no current"

# org_restore_fails_on_signal: the same, from the signal path.
new_server
printf 'one\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "a note"
g -C "$laptop" push origin main
deploy >/dev/null || fail "first deploy fails"
old="$(org_head)"
printf 'two\n' > "$laptop/note.txt"
pin 1.1.0 "$c110"
new="$(git -C "$laptop" rev-parse HEAD)"
echo TERM > "$STUB_FAIL_DIR/1.1.0-start-sig"
echo note.txt > "$STUB_FAIL_DIR/1.1.0-start-dirty"
"$cli" deploy > "$base/out.txt" 2>&1
assert_eq 143 "$?" "signal: a failed restore keeps the signal's exit code"
out="$(cat "$base/out.txt")"
assert_contains "$out" "could not put $QUARANTINE_ROOT/org back at $old" "signal: a failed restore names old_head"
assert_contains "$out" "it is at $new" "signal: a failed restore names the current HEAD"
assert_contains "$out" "deploy interrupted; could not put" "signal: the message says the deploy was interrupted"
case "$out" in *"org put back at"*) fail "signal: a failed restore must not say the org was put back" ;; esac
assert_contains "$out" "Services may be half-started" "signal: a failed restore says services may be half-started"
case "$out" in *"othing else was started"* | *"othing was started"*) fail "signal: a failed restore must not say nothing was started" ;; esac

# signal_on_first_deploy: no core/current yet, so 'quarantine start' has no
# core to run; the message offers only deploy.
new_server
echo TERM > "$STUB_FAIL_DIR/1.0.0-start-sig"
"$cli" deploy > "$base/out.txt" 2>&1
assert_eq 143 "$?" "first deploy: SIGTERM exits 143"
out="$(cat "$base/out.txt")"
assert_contains "$out" "core/current still points at nothing (first deploy) — run 'quarantine deploy' again" "first deploy: a signal points at deploy"
case "$out" in *"quarantine start"*) fail "first deploy: a signal must not offer 'quarantine start'" ;; esac

# signal_on_first_deploy_restore_fails: the same, when the org cannot be put back.
new_server
printf 'one\n' > "$laptop/note.txt"
g -C "$laptop" add -A
g -C "$laptop" commit -m "a note"
g -C "$laptop" push origin main
echo TERM > "$STUB_FAIL_DIR/1.0.0-start-sig"
echo note.txt > "$STUB_FAIL_DIR/1.0.0-start-dirty"
"$cli" deploy > "$base/out.txt" 2>&1
assert_eq 143 "$?" "first deploy, failed restore: SIGTERM exits 143"
out="$(cat "$base/out.txt")"
assert_contains "$out" "could not put" "first deploy, failed restore: says the org is not back"
assert_contains "$out" "then run 'quarantine deploy' again" "first deploy, failed restore: points at deploy"
case "$out" in *"quarantine start"*) fail "first deploy, failed restore: must not offer 'quarantine start'" ;; esac

# upgrade_refuses_pinned_layout
new_server
out="$("$cli" upgrade 2>&1)" && fail "upgrade must fail in the pinned layout"
assert_contains "$out" "this server uses the pinned layout; use 'quarantine deploy'" "upgrade points at deploy"

# ref_must_be_full_sha
new_server
out="$(deploy --ref abc123)" && fail "a short --ref must fail"
assert_contains "$out" "--ref must be a full commit (40 hex characters)" "a short --ref says why"
assert_eq none "$(current)" "a short --ref changes nothing"

# ref_behind_head_refused: --ref names an older commit than the org has.
new_server
deploy >/dev/null || fail "first deploy fails"
older="$(org_head)"
pin 1.1.0 "$c110"
deploy >/dev/null || fail "deploy 1.1.0 fails"
now="$(org_head)"
out="$(deploy --ref "$older")" && fail "a --ref behind HEAD must fail"
assert_contains "$out" "$older" "the message names --ref"
assert_contains "$out" "$now" "the message names HEAD"
assert_eq "$now" "$(org_head)" "a --ref behind HEAD leaves the org alone"
assert_eq 1.1.0 "$(current)" "a --ref behind HEAD leaves current alone"

# requires_main_branch
new_server
g -C "$QUARANTINE_ROOT/org" checkout -b other
out="$(deploy)" && fail "deploy off main must fail"
assert_contains "$out" "expected $QUARANTINE_ROOT/org to be on branch 'main'" "deploy off main says why"
assert_eq none "$(current)" "deploy off main changes nothing"

# held_lock_refuses: a second deploy fails fast.
new_server
mkdir -p "$QUARANTINE_ROOT/core"
exec 8>"$QUARANTINE_ROOT/core/.deploy.lock"
flock -n 8 || fail "test could not take the lock"
out="$(deploy)" && fail "deploy must fail while another holds the lock"
assert_contains "$out" "another deploy is running" "a held lock says so"
assert_eq "" "$(cat "$STUB_LOG")" "nothing runs while the lock is held"
exec 8>&-
deploy >/dev/null || fail "deploy works once the lock is free"

# stale_fetch_is_pruned: a .fetch-* folder left by a killed run goes.
new_server
mkdir -p "$QUARANTINE_ROOT/core/.fetch-1.0.0.AbCdEf"
touch "$QUARANTINE_ROOT/core/.fetch-1.0.0.AbCdEf/half-cloned"
deploy >/dev/null || fail "deploy with a stale fetch folder fails"
assert_eq "" "$(leftovers)" "a stale .fetch-* folder is pruned"
assert_eq 1.0.0 "$(current)" "deploy with a stale fetch folder still switches"

# refuses_modified_core_folder: a core folder with local edits is not trusted.
new_server
mkdir -p "$QUARANTINE_ROOT/core"
g clone --branch v1.1.0 "$base/core.git" "$QUARANTINE_ROOT/core/1.1.0"
echo changed > "$QUARANTINE_ROOT/core/1.1.0/VERSION"
pin 1.1.0 "$c110"
out="$(deploy)" && fail "a modified core folder must fail the deploy"
assert_contains "$out" "has local changes" "a modified core folder says why"
assert_eq "" "$(cat "$STUB_LOG")" "nothing runs from a modified core folder"

# refuses_core_folder_inside_another_repo: a plain folder inside some other
# git repo would report that repo's HEAD.
new_server
mkdir -p "$QUARANTINE_ROOT/core/1.1.0"
g init "$QUARANTINE_ROOT/core"
pin 1.1.0 "$c110"
out="$(deploy)" && fail "a core folder that is not its own repo must fail"
assert_contains "$out" "is not a git clone of its own" "a folder inside another repo says why"
rm -rf "$QUARANTINE_ROOT/core/.git"

# prune_failure_only_warns: an old folder that cannot be removed.
new_server
mkdir -p "$QUARANTINE_ROOT/core/0.8.0/locked" "$QUARANTINE_ROOT/core/0.9.0"
touch "$QUARANTINE_ROOT/core/0.8.0/locked/file"
chmod 555 "$QUARANTINE_ROOT/core/0.8.0/locked"
out="$(deploy)" || fail "a prune failure must not fail the deploy: $out"
assert_contains "$out" "could not remove" "a prune failure warns"
assert_eq 1.0.0 "$(current)" "a prune failure still switches"
chmod 755 "$QUARANTINE_ROOT/core/0.8.0/locked"

# signal_during_start_restores_org: TERM or HUP (an SSH drop) after the
# merge puts the org back, says so, and starts nothing else.
for sig in TERM:143 HUP:129; do
  name="${sig%%:*}" code="${sig##*:}"
  new_server
  deploy >/dev/null || fail "first deploy fails"
  old="$(org_head)"
  pin 1.1.0 "$c110"
  : > "$STUB_LOG"
  echo "$name" > "$STUB_FAIL_DIR/1.1.0-start-sig"
  out="$("$cli" deploy 2>&1)"
  assert_eq "$code" "$?" "deploy stopped by SIG$name exits $code"
  assert_eq "$old" "$(org_head)" "SIG$name puts the org back"
  assert_eq 1.0.0 "$(current)" "SIG$name leaves current alone"
  assert_contains "$out" "deploy interrupted: org put back at $old; services may be half-started; core/current still points at 1.0.0 — run 'quarantine deploy' again or 'quarantine start'" "SIG$name says what state it left"
  assert_eq $'1.1.0 check\n1.1.0 start' "$(cat "$STUB_LOG")" "SIG$name starts no other core"
  rm -f "$STUB_FAIL_DIR/1.1.0-start-sig"
  deploy >/dev/null || fail "deploy works again after SIG$name (lock released)"
  assert_eq 1.1.0 "$(current)" "the next deploy after SIG$name switches"
done

# refuses_core_folder_with_unreadable_status: a git status that fails is
# not "clean".
new_server
mkdir -p "$QUARANTINE_ROOT/core"
g clone --branch v1.1.0 "$base/core.git" "$QUARANTINE_ROOT/core/1.1.0"
echo garbage > "$QUARANTINE_ROOT/core/1.1.0/.git/index"
pin 1.1.0 "$c110"
out="$(deploy)" && fail "a core folder whose git status fails must fail the deploy"
assert_contains "$out" "could not read git status" "a failing git status says so"
assert_eq "" "$(cat "$STUB_LOG")" "nothing runs from a folder with a failing git status"

# dubious_ownership_is_named: git refuses a folder owned by another user.
# A git wrapper fakes that refusal for core/1.1.0 only.
new_server
mkdir -p "$QUARANTINE_ROOT/core"
g clone --branch v1.1.0 "$base/core.git" "$QUARANTINE_ROOT/core/1.1.0"
pin 1.1.0 "$c110"
fakebin="$base/fakebin"
mkdir -p "$fakebin"
realgit="$(command -v git)"
cat > "$fakebin/git" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == -C && "\$2" == "$QUARANTINE_ROOT/core/1.1.0" ]]; then
  echo "fatal: detected dubious ownership in repository at '\$2'" >&2
  exit 128
fi
exec "$realgit" "\$@"
EOF
chmod +x "$fakebin/git"
out="$(PATH="$fakebin:$PATH" deploy)" && fail "a folder git refuses must fail the deploy"
assert_contains "$out" "dubious ownership" "the git error is shown"
assert_contains "$out" "owned by another user" "ownership is named as the cause"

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

# fork_layout_refuses_ref: origin has a new commit, so a deploy that ran
# anyway would move the checkout.
before="$(git -C "$fork" rev-parse HEAD)"
printf 'three\n' > "$fork_work/three.txt"
g -C "$fork_work" add -A
g -C "$fork_work" commit -m three
g -C "$fork_work" push "$fork_origin" main
out="$("$fork/bin/quarantine" deploy --ref "$(git -C "$fork_work" rev-parse HEAD)" 2>&1)" && fail "fork deploy --ref must fail"
assert_contains "$out" "--ref is only supported in the pinned layout" "fork deploy --ref says why"
assert_eq "$before" "$(git -C "$fork" rev-parse HEAD)" "fork deploy --ref does not move the checkout"
case "$out" in *"fetching latest 'main'"*) fail "fork deploy --ref must not run upgrade" ;; esac

# fork_layout_help
out="$("$fork/bin/quarantine" deploy --help 2>&1)" || fail "fork deploy --help must exit 0: $out"
assert_contains "$out" "Usage: quarantine deploy" "fork deploy --help shows usage"
assert_eq "$before" "$(git -C "$fork" rev-parse HEAD)" "fork deploy --help does not move the checkout"

# upgrade_from_org_copy_still_works: a migrated server (org:) whose old
# deploy.yml still runs the org's own copy of the CLI (through the
# /opt/quarantine/repo -> org link) keeps upgrading until deploy.yml is
# switched. Only a CLI outside the org (a core release) is refused.
printf 'org: %s\nenv: nope\ndomain: example.test\n' "$fork" > "$QUARANTINE_CONFIG_FILE"
out="$("$fork/bin/quarantine" upgrade 2>&1)" && fail "upgrade from the org's copy should stop at start here"
assert_contains "$out" "fetching latest 'main'" "upgrade from the org's own copy still runs"
printf 'repo: %s\nenv: nope\ndomain: example.test\n' "$fork" > "$QUARANTINE_CONFIG_FILE"

# first_save: a new server whose own files came to git through the panel. The
# same files are here, and git doesn't know them yet.
first_save_server() {
  new_server
  printf 'creation_rules: []\n' > "$laptop/.sops.yaml"; pin 1.0.0 "$c100"
  g -C "$QUARANTINE_ROOT/org" pull
  org="$QUARANTINE_ROOT/org"
  printf 'creation_rules:\n  - path_regex: environments/dev/.*\n    age: age1dev\n' > "$org/.sops.yaml"
  mkdir -p "$org/environments/dev"
  echo 'apps: []' > "$org/environments/dev/manifest.yaml"; echo A=1 > "$org/environments/dev/settings.env"; echo 'x: 1' > "$org/environments/dev/secrets.sops.yaml"
  echo generated > "$org/environments/dev/.env"
  cp -R "$org/environments" "$laptop/"; rm "$laptop/environments/dev/.env"; cp "$org/.sops.yaml" "$laptop/"
}
save_it() { g -C "$laptop" add -A; g -C "$laptop" commit -m "Save the files of dev"; g -C "$laptop" push origin main; saved="$(git -C "$laptop" rev-parse HEAD)"; }

first_save_server; save_it
out="$(deploy)" || fail "deploy of the first save: $out"
assert_eq "$saved" "$(org_head)" "the org is at the first save"
assert_eq "?? environments/dev/.env" "$(git -C "$org" status --porcelain)" "nothing else is left over"
pin 1.1.0 "$c110"; out="$(deploy)" || fail "the next deploy: $out"
assert_eq 1.1.0 "$(current)" "works like any other"

# first_save, another server's rule came in since: still fine.
first_save_server
printf '  - path_regex: environments/prod/.*\n    age: age1prod\n' >> "$laptop/.sops.yaml"; save_it
out="$(deploy)" || fail "a rule of another server: $out"
assert_contains "$(cat "$org/.sops.yaml")" age1prod "takes the file from git"

# first_save, a file differs: nothing is changed.
first_save_server; echo B=2 >> "$laptop/environments/dev/settings.env"; save_it
old="$(org_head)"
out="$(deploy)" && fail "a file that differs must stop the deploy"
assert_contains "$out" "settings.env" "says which file"
assert_eq "$old A=1" "$(org_head) $(cat "$org/environments/dev/settings.env")" "nothing was changed"
assert_eq "" "$(git -C "$org" diff --cached --name-only)" "not even the index"
first_save_server; sed -i.bak 's/age1dev/age1evil/' "$laptop/.sops.yaml"; rm "$laptop/.sops.yaml.bak"; save_it
out="$(deploy)" && fail "another key for this server must stop the deploy"
assert_contains "$out" ".sops.yaml" "says so"

# first_save, then the start fails: the files must not disappear with git's.
first_save_server; save_it
touch "$STUB_FAIL_DIR/1.0.0-start"
out="$(deploy)" && fail "the start must fail the deploy"
assert_eq "$saved" "$(org_head)" "stays at the first save, which is what was here"
assert_eq "apps: []" "$(cat "$org/environments/dev/manifest.yaml" 2>/dev/null)" "the server's files are still there"

# first_save, and someone changed another file by hand: as for any deploy.
first_save_server; echo more >> "$laptop/quarantine.yaml"; save_it; echo mine >> "$org/quarantine.yaml"
before="$(git -C "$org" status --porcelain; cat "$org/.sops.yaml")"
out="$(deploy)" && fail "a file changed by hand must stop the deploy"
assert_contains "$out" "cannot fast-forward" "says so"
assert_eq "$before" "$(git -C "$org" status --porcelain; cat "$org/.sops.yaml")" "and all is as before"
