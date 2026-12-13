#!/usr/bin/env bash
# Tests for the VPN settings, the `vpn: true` manifest flag and the VPN
# rules of `quarantine check`. Renders with Docker.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/vpn.sh"
export TMPDIR="$HARNESS_TMP"
base="$(cd -P "$HARNESS_TMP" && pwd)"

# check <args...> — runs the CLI; sets $out (stdout+stderr) and $rc.
check() {
  rc=0
  out="$(unset QUARANTINE_CATALOG_FILE QUARANTINE_REPO; bash "$root/bin/quarantine" check "$@" 2>&1)" || rc=$?
}

# --- unit: settings parsers -------------------------------------------------
assert_eq "10.67.0" "$(vpn_subnet_prefix 10.67.0.0/24)" "prefix of a private /24"
assert_eq "192.168.5" "$(vpn_subnet_prefix 192.168.5.0/24)" "prefix of a 192.168 /24"
assert_eq "172.20.1" "$(vpn_subnet_prefix 172.20.1.0/24)" "prefix of a 172.16/12 /24"
for bad in 10.67.0.0/16 8.8.8.0/24 172.32.0.0/24 10.67.0.0 foo 10.67.0.0/24x 10.67.300.0/24; do
  assert_fails "vpn_subnet_prefix refuses $bad" vpn_subnet_prefix "$bad"
done
assert_eq $'postgres 5432 quarantine-db\ngarage 3903 quarantine-garage-admin' \
  "$(vpn_services_parse "postgres:5432@quarantine-db,garage:3903@quarantine-garage-admin")" "services parse"
for bad in postgres:5432 postgres@net :5432@net postgres:abc@net postgres:5432@ "a:1@b,,c:2@d" "a:5432@n,b:5432@m"; do
  assert_fails "vpn_services_parse refuses '$bad'" vpn_services_parse "$bad"
done
# iptables multiport takes at most 15 ports.
many=""; for i in $(seq 1 15); do many+="${many:+,}s${i}:$((1000 + i))@n"; done
assert_eq "15" "$(vpn_services_parse "$many" | wc -l | tr -d ' ')" "15 services are fine"
assert_fails "16 services refused" vpn_services_parse "${many},s16:1016@n"

m="$base/m.yaml"
printf 'vpn: true\napps: []\n' > "$m"; vpn_enabled "$m" || fail "vpn: true is enabled"
printf 'vpn: false\n' > "$m"; ! vpn_enabled "$m" || fail "vpn: false is not enabled"
printf 'apps: []\n' > "$m"; ! vpn_enabled "$m" || fail "no vpn key is not enabled"

# --- fixture org ------------------------------------------------------------
org="$base/org"
dev="$org/environments/dev"
# vpn-ui comes from the core catalog.
mkdir -p "$dev"
printf 'schema: 1\n' > "$org/quarantine.yaml"
printf 'apps:\n  - name: vpn-ui\n' > "$dev/manifest.yaml"
: > "$dev/settings.env"

check --org "$org" --env dev
assert_eq "1" "$rc" "vpn-ui without vpn: true fails"
assert_contains "$out" "vpn-ui needs vpn: true" "message names the flag"

printf 'vpn: true\napps:\n  - name: vpn-ui\n' > "$dev/manifest.yaml"
check --org "$org" --env dev
assert_eq "0" "$rc" "vpn: true with the defaults passes: $out"

# Each bad setting fails with a clear message.
try() { # try <settings line> <expected text>
  printf '%s\n' "$1" > "$dev/settings.env"
  check --org "$org" --env dev
  assert_eq "1" "$rc" "$1 fails"
  assert_contains "$out" "$2" "$1: message"
}
try "VPN_SUBNET=10.67.0.0/16" "VPN_SUBNET must be a private /24"
try "VPN_SUBNET=8.8.8.0/24" "VPN_SUBNET must be a private /24"
try "VPN_GATEWAY_SUBNET=10.67.0.0/29" "overlap"
try "VPN_GATEWAY_IP=172.31.68.2" "VPN_GATEWAY_IP"
try "VPN_SUBNET=10.67.255.0/24" "overlap"
# Network address, Docker's bridge gateway (.1) and broadcast are not usable.
try "VPN_GATEWAY_IP=10.67.255.0" "VPN_GATEWAY_IP"
try "VPN_GATEWAY_IP=10.67.255.1" "Docker"
try "VPN_GATEWAY_IP=10.67.255.7" "VPN_GATEWAY_IP"
try "VPN_SERVICES=a:5432@n,b:5432@m" "5432"
try "VPN_SERVICES=${many},s16:1016@n" "15"
# A malformed gateway subnet says so, with no misleading follow-up message.
try "VPN_GATEWAY_SUBNET=300.1.1.0/29" "300.1.1.0"
if grep -qE "overlap|inside" <<< "$out"; then fail "malformed subnet gave a misleading message: $out"; fi
try "VPN_SERVICES=postgres:5432" "container:port@network"
try "VPN_PORT=0" "VPN_PORT"
try "VPN_PORT=abc" "VPN_PORT"

# A custom but valid set passes; an empty VPN_ENDPOINT is allowed.
printf 'VPN_SUBNET=10.99.0.0/24\nVPN_ENDPOINT=\nVPN_PORT=51821\n' > "$dev/settings.env"
check --org "$org" --env dev
assert_eq "0" "$rc" "valid custom settings pass: $out"

# Without vpn: true and without vpn-ui, the rules do not run.
printf 'apps: []\n' > "$dev/manifest.yaml"
printf 'VPN_SUBNET=8.8.8.0/24\n' > "$dev/settings.env"
check --org "$org" --env dev
assert_eq "0" "$rc" "VPN rules are off when the VPN is not used: $out"
