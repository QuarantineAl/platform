#!/usr/bin/env bash
# The reusable workflows an organization calls from its own repos
# (`uses: <core repo>/.github/workflows/<file>@<tag>`). Each one may only
# be called (on: workflow_call), runs the `quarantine` CLI on the server,
# and never moves the org checkout with git: only `quarantine deploy` does.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
wf="$root/.github/workflows"

for name in deploy-platform deploy-app pr-sandbox-up pr-sandbox-down; do
  [[ -f "$wf/$name.yml" ]] || fail "the core ships .github/workflows/$name.yml"
done

shopt -s nullglob
for f in "$wf"/*.yml "$wf"/*.yaml; do
  name="$(basename "$f")"
  triggers="$(yq '.on | keys | join(" ")' "$f" 2>/dev/null)" || { fail "$name is not valid YAML"; continue; }
  [[ " $triggers " == *" workflow_call "* ]] || continue
  assert_eq "workflow_call" "$triggers" "$name is reusable, so workflow_call is its only trigger"

  # No git command that changes a checkout. Comment lines do not count.
  hits="$(grep -vE '^[[:space:]]*#' "$f" | grep -nE 'git[[:space:]]+(-C[[:space:]]+[^[:space:]]+[[:space:]]+)?(pull|merge|fetch|reset|checkout|switch|rebase|stash|commit|push)\b' || true)"
  assert_eq "" "$hits" "$name runs no git command that moves a checkout"

  # Generic: no organization of ours in a core file.
  if grep -qi 'quarantineal' "$f"; then
    fail "$name names a specific organization"
  fi

  # Every job on a server runs the CLI, not docker compose by hand.
  if grep -vE '^[[:space:]]*#' "$f" | grep -q 'docker compose'; then
    fail "$name calls docker compose directly; use the quarantine CLI"
  fi
done
# The four the core ships are reusable. An org may add its own; the loop
# above checks those too, but they are not counted.
for name in deploy-platform deploy-app pr-sandbox-up pr-sandbox-down; do
  [[ -f "$wf/$name.yml" ]] || continue
  assert_eq workflow_call "$(yq '.on | keys | join(" ")' "$wf/$name.yml" 2>/dev/null)" "$name.yml is reusable (on: workflow_call only)"
done

# deploy-platform must not recreate the runner that runs it.
assert_eq '"true"' "$(yq '.jobs.deploy.env.QUARANTINE_SKIP_RUNNER | to_json' "$wf/deploy-platform.yml")" \
  "deploy-platform sets QUARANTINE_SKIP_RUNNER"
grep -qE '"\$Q" deploy' "$wf/deploy-platform.yml" || fail "deploy-platform runs quarantine deploy"
grep -qE '"\$Q" app deploy' "$wf/deploy-app.yml" || fail "deploy-app runs quarantine app deploy"
grep -qE '"\$Q" sandbox up' "$wf/pr-sandbox-up.yml" || fail "pr-sandbox-up runs quarantine sandbox up"
grep -qE '"\$Q" sandbox down' "$wf/pr-sandbox-down.yml" || fail "pr-sandbox-down runs quarantine sandbox down"

# The ready comment's rebuild text is an input, passed through the
# environment (never pasted into the script), with today's text as default.
up="$wf/pr-sandbox-up.yml"
assert_eq "Rebuilt on every push while the PR is ready for review, with its own empty data." \
  "$(yq '.on.workflow_call.inputs.rebuild_hint.default' "$up")" "rebuild_hint keeps today's text as its default"
assert_eq "false" "$(yq '.on.workflow_call.inputs.rebuild_hint.required' "$up")" "rebuild_hint is optional"
assert_eq '${{ inputs.rebuild_hint }}' \
  "$(yq '.jobs.up.steps[] | select(.name == "Comment the preview result on the pull request") | .env.REBUILD_HINT' "$up")" \
  "the comment step gets rebuild_hint through its environment"
assert_eq 1 "$(grep -c 'inputs\.rebuild_hint' "$up")" "rebuild_hint is read in that one place only, never in a script"
assert_contains "$(cat "$up")" '`<sub>${hint} Removed when the PR closes.' "the ready comment starts its small print with the hint"
