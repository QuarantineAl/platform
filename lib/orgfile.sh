# shellcheck shell=bash
# lib/orgfile.sh — reads the core pin from the org's quarantine.yaml:
#
#   core:
#     version: 1.8.0          # no "v"
#     commit: <40 hex chars>
#     source: <git url>       # optional
#
# Needs lib/common.sh sourced first (die, yq_get).
#
#   org_core_version <org_root>   prints core.version
#   org_core_commit <org_root>    prints core.commit
#   org_core_source <org_root>    prints core.source, or the default
# Each dies with a clear message when a value is missing or invalid.

ORG_CORE_DEFAULT_SOURCE="https://github.com/QuarantineAl/platform.git"

org_core_version() {
  local v
  v="$(yq_get "$1/quarantine.yaml" '.core.version')"
  [[ -n "$v" ]] || die "$1/quarantine.yaml has no core.version"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "core.version '$v' in $1/quarantine.yaml must look like 1.8.0 (no 'v')"
  printf '%s\n' "$v"
}

org_core_commit() {
  local c
  c="$(yq_get "$1/quarantine.yaml" '.core.commit')"
  [[ -n "$c" ]] || die "$1/quarantine.yaml has no core.commit"
  [[ "$c" =~ ^[0-9a-f]{40}$ ]] \
    || die "core.commit '$c' in $1/quarantine.yaml must be 40 hex characters"
  printf '%s\n' "$c"
}

org_core_source() {
  local s
  s="$(yq_get "$1/quarantine.yaml" '.core.source')"
  printf '%s\n' "${s:-$ORG_CORE_DEFAULT_SOURCE}"
}
