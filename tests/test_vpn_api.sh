#!/usr/bin/env bash
# Tests for `quarantine vpn api`: the JSON API behind the VPN web page.
# One request line in, one reply line out. The fakes and the temp repo come
# from tests/vpn_fakes.sh.
# shellcheck source=tests/vpn_fakes.sh
source "$(dirname "$0")/vpn_fakes.sh"

# api <request> — sends one line to the API and prints its reply.
api() { printf '%s\n' "$1" | "$q" vpn api 2>/dev/null; }

# field <json> <expr> — one value out of a reply.
field() { printf '%s' "$1" | yq -p json "$2"; }

# one_line <reply> <what> — the reply is exactly one line of JSON.
one_line() {
  [[ "$(printf '%s\n' "$1" | wc -l | tr -d ' ')" == 1 ]] || fail "$2: reply is not one line: $1"
  printf '%s' "$1" | yq -p json -e '. | type == "!!map"' >/dev/null 2>&1 || fail "$2: reply is not a JSON object: $1"
}

# err_code <reply> — prints the code when the reply is a well-formed error.
err_code() {
  [[ "$(field "$1" '.ok')" == false ]] || { echo "not-an-error"; return; }
  [[ -n "$(field "$1" '.error')" ]] || { echo "no-message"; return; }
  field "$1" '.code'
}

test_vpn_api_status() {
  fresh
  local out
  out="$(api '{"op":"status"}')"
  one_line "$out" "status"
  assert_eq "true" "$(field "$out" '.ok')" "status ok"
  assert_eq "wg-quarantine" "$(field "$out" '.interface')" "status interface"
  assert_eq "true" "$(field "$out" '.up')" "status up"
  assert_eq "vpn.example.test:51820" "$(field "$out" '.endpoint')" "status endpoint"
  assert_eq "$SERVER_PUB" "$(field "$out" '.public_key')" "status public key"
}

test_vpn_api_add_list_remove() {
  fresh
  local out cfg
  out="$(api '{"op":"add","name":"anna","kind":"internet-only","by":"me@x.al"}')"
  one_line "$out" "add"
  assert_eq "true" "$(field "$out" '.ok')" "add ok ($out)"
  cfg="$(field "$out" '.config')"
  assert_contains "$cfg" "PrivateKey = $PRIV" "add returns the profile"
  assert_contains "$cfg" "Address = 10.67.0.128/32" "add: internet-only address"
  assert_eq "anna" "$(field "$out" '.profile.name')" "add: profile name"
  assert_eq "internet-only" "$(field "$out" '.profile.kind')" "add: profile kind"
  assert_eq "10.67.0.128" "$(field "$out" '.profile.address')" "add: profile address"
  assert_eq "me@x.al" "$(field "$out" '.profile.created_by')" "add: profile created_by"
  assert_eq "null" "$(field "$out" '.profile.last_handshake')" "add: never connected"
  assert_eq "0" "$(field "$out" '.profile.rx_bytes')" "add: rx"
  if grep -rq "$PRIV" "$QUARANTINE_VPN_DIR"; then fail "client private key found on disk"; fi
  assert_contains "$(cat "$CALLS")" "wg set wg-quarantine peer $PUB allowed-ips 10.67.0.128/32" "peer added live"

  export FAKE_DUMP_PEER="$PUB" FAKE_HANDSHAKE=1700000000 FAKE_RX=11 FAKE_TX=22
  out="$(api '{"op":"list"}')"
  # Same array as the CLI prints.
  assert_eq "$("$q" vpn list --json 2>/dev/null | yq -p json -o json -I0 '.')" \
    "$(field "$out" '.profiles' | yq -p yaml -o json -I0 '.')" "list matches vpn list --json"
  unset FAKE_DUMP_PEER
  one_line "$out" "list"
  assert_eq "true" "$(field "$out" '.ok')" "list ok"
  assert_eq "1" "$(field "$out" '.profiles | length')" "list has one profile"
  assert_eq "anna" "$(field "$out" '.profiles[0].name')" "list name"
  assert_eq "me@x.al" "$(field "$out" '.profiles[0].created_by')" "list created_by is the by sent"
  assert_eq "1700000000" "$(field "$out" '.profiles[0].last_handshake')" "list handshake"
  assert_eq "11" "$(field "$out" '.profiles[0].rx_bytes')" "list rx"

  : > "$CALLS"
  out="$(api '{"op":"remove","name":"anna","by":"me@x.al"}')"
  assert_eq '{"ok":true}' "$out" "remove reply"
  assert_contains "$(cat "$CALLS")" "wg set wg-quarantine peer $PUB remove" "peer dropped live"
  assert_eq "0" "$(field "$(api '{"op":"list"}')" '.profiles | length')" "list empty after remove"
  assert_eq "2" "$(grep -c '"by":"me@x.al"' "$QUARANTINE_VPN_DIR/audit.log")" "audit has add and remove by me@x.al"
}

