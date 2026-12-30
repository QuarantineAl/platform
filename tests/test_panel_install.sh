#!/usr/bin/env bash
# Tests for `quarantine panel install`, `panel access` and the systemd units.
# shellcheck source=tests/panel_fakes.sh
source "$(dirname "$0")/panel_fakes.sh"

test_panel_install() {
  fresh bare
  local out before
  out="$("$q" panel install 2>&1)" || fail "install failed: $out"
  assert_eq 750 "$(mode "$QUARANTINE_PANEL_DIR")" "folder mode"
  assert_contains "$(cat "$CALLS")" "groupadd -g 64710 quarantine-panel" "group"
  assert_contains "$(cat "$CALLS")" "chgrp quarantine-panel $QUARANTINE_PANEL_DIR" "folder's group"
  assert_contains "$(cat "$CALLS")" "systemctl enable --now quarantine-panel-api.socket" "socket on"
  cmp -s "$root/infra/panel/systemd/quarantine-panel-api.socket" "$units/quarantine-panel-api.socket" || fail "socket unit"
  cmp -s "$root/infra/panel/systemd/quarantine-panel-api@.service" "$units/quarantine-panel-api@.service" || fail "service unit"

  "$q" panel access manage >/dev/null 2>&1 || fail "access manage"
  echo '[{"panel":"kept"}]' > "$QUARANTINE_PANEL_DIR/panels.json"
  before="$(cat "$QUARANTINE_PANEL_DIR"/*)"
  out="$("$q" panel install 2>&1)" || fail "second install failed: $out"
  assert_eq "$before" "$(cat "$QUARANTINE_PANEL_DIR"/*)" "a second run keeps the state"
  assert_eq 1 "$(grep -c '^groupadd' "$CALLS")" "group made once"
}

test_panel_install_refusals() {
  fresh
  local out
  echo 'quarantine-panel:x:1234:' > "$GROUPS_FILE"
  out="$("$q" panel install 2>&1)" && fail "install went on with the wrong GID"
  assert_contains "$out" "groupmod -g 64710 quarantine-panel" "the fix"
  out="$(FAKE_UID=1000 "$q" panel install 2>&1)" && fail "install ran as non-root"
  assert_contains "$out" "as root" "root"
}

test_panel_install_units() {
  local s="$root/infra/panel/systemd/quarantine-panel-api.socket" v="$root/infra/panel/systemd/quarantine-panel-api@.service"
  local line
  for line in ListenStream=/run/quarantine-panel/api.sock SocketMode=0660 SocketGroup=quarantine-panel DirectoryMode=0750 Accept=yes; do
    grep -qx "$line" "$s" || fail "socket: no $line"
  done
  for line in "ExecStart=/usr/local/bin/quarantine panel api" StandardOutput=socket StandardError=journal SyslogIdentifier=quarantine-panel RuntimeMaxSec=90 NoNewPrivileges=yes CollectMode=inactive-or-failed; do
    grep -qx "$line" "$v" || fail "service: no $line"
  done
}

test_panel_install_access() {
  fresh
  assert_eq view "$("$q" panel access 2>/dev/null)" "default"
  "$q" panel access manage >/dev/null 2>&1 || fail "manage"
  assert_eq manage "$("$q" panel access 2>/dev/null)" "stored"
  assert_eq 640 "$(mode "$QUARANTINE_PANEL_DIR/access")" "file mode"
  assert_contains "$(cat "$CALLS")" "chgrp quarantine-panel $QUARANTINE_PANEL_DIR/.access" "the agent's group can read it"
  # Without root the folder cannot be read: an error, never a guess.
  assert_fails "access as a normal user" env FAKE_UID=1000 "$q" panel access
  assert_fails "list as a normal user" env FAKE_UID=1000 "$q" panel list
  "$q" panel access people >/dev/null 2>&1 || fail "people"
  assert_eq people "$("$q" panel access 2>/dev/null)" "people stored"
  echo peoples > "$QUARANTINE_PANEL_DIR/access"
  assert_eq view "$("$q" panel access 2>/dev/null)" "a word it doesn't know counts as view"
  "$q" panel access manage >/dev/null 2>&1 || fail "manage again"
  assert_fails "admin is refused" "$q" panel access admin
  assert_eq manage "$("$q" panel access 2>/dev/null)" "unchanged after a refusal"
  "$q" panel access view >/dev/null 2>&1 || fail "view"
  assert_eq view "$("$q" panel access 2>/dev/null)" "back to view"
  fresh bare
  local out; out="$("$q" panel access manage 2>&1)" && fail "access before install"
  assert_contains "$out" "quarantine panel install" "says what to run first"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_panel_install'); do "$t"; done
