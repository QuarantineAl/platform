#!/usr/bin/env bash
# `quarantine core update`: the helpers on their own, then the whole
# command against local repos standing in for GitHub.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

(
  set -euo pipefail
  source "$root/lib/common.sh"
  source "$root/lib/coreupdate.sh"

  cu_version_gt 1.10.0 1.9.0 || fail "1.10.0 > 1.9.0 (numbers, not text)"
  cu_version_gt 2.0.0 1.99.99 || fail "2.0.0 > 1.99.99"
  ! cu_version_gt 1.2.0 1.2.0 || fail "1.2.0 is not > 1.2.0"
  ! cu_version_gt 1.2.0 1.3.0 || fail "1.2.0 is not > 1.3.0"

  newest="$(printf '%s\n' v1.2.0 v1.10.0 v1.3.0-rc1 org-1 v1.9.9 v20 | cu_newest_tag)"
  assert_eq "v1.10.0" "$newest" "newest release tag, others ignored"
  assert_eq "" "$(printf 'x\n' | cu_newest_tag)" "no release tags: nothing"

  cl="$HARNESS_TMP/CHANGELOG.md"
  cat > "$cl" <<'EOF'
# Changelog

## 1.3.0

### Changed

- Three.

### Do this by hand

Run three.

## 1.2.0

### Changed

- Two, with no hand steps heading.

## 1.1.0

### Do this by hand

Run one.

More for one.

### Fixed

Not a hand step.

## 1.0.0

### Do this by hand

Too old.
EOF
  notes="$(cu_by_hand_notes "$cl" 1.0.0 1.3.0)"
  expected="== 1.1.0 ==
Run one.

More for one.

== 1.2.0 ==
(no notes)

== 1.3.0 ==
Run three."
  assert_eq "$expected" "$notes" "notes after 1.0.0 up to 1.3.0, oldest first"
  assert_eq "== 1.1.0 ==
Run one.

More for one." "$(cu_by_hand_notes "$cl" 1.0.0 1.1.0)" "stops at the target"

  # Trailing spaces on the headings must not hide the steps.
  printf '## 1.4.0  \n\n### Do this by hand \n\nRun four.\n' > "$cl"
  assert_eq "== 1.4.0 ==
Run four." "$(cu_by_hand_notes "$cl" 1.3.0 1.4.0)" "headings with trailing spaces"
)

# ---------------------------------------------------------------------------
# The whole command
# ---------------------------------------------------------------------------

# Same results whatever the person's own git settings are.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

w="$(mktemp -d "$HARNESS_TMP/cu.XXXXXX")"

# A PATH with only what a laptop surely has: no docker, sops, age, yq, flock.
minbin="$w/minbin"
mkdir -p "$minbin"
for c in bash git sed awk grep sort tail head tr cat mktemp dirname basename readlink rm env; do
  ln -s "$(command -v "$c")" "$minbin/$c"
done
PATH="$minbin" command -v docker >/dev/null && fail "the test PATH must not have docker"

# upstream: the public core, with releases v1.0.0, v1.1.0 and v1.2.0.
# v1.1.0 changes a line of core.txt; v1.2.0 changes the deploy workflow.
up="$w/up-work"
git init -q -b main "$up"
mkdir -p "$up/.github/workflows"
release() { # release <version> <hand step or "">
  local v="$1" hand="$2" entry
  printf '%s\n' "$v" > "$up/VERSION"
  entry="## $v"$'\n\n'"### Changed"$'\n\n'"- Release $v."$'\n'
  [[ -n "$hand" ]] && entry+=$'\n'"### Do this by hand"$'\n\n'"$hand"$'\n'
  { printf '# Changelog\n\n%s\n' "$entry"; sed '1,2d' "$up/CHANGELOG.md" 2>/dev/null || true; } > "$up/CHANGELOG.md.new"
  mv "$up/CHANGELOG.md.new" "$up/CHANGELOG.md"
  git -C "$up" add -A
  git -C "$up" commit -qm "Release $v"
  git -C "$up" tag -a "v$v" -m "v$v"
}
printf 'line a\nline b\n' > "$up/core.txt"
printf '# Copy me.\n\non: push # v1\n' > "$up/.github/workflows/deploy.yml.example"
release 1.0.0 ""
printf 'line a, changed in 1.1.0\nline b\n' > "$up/core.txt"
release 1.1.0 "Hand step for 1.1.0."
printf '# Copy me.\n\non: push # v2\n' > "$up/.github/workflows/deploy.yml.example"
release 1.2.0 "Hand step for 1.2.0."
git -C "$up" tag org-tag   # not a release
git clone -q --bare "$up" "$w/upstream.git"

