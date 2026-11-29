#!/usr/bin/env bash
# Tests for lib/extensions.sh: organization commands and start hooks under
# extensions/. ext_env_append registers an EXIT cleanup with trap_add, which
# would replace the harness's own EXIT trap, so it runs in a subshell: ( ... ).
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/../lib/common.sh"
source "$(dirname "$0")/../lib/envfile.sh"
source "$(dirname "$0")/../lib/extensions.sh"

repo="$(mk_repo)"
assert_fails "no extensions folder: no command" ext_command_path "$repo" tenant
assert_eq "" "$(ext_command_names "$repo")" "no extensions folder: empty list"
ext_run_hook "$repo" pre-start a b c
assert_eq "0" "$?" "a missing hook is fine"

mkdir -p "$repo/extensions/commands" "$repo/extensions/hooks"
echo 'echo "tenant got: $*"' > "$repo/extensions/commands/tenant.sh"
echo 'echo x'                > "$repo/extensions/commands/staff.sh"
assert_eq "$repo/extensions/commands/tenant.sh" "$(ext_command_path "$repo" tenant)" "finds a command"
assert_eq "staff tenant" "$(ext_command_names "$repo" | xargs)" "lists commands sorted"
assert_fails "rejects path tricks" ext_command_path "$repo" "../../bin/quarantine"
assert_fails "rejects uppercase and dots" ext_command_path "$repo" "Tenant.sh"

# Names that must never be dispatched, even if a file with that name exists.
touch "$repo/extensions/commands/-x.sh" "$repo/extensions/commands/Bad.sh" \
      "$repo/extensions/commands/a b.sh" "$repo/extensions/commands/notes.txt"
mkdir -p "$repo/extensions/commands/dir.sh"
for bad in "-x" "Bad" "a b" "notes" "dir" "" "tenant/" "./tenant"; do
  assert_fails "rejects '$bad'" ext_command_path "$repo" "$bad"
done
assert_eq "staff tenant" "$(ext_command_names "$repo" | xargs)" "the list skips names that cannot be run"

echo 'echo "hook args: $*"' > "$repo/extensions/hooks/env.sh"
assert_eq "hook args: r dev p" "$(ext_run_hook "$repo" env r dev p)" "hook gets its args and its output is passed through"
echo 'exit 3' > "$repo/extensions/hooks/pre-start.sh"
ext_run_hook "$repo" pre-start || rc=$?
assert_eq "3" "${rc:-0}" "a failing hook's status is returned"
assert_fails "a bad hook name is refused" ext_run_hook "$repo" "../commands/tenant"

# ext_env_append: the env hook's KEY=value lines go into the generated .env.
envdir="$repo/environments/dev"
target="$envdir/.env.test"
printf 'DOMAIN=example.test\n' > "$target"
printf 'echo "EXTRA=$2"\n' > "$repo/extensions/hooks/env.sh"
( ext_env_append "$repo" dev /plain "$target" ) || fail "a good env hook failed"
assert_eq "DOMAIN=example.test
EXTRA=dev" "$(cat "$target")" "hook lines are appended after the platform's"
assert_eq "" "$(find "$envdir" -name '.env.ext.*')" "no temp file is left behind"

printf 'DOMAIN=example.test\n' > "$target"
printf 'echo DOMAIN=evil.test\n' > "$repo/extensions/hooks/env.sh"
out="$( ( ext_env_append "$repo" dev /plain "$target" ) 2>&1 )" && fail "a hook overriding a platform key must fail"
assert_contains "$out" "extensions/hooks/env.sh:1: DOMAIN is set by the platform" "the override is named"
assert_eq "DOMAIN=example.test" "$(cat "$target")" "nothing is appended after a refused line"
assert_eq "" "$(find "$envdir" -name '.env.ext.*')" "no temp file is left after an error"

printf 'echo "SECRET=hunter2"; echo "export BAD=1"\n' > "$repo/extensions/hooks/env.sh"
out="$( ( ext_env_append "$repo" dev /plain "$target" ) 2>&1 )" && fail "a bad env hook line must fail"
assert_contains "$out" "extensions/hooks/env.sh:2: expected KEY=value" "the bad line is named"
assert_eq "0" "$(grep -c hunter2 <<< "$out")" "hook output is never printed"

printf 'echo "SECRET=hunter2"; exit 4\n' > "$repo/extensions/hooks/env.sh"
out="$( ( ext_env_append "$repo" dev /plain "$target" ) 2>&1 )" && fail "a failing env hook must fail"
assert_contains "$out" "extensions/hooks/env.sh failed (exit 4)" "the failing hook is named"
assert_eq "0" "$(grep -c hunter2 <<< "$out")" "a failing hook's output is not printed"
assert_eq "DOMAIN=example.test" "$(cat "$target")" "a failing hook appends nothing"

rm "$repo/extensions/hooks/env.sh"
cp "$target" "$HARNESS_TMP/before"
( ext_env_append "$repo" dev /plain "$target" ) || fail "no env hook should not be an error"
assert_eq "" "$(diff "$HARNESS_TMP/before" "$target")" "no env hook: .env unchanged"

# Hooks run with the same bash as the caller, not the first `bash` in PATH
# (on a Mac that is /bin/bash 3.2).
stubs="$(mktemp -d "$HARNESS_TMP/stubs.XXXXXX")"
printf '#!/bin/sh\necho WRONG-BASH\n' > "$stubs/bash"
chmod +x "$stubs/bash"
mkdir -p "$repo/extensions/hooks"
echo 'echo "$BASH"' > "$repo/extensions/hooks/env.sh"
assert_eq "$BASH" "$(PATH="$stubs:$PATH" ext_run_hook "$repo" env)" "hooks run under the caller's bash"
