#!/usr/bin/env bash
# Tests for VPN profiles: peers.json, address assignment, lock, audit log.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/lib/common.sh"
source "$root/lib/vpn.sh"
VPN_SUBNET=10.67.0.0/24
KEY="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="

# mode <path> — octal permissions (GNU or BSD stat).
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# fresh — a new empty state dir for the next test.
fresh() { VPN_DIR="$(mktemp -d "$HARNESS_TMP/vpn.XXXXXX")/state"; export VPN_DIR; }

test_vpn_add_addresses() {
  fresh
  assert_eq "10.67.0.2" "$(vpn_peer_add a1 full "$KEY" me)" "first full"
  assert_eq "10.67.0.3" "$(vpn_peer_add a2 full "$KEY" me)" "second full"
  assert_eq "10.67.0.128" "$(vpn_peer_add b1 internet-only "$KEY" me)" "first internet-only"
  vpn_peer_remove a1 me
  assert_eq "10.67.0.2" "$(vpn_peer_add a3 full "$KEY" me)" "lowest free address reused"
  assert_eq "10.67.0.129" "$(vpn_peer_add b2 internet-only "$KEY" me)" "second internet-only"
}

test_vpn_add_names() {
  fresh
  local long bad out
  long="$(printf 'a%.0s' $(seq 33))"
  for bad in Laptop -x "$long" a_b ""; do
    out="$( (vpn_peer_add "$bad" full "$KEY" me) 2>&1)" && fail "name '$bad' accepted"
    assert_contains "$out" "invalid_name: invalid profile name" "name '$bad' message"
  done
  vpn_peer_add ok full "$KEY" me >/dev/null
  out="$( (vpn_peer_add ok full "$KEY" me) 2>&1)" && fail "duplicate accepted"
  assert_contains "$out" "exists:" "duplicate name"
  out="$( (vpn_peer_add other weird "$KEY" me) 2>&1)" && fail "bad kind accepted"
  assert_contains "$out" "invalid_kind:" "bad kind"
  out="$( (vpn_peer_remove nobody me) 2>&1)" && fail "remove of missing accepted"
  assert_contains "$out" "not_found:" "remove missing"
}

test_vpn_add_full_half() {
  fresh
  mkdir -p "$VPN_DIR"
  local i json='{"peers":[' sep=''
  for i in $(seq 2 127); do
    json+="${sep}{\"name\":\"p$i\",\"kind\":\"full\",\"public_key\":\"k\",\"address\":\"10.67.0.$i\",\"created_at\":\"x\",\"created_by\":\"me\"}"
    sep=','
  done
  printf '%s]}\n' "$json" > "$VPN_DIR/peers.json"
  local before after out
  before="$(cat "$VPN_DIR/peers.json")"
  out="$( (vpn_peer_add one full "$KEY" me) 2>&1)" && fail "full half accepted another"
  assert_contains "$out" "full:" "half full"
  after="$(cat "$VPN_DIR/peers.json")"
  assert_eq "$before" "$after" "peers.json untouched when full"
  assert_eq "10.67.0.128" "$(vpn_peer_add net internet-only "$KEY" me)" "other half still free"
}

test_vpn_add_concurrent() {
  fresh
  local i
  for i in $(seq 1 10); do
    ( vpn_peer_add "c$i" full "$KEY" me >/dev/null ) &
  done
  wait
  assert_eq "10" "$(vpn_peers_json | yq -p json '.peers | length')" "10 entries"
  assert_eq "10" "$(vpn_peers_json | yq -p json '.peers[].address' | sort -u | wc -l | tr -d ' ')" "10 distinct addresses"
}

test_vpn_audit() {
  fresh
  vpn_peer_add ann full "$KEY" bob >/dev/null
  vpn_peer_remove ann bob
  local log="$VPN_DIR/audit.log"
  assert_eq "2" "$(wc -l < "$log" | tr -d ' ')" "two audit lines"
  assert_eq "add" "$(sed -n 1p "$log" | yq -p json '.op')" "first op"
  assert_eq "remove" "$(sed -n 2p "$log" | yq -p json '.op')" "second op"
  assert_eq "full" "$(sed -n 1p "$log" | yq -p json '.kind')" "add kind"
  assert_eq "bob" "$(sed -n 1p "$log" | yq -p json '.by')" "add by"
  assert_eq "ann" "$(sed -n 1p "$log" | yq -p json '.name')" "add name"
  if grep -q PrivateKey "$log"; then fail "audit log mentions PrivateKey"; fi
}

test_vpn_state_mode() {
  fresh
  vpn_peer_add ann full "$KEY" bob >/dev/null
  assert_eq "700" "$(mode "$VPN_DIR")" "VPN_DIR mode"
  assert_eq "600" "$(mode "$VPN_DIR/peers.json")" "peers.json mode"
}

test_vpn_peers_json_empty() {
  fresh
  assert_eq '{"peers":[]}' "$(vpn_peers_json | yq -p json -o json -I0 '.')" "absent file reads empty"
}

test_vpn_corrupt_peers() {
  fresh
  mkdir -p "$VPN_DIR"
  printf '{not json' > "$VPN_DIR/peers.json"
  local before out
  before="$(cat "$VPN_DIR/peers.json")"
  out="$( (vpn_peer_add ann full "$KEY" me) 2>&1)" && fail "add succeeded on corrupt peers.json"
  assert_contains "$out" "corrupt:" "add reports corrupt"
  out="$( (vpn_peer_remove ann me) 2>&1)" && fail "remove succeeded on corrupt peers.json"
  assert_eq "$before" "$(cat "$VPN_DIR/peers.json")" "corrupt file untouched"
  [[ ! -e "$VPN_DIR/audit.log" ]] || fail "audit line written for a failed change"
}

test_vpn_bad_key() {
  fresh
  local out bad
  for bad in "" short "${KEY%=}A" "${KEY:0:43}!" "${KEY}A"; do
    out="$( (vpn_peer_add ann full "$bad" me) 2>&1)" && fail "key '$bad' accepted"
    assert_contains "$out" "invalid_key:" "key '$bad'"
  done
}

test_vpn_busy() {
  fresh
  mkdir -p "$VPN_DIR"
  local out
  ( flock 9; sleep 8 ) 9>"$VPN_DIR/.lock" &
  sleep 0.5
  out="$( (vpn_peer_add ann full "$KEY" me) 2>&1)" && fail "add succeeded while locked"
  assert_contains "$out" "busy: the VPN is busy" "busy message"
  kill %1 2>/dev/null; wait 2>/dev/null
}

for t in $(declare -F | awk '{print $3}' | grep '^test_vpn_'); do "$t"; done
