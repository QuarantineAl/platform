#!/usr/bin/env bash
# install.sh with an organization repo (--org <url> or QUARANTINE_ORG_URL):
# the pinned layout. The org is cloned to <root>/org, the core release it
# pins is fetched to <root>/core/<version>, core/current and the command
# point at it, and the server config gets org:. Without --org, install.sh
# still sets up the one-checkout (fork) layout.
#
# The test sources install.sh (it then runs nothing by itself) and calls
# its functions. install_deps is replaced by a no-op: it installs system
# packages. The org and the core source are local bare repos.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
install_sh="${INSTALL_SH:-$root/install.sh}"
base="$(cd -P "$HARNESS_TMP" && pwd)"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@" >/dev/null 2>&1; }

# --- the core source: tag v1.8.0, with the real lib/ -------------------------
core_work="$base/core-work"
g init "$core_work"
mkdir -p "$core_work/bin"
cp -R "$root/lib" "$core_work/lib"
printf '#!/usr/bin/env bash\necho "core 1.8.0"\n' > "$core_work/bin/quarantine"
chmod +x "$core_work/bin/quarantine"
echo 1.8.0 > "$core_work/VERSION"
g -C "$core_work" add -A
g -C "$core_work" commit -m "core 1.8.0"
g -C "$core_work" tag -a v1.8.0 -m v1.8.0
echo more > "$core_work/more.txt"
g -C "$core_work" add -A
g -C "$core_work" commit -m "after 1.8.0"
other="$(git -C "$core_work" rev-parse HEAD)"
g clone --bare "$core_work" "$base/core.git"
core_url="file://$base/core.git"
c180="$(git -C "$core_work" rev-parse 'v1.8.0^{commit}')"

# new_org <commit> [nopin]: a bare org repo pinning core 1.8.0 at <commit>.
# Sets $org_url.
o=0
new_org() {
  o=$((o + 1))
  local work="$base/org-work$o"
  g init "$work"
  mkdir -p "$work/environments/dev"
  printf 'apps: []\n' > "$work/environments/dev/manifest.yaml"
  if [[ "${2:-}" != nopin ]]; then
    printf 'schema: 1\ncore:\n  version: 1.8.0\n  commit: %s\n  source: %s\n' "$1" "$core_url" > "$work/quarantine.yaml"
  fi
  g -C "$work" add -A
  g -C "$work" commit -m "org"
  g clone --bare "$work" "$base/org$o.git"
  org_url="file://$base/org$o.git"
}

# new_root: a fresh, empty server root. Sets the install.sh settings.
r=0
new_root() {
  r=$((r + 1))
  export QUARANTINE_ROOT="$base/srv$r"
  export QUARANTINE_BIN_LINK="$base/bin$r/quarantine"
  unset QUARANTINE_CONFIG_FILE QUARANTINE_INSTALL_DIR QUARANTINE_KEYS_DIR QUARANTINE_ORG_URL QUARANTINE_REPO_URL
  mkdir -p "$(dirname "$QUARANTINE_BIN_LINK")"
}

