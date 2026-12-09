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
