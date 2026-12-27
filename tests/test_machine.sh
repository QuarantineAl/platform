#!/usr/bin/env bash
# `quarantine machine onboard ... --deliver-to <caller>` and appenv_set
# (lib/appenv.sh), with the real sops and a throwaway age key. Zitadel is a
# stub that only logs what it was asked to do.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export TMPDIR="$base"

command -v sops >/dev/null && command -v age-keygen >/dev/null \
  || { fail "sops and age-keygen are needed for this test"; exit 1; }

stubs="$base/stubs"
mkdir -p "$stubs"
export STUB_LOG="$base/calls.log"
printf '#!/bin/sh\nexit 0\n' > "$stubs/docker"
# A sops wrapper that logs its arguments, to check no secret is ever one.
real_sops="$(command -v sops)"
cat > "$stubs/sops" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$base/sops-argv.log"
exec "$real_sops" "\$@"
EOF
chmod +x "$stubs"/*
export PATH="$stubs:$PATH"

# --- the core (a copy of this CLI) and an org in its own folder ------------
core="$base/core"
mkdir -p "$core/bin" "$core/provisioners"
cp "$root/bin/quarantine" "$core/bin/"
cp -R "$root/lib" "$core/"
cp "$root/defaults.env" "$core/"
printf 'apps: []\n' > "$core/catalog.yaml"
cat > "$core/provisioners/zitadel.sh" <<'EOF'
#!/usr/bin/env bash
mode="$1"; shift 4
echo "zitadel ${mode} $*" >> "$STUB_LOG"
if [[ "$mode" == machine-add ]]; then echo "quiet=${QUARANTINE_MACHINE_SECRET_QUIET:-}" >> "$STUB_LOG.quiet"; fi
EOF
chmod +x "$core/provisioners/zitadel.sh"
q="$core/bin/quarantine"

org="$base/org"
mkdir -p "$org/environments/dev"
cat > "$org/catalog.org.yaml" <<'EOF'
apps:
  - name: notify
    needs_oidc: true
  - name: wishora
    needs_oidc: true
EOF
printf 'apps: []\n' > "$org/environments/dev/manifest.yaml"

export QUARANTINE_KEYS_DIR="$base/keys"
mkdir -p "$QUARANTINE_KEYS_DIR"
age-keygen -o "$QUARANTINE_KEYS_DIR/age-dev.txt" 2>/dev/null
pub="$(grep -o 'age1[0-9a-z]*' "$QUARANTINE_KEYS_DIR/age-dev.txt" | head -1)"
printf 'creation_rules:\n  - path_regex: environments/dev/.*\n    age: %s\n' "$pub" > "$org/.sops.yaml"
secret='s3cr3t-Value_123'
printf 'machines:\n  notify-wishora:\n    client_secret: %s\n' "$secret" > "$org/environments/dev/secrets.sops.yaml"
SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" "$real_sops" --config "$org/.sops.yaml" -e -i "$org/environments/dev/secrets.sops.yaml"

export QUARANTINE_CONFIG_FILE="$base/quarantine.yaml"
printf 'org: %s\nenv: dev\ndomain: dev.example.test\nemail: ops@example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"

target="$org/environments/dev/apps/wishora.sops.env"
decrypt() { SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" "$real_sops" -d --input-type dotenv --output-type dotenv "$1"; }

# --- deliver to an app with no secrets file yet -----------------------------
: > "$STUB_LOG"; : > "$base/sops-argv.log"
out="$("$q" machine onboard notify-wishora --grant notify notify:publish --deliver-to wishora 2>&1)" \
  || fail "onboard --deliver-to fails: $out"
assert_eq "zitadel machine-add notify-wishora
zitadel machine-grant notify-wishora notify notify:publish" "$(cat "$STUB_LOG")" "creates and grants as before"
[[ -f "$target" ]] || fail "the caller's secrets file is created"
assert_eq "0" "$(grep -c "$secret" "$target")" "the file is encrypted"
assert_eq "MACHINE_CLIENT_ID_NOTIFY_WISHORA=notify-wishora
MACHINE_CLIENT_SECRET_NOTIFY_WISHORA=${secret}" "$(decrypt "$target")" "both variables, client id = username"
assert_contains "$out" "git -C $org add environments/dev/apps/wishora.sops.env" "prints the commit to make"
[[ "$out" != *"$secret"* ]] || fail "the secret is not printed"
assert_eq "0" "$(grep -c "$secret" "$base/sops-argv.log")" "the secret is never a sops argument"
assert_eq "" "$(find "$org/environments/dev/apps" -name '.*' -type f)" "no temp files are left"
assert_eq "quiet=1" "$(tail -n 1 "$STUB_LOG.quiet")" "machine-add is told not to print the secret"
mode="$(stat -c %a "$target" 2>/dev/null || stat -f %Lp "$target")"
assert_eq "644" "$mode" "the encrypted file is readable like any committed file"

# --- the second time: other keys stay, ours are replaced -------------------
printf 'SMTP_PASSWORD=keep me\nMACHINE_CLIENT_SECRET_NOTIFY_WISHORA=old\n' > "$base/plain.env"
SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" "$real_sops" --config "$org/.sops.yaml" -e \
  --input-type dotenv --output-type dotenv --filename-override "$target" "$base/plain.env" > "$target"
"$q" machine onboard notify-wishora --grant notify notify:publish --deliver-to wishora >/dev/null 2>&1 \
  || fail "a second onboard --deliver-to fails"
assert_eq "SMTP_PASSWORD=keep me
MACHINE_CLIENT_ID_NOTIFY_WISHORA=notify-wishora
MACHINE_CLIENT_SECRET_NOTIFY_WISHORA=${secret}" "$(decrypt "$target")" "other keys are kept, ours replaced, none twice"

# --- a username with a dot -------------------------------------------------
printf 'machines:\n  ci.bot:\n    client_secret: x1\n' > "$org/environments/dev/secrets.sops.yaml"
SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" "$real_sops" --config "$org/.sops.yaml" -e -i "$org/environments/dev/secrets.sops.yaml"
"$q" machine onboard ci.bot --grant notify notify:publish --deliver-to wishora >/dev/null 2>&1 || fail "onboard of ci.bot fails"
assert_contains "$(decrypt "$target")" "MACHINE_CLIENT_ID_CI_BOT=ci.bot" "dots become underscores in the name"

# --- another user with the same variable name: refused, nothing written -------
printf 'machines:\n  ci-bot:\n    client_secret: x2\n' > "$org/environments/dev/secrets.sops.yaml"
SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" "$real_sops" --config "$org/.sops.yaml" -e -i "$org/environments/dev/secrets.sops.yaml"
before="$(decrypt "$target")"
out="$("$q" machine onboard ci-bot --grant notify notify:publish --deliver-to wishora 2>&1)" \
  && fail "a second machine user with the same variable name is refused"
assert_contains "$out" "already holds MACHINE_CLIENT_ID_CI_BOT=ci.bot" "says which user holds the name"
assert_eq "$before" "$(decrypt "$target")" "the caller's file is unchanged"

# --- without --deliver-to, machine-add prints the secret as before ----------
"$q" machine onboard ci.bot --grant notify notify:publish >/dev/null 2>&1 || fail "onboard without --deliver-to fails"
assert_eq "quiet=" "$(tail -n 1 "$STUB_LOG.quiet")" "without --deliver-to the secret is shown as before"

# --- refused before anything is created ------------------------------------
: > "$STUB_LOG"
assert_fails "an unknown caller is refused" "$q" machine onboard x --grant notify notify:publish --deliver-to nope
assert_fails "--deliver-to needs a value" "$q" machine onboard x --grant notify notify:publish --deliver-to
assert_fails "--deliver-to takes no flag as its value" "$q" machine onboard x --grant notify notify:publish --deliver-to --display-name y
assert_eq "" "$(cat "$STUB_LOG")" "nothing reached Zitadel"

# --- no stored secret: says so, writes nothing -----------------------------
before="$(cat "$target")"
assert_fails "a machine user with no stored secret is refused" \
  "$q" machine onboard ghost --grant notify notify:publish --deliver-to wishora
assert_eq "$before" "$(cat "$target")" "the caller's file is unchanged"

# --- without --deliver-to, nothing is written -----------------------------
rm -f "$target"
"$q" machine onboard ci.bot --grant notify notify:publish >/dev/null 2>&1 || fail "onboard without --deliver-to fails"
[[ ! -e "$target" ]] || fail "without --deliver-to no file is written"
