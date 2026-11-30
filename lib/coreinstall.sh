# shellcheck shell=bash
# lib/coreinstall.sh — core releases installed side by side on a server:
#
#   $QUARANTINE_ROOT/core/1.8.0/     one folder per release (a git clone)
#   $QUARANTINE_ROOT/core/current -> 1.8.0    the one in use
#
# QUARANTINE_ROOT defaults to /opt/quarantine (tests set their own).
# Needs lib/common.sh sourced first (log, warn).
#
#   core_base                       prints $QUARANTINE_ROOT/core
#   core_current                    prints the version current points at
#   core_fetch <src> <ver> <commit> <dest>   clone tag v<ver>, check commit
#   core_switch <ver>               repoint current, atomically
#   core_prune [keep] [protect...]  remove the oldest unused versions

CORE_VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'

core_base() {
  printf '%s/core\n' "${QUARANTINE_ROOT:-/opt/quarantine}"
}

# core_current — the version core/current points at, or nothing.
core_current() {
  local link
  link="$(core_base)/current"
  [[ -L "$link" ]] || return 0
  basename "$(readlink "$link")"
}

# core_fetch <source> <version> <commit> <dest_dir> — shallow-clones tag
# v<version> into a temporary folder next to <dest_dir>, checks that it is
# <commit>, then moves it into place. On any failure the temporary folder
# is removed and it returns 1.
core_fetch() {
  local src="$1" version="$2" commit="$3" dest="$4" parent tmp head
  [[ ! -e "$dest" ]] || { warn "core_fetch: ${dest} already exists"; return 1; }
  parent="$(dirname "$dest")"
  mkdir -p "$parent" || return 1
  # Same parent folder, so the final mv is a rename on one filesystem.
  tmp="$(mktemp -d "${parent}/.fetch-${version}.XXXXXX")" || return 1
  if ! git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v${version}" "$src" "$tmp" >&2; then
    warn "could not fetch tag v${version} from ${src}"
    rm -rf "$tmp"
    return 1
  fi
  head="$(git -C "$tmp" rev-parse HEAD)"
  if [[ "$head" != "$commit" ]]; then
    warn "tag v${version} at ${src} is commit ${head}, but the org pins ${commit}; refusing (was the tag moved?)"
    rm -rf "$tmp"
    return 1
  fi
  if ! mv "$tmp" "$dest"; then
    rm -rf "$tmp"
    return 1
  fi
}

# core_switch <version> — points core/current at core/<version>. Makes a new
# link under a temporary name, then renames it over current: a rename is
# atomic, so current is never missing or half-written.
core_switch() {
  local version="$1" base tmp
  base="$(core_base)"
  [[ -d "${base}/${version}" && ! -L "${base}/${version}" ]] \
    || { warn "core_switch: no folder ${base}/${version}"; return 1; }
  tmp="${base}/.current.tmp.$$"
  rm -f "$tmp"
  # Relative target, so the link names the version folder next to it.
  ln -sfn "$version" "$tmp" || return 1
  # mv onto a link to a folder would move INTO that folder. GNU mv -T and
  # BSD (macOS) mv -h both rename over the link itself instead.
  if mv --help 2>/dev/null | grep -q -- '--no-target-directory'; then
    mv -T "$tmp" "${base}/current"
  else
    mv -h "$tmp" "${base}/current"
  fi || { rm -f "$tmp"; return 1; }
}

# core_prune [keep] [protect...] — removes the oldest version folders until
# <keep> (default 2) are left. Never removes the one current points at or
# any <protect> version (e.g. the one just switched from, for a rollback).
core_prune() {
  local keep="${1:-2}" base cur v p
  [[ $# -gt 0 ]] && shift
  local -a protect=("$@") kept=() others=()
  base="$(core_base)"
  cur="$(core_current)"
  [[ -n "$cur" ]] && protect+=("$cur")
  [[ -d "$base" ]] || return 0

  # Version folders, newest first.
  while IFS= read -r v; do
    [[ -n "$v" ]] || continue
    for p in "${protect[@]}"; do
      [[ "$v" == "$p" ]] && { kept+=("$v"); continue 2; }
    done
    others+=("$v")
  done < <(
    for v in "$base"/*; do
      v="$(basename "$v")"
      [[ "$v" =~ $CORE_VERSION_RE && -d "${base}/${v}" && ! -L "${base}/${v}" ]] && echo "$v"
    done | sort -t. -k1,1nr -k2,2nr -k3,3nr
  )

  for v in "${others[@]}"; do
    if (( ${#kept[@]} < keep )); then
      kept+=("$v")
    else
      log "removing old core ${v}"
      rm -rf "${base:?}/${v}"
    fi
  done
}
