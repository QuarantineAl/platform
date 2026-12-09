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

# --- interface and firewall: vpn up / vpn down ------------------------------
# Only ever touches the wg-quarantine interface and our own chains; other
# WireGuard interfaces (like wg0) and other rules are left alone.
#
#   vpn_render_server_conf               prints wg-quarantine.conf.
#   vpn_firewall_rules <wan_if> <ip>     prints our chains' rules (pure).
#   vpn_up / vpn_down                    apply / take away interface + rules.
#
# Settings come from the environment; unset ones get the defaults.env values.
# QUARANTINE_HOST_ROOT prefixes /etc paths (tests point it at a scratch dir).

VPN_IF=wg-quarantine

_vpn_port() { printf '%s' "${VPN_PORT:-51820}"; }
_vpn_subnet() { printf '%s' "${VPN_SUBNET:-10.67.0.0/24}"; }
_vpn_services() { printf '%s' "${VPN_SERVICES:-postgres:5432@quarantine-db,garage:3903@quarantine-garage-admin}"; }
_vpn_gateway_ip() { printf '%s' "${VPN_GATEWAY_IP:-172.31.67.2}"; }
_vpn_conf_path() { printf '%s' "${QUARANTINE_HOST_ROOT:-}/etc/wireguard/${VPN_IF}.conf"; }

