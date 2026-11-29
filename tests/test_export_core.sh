# shellcheck shell=bash
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"

# Tests for scripts/export-core.sh and scripts/check-core-tree.sh.
#
# This file is part of the core, so it must not hold an age key or an
# encrypted value itself: the checker would flag it. The bad values below
# are built at run time from pieces. The names are made up.

root="$(cd "$(dirname "$0")/.." && pwd)"

# The export needs git. An exported core or the core-only copy made by
# test_harness.sh has no .git, so skip there. test_harness.sh already fails
# in CI when the checkout has no git.
if [[ -n "${QUARANTINE_CORE_ONLY_RUN:-}" ]] \
  || [[ "$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" != "$root" ]]; then
  exit 0
fi

check="$root/scripts/check-core-tree.sh"

exists() { if [[ -e "$1" ]]; then echo yes; else echo no; fi; }

# Made-up bad values, built from pieces so this file stays clean.
org_name="Fern""wood"
hyphen_name="parcel""-scan"
short_name="o""ak"
fake_age_key="age1$(printf 'q%.0s' {1..58})"
fake_enc="ENC""[AES256_GCM,data:abc,type:str]"
deny="$HARNESS_TMP/denylist.txt"
printf '# test names\n%s\n%s\n%s\n' "${org_name,,}" "$hyphen_name" "$short_name" > "$deny"

# A throwaway git repo holding the files of this working tree (tracked and
# new, never ignored ones like .env or keys), committed once. The scripts
# under test run from there, so uncommitted edits here are tested too.
repo="$HARNESS_TMP/repo"
mkdir -p "$repo"
(cd "$root" && git ls-files -z --cached --others --exclude-standard \
  | while IFS= read -r -d '' f; do [[ -e "$f" ]] && printf '%s\0' "$f"; done \
  | xargs -0 tar -cf -) | tar -xf - -C "$repo"
gitq() { git -C "$repo" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }
gitq init -q
gitq add -A
gitq commit -q -m "test snapshot"

# --- the export ---
out="$HARNESS_TMP/export/core"
bash "$repo/scripts/export-core.sh" "$out" >/dev/null 2>&1 || true
assert_eq "0" "$(find "$out/environments" -mindepth 1 -maxdepth 1 ! -name _template | wc -l | xargs)" "only the template environment is exported"
assert_eq ".gitkeep" "$(ls -A "$out/extensions")" "extensions is shipped empty"
assert_eq ".gitkeep" "$(ls -A "$out/apps/first-party")" "apps/first-party is shipped empty"
assert_eq "creation_rules: []" "$(grep -v '^#' "$out/.sops.yaml" | grep -v '^$')" "core .sops.yaml has no keys"
assert_eq "no" "$(exists "$out/catalog.org.yaml")" "no organization catalog"
assert_eq "no" "$(exists "$out/docs.yaml")" "no organization docs config"
assert_eq "no" "$(exists "$out/docs/superpowers")" "no internal planning docs"
assert_eq "no" "$(exists "$out/docs/org")" "no pages about the organization's own install"
assert_eq "yes" "$(exists "$out/docs/site/index.md")" "the public docs are exported"
assert_eq "no" "$(exists "$out/.git")" "the export is a plain tree, not a git repo"
assert_eq "yes" "$(exists "$out/scripts/org-paths.txt")" "the path list itself is core"
# quarantine init adds a rule per environment with yq; that must work on
# the core file.
cp "$out/.sops.yaml" "$HARNESS_TMP/sops-try.yaml"
yq eval -i '.creation_rules += [{"path_regex": "environments/dev/.*", "age": "x"}]' "$HARNESS_TMP/sops-try.yaml"
assert_eq "1" "$(yq '.creation_rules | length' "$HARNESS_TMP/sops-try.yaml")" "quarantine init can add a rule to the core .sops.yaml"

assert_fails "a non-empty destination is refused" bash "$repo/scripts/export-core.sh" "$out"
mkdir -p "$HARNESS_TMP/export/empty"
bash "$repo/scripts/export-core.sh" "$HARNESS_TMP/export/empty" >/dev/null 2>&1 || true
assert_eq "yes" "$(exists "$HARNESS_TMP/export/empty/install.sh")" "an empty destination folder is accepted"
assert_fails "an empty destination name is refused" bash "$repo/scripts/export-core.sh" ""

