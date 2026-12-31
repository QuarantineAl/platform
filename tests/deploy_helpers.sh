# shellcheck shell=bash disable=SC2034
# A server in the pinned layout with a stand-in core, for the tests of
# `quarantine deploy` (tests/test_deploy*.sh). Not a test itself.
#
# The "core source" here is a local bare repo with tags v1.0.0 and v1.1.0.
# Each tag holds a stub bin/quarantine that writes "<version> <command>" to
# $STUB_LOG and fails when the file $STUB_FAIL_DIR/<version>-<command> exists,
# and a stub scripts/install-deps.sh. Both also write to $STUB_LOG.order, to
# check that the tools are installed before check runs.
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
cli="$root/bin/quarantine"
base="$(cd -P "$HARNESS_TMP" && pwd)"

# These tests may run on GitHub, but a deploy by hand must not notice.
unset GITHUB_ACTIONS GITHUB_TRIGGERING_ACTOR GITHUB_EVENT_NAME GITHUB_RUN_ATTEMPT

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@" >/dev/null 2>&1; }

export STUB_LOG="$base/stub.log" STUB_FAIL_DIR="$base/fail"
mkdir -p "$STUB_FAIL_DIR"

# --- the core source: tags v1.0.0 and v1.1.0 -------------------------------
src_work="$base/core-work"
g init "$src_work"
mkdir -p "$src_work/bin" "$src_work/scripts"
for v in 1.0.0 1.1.0; do
  cat > "$src_work/bin/quarantine" <<EOF
#!/usr/bin/env bash
echo "$v \$1" >> "\$STUB_LOG"
echo "$v \$1" >> "\$STUB_LOG.order"
# The org commit this command saw (for checking the rollback order).
echo "$v \$1 \$(git -C "\$QUARANTINE_ROOT/org" rev-parse HEAD)" >> "\$STUB_LOG.heads"
# <file>-dirty names an org file to change, so putting the org back fails.
[[ -e "\$STUB_FAIL_DIR/$v-\$1-dirty" ]] && echo local >> "\$QUARANTINE_ROOT/org/\$(cat "\$STUB_FAIL_DIR/$v-\$1-dirty")"
# The app this start waits for (see test_wait_app.sh).
[[ "\$1" == start && -n "\${QUARANTINE_WAIT_FOR_APP:-}" ]] && echo "$v waits for \$QUARANTINE_WAIT_FOR_APP" >> "\$STUB_LOG"
[[ -e "\$STUB_FAIL_DIR/$v-\$1" ]] && exit 1
# <file>-once fails one time only.
[[ -e "\$STUB_FAIL_DIR/$v-\$1-once" ]] && { rm -f "\$STUB_FAIL_DIR/$v-\$1-once"; exit 1; }
# Stands in for Ctrl-C, a stopped job or a dropped SSH session: send the
# signal named in this file to the deploy that ran us.
[[ -e "\$STUB_FAIL_DIR/$v-\$1-sig" ]] && kill -"\$(cat "\$STUB_FAIL_DIR/$v-\$1-sig")" "\$PPID"
exit 0
EOF
  chmod +x "$src_work/bin/quarantine"
  cat > "$src_work/scripts/install-deps.sh" <<EOF
#!/usr/bin/env bash
echo "$v install-deps" >> "\$STUB_LOG.order"
[[ -e "\$STUB_FAIL_DIR/$v-install-deps" ]] && exit 1
exit 0
EOF
  printf '%s\n' "$v" > "$src_work/VERSION"
  g -C "$src_work" add -A
  g -C "$src_work" commit -m "core $v"
  g -C "$src_work" tag -a "v$v" -m "v$v"
done
g clone --bare "$src_work" "$base/core.git"
source_url="file://$base/core.git"
c100="$(git -C "$src_work" rev-parse 'v1.0.0^{commit}')"
c110="$(git -C "$src_work" rev-parse 'v1.1.0^{commit}')"

# --- a fresh server: org origin, laptop clone, server clone ------------------
# new_server: a new QUARANTINE_ROOT with the org at $QUARANTINE_ROOT/org,
# pinned to 1.0.0 (nothing fetched yet), and a server config naming it.
n=0
new_server() {
  n=$((n + 1))
  export QUARANTINE_ROOT="$base/srv$n"
  laptop="$base/laptop$n"
  mkdir -p "$QUARANTINE_ROOT"
  g init "$laptop"
  pin 1.0.0 "$c100"
  g clone --bare "$laptop" "$base/org$n.git"
  g -C "$laptop" remote add origin "$base/org$n.git"
  g -C "$laptop" fetch origin
  g -C "$laptop" branch -u origin/main
  g clone "$base/org$n.git" "$QUARANTINE_ROOT/org"
  export QUARANTINE_CONFIG_FILE="$QUARANTINE_ROOT/quarantine.yaml"
  printf 'org: %s\nenv: dev\ndomain: example.test\n' "$QUARANTINE_ROOT/org" > "$QUARANTINE_CONFIG_FILE"
  : > "$STUB_LOG"
  : > "$STUB_LOG.heads"
  : > "$STUB_LOG.order"
  rm -f "$STUB_FAIL_DIR"/*
}
# pin <version> <commit>: commit a new pin on the laptop and push it.
pin() {
  printf 'schema: 1\ncore:\n  version: %s\n  commit: %s\n  source: %s\n' "$1" "$2" "$source_url" > "$laptop/quarantine.yaml"
  g -C "$laptop" add -A
  g -C "$laptop" commit -m "pin core $1"
  git -C "$laptop" remote | grep -q origin && g -C "$laptop" push origin main
  return 0
}
current() { readlink "$QUARANTINE_ROOT/core/current" 2>/dev/null || echo none; }
org_head() { git -C "$QUARANTINE_ROOT/org" rev-parse HEAD; }
# leftovers: temporary files deploy may leave in core/ (the lock file stays).
leftovers() { find "$QUARANTINE_ROOT/core" -maxdepth 1 \( -name '.fetch-*' -o -name '.current*' \); }
deploy() { "$cli" deploy "$@" 2>&1; }