# origin: the organization's repo, on v1.0.0, with its own files.
seed="$w/seed"
git clone -q "$w/upstream.git" "$seed"
git -C "$seed" switch -q -C main v1.0.0
mkdir -p "$seed/environments/dev"
printf 'apps: []\n' > "$seed/environments/dev/manifest.yaml"
sed '1,/^$/d' "$seed/.github/workflows/deploy.yml.example" > "$seed/.github/workflows/deploy.yml"
git -C "$seed" add -A
git -C "$seed" commit -qm "Our environments"
git init -q --bare -b main "$w/origin.git"
git -C "$seed" push -q "$w/origin.git" main

# org_clone — a fresh clone of the organization's repo, with upstream set.
# Pass an origin from own_origin when the test pushes to it.
org_clone() {
  local d
  d="$(mktemp -d "$w/org.XXXXXX")"
  git clone -q "${1:-$w/origin.git}" "$d"
  git -C "$d" remote add upstream "$w/upstream.git"
  printf '%s\n' "$d"
}
# own_origin — a copy of origin.git for one test to push to.
own_origin() {
  local o
  o="$(mktemp -d "$w/origin.XXXXXX")"
  git clone -q --bare "$w/origin.git" "$o"
  printf '%s\n' "$o"
}
# cu <dir> [args] — run `quarantine core update` in <dir>; output in $out,
# exit status in $rc.
cu() {
  local d="$1"; shift
  rc=0
  out="$(cd "$d" && PATH="$minbin" "$root/bin/quarantine" core update "$@" 2>&1)" || rc=$?
}
# refused <msg> <dir> <head-before> — the command failed and changed nothing.
refused() {
  local msg="$1" d="$2" head="$3"
  [[ "$rc" != 0 ]] || fail "$msg: should fail"
  assert_eq "$head" "$(git -C "$d" rev-parse HEAD)" "$msg: HEAD unchanged"
  assert_eq "" "$(git -C "$d" branch --list 'upgrade/*')" "$msg: no upgrade branch"
}

# No version: the newest release.
d="$(org_clone)"
old="$(git -C "$d" rev-parse HEAD)"
cu "$d"
assert_eq "0" "$rc" "no version: succeeds ($out)"
assert_eq "upgrade/core-v1.2.0" "$(git -C "$d" branch --show-current)" "no version: branch for the newest release"
assert_eq "1.2.0" "$(cat "$d/VERSION")" "no version: VERSION is the release's"
assert_eq "Copy the deploy workflow from v1.2.0" "$(git -C "$d" log -1 --format=%s)" "deploy.yml copied in its own commit"
assert_eq "on: push # v2" "$(cat "$d/.github/workflows/deploy.yml")" "deploy.yml is the example below its header"
assert_eq "$old" "$(git -C "$d" rev-parse HEAD~1^1)" "a merge commit on top of the old main"
assert_eq "$(git -C "$d" rev-parse 'v1.2.0^{commit}')" "$(git -C "$d" rev-parse HEAD~1^2)" "merging the release tag"
assert_contains "$out" "Hand step for 1.1.0." "notes of the skipped release"
assert_contains "$out" "Hand step for 1.2.0." "notes of the target release"
[[ "$out" == *"1.1.0."*"1.2.0."* ]] || fail "notes oldest first"
assert_contains "$out" "git push -u origin HEAD" "says what to do next"