# A bad line in org-paths.txt stops the export before anything is written.
echo "../outside/" >> "$repo/scripts/org-paths.txt"
assert_fails "a path that leaves the tree is refused" bash "$repo/scripts/export-core.sh" "$HARNESS_TMP/export/badlist"
assert_eq "no" "$(exists "$HARNESS_TMP/export/badlist/install.sh")" "a bad path list writes nothing"
gitq checkout -q -- scripts/org-paths.txt

# The real export holds nothing of ours, with no path skipped.
if ! full_out="$(bash "$repo/scripts/export-core.sh" "$HARNESS_TMP/export/full" 2>&1)"; then
  fail "the exported core contains nothing of ours:"$'\n'"$full_out"
fi
assert_fails "a bad --skip is refused" bash "$repo/scripts/export-core.sh" --skip "../x" "$HARNESS_TMP/export/badskip"
assert_eq "no" "$(exists "$HARNESS_TMP/export/badskip/install.sh")" "a bad --skip writes nothing"

# The export's own tests. QUARANTINE_CORE_ONLY_RUN=1 tells test_harness.sh
# not to look for git (an exported tree has none; with CI set it would
# fail), which is what a core-only run means anyway.
if ! inner="$(cd "$out" && QUARANTINE_CORE_ONLY_RUN=1 bash tests/run.sh 2>&1)"; then
  fail "the exported core fails its own tests:"$'\n'"$inner"
fi

# --- a dirty working tree: committed files only, with a warning ---
echo "uncommitted edit" >> "$repo/install.sh"
echo "new file" > "$repo/UNTRACKED.md"
dirty="$HARNESS_TMP/export/dirty"
dirty_out="$(bash "$repo/scripts/export-core.sh" "$dirty" 2>&1 || true)"
assert_contains "$dirty_out" "uncommitted changes" "a dirty tree is reported"
assert_eq "0" "$(grep -c 'uncommitted edit' "$dirty/install.sh")" "an uncommitted edit is not exported"
assert_eq "no" "$(exists "$dirty/UNTRACKED.md")" "an untracked file is not exported"
gitq checkout -q -- install.sh
rm -f "$repo/UNTRACKED.md"
clean_out="$(bash "$repo/scripts/export-core.sh" "$HARNESS_TMP/export/clean" 2>&1 || true)"
case "$clean_out" in
  *"uncommitted changes"*) fail "a clean tree is reported as dirty" ;;
esac

# --- the checker, on small hand-made trees ---
# mk_core: a tiny tree that passes, the way the export leaves it.
mk_core() {
  local d
  d="$(mktemp -d "$HARNESS_TMP/core.XXXXXX")"
  mkdir -p "$d/extensions" "$d/apps/first-party" "$d/environments/_template"
  touch "$d/extensions/.gitkeep" "$d/apps/first-party/.gitkeep"
  cp "$root/scripts/core-files/sops.yaml" "$d/.sops.yaml"
  echo "A cloak and an oaken table." > "$d/README.md"
  printf '%s\n' "$d"
}
c="$(mk_core)"
if ! bash "$check" "$c" "$deny" >/dev/null 2>&1; then
  fail "a clean tree passes the check: $(bash "$check" "$c" "$deny" 2>&1)"
fi

# The real template example file passes (its name and text mention
# secrets.sops.yaml, which is fine).
c="$(mk_core)"; cp "$root/environments/_template/secrets.example.yaml" "$c/environments/_template/"
if ! bash "$check" "$c" >/dev/null 2>&1; then
  fail "the real secrets.example.yaml passes the check: $(bash "$check" "$c" 2>&1)"
fi

# Paths from org-paths.txt.
c="$(mk_core)"; echo "apps: []" > "$c/catalog.org.yaml"
assert_fails "an organization file fails the check" bash "$check" "$c"
c="$(mk_core)"; echo "echo hi" > "$c/extensions/commands.sh"
assert_fails "anything but .gitkeep under extensions/ fails the check" bash "$check" "$c"
c="$(mk_core)"; mkdir -p "$c/environments/prod"; touch "$c/environments/prod/manifest.yaml"
assert_fails "a real environment fails the check" bash "$check" "$c"

