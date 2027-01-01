#!/usr/bin/env bash
# scripts/release.sh — the release steps of docs/releasing.md, so none of
# them is forgotten. For maintainers of the core, on a laptop, in a
# checkout of it.
#
#   scripts/release.sh prepare X.Y.Z
#       On an up-to-date main: makes the branch release/vX.Y.Z, writes
#       VERSION, moves the release tags in docs/site to vX.Y.Z and adds an
#       empty CHANGELOG entry. It lists the pull requests merged since the
#       last release, to write the entry from. You fill in the entry, run
#       the tests, commit and open the pull request.
#
#   scripts/release.sh publish X.Y.Z
#       After that pull request is merged: checks main, VERSION, the
#       changelog entry and CI, tags main as vX.Y.Z, pushes the tag and
#       publishes the GitHub release with the entry as its notes. Then it
#       prints the commit that organizations pin, and updates the starter
#       repository.
#
#   scripts/release.sh starter X.Y.Z
#       Only that last step: writes templates/org, pinned to that release, to
#       the repository that new organizations start from. `publish` does it
#       too; this repeats it when it failed.
#
# Works with the bash that macOS ships (3.2). Needs git, and gh for publish.
# RELEASE_REPO names the GitHub repository (default QuarantineAl/platform),
# STARTER_REPO the one for new organizations (default <owner>/platform-starter).

set -euo pipefail

REPO="${RELEASE_REPO:-QuarantineAl/platform}"
STARTER_REPO="${STARTER_REPO:-${REPO%/*}/platform-starter}"
CI_WORKFLOW="lint-and-validate.yml"
TODO_MARK="TODO(release)"

say() { printf '[release] %s\n' "$*" >&2; }
die() { printf '[release] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,/^$/p' "$0" | sed -n 's/^# \{0,1\}//p'
}

