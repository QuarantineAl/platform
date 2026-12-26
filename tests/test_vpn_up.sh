#!/usr/bin/env bash
# Tests for `vpn up` / `vpn down`: the server WireGuard config, the firewall
# rules and how they are applied.
#
# Nothing touches the real host: fake wg, wg-quick, systemctl, iptables, ip
# and ufw on PATH log their calls, and QUARANTINE_HOST_ROOT points /etc at a
# scratch folder. The fake iptables and iptables-restore keep their rules in
# order in a file, so -I, -C, -S and -D answer like the real ones. FAKE_* variables change what the fakes report.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/vpn.sh"
base="$(cd -P "$HARNESS_TMP" && pwd)"
unset VPN_PORT VPN_SUBNET VPN_SERVICES VPN_GATEWAY_IP TRAEFIK_HTTP_PORT TRAEFIK_HTTPS_PORT
KEY_A="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
SERVER_KEY="SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS="
KEY_B="BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="

fakes="$base/fakes"
mkdir -p "$fakes"
export CALLS="$base/calls.log"

cat > "$fakes/iptables" <<'EOF'
#!/usr/bin/env bash
# Rules are kept in order as "<table> <chain> <args>" lines in
# $FAKE_FW/rules, user chains as "<table> <chain>" lines in $FAKE_FW/chains.
# Tests may seed a rule with a quoted comment, as -S prints it on some
# builds; quotes are display only, so -C/-D compare without them.
# FAKE_NO_DOCKER_USER=1: Docker's DOCKER-USER chain does not exist.
echo "iptables $*" >> "$CALLS"
touch "$FAKE_FW/rules" "$FAKE_FW/chains"
table=filter
[[ "$1" == "-t" ]] && { table="$2"; shift 2; }
op="$1" chain="$2"; shift 2
pos=""
[[ ("$op" == "-I" || "$op" == "-D") && "${1:-}" =~ ^[0-9]+$ ]] && { pos="$1"; shift; }
line="$table $chain $*"
builtin_chain() {
  [[ "$chain" =~ ^(INPUT|FORWARD|OUTPUT|PREROUTING|POSTROUTING)$ ]] \
    || [[ "$chain" == DOCKER-USER && "${FAKE_NO_DOCKER_USER:-}" != 1 ]]
}
exists() { builtin_chain || grep -qxF "$table $chain" "$FAKE_FW/chains"; }
save() { mv "$FAKE_FW/t" "$FAKE_FW/rules"; }
case "$op" in
  -N) exists && exit 1; echo "$table $chain" >> "$FAKE_FW/chains" ;;
  -L) exists ;;
  -F) exists || exit 1; grep -v "^$table $chain " "$FAKE_FW/rules" > "$FAKE_FW/t"; save ;;
  -X) exists || exit 1; grep -vxF "$table $chain" "$FAKE_FW/chains" > "$FAKE_FW/t"; mv "$FAKE_FW/t" "$FAKE_FW/chains" ;;
  -A) exists || exit 1; echo "$line" >> "$FAKE_FW/rules" ;;
  -I) exists || exit 1
      awk -v l="$line" -v c="$table $chain " -v p="${pos:-1}" '
        index($0, c) == 1 { n++; if (n == p) { print l; done = 1 } }
        { print } END { if (!done) print l }' "$FAKE_FW/rules" > "$FAKE_FW/t"; save ;;
  -C) sed 's/"//g' "$FAKE_FW/rules" | grep -qxF "$line" ;;
  -D) exists || exit 1
      awk -v l="$line" -v c="$table $chain " -v p="$pos" '
        { q = $0; gsub(/"/, "", q) }
        index($0, c) == 1 { n++ }
        !done && ((p != "" && index($0, c) == 1 && n == p) || (p == "" && q == l)) { done = 1; next }
        { print } END { exit !done }' "$FAKE_FW/rules" > "$FAKE_FW/t" || exit 1
      save ;;
  -S) exists || exit 1
      if builtin_chain; then echo "-P $chain ACCEPT"; else echo "-N $chain"; fi
      grep "^$table $chain " "$FAKE_FW/rules" | sed "s/^$table $chain /-A $chain /" ;;
  *) exit 2 ;;