# install [args...]: runs install.sh's main with these arguments, with
# install_deps a no-op and stubs for id (root) and apt-get.
stubs="$base/stubs"
mkdir -p "$stubs"
printf '#!/usr/bin/env bash\necho 0\n' > "$stubs/id"
printf '#!/usr/bin/env bash\nexit 0\n' > "$stubs/apt-get"
chmod +x "$stubs"/*
# The stubs go on PATH only after sourcing: if install.sh ever ran by
# itself when sourced, it stops at its root check instead of installing.
install() {
  (
    # shellcheck source=../install.sh
    source "$install_sh"
    PATH="$stubs:$PATH"
    install_deps() { :; }
    main "$@"
  ) 2>&1
}
cfg() { cat "$QUARANTINE_ROOT/quarantine.yaml"; }

# sourcing_runs_nothing: a test can source install.sh.
new_root
# shellcheck source=../install.sh
out="$( (source "$install_sh"; echo sourced) 2>&1)"
assert_eq sourced "$out" "sourcing install.sh runs nothing"

# pinned_install
new_root
new_org "$c180"
out="$(install --org "$org_url")" || fail "install --org fails: $out"
[[ -d "$QUARANTINE_ROOT/org/.git" ]] || fail "the org is cloned to <root>/org"
assert_eq "$c180" "$(git -C "$QUARANTINE_ROOT/core/1.8.0" rev-parse HEAD)" "core/1.8.0 is the pinned commit"
assert_eq 1.8.0 "$(readlink "$QUARANTINE_ROOT/core/current")" "core/current points at 1.8.0"
assert_eq "$QUARANTINE_ROOT/core/current/bin/quarantine" "$(readlink "$QUARANTINE_BIN_LINK")" "the command points at core/current"
assert_eq "core 1.8.0" "$("$QUARANTINE_BIN_LINK")" "the command runs the pinned core"
assert_eq "org: $QUARANTINE_ROOT/org" "$(cfg)" "the server config names the org"
perm="$(stat -c '%a' "$QUARANTINE_ROOT/quarantine.yaml" 2>/dev/null || stat -f '%Lp' "$QUARANTINE_ROOT/quarantine.yaml")"
assert_eq 600 "$perm" "the server config is mode 600"
assert_eq "" "$(find "$QUARANTINE_ROOT/core" -maxdepth 1 -name '.fetch-*')" "no temporary folders are left"
[[ ! -e "$QUARANTINE_ROOT/repo" ]] || fail "the pinned install makes no <root>/repo"

# pinned_install_again: running it again changes nothing.
printf 'org: %s\nenv: dev\ndomain: example.test\n' "$QUARANTINE_ROOT/org" > "$QUARANTINE_ROOT/quarantine.yaml"
before="$(cfg)"
out="$(install --org "$org_url")" || fail "install --org a second time fails: $out"
assert_eq "$before" "$(cfg)" "a second install leaves the server config alone"
assert_eq 1.8.0 "$(readlink "$QUARANTINE_ROOT/core/current")" "a second install keeps core/current"

# refuses_modified_core_folder: an existing core/<version> is used only if
# it is a clean clone at the pinned commit (core_folder_ok).
echo changed > "$QUARANTINE_ROOT/core/1.8.0/VERSION"
out="$(install --org "$org_url")" && fail "install must refuse a core folder with local changes"
assert_contains "$out" "local changes" "the refusal says the folder has local changes"
git -C "$QUARANTINE_ROOT/core/1.8.0" checkout -q -- VERSION

# org_url_from_env: QUARANTINE_ORG_URL works like --org.
new_root
new_org "$c180"
out="$(QUARANTINE_ORG_URL="$org_url" install)" || fail "install with QUARANTINE_ORG_URL fails: $out"
assert_eq 1.8.0 "$(readlink "$QUARANTINE_ROOT/core/current")" "QUARANTINE_ORG_URL selects the pinned layout"

# refuses_moved_tag: the pin names another commit than tag v1.8.0.
new_root
new_org "$other"
out="$(install --org "$org_url")" && fail "install must refuse a pin whose commit is not the tag's"
assert_contains "$out" "$other" "the refusal names the pinned commit"
[[ ! -e "$QUARANTINE_ROOT/core/1.8.0" ]] || fail "a moved tag leaves no core/1.8.0"
[[ ! -e "$QUARANTINE_BIN_LINK" && ! -L "$QUARANTINE_BIN_LINK" ]] || fail "a moved tag makes no command link"
[[ ! -e "$QUARANTINE_ROOT/quarantine.yaml" ]] || fail "a moved tag writes no server config"

# refuses_org_without_pin
new_root
new_org "$c180" nopin
out="$(install --org "$org_url")" && fail "install must refuse an org with no quarantine.yaml"
assert_contains "$out" "quarantine.yaml" "the refusal names the missing pin file"
[[ ! -e "$QUARANTINE_ROOT/core" ]] || fail "no pin: nothing is fetched"

# refuses_fork_server: a server with repo: is moved with migrate-to-pinned.
new_root
new_org "$c180"
mkdir -p "$QUARANTINE_ROOT"
printf 'repo: %s/repo\nenv: dev\ndomain: example.test\n' "$QUARANTINE_ROOT" > "$QUARANTINE_ROOT/quarantine.yaml"
out="$(install --org "$org_url")" && fail "install --org must refuse a server with repo:"
assert_contains "$out" "migrate-to-pinned" "the refusal points at migrate-to-pinned"
[[ ! -e "$QUARANTINE_ROOT/org" ]] || fail "a server with repo: gets no org clone"

# unknown_option
new_root
out="$(install --bogus)" && fail "install must refuse an unknown option"
assert_contains "$out" "unknown option" "an unknown option says so"

# fork_install_is_the_default: no --org, the one-checkout layout as before.
new_root
out="$(QUARANTINE_REPO_URL="$core_url" install)" || fail "the default install fails: $out"
[[ -d "$QUARANTINE_ROOT/repo/.git" ]] || fail "the default install clones to <root>/repo"
assert_eq "$QUARANTINE_ROOT/repo/bin/quarantine" "$(readlink "$QUARANTINE_BIN_LINK")" "the default install links the checkout's command"
[[ ! -e "$QUARANTINE_ROOT/org" && ! -e "$QUARANTINE_ROOT/core" ]] || fail "the default install makes no org or core folders"
[[ ! -e "$QUARANTINE_ROOT/quarantine.yaml" ]] || fail "the default install leaves the config to init"
