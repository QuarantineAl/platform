#!/usr/bin/env bash
# Tests for templates/org and org_template_write: a new organization's first
# files. They must pass `quarantine check` and be the ones the guides show.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
export QUARANTINE_CORE="$root"
source "$root/lib/common.sh"
source "$root/lib/orgtemplate.sh"
version="$(tr -d '[:space:]' < "$root/VERSION")"
commit=0123456789abcdef0123456789abcdef01234567
org="$(cd -P "$HARNESS_TMP" && pwd)/org"

# block <guide> <title> — the yaml block with that title, not indented.
block() {
  awk -v t="title=\"$2\"" '
    on && /^ *```/ { exit }
    on { print substr($0, pad + 1) }
    !on && index($0, t) { on = 1; match($0, /^ */); pad = RLENGTH }' "$root/docs/site/guides/$1"
}

org_template_write "$org" "$version" "$commit" 2>/dev/null || fail "write"
assert_eq "$version" "$(yq '.core.version' "$org/quarantine.yaml")" "version"
assert_eq "$commit" "$(yq '.core.commit' "$org/quarantine.yaml")" "commit"
! grep -rn '__[A-Z]*__' "$org" || fail "a placeholder is left"
for f in .sops.yaml .gitignore; do cmp -s "$root/$f" "$org/$f" || fail "$f is not the platform's"; done
[[ -s "$org/README.md" ]] || fail "no README"

for f in deploy change; do
  assert_eq "$(grep -c 'uses: QuarantineAl' "$org/.github/workflows/$f.yml")" \
    "$(grep -c "uses: QuarantineAl/platform/.*@v$version\$" "$org/.github/workflows/$f.yml")" "$f.yml names the release"
done
assert_eq "$(block organizations/by-hand.md .github/workflows/deploy.yml)" "$(cat "$org/.github/workflows/deploy.yml")" "deploy.yml is the guide's"
assert_eq "$(block panel.md .github/workflows/change.yml)" "$(cat "$org/.github/workflows/change.yml")" "change.yml is the guide's"

# A repository made from the template starts a run before it has a server.
assert_eq "needs.where.outputs.environment != ''" "$(yq '.jobs.deploy.if' "$org/.github/workflows/deploy.yml")" "no server yet: no deploy"

mkdir -p "$org/environments/prod"
cp "$root/environments/_template/manifest.yaml" "$org/environments/prod/"
out="$(unset QUARANTINE_CATALOG_FILE QUARANTINE_REPO; bash "$root/bin/quarantine" check --org "$org" 2>&1)" || fail "check: $out"

echo mine > "$org/README.md"
assert_fails "a folder with files" org_template_write "$org" "$version" "$commit"
assert_eq mine "$(cat "$org/README.md")" "nothing overwritten"
assert_fails "a bad commit" org_template_write "$HARNESS_TMP/o2" "$version" abc
[[ ! -e "$HARNESS_TMP/o2" ]] || fail "wrote with a bad commit"

bash "$root/scripts/check-core-tree.sh" "$root/templates" >/dev/null 2>&1 || fail "the export check refuses templates/"

# The `where` job: dev when it exists, else prod, else nothing.
where="$(yq '.jobs.where.steps[0].run' "$org/.github/workflows/deploy.yml")"
mkdir -p "$HARNESS_TMP/bin"
cat > "$HARNESS_TMP/bin/gh" <<'G'
#!/usr/bin/env bash
[[ -z "${GH_DOWN:-}" ]] || { echo "HTTP 502" >&2; exit 1; }
printf '%s\n' "$FOLDERS"
G
chmod +x "$HARNESS_TMP/bin/gh"
pick() { # <asked> <folders...>
  : > "$HARNESS_TMP/out"
  ( export PATH="$HARNESS_TMP/bin:$PATH" ASKED="$1" FOLDERS="${2:-}" GITHUB_OUTPUT="$HARNESS_TMP/out" GITHUB_REPOSITORY=a/b GITHUB_SHA=c
    bash -e -c "$where" >/dev/null 2>&1 ) || { echo failed; return; }
  sed -n 's/^environment=//p' "$HARNESS_TMP/out"
}
assert_eq dev "$(pick "" $'environments/dev/manifest.yaml\nenvironments/prod/manifest.yaml')" "dev beside prod"
assert_eq prod "$(pick "" environments/prod/manifest.yaml)" "only prod"
assert_eq "" "$(pick "" README.md)" "no server yet"
assert_eq prod "$(pick prod $'environments/dev/manifest.yaml')" "asked by hand"
assert_eq failed "$(GH_DOWN=1 pick "")" "GitHub doesn't answer: red, not skipped"