# ver_gt <a> <b>: true when version a is newer than b (X.Y.Z, no v).
ver_gt() {
  local i a b
  IFS=. read -r -a a <<< "$1"
  IFS=. read -r -a b <<< "$2"
  for i in 0 1 2; do
    (( 10#${a[i]} > 10#${b[i]} )) && return 0
    (( 10#${a[i]} < 10#${b[i]} )) && return 1
  done
  return 1
}

# changelog_entry <version>: the lines of that entry, without its heading.
changelog_entry() {
  awk -v v="## $1" '
    { h = $0; sub(/[ \t\r]+$/, "", h) }
    h == v { on = 1; next }
    /^## / { on = 0 }
    on' CHANGELOG.md
}

# check_entry <version>: the entry has the headings docs/releasing.md asks
# for, in order, and no placeholder left.
check_entry() {
  local entry headings
  entry="$(changelog_entry "$1")"
  [[ -n "$(tr -d '[:space:]' <<< "$entry")" ]] || die "CHANGELOG.md has no entry '## $1'"
  ! grep -qF "$TODO_MARK" <<< "$entry" \
    || die "the CHANGELOG.md entry for $1 still has ${TODO_MARK} lines; write them"
  headings="$(sed -n 's/^### //p' <<< "$entry" | sed 's/[[:space:]]*$//' | tr '\n' '|')"
  # Added and Removed are left out when there is nothing for them.
  grep -qxE '(Added\|)?Changed\|(Removed\|)?Fixed\|Do this by hand\|' <<< "$headings" \
    || die "the CHANGELOG.md entry for $1 needs the headings Added (optional), Changed, Removed (optional), Fixed, Do this by hand, in that order. It has: ${headings:-none}"
}

# on_fresh_main: a clean main, the same commit as origin's.
on_fresh_main() {
  [[ "$(git symbolic-ref --short -q HEAD || true)" == "main" ]] \
    || die "run this on main: git switch main"
  [[ -z "$(git status --porcelain)" ]] \
    || die "the checkout has changes (see git status); commit or remove them first"
  git fetch -q origin main --tags || die "could not fetch from origin"
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse FETCH_HEAD)" ]] \
    || die "main is not origin's main; run: git pull --ff-only"
}

# check_version <version>: shape, newer than the last release, tag unused.
check_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'$1' is not a version like 1.2.3 (no v)"
  ! git rev-parse -q --verify "refs/tags/v$1" >/dev/null || die "tag v$1 already exists"
  [[ -z "$(git ls-remote --tags origin "refs/tags/v$1")" ]] || die "tag v$1 already exists on origin"
}

# last_release: the newest vX.Y.Z tag (without the v), or nothing.
last_release() {
  git tag -l 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sed 's/^v//' \
    | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
}

cmd_prepare() {
  local v="$1" current last branch
  on_fresh_main
  check_version "$v"
  current="$(tr -d '[:space:]' < VERSION)"
  ver_gt "$v" "$current" || die "$v is not newer than VERSION ($current)"
  branch="release/v$v"
  ! git rev-parse -q --verify "refs/heads/$branch" >/dev/null \
    || die "branch $branch already exists; delete it or switch to it"

  # An empty entry, above the newest one.
  local entry tmp
  entry="$(printf '## %s\n\n### Added\n\n- %s what is new, or remove this heading.\n\n### Changed\n\n- %s what is different, or "Nothing."\n\n### Fixed\n\n%s what is fixed, or "Nothing."\n\n### Do this by hand\n\n%s a real command per step, or "Nothing."\n' \
    "$v" "$TODO_MARK" "$TODO_MARK" "$TODO_MARK" "$TODO_MARK")"
  tmp="$(mktemp)"
  ENTRY="$entry" awk '!done && /^## / { print ENVIRON["ENTRY"]; print ""; done = 1 } { print }' CHANGELOG.md > "$tmp"
  grep -q "^## $v\$" "$tmp" || { rm -f "$tmp"; die "CHANGELOG.md has no '## ' entry to add the new one above"; }

  git switch -q -c "$branch"
  printf '%s\n' "$v" > VERSION
  # cat, not mv: CHANGELOG.md keeps its own file mode.
  cat "$tmp" > CHANGELOG.md && rm -f "$tmp"

  # The three ways a page names a release (see docs/releasing.md).
  local re='(--branch |platform/|\.yml@)v[0-9]+\.[0-9]+\.[0-9]+' f
  while IFS= read -r f; do
    sed -i.bak -E "s#${re}#\\1v${v}#g" "$f" && rm -f "$f.bak"
  done < <(grep -rlE --include='*.md' "$re" docs/site || true)

  last="$(last_release)"
  say "branch $branch: VERSION is $v, docs/site names v$v, CHANGELOG.md has an empty entry."
  if [[ -n "$last" ]]; then
    say "merged since v$last, to write the entry from:"
    local sha title pr
    while IFS= read -r sha; do
      title="$(git log -1 --format=%b "$sha" | sed -n '/./{p;q;}')"
      pr="$(git log -1 --format=%s "$sha" | sed -n 's/^Merge pull request \(#[0-9]*\).*/ (\1)/p')"
      printf '  %s%s\n' "${title:-$(git log -1 --format=%s "$sha")}" "$pr" >&2
    done < <(git rev-list --merges --first-parent "v$last..HEAD")
  fi
  say "next: fill in the ${TODO_MARK} lines in CHANGELOG.md, then"
  say "  bash tests/run.sh && git commit -am 'Release $v' && git push -u origin $branch"
  say "and open the pull request. After it is merged: scripts/release.sh publish $v"
}

cmd_publish() {
  local v="$1" head runs notes remote_tag resume=0
  command -v gh >/dev/null || die "gh is needed to publish the release"
  on_fresh_main
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "'$v' is not a version like 1.2.3 (no v)"
  [[ "$(tr -d '[:space:]' < VERSION)" == "$v" ]] \
    || die "VERSION on main is $(tr -d '[:space:]' < VERSION), not $v. Is the release pull request merged?"
  [[ "$(grep -m1 '^## ' CHANGELOG.md | sed 's/^## //;s/[[:space:]]*$//')" == "$v" ]] \
    || die "the newest CHANGELOG.md entry is not $v"
  check_entry "$v"
  head="$(git rev-parse HEAD)"

  # A run that pushed the tag but could not create the release: finish it.
  remote_tag="$(git ls-remote --tags origin "refs/tags/v$v" "refs/tags/v$v^{}" | awk 'NR == 1 || /\^\{\}$/ { c = $1 } END { print c }')"
  if [[ -n "$remote_tag" ]]; then
    [[ "$remote_tag" == "$head" ]] || die "tag v$v already exists on origin, at another commit (${remote_tag:0:7})"
    local view
    if view="$(gh release view "v$v" -R "$REPO" --json tagName 2>&1)"; then
      die "release v$v is already published"
    fi
    [[ "$view" == *"not found"* ]] || die "could not check for release v$v on $REPO: $view"
    resume=1
    say "tag v$v is already on origin at main's commit; creating the release only"
  else
    ! git rev-parse -q --verify "refs/tags/v$v" >/dev/null \
      || die "a local tag v$v exists but origin has none; delete it (git tag -d v$v) and run this again"
  fi

  # Before anything is pushed: gh's account must be able to publish.
  [[ "$(gh api "repos/$REPO" --jq .permissions.push 2>/dev/null)" == "true" ]] \
    || die "the account gh uses cannot publish releases on $REPO (gh auth status; gh auth switch)"

  runs="$(gh run list -R "$REPO" --commit "$head" --workflow "$CI_WORKFLOW" \
    --json status,conclusion -q '.[] | .status + "/" + (.conclusion // "")')" \
    || die "could not read CI runs for $head from $REPO"
  grep -qx 'completed/success' <<< "$runs" \
    || die "$CI_WORKFLOW has not passed on main's commit ${head:0:7} yet (runs: ${runs:-none}). Wait for it, then run this again."

  notes="$(mktemp)"
  changelog_entry "$v" | sed -e '/./,$!d' > "$notes"

  if (( ! resume )); then
    git tag -a "v$v" -m "v$v" "$head"
    git push -q origin "refs/tags/v$v" || { git tag -d "v$v" >/dev/null; rm -f "$notes"; die "could not push tag v$v"; }
  fi
  if ! gh release create "v$v" -R "$REPO" --verify-tag --title "v$v" --notes-file "$notes"; then
    rm -f "$notes"
    die "tag v$v is pushed, but the release was not created. Fix the cause and run this again; it creates the release only."
  fi
  rm -f "$notes"

  say "released v$v at commit $head"
  say "organizations pin it in quarantine.yaml:"
  printf '  core:\n    version: %s\n    commit: %s\n' "$v" "$head"
  say "and in their workflows' uses: lines, @v$v or @$head # v$v."
  say "in a pinned organization's repo, quarantine core update v$v makes that change."
  # The release stands, whatever happens to this.
  (cmd_starter "$v") || say "the starter repository was not updated. Repeat it: scripts/release.sh starter $v"
}

cmd_starter() {
  local v="$1" commit url tmp reply
  commit="$(git rev-parse -q --verify "refs/tags/v$v^{commit}")" || die "there is no release v$v here (git fetch --tags)"
  if ! reply="$(gh api "repos/$STARTER_REPO" --jq .full_name 2>&1)"; then
    [[ "$reply" == *404* ]] || die "could not read $STARTER_REPO: $reply"
    say "$STARTER_REPO does not exist, so there is no starter repository to update."
    return 0
  fi
  # Next to the core's own, so the same login works.
  url="${STARTER_URL:-$(git remote get-url origin | sed "s#${REPO}\(\.git\)\{0,1\}\$#${STARTER_REPO}.git#")}"
  tmp="$(mktemp -d)"
  if ! starter_push "$v" "$commit" "$url" "$tmp"; then
    rm -rf "$tmp"
    die "could not write to $STARTER_REPO"
  fi
  rm -rf "$tmp"
  say "the starter repository $STARTER_REPO is at v$v"
}

# The template of the release itself, not of what is checked out now.
starter_push() { # <version> <commit> <url> <empty folder>
  git archive "$2" templates lib .sops.yaml .gitignore | (mkdir "$4/core" && tar -x -C "$4/core") || return 1
  git clone -q "$3" "$4/repo" || return 1
  (
    export QUARANTINE_CORE="$4/core"
    # shellcheck source=/dev/null
    source "$4/core/lib/common.sh" && source "$4/core/lib/orgtemplate.sh" && org_template_write "$4/new" "$1" "$2"
  ) || return 1
  mv "$4/repo/.git" "$4/new/.git" || return 1
  cd "$4/new" || return 1
  git symbolic-ref HEAD refs/heads/main && git add -A || return 1
  if git rev-parse -q --verify HEAD >/dev/null && git diff --cached --quiet; then return 0; fi
  git commit -qm "Use platform $1" && git push -q origin main
}

main() {
  local cmd="${1:-}"
  case "$cmd" in
    prepare|publish|notes|starter)
      [[ $# -eq 2 ]] || die "usage: scripts/release.sh $cmd X.Y.Z"
      ;;
    -h|--help|help) usage; return 0 ;;
    *) usage >&2; die "say prepare, publish, starter or notes" ;;
  esac
  cd "$(git rev-parse --show-toplevel)" || die "not in a git checkout"
  [[ -f VERSION && -f CHANGELOG.md ]] || die "run this in a checkout of the platform core"
  case "$cmd" in
    prepare) cmd_prepare "$2" ;;
    publish) cmd_publish "$2" ;;
    starter) cmd_starter "$2" ;;
    notes) changelog_entry "$2" | sed -e '/./,$!d' ;;
  esac
}

main "$@"
