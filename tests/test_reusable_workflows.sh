#!/usr/bin/env bash
# The reusable workflows an organization calls from its own repos
# (`uses: <core repo>/.github/workflows/<file>@<tag>`). Each one may only
# be called (on: workflow_call), runs the `quarantine` CLI on the server,
# and never moves the org checkout with git: only `quarantine deploy` does.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
wf="$root/.github/workflows"

for name in deploy-platform deploy-app pr-sandbox-up pr-sandbox-down change-component save-secrets; do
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
# The ones the core ships are reusable. An org may add its own; the loop
# above checks those too, but they are not counted.
for name in deploy-platform deploy-app pr-sandbox-up pr-sandbox-down change-component save-secrets; do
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

# package_token: opt-in, the token reaches a build only as a build secret.
# Runs each workflow's own build script with a stand-in for docker.
tmp="$HARNESS_TMP/build"
mkdir -p "$tmp/bin"
printf '#!/usr/bin/env bash\necho "docker $*"\n' > "$tmp/bin/docker"
chmod +x "$tmp/bin/docker"
build_script() { # <workflow>
  yq '.jobs[].steps[] | select(.name == "Build and push images") | .run' "$wf/$1.yml"
}
run_build() { # <workflow> <token>; prints the job log, leaves bake.json
  # The script uses ${OWNER,,}, which macOS's bash 3 lacks: give a prefix.
  build_script "$1" > "$tmp/build.sh"
  env PATH="$tmp/bin:$PATH" RUNNER_TEMP="$tmp" APP=shop PREFIX=ghcr.io/acme OWNER=acme \
    IMAGES='[{"name":"api","context":"api"},{"name":"web","context":"web"}]' \
    TAGS=dev BUILD_SHA=abc PACKAGE_TOKEN="$2" bash "$tmp/build.sh" 2>&1
}
for name in deploy-app pr-sandbox-up; do
  f="$wf/$name.yml"
  assert_eq "false" "$(yq '.on.workflow_call.inputs.package_token.default' "$f")" "$name: package_token is off by default"
  assert_eq '${{ inputs.package_token && secrets.GITHUB_TOKEN || '"''"' }}' \
    "$(yq '.jobs[].steps[] | select(.name == "Build and push images") | .env.PACKAGE_TOKEN' "$f")" \
    "$name: the build step gets the token only when asked"

  log="$(run_build "$name" "")" || fail "$name: the build script runs without a token"
  assert_eq "null null" "$(jq -r '[.target.api.secret, .target.web.secret] | map(tostring) | join(" ")' "$tmp/bake.json")" \
    "$name: no build secret by default"

  log="$(run_build "$name" "s3cret-token")" || fail "$name: the build script runs with a token"
  for t in api web; do
    assert_eq "id=github_token,env=PACKAGE_TOKEN" "$(jq -r ".target.$t.secret // [] | join(\" \")" "$tmp/bake.json")" \
      "$name: image $t gets the build secret github_token"
  done
  if grep -q 's3cret-token' "$tmp/bake.json" || [[ "$log" == *s3cret-token* ]]; then
    fail "$name puts the token in the bake file or the job's log"
  fi
done

# change-component and save-secrets hold a token that can write to the
# repository. Only GitHub's own machines may get it: a server can register
# runners under any name.
for f in "$wf"/change-component.yml "$wf"/save-secrets.yml "$wf"/deploy-platform.yml; do
  name="$(basename "$f")"
  assert_eq "" "$(yq '.jobs[] | select(.runs-on != null and .runs-on != "ubuntu-latest" and .permissions.contents == "write") | key' "$f")" "$name: no server job may write to the repository"
  assert_eq "" "$(yq '.jobs[].steps[].run // "" | select(test("\\$\\{\\{ *(inputs|github|needs)"))' "$f")" "$name: values reach a script through env, never pasted into it"
  [[ "$(yq '.permissions // {} | .contents' "$f")" =~ ^(read|null)$ ]] || fail "$name: may write by default"
done
change="$wf/change-component.yml"
assert_contains "$(yq '.jobs.allow.steps[0].run' "$change")" "scripts/install-deps.sh" "a new runner container has no tools yet"
assert_eq "ubuntu-latest" "$(yq '.jobs.write.runs-on' "$change")" "the manifest is changed on GitHub's machine"
assert_eq "ubuntu-latest" "$(yq '.jobs.save.runs-on' "$wf/save-secrets.yml")" "secrets are saved on GitHub's machine"
assert_eq "allow" "$(yq '.jobs.write.needs' "$change")" "nothing is written before the server allows it"
assert_eq "write deploy" "$(yq '[.jobs.deploy.needs, .jobs.save.needs] | join(" ")' "$change")" "then deploy, then save"
assert_eq '${{ needs.write.outputs.commit }}' "$(yq '.jobs.deploy.with.ref' "$change")" "deploys the commit it made"
# The panel shows the jobs as steps by these names.
assert_eq "allow write deploy save" "$(yq '[.jobs[].name] | join(" ")' "$change")" "the names of the steps"
