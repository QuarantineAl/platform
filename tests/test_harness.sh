# shellcheck shell=bash
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
assert_eq "a" "a" "equal strings pass"
assert_contains "hello world" "lo wo" "substring found"
assert_fails "false is a failure" false
repo="$(mk_repo)"
assert_eq "0" "$(yq '.apps | length' "$repo/catalog.yaml")" "fixture repo has an empty catalog"

# The core must pass its own tests with no organization files. Copy the
# committed tree (git archive: never untracked .env files or keys), remove
# everything that is ours, and run the tests there. Uncommitted edits are
# not in the copy, so commit before trusting this check.
# The copy has no .git, so this check does not run again inside it.
root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -z "${QUARANTINE_CORE_ONLY_RUN:-}" ]] && git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  core="$HARNESS_TMP/core"
  mkdir -p "$core"
  git -C "$root" archive HEAD | tar -x -C "$core"
  rm -rf "$core/extensions" "$core/apps/first-party" "$core/catalog.org.yaml" \
    "$core/environments/dev" "$core/environments/prod" "$core/environments/test"
  # A core checkout keeps these two folders, empty but for .gitkeep.
  mkdir -p "$core/extensions" "$core/apps/first-party"
  touch "$core/extensions/.gitkeep" "$core/apps/first-party/.gitkeep"
  if ! out="$(cd "$core" && QUARANTINE_CORE_ONLY_RUN=1 bash tests/run.sh 2>&1)"; then
    fail "tests fail in a tree with no organization files:"$'\n'"$out"
  fi
elif [[ -z "${QUARANTINE_CORE_ONLY_RUN:-}" && -n "${CI:-}" ]]; then
  # In CI the checkout must be a git repo, or this check would never run.
  fail "core-only check needs a git checkout, and CI has none"
fi