test_vpn_api_bad_input() {
  fresh
  api '{"op":"add","name":"keep","kind":"full","by":"me@x.al"}' >/dev/null
  local before out req big
  before="$(cat "$QUARANTINE_VPN_DIR/peers.json")"
  big="{\"op\":\"list\",\"x\":\"$(head -c 70000 /dev/zero | tr '\0' a)\"}"
  for req in 'not json' '' '{"op":"nope"}' '{"op":"add","name":"a","kind":"full"}' \
      '{"op":"add","name":"a","kind":"full","by":""}' \
      '{"op":"add","name":"a","kind":"full","by":"   "}' \
      "{\"op\":\"add\",\"name\":\"a\",\"kind\":\"full\",\"by\":\"$(printf 'a%.0s' {1..255})\"}" \
      '{"op":"add","name":"a","kind":"full","by":"me\nx"}' \
      '{"op":"add","name":"a\n","kind":"full","by":"me"}' \
      '{"op":"remove","name":"keep"}' '{"op":["list"]}' '[1]' '"list"' \
      '{"op":"list"}{"op":"remove","name":"keep","by":"x"}' \
      '{"op":"remove","name":"x","by":"a","name":"keep"}' "$big"; do
    out="$(api "$req")"
    one_line "$out" "bad input ${req:0:60}"
    assert_eq "bad_request" "$(err_code "$out")" "bad input ${req:0:60} ($out)"
  done
  assert_eq "$before" "$(cat "$QUARANTINE_VPN_DIR/peers.json")" "peers.json unchanged by bad input"
  # A by of exactly 254 characters is fine.
  out="$(api "{\"op\":\"add\",\"name\":\"long\",\"kind\":\"full\",\"by\":\"$(printf 'a%.0s' {1..254})\"}")"
  assert_eq "true" "$(field "$out" '.ok')" "by of 254 characters"
}

test_vpn_api_codes() {
  fresh
  local out
  api '{"op":"add","name":"anna","kind":"full","by":"me"}' >/dev/null
  assert_eq "exists" "$(err_code "$(api '{"op":"add","name":"anna","kind":"full","by":"me"}')")" "duplicate"
  assert_eq "not_found" "$(err_code "$(api '{"op":"remove","name":"nobody","by":"me"}')")" "unknown remove"
  assert_eq "invalid_kind" "$(err_code "$(api '{"op":"add","name":"bob","kind":"admin","by":"me"}')")" "bad kind"
  assert_eq "invalid_name" "$(err_code "$(api '{"op":"add","name":"Bad Name","kind":"full","by":"me"}')")" "bad name"
  # Fill the internet-only half (.128-.254) by hand.
  local i
  { printf '{"peers":['
    for i in $(seq 128 254); do
      (( i > 128 )) && printf ','
      printf '{"name":"p%s","kind":"internet-only","public_key":"%s","address":"10.67.0.%s","created_at":"x","created_by":"x"}' "$i" "$PUB" "$i"
    done
    printf ']}\n'; } > "$QUARANTINE_VPN_DIR/peers.json"
  assert_eq "full" "$(err_code "$(api '{"op":"add","name":"one-more","kind":"internet-only","by":"me"}')")" "half full"
  # Lib errors outside the contract are "internal", with the message.
  echo 'garbage' > "$QUARANTINE_VPN_DIR/peers.json"
  out="$(api '{"op":"list"}')"
  assert_eq "internal" "$(err_code "$out")" "corrupt peers.json"
  assert_contains "$(field "$out" '.error')" "peers.json" "internal error has the message"
  # Lock held elsewhere: busy.
  fresh
  printf '#!/usr/bin/env bash\nexit 1\n' > "$fakes/flock.busy"
  chmod +x "$fakes/flock.busy"
  mv "$fakes/flock" "$fakes/flock.ok"; mv "$fakes/flock.busy" "$fakes/flock"
  assert_eq "busy" "$(err_code "$(api '{"op":"add","name":"anna","kind":"full","by":"me"}')")" "lock busy"
  mv "$fakes/flock" "$fakes/flock.busy"; mv "$fakes/flock.ok" "$fakes/flock"
}

# A "by" with spaces and quotes comes back exactly as sent.
test_vpn_api_by_kept_exactly() {
  fresh
  local out want=' Anna "A" O'"'"'Neil, x'
  out="$(api "$(BY="$want" yq -n -o json -I0 '{"op":"add","name":"anna","kind":"full","by":strenv(BY)}')")"
  assert_eq "$want" "$(field "$out" '.profile.created_by')" "add: created_by exact"
  out="$(api '{"op":"list"}')"
  assert_eq "$want" "$(field "$out" '.profiles[0].created_by')" "list: created_by exact"
}

# Only the reply goes back on the socket; log lines go to the journal.
test_vpn_api_stdout_is_reply_only() {
  fresh
  local out
  out="$(printf '%s\n' '{"op":"remove","name":"nobody","by":"me"}' | "$q" vpn api 2>/dev/null)"
  one_line "$out" "error reply"
  # A request with no newline at the end still gets its reply.
  out="$(printf '%s' '{"op":"status"}' | "$q" vpn api 2>/dev/null)"
  assert_eq "true" "$(field "$out" '.ok')" "request without a newline"
}

test_vpn_api_in_container() {
  fresh
  local out
  out="$(printf '%s\n' '{"op":"list"}' | QUARANTINE_IN_CONTAINER=1 "$q" vpn api 2>&1)" && fail "vpn api ran in a container"
  assert_contains "$out" "run it on the server" "api in a container"
  if grep -q "docker run" "$CALLS"; then fail "vpn api went through the host helper"; fi
}

for t in $(declare -F | awk '{print $3}' | grep '^test_vpn_api'); do "$t"; done
