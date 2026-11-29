#!/usr/bin/env bash
# The CLI reads core files (lib/, provisioners/, catalog.yaml, VERSION) from
# the folder it lives in, and org files (environments/, catalog.org.yaml,
# extensions/) from the configured repo. Here the two are separate folders,
# and the CLI is reached through a symlink, as install.sh sets it up.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

# cd -P: the CLI resolves symlinks, and macOS temp folders are behind one.
base="$(cd -P "$HARNESS_TMP" && pwd)"
core="$base/core"
org="$base/org"

mkdir -p "$core/bin" "$core/lib" "$core/provisioners" "$core/extensions/commands"
cp "$root/bin/quarantine" "$core/bin/"
cp "$root"/lib/*.sh "$core/lib/"
cp "$root"/provisioners/*.sh "$core/provisioners/"
printf '9.9.9\n' > "$core/VERSION"
printf 'apps:\n  - name: wiki\n' > "$core/catalog.yaml"
echo 'echo STRAY' > "$core/extensions/commands/stray.sh"

mkdir -p "$org/environments/dev" "$org/extensions/commands"
printf 'apps: []\n' > "$org/environments/dev/manifest.yaml"
printf 'apps:\n  - name: shop\n' > "$org/catalog.org.yaml"
# shellcheck disable=SC2016 # expanded when the extension runs
echo 'echo "core=$QUARANTINE_CORE org=$QUARANTINE_REPO apps=$(yq ".apps[].name" "$QUARANTINE_CATALOG_FILE" | xargs)"' \
  > "$org/extensions/commands/hello.sh"

export QUARANTINE_CONFIG_FILE="$base/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"

mkdir -p "$base/bin"
link="$base/bin/quarantine"
ln -s "$core/bin/quarantine" "$link"

out="$("$link" hello)"
assert_contains "$out" "core=$core" "QUARANTINE_CORE is the core folder, also through a symlink"
assert_contains "$out" "org=$org" "QUARANTINE_REPO is the org folder"
assert_contains "$out" "apps=wiki shop" "the catalog merges both folders"
assert_fails "an extension in the core folder is not an org command" "$link" stray
assert_contains "$("$link" version)" "9.9.9" "version reads the core's VERSION"
assert_fails "upgrade refuses a separated layout" "$link" upgrade
up="$("$link" upgrade 2>&1 || true)"
assert_contains "$up" "is not the same checkout as this CLI's own location" "upgrade says why it refuses"
# init checks --org-dir before it writes anything, so this is safe to run.
ini="$("$link" init --org-dir "$base/no-such-folder" 2>&1 || true)"
assert_contains "$ini" "--org-dir not found" "init --org-dir fails on a missing folder"
[[ ! -e "$base/no-such-folder" ]] || fail "init must not create a missing --org-dir"
# No config yet: help works, unknown commands fail cleanly.
QUARANTINE_CONFIG_FILE="$HARNESS_TMP/none.yaml" "$link" --help >/dev/null || fail "help works without a config"
# The CLI prints "unknown command: nope" today; match without case so a
# reworded message does not break this test.
nope="$(QUARANTINE_CONFIG_FILE="$HARNESS_TMP/none.yaml" "$link" nope 2>&1)"
assert_contains "$(tr '[:upper:]' '[:lower:]' <<< "$nope")" "unknown command" "unknown command without a config"

# Today's layout: one folder holds both. Nothing may change there.
mkdir -p "$org/bin" "$org/lib" "$org/provisioners"
cp "$root/bin/quarantine" "$org/bin/"
cp "$root"/lib/*.sh "$org/lib/"
cp "$root"/provisioners/*.sh "$org/provisioners/"
printf 'apps:\n  - name: wiki\n' > "$org/catalog.yaml"
out="$("$org/bin/quarantine" hello)"
assert_contains "$out" "core=$org" "single folder: QUARANTINE_CORE is the repo"
assert_contains "$out" "org=$org" "single folder: QUARANTINE_REPO is the repo"
assert_contains "$out" "apps=wiki shop" "single folder: the catalog merges both files"
