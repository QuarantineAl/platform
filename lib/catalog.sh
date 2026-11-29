# shellcheck shell=bash
# lib/catalog.sh — where the list of apps comes from.
#
# Apps are listed in catalog.yaml (shared apps) and, optionally, in
# catalog.org.yaml (this organization's own apps, same format). The two files
# can live in different folders: catalog.yaml in the core root (where the CLI
# itself lives), catalog.org.yaml in the org root (the configured repo). When
# only a core root is given, both files are read from it. Everything that
# reads the catalog asks catalog_file for the path instead of building
# "<root>/catalog.yaml" itself.
#
# Needs lib/common.sh (die, trap_add) sourced first.
#
#   catalog_init <core_root> [org_root]
#                             call once per run, in the main shell (not in
#                             $(...)). Works out the path, exports it as
#                             QUARANTINE_CATALOG_FILE so child processes
#                             (provisioners) reuse it, and removes a merged
#                             temp file when the shell exits.
#   catalog_file <core_root> [org_root]
#                             prints the path to read. Reuses
#                             QUARANTINE_CATALOG_FILE when it is set.
#   catalog_core_path <core_root> / catalog_org_path <org_root>
#                             the two source files, for code that writes them.

catalog_core_path() { printf '%s\n' "${1}/catalog.yaml"; }
catalog_org_path() { printf '%s\n' "${1}/catalog.org.yaml"; }

# _catalog_org_count <file> — number of apps in an org catalog (0 if empty).
_catalog_org_count() {
  local n kind
  kind="$(yq eval '(.apps // []) | type' "$1")" || die "failed to read $1 — check for syntax errors"
  [[ "$kind" == "!!seq" ]] || die "'apps' in $1 must be a list"
  n="$(yq eval '(.apps // []) | length' "$1")" || die "failed to read $1 — check for syntax errors"
  printf '%s\n' "${n:-0}"
}

# _catalog_resolve <core_root> [org_root] — prints the path to use. With no org apps
# that is catalog.yaml itself; otherwise a new temp file holding both lists
# (the caller owns its cleanup).
_catalog_resolve() {
  local core_root="$1" org_root="${2:-$1}"
  local core org count dup merged
  core="$(catalog_core_path "$core_root")"
  org="$(catalog_org_path "$org_root")"

  count=0
  if [[ -f "$org" ]]; then
    count="$(_catalog_org_count "$org")" || exit 1
  fi
  if [[ "$count" == "0" ]]; then
    printf '%s\n' "$core"
    return 0
  fi

  # The same name in both files is a mistake, not an override.
  dup="$(
    {
      yq eval '.apps[].name' "$core" | sort -u
      yq eval '.apps[].name' "$org" | sort -u
    } | sort | uniq -d | head -n 1
  )" || die "failed to read the catalog files — check for syntax errors"
  [[ -z "$dup" ]] || die "app '${dup}' is in both catalog.yaml and catalog.org.yaml"

  # Core apps first, then org apps. Other top-level keys come from catalog.yaml.
  merged="$(mktemp "${TMPDIR:-/tmp}/quarantine-catalog.XXXXXX")" || die "could not create a temp file for the catalog"
  if ! QUARANTINE_ORG_CATALOG="$org" yq eval \
      '.apps = ((.apps // []) + (load(strenv(QUARANTINE_ORG_CATALOG)).apps // []))' \
      "$core" > "$merged"; then
    rm -f "$merged"
    die "failed to merge catalog.yaml and catalog.org.yaml"
  fi
  printf '%s\n' "$merged"
}

catalog_init() {
  local core_root="$1" org_root="${2:-$1}" path
  # Started by the CLI: the parent already did this and owns the file.
  if [[ -n "${QUARANTINE_CATALOG_FILE:-}" && -f "$QUARANTINE_CATALOG_FILE" ]]; then
    return 0
  fi
  path="$(_catalog_resolve "$core_root" "$org_root")" || exit 1
  if [[ "$path" != "$(catalog_core_path "$core_root")" ]]; then
    trap_add "rm -f '${path}'"
  fi
  QUARANTINE_CATALOG_FILE="$path"
  export QUARANTINE_CATALOG_FILE
}

# catalog_release <core_root> — removes a merged temp file and unsets
# QUARANTINE_CATALOG_FILE. Call before `exec`: exec skips EXIT traps, and the
# new process must not reuse a catalog merged from the old checkout.
catalog_release() {
  local core_root="$1"
  if [[ -n "${QUARANTINE_CATALOG_FILE:-}" && "$QUARANTINE_CATALOG_FILE" != "$(catalog_core_path "$core_root")" ]]; then
    rm -f "$QUARANTINE_CATALOG_FILE"
  fi
  unset QUARANTINE_CATALOG_FILE
}

catalog_file() {
  local core_root="$1" org_root="${2:-$1}"
  if [[ -n "${QUARANTINE_CATALOG_FILE:-}" && -f "$QUARANTINE_CATALOG_FILE" ]]; then
    printf '%s\n' "$QUARANTINE_CATALOG_FILE"
    return 0
  fi
  if (( BASH_SUBSHELL == 0 )); then
    catalog_init "$core_root" "$org_root"
    printf '%s\n' "$QUARANTINE_CATALOG_FILE"
    return 0
  fi
  # Inside $(...) without catalog_init: nothing here can clean up a merged
  # temp file (an EXIT trap would delete it before the caller reads it), so
  # it is left in TMPDIR. Call catalog_init first to avoid that.
  _catalog_resolve "$core_root" "$org_root"
}