esac
EOF
cat > "$fakes/iptables-restore" <<'EOF'
#!/usr/bin/env bash
# Loads "*table / :CHAIN / -A CHAIN args / COMMIT" input into the same files
# as the fake iptables, all at COMMIT. Declaring a chain flushes it.
# FAKE_RESTORE_FAIL=1 makes it fail without changing anything.
echo "iptables-restore $*" >> "$CALLS"
touch "$FAKE_FW/rules" "$FAKE_FW/chains"
input="$(cat)"
printf '%s\n' "$input" >> "$FAKE_FW/restore.log"
[[ "${FAKE_RESTORE_FAIL:-}" == 1 ]] && exit 1
[[ "$*" == "--noflush" ]] || exit 2
cp "$FAKE_FW/rules" "$FAKE_FW/r.new"; cp "$FAKE_FW/chains" "$FAKE_FW/c.new"
while IFS= read -r l; do
  case "$l" in
    \**) table="${l#\*}" ;;
    :*) chain="${l#:}"; chain="${chain%% *}"
        grep -qxF "$table $chain" "$FAKE_FW/c.new" || echo "$table $chain" >> "$FAKE_FW/c.new"
        grep -v "^$table $chain " "$FAKE_FW/r.new" > "$FAKE_FW/t"; mv "$FAKE_FW/t" "$FAKE_FW/r.new" ;;
    "-A "*) rest="${l#-A }"; echo "$table $rest" >> "$FAKE_FW/r.new" ;;
    COMMIT) mv "$FAKE_FW/r.new" "$FAKE_FW/rules"; mv "$FAKE_FW/c.new" "$FAKE_FW/chains"
            cp "$FAKE_FW/rules" "$FAKE_FW/r.new"; cp "$FAKE_FW/chains" "$FAKE_FW/c.new" ;;
    *) exit 2 ;;
  esac
done <<< "$input"
EOF
cat > "$fakes/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
case "$*" in
  "is-active --quiet wg-quick@wg-quarantine") [[ -e "$FAKE_FW/wg-up" ]] ;;
  "start wg-quick@wg-quarantine"|"restart wg-quick@wg-quarantine") touch "$FAKE_FW/wg-up" ;;
  "stop wg-quick@wg-quarantine") rm -f "$FAKE_FW/wg-up" ;;
  "is-enabled --quiet quarantine-vpn-boot.service") [[ -e "$FAKE_FW/boot-on" ]] ;;
  "enable --quiet quarantine-vpn-boot.service") touch "$FAKE_FW/boot-on" ;;
  "disable --quiet quarantine-vpn-boot.service") rm -f "$FAKE_FW/boot-on" ;;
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
  "-4 -o addr show dev wg-quarantine")
    [[ -e "$FAKE_FW/wg-up" ]] || exit 1
    echo "9: wg-quarantine    inet ${FAKE_WG_ADDR:-10.67.0.1/24} scope global wg-quarantine" ;;
  "-4 -o addr show dev eth0") echo "2: eth0    inet 65.75.201.87/32 scope global eth0\\       valid_lft forever" ;;
  *) exit 1 ;;
esac
EOF
cat > "$fakes/ufw" <<'EOF'
#!/usr/bin/env bash
echo "ufw $*" >> "$CALLS"
printf '%s\n' "${FAKE_UFW:-Status: inactive}"
EOF
# vpn up syncs the gateway and vpn down stops it. Docker answers unless
# FAKE_DOCKER_DOWN=1; the gateway container exists only with FAKE_GATEWAY=1.
cat > "$fakes/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
[[ "${FAKE_DOCKER_DOWN:-}" == 1 ]] && exit 1
case "$1" in
  info) exit 0 ;;
  container) [[ "${FAKE_GATEWAY:-}" == 1 ]] ;;
  stop) exit 0 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$fakes"/*
PATH="$fakes:$PATH"

# order_of <pattern> — line numbers in the call log matching an ERE.
order_of() { grep -nE -- "$1" "$CALLS" | cut -d: -f1; }

