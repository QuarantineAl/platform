#!/usr/bin/env bash
# Tests for `quarantine runner configure`, run through bin/quarantine.
# The CLI is copied into a temp repo and the two sops helpers are replaced
# with stubs that use a plain YAML file, so no real secrets are touched.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

d="$(mktemp -d "$HARNESS_TMP/runner.XXXXXX")"
out="$d/out"
repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"

# Stubs: secrets live in $d/store.yaml, and every write is logged.
export STUB_STORE="$d/store.yaml" STUB_LOG="$d/secrets_set.log"
printf '{}\n' > "$STUB_STORE"
: > "$STUB_LOG"
cat >> "$repo/lib/common.sh" <<'EOF'
secrets_decrypt_to_tmpfs() {
  local t; t="$(mktemp)"; cp "$STUB_STORE" "$t"; printf '%s' "$t"
}
secrets_set() {
  echo "$3" >> "$STUB_LOG"
  V="$4" yq -i "$3 = strenv(V)" "$STUB_STORE"
}
EOF

# Keep the stub's temp files inside the harness dir.
export TMPDIR="$HARNESS_TMP"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
compose="$repo/environments/dev/compose.yaml"
settings="$repo/environments/dev/settings.env"

printf 'include:\n  - path: ../../infra/edge/traefik/compose.yaml\n  # - path: ../../infra/ci/github-runner/compose.yaml\n' > "$compose"
echo "tok-123" | "$repo/bin/quarantine" runner configure --org QualiSoft --pat-stdin > "$out" 2>&1 \
  || fail "configure failed: $(cat "$out")"
assert_contains "$(cat "$settings")" "ORG_NAME=QualiSoft" "org is written"
assert_contains "$(cat "$settings")" "RUNNER_GROUP=Default" "group defaults to Default"
assert_contains "$(cat "$settings")" "RUNNER_GROUP_DEPLOY=Default" "deploy group defaults to Default"
assert_eq "tok-123" "$(yq '.core.github_runner.pat' "$STUB_STORE")" "the token is stored in secrets"
assert_eq "1" "$(grep -c '^  - path: ../../infra/ci/github-runner/compose.yaml' "$compose")" "runner include is switched on"
assert_eq "0" "$(grep -c 'github-runner' <(grep '#' "$compose"))" "the commented line is gone"
assert_eq "0" "$(grep -c 'tok-123' "$out")" "the token is never printed"
assert_contains "$(cat "$out")" "quarantine start" "says what to do next"

cp "$compose" "$d/c1"; cp "$settings" "$d/s1"
echo "tok-123" | "$repo/bin/quarantine" runner configure --org QualiSoft --pat-stdin >/dev/null 2>&1
assert_eq "" "$(diff "$d/c1" "$compose"; diff "$d/s1" "$settings")" "second run changes nothing"
assert_eq "1" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "an unchanged token is not written again"

echo "tok-123" | "$repo/bin/quarantine" runner configure --org QualiSoft --group ci --deploy-group deploy --pat-stdin >/dev/null 2>&1
assert_contains "$(cat "$settings")" "RUNNER_GROUP=ci" "group flag is written"
assert_contains "$(cat "$settings")" "RUNNER_GROUP_DEPLOY=deploy" "deploy group flag is written"

# No runner line at all: it is added at the end of include:.
printf 'include:\n  - path: ../../infra/edge/traefik/compose.yaml\n' > "$compose"
echo "tok-123" | "$repo/bin/quarantine" runner configure --org QualiSoft --pat-stdin >/dev/null 2>&1
assert_eq "include:
  - path: ../../infra/edge/traefik/compose.yaml
  - path: ../../infra/ci/github-runner/compose.yaml" "$(cat "$compose")" "missing runner include is added"

assert_fails "no org and no terminal is an error" bash -c "echo t | '$repo/bin/quarantine' runner configure --pat-stdin"
assert_fails "no token and no terminal is an error" bash -c "'$repo/bin/quarantine' runner configure --org QualiSoft < /dev/null"
assert_fails "an empty token is an error" bash -c "printf '' | '$repo/bin/quarantine' runner configure --org QualiSoft --pat-stdin"

run() { echo "tok-123" | "$repo/bin/quarantine" runner configure --org QualiSoft --pat-stdin >/dev/null 2>&1; }

# Items indented by 4 and spread over two lines: the new item matches the
# indent and goes after the whole last item, not inside it.
printf 'include:\n    - path: a.yaml\n      env_file: a.env\nservices: {}\n' > "$compose"
chmod 644 "$compose"
run || fail "configure failed on a 4-space include"
assert_eq "include:
    - path: a.yaml
      env_file: a.env
    - path: ../../infra/ci/github-runner/compose.yaml
services: {}" "$(cat "$compose")" "new item keeps indent and does not split an item"
assert_eq "a.env" "$(yq '.include[0].env_file' "$compose")" "the earlier item keeps its own keys"
assert_eq "-rw-r--r--" "$(ls -l "$compose" | cut -c1-10)" "compose.yaml keeps its permissions"

# Already on, written in another style: left alone.
printf 'include:\n  - "../../infra/ci/github-runner/compose.yaml"\n' > "$compose"
cp "$compose" "$d/c2"
run || fail "configure failed with a quoted include"
assert_eq "" "$(diff "$d/c2" "$compose")" "an include in another style is not added twice"

# A commented line outside include: is not touched; the item is added.
printf '# - path: ../../infra/ci/github-runner/compose.yaml\ninclude:\n  - path: a.yaml\n' > "$compose"
run || fail "configure failed with a comment outside include"
assert_eq "1" "$(grep -c '^# - path' "$compose")" "comment outside include: is kept"
assert_eq "a.yaml ../../infra/ci/github-runner/compose.yaml" "$(yq '.include[].path' "$compose" | xargs)" "item added under include:"

# A layout we cannot edit safely: stop and leave the file as it was.
printf 'include: [a.yaml]\n' > "$compose"
cp "$compose" "$d/c3"
assert_fails "a flow-style include is an error" run
assert_eq "" "$(diff "$d/c3" "$compose")" "the file is unchanged after an error"
assert_eq "" "$(find "$repo/environments/dev" -name 'compose.yaml.*')" "no temp file is left behind"

# No compose.yaml (the CLI generates one): runner: true goes in the
# manifest, and no compose.yaml is created.
rm -f "$compose"
manifest="$repo/environments/dev/manifest.yaml"
printf 'apps: []\n' > "$manifest"
run || fail "configure failed without compose.yaml"
assert_eq "true" "$(yq '.runner' "$manifest")" "runner: true is set in the manifest"
[[ ! -e "$compose" ]] || fail "no compose.yaml is created"
cp "$manifest" "$d/m1"
run || fail "second configure failed without compose.yaml"
assert_eq "" "$(diff "$d/m1" "$manifest")" "second run leaves the manifest alone"

# Both files: both are switched on.
printf 'apps: []\n' > "$manifest"
printf 'include:\n  - path: a.yaml\n' > "$compose"
run || fail "configure failed with both files"
assert_eq "true" "$(yq '.runner' "$manifest")" "manifest is set when compose.yaml exists too"
assert_eq "1" "$(grep -c 'github-runner' "$compose")" "compose.yaml is switched on too"

# Neither file: an error before anything is written.
rm -f "$compose" "$manifest"
assert_fails "no compose.yaml and no manifest is an error" run
