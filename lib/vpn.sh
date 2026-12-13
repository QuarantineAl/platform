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

# Each port is used once (it is the port on 10.67.0.1), and at most 15
# entries: the firewall lists the ports in one iptables multiport rule.
vpn_services_parse() {
  local list="$1" entry container port network out="" seen=" " n=0
  local re='^([A-Za-z0-9_.-]+):([0-9]{1,5})@([A-Za-z0-9_.-]+)$'
  [[ -n "$list" ]] || die "VPN_SERVICES is empty; use container:port@network,..."
  while IFS= read -r entry; do
    [[ "$entry" =~ $re ]] || die "VPN_SERVICES entry '${entry}' must look like container:port@network"
    container="${BASH_REMATCH[1]}"; port="$((10#${BASH_REMATCH[2]}))"; network="${BASH_REMATCH[3]}"
    (( port >= 1 && port <= 65535 )) || die "VPN_SERVICES entry '${entry}': port must be 1-65535"
    [[ "$seen" != *" ${port} "* ]] || die "VPN_SERVICES uses port ${port} more than once; each service needs its own port"
    seen+="${port} "
    n=$((n + 1))
    (( n <= 15 )) || die "VPN_SERVICES has more than 15 entries (the firewall takes at most 15 ports)"
    out+="${container} ${port} ${network}"$'\n'
  done < <(printf '%s\n' "${list//,/$'\n'}")
  printf '%s' "$out"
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

# vpn_audit <op> <name> <kind> <by> — appends one JSON line. Caller holds
# the lock. Fails (returns 1) when the line could not be written.
vpn_audit() {
  OP="$1" NAME="$2" KIND="$3" BY="$4" AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    yq -n -o json -I0 '{"at": strenv(AT), "op": strenv(OP), "name": strenv(NAME), "kind": strenv(KIND), "by": strenv(BY)}' \
    >> "${VPN_DIR}/audit.log" \
    && chmod 600 "${VPN_DIR}/audit.log"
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
  local name="$1" kind="$2" key="$3" by="$4" prefix lo hi i addr new old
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
  old="$(vpn_peers_json)"
  vpn_peers_write "$new"
  # No change without its audit line: put peers.json back.
  if ! vpn_audit add "$name" "$kind" "$by"; then
    vpn_peers_write "$old"
    die "could not write ${VPN_DIR}/audit.log; profile '${name}' was not added"
  fi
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
  local name="$1" by="$2" kind new old
  vpn_peers_check
  kind="$(vpn_peers_json | NAME="$name" yq -p json '.peers[] | select(.name == strenv(NAME)) | .kind')"
  [[ -n "$kind" ]] || die "not_found: no profile named '${name}'"
  new="$(vpn_peers_json | NAME="$name" yq -p json -o json '.peers |= map(select(.name != strenv(NAME)))')" \
    || die "corrupt: could not update peers.json"
  old="$(vpn_peers_json)"
  vpn_peers_write "$new"
  if ! vpn_audit remove "$name" "$kind" "$by"; then
    vpn_peers_write "$old"
    die "could not write ${VPN_DIR}/audit.log; profile '${name}' was not removed"
  fi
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
_vpn_gateway_ip() { printf '%s' "${VPN_GATEWAY_IP:-10.67.255.2}"; }
_vpn_http_port() { printf '%s' "${TRAEFIK_HTTP_PORT:-80}"; }
_vpn_https_port() { printf '%s' "${TRAEFIK_HTTPS_PORT:-443}"; }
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

# Prints one rule per line as "<table> <chain> <iptables args>", in order.
# vpn_up loads them per table with iptables-restore (each line becomes
# `-A <chain> <args>`). Full profiles are the lower half of the subnet,
# internet-only the upper.
vpn_firewall_rules() {
  local wan="$1" public_ip="$2" prefix subnet gw full net ports="" sep="" svc entry container port network web
  [[ "$wan" =~ ^[A-Za-z0-9_.@-]+$ ]] || die "'${wan}' is not a network interface name"
  vpn_ip_to_int "$public_ip" >/dev/null || exit 1
  subnet="$(_vpn_subnet)"
  prefix="$(vpn_subnet_prefix "$subnet")" || exit 1
  gw="$(_vpn_gateway_ip)"
  vpn_ip_to_int "$gw" >/dev/null || exit 1
  for web in "$(_vpn_http_port)" "$(_vpn_https_port)"; do
    [[ "$web" =~ ^[0-9]{1,5}$ ]] || die "TRAEFIK_HTTP_PORT / TRAEFIK_HTTPS_PORT must be port numbers, got '${web}'"
  done
  full="${prefix}.0/25"
  svc="$(vpn_services_parse "$(_vpn_services)")" || exit 1
  local -a services=()
  mapfile -t services <<< "$svc"

  local dnat="nat QUARANTINE-VPN-DNAT" fwd="filter QUARANTINE-VPN-FWD" in="filter QUARANTINE-VPN-IN" out="filter QUARANTINE-VPN-OUT"
  for entry in "${services[@]}"; do
    read -r container port network <<< "$entry"
    echo "$dnat -i ${VPN_IF} -s ${full} -d ${prefix}.1 -p tcp --dport ${port} -j DNAT --to-destination ${gw}:${port}"
    ports+="${sep}${port}"; sep=","
  done
  echo "nat QUARANTINE-VPN-NAT -s ${subnet} -o ${wan} -j MASQUERADE"

  echo "$fwd -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  # Link-local holds the cloud metadata service: no profile reaches it.
  echo "$fwd -s ${subnet} -d 169.254.0.0/16 -j DROP"
  # The org's websites: Docker DNATs the public IP's web ports to Traefik,
  # so these leave on a Docker bridge, not the WAN. Both kinds get them.
  echo "$fwd -s ${subnet} -m conntrack --ctorigdst ${public_ip} --ctorigdstport $(_vpn_http_port) -j ACCEPT"
  echo "$fwd -s ${subnet} -m conntrack --ctorigdst ${public_ip} --ctorigdstport $(_vpn_https_port) -j ACCEPT"
  echo "$fwd -s ${full} -d ${gw} -p tcp -m multiport --dports ${ports} -j ACCEPT"
  # No profile reaches the server's own network or other private ones: on a
  # server at home that is the home network. The services above come first,
  # since the gateway has a private address too.
  for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
    echo "$fwd -s ${subnet} -d ${net} -j DROP"
  done
  echo "$fwd -s ${subnet} -o ${wan} -j ACCEPT"
  echo "$fwd -j DROP"

  # Nothing on the host itself (SSH, the Docker API, ...) over the VPN.
  echo "$in -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  echo "$in -j DROP"

  # Containers may answer peers but never open connections to them.
  echo "$out -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  echo "$out -j DROP"
}

# Our jumps from the built-in chains, as "<table> <chain> <args>".
_vpn_jumps() {
  local tag="-m comment --comment quarantine-vpn"
  echo "filter DOCKER-USER -i ${VPN_IF} ${tag} -j QUARANTINE-VPN-FWD"
  echo "filter DOCKER-USER -o ${VPN_IF} ${tag} -j QUARANTINE-VPN-OUT"
  echo "filter INPUT -i ${VPN_IF} ${tag} -j QUARANTINE-VPN-IN"
  echo "nat PREROUTING -i ${VPN_IF} ${tag} -j QUARANTINE-VPN-DNAT"
  echo "nat POSTROUTING -s $(_vpn_subnet) ${tag} -j QUARANTINE-VPN-NAT"
}

_vpn_chains() {
  printf '%s\n' "filter QUARANTINE-VPN-FWD" "filter QUARANTINE-VPN-IN" "filter QUARANTINE-VPN-OUT" \
    "nat QUARANTINE-VPN-DNAT" "nat QUARANTINE-VPN-NAT"
}

# _vpn_restore_input <table> <rules> — iptables-restore input for our chains
# in one table. Declaring a chain flushes it, so with --noflush the chains
# are swapped in one step and nothing else in the table changes.
_vpn_restore_input() {
  local want="$1" rules="$2" table chain rest
  printf '*%s\n' "$want"
  while read -r table chain; do
    [[ "$table" == "$want" ]] && printf ':%s - [0:0]\n' "$chain"
  done < <(_vpn_chains)
  while read -r table chain rest; do
    [[ "$table" == "$want" ]] && printf -- '-A %s %s\n' "$chain" "$rest"
  done <<< "$rules"
  printf 'COMMIT\n'
}

# _vpn_chain_rules <table> <chain> — the chain's rules as args, in order
# (quotes dropped: some builds print the comment quoted). Fails if no chain.
_vpn_chain_rules() {
  local rules
  rules="$(iptables -t "$1" -S "$2" 2>/dev/null)" || return 1
  rules="${rules//\"/}"
  grep "^-A $2 " <<< "$rules" | sed "s/^-A $2 //" || true
}

_vpn_tagged() { [[ " $1 " == *" --comment quarantine-vpn "* ]]; }

# _vpn_sync_jumps <jumps> — makes our tagged jumps in each built-in chain
# exactly <jumps> (lines of _vpn_jumps; empty removes them all), at the top
# of the chain. New ones go in before old ones are deleted (by number,
# from the bottom), so there is never a moment without them.
_vpn_sync_jumps() {
  local jumps="$1" table_chain table chain want have k n rule i
  local -a args nums
  for table_chain in "filter DOCKER-USER" "filter INPUT" "nat PREROUTING" "nat POSTROUTING"; do
    read -r table chain <<< "$table_chain"
    want="$(grep "^${table} ${chain} " <<< "$jumps" | sed "s/^${table} ${chain} //" || true)"
    k=0; [[ -n "$want" ]] && k="$(wc -l <<< "$want")"
    if ! have="$(_vpn_chain_rules "$table" "$chain")"; then
      (( k == 0 )) && continue
      die "firewall: chain ${chain} is missing (is Docker running?)"
    fi
    if (( k > 0 )) && [[ "$(head -n "$k" <<< "$have" | sort)" != "$(sort <<< "$want")" ]]; then
      while IFS= read -r rule; do
        read -ra args <<< "$rule"
        iptables -t "$table" -I "$chain" 1 "${args[@]}" || die "firewall: could not add the jump from ${chain}"
      done < <(awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }' <<< "$want")
      have="$(_vpn_chain_rules "$table" "$chain")" || die "firewall: could not read ${chain}"
    fi
    n=0; nums=()
    while IFS= read -r rule; do
      [[ -n "$rule" ]] || continue
      n=$((n + 1))
      (( n > k )) && _vpn_tagged "$rule" && nums+=("$n")
    done <<< "$have"
    for (( i = ${#nums[@]} - 1; i >= 0; i-- )); do
      iptables -t "$table" -D "$chain" "${nums[i]}" || die "firewall: could not remove an old jump from ${chain}"
    done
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

# With ufw active, WireGuard's UDP port must be allowed ("51820" or
# "51820/udp"). We never change ufw.
_vpn_ufw_check() {
  local port status
  port="$(_vpn_port)"
  command -v ufw >/dev/null 2>&1 || return 0
  status="$(ufw status 2>/dev/null)" || return 0
  grep -q '^Status: active' <<< "$status" || return 0
  grep -Eq "^${port}(/udp)?[[:space:]]+ALLOW" <<< "$status" \
    || die "ufw_closed: ufw blocks the VPN port; run once, as root on this server: ufw allow ${port}/udp"
}

# haproxy.cfg for the vpn-gateway: one plain TCP forward per VPN_SERVICES
# entry. Container names are looked up through Docker's DNS, so a recreated
# container's new address is picked up without restarting the gateway.
# It listens only on its VPN address (VPN_GATEWAY_IP): the gateway also sits
# on each service's network, and must not be a way from one to the other.
vpn_gateway_render() {
  local name port net svc gw
  svc="$(vpn_services_parse "$(_vpn_services)")" || exit 1
  gw="$(_vpn_gateway_ip)"
  vpn_ip_to_int "$gw" >/dev/null || exit 1
  cat <<'CFG'
global
    maxconn 256

defaults
    mode tcp
    timeout connect 5s
    timeout client 1h
    timeout server 1h

resolvers docker
    nameserver d 127.0.0.11:53
    hold valid 10s
CFG
  while read -r name port net; do
    printf '\nlisten %s-%s\n    bind %s:%s\n    server s %s:%s resolvers docker init-addr none\n' \
      "$name" "$port" "$gw" "$port" "$name" "$port"
  done <<< "$svc"
}

# vpn_gateway_write — writes gateway/haproxy.cfg if it differs; prints 1
# when it changed, else 0.
vpn_gateway_write() {
  local cfg_dir="${VPN_DIR}/gateway" new
  new="$(vpn_gateway_render)" || exit 1
  { mkdir -p "$cfg_dir" && chmod 755 "$cfg_dir"; } || die "could not create ${cfg_dir}"
  if [[ ! -f "${cfg_dir}/haproxy.cfg" ]] || [[ "$(cat "${cfg_dir}/haproxy.cfg")" != "$new" ]]; then
    printf '%s\n' "$new" > "${cfg_dir}/haproxy.cfg.tmp" && chmod 644 "${cfg_dir}/haproxy.cfg.tmp" \
      && mv "${cfg_dir}/haproxy.cfg.tmp" "${cfg_dir}/haproxy.cfg" || die "could not write ${cfg_dir}/haproxy.cfg"
    echo 1
  else
    echo 0
  fi
}

# Writes the gateway's config, joins the container to each service's network
# and restarts it only when the config changed (a new network needs no
# restart). A network join is lost when the container is recreated; that is
# fine, `quarantine start` runs `vpn up` (and so this) after the apps are up.
# The gateway folder is 0755 and the config 0644: haproxy runs as a non-root
# user and the config holds no secrets. $VPN_DIR itself stays 0700.
vpn_gateway_sync() {
  local gw=quarantine-vpn-gateway changed joined name port net
  changed="$(vpn_gateway_write)" || exit 1
  if ! joined="$(docker container inspect --format '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$gw" 2>/dev/null)"; then
    warn "${gw} is not running (is vpn: true set and the environment started?); the VPN cannot reach internal services yet"
    return 0
  fi
  while read -r name port net; do
    if ! docker network inspect "$net" >/dev/null 2>&1; then
      warn "${net} does not exist; ${name} is not reachable over the VPN"
    elif [[ " ${joined} " != *" ${net} "* ]]; then
      docker network connect "$net" "$gw" >/dev/null || die "could not connect ${gw} to ${net}"
      joined+=" ${net}"
    fi
  done < <(vpn_services_parse "$(_vpn_services)")
  (( changed )) && { docker restart "$gw" >/dev/null || die "could not restart ${gw}"; }
  return 0
}

# Order matters: the firewall is in place before the interface comes up, so
# a failure leaves no tunnel without rules. The interface is started, never
# enabled: at boot it comes up through `vpn up` (after Docker), not before.
_vpn_up_locked() {
  local conf conf_text wan public_ip rules prefix table input
  [[ -f "${VPN_DIR}/server.key" ]] \
    || die "not_installed: no server key; run once, as root on this server: quarantine vpn install"
  _vpn_route_clash
  _vpn_ufw_check
  read -r wan public_ip <<< "$(_vpn_wan)"
  [[ -n "$public_ip" ]] || exit 1
  rules="$(vpn_firewall_rules "$wan" "$public_ip")" || exit 1
  conf_text="$(vpn_render_server_conf)" || exit 1
  prefix="$(vpn_subnet_prefix "$(_vpn_subnet)")" || exit 1

  # 1. Our chains, each table swapped in one step. Jumps on -i/-o
  #    wg-quarantine work even before the interface exists.
  for table in filter nat; do
    input="$(_vpn_restore_input "$table" "$rules")"
    iptables-restore --noflush <<< "$input" || die "firewall: could not load the ${table} rules"
  done
  _vpn_sync_jumps "$(_vpn_jumps)"

  # 2. The config: 0600 from the start (it holds the server's private key).
  conf="$(_vpn_conf_path)"
  ( umask 077; mkdir -p "$(dirname "$conf")" ) || die "could not create $(dirname "$conf")"
  if ! { ( umask 077; printf '%s\n' "$conf_text" > "${conf}.tmp" ) && chmod 600 "${conf}.tmp" && mv "${conf}.tmp" "$conf"; }; then
    die "could not write ${conf}"
  fi

  # 3. The interface. Running already: swap peers in place so other
  #    connections stay up, unless the address changed (syncconf can't).
  if ! systemctl is-active --quiet "wg-quick@${VPN_IF}"; then
    systemctl start "wg-quick@${VPN_IF}" || die "could not start wg-quick@${VPN_IF}"
  elif [[ " $(ip -4 -o addr show dev "$VPN_IF" 2>/dev/null) " != *" inet ${prefix}.1/24 "* ]]; then
    systemctl restart "wg-quick@${VPN_IF}" || die "could not restart wg-quick@${VPN_IF}"
  else
    wg syncconf "$VPN_IF" <(wg-quick strip "$conf") || die "wg syncconf ${VPN_IF} failed"
  fi

  vpn_gateway_sync

  # 4. Bring it back after a reboot. Only `vpn up` turns this on (and `start`
  #    runs `vpn up` only with `vpn: true`), so the VPN stays off elsewhere.
  if ! systemctl is-enabled --quiet quarantine-vpn-boot.service 2>/dev/null; then
    systemctl enable --quiet quarantine-vpn-boot.service \
      || warn "could not enable quarantine-vpn-boot.service; the VPN will not come back after a reboot (run: quarantine vpn install)"
  fi
  log "VPN up on ${VPN_IF} (UDP $(_vpn_port))"
}

# Holds the VPN lock, so a profile added meanwhile is not dropped by syncconf.
vpn_up() {
  ( vpn_lock && _vpn_up_locked ) || exit $?
}

# The interface goes first, so no tunnel is ever left without rules.
_vpn_down_locked() {
  local table chain
  # First, so a reboot cannot bring it back even if a later step fails.
  systemctl disable --quiet quarantine-vpn-boot.service 2>/dev/null \
    || warn "could not disable quarantine-vpn-boot.service"
  systemctl stop "wg-quick@${VPN_IF}" || die "could not stop wg-quick@${VPN_IF}"
  # Older builds enabled it at boot; harmless when it is not enabled.
  systemctl disable "wg-quick@${VPN_IF}" >/dev/null 2>&1 || true
  _vpn_sync_jumps ""
  while read -r table chain; do
    iptables -t "$table" -L "$chain" -n >/dev/null 2>&1 || continue
    iptables -t "$table" -F "$chain" || die "firewall: could not flush ${chain}"
    iptables -t "$table" -X "$chain" || die "firewall: could not remove ${chain}"
  done < <(_vpn_chains)
  _vpn_gateway_stop
  log "VPN down; profiles kept in ${VPN_DIR}"
}

# Stops the gateway container if there is one. Docker being down is only a
# warning: the interface and rules are already gone, so nothing reaches it.
# The next `quarantine start` with `vpn: true` starts it again.
_vpn_gateway_stop() {
  local gw=quarantine-vpn-gateway
  if ! docker info >/dev/null 2>&1; then
    warn "Docker is not reachable; could not check or stop ${gw}"
  elif docker container inspect "$gw" >/dev/null 2>&1; then
    docker stop "$gw" >/dev/null || warn "could not stop ${gw}"
  fi
}

# Takes the interface and our rules away. Profiles and keys stay in VPN_DIR.
vpn_down() {
  ( vpn_lock && _vpn_down_locked ) || exit $?
}

# --- client profiles and running on the host --------------------------------
#
#   vpn_render_profile <client_private_key> <address>
#                         prints the WireGuard client config. Uses VPN_DNS,
#                         VPN_ENDPOINT (else vpn.$DOMAIN) and VPN_PORT.
#   vpn_profile_make <name> <kind> <by>
#                         makes a profile, prints its client config.
#   vpn_profile_remove <name> <by>
#   vpn_profiles_json     the profiles with traffic, as a JSON array.
#   _vpn_on_host <args...>
#                         runs `quarantine vpn <args>` on the server, from a
#                         container (the CI runner). Returns its status.

# AllowedIPs includes ::/0 so a device's IPv6 traffic goes into the tunnel
# (where it is dropped) instead of around it.
vpn_render_profile() {
  local priv="$1" addr="$2" server_pub dns endpoint
  _vpn_need_key
  server_pub="$(wg pubkey < "${VPN_DIR}/server.key")" || die "could not read the server key"
  dns="${VPN_DNS:-1.1.1.1,9.9.9.9}"
  dns="${dns// /}"; dns="${dns//,/, }"
  endpoint="$(_vpn_endpoint)"
  printf '[Interface]\nPrivateKey = %s\nAddress = %s/32\nDNS = %s\n\n' "$priv" "$addr" "$dns"
  printf '[Peer]\nPublicKey = %s\nEndpoint = %s\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n' \
    "$server_pub" "$endpoint"
}

# "host:port" devices connect to.
_vpn_endpoint() { printf '%s:%s' "${VPN_ENDPOINT:-vpn.${DOMAIN}}" "$(_vpn_port)"; }

_vpn_need_key() {
  [[ -f "${VPN_DIR}/server.key" ]] \
    || die "not_installed: no server key; run once, as root on this server: quarantine vpn install"
}

# vpn_profile_make <name> <kind> <by> — makes a profile and prints its
# WireGuard config. The client's private key exists only in this shell and
# the output, never on disk. The peer is added to the running VPN at once;
# if the VPN is not running, `vpn up` loads it later.
vpn_profile_make() {
  local name="$1" kind="$2" by="$3" priv pub addr profile
  vpn_validate_name "$name"
  require_cmd wg
  _vpn_need_key
  priv="$(wg genkey)" && [[ -n "$priv" ]] || die "wg genkey failed"
  pub="$(printf '%s\n' "$priv" | wg pubkey)" && [[ -n "$pub" ]] || die "wg pubkey failed"
  addr="$(vpn_peer_add "$name" "$kind" "$pub" "$by")" || exit 1
  # Nobody would ever have this key, so do not keep the peer.
  if ! profile="$(vpn_render_profile "$priv" "$addr")"; then
    (vpn_peer_remove "$name" "$by") || warn "could not undo profile '${name}'; remove it with: quarantine vpn remove ${name}"
    die "could not make profile '${name}'; nothing was kept"
  fi
  wg set "$VPN_IF" peer "$pub" allowed-ips "${addr}/32" \
    || warn "profile saved, but could not add it to the running VPN; run: quarantine vpn up"
  printf '%s\n' "$profile"
}

# vpn_profile_remove <name> <by> — removes a profile and cuts its device off.
vpn_profile_remove() {
  local name="$1" by="$2" pub
  pub="$(vpn_peers_json | NAME="$name" yq -p json '.peers[] | select(.name == strenv(NAME)) | .public_key')"
  vpn_peer_remove "$name" "$by" || exit 1
  if [[ -n "$pub" ]]; then
    require_cmd wg
    wg set "$VPN_IF" peer "$pub" remove \
      || warn "profile removed, but could not drop it from the running VPN; run: quarantine vpn up"
  fi
}

# vpn_profiles_json — prints a JSON array of the profiles with
# name, kind, address, created_at, created_by, and from the running VPN
# last_handshake (epoch seconds, null if never), rx_bytes and tx_bytes.
vpn_profiles_json() {
  vpn_peers_check
  # wg dump: a header line, then "pubkey psk endpoint ips handshake rx tx keepalive".
  # Each value is checked, then they go to yq as one JSON object by public key.
  local dump="" stats="" p _psk _ep _ips h r t _ka
  dump="$(wg show "$VPN_IF" dump 2>/dev/null | tail -n +2)" || dump=""
  while IFS=$'\t' read -r p _psk _ep _ips h r t _ka; do
    [[ "$p" =~ ^[A-Za-z0-9+/]{43}=$ && "$h" =~ ^[0-9]+$ && "$r" =~ ^[0-9]+$ && "$t" =~ ^[0-9]+$ ]] || continue
    (( 10#$h > 0 )) && h=$((10#$h)) || h=null
    stats+="${stats:+,}\"${p}\":{\"h\":${h},\"r\":$((10#$r)),\"t\":$((10#$t))}"
  done <<< "$dump"
  # Built in yq from peers.json itself, so names and "by" values with
  # spaces or quotes come out exactly as stored.
  vpn_peers_json | STATS="{${stats}}" yq -p json -o json '(strenv(STATS) | @jsond) as $s | [.peers[] | {
      "name": (.name // ""), "kind": (.kind // ""), "address": (.address // ""),
      "created_at": (.created_at // ""), "created_by": (.created_by // ""),
      "last_handshake": ($s[.public_key // ""].h // null),
      "rx_bytes": ($s[.public_key // ""].r // 0), "tx_bytes": ($s[.public_key // ""].t // 0)}]'
}

# Inside the CI runner container, WireGuard and iptables would act on the
# container, not the server. So run the same command on the server: a
# throwaway container from our own image, in the server's namespaces
# (nsenter into PID 1). It runs this core's own quarantine, not
# /usr/local/bin's: during a deploy the link still points at the old core.
# /opt/quarantine is mounted at the same path in the runner, so the path
# exists on the server. --log-driver none keeps a printed profile out of
# Docker's log. Arguments go as separate words, never re-parsed.
_vpn_on_host() {
  local image
  image="$(docker inspect --format '{{.Image}}' "$(hostname)" 2>&1)" && [[ -n "$image" ]] \
    || die "could not find this container's image to reach the server: ${image:-no image ID}"
  docker run --rm --pull never --log-driver none --privileged --pid=host --net=host --entrypoint nsenter "$image" \
    -t 1 -m -u -i -n -p -- "${QUARANTINE_HOME}/bin/quarantine" vpn "$@"
}

# --- one-time setup: vpn install --------------------------------------------
# Run once, as root on the server (never in a container). Safe to run again:
# an existing server key (for example a restored one) is always kept.
# QUARANTINE_HOST_ROOT prefixes the /etc paths (tests point it at a scratch dir).

VPN_GID=64700

vpn_install() {
  local etc="${QUARANTINE_HOST_ROOT:-}/etc" src="${QUARANTINE_CORE}/infra/vpn/systemd" unit key
  [[ "$(id -u)" == 0 ]] || die "vpn install must run as root (try: sudo quarantine vpn install)"
  [[ -d "$src" ]] || die "no systemd units in ${src}"

  log "installing wireguard-tools and qrencode"
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard-tools qrencode; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y wireguard-tools qrencode \
      || die "could not install wireguard-tools and qrencode"
  fi

  # The vpn-ui container joins this group (by number) to reach the API socket.
  local gid
  if gid="$(getent group quarantine-vpn | cut -d: -f3)" && [[ -n "$gid" ]]; then
    [[ "$gid" == "$VPN_GID" ]] \
      || die "group quarantine-vpn has GID ${gid}, but the VPN needs ${VPN_GID} (vpn-ui joins it by number); fix it with: groupmod -g ${VPN_GID} quarantine-vpn"
  else
    groupadd -g "$VPN_GID" quarantine-vpn \
      || die "could not add group quarantine-vpn with GID ${VPN_GID} (is that GID taken?)"
  fi

  # The state folder, the gateway's first config and the server key.
  ( umask 077; mkdir -p "$VPN_DIR" ) && chmod 700 "$VPN_DIR" || die "could not create ${VPN_DIR}"
  vpn_gateway_write >/dev/null || exit 1
  ( vpn_lock && _vpn_install_key_locked ) || exit $?

  log "turning on IPv4 forwarding"
  mkdir -p "${etc}/sysctl.d" \
    && printf 'net.ipv4.ip_forward=1\n' > "${etc}/sysctl.d/99-quarantine-vpn.conf" \
    || die "could not write ${etc}/sysctl.d/99-quarantine-vpn.conf"
  sysctl -q -p "${etc}/sysctl.d/99-quarantine-vpn.conf" >/dev/null || die "could not turn on IPv4 forwarding"

  log "installing the systemd units"
  mkdir -p "${etc}/systemd/system" || die "could not create ${etc}/systemd/system"
  local socket_changed=0
  cmp -s "${src}/quarantine-vpn-api.socket" "${etc}/systemd/system/quarantine-vpn-api.socket" || socket_changed=1
  for unit in quarantine-vpn-api.socket quarantine-vpn-api@.service quarantine-vpn-boot.service; do
    install -m 0644 "${src}/${unit}" "${etc}/systemd/system/${unit}" || die "could not install ${unit}"
  done
  systemctl daemon-reload || die "systemctl daemon-reload failed"
  # A running socket keeps its old settings until it is restarted.
  if (( socket_changed )) && systemctl is-active --quiet quarantine-vpn-api.socket; then
    systemctl restart quarantine-vpn-api.socket || die "could not restart quarantine-vpn-api.socket"
  fi
  systemctl enable --now quarantine-vpn-api.socket || die "could not start quarantine-vpn-api.socket"
  # The boot unit is installed, not enabled: `vpn up` enables it, `vpn down`
  # disables it, so only environments with the VPN on start it at boot.

  key="$(wg pubkey < "${VPN_DIR}/server.key")" || die "could not read the server key"
  log "VPN installed; server public key: ${key}"
  log "next: set 'vpn: true' in the environment's manifest.yaml and deploy (or run: quarantine start)"
}

_vpn_install_key_locked() {
  if [[ -s "${VPN_DIR}/server.key" ]]; then
    chmod 600 "${VPN_DIR}/server.key" || die "could not chmod ${VPN_DIR}/server.key"
    log "keeping the existing server key"
    return 0
  fi
  local key
  key="$(wg genkey)" && [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "wg genkey failed"
  ( umask 077; printf '%s\n' "$key" > "${VPN_DIR}/server.key.tmp" ) \
    && chmod 600 "${VPN_DIR}/server.key.tmp" && mv "${VPN_DIR}/server.key.tmp" "${VPN_DIR}/server.key" \
    || die "could not write ${VPN_DIR}/server.key"
  log "made a new server key"
}

# --- the local API: vpn api -------------------------------------------------
# Runs as root behind quarantine-vpn-api.socket, one process per connection.
# Reads one request line of JSON (at most 65536 bytes) from stdin and writes
# one reply line of JSON to stdout:
#
#   {"op":"status"}  -> {"ok":true,"interface":..,"up":..,"endpoint":..,"public_key":..}
#   {"op":"list"}    -> {"ok":true,"profiles":[<as vpn_profiles_json>]}
#   {"op":"add","name":..,"kind":..,"by":..}  -> {"ok":true,"profile":{..},"config":".."}
#   {"op":"remove","name":..,"by":..}         -> {"ok":true}
#   failure          -> {"ok":false,"code":"<code>","error":"<message>"}
#
# The input comes from a web page, so it is checked before use and its
# values reach commands only through environment variables, never as code.

VPN_API_MAX=65536

# _vpn_api_error <code> <message> — prints an error reply.
_vpn_api_error() {
  CODE="$1" MSG="$2" yq -n -o json -I0 '{"ok": false, "code": strenv(CODE), "error": strenv(MSG)}'
}

# _vpn_api_field <request> <key> — prints the string value of <key>. Fails
# when it is missing, not a string, or has control characters (a newline
# could sneak past later checks).
_vpn_api_field() {
  printf '%s' "$1" | K="$2" yq -p json -e \
    '.[strenv(K)] | select(type == "!!str") | select(test("[[:cntrl:]]") | not)' 2>/dev/null
}

# _vpn_api_run <errfile> <function> <args...> — runs a lib function in a
# subshell, its errors in <errfile>. On failure prints the error reply: the
# codes the page knows pass through, anything else is "internal".
_vpn_api_run() {
  local errf="$1" out msg code
  shift
  : > "$errf"
  if out="$( ("$@") 2>"$errf")"; then
    cat "$errf" >&2
    printf '%s' "$out"
    return 0
  fi
  cat "$errf" >&2
  msg="$(grep '^\[quarantine\] ERROR: ' "$errf" | tail -n 1)"
  msg="${msg#\[quarantine\] ERROR: }"
  [[ -n "$msg" ]] || msg="unexpected error"
  code="${msg%%:*}"
  case "$code" in
    invalid_name|invalid_kind|exists|not_found|full|busy) msg="${msg#*: }" ;;
    *) code=internal ;;
  esac
  _vpn_api_error "$code" "$msg"
  return 1
}

# _vpn_api_handle <request line> — prints the reply.
_vpn_api_handle() {
  local req="$1" op name kind by errf out up pub profile
  if [[ -z "$req" ]] || ! printf '%s' "$req" | yq ea -p json -e \
      '[.] | ((length == 1) and (.[0] | type == "!!map") and ((.[0] | keys | length) == (.[0] | keys | unique | length)))' \
      >/dev/null 2>&1; then
    _vpn_api_error bad_request "the request must be one JSON object"
    return
  fi
  op="$(_vpn_api_field "$req" op)" || { _vpn_api_error bad_request "op must be a string"; return; }
  case "$op" in
    status|list) ;;
    add|remove)
      name="$(_vpn_api_field "$req" name)" || { _vpn_api_error bad_request "name must be a string"; return; }
      by="$(_vpn_api_field "$req" by)" && [[ "$by" =~ [^[:space:]] && ${#by} -le 254 ]] \
        || { _vpn_api_error bad_request "by must be a non-blank string of at most 254 characters"; return; }
      if [[ "$op" == add ]]; then
        kind="$(_vpn_api_field "$req" kind)" || { _vpn_api_error bad_request "kind must be a string"; return; }
      fi
      ;;
    *) _vpn_api_error bad_request "unknown op"; return ;;
  esac

  errf="$(mktemp)" || { _vpn_api_error internal "could not make a temp file"; return; }
  case "$op" in
    status)
      if systemctl is-active --quiet "wg-quick@${VPN_IF}"; then up=true; else up=false; fi
      if pub="$(_vpn_api_run "$errf" _vpn_server_pub)"; then
        UP="$up" IF="$VPN_IF" EP="$(_vpn_endpoint)" PUB="$pub" yq -n -o json -I0 \
          '{"ok": true, "interface": strenv(IF), "up": (strenv(UP) == "true"), "endpoint": strenv(EP), "public_key": strenv(PUB)}'
      else
        printf '%s' "$pub"
      fi
      ;;
    list)
      if out="$(_vpn_api_run "$errf" vpn_profiles_json)"; then
        printf '%s' "$out" | yq -p json -o json -I0 '{"ok": true, "profiles": .}'
      else
        printf '%s' "$out"
      fi
      ;;
    add)
      if out="$(_vpn_api_run "$errf" vpn_profile_make "$name" "$kind" "$by")"; then
        profile="$(vpn_profiles_json 2>/dev/null | NAME="$name" yq -p json -o json -I0 '.[] | select(.name == strenv(NAME))')"
        if [[ -n "$profile" ]]; then
          printf '%s' "$profile" | CONFIG="$out" yq -p json -o json -I0 '{"ok": true, "profile": ., "config": strenv(CONFIG)}'
        else
          _vpn_api_error internal "profile '${name}' was made but could not be read back"
        fi
      else
        printf '%s' "$out"
      fi
      ;;
    remove)
      if out="$(_vpn_api_run "$errf" vpn_profile_remove "$name" "$by")"; then
        printf '{"ok":true}'
      else
        printf '%s' "$out"
      fi
      ;;
  esac
  rm -f "$errf"
}

_vpn_server_pub() {
  _vpn_need_key
  wg pubkey < "${VPN_DIR}/server.key" || die "could not read the server key"
}

# vpn_api — reads one request from stdin, writes one reply line to stdout.
# Anything else that would go to stdout goes to stderr (the journal), so
# the page only ever sees the reply.
vpn_api() {
  # C locale: lengths and read -n count bytes, not characters.
  local LC_ALL=C line="" reply
  exec 3>&1 1>&2
  # Up to the first newline, at most one byte past the limit, for 10 s.
  IFS= read -r -t 10 -n $((VPN_API_MAX + 1)) line || true
  if (( ${#line} > VPN_API_MAX )); then
    reply="$(_vpn_api_error bad_request "the request is longer than ${VPN_API_MAX} bytes")"
  else
    reply="$(_vpn_api_handle "$line")"
  fi
  [[ -n "$reply" ]] || reply='{"ok":false,"code":"internal","error":"no reply"}'
  printf '%s\n' "$reply" >&3
}