# fresh — new scratch host root, state dir and fake firewall; two profiles
# (one of each kind) and a server key.
fresh() {
  local d
  d="$(mktemp -d "$base/host.XXXXXX")"
  export QUARANTINE_HOST_ROOT="$d/root" VPN_DIR="$d/vpn" FAKE_FW="$d/fw"
  unset FAKE_ROUTE FAKE_UFW FAKE_NO_DOCKER_USER FAKE_RESTORE_FAIL FAKE_WG_ADDR FAKE_DOCKER_DOWN FAKE_GATEWAY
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
  b="$(line_of "$rules" "-s 10.67.0.0/24 -d 172.16.0.0/12 -j DROP")"
  c="$(line_of "$rules" "-o eth0 -j ACCEPT")"
  [[ "$a" -gt 0 && "$b" -gt 0 && "$c" -gt 0 ]] || fail "missing rules: 443=$a drop=$b out=$c"
  (( a < b )) || fail "443 accept ($a) must come before the private-network drops ($b)"
  local net n
  for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
    # Both kinds: no profile reaches the server's own network (a home LAN).
    n="$(line_of "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/24 -d $net -j DROP")"
    [[ "$n" -gt 0 ]] || fail "no private-network drop for $net"
    (( n < c )) || fail "drop for $net ($n) must come before -o eth0 accept ($c)"
  done
  # Cloud metadata (link-local): dropped for the whole subnet, both kinds.
  n="$(line_of "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/24 -d 169.254.0.0/16 -j DROP")"
  [[ "$n" -gt 0 ]] || fail "no link-local drop for the whole subnet"
  (( n < c )) || fail "link-local drop ($n) must come before -o eth0 accept ($c)"
  assert_contains "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/24 -m conntrack --ctorigdst 65.75.201.87 --ctorigdstport 80 -j ACCEPT" "port 80"
  assert_eq $'filter QUARANTINE-VPN-OUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT\nfilter QUARANTINE-VPN-OUT -j DROP' \
    "$(grep ' QUARANTINE-VPN-OUT ' <<< "$rules")" "OUT: containers only answer peers"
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
  assert_contains "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/25 -d 10.67.255.2 -p tcp -m multiport --dports 5432,3903 -j ACCEPT" "full to gateway"
  assert_contains "$rules" "nat QUARANTINE-VPN-DNAT -i wg-quarantine -s 10.67.0.0/25 -d 10.67.0.1 -p tcp --dport 5432 -j DNAT --to-destination 10.67.255.2:5432" "dnat postgres"
  assert_contains "$rules" "nat QUARANTINE-VPN-DNAT -i wg-quarantine -s 10.67.0.0/25 -d 10.67.0.1 -p tcp --dport 3903 -j DNAT --to-destination 10.67.255.2:3903" "dnat garage"
  if grep -q '10.67.0.128/25.*ACCEPT' <<< "$rules"; then fail "internet-only half has an accept rule"; fi
  # Full profiles reach the services on the gateway, but not the server's
  # own network: the gateway accept comes before the private-network drops,
  # and those come before the WAN accept.
  local g d w
  g="$(line_of "$rules" "-s 10.67.0.0/25 -d 10.67.255.2 -p tcp")"
  d="$(line_of "$rules" "filter QUARANTINE-VPN-FWD -s 10.67.0.0/24 -d 192.168.0.0/16 -j DROP")"
  w="$(line_of "$rules" "-o eth0 -j ACCEPT")"
  [[ "$g" -gt 0 && "$d" -gt 0 && "$w" -gt 0 ]] || fail "missing rules: gateway=$g drop=$d out=$w"
  (( g < d && d < w )) || fail "order must be gateway accept ($g) < private drops ($d) < WAN accept ($w)"
  if grep -q -- '-s 10.67.0.128/25 -d' <<< "$rules"; then fail "internet-only-only drops left over"; fi
  # Settings come from the environment.
  rules="$(VPN_SUBNET=10.9.9.0/24 VPN_SERVICES=db:15432@n VPN_GATEWAY_IP=172.31.99.2 vpn_firewall_rules ens3 1.2.3.4)"
  assert_contains "$rules" "nat QUARANTINE-VPN-DNAT -i wg-quarantine -s 10.9.9.0/25 -d 10.9.9.1 -p tcp --dport 15432 -j DNAT --to-destination 172.31.99.2:15432" "settings from env"
  assert_contains "$rules" "nat QUARANTINE-VPN-NAT -s 10.9.9.0/24 -o ens3 -j MASQUERADE" "subnet from env"
  rules="$(TRAEFIK_HTTP_PORT=8080 TRAEFIK_HTTPS_PORT=8443 vpn_firewall_rules eth0 1.2.3.4)"
  assert_contains "$rules" "--ctorigdst 1.2.3.4 --ctorigdstport 8080 -j ACCEPT" "http port from env"
  assert_contains "$rules" "--ctorigdst 1.2.3.4 --ctorigdstport 8443 -j ACCEPT" "https port from env"
  if grep -q 'ctorigdstport 443 ' <<< "$rules"; then fail "443 hardcoded"; fi
}