# Content, for a file of ours that nobody added to org-paths.txt.
c="$(mk_core)"; echo "note: ask the ${org_name} team" > "$c/NOTES.md"
assert_fails "an organization name anywhere fails the check (any case)" bash "$check" "$c" "$deny"
c="$(mk_core)"; echo "see ${hyphen_name}-ai for details" > "$c/NOTES.md"
assert_fails "a hyphenated name matches inside a longer name" bash "$check" "$c" "$deny"
c="$(mk_core)"; echo "url: https://${short_name}-poc.dev" > "$c/NOTES.md"
assert_fails "a short name matches as a whole word" bash "$check" "$c" "$deny"
c="$(mk_core)"; echo "${org_name^^}_URL=x" > "$c/app.env"
assert_fails "a name inside an UPPER_CASE variable matches" bash "$check" "$c" "$deny"
c="$(mk_core)"; echo "age: ${fake_age_key}" > "$c/x.yaml"
assert_fails "an age public key fails the check" bash "$check" "$c"
c="$(mk_core)"; echo "password: ${fake_enc}" > "$c/x.yaml"
assert_fails "an encrypted value fails the check" bash "$check" "$c"
c="$(mk_core)"; printf 'a: 1\n%s\n  version: 3\n' "sop""s:" > "$c/x.yaml"
assert_fails "sops metadata fails the check" bash "$check" "$c"
c="$(mk_core)"; mkdir -p "$c/apps/third-party/x"; echo "a: 1" > "$c/apps/third-party/x/secrets.sops.yaml"
assert_fails "a *.sops.yaml file fails the check" bash "$check" "$c"
c="$(mk_core)"; echo "A=1" > "$c/x.sops.env"
assert_fails "a *.sops.env file fails the check" bash "$check" "$c"
c="$(mk_core)"; echo "{}" > "$c/secrets.sops.json"
assert_fails "a *.sops.json file fails the check" bash "$check" "$c"
c="$(mk_core)"; echo "a: 1" > "$c/SECRETS.SOPS.YAML"
assert_fails "a sops file name in upper case fails the check" bash "$check" "$c"
c="$(mk_core)"; printf '{\n  "data": "x",\n  %s {"version": "3.8"}\n}\n' '"sop''s":' > "$c/x.json"
assert_fails "sops metadata in a JSON file fails the check" bash "$check" "$c"
c="$(mk_core)"; printf 'creation_rules:\n  - path_regex: environments/prod/.*\n    pgp: ABC\n' > "$c/.sops.yaml"
assert_fails "a .sops.yaml with rules fails the check" bash "$check" "$c"

# Keys, in text and in binary files.
c="$(mk_core)"; echo "AGE-SECRET""-KEY-1$(printf 'Q%.0s' {1..58})" > "$c/key.txt"
assert_fails "an age secret key fails the check" bash "$check" "$c"
c="$(mk_core)"; printf -- '-----BEGIN OPENSSH %s-----\nb3Blbg==\n' "PRIVATE"" KEY" > "$c/id_deploy"
assert_fails "a private key block fails the check" bash "$check" "$c"
c="$(mk_core)"; printf '\x00\x01%s\x00' "$fake_age_key" > "$c/blob.bin"
assert_fails "an age public key in a binary file fails the check" bash "$check" "$c"
c="$(mk_core)"; printf '\x00\x01%s\x00' "$fake_enc" > "$c/blob.bin"
assert_fails "an encrypted value in a binary file fails the check" bash "$check" "$c"

# Our names in file and folder names, and in symlink targets.
c="$(mk_core)"; echo "hi" > "$c/${org_name}-notes.md"
assert_fails "an organization name in a file name fails the check" bash "$check" "$c" "$deny"
c="$(mk_core)"; mkdir -p "$c/apps/third-party/${short_name}"; echo "hi" > "$c/apps/third-party/${short_name}/README.md"
assert_fails "an organization name in a folder name fails the check" bash "$check" "$c" "$deny"
c="$(mk_core)"; ln -s "/opt/${org_name,,}/keys" "$c/link"
assert_fails "an organization name in a symlink target fails the check" bash "$check" "$c" "$deny"

