#!/usr/bin/env bash
# Run every tests/test_*.sh, then extensions/tests/test_*.sh (the
# organization's own tests) when that folder exists. Each file runs in its
# own bash process, from the repo root.
# Prints "ok <file>" or "FAIL <file>"; exits 1 if any file failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$here/.." || exit 1

shopt -s nullglob
failed=0
for t in "$here"/test_*.sh extensions/tests/test_*.sh; do
  name="$(basename "$t")"
  if bash "$t"; then
    echo "ok $name"
  else
    echo "FAIL $name"
    failed=1
  fi
done
exit "$failed"
