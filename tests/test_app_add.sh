#!/usr/bin/env bash
# `quarantine app add` refuses an app whose compose file the environment
# does not include (it would be added but never run).
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

d="$(mktemp -d "$HARNESS_TMP/appadd.XXXXXX")"
repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib" "$repo/apps/first-party/shop" "$repo/apps/third-party/wiki"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
: > "$repo/apps/first-party/shop/compose.yaml"
: > "$repo/apps/third-party/wiki/compose.yaml"
printf 'apps:\n  - name: wiki\n    compose_path: apps/third-party/wiki/compose.yaml\n' > "$repo/catalog.yaml"
printf 'apps:\n  - name: shop\n    compose_path: apps/first-party/shop/compose.yaml\n' > "$repo/catalog.org.yaml"
printf 'apps: []\n' > "$repo/environments/dev/manifest.yaml"
printf 'include:\n  - path: ../../apps/third-party/wiki/compose.yaml\n' > "$repo/environments/dev/compose.yaml"
export TMPDIR="$HARNESS_TMP"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
q="$repo/bin/quarantine"
manifest="$repo/environments/dev/manifest.yaml"

"$q" app add wiki >/dev/null 2>&1 || fail "an included app can be added"
assert_eq "wiki" "$(yq '.apps[].name' "$manifest" | xargs)" "wiki is in the manifest"

out="$("$q" app add shop 2>&1)" && fail "an app the environment does not include must not be added"
assert_contains "$out" "apps/first-party/shop/compose.yaml" "the error names the missing include"
assert_eq "wiki" "$(yq '.apps[].name' "$manifest" | xargs)" "the manifest is unchanged"

# The short form and a path list both count.
printf 'include:\n  - ../../apps/third-party/wiki/compose.yaml\n  - path: [../../apps/first-party/shop/compose.yaml]\n' > "$repo/environments/dev/compose.yaml"
"$q" app add shop >/dev/null 2>&1 || fail "an app included in a path list can be added"
assert_eq "wiki shop" "$(yq '.apps[].name' "$manifest" | xargs)" "shop is added"

# A commented-out include does not count.
printf 'apps: []\n' > "$manifest"
printf 'include:\n  # - path: ../../apps/third-party/wiki/compose.yaml\n' > "$repo/environments/dev/compose.yaml"
assert_fails "a commented-out include does not count" "$q" app add wiki

# No compose.yaml: the generated one includes every manifest app, so there
# is no include line to check.
rm -f "$repo/environments/dev/compose.yaml"
printf 'apps: []\n' > "$manifest"
"$q" app add shop >/dev/null 2>&1 || fail "an app can be added when the compose file is generated"
assert_eq "shop" "$(yq '.apps[].name' "$manifest" | xargs)" "shop is added without an include check"
