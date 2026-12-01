# shellcheck shell=bash
# lib/coreupdate.sh — `quarantine core update`: take a core release into an
# organization's repo. Runs on a laptop, in that repo, and needs only git:
# bin/quarantine calls it before checking for docker, sops and the rest.
#
# It makes a branch, merges the release tag into it and prints the
# release's "Do this by hand" notes. Pushing and opening the pull request
# stay with the person, after they have read those notes.
#
# Sourced after lib/common.sh (for log/die).

# Release tags look exactly like v1.2.3. Anything else (an organization's
# own tags, v1.3.0-rc1) is never taken.
CU_TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+$'

# cu_version_gt <a> <b> — true when version a (1.2.3, no "v") is newer
# than b. Compares numbers, so 1.10.0 is newer than 1.9.0.
cu_version_gt() {
  local -a a b
  IFS=. read -r -a a <<< "$1"
  IFS=. read -r -a b <<< "$2"
  local i
  for i in 0 1 2; do
    (( 10#${a[i]} > 10#${b[i]} )) && return 0
    (( 10#${a[i]} < 10#${b[i]} )) && return 1
  done
  return 1
}

# cu_newest_tag — reads tag names on stdin, prints the newest release tag
# (nothing when there is none).
cu_newest_tag() {
  grep -E "$CU_TAG_RE" | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 | sed 's/^./v&/'
}

# cu_by_hand_notes <changelog> <from> <to> — the "Do this by hand" part of
# every release after <from> up to and including <to>, oldest first, each
# under a "== X.Y.Z ==" line. A release without that part shows "(no notes)".
cu_by_hand_notes() {
  local file="$1" from="$2" to="$3" v
  local -a versions=()
  while IFS= read -r v; do
    cu_version_gt "$v" "$from" && ! cu_version_gt "$v" "$to" && versions+=("$v")
  done < <(sed -n -E 's/^## ([0-9]+\.[0-9]+\.[0-9]+)[[:space:]]*$/\1/p' "$file" \
             | sort -t. -k1,1n -k2,2n -k3,3n)

  local first=1 body
  for v in "${versions[@]}"; do
    # Lines under "### Do this by hand" until the next ## or ### heading,
    # with blank lines at the start and end trimmed.
    # Headings are compared without trailing spaces.
    body="$(awk -v v="## $v" '
      { h = $0; sub(/[ \t\r]+$/, "", h) }
      h == v { inrel = 1; next }
      /^## / { inrel = 0 }
      inrel && /^### / { on = (h == "### Do this by hand"); next }
      inrel && on { print }
    ' "$file" | sed -e '/./,$!d' | sed -e ':a' -e '/^\n*$/{$d;N;ba' -e '}')"
    (( first )) || printf '\n'
    first=0
    printf '== %s ==\n%s\n' "$v" "${body:-(no notes)}"
  done
}

# cu_undo <branch> — drop a merge in progress and the new branch (if it
# was made yet), and go back to main, so the person starts again from
# where they were.
# A second Ctrl-C must not stop it halfway. This script ignores Ctrl-C
# meanwhile, but git catches it itself (to clean up its lock files) and
# stops, so each step may fail: they are safe to repeat, so try again.
cu_undo() {
  trap '' INT TERM HUP
  local try
  for try in 1 2 3; do
    git merge --abort 2>/dev/null || git reset -q --hard || true
    git checkout -q main || true
    if git rev-parse -q --verify "refs/heads/$1" >/dev/null; then
      git branch -q -D "$1" || true
    fi
    [[ "$(git symbolic-ref --short -q HEAD || true)" == "main" ]] \
      && ! git rev-parse -q --verify "refs/heads/$1" >/dev/null \
      && break
  done
  trap - INT TERM HUP
  if (( try == 3 )) && ! [[ "$(git symbolic-ref --short -q HEAD || true)" == "main" ]]; then
    warn "could not undo everything. Finish by hand: git merge --abort; git checkout main; git branch -D $1"
  fi
}

# cu_fail <branch> <message> — undo (see cu_undo) and stop with <message>.
cu_fail() {
  cu_undo "$1"
  die "$2"
}

# cu_interrupted <branch> — Ctrl-C (or the terminal closing) while the
# release is being merged: undo, and exit 130 like any interrupted command.
cu_interrupted() {
  cu_undo "$1"
  printf '%s[quarantine] ERROR:%s interrupted. Nothing was changed: you are back on main.\n' "$(_q_color 31)" "$(_q_reset)" >&2
  exit 130
}

core_usage() {
  cat <<'USAGE'
Usage: quarantine core update [vX.Y.Z]

Run on your laptop, in your organization's platform repo, on an up-to-date
main. Takes a platform release on the new branch upgrade/core-vX.Y.Z and
prints the "Do this by hand" notes of every release it brings in. Pushes
nothing. With no version it takes the newest release.

A repo that pins the core (core: in quarantine.yaml) gets a commit that
changes core.version and core.commit, and the same release in the uses:
lines of its workflows. Any other repo gets the release merged in, from
the 'upstream' remote, and the deploy workflow copied.
USAGE
}

cmd_core() {
  case "${1:-}" in
    update) shift; cu_update "$@" ;;
    -h|--help|help) core_usage ;;
    "") core_usage >&2; die "say what to do, like: quarantine core update" ;;
    *) core_usage >&2; die "unknown 'core' subcommand: '$1'" ;;
  esac
}

