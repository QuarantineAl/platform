#!/usr/bin/env bash
# scripts/check-core-tree.sh — check that a core tree holds nothing of ours.
#
# Usage: scripts/check-core-tree.sh [--skip <path>]... <dir> [<denylist_file>]
#
# Fails (exit 1) and prints "file:line: reason" for each hit when <dir> has:
#   - a path from scripts/org-paths.txt, except the three files the export
#     adds: .sops.yaml, extensions/.gitkeep, apps/first-party/.gitkeep
#   - a .sops.yaml that is not the core one (scripts/core-files/sops.yaml)
#   - an encrypted sops value, or sops metadata, in any file
#   - an age public key, an age secret key, or a private key block
#   - a file named *.sops.yaml, *.sops.yml, *.sops.env or *.sops.json
#   - a word from <denylist_file> (one per line, # comments allowed),
#     as a whole word in any case, in file content or in a file or folder
#     name (or where a symlink points). Only letters and digits count as
#     part of a word, so "name-ai" and "NAME_URL" both match "name", but
#     "names" does not.
# The content checks catch a file of ours even when nobody added its path
# to org-paths.txt. A .git folder is not scanned. Binary files are checked
# for secrets but not for names (random bytes would match short names).
# --skip <path> (a file or folder, relative to <dir>) leaves our names
# under that path unchecked; every other check still covers it. It is for
# pages that are known to still name our apps and are being rewritten.
# The matched text is never printed. Exit 2 on bad usage, or when a search
# itself fails (so a broken search never passes as clean).

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

die() {
  echo "check-core-tree: $*" >&2
  exit 2
}

