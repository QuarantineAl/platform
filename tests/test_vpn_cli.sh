#!/usr/bin/env bash
# End-to-end tests for `quarantine vpn add|remove|list|up|down` and the VPN
# part of `start`, through a copy of bin/quarantine in a temp repo.
#
# The fakes and the temp repo come from tests/vpn_fakes.sh.
# shellcheck source=tests/vpn_fakes.sh
source "$(dirname "$0")/vpn_fakes.sh"

test_vpn_cli_add() {
  fresh
  local out
  out="$("$q" vpn add laptop --full 2>&1)" || fail "vpn add failed: $out"
  assert_contains "$out" "PrivateKey = $PRIV" "profile has the private key"
  assert_contains "$out" "Address = 10.67.0.2/32" "first full address"
  assert_contains "$out" "DNS = 1.1.1.1, 9.9.9.9" "default DNS"
  assert_contains "$out" "PublicKey = $SERVER_PUB" "server public key"
  assert_contains "$out" "Endpoint = vpn.example.test:51820" "default endpoint"
  assert_contains "$out" "AllowedIPs = 0.0.0.0/0, ::/0" "all IPv4 and IPv6 go through the tunnel"
  assert_contains "$out" "PersistentKeepalive = 25" "keepalive"
  assert_contains "$out" "This is the only time this profile is shown." "only-time line"
  assert_contains "$(cat "$CALLS")" "wg set wg-quarantine peer $PUB allowed-ips 10.67.0.2/32" "peer added live"
  if grep -rq "$PRIV" "$QUARANTINE_VPN_DIR"; then fail "client private key found on disk"; fi
  assert_contains "$(cat "$QUARANTINE_VPN_DIR/peers.json")" "$PUB" "public key stored"
  assert_contains "$(cat "$QUARANTINE_VPN_DIR/audit.log")" "@" "audit has who"
  out="$("$q" vpn add phone --internet-only 2>&1)" || fail "second add failed"
  assert_contains "$out" "Address = 10.67.0.128/32" "internet-only half"
}

test_vpn_cli_add_settings() {
  fresh
  printf 'VPN_ENDPOINT=vpn.other.test\nVPN_PORT=51999\nVPN_DNS=8.8.8.8\n' > "$repo/environments/dev/settings.env"
  local out
  out="$("$q" vpn add laptop --full 2>&1)" || fail "vpn add failed: $out"
  rm -f "$repo/environments/dev/settings.env"
  assert_contains "$out" "Endpoint = vpn.other.test:51999" "settings endpoint and port"
  assert_contains "$out" "DNS = 8.8.8.8" "settings DNS"
}

test_vpn_cli_add_errors() {
  fresh
  assert_contains "$("$q" vpn add laptop 2>&1)" "usage" "kind is required"
  assert_contains "$("$q" vpn add Bad --full 2>&1)" "invalid_name" "bad name"
  "$q" vpn add laptop --full >/dev/null 2>&1
  assert_contains "$("$q" vpn add laptop --full 2>&1)" "exists" "duplicate"
  rm "$QUARANTINE_VPN_DIR/server.key"
  assert_contains "$("$q" vpn add other --full 2>&1)" "vpn install" "not installed"
}

# A profile that could not be printed is not kept: nobody has its key.
test_vpn_cli_add_render_fails() {
  fresh
  local out
  out="$(FAKE_SERVER_PUB_FAIL=1 "$q" vpn add laptop --full 2>&1)" && fail "add succeeded without a profile"
  assert_eq "0" "$(yq -p json -oy '.peers | length' "$QUARANTINE_VPN_DIR/peers.json")" "peer rolled back"
  if grep -q "wg set wg-quarantine peer $PUB allowed-ips" "$CALLS"; then fail "peer added live"; fi
  "$q" vpn add laptop --full >/dev/null 2>&1 || fail "the name is not free again"
}

