#!/usr/bin/env bash
# `quarantine version`: first line is the platform version from VERSION,
# then the git description it has always printed.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

assert_eq "1" "$(grep -cE '^[0-9]+\.[0-9]+\.[0-9]+$' "$root/VERSION")" "VERSION holds one x.y.z line"

# A release bumps both files. The newest changelog entry is the first "## " heading.
assert_eq "$(tr -d '[:space:]' < "$root/VERSION")" "$(grep -m1 '^## ' "$root/CHANGELOG.md" | sed 's/^## //')" \
  "VERSION matches the newest entry in CHANGELOG.md"

# A new organization starts from the newest release: the start guide names
# it in the clone line and in the install.sh address.
v="v$(tr -d '[:space:]' < "$root/VERSION")"
start="$root/docs/site/guides/organizations/start.md"
assert_eq "1" "$(grep -c -- "git clone --branch $v " "$start")" "start guide clones $v"
assert_eq "1" "$(grep -c "QuarantineAl/platform/$v/install.sh" "$start")" "start guide installs from $v"

repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
q="$repo/bin/quarantine"
export QUARANTINE_CONFIG_FILE="$repo/none.yaml"

# No git checkout: the old "unknown" line stays as the second line.
printf '1.2.3\n\n' > "$repo/VERSION"
out="$("$q" version)"
assert_eq "platform 1.2.3" "$(sed -n 1p <<< "$out")" "first line is the VERSION file, trailing blank lines dropped"
assert_eq "unknown (no .git checkout at $(cd -P "$repo" && pwd))" "$(sed -n 2p <<< "$out")" "then what version printed before"
assert_eq "2" "$(wc -l <<< "$out" | tr -d ' ')" "nothing else"

printf '1.2.4  \r\n' > "$repo/VERSION"
assert_eq "platform 1.2.4" "$("$q" version | sed -n 1p)" "trailing spaces and CR are stripped"

: > "$repo/VERSION"
assert_eq "platform unknown" "$("$q" version | sed -n 1p)" "empty VERSION file"
rm "$repo/VERSION"
assert_eq "platform unknown" "$("$q" version | sed -n 1p)" "missing VERSION file"

# In a git checkout the second line is still git describe.
git -C "$repo" init -q
git -C "$repo" -c user.name=t -c user.email=t@t add -A
git -C "$repo" -c user.name=t -c user.email=t@t commit -qm init
printf '0.9.0\n' > "$repo/VERSION"
git -C "$repo" -c user.name=t -c user.email=t@t add VERSION
git -C "$repo" -c user.name=t -c user.email=t@t commit -qm version
out="$("$q" version)"
assert_eq "platform 0.9.0" "$(sed -n 1p <<< "$out")" "git checkout: VERSION first"
assert_eq "$(git -C "$repo" describe --tags --dirty --always)" "$(sed -n 2p <<< "$out")" "git checkout: git describe second"
