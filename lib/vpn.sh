# shellcheck shell=bash
# lib/vpn.sh — the WireGuard VPN (`quarantine vpn`).
# Needs lib/common.sh (die) sourced first.
#
#   vpn_enabled <manifest>      exit 0 when the manifest has `vpn: true`.
#   vpn_subnet_prefix <cidr>    first three octets of a private /24
#                               (10.67.0.0/24 -> 10.67.0); dies otherwise.
#   vpn_services_parse <list>   "container:port@network,..." -> one
#                               "container port network" line per entry.
#   vpn_ip_to_int <ip>          dotted IPv4 -> number (dies if not an IPv4).
#   vpn_cidr_range <cidr>       prints "first last" of an IPv4 CIDR as numbers.

vpn_enabled() {
  [[ "$(yq '.vpn // false' "$1" 2>/dev/null)" == "true" ]]
}

vpn_ip_to_int() {
  local ip="$1" a b c d
  [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || die "'${ip}' is not an IPv4 address"
  a="${BASH_REMATCH[1]}"; b="${BASH_REMATCH[2]}"; c="${BASH_REMATCH[3]}"; d="${BASH_REMATCH[4]}"
  (( 10#$a < 256 && 10#$b < 256 && 10#$c < 256 && 10#$d < 256 )) || die "'${ip}' is not an IPv4 address"
  printf '%s' $(( (10#$a << 24) + (10#$b << 16) + (10#$c << 8) + 10#$d ))
}

vpn_cidr_range() {
  local cidr="$1" ip bits n size first
  [[ "$cidr" =~ ^([0-9.]+)/([0-9]{1,2})$ ]] || die "'${cidr}' is not an IPv4 CIDR (like 10.67.0.0/24)"
  ip="${BASH_REMATCH[1]}"; bits="${BASH_REMATCH[2]}"
  (( 10#$bits <= 32 )) || die "'${cidr}' is not an IPv4 CIDR (like 10.67.0.0/24)"
  n="$(vpn_ip_to_int "$ip")" || exit 1
  size=$(( 1 << (32 - 10#$bits) ))
  first=$(( n / size * size ))
  printf '%s %s' "$first" $(( first + size - 1 ))
}

# Private ranges only (10/8, 172.16/12, 192.168/16): the VPN is never public.
vpn_subnet_prefix() {
  local cidr="$1" a b c d bits
  [[ "$cidr" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})/([0-9]{1,2})$ ]] \
    || die "VPN_SUBNET must be a private /24 (like 10.67.0.0/24), got '${cidr}'"
  a=$((10#${BASH_REMATCH[1]})); b=$((10#${BASH_REMATCH[2]})); c=$((10#${BASH_REMATCH[3]}))
  d=$((10#${BASH_REMATCH[4]})); bits=$((10#${BASH_REMATCH[5]}))
  if (( a > 255 || b > 255 || c > 255 || d != 0 || bits != 24 )) \
     || ! { (( a == 10 )) || (( a == 172 && b >= 16 && b <= 31 )) || (( a == 192 && b == 168 )); }; then
    die "VPN_SUBNET must be a private /24 (like 10.67.0.0/24), got '${cidr}'"
  fi
  printf '%s.%s.%s' "$a" "$b" "$c"
}

vpn_services_parse() {
  local list="$1" entry container port network
  local re='^([A-Za-z0-9_.-]+):([0-9]{1,5})@([A-Za-z0-9_.-]+)$'
  [[ -n "$list" ]] || die "VPN_SERVICES is empty; use container:port@network,..."
  while IFS= read -r entry; do
    [[ "$entry" =~ $re ]] || die "VPN_SERVICES entry '${entry}' must look like container:port@network"
    container="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"; network="${BASH_REMATCH[3]}"
    (( 10#$port >= 1 && 10#$port <= 65535 )) || die "VPN_SERVICES entry '${entry}': port must be 1-65535"
    printf '%s %s %s\n' "$container" "$((10#$port))" "$network"
  done < <(printf '%s\n' "${list//,/$'\n'}")
}

# --- profiles: state, addresses, lock, audit --------------------------------
# State lives in $VPN_DIR (mode 0700): peers.json (public keys only; client
# private keys are never stored), audit.log (one JSON line per add/remove)
# and .lock. Errors are `die "<code>: <message>"` so the API can split them.
#
#   vpn_lock                         take the VPN lock (waits 5 s, else "busy").
#   vpn_validate_name <name>         dies unless a valid profile name.
#   vpn_peer_add <name> <kind> <pubkey> <by>   prints the assigned address.
#   vpn_peer_remove <name> <by>
#   vpn_peers_json                   prints peers.json ({"peers":[]} if absent).

# The lock fd closes when the shell that took it exits, so callers take it
# inside a subshell.
vpn_lock() {
  ( umask 077; mkdir -p "$VPN_DIR" ) && chmod 700 "$VPN_DIR"
  exec 9>"${VPN_DIR}/.lock"
  flock -w 5 9 || die "busy: the VPN is busy (another change is running); try again"
}

vpn_validate_name() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "invalid_name: invalid profile name (use a-z, 0-9 and -, up to 32 characters)"
}

vpn_peers_json() {
  if [[ -f "${VPN_DIR}/peers.json" ]]; then
    cat "${VPN_DIR}/peers.json"
  else
    printf '{"peers":[]}\n'
  fi
}

# vpn_audit <op> <name> <kind> <by> — appends one JSON line. Caller holds the lock.
vpn_audit() {
  OP="$1" NAME="$2" KIND="$3" BY="$4" AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    yq -n -o json -I0 '{"at": strenv(AT), "op": strenv(OP), "name": strenv(NAME), "kind": strenv(KIND), "by": strenv(BY)}' \
    >> "${VPN_DIR}/audit.log"
  chmod 600 "${VPN_DIR}/audit.log"
}

# vpn_peers_check — dies unless peers.json is readable JSON with a peers list.
vpn_peers_check() {
  vpn_peers_json | yq -p json -e '.peers | type == "!!seq"' >/dev/null 2>&1 \
    || die "corrupt: ${VPN_DIR}/peers.json is not valid; fix or restore it first"
}

# vpn_peers_write <json> — checks the text parses, then temp file + rename.
vpn_peers_write() {
  local tmp
  if [[ -z "$1" ]] || ! printf '%s' "$1" | yq -p json -e '.peers | type == "!!seq"' >/dev/null 2>&1; then
    die "corrupt: refusing to write an invalid peers.json"
  fi
  tmp="$(mktemp "${VPN_DIR}/.peers.XXXXXX")"
  printf '%s\n' "$1" > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "${VPN_DIR}/peers.json"
}

_vpn_peer_add_locked() {
  local name="$1" kind="$2" key="$3" by="$4" prefix lo hi i addr new
  vpn_peers_check
  prefix="$(vpn_subnet_prefix "${VPN_SUBNET:-10.67.0.0/24}")"
  case "$kind" in
    full) lo=2; hi=127 ;;
    internet-only) lo=128; hi=254 ;;
  esac
  [[ "$(vpn_peers_json | NAME="$name" yq -p json '.peers[] | select(.name == strenv(NAME)) | .name')" == "" ]] \
    || die "exists: a profile named '${name}' already exists"
  local used
  used="$(vpn_peers_json | yq -p json '.peers[].address')"
  addr=""
  for (( i = lo; i <= hi; i++ )); do
    if ! grep -qxF "${prefix}.${i}" <<< "$used"; then addr="${prefix}.${i}"; break; fi
  done
  [[ -n "$addr" ]] || die "full: no free ${kind} addresses left"
  new="$(vpn_peers_json | NAME="$name" KIND="$kind" KEY="$key" ADDR="$addr" BY="$by" AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    yq -p json -o json '.peers += [{"name": strenv(NAME), "kind": strenv(KIND), "public_key": strenv(KEY), "address": strenv(ADDR), "created_at": strenv(AT), "created_by": strenv(BY)}]')" \
    || die "corrupt: could not update peers.json"
  vpn_peers_write "$new"
  vpn_audit add "$name" "$kind" "$by"
  printf '%s\n' "$addr"
}

vpn_peer_add() {
  local name="$1" kind="$2" key="$3" by="$4"
  vpn_validate_name "$name"
  case "$kind" in
    full|internet-only) ;;
    *) die "invalid_kind: kind must be 'full' or 'internet-only'" ;;
  esac
  [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "invalid_key: public key must be 44-character base64 ending in ="
  ( vpn_lock && _vpn_peer_add_locked "$name" "$kind" "$key" "$by" ) || exit $?
}

_vpn_peer_remove_locked() {
  local name="$1" by="$2" kind new
  vpn_peers_check
  kind="$(vpn_peers_json | NAME="$name" yq -p json '.peers[] | select(.name == strenv(NAME)) | .kind')"
  [[ -n "$kind" ]] || die "not_found: no profile named '${name}'"
  new="$(vpn_peers_json | NAME="$name" yq -p json -o json '.peers |= map(select(.name != strenv(NAME)))')" \
    || die "corrupt: could not update peers.json"
  vpn_peers_write "$new"
  vpn_audit remove "$name" "$kind" "$by"
}

vpn_peer_remove() {
  local name="$1" by="$2"
  ( vpn_lock && _vpn_peer_remove_locked "$name" "$by" ) || exit $?
}
