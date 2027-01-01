#!/usr/bin/env bash
# `quarantine migrate-to-pinned`: moves a server from the fork layout (core
# and org in one checkout at <root>/repo, `repo:` in the server config) to
# the pinned layout (org at <root>/org, core releases under <root>/core/).
#
# Both the fork checkout and the core release hold this worktree's real CLI
# (as bin/quarantine.real) behind a small bin/quarantine wrapper. The
# wrapper runs everything through the real CLI, except `check` and `start`:
# those only write "<label> <command>" to $STUB_LOG. The label says which
# copy ran: "fork" (the old checkout) or "1.8.0" (the fetched core).
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@" >/dev/null 2>&1; }

export STUB_LOG="$base/stub.log" STUB_FAIL_DIR="$base/fail"
mkdir -p "$STUB_FAIL_DIR"
# Never look like the runner container, unless a test says so.
export QUARANTINE_IN_CONTAINER=0

# A fake docker (and hostname) first on PATH, so no test calls the real
# one. It logs each call to $DOCKER_LOG. `inspect` prints an image ID;
# `run` fails with a message when $FAKE_DOCKER_RUN_FAIL is set.
fakes="$base/fakes"
mkdir -p "$fakes"
export DOCKER_LOG="$base/docker.log"
cat > "$fakes/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$DOCKER_LOG"
case "$1" in
  inspect) echo "sha256:feedface" ;;
  run)
    if [[ -n "${FAKE_DOCKER_RUN_FAIL:-}" ]]; then
      echo "docker: Error response from daemon: no such image" >&2
      exit 125
    fi ;;
esac
exit 0
EOF
printf '#!/usr/bin/env bash\necho runner-abc\n' > "$fakes/hostname"
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"

