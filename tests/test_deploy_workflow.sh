#!/usr/bin/env bash
# .github/workflows/deploy.yml.example is the core's copy of the deploy
# workflow. Below its header comment it must be the same as the
# organization's deploy.yml, so a change to one is made to both.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
example="$root/.github/workflows/deploy.yml.example"
ours="$root/.github/workflows/deploy.yml"

[[ -f "$example" ]] || fail "the core ships .github/workflows/deploy.yml.example"

# GitHub runs every .yml/.yaml under .github/workflows/. The example must not
# be one of them.
case "$example" in
  *.yml | *.yaml) fail "the example must not end in .yml or .yaml" ;;
esac

# The header: the comment lines at the top and the blank line after them.
header_len="$(awk '/^#/ { next } /^$/ { print NR; exit } { print 0; exit }' "$example")"
[[ "${header_len:-0}" -gt 0 ]] || fail "the example starts with a header comment and a blank line"
assert_contains "$(head -n "${header_len:-0}" "$example")" "deploy.yml" "the header says to copy it to deploy.yml"

# A core-only tree has no deploy.yml: nothing to compare.
[[ -f "$ours" ]] || exit 0

if ! diff -u "$ours" <(tail -n +"$((${header_len:-0} + 1))" "$example") >&2; then
  fail "deploy.yml.example (below its header) differs from deploy.yml; make the same change to both"
fi
