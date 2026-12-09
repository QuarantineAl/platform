#!/usr/bin/env bash
# Tests for `vpn up` / `vpn down`: the server WireGuard config, the firewall
# rules and how they are applied.
#
# Nothing touches the real host: fake wg, wg-quick, systemctl, iptables, ip
# and ufw on PATH log their calls, and QUARANTINE_HOST_ROOT points /etc at a
# scratch folder. The fake iptables keeps its rules in a file, so -C, -S and
# -D answer like the real one. FAKE_* variables change what the fakes report.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/vpn.sh"
base="$(cd -P "$HARNESS_TMP" && pwd)"
unset VPN_PORT VPN_SUBNET VPN_SERVICES VPN_GATEWAY_IP
KEY_A="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
SERVER_KEY="SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS="
KEY_B="BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="

fakes="$base/fakes"
mkdir -p "$fakes"
export CALLS="$base/calls.log"

cat > "$fakes/iptables" <<'EOF'
#!/usr/bin/env bash
# Rules are kept as "<table> <chain> <args>" lines in $FAKE_FW/rules, chains
# as "<table> <chain>" lines in $FAKE_FW/chains. Tests may seed rules with
# a quoted comment, as -S prints it on some builds.
echo "iptables $*" >> "$CALLS"
mkdir -p "$FAKE_FW"; touch "$FAKE_FW/rules" "$FAKE_FW/chains"
table=filter
[[ "$1" == "-t" ]] && { table="$2"; shift 2; }
op="$1" chain="$2"; shift 2
[[ "$op" == "-I" && "${1:-}" =~ ^[0-9]+$ ]] && shift
line="$table $chain $*"
# Quotes around a comment are display only: -C/-D compare without them.
plain() { sed 's/"//g' "$FAKE_FW/rules"; }
builtin_chain() { [[ "$1" =~ ^(INPUT|FORWARD|OUTPUT|PREROUTING|POSTROUTING|DOCKER-USER)$ ]]; }
exists() { builtin_chain "$chain" || grep -qxF "$table $chain" "$FAKE_FW/chains"; }
case "$op" in
  -N) exists && exit 1; echo "$table $chain" >> "$FAKE_FW/chains" ;;
  -L) exists ;;
  -F) exists || exit 1; grep -v "^$table $chain " "$FAKE_FW/rules" > "$FAKE_FW/t"; mv "$FAKE_FW/t" "$FAKE_FW/rules" ;;
  -X) exists || exit 1; grep -vxF "$table $chain" "$FAKE_FW/chains" > "$FAKE_FW/t"; mv "$FAKE_FW/t" "$FAKE_FW/chains" ;;
  -A|-I) exists || exit 1; echo "$line" >> "$FAKE_FW/rules" ;;
  -C) plain | grep -qxF "$line" ;;
  -D) plain | grep -qxF "$line" || exit 1
      awk -v l="$line" '{ p = $0; gsub(/"/, "", p) } !done && p == l { done = 1; next } { print }' "$FAKE_FW/rules" > "$FAKE_FW/t"
      mv "$FAKE_FW/t" "$FAKE_FW/rules" ;;
  -S) grep "^$table $chain " "$FAKE_FW/rules" | sed "s/^$table $chain /-A $chain /" ;;
  *) exit 2 ;;
esac
EOF
cat > "$fakes/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
case "$*" in
  "is-active --quiet wg-quick@wg-quarantine") [[ -e "$FAKE_FW/wg-up" ]] ;;
  "enable --now wg-quick@wg-quarantine") touch "$FAKE_FW/wg-up" ;;
  "disable --now wg-quick@wg-quarantine") rm -f "$FAKE_FW/wg-up" ;;
esac
EOF
cat > "$fakes/wg" <<'EOF'
#!/usr/bin/env bash
echo "wg $*" >> "$CALLS"
EOF
cat > "$fakes/wg-quick" <<'EOF'
#!/usr/bin/env bash
echo "wg-quick $*" >> "$CALLS"
[[ "$1" == strip && -f "$2" ]] && grep -v '^#' "$2"
EOF
cat > "$fakes/ip" <<'EOF'
#!/usr/bin/env bash
echo "ip $*" >> "$CALLS"
case "$*" in
  "-4 route show default") echo "default via 65.75.201.1 dev eth0 proto static" ;;
  "-4 route") printf '%s\n' "default via 65.75.201.1 dev eth0 proto static" \
                "172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1" \
                ${FAKE_ROUTE:+"$FAKE_ROUTE"} ;;
  "-4 -o addr show dev eth0") echo "2: eth0    inet 65.75.201.87/32 scope global eth0\\       valid_lft forever" ;;
  *) exit 1 ;;
