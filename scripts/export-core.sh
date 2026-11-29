#!/usr/bin/env bash
# scripts/export-core.sh — write the public core tree to a folder.
#
# Usage: scripts/export-core.sh [--skip <path>]... <dest_dir>
#
# Writes the committed tree of HEAD to <dest_dir> (which must not exist, or
# be empty), without the paths listed in scripts/org-paths.txt. Then adds
# empty extensions/ and apps/first-party/ folders (a .gitkeep each) and a
# .sops.yaml with no keys (from scripts/core-files/sops.yaml).
#
# Only committed files are exported (git archive), so untracked or ignored
# files such as a decrypted .env or a key can never end up in the core.
# Uncommitted edits are left out too; the script warns when there are any.
#
# Ends by running scripts/check-core-tree.sh on the result, with
# extensions/core-export-denylist.txt when it exists, and exits with its
# status. Each --skip is passed on to the check (see check-core-tree.sh).

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -P "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"

die() {
  echo "export-core: $*" >&2
  exit 2
}

usage="usage: export-core.sh [--skip <path>]... <dest_dir>"
skip_args=()
while [[ "${1:-}" == "--skip" ]]; do
  [[ $# -ge 2 && -n "$2" ]] || die "$usage"
  # Same rule as the check, here so a bad one stops before anything is written.
  case "${2%/}" in
    "" | . | /* | .. | ../* | */.. | */../*) die "bad --skip path: $2" ;;
  esac
  skip_args+=(--skip "$2")
  shift 2
done
[[ $# -eq 1 && -n "$1" ]] || die "$usage"
dest="$1"

[[ "$(git -C "$REPO_ROOT" rev-parse --show-toplevel 2>/dev/null)" == "$REPO_ROOT" ]] \
  || die "$REPO_ROOT is not a git checkout"

# Read and check the path list before writing anything, so a bad line can
# not leave a half-cleaned tree behind. Same format as check-core-tree.sh
# reads: # comments and blank lines skipped, spaces trimmed.
org_paths=()
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%%#*}"
  line="${line//$'\r'/}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [[ -n "$line" ]] || continue
  p="${line%/}"
  case "$p" in
    /* | .. | ../* | */.. | */../*) die "bad path in org-paths.txt: $p" ;;
  esac
  org_paths+=("$p")
done < "$SCRIPT_DIR/org-paths.txt"

if [[ -e "$dest" || -L "$dest" ]]; then
  [[ -d "$dest" ]] || die "$dest exists and is not a folder"
  [[ -z "$(ls -A -- "$dest")" ]] || die "$dest is not empty"
fi
mkdir -p -- "$dest"
dest="$(cd -P -- "$dest" && pwd)"

if [[ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]]; then
  echo "export-core: warning: the working tree has uncommitted changes." >&2
  echo "export-core: they are NOT exported; only the committed files of HEAD are ($(git -C "$REPO_ROOT" rev-parse --short HEAD))." >&2
fi

git -C "$REPO_ROOT" archive HEAD | tar -x -C "$dest"

for p in "${org_paths[@]}"; do
  rm -rf "${dest:?}/$p"
done

mkdir -p "$dest/extensions" "$dest/apps/first-party"
touch "$dest/extensions/.gitkeep" "$dest/apps/first-party/.gitkeep"
cp "$SCRIPT_DIR/core-files/sops.yaml" "$dest/.sops.yaml"

echo "export-core: wrote the core tree to $dest; checking it now" >&2

check_args=("${skip_args[@]}" "$dest")
denylist="$REPO_ROOT/extensions/core-export-denylist.txt"
[[ -f "$denylist" ]] && check_args+=("$denylist")
exec bash "$SCRIPT_DIR/check-core-tree.sh" "${check_args[@]}"