cu_update() {
  local want=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) core_usage; return 0 ;;
      -*) die "unknown option: $1" ;;
      *) [[ -z "$want" ]] || die "give one version at most"; want="$1"; shift ;;
    esac
  done

  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null)" \
    || die "not in a git repo: run this in your organization's platform repo"
  cd "$top" || die "could not go to ${top}"

  local branch
  branch="$(git symbolic-ref --short -q HEAD || true)"
  local where="'${branch}'"
  [[ -n "$branch" ]] || where="a detached HEAD"
  [[ "$branch" == "main" ]] || die "you are on ${where}; run this on main: git checkout main"
  ! git rev-parse -q --verify MERGE_HEAD >/dev/null || die "a merge is in progress; finish it or run 'git merge --abort' first"
  # Staged or not: a merge could overwrite or swallow them.
  [[ -z "$(git status --porcelain --untracked-files=no)" ]] \
    || die "main has changes that are not committed; commit or stash them first (see git status)"

  log "checking that main matches origin"
  git fetch -q origin main || die "could not fetch main from origin"
  local ours theirs
  ours="$(git rev-parse HEAD)"
  theirs="$(git rev-parse FETCH_HEAD)"
  if [[ "$ours" != "$theirs" ]]; then
    git merge-base --is-ancestor "$ours" "$theirs" \
      && die "main is behind origin's main. Run 'git pull --ff-only' first."
    git merge-base --is-ancestor "$theirs" "$ours" \
      && die "main has commits that are not on origin (see them with: git log origin/main..main). Move them to a branch of their own and put them through a pull request first:
  git branch my-changes && git reset --hard origin/main"
    die "main and origin's main have both moved on. Put your own commits through a pull request, then run 'git pull --ff-only'."
  fi

  # A pinned repo names the release in quarantine.yaml (core:) instead of
  # merging it: taking a release is a change of that pin.
  if cu_is_pinned; then
    cu_update_pinned "$want"
    return
  fi

  git remote get-url upstream >/dev/null 2>&1 \
    || die "no 'upstream' remote. Add the public platform first:
  git remote add upstream https://github.com/QuarantineAl/platform.git"

  # Releases are tags on upstream. Asking upstream (not the local tag list)
  # leaves out tags of your own.
  log "looking up releases on upstream"
  local remote_tags names tag
  # Without --refs, an annotated tag also has a "refs/tags/T^{}" line with
  # the commit it points at.
  remote_tags="$(git ls-remote --tags upstream)" \
    || die "could not list tags on upstream ($(git remote get-url upstream))"
  names="$(awk '{ print $2 }' <<< "$remote_tags" | grep -v '\^{}$' | sed 's#^refs/tags/##')"
  if [[ -n "$want" ]]; then
    tag="v${want#v}"
    [[ "$tag" =~ $CU_TAG_RE ]] || die "'${want}' is not a version like v1.3.0"
    grep -qxF "$tag" <<< "$names" \
      || die "upstream has no release ${tag}. Its newest: $(grep -E "$CU_TAG_RE" <<< "$names" | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 5 | sed 's/^/v/' | tr '\n' ' ')"
  else
    tag="$(cu_newest_tag <<< "$names" || true)"
    [[ -n "$tag" ]] || die "upstream has no releases (tags like v1.2.0)"
  fi

  local current target="${tag#v}"
  current="$(tr -d '[:space:]' < VERSION 2>/dev/null || true)"
  [[ "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "VERSION does not hold a version like 1.2.0. Is this a platform repo?"
  if ! cu_version_gt "$target" "$current"; then
    if [[ -z "$want" ]]; then
      if [[ "$target" == "$current" ]]; then
        log "you are on ${current}, the newest release. Nothing to do."
      else
        log "you are on ${current}; the newest release on upstream is ${tag}. Nothing to do."
      fi
      return 0
    fi
    die "you are on ${current}; ${tag} is not newer"
  fi

  local new="upgrade/core-${tag}"
  ! git rev-parse -q --verify "refs/heads/${new}" >/dev/null \
    || die "branch ${new} already exists. Switch to it, or delete it (git branch -D ${new}) and run this again."

  # A tag of the same name that you made yourself must not be merged by
  # mistake: it has to point at the same commit as upstream's.
  local commit
  commit="$(awk -v r="refs/tags/${tag}" '
    $2 == r { plain = $1 }
    $2 == r "^{}" { peeled = $1 }
    END { print (peeled != "" ? peeled : plain) }' <<< "$remote_tags")"
  if git rev-parse -q --verify "refs/tags/${tag}" >/dev/null; then
    [[ "$(git rev-parse "refs/tags/${tag}^{commit}")" == "$commit" ]] \
      || die "your local tag ${tag} is not upstream's ${tag}. Delete it (git tag -d ${tag}) and run this again."
  else
    log "fetching ${tag} from upstream"
    git fetch -q upstream "refs/tags/${tag}:refs/tags/${tag}" || die "could not fetch ${tag} from upstream"
  fi

  # Already merged but VERSION is older: the release was reverted. Merging
  # again would do nothing.
  if git merge-base --is-ancestor "refs/tags/${tag}^{commit}" HEAD; then
    die "${tag} is already in main's history, but VERSION says ${current}: it was reverted. To take it again, revert the revert (see 'Go back' in the upgrade guide)."
  fi

  # Ctrl-C from here until the deploy workflow is committed: undo it all.
  trap 'cu_interrupted "$new"' INT TERM HUP
  git checkout -q -b "$new" || cu_fail "$new" "could not make the branch ${new}."
  log "merging ${tag} into ${new}"
  if ! git merge -q --no-ff --no-edit -m "Merge tag '${tag}' into ${new}" "refs/tags/${tag}" >&2; then
    local files
    files="$(git diff --name-only --diff-filter=U)"
    cu_undo "$new"
    [[ -n "$files" ]] || die "the merge failed (see git's message above; a git hook can be the cause). Nothing was changed: you are back on main."
    die "${tag} changes the same lines as your repo in:
$(sed 's/^/  /' <<< "$files")
Nothing was changed: the merge was undone and you are back on main.
Move your changes out of these platform files first. See the part
'If git reports a conflict' of the upgrade guide:
https://github.com/QuarantineAl/platform/blob/main/docs/site/guides/organizations/upgrade.md"
  fi

  # The deploy workflow is a copy of the core's example (below its header);
  # the repo's checks fail when they differ.
  local example=.github/workflows/deploy.yml.example
  if [[ -f "$example" ]]; then
    { sed '1,/^$/d' "$example" > .github/workflows/deploy.yml \
        && git add .github/workflows/deploy.yml; } \
      || cu_fail "$new" "copying the deploy workflow failed (see the message above). Nothing was changed: you are back on main."
    if ! git diff --cached --quiet && ! git commit -q -m "Copy the deploy workflow from ${tag}" >&2; then
      cu_fail "$new" "committing the copied deploy workflow failed (see git's message above; a git hook can be the cause). Nothing was changed: you are back on main."
    fi
  fi
  trap - INT TERM HUP

  local notes_file
  notes_file="$(mktemp)"
  git show "refs/tags/${tag}:CHANGELOG.md" > "$notes_file" 2>/dev/null || true
  printf '\nMerged %s into the new branch %s (you were on %s).\n\n' "$tag" "$new" "$current"
  printf 'Do this by hand, for every release from %s to %s, in order:\n\n' "$current" "$target"
  if [[ -s "$notes_file" ]]; then
    cu_by_hand_notes "$notes_file" "$current" "$target"
  else
    printf '(no CHANGELOG.md in %s: read the release notes on GitHub)\n' "$tag"
  fi
  rm -f "$notes_file"
  cat <<NEXT

Next:
  1. Do every step above that applies to you.
  2. bash tests/run.sh
  3. git push -u origin HEAD
  4. gh pr create --fill
  5. Merge it with "Create a merge commit" (not squash or rebase). That
     deploys dev; deploy prod by hand once dev looks right.

To drop this instead: git checkout main && git branch -D ${new}
NEXT
}

# ---------------------------------------------------------------------------
# Pinned layout: the repo names its release in quarantine.yaml
# ---------------------------------------------------------------------------

# Where the core comes from when quarantine.yaml has no core.source (the
# same default as lib/orgfile.sh, which needs yq; this file must not).
CU_DEFAULT_SOURCE="https://github.com/QuarantineAl/platform.git"

# cu_is_pinned — quarantine.yaml has a top-level core: block.
cu_is_pinned() {
  [[ -f quarantine.yaml ]] && grep -qE '^core:[[:space:]]*(#.*)?$' quarantine.yaml
}

# cu_pin_get <key> — core.<key> from quarantine.yaml, read without yq: the
# indented "key: value" line in the core: block. Quotes and comments are
# dropped. Prints nothing when the key is not there.
cu_pin_get() {
  awk -v k="$1" '
    /^core:[[:space:]]*(#.*)?$/ { in_core = 1; next }
    in_core && /^[^[:space:]#]/ { in_core = 0 }
    in_core {
      line = $0
      sub(/[[:space:]]#.*/, "", line)
      if (match(line, "^[[:space:]]+" k ":[[:space:]]*")) {
        v = substr(line, RLENGTH + 1)
        gsub(/["\047[:space:]]/, "", v)
        print v
        exit
      }
    }' quarantine.yaml
}

# cu_pin_set <key> <value> — set core.<key> in quarantine.yaml, keeping the
# line's indentation, its comment and the rest of the file. Fails when the key is not
# there.
cu_pin_set() {
  local tmp
  tmp="$(mktemp)"
  awk -v k="$1" -v val="$2" '
    /^core:[[:space:]]*(#.*)?$/ { in_core = 1; print; next }
    in_core && /^[^[:space:]#]/ { in_core = 0 }
    in_core && !done && match($0, "^[[:space:]]+" k ":") {
      head = substr($0, 1, RLENGTH)
      rest = substr($0, RLENGTH + 1)
      comment = ""
      if (match(rest, /[ \t]+#.*/)) comment = substr(rest, RSTART)
      print head " " val comment
      done = 1
      next
    }
    { print }' quarantine.yaml > "$tmp" || { rm -f "$tmp"; return 1; }
  # cat, not mv: the file keeps its own mode.
  cat "$tmp" > quarantine.yaml
  rm -f "$tmp"
  [[ "$(cu_pin_get "$1")" == "$2" ]]
}

# cu_github_slug <source> — owner/repo of a GitHub URL, or nothing.
cu_github_slug() {
  sed -nE 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)##p' <<< "$1" \
    | sed -E 's#/+$##; s#\.git$##' | grep -E '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || true
}

# cu_pin_workflows <slug> <tag> <commit> — in the tracked files under
# .github/workflows, move every call of <slug>'s workflows
# (`<slug>/.github/workflows/<file>@<ref>`) to the new release: a commit
# stays a commit (with "# <tag>" after it), a tag stays a tag. A
# `--branch vX.Y.Z` on a line that names <slug> (a clone of the core, for
# the check) gets the new tag too. Prints the files it changed.
cu_pin_workflows() {
  local slug_re f tmp
  local pre='(^|[^A-Za-z0-9_.-])' post='([^0-9A-Za-z.-]|$)' ver='[0-9]+\.[0-9]+\.[0-9]+'
  slug_re="$(sed 's/[.]/\\./g' <<< "$1")"
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    tmp="$(mktemp)"
    sed -E \
      -e "s~${pre}(${slug_re}/\.github/workflows/[A-Za-z0-9_.-]+)@[0-9a-f]{40}([[:space:]]*#[[:space:]]*v?${ver})?${post}~\1\2@${3} # ${2}\4~g" \
      -e "s~${pre}(${slug_re}/\.github/workflows/[A-Za-z0-9_.-]+)@v${ver}${post}~\1\2@${2}\3~g" \
      -e "\\~${pre}${slug_re}([.]git)?${post}~s~--branch v${ver}${post}~--branch ${2}\1~g" \
      "$f" > "$tmp"
    if ! git diff --no-index --quiet -- "$f" "$tmp" >/dev/null 2>&1; then
      cat "$tmp" > "$f"
      printf '%s\n' "$f"
    fi
    rm -f "$tmp"
  done < <(git -c core.quotePath=false ls-files -- '.github/workflows/*.yml' '.github/workflows/*.yaml')
}

# cu_pin_leftovers <slug> <tag> <commit> — lines in the tracked workflows
# that still call <slug>'s workflows or clone it at another release (for
# example an owner written in other letter case, which the edit above
# does not match). Prints them as file:line: text.
cu_pin_leftovers() {
  local f slug_re
  local pre='(^|[^A-Za-z0-9_.-])' post='([^0-9A-Za-z.-]|$)' ver='[0-9]+\.[0-9]+\.[0-9]+'
  slug_re="$(sed 's/[.]/\\./g' <<< "$1")"
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    { grep -inE "${pre}${slug_re}/\.github/workflows/[A-Za-z0-9_.-]+@([0-9a-f]{40}|v${ver}${post})" "$f" || true
      grep -inE "${pre}${slug_re}([.]git)?${post}" "$f" | grep -E -- "--branch v${ver}${post}" || true
    } | grep -vF -e "@${3}" -e "@${2}" -e "--branch ${2}" | sed "s~^~${f}:~" || true
  done < <(git -c core.quotePath=false ls-files -- '.github/workflows/*.yml' '.github/workflows/*.yaml')
}

# cu_update_pinned [version] — take a release in a pinned repo: a branch
# that changes core.version and core.commit, and the same release in the
# workflows' uses: lines. Called by cu_update on a clean main that matches
# origin.
cu_update_pinned() {
  local want="$1" current source slug
  current="$(cu_pin_get version)"
  [[ "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "core.version in quarantine.yaml is '${current}', not a version like 1.2.0"
  source="$(cu_pin_get source)"
  source="${source:-$CU_DEFAULT_SOURCE}"

  log "looking up releases on ${source}"
  local remote_tags names tag
  remote_tags="$(git ls-remote --tags "$source")" || die "could not list tags on ${source}"
  names="$(awk '{ print $2 }' <<< "$remote_tags" | grep -v '\^{}$' | sed 's#^refs/tags/##')"
  if [[ -n "$want" ]]; then
    tag="v${want#v}"
    [[ "$tag" =~ $CU_TAG_RE ]] || die "'${want}' is not a version like v1.3.0"
    grep -qxF "$tag" <<< "$names" \
      || die "${source} has no release ${tag}. Its newest: $(grep -E "$CU_TAG_RE" <<< "$names" | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 5 | sed 's/^/v/' | tr '\n' ' ')"
  else
    tag="$(cu_newest_tag <<< "$names" || true)"
    [[ -n "$tag" ]] || die "${source} has no releases (tags like v1.2.0)"
  fi

  local target="${tag#v}"
  if ! cu_version_gt "$target" "$current"; then
    if [[ -z "$want" ]]; then
      log "you are on ${current}; the newest release is ${tag}. Nothing to do."
      return 0
    fi
    die "you are on ${current}; ${tag} is not newer"
  fi

  local new="upgrade/core-${tag}" commit
  ! git rev-parse -q --verify "refs/heads/${new}" >/dev/null \
    || die "branch ${new} already exists. Switch to it, or delete it (git branch -D ${new}) and run this again."
  commit="$(awk -v r="refs/tags/${tag}" '
    $2 == r { plain = $1 }
    $2 == r "^{}" { peeled = $1 }
    END { print (peeled != "" ? peeled : plain) }' <<< "$remote_tags")"
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "could not read the commit of ${tag} on ${source}"

  # The release's changelog, for its "Do this by hand" notes. A throwaway
  # repo, so this one gets no objects or shallow marks from the core.
  local tmpgit notes_file
  tmpgit="$(mktemp -d)"
  notes_file="$(mktemp)"
  if git init -q --bare "$tmpgit" \
     && git -C "$tmpgit" fetch -q --depth 1 "$source" "refs/tags/${tag}" 2>/dev/null; then
    git -C "$tmpgit" show "FETCH_HEAD:CHANGELOG.md" > "$notes_file" 2>/dev/null || : > "$notes_file"
  fi
  rm -rf "$tmpgit"

  trap 'cu_interrupted "$new"' INT TERM HUP
  git checkout -q -b "$new" || cu_fail "$new" "could not make the branch ${new}."
  cu_pin_set version "$target" && cu_pin_set commit "$commit" \
    || cu_fail "$new" "could not change core.version and core.commit in quarantine.yaml. Nothing was changed: you are back on main."
  local slug changed=""
  slug="$(cu_github_slug "$source")"
  local leftovers=""
  if [[ -n "$slug" ]]; then
    changed="$(cu_pin_workflows "$slug" "$tag" "$commit")"
    leftovers="$(cu_pin_leftovers "$slug" "$tag" "$commit")"
  fi
  local f added=1
  git add quarantine.yaml || added=0
  while IFS= read -r f; do
    [[ -z "$f" ]] || git add -- "$f" || added=0
  done <<< "$changed"
  { (( added )) && git commit -q -m "Take platform ${tag}" >&2; } \
    || cu_fail "$new" "committing the new pin failed (see git's message above; a git hook can be the cause). Nothing was changed: you are back on main."
  trap - INT TERM HUP

  printf '\nOn the new branch %s: core.version %s and core.commit %s\n' "$new" "$target" "$commit"
  printf '(you were on %s) in quarantine.yaml' "$current"
  if [[ -n "$changed" ]]; then
    printf ', and %s in:\n%s\n' "$tag" "$(sed 's/^/  /' <<< "$changed")"
  elif [[ -n "$slug" ]]; then
    printf '. No workflow names %s/.github/workflows/...; check that yours call the same release.\n' "$slug"
  else
    printf '. %s is not on GitHub: change the release in your workflows yourself.\n' "$source"
  fi
  if [[ -n "$leftovers" ]]; then
    printf '\nThese lines still name another release of %s; change them to %s by hand:\n%s\n' \
      "$slug" "$tag" "$(sed 's/^/  /' <<< "$leftovers")"
  fi
  printf '\nDo this by hand, for every release from %s to %s, in order:\n\n' "$current" "$target"
  if [[ -s "$notes_file" ]]; then
    cu_by_hand_notes "$notes_file" "$current" "$target"
  else
    printf '(could not read CHANGELOG.md of %s: read the release notes)\n' "$tag"
  fi
  rm -f "$notes_file"
  cat <<NEXT

Next:
  1. Do every step above that applies to you.
  2. git push -u origin HEAD
  3. gh pr create --fill
  4. Merge it. That deploys dev; deploy prod by hand once dev looks right.

To drop this instead: git checkout main && git branch -D ${new}
NEXT
}
