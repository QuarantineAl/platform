#!/usr/bin/env bash
# The container watchdog (infra/ci/github-runner/watchdog.sh and its systemd
# unit) in both layouts: one checkout at /opt/quarantine/repo (repo: in the
# server config), or the org at /opt/quarantine/org with core releases under
# /opt/quarantine/core (org:).
#
# watchdog.sh reads lib/ from the core it lives in, and the org from the
# server config. docker is a fake that logs its calls and reports no
# services, so the watchdog has nothing to start.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"

fakes="$base/fakes"
mkdir -p "$fakes"
export DOCKER_LOG="$base/docker.log"
printf '#!/usr/bin/env bash\necho "$*" >> "$DOCKER_LOG"\n' > "$fakes/docker"
chmod +x "$fakes/docker"
export PATH="$fakes:$PATH"

# A core with only lib/ and the watchdog, and an org with no lib/.
core="$base/core/1.8.0"
mkdir -p "$core/infra/ci/github-runner"
cp -R "$root/lib" "$core/lib"
cp "$root/infra/ci/github-runner/watchdog.sh" "$core/infra/ci/github-runner/"
org="$base/org"
mkdir -p "$org/environments/dev"
printf 'apps: []\n' > "$org/environments/dev/manifest.yaml"
printf 'services: {}\n' > "$org/environments/dev/compose.generated.yaml"
: > "$org/environments/dev/.env"

unset QUARANTINE_REPO
export QUARANTINE_CONFIG_FILE="$base/quarantine.yaml"

# reads_org_from_config: org: names the org; lib/ comes from the core.
printf 'org: %s\nenv: dev\ndomain: example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"
: > "$DOCKER_LOG"
out="$(bash "$core/infra/ci/github-runner/watchdog.sh" 2>&1)" || fail "watchdog with org: fails: $out"
[[ -d "$org/.quarantine-locks" ]] || fail "the watchdog takes the lock in the org from org:"
assert_contains "$(cat "$DOCKER_LOG")" "-f $org/environments/dev/compose.generated.yaml" "the watchdog uses the org's compose file"

# reads_repo_from_config: repo: still works.
rm -rf "$org/.quarantine-locks"
printf 'repo: %s\nenv: dev\ndomain: example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"
out="$(bash "$core/infra/ci/github-runner/watchdog.sh" 2>&1)" || fail "watchdog with repo: fails: $out"
[[ -d "$org/.quarantine-locks" ]] || fail "the watchdog takes the lock in the org from repo:"

# unit_finds_the_watchdog: the unit's ExecStart runs core/current's copy in
# the pinned layout and repo/'s in the fork layout. Run with /opt/quarantine
# swapped for a test folder, and systemd's $$ turned back into $.
unit="$root/infra/ci/github-runner/quarantine-container-watchdog.service"
cmd="$(sed -n 's/^ExecStart=//p' "$unit")"
[[ -n "$cmd" ]] || fail "the unit has an ExecStart"
srv="$base/srv"
cmd="${cmd//\$\$/\$}"
cmd="${cmd//\/opt\/quarantine/$srv}"
put() { mkdir -p "$srv/$1/infra/ci/github-runner"; printf '#!/bin/sh\necho %s\n' "$2" > "$srv/$1/infra/ci/github-runner/watchdog.sh"; chmod +x "$srv/$1/infra/ci/github-runner/watchdog.sh"; }
run_unit() { eval "$cmd" 2>&1; }
put repo fork
assert_eq fork "$(run_unit)" "fork layout: the unit runs repo/'s watchdog"
put core/current pinned
assert_eq pinned "$(run_unit)" "pinned layout: the unit runs core/current's watchdog"
rm -rf "$srv"
out="$(run_unit)" && fail "the unit fails when there is no watchdog.sh"
assert_contains "$out" "no watchdog.sh" "the unit says what is missing"

# An app that is turned off is not missing.
cat > "$fakes/docker" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$DOCKER_LOG"
if [[ "$*" == *"config --services"* ]]; then
  for app in shop wiki; do [[ "$*" != *"--profile $app "* ]] || echo "$app"; done
fi
FAKE
printf 'apps:\n  - {name: shop, stopped: true}\n  - {name: wiki}\n' > "$org/environments/dev/manifest.yaml"
: > "$DOCKER_LOG"
out="$(bash "$core/infra/ci/github-runner/watchdog.sh" 2>&1)" || fail "watchdog with a stopped app fails: $out"
assert_contains "$out" "missing container(s) for: wiki " "only the app that is on is brought back"