# A version, with or without the v.
for v in v1.1.0 1.1.0; do
  d="$(org_clone)"
  cu "$d" "$v"
  assert_eq "0" "$rc" "$v: succeeds ($out)"
  assert_eq "upgrade/core-v1.1.0" "$(git -C "$d" branch --show-current)" "$v: its branch"
  assert_eq "Merge tag 'v1.1.0' into upgrade/core-v1.1.0" "$(git -C "$d" log -1 --format=%s)" "$v: no deploy.yml commit when the copy changes nothing"
  [[ "$out" != *"1.2.0"* ]] || fail "$v: no notes after the target"
done

# Runs from a subfolder, and untracked files are fine.
d="$(org_clone)"
touch "$d/scratch.txt"
cu "$d/environments/dev"
assert_eq "0" "$rc" "subfolder and an untracked file: succeeds ($out)"

# Refusals.
d="$(org_clone)"; h="$(git -C "$d" rev-parse HEAD)"
cu "$d" v1.0.0; refused "not newer" "$d" "$h"
assert_contains "$out" "not newer" "not newer: says so"
cu "$d" v9.9.9; refused "missing release" "$d" "$h"
assert_contains "$out" "v1.2.0" "missing release: lists the releases there are"
cu "$d" org-tag; refused "not a release tag" "$d" "$h"
echo change >> "$d/core.txt"
cu "$d"; refused "uncommitted change" "$d" "$h"
git -C "$d" checkout -q -- core.txt
git -C "$d" switch -q -c other
cu "$d"; [[ "$rc" != 0 ]] || fail "on another branch: should fail"
assert_contains "$out" "git checkout main" "another branch: says how to fix"
git -C "$d" switch -q main
git -C "$d" branch -q upgrade/core-v1.2.0
cu "$d"; [[ "$rc" != 0 ]] || fail "existing branch: should fail"
assert_contains "$out" "already exists" "existing branch: says so"
git -C "$d" branch -q -D upgrade/core-v1.2.0
git -C "$d" tag v1.2.0 HEAD
cu "$d"; refused "local tag that is not upstream's" "$d" "$h"
assert_contains "$out" "git tag -d v1.2.0" "local tag: says how to fix"
git -C "$d" tag -d -q v1.2.0 2>/dev/null || git -C "$d" tag -d v1.2.0 >/dev/null
git -C "$d" remote remove upstream
cu "$d"; refused "no upstream remote" "$d" "$h"
assert_contains "$out" "git remote add upstream" "no upstream: prints the line to add it"
git -C "$d" remote add upstream "$w/upstream.git"

# main behind origin (someone merged since the last pull).
own="$(own_origin)"
d="$(org_clone "$own")"; h="$(git -C "$d" rev-parse HEAD)"
o="$(org_clone "$own")"
echo more > "$o/environments/dev/more.txt"
git -C "$o" add -A && git -C "$o" commit -qm more && git -C "$o" push -q origin main
cu "$d"; refused "main behind origin" "$d" "$h"
assert_contains "$out" "is behind" "behind origin: says so"
assert_contains "$out" "git pull --ff-only" "behind origin: says how to fix"

# main and origin both moved on: a local commit, and another one on origin.
echo mine > "$d/environments/dev/mine.txt"
git -C "$d" add -A && git -C "$d" commit -qm mine
h="$(git -C "$d" rev-parse HEAD)"
cu "$d"; refused "main diverged from origin" "$d" "$h"
assert_contains "$out" "both moved on" "diverged: says so"

