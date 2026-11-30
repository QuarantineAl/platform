#!/usr/bin/env bash
# The org's quarantine.yaml pins one core release (core.version, core.commit,
# core.source). The server config may name the org folder with org: (repo:
# still works).
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$root/lib/common.sh"
# shellcheck source=../lib/orgfile.sh
source "$root/lib/orgfile.sh"

good=0123456789abcdef0123456789abcdef01234567
org="$HARNESS_TMP/qualisoft"
mkdir -p "$org"
write_org() { printf 'schema: 1\ncore:\n  version: %s\n  commit: %s\n%s' "$1" "$2" "${3:-}" > "$org/quarantine.yaml"; }

# reads_version_and_commit
write_org 1.8.0 "$good"
assert_eq "1.8.0" "$(org_core_version "$org")" "reads the version"
assert_eq "$good" "$(org_core_commit "$org")" "reads the commit"

# rejects_short_commit
write_org 1.8.0 0123abc
assert_fails "a short commit is rejected" bash -c 'source "$1/lib/common.sh"; source "$1/lib/orgfile.sh"; org_core_commit "$2"' _ "$root" "$org"

# rejects_v_prefix
write_org v1.8.0 "$good"
assert_fails "v1.8.0 is rejected" bash -c 'source "$1/lib/common.sh"; source "$1/lib/orgfile.sh"; org_core_version "$2"' _ "$root" "$org"

# missing pin
printf 'schema: 1\n' > "$org/quarantine.yaml"
assert_fails "a missing pin is rejected" bash -c 'source "$1/lib/common.sh"; source "$1/lib/orgfile.sh"; org_core_version "$2"' _ "$root" "$org"

# source_defaults_to_core
write_org 1.8.0 "$good"
assert_eq "https://github.com/QuarantineAl/platform.git" "$(org_core_source "$org")" "source has a default"
printf 'schema: 1\ncore:\n  version: 1.8.0\n  commit: %s\n  source: https://example.test/core.git\n' "$good" > "$org/quarantine.yaml"
assert_eq "https://example.test/core.git" "$(org_core_source "$org")" "source can be set"

# Server config: org: and repo: both set QUARANTINE_REPO.
core="$(cd -P "$HARNESS_TMP" && pwd)/core"
mkdir -p "$core/bin" "$core/lib" "$core/provisioners" "$org/environments/dev" "$org/extensions/commands"
cp "$root/bin/quarantine" "$core/bin/"
cp "$root"/lib/*.sh "$core/lib/"
cp "$root"/provisioners/*.sh "$core/provisioners/"
printf '9.9.9\n' > "$core/VERSION"
printf 'apps: []\n' > "$core/catalog.yaml"
printf 'apps: []\n' > "$org/environments/dev/manifest.yaml"
# shellcheck disable=SC2016 # expanded when the extension runs
echo 'echo "org=$QUARANTINE_REPO"' > "$org/extensions/commands/where.sh"
export QUARANTINE_CONFIG_FILE="$HARNESS_TMP/server.yaml"

# config_org_key_sets_QUARANTINE_REPO
printf 'org: %s\nenv: dev\ndomain: example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"
assert_contains "$("$core/bin/quarantine" where 2>&1)" "org=$org" "org: sets QUARANTINE_REPO"

# config_repo_key_still_works
printf 'repo: %s\nenv: dev\ndomain: example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"
assert_contains "$("$core/bin/quarantine" where 2>&1)" "org=$org" "repo: still sets QUARANTINE_REPO"
