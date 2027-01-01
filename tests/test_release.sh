#!/usr/bin/env bash
# scripts/release.sh: prepare and publish, against a throwaway origin and a
# fake gh.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

# Same results whatever the person's own git settings are, and in CI,
# which has no git identity.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -c init.defaultBranch=main "$@"; }

# A fake gh: `run list` prints $FAKE_RUNS, `release create` saves its
# arguments and notes in $GH_LOG.
bin="$HARNESS_TMP/bin"
mkdir -p "$bin"
cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "run list") printf '%s\n' "${FAKE_RUNS:-}" ;;
  "api repos/"*platform-starter*) [[ -z "${FAKE_NO_STARTER:-}" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; } ;;
  "api repos/"*) printf '%s\n' "${FAKE_PUSH:-true}" ;;
  "release view")
    [[ -n "${FAKE_VIEW_ERROR:-}" ]] && { echo "HTTP 502: bad gateway" >&2; exit 1; }
    [[ -e "$GH_LOG/args" ]] || { echo "release not found" >&2; exit 1; } ;;
  "release create")
    [[ -z "${FAKE_RELEASE_FAILS:-}" ]] || exit 1
    printf '%s\n' "$*" > "$GH_LOG/args"
    while [[ $# -gt 0 ]]; do
      [[ "$1" == "--notes-file" ]] && cp "$2" "$GH_LOG/notes"
      shift
    done ;;
  *) echo "fake gh: unexpected $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$bin/gh"
export PATH="$bin:$PATH"
export GH_LOG="$HARNESS_TMP/ghlog"
mkdir -p "$GH_LOG"

# origin: a bare repo with release 1.2.0 and one merged pull request after it.
origin="$HARNESS_TMP/origin.git"
g init -q --bare "$origin"
work="$HARNESS_TMP/work"
g clone -q "$origin" "$work" 2>/dev/null
mkdir -p "$work/scripts" "$work/docs/site/guides"
cp "$root/scripts/release.sh" "$work/scripts/"
mkdir -p "$work/lib" "$work/templates"
cp "$root/lib/common.sh" "$root/lib/orgtemplate.sh" "$work/lib/"; cp -R "$root/templates/org" "$work/templates/"; cp "$root/.sops.yaml" "$root/.gitignore" "$work/"
printf '1.2.0\n' > "$work/VERSION"
cat > "$work/CHANGELOG.md" <<'EOF'
# Changelog

Intro.

## 1.2.0

### Changed

- Old.

### Fixed

Nothing.

### Do this by hand

Nothing.
EOF
cat > "$work/docs/site/guides/start.md" <<'EOF'
git clone --branch v1.2.0 https://github.com/QuarantineAl/platform.git platform-core
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/v1.2.0/install.sh
    uses: QuarantineAl/platform/.github/workflows/deploy-platform.yml@v1.2.0
Postgres v17.2.0 is not a release tag.
EOF
(cd "$work" && g add -A && g commit -qm init && g tag -a v1.2.0 -m v1.2.0 && g push -q origin main v1.2.0)
(cd "$work" && g switch -q -c feat/x && echo x > x && g add x && g commit -qm x \
  && g switch -q main && g merge -q --no-ff -m "Merge pull request #7 from o/feat/x" -m "Add the x command" feat/x \
  && g branch -q -D feat/x && g push -q origin main)

rel() { (cd "$work" && bash scripts/release.sh "$@"); }

# --- prepare -------------------------------------------------------------
assert_fails "prepare needs a version" rel prepare
assert_fails "prepare refuses a v prefix" rel prepare v1.3.0
assert_fails "prepare refuses an older version" rel prepare 1.1.9
assert_fails "prepare refuses the same version" rel prepare 1.2.0
(cd "$work" && g switch -q -c other)
assert_fails "prepare refuses another branch" rel prepare 1.3.0
(cd "$work" && g switch -q main && echo dirty >> x)
assert_fails "prepare refuses local changes" rel prepare 1.3.0
(cd "$work" && g checkout -q x)

out="$(rel prepare 1.3.0 2>&1)" || fail "prepare 1.3.0 failed: $out"
assert_eq "release/v1.3.0" "$(git -C "$work" symbolic-ref --short HEAD)" "prepare makes the release branch"
assert_eq "1.3.0" "$(cat "$work/VERSION")" "prepare writes VERSION"
assert_eq "3" "$(grep -c 'v1\.3\.0' "$work/docs/site/guides/start.md")" "prepare moves the three kinds of release tag"
assert_contains "$(cat "$work/docs/site/guides/start.md")" "Postgres v17.2.0" "prepare leaves other version numbers alone"
assert_eq "" "$(find "$work/docs" -name '*.bak')" "prepare leaves no .bak files"
assert_eq "## 1.3.0" "$(grep -m1 '^## ' "$work/CHANGELOG.md")" "the new entry is the newest"
assert_eq "1" "$(grep -c '^## 1.2.0$' "$work/CHANGELOG.md")" "the old entry stays"
assert_contains "$out" "Add the x command (#7)" "prepare lists merged pull requests by title"
assert_fails "prepare refuses an existing branch" rel prepare 1.3.0

# --- publish -------------------------------------------------------------
# The release pull request, merged: first with the placeholders left in.
(cd "$work" && g commit -qam "Release 1.3.0" && g switch -q main \
  && g merge -q --no-ff -m "Merge pull request #8 from o/release/v1.3.0" release/v1.3.0 && g push -q origin main)
export FAKE_RUNS="completed/success"
assert_fails "publish refuses TODO lines" rel publish 1.3.0
assert_contains "$(rel publish 1.3.0 2>&1)" "TODO(release)" "and says why"

write_entry() {
  # Replace the 1.3.0 entry (up to the 1.2.0 heading) with stdin.
  local body tmp
  body="$(cat)"
  tmp="$(mktemp)"
  BODY="$body" awk '/^## 1\.3\.0$/ { print ENVIRON["BODY"]; print ""; skip = 1; next } /^## / { skip = 0 } !skip' \
    "$work/CHANGELOG.md" > "$tmp" && mv "$tmp" "$work/CHANGELOG.md"
  (cd "$work" && g commit -qam "entry" && g push -q origin main)
}

write_entry <<'EOF'
## 1.3.0

### Fixed

Nothing.

### Changed

- New.

### Do this by hand

Nothing.
EOF
assert_fails "publish refuses headings out of order" rel publish 1.3.0

write_entry <<'EOF'
## 1.3.0

### Added

- The x command.

### Changed

- New.

### Fixed

Nothing.

### Do this by hand

Run `quarantine x`.
EOF
assert_fails "publish refuses a version other than VERSION" rel publish 1.3.1

FAKE_RUNS="in_progress/" assert_fails "publish waits for CI" rel publish 1.3.0
FAKE_RUNS="" assert_fails "publish refuses without a CI run" rel publish 1.3.0
FAKE_RUNS="completed/failure" assert_fails "publish refuses failed CI" rel publish 1.3.0
assert_eq "" "$(git -C "$origin" tag -l v1.3.0)" "nothing was tagged yet"

FAKE_PUSH=false assert_fails "publish refuses an account that cannot publish" rel publish 1.3.0
assert_eq "" "$(git -C "$origin" tag -l v1.3.0)" "nothing was tagged without permission"

FAKE_RELEASE_FAILS=1 assert_fails "publish says so when the release fails" rel publish 1.3.0
assert_eq "$(git -C "$work" rev-parse HEAD)" "$(git -C "$origin" rev-parse 'v1.3.0^{commit}')" "the tag stays pushed"

FAKE_VIEW_ERROR=1 assert_fails "publish stops when gh cannot say if the release exists" rel publish 1.3.0
assert_contains "$(FAKE_VIEW_ERROR=1 rel publish 1.3.0 2>&1)" "bad gateway" "and shows gh's error"

# The repository that new organizations start from. It follows each release.
starter="$HARNESS_TMP/starter.git"; g init -q --bare "$starter"; export STARTER_URL="$starter"
# Run again: the tag is there, so only the release is created.
out="$(rel publish 1.3.0 2>&1)" || fail "publish 1.3.0 failed: $out"
assert_contains "$out" "creating the release only" "the second run finishes the release"
head="$(git -C "$work" rev-parse HEAD)"
assert_eq "$head" "$(git -C "$origin" rev-parse 'v1.3.0^{commit}')" "the pushed tag is main's commit"
assert_eq "tag" "$(git -C "$origin" cat-file -t v1.3.0)" "the tag is annotated"
assert_contains "$(cat "$GH_LOG/args")" "release create v1.3.0" "the release is created"
assert_contains "$(cat "$GH_LOG/args")" "--verify-tag" "only from the pushed tag"
assert_eq "### Added" "$(head -n 1 "$GH_LOG/notes")" "the notes start at the entry's first heading"
assert_contains "$(cat "$GH_LOG/notes")" "Run \`quarantine x\`." "the notes hold the whole entry"
assert_eq "0" "$(grep -c '1\.2\.0' "$GH_LOG/notes")" "and nothing of the entry before"
assert_contains "$out" "commit: $head" "publish prints the commit to pin"
assert_fails "publish refuses a tag that exists" rel publish 1.3.0

assert_eq "$(cat "$GH_LOG/notes")" "$(rel notes 1.3.0)" "notes prints the same notes"

# --- the starter repository ------------------------------------------------------
file() { git -C "$starter" show "main:$1"; }
assert_eq "1.3.0 $head" "$(file quarantine.yaml | yq '.core.version + " " + .core.commit')" "publish pins the release there"
assert_contains "$(file .github/workflows/change.yml)" "change-component.yml@v1.3.0" "and its workflows"
assert_eq "$(cat "$root/.sops.yaml")" "$(file .sops.yaml)" "with the files a repository needs"
assert_eq "Use platform 1.3.0" "$(git -C "$starter" log -1 --format=%s main)" "the commit says what it is"
assert_contains "$out" "starter repository" "publish says so"
old="$(git -C "$starter" rev-parse main)"
rel starter 1.3.0 >/dev/null 2>&1 || fail "the same again"
assert_eq "$old" "$(git -C "$starter" rev-parse main)" "nothing new: no commit"

# A file that the template no longer has goes away there too.
g clone -q "$starter" "$HARNESS_TMP/sw"; (cd "$HARNESS_TMP/sw" && echo old > old.txt && g add -A && g commit -qm old && g push -q origin main)
rel starter 1.3.0 >/dev/null 2>&1 || fail "starter by hand"
assert_eq "" "$(git -C "$starter" ls-tree --name-only main old.txt)" "only the template's files"
assert_fails "not a release" rel starter 9.9.9

# It can't be reached, or is not there yet: the release stands.
rm "$GH_LOG/args"
out="$(STARTER_URL="$HARNESS_TMP/nowhere.git" rel publish 1.3.0 2>&1)" || fail "a starter that fails must not fail the release: $out"
assert_contains "$out" "scripts/release.sh starter 1.3.0" "says how to repeat it"
rm "$GH_LOG/args"
out="$(FAKE_NO_STARTER=1 rel publish 1.3.0 2>&1)" || fail "no starter repository: $out"
assert_contains "$out" "does not exist" "says so"