test_vpn_up_idempotent() {
  fresh
  (vpn_up) >/dev/null 2>&1 || fail "first vpn up failed: $( (vpn_up) 2>&1)"
  (vpn_up) >/dev/null 2>&1 || fail "second vpn up failed"
  local jump
  for jump in "-t filter -I DOCKER-USER 1 -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-FWD" \
              "-t filter -I DOCKER-USER 1 -o wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-OUT" \
              "-t filter -I INPUT 1 -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-IN" \
              "-t nat -I PREROUTING 1 -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-DNAT" \
              "-t nat -I POSTROUTING 1 -s 10.67.0.0/24 -m comment --comment quarantine-vpn -j QUARANTINE-VPN-NAT"; do
    assert_eq "1" "$(grep -cxF -- "iptables $jump" "$CALLS")" "jump added once: $jump"
  done
  assert_eq "1" "$(grep -c '^systemctl start wg-quick@wg-quarantine$' "$CALLS")" "started once"
  if grep -q '^systemctl enable.*wg-quick' "$CALLS"; then fail "interface enabled at boot"; fi
  # The boot unit is turned on by the first successful up, once.
  [[ -e "$FAKE_FW/boot-on" ]] || fail "vpn up did not enable the boot unit"
  assert_eq "1" "$(grep -c '^systemctl enable --quiet quarantine-vpn-boot.service$' "$CALLS")" "boot unit enabled once"
  local en start
  en="$(order_of '^systemctl enable --quiet quarantine-vpn-boot.service$')"
  start="$(order_of '^systemctl start wg-quick@wg-quarantine$')"
  (( en > start )) || fail "boot unit enabled ($en) before the interface came up ($start)"
  assert_eq "4" "$(grep -c '^iptables-restore --noflush$' "$CALLS")" "one restore per table (filter, nat) per run"
  assert_eq "1" "$(grep -c '^wg syncconf wg-quarantine ' "$CALLS")" "second run syncs"
  assert_eq "600" "$(mode "$(conf_path)")" "conf mode"
  # Each chain holds exactly one copy of its rules, in order, after two runs.
  local rules chain
  rules="$(vpn_firewall_rules eth0 65.75.201.87)"
  for chain in FWD IN OUT DNAT NAT; do
    assert_eq "$(grep " QUARANTINE-VPN-$chain " <<< "$rules")" \
      "$(grep "^[a-z]* QUARANTINE-VPN-$chain " "$FAKE_FW/rules")" "chain $chain refilled, not doubled"
  done
  # The restore input declares (so flushes) each of our chains.
  grep -qx ':QUARANTINE-VPN-FWD - \[0:0\]' "$FAKE_FW/restore.log" || fail "restore does not flush FWD"
}

# Fail closed: the firewall (chains and every jump) is in place before the
# interface starts.
test_vpn_up_order() {
  fresh
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  local start last_jump last_restore
  start="$(order_of '^systemctl start wg-quick@wg-quarantine$')"
  last_jump="$(order_of '^iptables .* -I ' | tail -1)"
  last_restore="$(order_of '^iptables-restore' | tail -1)"
  [[ -n "$start" && -n "$last_jump" && -n "$last_restore" ]] || fail "missing calls: start=$start jump=$last_jump restore=$last_restore"
  (( start > last_jump && start > last_restore )) || fail "interface started ($start) before the firewall (jump $last_jump, restore $last_restore)"
  # The jump to OUT is in place too.
  grep -qxF "filter DOCKER-USER -o wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-OUT" "$FAKE_FW/rules" \
    || fail "no OUT jump: $(cat "$FAKE_FW/rules")"
}

test_vpn_up_firewall_fails() {
  local out
  fresh
  export FAKE_NO_DOCKER_USER=1
  out="$( (vpn_up) 2>&1)" && fail "vpn up without DOCKER-USER succeeded"
  assert_contains "$out" "DOCKER-USER" "names the missing chain"
  if grep -q '^systemctl start\|^systemctl restart\|^wg syncconf' "$CALLS"; then fail "interface started although the firewall failed"; fi
  [[ ! -e "$FAKE_FW/boot-on" ]] || fail "boot unit enabled although the firewall failed"
  [[ ! -e "$(conf_path)" ]] || fail "conf written although the firewall failed"
  fresh
  export FAKE_RESTORE_FAIL=1
  out="$( (vpn_up) 2>&1)" && fail "vpn up with a failing restore succeeded"
  if grep -q '^systemctl start' "$CALLS"; then fail "interface started although restore failed"; fi
  if grep -q '^iptables .* -I ' "$CALLS"; then fail "jumps added although restore failed"; fi
  [[ ! -e "$FAKE_FW/boot-on" ]] || fail "boot unit enabled although restore failed"
}