# put_cli <dir> <label>: this worktree's CLI and libs, behind the wrapper.
put_cli() {
  mkdir -p "$1/bin"
  cp "$root/bin/quarantine" "$1/bin/quarantine.real"
  cp -R "$root/lib" "$1/lib"
  cp "$root/catalog.yaml" "$1/catalog.yaml"
  cat > "$1/bin/quarantine" <<EOF
#!/usr/bin/env bash
src="\$0"
while [[ -h "\$src" ]]; do
  d="\$(cd -P "\$(dirname "\$src")" && pwd)"
  src="\$(readlink "\$src")"
  [[ "\$src" != /* ]] && src="\$d/\$src"
done
here="\$(cd -P "\$(dirname "\$src")" && pwd)"
case "\${1:-}" in
  check|start)
    echo "$2 \$1" >> "\$STUB_LOG"
    [[ -e "\$STUB_FAIL_DIR/$2-\$1" ]] && exit 1
    exit 0 ;;
esac
exec "\$here/quarantine.real" "\$@"
EOF
  chmod +x "$1/bin/quarantine" "$1/bin/quarantine.real"
}

# --- the core source: tag v1.8.0 ---------------------------------------------
core_work="$base/core-work"
g init "$core_work"
put_cli "$core_work" 1.8.0
echo 1.8.0 > "$core_work/VERSION"
g -C "$core_work" add -A
g -C "$core_work" commit -m "core 1.8.0"
g -C "$core_work" tag -a v1.8.0 -m v1.8.0
g clone --bare "$core_work" "$base/core.git"
source_url="file://$base/core.git"
c180="$(git -C "$core_work" rev-parse 'v1.8.0^{commit}')"

# --- a fork server -----------------------------------------------------------
# new_server [nopin]: a new root with the fork checkout at <root>/repo
# (cloned from its own bare origin), keys/ and tenants/ next to it, the
# server config with repo:, and the CLI linked at $QUARANTINE_BIN_LINK.
n=0
new_server() {
  n=$((n + 1))
  export QUARANTINE_ROOT="$base/srv$n"
  export QUARANTINE_CONFIG_FILE="$QUARANTINE_ROOT/quarantine.yaml"
  export QUARANTINE_BIN_LINK="$base/bin$n/quarantine"
  laptop="$base/laptop$n"
  g init "$laptop"
  put_cli "$laptop" fork
  mkdir -p "$laptop/environments/dev"
  printf 'apps: []\n' > "$laptop/environments/dev/manifest.yaml"
  printf '.quarantine-locks/\nenvironments/*/.env\n' > "$laptop/.gitignore"
  [[ "${1:-}" == nopin ]] || pin_file "$laptop"
  g -C "$laptop" add -A
  g -C "$laptop" commit -m "fork"
  g clone --bare "$laptop" "$base/org$n.git"
  g -C "$laptop" remote add origin "$base/org$n.git"
  g -C "$laptop" fetch origin
  g -C "$laptop" branch -u origin/main
  mkdir -p "$QUARANTINE_ROOT/keys" "$QUARANTINE_ROOT/tenants/acme" "$(dirname "$QUARANTINE_BIN_LINK")"
  g clone "$base/org$n.git" "$QUARANTINE_ROOT/repo"
  # A file the server wrote and git ignores: it must move with the checkout.
  echo 'GENERATED=1' > "$QUARANTINE_ROOT/repo/environments/dev/.env"
  echo 'AGE-SECRET-KEY-TEST' > "$QUARANTINE_ROOT/keys/age-dev.txt"
  chmod 600 "$QUARANTINE_ROOT/keys/age-dev.txt"
  echo 'tenant: acme' > "$QUARANTINE_ROOT/tenants/acme/tenant.yaml"
  printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' \
    "$QUARANTINE_ROOT/repo" > "$QUARANTINE_CONFIG_FILE"
  ln -s "$QUARANTINE_ROOT/repo/bin/quarantine" "$QUARANTINE_BIN_LINK"
  : > "$STUB_LOG"
}
pin_file() {
  printf 'schema: 1\ncore:\n  version: 1.8.0\n  commit: %s\n  source: %s\n' "$c180" "$source_url" > "$1/quarantine.yaml"
}
migrate() { "$QUARANTINE_BIN_LINK" migrate-to-pinned "$@" 2>&1; }
cfg() { yq ".$1 // \"\"" "$QUARANTINE_CONFIG_FILE"; }
# snapshot: names, modes, sizes and contents of keys/ and tenants/.
snapshot() {
  (cd "$QUARANTINE_ROOT" && find keys tenants -print0 | sort -z | xargs -0 ls -ldn \
    | awk '{print $1, $3, $5, $NF}'
   find keys tenants -type f -print0 | sort -z | xargs -0 cat)
}

# migrates_fork_to_pinned
new_server
before="$(snapshot)"
out="$(migrate)" || fail "migrate-to-pinned fails: $out"
[[ -d "$QUARANTINE_ROOT/org/.git" && ! -L "$QUARANTINE_ROOT/org" ]] || fail "the checkout is now at <root>/org"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "the server config names the org with org:"
assert_eq "" "$(cfg repo)" "the server config has no repo: any more"
assert_eq dev "$(cfg env)" "the rest of the server config stays"
assert_eq 1.8.0 "$(readlink "$QUARANTINE_ROOT/core/current")" "core/current points at the pinned release"
assert_eq "$c180" "$(git -C "$QUARANTINE_ROOT/core/1.8.0" rev-parse HEAD)" "core/1.8.0 is the pinned commit"
assert_eq "$QUARANTINE_ROOT/core/current/bin/quarantine" "$(readlink "$QUARANTINE_BIN_LINK")" "the command points at core/current"
assert_eq $'1.8.0 check\n1.8.0 start' "$(cat "$STUB_LOG")" "the pinned core checks and starts; the fork copy starts nothing"
assert_eq 'GENERATED=1' "$(cat "$QUARANTINE_ROOT/org/environments/dev/.env")" "ignored files move with the checkout"
assert_contains "$out" "migrated" "says it is done"
assert_contains "$out" "container watchdog timer" "reminds to relink the watchdog units"
assert_contains "$out" "remove /etc/systemd/system/timers.target.wants/quarantine-container-watchdog.timer" "says to remove an old enable link first (enable does not replace it)"

# keys_and_tenants_untouched
assert_eq "$before" "$(snapshot)" "keys/ and tenants/ are the same after the move"

# keeps_repo_link
[[ -L "$QUARANTINE_ROOT/repo" ]] || fail "<root>/repo is a link"
assert_eq org "$(readlink "$QUARANTINE_ROOT/repo")" "<root>/repo points at org (relative, so it works inside the runner's mount too)"
assert_eq "$(git -C "$QUARANTINE_ROOT/org" rev-parse HEAD)" "$(git -C "$QUARANTINE_ROOT/repo" rev-parse HEAD)" "git works through the old path"

# second_run_is_deploy_only
: > "$STUB_LOG"
# Names, kinds and where links point. No times: a deploy touches core/, and
# the minute may change in between.
listing() { (cd "$QUARANTINE_ROOT" && for f in * .[!.]*; do [[ -e "$f" || -L "$f" ]] && stat_kind "$f"; done); }
stat_kind() { if [[ -L "$1" ]]; then echo "$1 -> $(readlink "$1")"; elif [[ -d "$1" ]]; then echo "$1/"; else echo "$1"; fi; }
listing="$(listing)"
conf="$(cat "$QUARANTINE_CONFIG_FILE")"
out="$(migrate)" || fail "a second run fails: $out"
assert_contains "$out" "already" "a second run says the server is already migrated"
assert_eq $'1.8.0 check\n1.8.0 start' "$(cat "$STUB_LOG")" "a second run only deploys"
assert_eq "$listing" "$(listing)" "a second run moves nothing"
assert_eq "$conf" "$(cat "$QUARANTINE_CONFIG_FILE")" "a second run leaves the server config alone"
assert_eq "$before" "$(snapshot)" "keys/ and tenants/ are still the same"

# refuses_without_pin: nothing changes.
new_server nopin
conf="$(cat "$QUARANTINE_CONFIG_FILE")"
out="$(migrate)" && fail "migrate-to-pinned must refuse a checkout with no core pin"
assert_contains "$out" "quarantine.yaml" "the refusal names the missing pin file"
[[ -d "$QUARANTINE_ROOT/repo" && ! -L "$QUARANTINE_ROOT/repo" ]] || fail "refusal leaves <root>/repo in place"
[[ ! -e "$QUARANTINE_ROOT/org" ]] || fail "refusal makes no <root>/org"
[[ ! -e "$QUARANTINE_ROOT/core" ]] || fail "refusal fetches nothing"
assert_eq "$conf" "$(cat "$QUARANTINE_CONFIG_FILE")" "refusal leaves the server config alone"
assert_eq "$QUARANTINE_ROOT/repo/bin/quarantine" "$(readlink "$QUARANTINE_BIN_LINK")" "refusal leaves the command alone"
assert_eq "" "$(cat "$STUB_LOG")" "refusal starts nothing"

# refuses_off_main: fails before anything moves.
new_server
g -C "$QUARANTINE_ROOT/repo" checkout -b other
out="$(migrate)" && fail "migrate-to-pinned must refuse a checkout off main"
assert_contains "$out" "main" "the refusal says the checkout must be on main"
[[ ! -e "$QUARANTINE_ROOT/org" ]] || fail "off main: nothing moves"

# ref_reads_pin_from_that_commit: the checkout has no pin yet; the pin
# comes with the commit being deployed (as when the org's pull request that
# adds it is merged). The checkout is only moved forward by the deploy.
new_server nopin
pin_file "$laptop"
g -C "$laptop" add -A
g -C "$laptop" commit -m "pin core 1.8.0"
g -C "$laptop" push origin main
sha="$(git -C "$laptop" rev-parse HEAD)"
out="$(migrate --ref "$sha")" || fail "migrate-to-pinned --ref fails: $out"
assert_eq "$sha" "$(git -C "$QUARANTINE_ROOT/org" rev-parse HEAD)" "the org ends at --ref"
assert_eq 1.8.0 "$(readlink "$QUARANTINE_ROOT/core/current")" "--ref: core/current is the pinned release"
assert_eq $'1.8.0 check\n1.8.0 start' "$(cat "$STUB_LOG")" "--ref: the pinned core checks and starts"

# resumes_after_crash_after_move: the move happened, then the run died.
# Running it again (through the old command, which now goes through the
# repo -> org link) finishes the job.
new_server
mv "$QUARANTINE_ROOT/repo" "$QUARANTINE_ROOT/org"
ln -s org "$QUARANTINE_ROOT/repo"
out="$(migrate)" || fail "a re-run after a crash fails: $out"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "a re-run writes org:"
assert_eq "$QUARANTINE_ROOT/core/current/bin/quarantine" "$(readlink "$QUARANTINE_BIN_LINK")" "a re-run relinks the command"
assert_eq $'1.8.0 check\n1.8.0 start' "$(cat "$STUB_LOG")" "a re-run deploys"

# resumes_when_repo_link_missing: died between the move and the link.
new_server
mv "$QUARANTINE_ROOT/repo" "$QUARANTINE_ROOT/org"
out="$("$QUARANTINE_ROOT/org/bin/quarantine" migrate-to-pinned 2>&1)" || fail "a re-run with no repo link fails: $out"
assert_eq org "$(readlink "$QUARANTINE_ROOT/repo")" "a re-run adds the repo link"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "a re-run with no repo link writes org:"

# in_container_relinks_through_docker: inside the runner container,
# /usr/local/bin is the container's, not the server's. The link is made by
# a throwaway container (this one's image) with the server's folder mounted.
new_server
: > "$DOCKER_LOG"
out="$(QUARANTINE_IN_CONTAINER=1 migrate)" || fail "migrate-to-pinned in a container fails: $out"
assert_eq "$QUARANTINE_ROOT/repo/bin/quarantine" "$(readlink "$QUARANTINE_BIN_LINK")" "in a container the container's own link is not touched"
assert_contains "$(cat "$DOCKER_LOG")" "inspect --format {{.Image}} runner-abc" "it looks up this container's image ID"
assert_contains "$(cat "$DOCKER_LOG")" "run --rm --pull never --network none --user 0 --entrypoint ln -v $(dirname "$QUARANTINE_BIN_LINK"):/host-bin sha256:feedface -sfn $QUARANTINE_ROOT/core/current/bin/quarantine /host-bin/quarantine" "it relinks through docker run"
assert_contains "$out" "on the server ->" "it says the server's link was fixed"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "in a container the rest still happens"

# in_container_docker_fails: the output carries docker's error and the
# command to run on the server.
new_server
out="$(QUARANTINE_IN_CONTAINER=1 FAKE_DOCKER_RUN_FAIL=1 migrate)" || fail "migrate-to-pinned with a failing docker fails: $out"
assert_contains "$out" "no such image" "the warning carries docker's error"
assert_contains "$out" "ln -sfn $QUARANTINE_ROOT/core/current/bin/quarantine" "the warning gives the command to run on the server"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "a failed relink does not stop the migration"

# refuses_compose_yaml: start refuses a separate core and org while an
# environment has its own compose.yaml. Refuse before anything moves when
# the file is untracked on disk, or still there in the commit deploy would
# merge.
# nothing_changed <case>: no org/, repo/ still a folder, nothing fetched.
nothing_changed() {
  [[ ! -e "$QUARANTINE_ROOT/org" ]] || fail "$1: no org/ is made"
  [[ -d "$QUARANTINE_ROOT/repo" && ! -L "$QUARANTINE_ROOT/repo" ]] || fail "$1: repo/ is still a folder"
  [[ -z "$(ls -A "$QUARANTINE_ROOT/core" 2>/dev/null)" ]] || fail "$1: nothing is fetched"
}
# compose_in_org: commit compose.yaml on the laptop and push it.
compose_in_org() {
  echo 'include: []' > "$laptop/environments/dev/compose.yaml"
  g -C "$laptop" add -A
  g -C "$laptop" commit -m "add compose.yaml"
  g -C "$laptop" push origin main
}
new_server
echo 'include: []' > "$QUARANTINE_ROOT/repo/environments/dev/compose.yaml"
out="$(migrate)" && fail "migrate-to-pinned must refuse an untracked compose.yaml on disk"
assert_contains "$out" "environments/dev/compose.yaml" "the refusal names the file"
assert_contains "$out" "not in git" "the refusal says the file is untracked"
assert_contains "$out" "Remove it" "the refusal says to remove it"
nothing_changed "untracked compose.yaml"
new_server
compose_in_org
out="$(migrate)" && fail "migrate-to-pinned must refuse a compose.yaml in origin/main"
assert_contains "$out" "environments/dev/compose.yaml exists at origin/main" "the refusal names the file in origin/main"
nothing_changed "compose.yaml in origin/main"
sha="$(git -C "$laptop" rev-parse HEAD)"
out="$(migrate --ref "$sha")" && fail "migrate-to-pinned must refuse a compose.yaml at --ref"
assert_contains "$out" "exists at $sha" "the refusal names --ref"
nothing_changed "compose.yaml at --ref"

# migrates_when_deploy_removes_compose_yaml: the checkout still has it
# (tracked), but origin/main deleted it, so deploy's fast-forward removes it.
new_server
compose_in_org
g -C "$QUARANTINE_ROOT/repo" pull --ff-only
g -C "$laptop" rm -q environments/dev/compose.yaml
g -C "$laptop" commit -m "drop compose.yaml"
g -C "$laptop" push origin main
out="$(migrate)" || fail "migrate-to-pinned must go on when origin/main removed compose.yaml: $out"
[[ ! -e "$QUARANTINE_ROOT/org/environments/dev/compose.yaml" ]] || fail "deploy removed compose.yaml"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "migrated although the checkout had compose.yaml"

# failed_start_can_be_run_again: the move is done, start failed. The
# command still works (core/current is set) and a re-run deploys again.
new_server
touch "$STUB_FAIL_DIR/1.8.0-start"
out="$(migrate)" && fail "a failed start must fail migrate-to-pinned"
assert_contains "$out" "migrate-to-pinned" "a failed start says to run migrate-to-pinned again"
assert_eq "$QUARANTINE_ROOT/org" "$(cfg org)" "after a failed start the config says org:"
[[ -x "$QUARANTINE_BIN_LINK" ]] || fail "after a failed start the command still works"
rm -f "$STUB_FAIL_DIR/1.8.0-start"
: > "$STUB_LOG"
out="$(migrate)" || fail "a re-run after a failed start fails: $out"
assert_eq $'1.8.0 check\n1.8.0 start' "$(cat "$STUB_LOG")" "a re-run after a failed start deploys"

# refuses_repo_elsewhere: repo: names another folder than <root>/repo.
new_server
printf 'repo: %s\nenv: dev\ndomain: example.test\n' "$base/elsewhere" > "$QUARANTINE_CONFIG_FILE"
mkdir -p "$base/elsewhere"
out="$(migrate)" && fail "migrate-to-pinned must refuse repo: outside <root>/repo"
assert_contains "$out" "$QUARANTINE_ROOT/repo" "the refusal names the expected folder"
[[ ! -e "$QUARANTINE_ROOT/org" ]] || fail "repo: elsewhere: nothing moves"