# A conflict is undone: back on main, nothing left over.
d="$(org_clone "$(own_origin)")"
printf 'line a, our own edit\nline b\n' > "$d/core.txt"
git -C "$d" commit -qam "Edit a core file" && git -C "$d" push -q origin main
h="$(git -C "$d" rev-parse HEAD)"
cu "$d"; refused "conflict" "$d" "$h"
assert_eq "main" "$(git -C "$d" branch --show-current)" "conflict: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "conflict: nothing left over"
assert_contains "$out" "core.txt" "conflict: names the file"
assert_contains "$out" "If git reports a conflict" "conflict: points at the guide"

# A reverted release is already in main's history.
d="$(org_clone "$(own_origin)")"
cu "$d" v1.1.0
git -C "$d" switch -q main
git -C "$d" merge -q --no-ff --no-edit upgrade/core-v1.1.0
git -C "$d" revert -m 1 --no-edit HEAD >/dev/null
git -C "$d" push -q origin main
git -C "$d" branch -q -D upgrade/core-v1.1.0
h="$(git -C "$d" rev-parse HEAD)"
cu "$d" v1.1.0; refused "reverted release" "$d" "$h"
assert_contains "$out" "revert the revert" "reverted release: says what to do"

# Already on the newest release: nothing to do, and that is not an error.
d="$(org_clone "$(own_origin)")"
cu "$d"
git -C "$d" switch -q main
git -C "$d" merge -q --no-ff --no-edit upgrade/core-v1.2.0
git -C "$d" push -q origin main
git -C "$d" branch -q -D upgrade/core-v1.2.0
h="$(git -C "$d" rev-parse HEAD)"
cu "$d"
assert_eq "0" "$rc" "already newest: succeeds ($out)"
assert_contains "$out" "Nothing to do" "already newest: says so"
assert_eq "$h" "$(git -C "$d" rev-parse HEAD)" "already newest: HEAD unchanged"

# A change that is only staged (the file itself is back as it was) is not
# lost: the command refuses.
d="$(org_clone)"; h="$(git -C "$d" rev-parse HEAD)"
echo change >> "$d/core.txt"
git -C "$d" add core.txt
git -C "$d" show HEAD:core.txt > "$d/core.txt"
cu "$d"; refused "staged-only change" "$d" "$h"
assert_eq "MM core.txt" "$(git -C "$d" status --porcelain)" "staged-only change: still staged"

# A git hook that fails the deploy.yml commit: everything is undone.
d="$(org_clone)"; h="$(git -C "$d" rev-parse HEAD)"
printf '#!/bin/sh\nexit 1\n' > "$d/.git/hooks/pre-commit"
chmod +x "$d/.git/hooks/pre-commit"
cu "$d"; refused "failing pre-commit hook" "$d" "$h"
assert_eq "main" "$(git -C "$d" branch --show-current)" "failing hook: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "failing hook: nothing left over"
assert_contains "$out" "hook" "failing hook: says a hook may be why"

# main ahead of origin (a commit not pushed yet): pulling would not help.
d="$(org_clone)"
echo ours > "$d/environments/dev/ours.txt"
git -C "$d" add -A && git -C "$d" commit -qm ours
h="$(git -C "$d" rev-parse HEAD)"
cu "$d"; refused "main ahead of origin" "$d" "$h"
assert_contains "$out" "not on origin" "ahead of origin: says so"
[[ "$out" != *"pull --ff-only"* ]] || fail "ahead of origin: must not suggest git pull ($out)"
assert_contains "$out" "git log origin/main..main" "ahead of origin: says how to see the commits"

# A plain (lightweight) local tag on upstream's commit is fine.
d="$(org_clone)"
git -C "$d" fetch -q --no-tags upstream main
git -C "$d" tag v1.2.0 'FETCH_HEAD^{commit}'
cu "$d"
assert_eq "0" "$rc" "lightweight tag on the right commit: succeeds ($out)"
assert_eq "upgrade/core-v1.2.0" "$(git -C "$d" branch --show-current)" "lightweight tag: branch made"

