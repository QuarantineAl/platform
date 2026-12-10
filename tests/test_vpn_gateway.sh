#!/usr/bin/env bash
# Tests for the vpn-gateway component: the compose file, the generated
# haproxy.cfg, and vpn_gateway_sync (with a fake docker on PATH).
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/catalog.sh"
source "$root/lib/envfile.sh"
source "$root/lib/assemble.sh"
source "$root/lib/vpn.sh"
export TMPDIR="$HARNESS_TMP"
base="$(cd -P "$HARNESS_TMP" && pwd)"
unset VPN_SERVICES VPN_GATEWAY_IP VPN_GATEWAY_SUBNET

gw_file="infra/vpn/vpn-gateway/compose.yaml"

test_vpn_gateway_assemble() {
  local org="$base/org" env_dir
  env_dir="$org/environments/dev"
  mkdir -p "$env_dir"
  printf 'apps: []\n' > "$org/catalog.org.yaml"
  printf 'apps: []\n' > "$env_dir/manifest.yaml"
  unset QUARANTINE_CATALOG_FILE
  assemble_compose "$root" "$org" dev >/dev/null || fail "assemble failed without vpn"
  if grep -q "vpn-gateway" "$env_dir/compose.generated.yaml"; then fail "gateway included without vpn: true"; fi
  printf 'apps: []\nvpn: true\n' > "$env_dir/manifest.yaml"
  assemble_compose "$root" "$org" dev >/dev/null || fail "assemble failed with vpn"
  assert_contains "$(cat "$env_dir/compose.generated.yaml")" "$gw_file" "gateway included with vpn: true"
  printf 'disable:\n  - vpn-gateway\n' > "$org/quarantine.yaml"
  assemble_compose "$root" "$org" dev >/dev/null || fail "assemble failed with disable"
  if grep -q "vpn-gateway" "$env_dir/compose.generated.yaml"; then fail "disable: vpn-gateway ignored"; fi
}

test_vpn_gateway_compose() {
  local cfg
  cfg="$(cd "$root" && docker compose -f "$gw_file" --env-file defaults.env config 2>&1)" || fail "compose config failed: $cfg"
  if grep -q 'ports:' <<< "$cfg"; then fail "gateway publishes ports"; fi
  assert_contains "$cfg" "ipv4_address: 10.67.255.2" "fixed address"
  assert_contains "$cfg" "subnet: 10.67.255.0/29" "gateway subnet"
  assert_contains "$cfg" "container_name: quarantine-vpn-gateway" "container name"
}

render_with_ip() { (VPN_GATEWAY_IP="$1" vpn_gateway_render) >/dev/null 2>&1; }

test_vpn_gateway_cfg() {
  local cfg
  cfg="$(vpn_gateway_render)"
  assert_contains "$cfg" "mode tcp" "tcp mode"
  assert_contains "$cfg" "listen postgres-5432" "postgres listen"
  # Only on its own VPN address, never on the service networks it joins.
  assert_contains "$cfg" "bind 10.67.255.2:5432" "postgres bind"
  if grep -q 'bind \*' <<< "$cfg"; then fail "gateway binds on every network"; fi
  assert_contains "$cfg" "listen garage-3903" "garage listen"
  assert_contains "$cfg" "server s postgres:5432" "server by container name"
  assert_contains "$cfg" "server s garage:3903" "garage server"
  if grep -qE 'server s quarantine-(db|garage-admin)' <<< "$cfg"; then fail "server uses the network name"; fi
  assert_contains "$(VPN_GATEWAY_IP=10.1.2.3 vpn_gateway_render)" "bind 10.1.2.3:5432" "bind follows VPN_GATEWAY_IP"
  assert_fails "bad VPN_GATEWAY_IP refused" render_with_ip "10.1.2"
  assert_contains "$cfg" "resolvers docker" "resolvers section"
  assert_contains "$cfg" "nameserver d 127.0.0.11:53" "docker dns"
  assert_contains "$cfg" "init-addr none" "no start-up resolve failure"
}

test_vpn_gateway_sync() {
  local d fakes out
  d="$(mktemp -d "$base/gw.XXXXXX")"
  fakes="$d/fakes"
  mkdir -p "$fakes"
  export CALLS="$d/calls.log" VPN_DIR="$d/vpn" FAKE_CONNECTED="$d/connected"
  : > "$CALLS"
  : > "$FAKE_CONNECTED"
  cat > "$fakes/docker" <<'EOF'
#!/usr/bin/env bash
# FAKE_NO_GATEWAY=1: the gateway container does not exist.
# The network quarantine-garage-admin never exists.
echo "docker $*" >> "$CALLS"
case "$1 $2" in
  "container inspect") [[ "${FAKE_NO_GATEWAY:-}" == 1 ]] && exit 1; xargs < "$FAKE_CONNECTED" ;;
  "network inspect") [[ "$3" != quarantine-garage-admin ]] ;;
  "network connect") echo "$3" >> "$FAKE_CONNECTED" ;;
esac
EOF
  chmod +x "$fakes/docker"
  out="$(PATH="$fakes:$PATH"; vpn_gateway_sync 2>&1)" || fail "sync failed: $out"
  assert_contains "$out" "quarantine-garage-admin does not exist; garage is not reachable over the VPN" "warns about missing network"
  assert_contains "$(cat "$CALLS")" "docker network connect quarantine-db quarantine-vpn-gateway" "connects the db network"
  if grep -q "network connect quarantine-garage-admin" "$CALLS"; then fail "connected a missing network"; fi
  assert_contains "$(cat "$VPN_DIR/gateway/haproxy.cfg")" "listen postgres-5432" "cfg written"
  assert_eq "755" "$(stat -c %a "$VPN_DIR/gateway" 2>/dev/null || stat -f %Lp "$VPN_DIR/gateway")" "gateway dir mode"
  assert_eq "644" "$(stat -c %a "$VPN_DIR/gateway/haproxy.cfg" 2>/dev/null || stat -f %Lp "$VPN_DIR/gateway/haproxy.cfg")" "cfg mode"
  assert_contains "$(cat "$CALLS")" "docker restart quarantine-vpn-gateway" "first run restarts"
  : > "$CALLS"
  (PATH="$fakes:$PATH"; vpn_gateway_sync >/dev/null 2>&1) || fail "second sync failed"
  if grep -qE "restart|network connect" "$CALLS"; then fail "second run changed things: $(cat "$CALLS")"; fi
  # A bad VPN_SERVICES fails the sync and leaves the cfg and container alone.
  cp "$VPN_DIR/gateway/haproxy.cfg" "$d/before.cfg"
  : > "$CALLS"
  if (PATH="$fakes:$PATH"; VPN_SERVICES="bogus" vpn_gateway_sync) >/dev/null 2>&1; then fail "sync succeeded with bad VPN_SERVICES"; fi
  assert_eq "$(cat "$d/before.cfg")" "$(cat "$VPN_DIR/gateway/haproxy.cfg")" "cfg unchanged after bad services"
  if grep -q restart "$CALLS"; then fail "restarted after bad services"; fi
  # No container yet: warns and does not fail.
  out="$(PATH="$fakes:$PATH"; FAKE_NO_GATEWAY=1 vpn_gateway_sync 2>&1)" || fail "sync failed without container"
  assert_contains "$out" "vpn-gateway" "warns when the container is missing"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_vpn_gateway'); do "$t"; done