# Odd files are still read.
c="$(mk_core)"; printf 'a: 1\r\npassword: %s\r\n' "$fake_enc" > "$c/-crlf file
.yaml"
assert_fails "a CRLF file with an odd name is checked" bash "$check" "$c"

# A search that fails (here: a file it cannot read) is never a pass. As
# root the file is readable and its value is caught instead.
c="$(mk_core)"; echo "$fake_enc" > "$c/locked.yaml"; chmod 000 "$c/locked.yaml"
assert_fails "a failed search fails the check" bash "$check" "$c"
chmod 644 "$c/locked.yaml"

# Output names the file and line.
c="$(mk_core)"; printf 'one\nsee %s here\n' "$org_name" > "$c/NOTES.md"
assert_contains "$(bash "$check" "$c" "$deny" 2>&1)" "NOTES.md:2:" "a hit is printed as file:line"

# Things that must not count.
# (The clean tree above already has "cloak" and "oaken" in its README.)
c="$(mk_core)"; echo "use ${hyphen_name}s carefully" > "$c/NOTES.md"
if ! bash "$check" "$c" "$deny" >/dev/null 2>&1; then
  fail "a name followed by more letters is not a whole word"
fi
c="$(mk_core)"; mkdir -p "$c/.git"; echo "remote = ${org_name}" > "$c/.git/config"
if ! bash "$check" "$c" "$deny" >/dev/null 2>&1; then
  fail "a .git folder is not scanned: $(bash "$check" "$c" "$deny" 2>&1)"
fi
c="$(mk_core)"; printf '\x89PNG\r\n\x1a\n\x00\x00%s\x00' "$org_name" > "$c/logo.png"
if ! bash "$check" "$c" "$deny" >/dev/null 2>&1; then
  fail "a binary file is skipped, not an error: $(bash "$check" "$c" "$deny" 2>&1)"
fi
assert_fails "a missing folder is an error" bash "$check" "$HARNESS_TMP/does-not-exist"

# --skip <path>: our names under that path are not checked, in content or
# in file names. Everything else still is.
c="$(mk_core)"; mkdir -p "$c/docs/guides"; echo "ask the ${org_name} team" > "$c/docs/guides/a.md"
echo "hi" > "$c/docs/${org_name}-notes.md"; echo "${org_name}" > "$c/README.md"
if ! bash "$check" --skip docs --skip README.md "$c" "$deny" >/dev/null 2>&1; then
  fail "--skip leaves names under a skipped path alone: $(bash "$check" --skip docs --skip README.md "$c" "$deny" 2>&1)"
fi
assert_fails "without --skip the same tree fails" bash "$check" "$c" "$deny"
c="$(mk_core)"; mkdir -p "$c/docs" "$c/docs-old"; echo "${org_name}" > "$c/docs-old/a.md"
assert_fails "--skip docs does not skip docs-old" bash "$check" --skip docs/ "$c" "$deny"
c="$(mk_core)"; mkdir -p "$c/docs"; echo "${org_name}" > "$c/NOTES.md"
assert_fails "a name outside the skipped path still fails" bash "$check" --skip docs "$c" "$deny"
c="$(mk_core)"; mkdir -p "$c/docs"; echo "password: ${fake_enc}" > "$c/docs/x.yaml"
assert_fails "--skip does not skip the secret checks" bash "$check" --skip docs "$c" "$deny"
c="$(mk_core)"; mkdir -p "$c/docs"; echo "a: 1" > "$c/docs/x.sops.yaml"
assert_fails "--skip does not skip secret file names" bash "$check" --skip docs "$c" "$deny"
c="$(mk_core)"
assert_fails "--skip with a path that leaves the tree is refused" bash "$check" --skip ../x "$c" "$deny"
assert_fails "--skip with no path is refused" bash "$check" "$c" "$deny" --skip