# The audit log must take the line, or the change is undone.
test_vpn_cli_add_audit_fails() {
  fresh
  mkdir "$QUARANTINE_VPN_DIR/audit.log"
  local out
  out="$("$q" vpn add laptop --full 2>&1)" && fail "add succeeded without an audit line"
  assert_contains "$out" "audit" "says the audit log failed"
  assert_eq "0" "$(yq -p json -oy '.peers | length' "$QUARANTINE_VPN_DIR/peers.json" 2>/dev/null || echo 0)" "peer rolled back"
  if grep -q "PrivateKey" <<< "$out"; then fail "profile printed"; fi
  rmdir "$QUARANTINE_VPN_DIR/audit.log"
  "$q" vpn add laptop --full >/dev/null 2>&1 || fail "add after audit fix failed"
  mkdir -p "$d/x"; mv "$QUARANTINE_VPN_DIR/audit.log" "$d/x/"; mkdir "$QUARANTINE_VPN_DIR/audit.log"
  out="$("$q" vpn remove laptop 2>&1)" && fail "remove succeeded without an audit line"
  assert_eq "1" "$(yq -p json -oy '.peers | length' "$QUARANTINE_VPN_DIR/peers.json")" "remove rolled back"
}

test_vpn_cli_remove_unknown() {
  fresh
  local out
  out="$("$q" vpn remove nobody 2>&1)" && fail "remove of an unknown profile succeeded"
  assert_contains "$out" "not_found" "remove nobody"
}

test_vpn_cli_remove() {
  fresh
  "$q" vpn add laptop --full >/dev/null 2>&1
  : > "$CALLS"
  "$q" vpn remove laptop >/dev/null 2>&1 || fail "remove failed"
  assert_contains "$(cat "$CALLS")" "wg set wg-quarantine peer $PUB remove" "peer dropped live"
  assert_eq "0" "$(yq -p json -oy '.peers | length' "$QUARANTINE_VPN_DIR/peers.json")" "peer removed from peers.json"
}

test_vpn_cli_list_json() {
  fresh
  "$q" vpn add laptop --full >/dev/null 2>&1
  "$q" vpn add phone --internet-only >/dev/null 2>&1
  export FAKE_DUMP_PEER="$PUB" FAKE_HANDSHAKE=1700000000 FAKE_RX=1234 FAKE_TX=5678
  local out
  out="$("$q" vpn list --json 2>&1)" || fail "list failed: $out"
  printf '%s' "$out" | yq -p json -e '. | type == "!!seq"' >/dev/null 2>&1 || fail "list --json is not a JSON array: $out"
  assert_eq "1700000000" "$(printf '%s' "$out" | yq -p json '.[0].last_handshake')" "handshake from wg dump"
  assert_eq "1234" "$(printf '%s' "$out" | yq -p json '.[0].rx_bytes')" "rx from wg dump"
  assert_eq "5678" "$(printf '%s' "$out" | yq -p json '.[0].tx_bytes')" "tx from wg dump"
  assert_eq "laptop" "$(printf '%s' "$out" | yq -p json '.[0].name')" "name"
  # Stock Ubuntu has no `column`; the table must not need it.
  printf '#!/usr/bin/env bash\necho "column: command not found" >&2; exit 127\n' > "$fakes/column"
  chmod +x "$fakes/column"
  out="$("$q" vpn list 2>&1)" || fail "vpn list failed without column: $out"
  rm "$fakes/column"
  case "$out" in *"not found"*) fail "vpn list calls column: $out" ;; esac
  assert_contains "$out" "NAME" "table header"
  assert_contains "$out" "LAST-SEEN" "table header last-seen"
  assert_contains "$out" "10.67.0.128" "table row"
  unset FAKE_DUMP_PEER
  # Never connected, and no peers at all.
  out="$("$q" vpn list --json 2>&1)"
  assert_eq "null" "$(printf '%s' "$out" | yq -p json '.[0].last_handshake')" "no handshake is null"
  rm "$QUARANTINE_VPN_DIR/peers.json"
  assert_eq "[]" "$("$q" vpn list --json 2>&1)" "no profiles"
}

