#!/usr/bin/env bash
# `quarantine deploy` when nobody sits at the server: secrets that `start`
# generates, and deploys that an app on GitHub starts.
# shellcheck source=tests/deploy_helpers.sh
source "$(dirname "$0")/deploy_helpers.sh"

# --- the secrets a server generates -----------------------------------------
# `start` writes new secrets into the org checkout. Someone, or a workflow,
# commits them later, so the server's copy is ahead of its commit until then.
secrets=environments/dev/secrets.sops.yaml
# commit_secrets <text>: on the laptop, and push.
commit_secrets() {
  mkdir -p "$laptop/environments/dev"
  printf '%s\n' "$1" > "$laptop/$secrets"
  g -C "$laptop" add -A; g -C "$laptop" commit -m "secrets"; g -C "$laptop" push origin main
}
commit_other() {
  echo "$1" > "$laptop/other"; g -C "$laptop" add -A; g -C "$laptop" commit -m "$1"; g -C "$laptop" push origin main
}
on_server() { cat "$QUARANTINE_ROOT/org/$secrets"; }
server_with_secrets() {
  new_server; commit_secrets "a"
  deploy >/dev/null || fail "first deploy fails"
  printf 'a\nb\n' > "$QUARANTINE_ROOT/org/$secrets"
}

# saved_secrets_do_not_block
server_with_secrets
commit_secrets $'a\nb'; commit_other more; commit_secrets $'a\nb\nlater'
out="$(deploy)" || fail "secrets that are in git now must not block a deploy: $out"
assert_eq $'a\nb\nlater' "$(on_server)" "the server has what git has"
assert_eq "" "$(git -C "$QUARANTINE_ROOT/org" status --porcelain)" "and nothing is left to commit"

# unsaved_secrets_stay
server_with_secrets
commit_other more
out="$(deploy)" || fail "secrets nobody touched in git must not block a deploy: $out"
assert_eq $'a\nb' "$(on_server)" "the generated secret is still there"

# different_secrets_stop
server_with_secrets
old="$(org_head)"
commit_secrets $'a\nsomething else'
out="$(deploy)" && fail "secrets that differ from git must stop the deploy"
assert_contains "$out" "$secrets" "it names the file"
assert_contains "$out" "nothing was changed" "it says nothing was changed"
assert_eq "$old" "$(org_head)" "the org stays"
assert_eq $'a\nb' "$(on_server)" "the server's secrets stay"

# secrets_survive_a_failed_check: the running apps use them.
server_with_secrets
old="$(org_head)"
commit_secrets $'a\nb'
touch "$STUB_FAIL_DIR/1.0.0-check"
out="$(deploy)" && fail "a failed check must fail the deploy"
assert_eq "$old" "$(org_head)" "a failed check puts the org back"
assert_eq $'a\nb' "$(on_server)" "but not the secrets"

# secrets_survive_a_failed_start: also the ones that start just made.
server_with_secrets
old="$(org_head)"
commit_secrets $'a\nb'
touch "$STUB_FAIL_DIR/1.0.0-start-once"
echo "$secrets" > "$STUB_FAIL_DIR/1.0.0-start-dirty"
out="$(deploy)" && fail "a failed start must fail the deploy"
assert_eq "$old" "$(org_head)" "a failed start puts the org back"
assert_eq $'a\nb\nlocal' "$(on_server | head -n 3)" "with every secret made so far"

# secrets_survive_a_full_disk: the copy that is set aside stays in one piece,
# and the next deploy finds it.
server_with_secrets
commit_secrets $'a\nb'
org="$QUARANTINE_ROOT/org"
mv "$org/$secrets" "$org/.git/quarantine-secrets"; g -C "$org" checkout -- "$secrets" # killed in between
commit_other more
out="$(deploy)" || fail "a deploy after a killed one: $out"
assert_eq $'a\nb' "$(on_server)" "has the secrets that were set aside"
[[ ! -e "$org/.git/quarantine-secrets" ]] || fail "and leaves no copy"

# --- who may start a deploy on GitHub ----------------------------------------
# as <actor> <deploy options...>
as() { local who="$1"; shift; GITHUB_ACTIONS=true GITHUB_TRIGGERING_ACTOR="$who" "$cli" deploy "$@" 2>&1; }
export QUARANTINE_PANEL_DIR=/nonexistent
new_server
deploy >/dev/null || fail "first deploy fails"
commit_other one
out="$(as 'x[bot]')" && fail "without a panel, an app must not deploy either"
assert_contains "$out" "quarantine panel access manage" "it says how to allow it"
# A bot that merges a pull request pushes to main: that is a merge like any.
out="$(GITHUB_EVENT_NAME=push GITHUB_RUN_ATTEMPT=1 as 'x[bot]')" || fail "a merge by a bot deploys: $out"
commit_other again
out="$(GITHUB_EVENT_NAME=push GITHUB_RUN_ATTEMPT=2 as 'x[bot]')" && fail "an app that repeats an old run is not a merge"
export QUARANTINE_PANEL_DIR="$QUARANTINE_ROOT/panel"
mkdir "$QUARANTINE_PANEL_DIR"
for level in "" view people; do
  if [[ -n "$level" ]]; then echo "$level" > "$QUARANTINE_PANEL_DIR/access"; fi
  old="$(org_head)"; commit_other "two $level"
  out="$(as 'x[bot]')" && fail "an app must not deploy a server at '${level:-no level}'"
  assert_contains "$out" "quarantine panel access manage" "it says how to allow it"
  assert_eq "$old" "$(org_head)" "nothing moved"
done
out="$(as ana)" || fail "a person may always deploy: $out"
echo manage > "$QUARANTINE_PANEL_DIR/access"
commit_other three
out="$(as 'x[bot]' --ref "$(git -C "$laptop" rev-parse HEAD)")" || fail "at manage, an app may deploy what is merged: $out"
g -C "$laptop" checkout -b side
echo side > "$laptop/other"; g -C "$laptop" commit -am side; g -C "$laptop" push origin side
side="$(git -C "$laptop" rev-parse HEAD)"; g -C "$laptop" checkout main
old="$(org_head)"
out="$(as 'x[bot]' --ref "$side")" && fail "an app must not deploy an unmerged commit"
assert_contains "$out" "not on main" "it says why"
assert_eq "$old" "$(org_head)" "nothing moved"
out="$(as ana --ref "$side")" || fail "a person may deploy a branch: $out"

# a_queued_deploy_that_came_too_late
new_server
deploy >/dev/null || fail "first deploy fails"
early="$(git -C "$laptop" rev-parse HEAD)"
commit_other newer
deploy >/dev/null || fail "second deploy fails"
: > "$STUB_LOG"
out="$(as ana --ref "$early")" || fail "on GitHub, a commit that is already deployed is not a failure: $out"
assert_contains "$out" "already deployed" "it says so"
assert_eq "" "$(cat "$STUB_LOG")" "and starts nothing"
out="$(deploy --ref "$early")" && fail "by hand it still fails: someone wanted to go back"
assert_contains "$out" "older than what is deployed" "and says why"