# Interrupted during the merge (Ctrl-C): everything is undone. The hook
# sends SIGINT to the command itself while git is merging.
d="$(org_clone)"; h="$(git -C "$d" rev-parse HEAD)"
printf '#!/bin/sh\nkill -INT "$(/bin/ps -o ppid= -p "$PPID" | tr -d " ")"\n' > "$d/.git/hooks/pre-merge-commit"
chmod +x "$d/.git/hooks/pre-merge-commit"
cu "$d"; refused "interrupted" "$d" "$h"
assert_eq "main" "$(git -C "$d" branch --show-current)" "interrupted: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "interrupted: nothing left over"
assert_contains "$out" "nterrupted" "interrupted: says so"

# Messages.
d="$(org_clone)"
rc=0; out="$(cd "$d" && PATH="$minbin" "$root/bin/quarantine" core 2>&1)" || rc=$?
[[ "$rc" != 0 ]] || fail "core with no subcommand: should fail"
[[ "$out" != *"''"* ]] || fail "core with no subcommand: no empty name in quotes ($out)"
git -C "$d" switch -q --detach
cu "$d"
assert_contains "$out" "you are on a detached HEAD" "detached HEAD: not quoted like a branch"
git -C "$d" switch -q main
d="$(org_clone "$(own_origin)")"
echo 9.0.0 > "$d/VERSION"
git -C "$d" commit -qam "Ahead of upstream" && git -C "$d" push -q origin main
cu "$d"
assert_eq "0" "$rc" "VERSION newer than upstream: succeeds ($out)"
assert_contains "$out" "newest release on upstream is v1.2.0" "VERSION newer than upstream: names upstream's newest"

# A real Ctrl-C reaches the command and git together, as one process
# group. Here it comes once while git is merging, and again while the
# command is undoing that: the undo must still finish.
# The command's process group id comes in as CU_TEST_PGID (hooks inherit
# the environment); the hooks are bash, so `kill -- -pgid` works everywhere.
pg='kill -INT -- "-$CU_TEST_PGID"'
d="$(org_clone)"; h="$(git -C "$d" rev-parse HEAD)"
printf '#!/usr/bin/env bash\n: > .git/interrupted\n%s\n' "$pg" > "$d/.git/hooks/pre-merge-commit"
printf '#!/usr/bin/env bash\n[ -f .git/interrupted ] || exit 0\n%s\n' "$pg" > "$d/.git/hooks/post-checkout"
chmod +x "$d/.git/hooks/pre-merge-commit" "$d/.git/hooks/post-checkout"
set -m   # the command gets its own process group
( cd "$d" && exec env PATH="$minbin" CU_TEST_PGID="$BASHPID" "$root/bin/quarantine" core update ) > "$w/ctrl-c.out" 2>&1 &
rc=0; wait $! || rc=$?
set +m
out="$(cat "$w/ctrl-c.out")"; rm -f "$d/.git/interrupted"
assert_eq "130" "$rc" "Ctrl-C twice: exit 130 ($out)"
refused "Ctrl-C twice" "$d" "$h"
assert_eq "main" "$(git -C "$d" branch --show-current)" "Ctrl-C twice: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "Ctrl-C twice: nothing left over"
assert_contains "$out" "nterrupted" "Ctrl-C twice: says so"

# Copying the deploy workflow fails after the merge: everything is undone.
d="$(org_clone)"; h="$(git -C "$d" rev-parse HEAD)"
printf '#!/bin/sh\nrm .github/workflows/deploy.yml && /bin/mkdir .github/workflows/deploy.yml\n' > "$d/.git/hooks/post-merge"
chmod +x "$d/.git/hooks/post-merge"
cu "$d"; refused "deploy workflow copy fails" "$d" "$h"
assert_eq "main" "$(git -C "$d" branch --show-current)" "copy fails: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "copy fails: nothing left over"
assert_contains "$out" "deploy workflow" "copy fails: says what failed"