test_vpn_cli_add_stdout_is_the_profile() {
  # `vpn add x > x.conf` must give a file wg-quick accepts: the note goes to stderr.
  fresh
  local stdout
  stdout="$("$q" vpn add laptop --full 2>/dev/null)" || fail "vpn add failed"
  case "$stdout" in *"only time"*) fail "the note is on stdout, so it ends up in a saved profile" ;; esac
  assert_contains "$stdout" "PrivateKey = $PRIV" "profile on stdout"
}

test_vpn_cli_in_container() {
  fresh
  QUARANTINE_IN_CONTAINER=1 "$q" vpn up >/dev/null 2>&1 || fail "vpn up in a container failed"
  local log; log="$(cat "$CALLS")"
  assert_contains "$log" "docker run --rm --pull never --log-driver none --privileged --pid=host --net=host --entrypoint nsenter" "runs on the host"
  assert_contains "$log" "sha256:ownimage" "uses its own image"
  case "$log" in *"-- $home/bin/quarantine vpn up") ;; *) fail "last docker call does not end with 'vpn up': $log" ;; esac
  if grep -qE '^(iptables|wg|systemctl) ' "$CALLS"; then fail "a local iptables/wg/systemctl call was made"; fi
  # Arguments are separate words, never re-parsed.
  : > "$CALLS"
  QUARANTINE_IN_CONTAINER=1 "$q" vpn add 'a b;c' --full >/dev/null 2>&1
  assert_contains "$(cat "$CALLS")" "-- $home/bin/quarantine vpn add a b;c --full" "arguments passed through"
}

test_vpn_start_not_installed() {
  fresh
  rm "$QUARANTINE_VPN_DIR/server.key"
  printf 'vpn: true\napps: []\n' > "$repo/environments/dev/manifest.yaml"
  local out
  out="$("$q" start 2>&1)" && fail "start succeeded without the VPN installed"
  assert_contains "$out" "quarantine vpn install" "start says what to run"
  if grep -q "compose up" "$CALLS"; then fail "compose was called before the check"; fi
}

test_vpn_start_in_container() {
  fresh
  printf 'vpn: true\napps: []\n' > "$repo/environments/dev/manifest.yaml"
  printf 'services: {}\n' > "$repo/environments/dev/compose.yaml"
  : > "$repo/environments/dev/secrets.sops.yaml"
  mkdir -p "$d/keys" "$repo/provisioners"
  : > "$d/keys/age-dev.txt"
  for c in postgres zitadel; do printf '#!/usr/bin/env bash\nexit 0\n' > "$repo/provisioners/$c.sh"; done
  chmod +x "$repo"/provisioners/*.sh
  local out
  out="$(QUARANTINE_IN_CONTAINER=1 QUARANTINE_SKIP_RUNNER=true QUARANTINE_KEYS_DIR="$d/keys" "$q" start 2>&1)" \
    || fail "start failed: $out"
  local log up run
  log="$(cat "$CALLS")"
  up="$(grep -n 'compose.* up ' "$CALLS" | tail -n1 | cut -d: -f1)"
  run="$(grep -n 'docker run .*nsenter' "$CALLS" | tail -n1 | cut -d: -f1)"
  [[ -n "$up" && -n "$run" ]] || fail "no compose up or helper call in: $log"
  (( run > up )) || fail "vpn up ran before the apps were up"
  assert_contains "$log" "-- $home/bin/quarantine vpn up" "start runs vpn up on the server"
  if grep -qE '^(iptables|wg|systemctl) ' "$CALLS"; then fail "a local iptables/wg call was made"; fi
}

for t in $(declare -F | awk '{print $3}' | grep '^test_vpn_'); do "$t"; done
