#!/usr/bin/env bash
# Tests for appenv_sync in lib/appenv.sh (per-app secrets files).
# A fake `sops` is put first on PATH: it prints KEY=from-<file name>, or
# fails when the file contains the word BROKEN. No real secrets are used.
#
# appenv_sync registers an EXIT cleanup with trap_add, which would replace
# the harness's own EXIT trap, so every call runs in a subshell: ( ... ).
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/../lib/common.sh"
source "$(dirname "$0")/../lib/appenv.sh"

d="$(mktemp -d "$HARNESS_TMP/appenv.XXXXXX")"
mkdir -p "$d/bin"
export QUARANTINE_KEYS_DIR="$d/keys"
cat > "$d/bin/sops" <<EOF
#!/usr/bin/env bash
printf '%s|%s\n' "\$SOPS_AGE_KEY_FILE" "\$*" >> "$d/argv.log"
f="\${!#}"
grep -q BROKEN "\$f" && exit 1
printf 'KEY=from-%s\n' "\$(basename "\$f")"
EOF
chmod +x "$d/bin/sops"
export PATH="$d/bin:$PATH"

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
exists() { [[ -e "$1" ]] && echo yes || echo no; }

repo="$(mk_repo)"; apps="$repo/environments/dev/apps"

( appenv_sync "$repo" dev ) || fail "no apps folder should not be an error"
assert_eq "no" "$(exists "$apps")" "no apps folder: nothing happens, no folder made"

mkdir -p "$apps"; echo enc > "$apps/billing.sops.env"
( appenv_sync "$repo" dev ) || fail "sync of a good file failed"
assert_eq 'KEY="from-billing.sops.env"' "$(cat "$apps/billing.env")" "decrypted next to the encrypted file"
assert_eq "600" "$(mode_of "$apps/billing.env")" "mode 600"
assert_eq "enc" "$(cat "$apps/billing.sops.env")" "the encrypted file is not touched"
assert_contains "$(cat "$d/argv.log")" "$d/keys/age-dev.txt|" "uses the environment's age key"
assert_contains "$(cat "$d/argv.log")" "--input-type dotenv --output-type dotenv" "decrypts as dotenv"

# Running again with nothing changed gives the same result.
( appenv_sync "$repo" dev ) || fail "second sync failed"
assert_eq 'KEY="from-billing.sops.env"' "$(cat "$apps/billing.env")" "second run gives the same file"

rm "$apps/billing.sops.env"
( appenv_sync "$repo" dev ) || fail "sync after delete failed"
assert_eq "no" "$(exists "$apps/billing.env")" "stale decrypted file is removed"

# A leftover temp file from a run that was killed is cleaned up.
echo leftover > "$apps/.billing.env.AbC123"
( appenv_sync "$repo" dev ) || fail "sync with a leftover temp file failed"
assert_eq "no" "$(exists "$apps/.billing.env.AbC123")" "leftover temp file is removed"

echo enc > "$apps/gone.sops.env"
( appenv_sync "$repo" dev ) || fail "setup sync failed"
rm "$apps/gone.sops.env"
echo BROKEN > "$apps/pay.sops.env"; echo old > "$apps/pay.env"
echo enc > "$apps/zoo.sops.env"; echo old > "$apps/zoo.env"
assert_fails "a failed decrypt stops start" appenv_sync "$repo" dev
assert_eq "no" "$(exists "$apps/pay.env")" "the old copy of a file that fails to decrypt is removed"
assert_eq 'KEY="from-zoo.sops.env"' "$(cat "$apps/zoo.env")" "apps after the broken one are still synced"
out="$( (appenv_sync "$repo" dev) 2>&1 || true)"
assert_contains "$out" "pay" "the error names the app"
rm "$apps/zoo.sops.env" "$apps/zoo.env"
assert_eq "0" "$(find "$apps" \( -name '*.tmp*' -o -name '.pay*' \) | wc -l | tr -d ' ')" "no partial plaintext left behind"
assert_eq "no" "$(exists "$apps/gone.env")" "stale files are removed even when a decrypt fails"

# A broken file for an app that never had a decrypted copy: none is made.
rm "$apps/pay.sops.env"
echo BROKEN > "$apps/new.sops.env"
assert_fails "a failed decrypt of a new app stops start" appenv_sync "$repo" dev
assert_eq "no" "$(exists "$apps/new.env")" "no decrypted file for the broken app"
assert_eq "0" "$(find "$apps" -name '.new*' | wc -l | tr -d ' ')" "no temp file for the broken app"

# The same round trip with the real sops and a throwaway age key, to check
# the flags work on a real encrypted dotenv file.
export PATH="${PATH#"$d/bin:"}"
if command -v sops >/dev/null && command -v age-keygen >/dev/null; then
  repo2="$(mk_repo)"; apps2="$repo2/environments/dev/apps"
  mkdir -p "$apps2" "$QUARANTINE_KEYS_DIR"
  age-keygen -o "$QUARANTINE_KEYS_DIR/age-dev.txt" 2>/dev/null
  pub="$(grep -o 'age1[0-9a-z]*' "$QUARANTINE_KEYS_DIR/age-dev.txt" | head -1)"
  printf 'API_KEY=sk-test 123\nOTHER=x\nPASS=a$b #c"d\n' > "$d/plain.env"
  # Run from $d so the repo's own .sops.yaml is not picked up.
  (cd "$d" && sops -e --age "$pub" --input-type dotenv --output-type dotenv plain.env) > "$apps2/demo.sops.env"
  assert_eq "0" "$(grep -c 'sk-test' "$apps2/demo.sops.env")" "fixture is really encrypted"
  ( appenv_sync "$repo2" dev ) || fail "real sops decrypt failed"
  assert_eq 'API_KEY="sk-test 123"
OTHER="x"
PASS="a$$b #c\"d"' "$(cat "$apps2/demo.env")" "real sops gives back the values, quoted so compose reads them literally"
else
  fail "sops and age-keygen are needed for this test"
fi

# A file name with a quote in it must not run code through the exit hook
# (trap hooks are run with eval).
export PATH="$d/bin:$PATH"
repo3="$(mk_repo)"; apps3="$repo3/environments/dev/apps"
mkdir -p "$apps3"
echo enc > "$apps3/x';echo HOOKRAN;'.sops.env"
out="$( ( appenv_sync "$repo3" dev ) 2>&1 )" || fail "sync of an oddly named file failed"
case "$out" in *HOOKRAN*) fail "a file name injected a command into the exit hook" ;; esac
