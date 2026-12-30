#!/usr/bin/env bash
# Tests for lib/catalog.sh: catalog.yaml plus an optional catalog.org.yaml.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/../lib/common.sh"
source "$(dirname "$0")/../lib/catalog.sh"

# On-demand merges inside $(...) leave their temp file in TMPDIR; keep it
# inside the harness dir so it is removed with the test.
export TMPDIR="$HARNESS_TMP"

repo="$(mk_repo)"
printf 'apps:\n  - name: garage\n' > "$repo/catalog.yaml"

unset QUARANTINE_CATALOG_FILE
assert_eq "$repo/catalog.yaml" "$(catalog_file "$repo")" "no org file: core catalog is used as is"

: > "$repo/catalog.org.yaml"
unset QUARANTINE_CATALOG_FILE
assert_eq "$repo/catalog.yaml" "$(catalog_file "$repo")" "empty org file counts as no org apps"

printf 'apps:\n' > "$repo/catalog.org.yaml"
unset QUARANTINE_CATALOG_FILE
assert_eq "$repo/catalog.yaml" "$(catalog_file "$repo")" "org file with no apps counts as no org apps"

printf 'apps: []\n' > "$repo/catalog.org.yaml"
unset QUARANTINE_CATALOG_FILE
assert_eq "$repo/catalog.yaml" "$(catalog_file "$repo")" "org file with apps: [] counts as no org apps"

printf 'apps:\n  - name: billing\n    needs_oidc: true\n' > "$repo/catalog.org.yaml"
unset QUARANTINE_CATALOG_FILE
merged="$(catalog_file "$repo")"
assert_eq "garage billing" "$(yq '.apps[].name' "$merged" | xargs)" "core apps first, then org apps"
assert_eq "true" "$(yq '.apps[] | select(.name == "billing") | .needs_oidc' "$merged")" "org fields survive the merge"

# catalog_init (what the CLI does once per run): exports the merged path,
# later catalog_file calls reuse it, and it is removed when the shell exits.
# Run in a subshell so its EXIT hook does not replace the harness's own.
unset QUARANTINE_CATALOG_FILE
inited="$(
  catalog_init "$repo"
  assert_eq "$QUARANTINE_CATALOG_FILE" "$(catalog_file "$repo")" "catalog_file reuses the exported file"
  assert_eq "garage billing" "$(yq '.apps[].name' "$QUARANTINE_CATALOG_FILE" | xargs)" "init merges both files"
  # A child process (a provisioner) sees the same file.
  assert_eq "$QUARANTINE_CATALOG_FILE" "$(bash -c 'printf %s "$QUARANTINE_CATALOG_FILE"')" "child processes inherit the path"
  printf '%s' "$QUARANTINE_CATALOG_FILE"
)"
[ -n "$inited" ] || fail "catalog_init set no path"
[ ! -e "$inited" ] || fail "merged file is removed when the CLI exits"

# catalog_release (before `quarantine upgrade` re-execs): the merged file is
# gone and the next catalog_init merges again instead of reusing it.
unset QUARANTINE_CATALOG_FILE
(
  catalog_init "$repo"
  old="$QUARANTINE_CATALOG_FILE"
  catalog_release "$repo"
  [ ! -e "$old" ] || fail "catalog_release removes the merged file"
  [ -z "${QUARANTINE_CATALOG_FILE:-}" ] || fail "catalog_release unsets QUARANTINE_CATALOG_FILE"
)
# ...but never removes catalog.yaml itself.
printf 'apps: []\n' > "$repo/catalog.org.yaml"
( catalog_init "$repo"; catalog_release "$repo" )
[ -e "$repo/catalog.yaml" ] || fail "catalog_release keeps catalog.yaml"

# A broken org file stops the run instead of being ignored.
printf 'apps: [\n' > "$repo/catalog.org.yaml"
unset QUARANTINE_CATALOG_FILE
assert_fails "invalid YAML in the org file is an error" catalog_file "$repo"
printf 'apps: billing\n' > "$repo/catalog.org.yaml"
assert_fails "org apps that are not a list is an error" catalog_file "$repo"
printf 'apps:\n  billing: {}\n' > "$repo/catalog.org.yaml"
assert_fails "org apps given as a map is an error" catalog_file "$repo"

printf 'apps:\n  - name: garage\n' > "$repo/catalog.org.yaml"
unset QUARANTINE_CATALOG_FILE
assert_fails "duplicate app name is an error" catalog_file "$repo"
assert_fails "duplicate app name is an error in catalog_init" catalog_init "$repo"
out="$( (catalog_file "$repo") 2>&1 || true)"
assert_contains "$out" "garage" "the error names the app"
assert_contains "$out" "catalog.org.yaml" "the error names both files"

# Two folders: core apps from one, org apps from the other.
core="$(mk_repo)"; org="$(mktemp -d "$HARNESS_TMP/org.XXXXXX")"
printf 'apps:\n  - name: wiki\n' > "$core/catalog.yaml"
printf 'apps:\n  - name: shop\n' > "$org/catalog.org.yaml"
assert_eq "wiki shop" "$(unset QUARANTINE_CATALOG_FILE; yq '.apps[].name' "$(_catalog_resolve "$core" "$org")" | xargs)" "core and org catalogs from two folders"
# An org catalog left in the core folder is ignored when an org root is given.
printf 'apps:\n  - name: stray\n' > "$core/catalog.org.yaml"
assert_eq "wiki shop" "$(unset QUARANTINE_CATALOG_FILE; yq '.apps[].name' "$(_catalog_resolve "$core" "$org")" | xargs)" "the core folder's catalog.org.yaml is not read"
# One argument still means one folder (old callers).
assert_eq "wiki stray" "$(unset QUARANTINE_CATALOG_FILE; yq '.apps[].name' "$(_catalog_resolve "$core")" | xargs)" "one root reads both files from it"
# The same app in both folders is still an error.
printf 'apps:\n  - name: wiki\n' > "$org/catalog.org.yaml"
assert_fails "an app in both catalogs fails across folders" _catalog_resolve "$core" "$org"

# The real repo: catalog.yaml holds only the shared apps and the template
# includes no organization app. Checks that name an organization's own apps
# belong in its extensions/tests/.
core="$(yq '.apps[].name' catalog.yaml | sort | xargs)"
assert_eq "garage garage-ui listmonk n8n notify panel panel-agent portainer searxng uptime-kuma vaultwarden vpn-ui" "$core" "core catalog holds only shared apps"
assert_eq "0" "$(grep -c 'first-party' environments/_template/compose.yaml)" "template includes no organization app"
