# shellcheck shell=bash
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"

# backup_extra_paths (provisioners/backup.sh): the extra host folders a
# backup holds come from the extensions/hooks/backup-paths.sh hook.
# backup.sh is sourced in a subshell, so restic and docker are never run.

root="$(cd "$(dirname "$0")/.." && pwd)"

# extra_paths <repo>: what backup_extra_paths prints for that repo.
extra_paths() {
  ( source "$root/provisioners/backup.sh" && backup_extra_paths "$1" dev /nonexistent ) 2>/dev/null
}

# No hook: no extra folders.
repo="$(mk_repo)"
assert_eq "" "$(extra_paths "$repo")" "no hook means no extra folders"

# A hook that prints one existing folder, one missing folder, a relative
# path, a path with a colon (docker -v splits on it) and a blank line:
# only the existing absolute folder is kept.
repo="$(mk_repo)"
mkdir -p "$repo/extensions/hooks" "$HARNESS_TMP/host/keep" "$HARNESS_TMP/host/a:b"
cat > "$repo/extensions/hooks/backup-paths.sh" <<EOF
echo "$HARNESS_TMP/host/keep"
echo "$HARNESS_TMP/host/missing"
echo "$HARNESS_TMP/host/a:b"
echo "relative/folder"
echo ""
EOF
assert_eq "$HARNESS_TMP/host/keep" "$(extra_paths "$repo")" "only existing absolute folders from the hook are kept"

# The hook gets the same three arguments as the other hooks.
repo="$(mk_repo)"
mkdir -p "$repo/extensions/hooks"
echo 'echo "$1|$2|$3" > "$1/args"' > "$repo/extensions/hooks/backup-paths.sh"
extra_paths "$repo" >/dev/null
assert_eq "$repo|dev|/nonexistent" "$(cat "$repo/args" 2>/dev/null)" "the hook gets repo, env and secrets file"

# A failing hook is an error, not a silent "no folders".
repo="$(mk_repo)"
mkdir -p "$repo/extensions/hooks"
echo 'exit 3' > "$repo/extensions/hooks/backup-paths.sh"
assert_fails "a failing hook makes backup_extra_paths fail" \
  bash -c 'source "$1/provisioners/backup.sh" && backup_extra_paths "$2" dev /nonexistent' _ "$root" "$repo"

# backup_vpn_path: the VPN folder is included only when the manifest has
# `vpn: true` and the folder exists.
vpn_path() {
  ( export QUARANTINE_VPN_DIR="$2"; source "$root/provisioners/backup.sh" && backup_vpn_path "$1" dev ) 2>/dev/null
}
repo="$(mk_repo)"
mkdir -p "$HARNESS_TMP/vpn"
printf 'apps: []\nvpn: true\n' > "$repo/environments/dev/manifest.yaml"
assert_eq "$HARNESS_TMP/vpn" "$(vpn_path "$repo" "$HARNESS_TMP/vpn")" "vpn: true and a folder: it is backed up"
assert_eq "" "$(vpn_path "$repo" "$HARNESS_TMP/no-such-vpn")" "vpn: true but no folder: nothing"
printf 'apps: []\n' > "$repo/environments/dev/manifest.yaml"
assert_eq "" "$(vpn_path "$repo" "$HARNESS_TMP/vpn")" "no vpn: true: not backed up"
printf 'apps: []\nvpn: false\n' > "$repo/environments/dev/manifest.yaml"
assert_eq "" "$(vpn_path "$repo" "$HARNESS_TMP/vpn")" "vpn: false: not backed up"
rm "$repo/environments/dev/manifest.yaml"
assert_eq "" "$(vpn_path "$repo" "$HARNESS_TMP/vpn")" "no manifest: nothing"

# A VPN folder with ':' is skipped with a warning (Docker cannot mount it).
mkdir -p "$HARNESS_TMP/v:pn"
printf 'apps: []\nvpn: true\n' > "$repo/environments/dev/manifest.yaml"
assert_eq "" "$(vpn_path "$repo" "$HARNESS_TMP/v:pn")" "a VPN folder with ':' is skipped"
