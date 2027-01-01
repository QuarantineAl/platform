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
start="$root/docs/site/guides/organizations/by-hand.md"
assert_eq "1" "$(grep -c -- "git clone --branch $v " "$start")" "start guide clones $v"
assert_eq "1" "$(grep -c "QuarantineAl/platform/$v/install.sh" "$start")" "start guide installs from $v"

# Other pages name a release the same way: a raw file address
# (platform/vX.Y.Z/...), a clone (--branch vX.Y.Z) or a reusable workflow
# (...yml@vX.Y.Z). The release sed in docs/releasing.md moves them all to
# the new tag, so none may be older than VERSION. (Newer is fine: pages
# written for the next release, before its release commit.)
# ver_lt <a> <b>: true when version a is older than b (X.Y.Z, no v).
ver_lt() {
  local i
  local -a a b
  IFS=. read -r -a a <<< "$1"
  IFS=. read -r -a b <<< "$2"
  for i in 0 1 2; do
    (( 10#${a[i]} < 10#${b[i]} )) && return 0
    (( 10#${a[i]} > 10#${b[i]} )) && return 1
  done
  return 1
}
ver_lt 1.7.9 1.8.0 || fail "ver_lt: 1.7.9 is older than 1.8.0"
ver_lt 1.10.0 1.9.0 && fail "ver_lt: 1.10.0 is not older than 1.9.0"
ver_lt 1.8.0 1.8.0 && fail "ver_lt: a version is not older than itself"
cur="${v#v}"
tagged=0
while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  tagged=$((tagged + 1))
  file="${hit%%:*}"; tag="${hit##*v}"
  if ver_lt "$tag" "$cur"; then
    fail "${file#"$root"/}: names release v${tag}, older than VERSION ${cur}; run the sed in docs/releasing.md"
  fi
done < <(grep -roE --include='*.md' '(--branch |platform/|\.yml@)v[0-9]+\.[0-9]+\.[0-9]+' "$root/docs/site")
(( tagged > 2 )) || fail "expected release tags in more pages than the start guide (found ${tagged})"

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