# A branch named like the release does not get merged instead of the tag.
d="$(org_clone)"
git -C "$d" branch v1.2.0
cu "$d"
assert_eq "0" "$rc" "branch named like the tag: succeeds ($out)"
assert_eq "$(git -C "$d" rev-parse 'v1.2.0^{tag}^{commit}' 2>/dev/null || git -C "$d" rev-parse 'refs/tags/v1.2.0^{commit}')" "$(git -C "$d" rev-parse HEAD~1^2)" "branch named like the tag: merged the tag"

# ---------------------------------------------------------------------------
# Pinned layout: an org-only repo that names its release in quarantine.yaml
# ---------------------------------------------------------------------------

# GitHub's address of the core, served by the local upstream.
export GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="url.$w/upstream.git.insteadOf"
export GIT_CONFIG_VALUE_0="https://github.com/QuarantineAl/platform.git"

c100="$(git -C "$up" rev-parse 'v1.0.0^{commit}')"
c120="$(git -C "$up" rev-parse 'v1.2.0^{commit}')"

# pinned_origin <quarantine.yaml> — a new org-only repo (no platform files)
# with that quarantine.yaml and three workflows; prints a clone of it.
pinned_origin() {
  local o s
  o="$(mktemp -d "$w/porigin.XXXXXX")"
  git init -q --bare -b main "$o"
  s="$(mktemp -d "$w/pseed.XXXXXX")"
  git init -q -b main "$s"
  mkdir -p "$s/.github/workflows"
  printf '%s' "$1" > "$s/quarantine.yaml"
  cat > "$s/.github/workflows/deploy.yml" <<WF
jobs:
  deploy:
    uses: QuarantineAl/platform/.github/workflows/deploy-platform.yml@${c100} # v1.0.0
WF
  cat > "$s/.github/workflows/apps.yaml" <<WF
jobs:
  a:
    uses: QuarantineAl/platform/.github/workflows/deploy-app.yml@v1.0.0
  b:
    steps:
      - uses: actions/checkout@v4
      - uses: Other/platform/.github/workflows/x.yml@v1.0.0
      - uses: XQuarantineAl/platform/.github/workflows/x.yml@v1.0.0
      - uses: QuarantineAl/platform/.github/workflows/x.yml@v1.0.0-rc1
      - uses: QuarantineAl/platform/.github/workflows/y.yml@${c100} # 1.0.0
      - run: git clone --depth 1 --branch v1.0.0 https://github.com/QuarantineAl/platform.git ../platform-core
      - run: git clone --branch v1.0.0 https://github.com/Other/platform.git other
WF
  printf 'jobs: {}\n' > "$s/.github/workflows/ci.yml"
  git -C "$s" add -A && git -C "$s" commit -qm init && git -C "$s" push -q "$o" main
  d="$(mktemp -d "$w/porg.XXXXXX")"
  git clone -q "$o" "$d"
  printf '%s\n' "$d"
}
pin_yaml="# Our release.
core:
  version: 1.0.0   # keep in step with deploy.yml
  commit: ${c100}
schema: 1
"

d="$(pinned_origin "$pin_yaml")"
old="$(git -C "$d" rev-parse HEAD)"
cu "$d"
assert_eq "0" "$rc" "pinned: succeeds ($out)"
assert_eq "upgrade/core-v1.2.0" "$(git -C "$d" branch --show-current)" "pinned: branch for the newest release"
assert_eq "$old" "$(git -C "$d" rev-parse HEAD~1)" "pinned: one commit on top of main"
assert_eq "Take platform v1.2.0" "$(git -C "$d" log -1 --format=%s)" "pinned: commit message"
assert_eq "# Our release.
core:
  version: 1.2.0   # keep in step with deploy.yml
  commit: ${c120}
