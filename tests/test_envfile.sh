#!/usr/bin/env bash
# Tests for lib/envfile.sh: settings.env checks and edits.
source "$(dirname "$0")/helpers.sh"
source "$(dirname "$0")/../lib/common.sh"
source "$(dirname "$0")/../lib/envfile.sh"

d="$(mktemp -d "$HARNESS_TMP/envfile.XXXXXX")"; target="$d/.env"; src="$d/settings.env"
printf 'DOMAIN=example.test\n' > "$target"

envfile_append "$d/missing.env" "$target" "settings.env"
assert_eq "DOMAIN=example.test" "$(cat "$target")" "missing file changes nothing"

printf '# our org\n\nORG_NAME=QualiSoft\nEMPTY=\n' > "$src"
envfile_append "$src" "$target" "settings.env"
assert_contains "$(cat "$target")" "ORG_NAME=QualiSoft" "valid lines are appended"
assert_contains "$(cat "$target")" "EMPTY=" "an empty value is allowed"

for bad in 'ORG_NAME = x' 'export ORG_NAME=x' 'lower=x' $'ORG_NAME=x\r'; do
  printf 'DOMAIN=example.test\n' > "$target"
  printf 'GOOD=1\n%s\n' "$bad" > "$src"
  assert_fails "rejects: $bad" envfile_append "$src" "$target" "settings.env"
  assert_eq "DOMAIN=example.test" "$(cat "$target")" "nothing appended when any line is bad"
done

printf 'GOOD=1\nORG_NAME = x\n' > "$src"
out="$( (envfile_append "$src" "$target" "settings.env") 2>&1 || true)"
assert_contains "$out" "settings.env:2: expected KEY=value" "syntax error gives file and line"

printf 'DOMAIN=evil.test\n' > "$src"
out="$( (envfile_append "$src" "$target" "settings.env") 2>&1 || true)"
assert_contains "$out" "settings.env:1" "collision error gives file and line"
assert_contains "$out" "DOMAIN" "collision error names the key"

# settings_set: edit one KEY=value line in place.
f="$d/s.env"
settings_set "$f" ORG_NAME QualiSoft
assert_eq "ORG_NAME=QualiSoft" "$(cat "$f")" "creates the file"
printf '# keep me\nORG_NAME=Old\nOTHER=1\n' > "$f"
settings_set "$f" ORG_NAME QualiSoft
assert_eq $'# keep me\nORG_NAME=QualiSoft\nOTHER=1' "$(cat "$f")" "replaces in place, keeps the rest"
settings_set "$f" ORG_NAME QualiSoft
assert_eq "1" "$(grep -c '^ORG_NAME=' "$f")" "setting twice does not duplicate"
settings_set "$f" RUNNER_GROUP 'a/b&c\d'
assert_eq 'RUNNER_GROUP=a/b&c\d' "$(grep '^RUNNER_GROUP=' "$f")" "special characters are written as is"
assert_fails "rejects a bad key" settings_set "$f" "org name" x
assert_fails "rejects a newline in the value" settings_set "$f" ORG_NAME $'a\nb'

# The same key twice in settings.env stops, naming both lines.
printf 'DOMAIN=example.test\n' > "$target"
printf 'ORG_NAME=a\n# note\nORG_NAME=b\n' > "$src"
out="$( (envfile_append "$src" "$target" "settings.env") 2>&1 || true)"
assert_contains "$out" "settings.env:3: ORG_NAME is already set on line 1" "a duplicate key is an error"
assert_eq "DOMAIN=example.test" "$(cat "$target")" "nothing appended on a duplicate key"

# settings_set keeps the file's permissions (mktemp alone would make it 600).
printf 'ORG_NAME=Old\n' > "$f"; chmod 644 "$f"
settings_set "$f" ORG_NAME New
assert_eq "-rw-r--r--" "$(ls -l "$f" | cut -c1-10)" "permissions are kept"
assert_eq "" "$(find "$d" -name 's.env.*')" "no temp file is left behind"