esac
EOF
cat > "$fakes/ufw" <<'EOF'
#!/usr/bin/env bash
echo "ufw $*" >> "$CALLS"
printf '%s\n' "${FAKE_UFW:-Status: inactive}"
EOF
chmod +x "$fakes"/*
PATH="$fakes:$PATH"

# fresh — new scratch host root, state dir and fake firewall; two profiles
# (one of each kind) and a server key.
fresh() {
  local d
  d="$(mktemp -d "$base/host.XXXXXX")"
  export QUARANTINE_HOST_ROOT="$d/root" VPN_DIR="$d/vpn" FAKE_FW="$d/fw"
  unset FAKE_ROUTE FAKE_UFW
  mkdir -p "$VPN_DIR" "$QUARANTINE_HOST_ROOT" "$FAKE_FW"
  printf '%s\n' "$SERVER_KEY" > "$VPN_DIR/server.key"
  cat > "$VPN_DIR/peers.json" <<JSON
{"peers":[
 {"name":"laptop","kind":"full","public_key":"$KEY_A","address":"10.67.0.2","created_at":"x","created_by":"me"},
 {"name":"phone","kind":"internet-only","public_key":"$KEY_B","address":"10.67.0.128","created_at":"x","created_by":"me"}
]}
JSON
  : > "$CALLS"
}

# line_of <text> <needle> — number of the first line containing needle (0 if none).
line_of() { grep -nF -- "$2" <<< "$1" | head -1 | cut -d: -f1 || true; }

conf_path() { printf '%s' "$QUARANTINE_HOST_ROOT/etc/wireguard/wg-quarantine.conf"; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

test_vpn_server_conf() {
  fresh
  local conf
  conf="$(vpn_render_server_conf)"
  assert_contains "$conf" "ListenPort = 51820" "listen port"
  assert_contains "$conf" "Address = 10.67.0.1/24" "server address"
  assert_contains "$conf" "PrivateKey = $SERVER_KEY" "server key"
  assert_eq "2" "$(grep -c '^\[Peer\]' <<< "$conf")" "two peers"
  assert_contains "$conf" $'PublicKey = '"$KEY_A"$'\nAllowedIPs = 10.67.0.2/32' "full peer"
  assert_contains "$conf" $'PublicKey = '"$KEY_B"$'\nAllowedIPs = 10.67.0.128/32' "internet-only peer"
  if grep -qE 'PostUp|PostDown' <<< "$conf"; then fail "conf has PostUp/PostDown"; fi
}

test_vpn_server_conf_no_peers() {
  fresh
  rm "$VPN_DIR/peers.json"
  local conf
  conf="$( (vpn_render_server_conf) 2>&1)" || fail "no profiles: $conf"
  assert_contains "$conf" "Address = 10.67.0.1/24" "interface without profiles"
  if grep -q '^\[Peer\]' <<< "$conf"; then fail "peer block without profiles"; fi
}

test_vpn_server_conf_bad_peer() {
  local out
  # An internet-only profile in the full half would get full access.
  fresh
  sed -i.bak 's/"10.67.0.128"/"10.67.0.5"/' "$VPN_DIR/peers.json"
  out="$( (vpn_render_server_conf) 2>&1)" && fail "kind/address mismatch accepted"
  assert_contains "$out" "corrupt:" "kind/address mismatch"
  # A key with a newline could add lines (like PostUp) to the config.
  fresh
  sed -i.bak "s|\"$KEY_A\"|\"$KEY_A\\\\nPostUp = touch /x\"|" "$VPN_DIR/peers.json"
  out="$( (vpn_render_server_conf) 2>&1)" && fail "bad public key accepted"
  assert_contains "$out" "corrupt:" "bad public key"
}

test_vpn_rules_internet_only() {
  fresh
  local rules a b c
  rules="$(vpn_firewall_rules eth0 65.75.201.87)"
  a="$(line_of "$rules" "-s 10.67.0.0/24 -m conntrack --ctorigdst 65.75.201.87 --ctorigdstport 443 -j ACCEPT")"
  b="$(line_of "$rules" "-s 10.67.0.128/25 -d 172.16.0.0/12 -j DROP")"
  c="$(line_of "$rules" "-o eth0 -j ACCEPT")"
  [[ "$a" -gt 0 && "$b" -gt 0 && "$c" -gt 0 ]] || fail "missing rules: 443=$a drop=$b out=$c"
  (( a < b )) || fail "443 accept ($a) must come before the internet-only drops ($b)"
  local net n
  for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16; do
    n="$(line_of "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.128/25 -d $net -j DROP")"
    [[ "$n" -gt 0 ]] || fail "no internet-only drop for $net"
    (( n < c )) || fail "drop for $net ($n) must come before -o eth0 accept ($c)"
  done
  assert_contains "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/24 -m conntrack --ctorigdst 65.75.201.87 --ctorigdstport 80 -j ACCEPT" "port 80"
  assert_contains "$rules" "nat QUARANTINE-VPN-NAT -s 10.67.0.0/24 -o eth0 -j MASQUERADE" "masquerade"
  assert_eq "filter QUARANTINE-VPN-FWD -j DROP" "$(grep ' QUARANTINE-VPN-FWD ' <<< "$rules" | tail -1)" "FWD ends in DROP"
  assert_eq $'filter QUARANTINE-VPN-IN -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT\nfilter QUARANTINE-VPN-IN -j DROP' \
    "$(grep ' QUARANTINE-VPN-IN ' <<< "$rules")" "IN only lets replies back"
  assert_eq "filter QUARANTINE-VPN-FWD -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT" \
    "$(grep ' QUARANTINE-VPN-FWD ' <<< "$rules" | head -1)" "FWD starts with replies"
}

test_vpn_rules_full() {
  fresh
  local rules
  rules="$(vpn_firewall_rules eth0 65.75.201.87)"
  assert_contains "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/25 -d 172.31.67.2 -p tcp -m multiport --dports 5432,3903 -j ACCEPT" "full to gateway"
  assert_contains "$rules" "nat QUARANTINE-VPN-DNAT -i wg-quarantine -s 10.67.0.0/25 -d 10.67.0.1 -p tcp --dport 5432 -j DNAT --to-destination 172.31.67.2:5432" "dnat postgres"
  assert_contains "$rules" "nat QUARANTINE-VPN-DNAT -i wg-quarantine -s 10.67.0.0/25 -d 10.67.0.1 -p tcp --dport 3903 -j DNAT --to-destination 172.31.67.2:3903" "dnat garage"
  if grep -q '10.67.0.128/25.*ACCEPT' <<< "$rules"; then fail "internet-only half has an accept rule"; fi
  # Settings come from the environment.
  rules="$(VPN_SUBNET=10.9.9.0/24 VPN_SERVICES=db:15432@n VPN_GATEWAY_IP=172.31.99.2 vpn_firewall_rules ens3 1.2.3.4)"
  assert_contains "$rules" "nat QUARANTINE-VPN-DNAT -i wg-quarantine -s 10.9.9.0/25 -d 10.9.9.1 -p tcp --dport 15432 -j DNAT --to-destination 172.31.99.2:15432" "settings from env"
  assert_contains "$rules" "nat QUARANTINE-VPN-NAT -s 10.9.9.0/24 -o ens3 -j MASQUERADE" "subnet from env"
}

test_vpn_up_idempotent() {
  fresh
  (vpn_up) >/dev/null 2>&1 || fail "first vpn up failed: $( (vpn_up) 2>&1)"
  (vpn_up) >/dev/null 2>&1 || fail "second vpn up failed"
  local jump
  for jump in "-t filter -I DOCKER-USER 1 -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-FWD" \
              "-t filter -I INPUT 1 -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-IN" \
              "-t nat -I PREROUTING 1 -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-DNAT" \
              "-t nat -I POSTROUTING 1 -s 10.67.0.0/24 -m comment --comment quarantine-vpn -j QUARANTINE-VPN-NAT"; do
    assert_eq "1" "$(grep -cxF -- "iptables $jump" "$CALLS")" "jump added once: $jump"
  done
  assert_eq "1" "$(grep -c '^systemctl enable --now wg-quick@wg-quarantine$' "$CALLS")" "enabled once"
  assert_eq "1" "$(grep -c '^wg syncconf wg-quarantine ' "$CALLS")" "second run syncs"
  assert_eq "600" "$(mode "$(conf_path)")" "conf mode"
  # The chains hold exactly one copy of the rules after two runs.
  assert_eq "$(vpn_firewall_rules eth0 65.75.201.87)" \
    "$(grep ' QUARANTINE-VPN-' "$FAKE_FW/rules" | grep -v 'comment quarantine-vpn')" "chains refilled, not doubled"
}

test_vpn_up_not_installed() {
  fresh
  rm "$VPN_DIR/server.key"
  local out
  out="$( (vpn_up) 2>&1)" && fail "vpn up without server.key succeeded"
  assert_contains "$out" "quarantine vpn install" "install hint"
  [[ ! -e "$(conf_path)" ]] || fail "conf written without a key"
}

test_vpn_up_ufw_closed() {
  fresh
  local out
  export FAKE_UFW=$'Status: active\n\nTo                         Action      From\n--                         ------      ----\n22/tcp                     ALLOW       Anywhere'
  out="$( (vpn_up) 2>&1)" && fail "vpn up with closed ufw succeeded"
  assert_contains "$out" "ufw allow 51820/udp" "ufw hint"
  if grep -q '^iptables .*-I ' "$CALLS"; then fail "firewall changed although ufw is closed"; fi
  export FAKE_UFW=$'Status: active\n\nTo                         Action      From\n--                         ------      ----\n51820/udp                  ALLOW       Anywhere'
  (vpn_up) >/dev/null 2>&1 || fail "vpn up with the port allowed failed"
}

test_vpn_up_subnet_clash() {
  fresh
  local out
  export FAKE_ROUTE="10.67.0.0/24 dev wg0 proto kernel scope link src 10.67.0.1"
  out="$( (vpn_up) 2>&1)" && fail "vpn up with a clashing route succeeded"
  assert_contains "$out" "overlap" "overlap message"
  export FAKE_ROUTE="10.0.0.0/8 via 10.1.1.1 dev ens10"
  out="$( (vpn_up) 2>&1)" && fail "vpn up inside a wider route succeeded"
  assert_contains "$out" "overlap" "wider route"
  # Its own interface's route is fine.
  export FAKE_ROUTE="10.67.0.0/24 dev wg-quarantine proto kernel scope link src 10.67.0.1"
  (vpn_up) >/dev/null 2>&1 || fail "own route counted as a clash"
}

test_vpn_down() {
  fresh
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  (vpn_down) >/dev/null 2>&1 || fail "vpn down failed: $( (vpn_down) 2>&1)"
  if grep -q 'quarantine-vpn' "$FAKE_FW/rules"; then fail "jumps left: $(cat "$FAKE_FW/rules")"; fi
  if grep -q 'QUARANTINE-VPN' "$FAKE_FW/chains"; then fail "chains left: $(cat "$FAKE_FW/chains")"; fi
  [[ ! -s "$FAKE_FW/rules" ]] || fail "rules left: $(cat "$FAKE_FW/rules")"
  grep -qx 'systemctl disable --now wg-quick@wg-quarantine' "$CALLS" || fail "interface not disabled"
  [[ -f "$VPN_DIR/peers.json" ]] || fail "peers.json removed"
  [[ -f "$VPN_DIR/server.key" ]] || fail "server.key removed"
  (vpn_down) >/dev/null 2>&1 || fail "second vpn down failed"
}

# A jump left from an older VPN_SUBNET is found by its tag (quoted or not).
test_vpn_stale_jump() {
  fresh
  printf '%s\n' 'nat POSTROUTING -s 10.9.9.0/24 -m comment --comment "quarantine-vpn" -j QUARANTINE-VPN-NAT' \
    'filter INPUT -i wg-quarantine -m comment --comment quarantine-vpn-other -j ACCEPT' > "$FAKE_FW/rules"
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  if grep -q '10.9.9.0' "$FAKE_FW/rules"; then fail "stale jump kept by vpn up"; fi
  (vpn_down) >/dev/null 2>&1 || fail "vpn down failed"
  assert_eq "filter INPUT -i wg-quarantine -m comment --comment quarantine-vpn-other -j ACCEPT" "$(cat "$FAKE_FW/rules")" "only our tag removed"
}

test_vpn_down_leaves_others() {
  fresh

  echo "filter INPUT -i wg0 -j ACCEPT" > "$FAKE_FW/rules"
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  (vpn_down) >/dev/null 2>&1 || fail "vpn down failed"
  assert_eq "filter INPUT -i wg0 -j ACCEPT" "$(cat "$FAKE_FW/rules")" "other rules untouched"
  if grep -q 'wg0' "$CALLS"; then fail "wg0 touched: $(grep wg0 "$CALLS")"; fi
}

for t in $(declare -F | awk '{print $3}' | grep '^test_vpn_'); do "$t"; done