schema: 1" "$(cat "$d/quarantine.yaml")" "pinned: version and commit changed, the rest and comments kept"
assert_contains "$(cat "$d/.github/workflows/deploy.yml")" "deploy-platform.yml@${c120} # v1.2.0" "pinned: a commit pin gets the new commit and tag"
apps="$(cat "$d/.github/workflows/apps.yaml")"
assert_contains "$apps" "deploy-app.yml@v1.2.0" "pinned: a tag pin gets the new tag"
assert_contains "$apps" "actions/checkout@v4" "pinned: other actions untouched"
assert_contains "$apps" "Other/platform/.github/workflows/x.yml@v1.0.0" "pinned: other repos untouched"
assert_contains "$apps" "XQuarantineAl/platform/.github/workflows/x.yml@v1.0.0" "pinned: a longer owner name is another repo"
assert_contains "$apps" "x.yml@v1.0.0-rc1" "pinned: a pre-release tag untouched"
assert_contains "$apps" "y.yml@${c120} # v1.2.0"$'\n' "pinned: a comment without v replaced, not kept"
assert_contains "$apps" "--branch v1.2.0 https://github.com/QuarantineAl/platform.git" "pinned: a clone of the core gets the new tag"
assert_contains "$apps" "--branch v1.0.0 https://github.com/Other/platform.git" "pinned: a clone of another repo untouched"
assert_eq "" "$(git -C "$d" status --porcelain)" "pinned: everything committed"
assert_eq "" "$(git -C "$d" ls-files VERSION bin)" "pinned: no platform files merged in"
assert_contains "$out" "Hand step for 1.1.0." "pinned: notes of the skipped release"
assert_contains "$out" "Hand step for 1.2.0." "pinned: notes of the target release"
assert_contains "$out" "apps.yaml" "pinned: lists the changed workflows"
[[ -z "$(git -C "$d" cat-file -t "$c120" 2>/dev/null)" ]] || fail "pinned: no core objects fetched into the org repo"
[[ ! -e "$d/.git/shallow" ]] || fail "pinned: the org repo is not made shallow"

# A version; then refusals that leave main as it was.
d="$(pinned_origin "$pin_yaml")"; h="$(git -C "$d" rev-parse HEAD)"
cu "$d" 1.1.0
assert_eq "0" "$rc" "pinned 1.1.0: succeeds ($out)"
assert_contains "$(cat "$d/quarantine.yaml")" "version: 1.1.0" "pinned 1.1.0: that version"
[[ "$out" != *"1.2.0."* ]] || fail "pinned 1.1.0: no notes after the target"
git -C "$d" checkout -q main
cu "$d" v1.0.0; [[ "$rc" != 0 ]] || fail "pinned, not newer: should fail"
assert_eq "$h" "$(git -C "$d" rev-parse HEAD)" "pinned, not newer: HEAD unchanged"
cu "$d" v9.9.9; [[ "$rc" != 0 ]] || fail "pinned, missing release: should fail"
assert_contains "$out" "v1.2.0" "pinned, missing release: lists the releases there are"