usage="usage: check-core-tree.sh [--skip <path>]... <dir> [<denylist_file>]"
skips=()
while [[ "${1:-}" == "--skip" ]]; do
  [[ $# -ge 2 && -n "$2" ]] || die "$usage"
  s="${2%/}"
  case "$s" in
    "" | . | /* | .. | ../* | */.. | */../*) die "bad --skip path: $2" ;;
  esac
  skips+=("$s")
  shift 2
done
[[ $# -ge 1 && $# -le 2 ]] || die "$usage"
dir="$1"
denylist="${2:-}"
[[ -d "$dir" ]] || die "not a folder: $dir"
[[ -z "$denylist" || -f "$denylist" ]] || die "denylist not found: $denylist"
dir="$(cd -P "$dir" && pwd)"

# The files the export adds on purpose, inside organization paths.
allowed=(.sops.yaml extensions/.gitkeep apps/first-party/.gitkeep)

hits=0
hit() {
  echo "$1"
  hits=$((hits + 1))
}

is_allowed() {
  local a
  for a in "${allowed[@]}"; do
    [[ "$1" == "$a" ]] && return 0
  done
  return 1
}

# is_skipped <relative path>: true when it is a --skip path or under one.
is_skipped() {
  local s
  for s in "${skips[@]}"; do
    [[ "$1" == "$s" || "$1" == "$s/"* ]] && return 0
  done
  return 1
}

# read_list <file>: print the entries of a list file, without comments,
# blank lines or surrounding spaces.
read_list() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line//$'\r'/}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] && printf '%s\n' "$line"
  done < "$1"
}

# 1. Organization paths.
while IFS= read -r p; do
  p="${p%/}"
  case "$p" in
    /* | .. | ../* | */.. | */../*) die "bad path in org-paths.txt: $p" ;;
  esac
  [[ -e "$dir/$p" || -L "$dir/$p" ]] || continue
  # A path that holds one of the allowed files may hold only that file.
  has_allowed=0
  for a in "${allowed[@]}"; do
    [[ "$a" == "$p" || "$a" == "$p/"* ]] && has_allowed=1
  done
  if [[ "$has_allowed" -eq 0 ]]; then
    hit "$p: organization path"
    continue
  fi
  while IFS= read -r -d '' f; do
    rel="${f#"$dir"/}"
    is_allowed "$rel" || hit "$rel: organization path"
  done < <(find "$dir/$p" ! -type d -print0)
done < <(read_list "$SCRIPT_DIR/org-paths.txt")

# The one allowed .sops.yaml is the core file, which has no rules.
if [[ -e "$dir/.sops.yaml" || -L "$dir/.sops.yaml" ]] \
  && ! cmp -s "$dir/.sops.yaml" "$SCRIPT_DIR/core-files/sops.yaml"; then
  hit ".sops.yaml: not the core file (scripts/core-files/sops.yaml)"
fi

# 2. Secret file names, in any case. The root .sops.yaml is the sops
# config, checked above.
while IFS= read -r -d '' f; do
  rel="${f#"$dir"/}"
  [[ "$rel" == ".sops.yaml" ]] && continue
  hit "$rel: encrypted secrets file"
done < <(find "$dir" -path "$dir/.git" -prune -o ! -type d \( -iname '*.sops.yaml' -o -iname '*.sops.yml' \
  -o -iname '*.sops.env' -o -iname '*.sops.json' \) -print0)

# grep_hits [--skippable] <reason> <grep options...>: one hit per matching
# file:line. Paths are relative to <dir>. With --skippable, hits under a
# --skip path are dropped. Only file:line leaves grep (cut), so the
# matched text, maybe a key, never ends up in a log. grep exits 1 when
# nothing matches; anything above that is a failed search, not a pass.
grep_hits() {
  local skippable=0 reason out status=0 loc
  if [[ "$1" == "--skippable" ]]; then skippable=1; shift; fi
  reason="$1"
  shift
  out="$(cd "$dir" && grep -rnE --exclude-dir=.git "$@" . | cut -d: -f1,2)" || status=$?
  [[ "$status" -le 1 ]] || die "search for '$reason' failed (grep exit $status)"
  while IFS= read -r loc; do
    [[ -n "$loc" ]] || continue
    loc="${loc#./}"
    if (( skippable )) && is_skipped "${loc%:*}"; then continue; fi
    hit "$loc: $reason"
  done <<< "$out"
}

# 3. Encrypted values and sops metadata (YAML, dotenv and JSON files).
# -a: binary files too. The patterns are written so this file does not
# match itself.
grep_hits "encrypted sops value" -a -e 'ENC\['
grep_hits "sops metadata" -a -e '^sops:' -e '^sops_(mac|version|lastmodified)=' -e '"sops"[[:space:]]*:'

# 4. Keys: age public and secret keys, and PEM/OpenSSH private keys.
grep_hits "age public key" -a -e 'age1[0-9a-z]{58}'
grep_hits "age secret key" -a -i -e 'AGE-SECRET-KEY-1[0-9a-z]{58}'
grep_hits "private key" -a -e '-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY'

# 5. Our names, in text files (-I skips binary ones) and in path names.
if [[ -n "$denylist" ]]; then
  words=()
  regexes=()
  while IFS= read -r word; do
    # Escape regex characters, then require a non-letter, non-digit (or the
    # line edge) on both sides.
    esc="$(printf '%s' "$word" | sed 's/[][\.*^$+?(){}|/]/\\&/g')"
    words+=("$word")
    regexes+=("(^|[^[:alnum:]])${esc}([^[:alnum:]]|\$)")
  done < <(read_list "$denylist")
  for i in "${!words[@]}"; do
    grep_hits --skippable "organization name '${words[$i]}'" -I -i -e "${regexes[$i]}"
  done
  # A file or folder named after one of our apps, or a symlink that points
  # to such a name.
  shopt -s nocasematch
  while IFS= read -r -d '' f; do
    rel="${f#"$dir"/}"
    is_skipped "$rel" && continue
    name="$rel"
    [[ -L "$f" ]] && name+=" -> $(readlink "$f")"
    for i in "${!words[@]}"; do
      if [[ "$name" =~ ${regexes[$i]} ]]; then
        hit "$rel: organization name '${words[$i]}' in a path"
        break
      fi
    done
  done < <(find "$dir" -mindepth 1 -path "$dir/.git" -prune -o -print0)
  shopt -u nocasematch
fi

if [[ "$hits" -gt 0 ]]; then
  echo "check-core-tree: $hits problem(s) found in $dir" >&2
  exit 1
fi
echo "check-core-tree: $dir holds nothing of ours" >&2
