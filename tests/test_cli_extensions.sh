#!/usr/bin/env bash
# End-to-end tests for organization commands (extensions/commands/), run
# through a copy of bin/quarantine in a temp repo.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

d="$(mktemp -d "$HARNESS_TMP/cliext.XXXXXX")"
repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
q="$repo/bin/quarantine"

# No extensions folder: help is unchanged and unknown commands still fail.
help_before="$("$q" help)"
[[ "$help_before" != *"Organization commands"* ]] || fail "no extensions: no organization section in help"
assert_fails "no extensions: unknown command fails" "$q" hello

mkdir -p "$repo/extensions/commands"
echo 'echo "hello $QUARANTINE_ENV $*"' > "$repo/extensions/commands/hello.sh"
assert_eq "hello dev a b" "$("$q" hello a b)" "unknown command runs the extension with config exported"
assert_fails "unknown command with no extension still fails" "$q" nope
assert_contains "$("$q" help)" "hello" "help lists organization commands"
assert_contains "$("$q" help)" "Organization commands" "under their own heading"

echo 'echo "$QUARANTINE_REPO|$DOMAIN|$ACME_EMAIL"; exit 7' > "$repo/extensions/commands/vars.sh"
out="$("$q" vars)"; rc=$?
assert_eq "$repo|example.test|ops@example.test" "$out" "repo, domain and email are exported"
assert_eq "7" "$rc" "the extension's exit status is passed back"

# extensions/commands/version.sh:  echo "HIJACKED"
echo 'echo "HIJACKED"' > "$repo/extensions/commands/version.sh"
out="$("$q" version 2>&1)"
[[ "$out" != *HIJACKED* ]] || fail "a core command must win over an extension"
assert_contains "$out" "is ignored" "and the shadowed extension is reported"
assert_eq "1" "$(grep -c "is ignored" <<< "$out")" "the warning is printed once"
[[ "$("$q" help 2>/dev/null | sed -n '/Organization commands/,$p')" != *version* ]] \
  || fail "a shadowed name is not listed as an organization command"

# Arguments arrive exactly as given: spaces, empty ones, flags.
printf 'printf "[%%s]" "$@"\n' > "$repo/extensions/commands/args.sh"
assert_eq "[a b][][--x][-- y]" "$("$q" args "a b" "" --x "-- y")" "arguments are passed through intact"

# With organization apps the CLI merges the catalog into a temp file. The
# extension can read it, and it is removed when the command ends.
printf 'apps:\n  - name: org-app\n' > "$repo/catalog.org.yaml"
cat_tmp="$(mktemp -d "$HARNESS_TMP/cattmp.XXXXXX")"
printf 'yq eval ".apps[].name" "$QUARANTINE_CATALOG_FILE"\n' > "$repo/extensions/commands/apps.sh"
assert_eq "org-app" "$(TMPDIR="$cat_tmp" "$q" apps)" "the extension sees the merged catalog"
assert_eq "" "$(ls -A "$cat_tmp")" "the merged catalog temp file is removed after the extension"
rm "$repo/catalog.org.yaml"

# Names that are not a plain lowercase word are never run.
echo 'echo "HIJACKED"' > "$repo/extensions/commands/Hello.sh"
for bad in Hello ../commands/hello "-hello" "hello.sh"; do
  out="$("$q" "$bad" 2>&1)" && fail "'$bad' must not run"
  [[ "$out" != *HIJACKED* && "$out" != *"hello dev"* ]] || fail "'$bad' ran an extension"
done

# Every top-level command in main's case must be in the core list, or an
# extension could shadow it from the help text and the warning.
core="$(sed -n 's/^_QUARANTINE_CORE_COMMANDS=(\(.*\))$/\1/p' "$root/bin/quarantine")"
[[ -n "$core" ]] || fail "no _QUARANTINE_CORE_COMMANDS list found in bin/quarantine"
while IFS= read -r label; do
  for name in ${label//|/ }; do
    [[ "$name" == -* ]] && continue
    [[ " $core " == *" $name "* ]] || fail "core command '$name' is missing from _QUARANTINE_CORE_COMMANDS"
  done
done < <(sed -n '/^main() {/,/^}/p' "$root/bin/quarantine" | sed -n 's/^    \([a-z|"-]*\)).*/\1/p' | tr -d '"')

# And the other way: a name left in the list after its case is removed
# (say, a command moved into extensions/) would hide that extension.
labels="$(sed -n '/^main() {/,/^}/p' "$root/bin/quarantine" | sed -n 's/^    \([a-z|"-]*\)).*/\1/p' | tr -d '"' | tr '|\n' '  ')"
[[ -n "$labels" ]] || fail "no case labels found in main"
for name in $core; do
  [[ " $labels " == *" $name "* ]] || fail "'$name' is in _QUARANTINE_CORE_COMMANDS but main has no case for it"
done

# Commands run with the same bash as the CLI, not the first `bash` in PATH.
stubs="$(mktemp -d "$HARNESS_TMP/stubs.XXXXXX")"
printf '#!/bin/sh\necho WRONG-BASH\n' > "$stubs/bash"
chmod +x "$stubs/bash"
echo 'echo "$BASH"' > "$repo/extensions/commands/whichbash.sh"
assert_eq "$BASH" "$(PATH="$stubs:$PATH" "$BASH" "$q" whichbash)" "extension commands run under the CLI's bash"