d="$(pinned_origin "${pin_yaml//1.0.0/1.2.0}")"
cu "$d"
assert_eq "0" "$rc" "pinned, up to date: succeeds"
assert_contains "$out" "Nothing to do" "pinned, up to date: says so"
assert_eq "" "$(git -C "$d" branch --list 'upgrade/*')" "pinned, up to date: no branch"

d="$(pinned_origin "core:
  version: 1.0.0
schema: 1
")"; h="$(git -C "$d" rev-parse HEAD)"
cu "$d"; refused "pinned, no core.commit" "$d" "$h"
assert_contains "$out" "core.commit" "pinned, no core.commit: says which keys"
assert_eq "main" "$(git -C "$d" branch --show-current)" "pinned, no core.commit: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "pinned, no core.commit: files as they were"

d="$(pinned_origin "core:
  version: \"1.0.0\"
  source: $w/upstream.git
  commit: ${c100}
")"
cu "$d" v1.2.0
assert_eq "0" "$rc" "pinned, own source: succeeds ($out)"
assert_contains "$(cat "$d/quarantine.yaml")" "commit: ${c120}" "pinned, own source: commit from that source"
assert_contains "$(cat "$d/.github/workflows/apps.yaml")" "deploy-app.yml@v1.0.0" "pinned, source not on GitHub: workflows untouched"
assert_contains "$out" "not on GitHub" "pinned, source not on GitHub: says so"

# An owner in other letter case is not changed, but named in a warning.
d="$(pinned_origin "$pin_yaml")"
sed -i.bak 's#QuarantineAl/platform/.github/workflows/deploy-app#quarantineal/platform/.github/workflows/deploy-app#' "$d/.github/workflows/apps.yaml"
rm "$d/.github/workflows/apps.yaml.bak"
git -C "$d" commit -qam lower && git -C "$d" push -q origin main
cu "$d"
assert_eq "0" "$rc" "pinned, lower-case owner: succeeds ($out)"
assert_contains "$out" "still name another release" "pinned, lower-case owner: warns"
assert_contains "$out" "quarantineal/platform/.github/workflows/deploy-app.yml@v1.0.0" "pinned, lower-case owner: names the line"
[[ "$out" != *"XQuarantineAl"* && "$out" != *"Other/platform"* && "$out" != *"rc1"* ]] \
  || fail "pinned, lower-case owner: no warning about other repos or pre-releases"

# An untracked workflow is never touched, even when the commit fails.
d="$(pinned_origin "$pin_yaml")"; h="$(git -C "$d" rev-parse HEAD)"
printf 'uses: QuarantineAl/platform/.github/workflows/wip.yml@v1.0.0\n' > "$d/.github/workflows/wip.yml"
cu "$d"
assert_eq "0" "$rc" "pinned, untracked workflow: succeeds ($out)"
assert_eq "uses: QuarantineAl/platform/.github/workflows/wip.yml@v1.0.0" "$(cat "$d/.github/workflows/wip.yml")" "pinned, untracked workflow: untouched"
assert_eq "" "$(git -C "$d" ls-files .github/workflows/wip.yml)" "pinned, untracked workflow: not committed"
git -C "$d" checkout -q main
git -C "$d" branch -q -D upgrade/core-v1.2.0
printf '#!/bin/sh\nexit 1\n' > "$d/.git/hooks/pre-commit"
chmod +x "$d/.git/hooks/pre-commit"
cu "$d"; refused "pinned, failing hook" "$d" "$h"
assert_contains "$out" "hook" "pinned, failing hook: says a hook may be why"
assert_eq "?? .github/workflows/wip.yml" "$(git -C "$d" status --porcelain)" "pinned, failing hook: only the untracked file, as it was"
assert_eq "uses: QuarantineAl/platform/.github/workflows/wip.yml@v1.0.0" "$(cat "$d/.github/workflows/wip.yml")" "pinned, failing hook: untracked file kept"

# Interrupted (Ctrl-C) while committing: undone.
d="$(pinned_origin "$pin_yaml")"; h="$(git -C "$d" rev-parse HEAD)"
printf '#!/bin/sh\nkill -INT "$(/bin/ps -o ppid= -p "$PPID" | tr -d " ")"\nexit 1\n' > "$d/.git/hooks/pre-commit"
chmod +x "$d/.git/hooks/pre-commit"
cu "$d"; refused "pinned, interrupted" "$d" "$h"
assert_eq "main" "$(git -C "$d" branch --show-current)" "pinned, interrupted: back on main"
assert_eq "" "$(git -C "$d" status --porcelain)" "pinned, interrupted: nothing left over"

# A source with no release tags says so.
notags="$w/notags.git"
git init -q --bare -b main "$notags"
git -C "$up" push -q "$notags" main
d="$(pinned_origin "core:
  version: 1.0.0
  source: $notags
  commit: ${c100}
")"
cu "$d"; [[ "$rc" != 0 ]] || fail "pinned, no releases: should fail"
assert_contains "$out" "has no releases" "pinned, no releases: says so"
