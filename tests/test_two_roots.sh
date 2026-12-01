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
# A hand-written compose.yaml includes core files by relative path, so with
# one start refuses two folders before doing anything (no .env, no lock, no
# network). Without one, start generates the file instead (test_assemble.sh).
printf 'include: []\n' > "$org/environments/dev/compose.yaml"
st="$("$link" start 2>&1 || true)"
assert_contains "$st" "does not support a separate core and organization folder when environments/dev/compose.yaml exists" "start refuses a separated layout with compose.yaml"
assert_fails "start fails in a separated layout with compose.yaml" "$link" start
rm -f "$org/environments/dev/compose.yaml"
# An environment that does not exist yet: start says to run init.
sed 's/^env: dev$/env: nope/' "$QUARANTINE_CONFIG_FILE" > "$base/nope.yaml"
st="$(QUARANTINE_CONFIG_FILE="$base/nope.yaml" "$link" start 2>&1 || true)"
assert_contains "$st" "environment 'nope' not found at $org/environments/nope" "start on a missing environment says so"
assert_contains "$st" "run 'quarantine init' first" "start on a missing environment points to init"
[[ ! -e "$org/environments/dev/.env" ]] || fail "start must not write .env in a separated layout"
[[ ! -e "$org/.quarantine-locks" ]] || fail "start must not take a lock in a separated layout"
# init --org-dir needs .sops.yaml up front; nothing may be created before
# that check. Keys go to a folder inside the harness, never /opt.
mkdir -p "$base/bare-org"
export QUARANTINE_KEYS_DIR="$base/keys"
bare="$("$link" init --org-dir "$base/bare-org" --env dev --domain example.test --email ops@example.test 2>&1 || true)"
assert_contains "$bare" ".sops.yaml not found at $base/bare-org/.sops.yaml" "init --org-dir fails early without .sops.yaml"
[[ ! -e "$base/bare-org/environments" ]] || fail "init must not create an environment before the .sops.yaml check"
[[ ! -e "$base/bare-org/.quarantine-locks" ]] || fail "init must not take a lock before the .sops.yaml check"
[[ ! -e "$QUARANTINE_KEYS_DIR" ]] || fail "init must not create a key before the .sops.yaml check"
# install.sh --org writes a config with only org: before init runs. init
# then sets up that folder (and checks its .sops.yaml first), not the
# CLI's own folder.
printf 'org: %s\n' "$base/bare-org" > "$base/org-only.yaml"
bare="$(QUARANTINE_CONFIG_FILE="$base/org-only.yaml" "$link" init --env dev --domain example.test --email ops@example.test 2>&1 || true)"
assert_contains "$bare" ".sops.yaml not found at $base/bare-org/.sops.yaml" "init uses the config's org: folder"
[[ ! -e "$core/environments" && ! -e "$core/.quarantine-locks" ]] || fail "init with org: in the config leaves the core folder alone"
[[ ! -e "$QUARANTINE_KEYS_DIR" ]] || fail "init with org: in the config creates no key before the .sops.yaml check"
unset QUARANTINE_KEYS_DIR
# A repo: that points nowhere gets the clear error, not "unknown command".
# The lookup falls back to the CLI's own folder, which has the stray command.
printf 'repo: %s\nenv: dev\ndomain: example.test\n' "$base/gone" > "$base/gone.yaml"
gone="$(QUARANTINE_CONFIG_FILE="$base/gone.yaml" "$link" stray 2>&1 || true)"
assert_contains "$gone" "configured repo not found" "a missing repo: folder is named, not 'unknown command'"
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

# _init_config_key: init writes repo: when the org is the CLI's own folder
# (one checkout, fork layout) and org: when it is another folder (pinned).
# The two functions are pulled out of bin/quarantine and run on their own.
fn_src() { sed -n "/^$1() {/,/^}/p" "$root/bin/quarantine"; }
[[ -n "$(fn_src _init_config_key)" ]] || fail "bin/quarantine defines _init_config_key"
key_of() { QUARANTINE_HOME="$1" bash -c "$(fn_src _same_folder; fn_src _init_config_key)"$'\n_init_config_key "$0"' "$2"; }
assert_eq repo "$(key_of "$core" "$core")" "the CLI's own folder is written as repo:"
assert_eq repo "$(key_of "$core" "$base/bin/../core")" "the same folder by another path is still repo:"
assert_eq org "$(key_of "$core" "$org")" "another folder is written as org:"

# _init_env_files: a new environment gets the template's compose.yaml only
# in the fork layout (repo:). In the pinned layout (org:) start refuses a
# compose.yaml, so init leaves it out and start generates one.
[[ -n "$(fn_src _init_env_files)" ]] || fail "bin/quarantine defines _init_env_files"
tpl="$base/tpl"
mkdir -p "$tpl"
printf 'include: []\n' > "$tpl/compose.yaml"
printf 'apps: []\n' > "$tpl/manifest.yaml"
printf 'compose.generated.yaml\n' > "$tpl/.gitignore"
env_files() { bash -c "$(fn_src _init_env_files)"$'\n_init_env_files "$0" "$1" "$2"' "$tpl" "$1" "$2"; }
env_files "$base/env-fork" repo
for f in compose.yaml manifest.yaml .gitignore; do
  [[ -f "$base/env-fork/$f" ]] || fail "fork layout: init copies $f"
done
env_files "$base/env-pinned" org
for f in manifest.yaml .gitignore; do
  [[ -f "$base/env-pinned/$f" ]] || fail "pinned layout: init copies $f"
done
[[ ! -e "$base/env-pinned/compose.yaml" ]] || fail "pinned layout: init must not copy compose.yaml"
