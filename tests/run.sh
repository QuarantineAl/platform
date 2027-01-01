#!/usr/bin/env bash
# Run every tests/test_*.sh, then extensions/tests/test_*.sh (the
# organization's own tests) when that folder exists. Each file runs in its
# own bash process, from the repo root, several at a time (TEST_JOBS, default
# one for each processor). What a file prints comes in one piece at its end.
# Prints "ok <file>" or "FAIL <file>"; exits 1 if any file failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$here/.." || exit 1

shopt -s nullglob
tests=("$here"/test_*.sh extensions/tests/test_*.sh)
jobs="${TEST_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"

# xargs answers 123 when any of them failed.
# shellcheck disable=SC2016 # the inner bash reads them
printf '%s\0' "${tests[@]}" | xargs -0 -n 1 -P "$jobs" bash -c '
  if out="$(bash "$1" 2>&1)"; then result=ok status=0; else result=FAIL status=1; fi
  printf "%s\n" "${out:+$out
}$result $(basename "$1")"
  exit "$status"' _ || exit 1