# A jump pushed down by someone else's rule is moved back to the top.
test_vpn_up_jump_position() {
  fresh
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  iptables -I INPUT 1 -i eth0 -j ACCEPT
  iptables -I DOCKER-USER 1 -j RETURN
  (vpn_up) >/dev/null 2>&1 || fail "second vpn up failed"
  assert_eq "-A INPUT -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-IN" \
    "$(iptables -S INPUT | sed -n 2p)" "INPUT jump back at the top"
  assert_eq "1" "$(grep -c 'QUARANTINE-VPN-IN$' "$FAKE_FW/rules")" "one INPUT jump"
  assert_eq $'-A DOCKER-USER -i wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-FWD\n-A DOCKER-USER -o wg-quarantine -m comment --comment quarantine-vpn -j QUARANTINE-VPN-OUT\n-A DOCKER-USER -j RETURN' \
    "$(iptables -S DOCKER-USER | tail -n +2)" "DOCKER-USER jumps on top, once each"
  grep -qxF "filter INPUT -i eth0 -j ACCEPT" "$FAKE_FW/rules" || fail "other rule removed"
}

# Changing the subnet needs a restart: syncconf can't change the address.
test_vpn_up_address_change() {
  fresh
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  export FAKE_WG_ADDR=10.9.9.1/24
  (vpn_up) >/dev/null 2>&1 || fail "second vpn up failed"
  grep -qx 'systemctl restart wg-quick@wg-quarantine' "$CALLS" || fail "no restart after an address change"
  if grep -q '^wg syncconf' "$CALLS"; then fail "syncconf used for an address change"; fi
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
  export FAKE_UFW=$'Status: active\n\nTo                         Action      From\n--                         ------      ----\n51820/tcp                  ALLOW       Anywhere'
  out="$( (vpn_up) 2>&1)" && fail "vpn up with only tcp allowed succeeded"
  local rule
  for rule in "51820/udp                  ALLOW       Anywhere" "51820                      ALLOW       Anywhere"; do
    fresh
    export FAKE_UFW=$'Status: active\n\nTo                         Action      From\n--                         ------      ----\n'"$rule"
    (vpn_up) >/dev/null 2>&1 || fail "vpn up with '$rule' failed"
  done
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
  local stop first_d
  stop="$(order_of '^systemctl stop wg-quick@wg-quarantine$')"
  first_d="$(order_of '^iptables .* -[DFX] ' | head -1)"
  [[ -n "$stop" && -n "$first_d" ]] || fail "missing calls: stop=$stop delete=$first_d"
  (( stop < first_d )) || fail "rules removed ($first_d) before the interface stopped ($stop)"
  grep -qx 'systemctl disable wg-quick@wg-quarantine' "$CALLS" || fail "older boot enable not undone"
  [[ ! -e "$FAKE_FW/boot-on" ]] || fail "vpn down left the boot unit enabled"
  local dis
  dis="$(order_of '^systemctl disable --quiet quarantine-vpn-boot.service$')"
  [[ -n "$dis" ]] && (( dis < stop )) || fail "boot unit not disabled before the interface stopped ($dis, $stop)"
  [[ -f "$VPN_DIR/peers.json" ]] || fail "peers.json removed"
  [[ -f "$VPN_DIR/server.key" ]] || fail "server.key removed"
  (vpn_down) >/dev/null 2>&1 || fail "second vpn down failed"
}

# vpn down also stops the gateway container, and only warns without Docker.
test_vpn_down_gateway() {
  fresh
  local out
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  : > "$CALLS"
  out="$( (FAKE_GATEWAY=1 vpn_down) 2>&1)" || fail "vpn down failed: $out"
  assert_contains "$(cat "$CALLS")" "docker stop quarantine-vpn-gateway" "gateway stopped"
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  : > "$CALLS"
  (vpn_down) >/dev/null 2>&1 || fail "vpn down without a gateway failed"
  if grep -q '^docker stop' "$CALLS"; then fail "stopped a gateway that does not exist"; fi
  (vpn_up) >/dev/null 2>&1 || fail "vpn up failed"
  out="$( (FAKE_DOCKER_DOWN=1 vpn_down) 2>&1)" || fail "vpn down failed with Docker down: $out"
  assert_contains "$out" "quarantine-vpn-gateway" "warns, naming the gateway, when Docker is down"
  if grep -q 'QUARANTINE-VPN' "$FAKE_FW/chains"; then fail "chains left with Docker down"; fi
}

test_vpn_down_locked() {
  fresh
  local out
  ( flock 9; sleep 8 ) 9>"$VPN_DIR/.lock" &
  sleep 0.5
  out="$( (vpn_down) 2>&1)" && fail "vpn down succeeded while locked"
  assert_contains "$out" "busy:" "down waits for the lock"
  if grep -q '^systemctl stop' "$CALLS"; then fail "stopped without the lock"; fi
  kill %1 2>/dev/null; wait 2>/dev/null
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