# The server key, peers' public keys and addresses all end up in a config
# that root reads, so each is checked: a stray newline could add a PostUp line.
vpn_render_server_conf() {
  local prefix port key name kind pub addr last
  prefix="$(vpn_subnet_prefix "$(_vpn_subnet)")" || exit 1
  port="$(_vpn_port)"
  if ! [[ "$port" =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); then
    die "VPN_PORT must be a port number (1-65535), got '${port}'"
  fi
  [[ -f "${VPN_DIR}/server.key" ]] \
    || die "not_installed: no server key; run once, as root on this server: quarantine vpn install"
  key="$(cat "${VPN_DIR}/server.key")"
  [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "corrupt: ${VPN_DIR}/server.key is not a WireGuard key"
  vpn_peers_check
  printf '[Interface]\nAddress = %s.1/24\nListenPort = %s\nPrivateKey = %s\n' "$prefix" "$((10#$port))" "$key"
  while IFS=$'\t' read -r name kind pub addr; do
    [[ -n "${name}${kind}${pub}${addr}" ]] || continue
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || die "corrupt: peers.json has a bad profile name '${name}'"
    [[ "$pub" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "corrupt: profile '${name}' has a bad public key"
    [[ "$addr" == "${prefix}."* ]] || die "corrupt: profile '${name}' address ${addr} is outside the VPN subnet"
    last="${addr##*.}"
    [[ "$last" =~ ^[1-9][0-9]{0,2}$ ]] || die "corrupt: profile '${name}' has a bad address"
    # The firewall decides by address half, so the kind must match the half.
    case "$kind" in
      full) (( 10#$last >= 2 && 10#$last <= 127 )) ;;
      internet-only) (( 10#$last >= 128 && 10#$last <= 254 )) ;;
      *) false ;;
    esac || die "corrupt: profile '${name}' (${kind}) has address ${addr} outside its range"
    printf '\n[Peer]\n# %s\nPublicKey = %s\nAllowedIPs = %s/32\n' "$name" "$pub" "$addr"
  done < <(vpn_peers_json | yq -p json '.peers[] | [.name, .kind, .public_key, .address] | @tsv')
}

# Prints one rule per line as "<table> <chain> <iptables args>", in the order
# they are appended. vpn_up applies each as `iptables -t <table> -A <chain> <args>`.
# Full profiles are the lower half of the subnet, internet-only the upper.
vpn_firewall_rules() {
  local wan="$1" public_ip="$2" prefix subnet gw full net ports="" sep="" svc entry container port network
  [[ "$wan" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "'${wan}' is not a network interface name"
  vpn_ip_to_int "$public_ip" >/dev/null || exit 1
  subnet="$(_vpn_subnet)"
  prefix="$(vpn_subnet_prefix "$subnet")" || exit 1
  gw="$(_vpn_gateway_ip)"
  vpn_ip_to_int "$gw" >/dev/null || exit 1
  full="${prefix}.0/25"
  svc="$(vpn_services_parse "$(_vpn_services)")" || exit 1
  local -a services=()
  mapfile -t services <<< "$svc"

  local dnat="nat QUARANTINE-VPN-DNAT" fwd="filter QUARANTINE-VPN-FWD" in="filter QUARANTINE-VPN-IN"
  for entry in "${services[@]}"; do
    read -r container port network <<< "$entry"
    echo "$dnat -i ${VPN_IF} -s ${full} -d ${prefix}.1 -p tcp --dport ${port} -j DNAT --to-destination ${gw}:${port}"
    ports+="${sep}${port}"; sep=","
  done
  echo "nat QUARANTINE-VPN-NAT -s ${subnet} -o ${wan} -j MASQUERADE"

  echo "$fwd -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  # The org's websites: Docker DNATs the public IP's 80/443 to Traefik, so
  # these leave on a Docker bridge, not the WAN. Both kinds get them.
  echo "$fwd -s ${subnet} -m conntrack --ctorigdst ${public_ip} --ctorigdstport 80 -j ACCEPT"
  echo "$fwd -s ${subnet} -m conntrack --ctorigdst ${public_ip} --ctorigdstport 443 -j ACCEPT"
  for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16; do
    echo "$fwd -s ${prefix}.128/25 -d ${net} -j DROP"
  done
  echo "$fwd -s ${full} -d ${gw} -p tcp -m multiport --dports ${ports} -j ACCEPT"
  echo "$fwd -s ${subnet} -o ${wan} -j ACCEPT"
  echo "$fwd -j DROP"

  # Nothing on the host itself (SSH, the Docker API, ...) over the VPN.
  echo "$in -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  echo "$in -j DROP"
}

# Our four jumps from the built-in chains, as "<table> <chain> <args>".
_vpn_jumps() {
  local tag="-m comment --comment quarantine-vpn"
  echo "filter DOCKER-USER -i ${VPN_IF} ${tag} -j QUARANTINE-VPN-FWD"
  echo "filter INPUT -i ${VPN_IF} ${tag} -j QUARANTINE-VPN-IN"
  echo "nat PREROUTING -i ${VPN_IF} ${tag} -j QUARANTINE-VPN-DNAT"
  echo "nat POSTROUTING -s $(_vpn_subnet) ${tag} -j QUARANTINE-VPN-NAT"
}

_vpn_chains() {
  printf '%s\n' "filter QUARANTINE-VPN-FWD" "filter QUARANTINE-VPN-IN" \
    "nat QUARANTINE-VPN-DNAT" "nat QUARANTINE-VPN-NAT"
}

# _vpn_drop_jumps [keep] — deletes jumps tagged quarantine-vpn from the
# built-in chains, except the ones listed in <keep> (lines of _vpn_jumps).
# Found by tag, so a jump from an old VPN_SUBNET goes too.
_vpn_drop_jumps() {
  local keep="${1:-}" table_chain table chain rule
  local -a args
  for table_chain in "filter DOCKER-USER" "filter INPUT" "nat PREROUTING" "nat POSTROUTING"; do
    read -r table chain <<< "$table_chain"
    iptables -t "$table" -L "$chain" -n >/dev/null 2>&1 || continue
    while IFS= read -r rule; do
      # Some iptables builds print the comment in quotes.
      rule="${rule//\"/}"
      [[ "$rule " == *" --comment quarantine-vpn "* ]] || continue
      grep -qxF -- "${table} ${chain} ${rule#"-A ${chain} "}" <<< "$keep" && continue
      read -ra args <<< "${rule#"-A ${chain} "}"
      iptables -t "$table" -D "$chain" "${args[@]}" || die "firewall: could not remove '${rule}'"
    done < <(iptables -t "$table" -S "$chain")
  done
}

# _vpn_route_clash — dies when VPN_SUBNET overlaps a host route that is not
# our own interface's (a clash would send traffic to the wrong place).
_vpn_route_clash() {
  local subnet range lo hi dest rlo rhi line
  subnet="$(_vpn_subnet)"
  vpn_subnet_prefix "$subnet" >/dev/null
  range="$(vpn_cidr_range "$subnet")" || exit 1
  read -r lo hi <<< "$range"
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    [[ " $line " == *" dev ${VPN_IF} "* ]] && continue
    read -r dest _ <<< "$line"
    case "$dest" in
      unicast|local|broadcast|blackhole|unreachable|prohibit|throw|multicast) read -r _ dest _ <<< "$line" ;;
    esac
    [[ "$dest" == default ]] && continue
    [[ "$dest" == */* ]] || dest="${dest}/32"
    read -r rlo rhi <<< "$( (vpn_cidr_range "$dest") 2>/dev/null)" || continue
    [[ -n "$rlo" ]] || continue
    if (( rlo <= hi && lo <= rhi )); then
      die "subnet_clash: VPN_SUBNET ${subnet} would overlap the host route '${line}'; pick another VPN_SUBNET"
    fi
  done < <(ip -4 route)
}

# _vpn_wan — prints "<interface> <ip>" of the default route.
_vpn_wan() {
  local wan ip
  wan="$(ip -4 route show default | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')"
  [[ -n "$wan" ]] || die "no_wan: no default route; cannot tell the public interface"
  ip="$(ip -4 -o addr show dev "$wan" | awk '{ for (i = 1; i < NF; i++) if ($i == "inet") { sub(/\/.*/, "", $(i + 1)); print $(i + 1); exit } }')"
  [[ -n "$ip" ]] || die "no_wan: interface ${wan} has no IPv4 address"
  printf '%s %s' "$wan" "$ip"
}

# With ufw active, WireGuard's UDP port must be allowed. We never change ufw.
_vpn_ufw_check() {
  local port status
  port="$(_vpn_port)"
  command -v ufw >/dev/null 2>&1 || return 0
  status="$(ufw status 2>/dev/null)" || return 0
  grep -q '^Status: active' <<< "$status" || return 0
  grep -Eq "^${port}/udp[[:space:]]+ALLOW" <<< "$status" \
    || die "ufw_closed: ufw blocks the VPN port; run once, as root on this server: ufw allow ${port}/udp"
}

# Replaced in Task 4 (the vpn-gateway container).
vpn_gateway_sync() { :; }

_vpn_up_locked() {
  local conf conf_text wan public_ip rules table chain rest jumps
  local -a args
  [[ -f "${VPN_DIR}/server.key" ]] \
    || die "not_installed: no server key; run once, as root on this server: quarantine vpn install"
  _vpn_route_clash
  _vpn_ufw_check
  read -r wan public_ip <<< "$(_vpn_wan)"
  [[ -n "$public_ip" ]] || exit 1
  rules="$(vpn_firewall_rules "$wan" "$public_ip")" || exit 1
  conf_text="$(vpn_render_server_conf)" || exit 1

  # The config: 0600 from the start (it holds the server's private key).
  conf="$(_vpn_conf_path)"
  ( umask 077; mkdir -p "$(dirname "$conf")" ) || die "could not create $(dirname "$conf")"
  if ! { ( umask 077; printf '%s\n' "$conf_text" > "${conf}.tmp" ) && chmod 600 "${conf}.tmp" && mv "${conf}.tmp" "$conf"; }; then
    die "could not write ${conf}"
  fi

  # Running already: swap peers in place, other connections stay up.
  if systemctl is-active --quiet "wg-quick@${VPN_IF}"; then
    wg syncconf "$VPN_IF" <(wg-quick strip "$conf") || die "wg syncconf ${VPN_IF} failed"
  else
    systemctl enable --now "wg-quick@${VPN_IF}" || die "could not start wg-quick@${VPN_IF}"
  fi

  # Our chains: create if missing, then flush and refill.
  while read -r table chain; do
    iptables -t "$table" -L "$chain" -n >/dev/null 2>&1 || iptables -t "$table" -N "$chain" \
      || die "firewall: could not create ${chain}"
    iptables -t "$table" -F "$chain" || die "firewall: could not flush ${chain}"
  done < <(_vpn_chains)
  while read -r table chain rest; do
    read -ra args <<< "$rest"
    iptables -t "$table" -A "$chain" "${args[@]}" || die "firewall: could not add '${chain} ${rest}'"
  done <<< "$rules"

  # Jumps into them, each added once; stale tagged jumps are removed.
  jumps="$(_vpn_jumps)"
  _vpn_drop_jumps "$jumps"
  while read -r table chain rest; do
    read -ra args <<< "$rest"
    iptables -t "$table" -C "$chain" "${args[@]}" >/dev/null 2>&1 && continue
    iptables -t "$table" -I "$chain" 1 "${args[@]}" || die "firewall: could not add the jump from ${chain} (is Docker running?)"
  done <<< "$jumps"

  vpn_gateway_sync
  log "VPN up on ${VPN_IF} (UDP $(_vpn_port))"
}

# Holds the VPN lock, so a profile added meanwhile is not dropped by syncconf.
vpn_up() {
  ( vpn_lock && _vpn_up_locked ) || exit $?
}

# Takes the interface and our rules away. Profiles and keys stay in VPN_DIR.
vpn_down() {
  local table chain
  _vpn_drop_jumps
  while read -r table chain; do
    iptables -t "$table" -L "$chain" -n >/dev/null 2>&1 || continue
    iptables -t "$table" -F "$chain" || die "firewall: could not flush ${chain}"
    iptables -t "$table" -X "$chain" || die "firewall: could not remove ${chain}"
  done < <(_vpn_chains)
  systemctl disable --now "wg-quick@${VPN_IF}" || die "could not stop wg-quick@${VPN_IF}"
  log "VPN down; profiles kept in ${VPN_DIR}"
}
