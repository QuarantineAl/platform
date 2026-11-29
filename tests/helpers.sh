# shellcheck shell=bash
# Test helpers. Source this at the top of each tests/test_*.sh file.
# A failed check is recorded in a marker file, so it still counts when it
# happens inside a subshell. The file exits non-zero at the end if any failed.

HARNESS_TMP="$(mktemp -d)"
HARNESS_FAILED="$HARNESS_TMP/.failed"

_harness_exit() {
  local status=$?
  local failed=0
  [ -e "$HARNESS_FAILED" ] && failed=1
  rm -rf "$HARNESS_TMP"
  [ "$failed" -eq 1 ] && exit 1
  exit "$status"
}
trap _harness_exit EXIT

# fail <msg>: print the message and mark this test file as failed.
fail() {
  echo "  FAIL: $*" >&2
  : > "$HARNESS_FAILED"
}

# assert_eq <expected> <actual> <msg>
assert_eq() {
  if [ "$1" != "$2" ]; then
    fail "$3 (expected '$1', got '$2')"
  fi
}

# assert_contains <haystack> <needle> <msg>
assert_contains() {
  case "$1" in
    *"$2"*) ;;
    *) fail "$3 (no '$2' in '$1')" ;;
  esac
}

# assert_fails <msg> <cmd...>: passes when the command exits non-zero.
# Runs in a subshell so a `die`/exit inside it does not end the test.
assert_fails() {
  local msg="$1"
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    fail "$msg (command succeeded)"
  fi
}

# mk_repo: make a throwaway repo layout and print its path.
# It is removed when the test file exits.
mk_repo() {
  local dir
  dir="$(mktemp -d "$HARNESS_TMP/repo.XXXXXX")"
  mkdir -p "$dir/environments/dev"
  printf 'apps: []\n' > "$dir/catalog.yaml"
  printf '%s\n' "$dir"
}
