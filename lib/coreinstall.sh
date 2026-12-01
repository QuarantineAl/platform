# shellcheck shell=bash
# lib/coreinstall.sh — core releases installed side by side on a server:
#
#   $QUARANTINE_ROOT/core/1.8.0/     one folder per release (a git clone)
#   $QUARANTINE_ROOT/core/current -> 1.8.0    the one in use
#
# QUARANTINE_ROOT defaults to /opt/quarantine (tests set their own).
# Needs lib/common.sh sourced first (log, warn, die, trap_add).
#
#   core_base                       prints $QUARANTINE_ROOT/core
#   core_current                    prints the version current points at
#   core_lock                       takes the deploy lock, or dies
#   core_run_unlocked <cmd...>      runs a command without the lock's fd
#   core_folder_ok <dir> <commit>   true when an existing folder can be used
#   core_fetch <src> <ver> <commit> <dest>   clone tag v<ver>, check commit
#   core_switch <ver>               repoint current, atomically
#   core_prune [keep] [protect...]  remove the oldest unused versions

CORE_VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'
CORE_LOCK_FD=""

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

# core_lock — one deploy at a time. Held until this process exits. Uses
# flock on core/.deploy.lock, or a lock folder where there is no flock.
core_lock() {
  local base
  base="$(core_base)"
  mkdir -p "$base"
  if command -v flock >/dev/null 2>&1; then
    exec {CORE_LOCK_FD}>"${base}/.deploy.lock"
    flock -n "$CORE_LOCK_FD" \
      || die "another deploy is running (lock: ${base}/.deploy.lock); wait for it to finish, then retry"
  else
    mkdir "${base}/.deploy.lock.d" 2>/dev/null \
      || die "another deploy is running (lock: ${base}/.deploy.lock.d; remove that folder if no deploy is running)"
    trap_add "rmdir $(printf '%q' "${base}/.deploy.lock.d") 2>/dev/null || true"
  fi
}

# core_run_unlocked <cmd...> — runs a command without the lock's file
# descriptor, so anything it leaves running cannot keep the lock held.
core_run_unlocked() {
  if [[ -n "$CORE_LOCK_FD" ]]; then
    "$@" {CORE_LOCK_FD}>&-
  else
    "$@"
  fi
}

# core_folder_ok <dir> <commit> — an existing core folder is used only if
# it is a git clone of its own, at <commit>, with no local changes.
# Otherwise it warns why and returns 1.
core_folder_ok() {
  local dir="$1" commit="$2" top="" head="" changes=""
  # 2>&1: on failure, keep git's own message to show it.
  if ! top="$(git -C "$dir" rev-parse --show-toplevel 2>&1)"; then
    if [[ "$top" == *"dubious ownership"* ]]; then
      warn "git refuses ${dir}: it is likely owned by another user than the one running deploy (git said: ${top}); fix its owner or remove it"
    else
      warn "${dir} is not a git clone of its own (git said: ${top}); remove it so deploy can fetch it again"
    fi
    return 1
  fi
  if [[ "$(cd -P "$top" && pwd)" != "$(cd -P "$dir" && pwd)" ]]; then
    warn "${dir} is not a git clone of its own (it is inside ${top}); remove it so deploy can fetch it again"
    return 1
  fi
  head="$(git -C "$dir" rev-parse -q --verify HEAD)" || head="no commit"
  if [[ "$head" != "$commit" ]]; then
    warn "${dir} is at ${head}, but the org pins ${commit}; remove that folder or fix the pin"
    return 1
  fi
  # A git status that fails is not "clean".
  if ! changes="$(git -C "$dir" status --porcelain)"; then
    warn "could not read git status of ${dir}; remove that folder so deploy can fetch it again"
    return 1
  fi
  if [[ -n "$changes" ]]; then
    warn "${dir} has local changes; remove that folder so deploy can fetch it again"
    return 1
  fi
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
  # Never mv onto an existing folder: mv would put the clone inside it.
  if [[ -e "$dest" ]]; then
    warn "core_fetch: ${dest} appeared while fetching; discarding this copy"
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
  local version="$1" base tmp err=""
  base="$(core_base)"
  [[ -d "${base}/${version}" && ! -L "${base}/${version}" ]] \
    || { warn "core_switch: no folder ${base}/${version}"; return 1; }
  tmp="${base}/.current.tmp.$$"
  rm -f "$tmp"
  # Relative target, so the link names the version folder next to it.
  ln -sfn "$version" "$tmp" || return 1
  # A plain mv onto a link to a folder would move INTO that folder. GNU
  # mv -T and BSD (macOS) mv -h both rename over the link itself. BSD mv
  # has no -T: it says "illegal option" and does nothing, and only then we
  # try -h. Any other -T error is a real one and is shown as is.
  if ! err="$(mv -T "$tmp" "${base}/current" 2>&1)"; then
    if [[ "$err" != *option* ]] || ! mv -h "$tmp" "${base}/current"; then
      rm -f "$tmp"
      warn "core_switch: could not rename ${tmp} to ${base}/current: ${err}"
      return 1
    fi
  fi
}

# core_prune [keep] [protect...] — removes the oldest version folders until
# <keep> (default 2) are left. Never removes the one current points at or
# any <protect> version (e.g. the one just switched from, for a rollback).
# Also removes .fetch-* folders left by a run that was killed, so call it
# only while holding core_lock. Returns 1 if anything could not be removed.
core_prune() {
  local keep="${1:-2}" base cur v p rc=0
  [[ $# -gt 0 ]] && shift
  local -a protect=("$@") kept=() others=()
  base="$(core_base)"
  cur="$(core_current)"
  [[ -n "$cur" ]] && protect+=("$cur")
  [[ -d "$base" ]] || return 0

  for p in "$base"/.fetch-*; do
    [[ -d "$p" ]] || continue
    log "removing leftover $(basename "$p")"
    rm -rf "$p" || { warn "could not remove ${p}"; rc=1; }
  done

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
      rm -rf "${base:?}/${v}" || { warn "could not remove ${base}/${v}"; rc=1; }
    fi
  done
  return "$rc"
}
