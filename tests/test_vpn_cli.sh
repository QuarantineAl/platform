#!/usr/bin/env bash
# End-to-end tests for `quarantine vpn add|remove|list|up|down` and the VPN
# part of `start`, through a copy of bin/quarantine in a temp repo.
#
# Fake docker, wg, flock, sops, age-keygen and qrencode on PATH log their
# calls; nothing touches the real host. FAKE_* variables change what they print.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"

fakes="$base/fakes"
mkdir -p "$fakes"
export CALLS="$base/calls.log"
PRIV="PPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPP="
PUB="UUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUU="
SERVER_KEY="SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS="
SERVER_PUB="VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV="
export PRIV PUB SERVER_KEY SERVER_PUB

cat > "$fakes/wg" <<'FAKE'
#!/usr/bin/env bash
echo "wg $*" >> "$CALLS"
case "$1" in
  genkey) echo "$PRIV" ;;
  pubkey) if [[ -t 0 ]]; then exit 1; fi
          k="$(cat)"; if [[ "$k" == "$SERVER_KEY" ]]; then echo "$SERVER_PUB"; else echo "$PUB"; fi ;;
  show) printf 'SERVERPRIV\tSERVERPUB\t51820\toff\n'
        [[ -n "${FAKE_DUMP_PEER:-}" ]] && printf '%s\t(none)\t1.2.3.4:5555\t10.67.0.2/32\t%s\t%s\t%s\t25\n' "$FAKE_DUMP_PEER" "$FAKE_HANDSHAKE" "$FAKE_RX" "$FAKE_TX"
        exit 0 ;;
esac
exit 0
FAKE
cat > "$fakes/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in
  inspect) case "$*" in *State.Health*) echo healthy ;; *) echo "sha256:ownimage" ;; esac ;;
esac
exit 0
FAKE
# sops prints just the platform secrets `start` insists on.
cat > "$fakes/sops" <<'FAKE'
#!/usr/bin/env bash
cat <<'YAML'
core:
  traefik: {cloudflare_api_token: t}
  postgres: {admin_password: p}
  zitadel: {masterkey: m, admin_password: a, db_password: d}
  oauth2_proxy: {cookie_secret: c}
YAML
FAKE
cat > "$fakes/qrencode" <<'FAKE'
#!/usr/bin/env bash
echo "qrencode $*" >> "$CALLS"
FAKE
for c in flock age-keygen iptables systemctl; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$CALLS"\nexit 0\n' "$c" > "$fakes/$c"
done
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"

d="$(mktemp -d "$HARNESS_TMP/vpncli.XXXXXX")"
repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
cp "$root/defaults.env" "$repo/"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
export QUARANTINE_VPN_DIR="$d/vpn"
export QUARANTINE_IN_CONTAINER=0
q="$repo/bin/quarantine"
home="$(cd -P "$repo" && pwd)"

# fresh — an empty, installed VPN state.
fresh() {
  rm -rf "$QUARANTINE_VPN_DIR"; mkdir -p "$QUARANTINE_VPN_DIR"; chmod 700 "$QUARANTINE_VPN_DIR"
  printf '%s\n' "$SERVER_KEY" > "$QUARANTINE_VPN_DIR/server.key"
  : > "$CALLS"
}

test_vpn_cli_add() {
  fresh
  local out
  out="$("$q" vpn add laptop --full 2>&1)" || fail "vpn add failed: $out"
  assert_contains "$out" "PrivateKey = $PRIV" "profile has the private key"
  assert_contains "$out" "Address = 10.67.0.2/32" "first full address"
  assert_contains "$out" "DNS = 1.1.1.1, 9.9.9.9" "default DNS"
  assert_contains "$out" "PublicKey = $SERVER_PUB" "server public key"
  assert_contains "$out" "Endpoint = vpn.example.test:51820" "default endpoint"
  assert_contains "$out" "AllowedIPs = 0.0.0.0/0" "allowed ips"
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
  out="$("$q" vpn list 2>&1)"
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
