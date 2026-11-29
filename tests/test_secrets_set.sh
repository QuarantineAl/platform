#!/usr/bin/env bash
# Tests for secrets_set in lib/common.sh, with a throwaway age key made here.
# A small `sops` wrapper records its arguments, to check that the secret
# value is never passed as one (arguments are visible to everyone in `ps`).
source "$(dirname "$0")/helpers.sh"

d="$(mktemp -d "$HARNESS_TMP/secrets.XXXXXX")"
export QUARANTINE_KEYS_DIR="$d/keys"
mkdir -p "$QUARANTINE_KEYS_DIR" "$d/bin"
repo="$(mk_repo)"

age-keygen -o "$QUARANTINE_KEYS_DIR/age-dev.txt" 2>/dev/null
pub="$(grep -o 'age1[0-9a-z]*' "$QUARANTINE_KEYS_DIR/age-dev.txt" | head -1)"
printf 'creation_rules:\n  - age: %s\n' "$pub" > "$repo/.sops.yaml"
enc="$repo/environments/dev/secrets.sops.yaml"
printf 'core:\n  a: b\n' > "$enc"
SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" sops --config "$repo/.sops.yaml" -e -i "$enc"

real_sops="$(command -v sops)"
cat > "$d/bin/sops" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/argv.log"
exec "$real_sops" "\$@"
EOF
chmod +x "$d/bin/sops"
export PATH="$d/bin:$PATH"

source "$(dirname "$0")/../lib/common.sh"

value='tok-"secret" 123'
secrets_set "$repo" dev '.core.github_runner.pat' "$value"
got="$(SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" "$real_sops" --config "$repo/.sops.yaml" -d "$enc" | yq '.core.github_runner.pat')"
assert_eq "$value" "$got" "the value is stored as is"
assert_eq "1" "$(wc -l < "$d/argv.log" | tr -d ' ')" "sops ran once"
assert_eq "0" "$(grep -c 'tok-' "$d/argv.log")" "the value is not in sops's arguments"
