#!/usr/bin/env bash
# Tests for the VPN's systemd units and `quarantine vpn install`.
# Install runs against a scratch folder (QUARANTINE_HOST_ROOT) with fake
# apt-get, getent, groupadd, sysctl, systemctl and id that log their calls.
# The rest of the fakes and the temp repo come from tests/vpn_fakes.sh.
# shellcheck source=tests/vpn_fakes.sh
source "$(dirname "$0")/vpn_fakes.sh"

units="$root/infra/vpn/systemd"
export HOSTR="$base/host"
export QUARANTINE_HOST_ROOT="$HOSTR"

# has_line <file> <line> — the unit file has exactly this line.
has_line() { grep -qxF "$2" "$1" || fail "$(basename "$1") has no line '$2'"; }

test_vpn_units_socket() {
  local f="$units/quarantine-vpn-api.socket"
  has_line "$f" "ListenStream=/run/quarantine-vpn/api.sock"
  has_line "$f" "SocketMode=0660"
  has_line "$f" "SocketGroup=quarantine-vpn"
  has_line "$f" "Accept=yes"
  has_line "$f" "DirectoryMode=0750"
  has_line "$f" "WantedBy=sockets.target"
}

test_vpn_units_api_service() {
  local f="$units/quarantine-vpn-api@.service"
  has_line "$f" "ExecStart=/usr/local/bin/quarantine vpn api"
  has_line "$f" "StandardInput=socket"
  has_line "$f" "StandardOutput=socket"
  has_line "$f" "StandardError=journal"
  has_line "$f" "User=root"
  has_line "$f" "RuntimeMaxSec=30"
}

test_vpn_units_boot() {
  local f="$units/quarantine-vpn-boot.service"
  has_line "$f" "After=docker.service network-online.target"
  has_line "$f" "Wants=network-online.target"
  has_line "$f" "Requires=docker.service"
  has_line "$f" "Type=oneshot"
  has_line "$f" "ExecStart=/usr/local/bin/quarantine vpn up"
  has_line "$f" "WantedBy=multi-user.target"
  # The interface is never enabled at boot: `vpn up` starts it after the firewall.
  if grep -q "wg-quick" "$f"; then fail "boot unit refers to wg-quick"; fi
}

# Extra fakes for install. Groups are kept in $HOSTR/groups.
cat > "$fakes/getent" <<'FAKE'
#!/usr/bin/env bash
echo "getent $*" >> "$CALLS"
[[ "$1" == group ]] && grep -q "^$2:" "$HOSTR/groups" 2>/dev/null && { grep "^$2:" "$HOSTR/groups"; exit 0; }
exit 2
FAKE
cat > "$fakes/groupadd" <<'FAKE'
#!/usr/bin/env bash
echo "groupadd $*" >> "$CALLS"
echo "${*: -1}:x:${2}:" >> "$HOSTR/groups"
FAKE
for c in apt-get sysctl; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$CALLS"\nexit 0\n' "$c" > "$fakes/$c"
done
printf '#!/usr/bin/env bash\n[[ "$1" == -u ]] && { echo "${FAKE_UID:-0}"; exit 0; }\nexec /usr/bin/id "$@"\n' > "$fakes/id"
chmod +x "$fakes"/*

fresh_host() {
  rm -rf "$HOSTR" "$QUARANTINE_VPN_DIR"
  mkdir -p "$HOSTR"
  : > "$CALLS"
}

test_vpn_install() {
  fresh_host
  local out key
  out="$("$q" vpn install 2>&1)" || fail "vpn install failed: $out"
  local log; log="$(cat "$CALLS")"
  assert_contains "$log" "apt-get install -y wireguard-tools qrencode" "installs the packages"
  assert_contains "$log" "groupadd -g 64700 quarantine-vpn" "adds the group"
  assert_eq "700" "$(stat -c %a "$QUARANTINE_VPN_DIR" 2>/dev/null || stat -f %Lp "$QUARANTINE_VPN_DIR")" "VPN_DIR is 0700"
  [[ -f "$QUARANTINE_VPN_DIR/gateway/haproxy.cfg" ]] || fail "no initial haproxy.cfg"
  assert_contains "$(cat "$QUARANTINE_VPN_DIR/gateway/haproxy.cfg" 2>/dev/null)" "listen postgres-5432" "haproxy.cfg has the services"
  key="$(cat "$QUARANTINE_VPN_DIR/server.key" 2>/dev/null)"
  assert_eq "$PRIV" "$key" "server key from wg genkey"
  assert_eq "600" "$(stat -c %a "$QUARANTINE_VPN_DIR/server.key" 2>/dev/null || stat -f %Lp "$QUARANTINE_VPN_DIR/server.key")" "server.key is 0600"
  assert_eq "net.ipv4.ip_forward=1" "$(cat "$HOSTR/etc/sysctl.d/99-quarantine-vpn.conf" 2>/dev/null)" "ip forwarding file"
  assert_contains "$log" "sysctl" "ip forwarding applied"
  local u
  for u in quarantine-vpn-api.socket quarantine-vpn-api@.service quarantine-vpn-boot.service; do
    cmp -s "$units/$u" "$HOSTR/etc/systemd/system/$u" || fail "$u not copied to /etc/systemd/system"
  done
  assert_contains "$log" "systemctl daemon-reload" "daemon-reload"
  assert_contains "$log" "systemctl enable --now quarantine-vpn-api.socket" "socket enabled and started"
  # Installed, not enabled: `vpn up` enables it (only with vpn: true).
  if grep -q "enable.*quarantine-vpn-boot" "$CALLS"; then fail "install enabled the boot unit"; fi
  if grep -q "wg-quick" "$CALLS"; then fail "install touched wg-quick"; fi

  # Again: the key is kept byte for byte (but made 0600), the group is not
  # added twice, unchanged units do not restart the socket.
  printf 'restoredkeyRRRRRRRRRRRRRRRRRRRRRRRRRRRRRRR=\n' > "$QUARANTINE_VPN_DIR/server.key"
  chmod 644 "$QUARANTINE_VPN_DIR/server.key"
  cp "$QUARANTINE_VPN_DIR/server.key" "$base/key.before"
  : > "$CALLS"
  out="$("$q" vpn install 2>&1)" || fail "second vpn install failed: $out"
  cmp -s "$base/key.before" "$QUARANTINE_VPN_DIR/server.key" || fail "second install changed server.key"
  if grep -q '^groupadd' "$CALLS"; then fail "second install ran groupadd again"; fi
  if grep -q 'wg genkey' "$CALLS"; then fail "second install ran wg genkey"; fi
  assert_eq "600" "$(stat -c %a "$QUARANTINE_VPN_DIR/server.key" 2>/dev/null || stat -f %Lp "$QUARANTINE_VPN_DIR/server.key")" "restored server.key made 0600"
  assert_contains "$(cat "$CALLS")" "systemctl daemon-reload" "second install reloads units"
  if grep -q "restart quarantine-vpn-api.socket" "$CALLS"; then fail "unchanged socket unit restarted"; fi

  # An older socket unit on the host: a running socket is restarted to pick it up.
  echo "# old" >> "$HOSTR/etc/systemd/system/quarantine-vpn-api.socket"
  : > "$CALLS"
  out="$("$q" vpn install 2>&1)" || fail "third vpn install failed: $out"
  cmp -s "$units/quarantine-vpn-api.socket" "$HOSTR/etc/systemd/system/quarantine-vpn-api.socket" || fail "socket unit not updated"
  local reload restart
  reload="$(grep -n '^systemctl daemon-reload' "$CALLS" | cut -d: -f1)"
  restart="$(grep -n '^systemctl restart quarantine-vpn-api.socket' "$CALLS" | cut -d: -f1)"
  [[ -n "$restart" ]] || fail "changed socket unit not restarted"
  [[ -n "$reload" && -n "$restart" ]] && (( reload < restart )) || fail "socket restarted before daemon-reload"
}

# A quarantine-vpn group with another GID: stop and say how to fix it.
test_vpn_install_wrong_gid() {
  fresh_host
  echo "quarantine-vpn:x:1234:" > "$HOSTR/groups"
  local out
  out="$("$q" vpn install 2>&1)" && fail "install went on with the wrong GID"
  assert_contains "$out" "1234" "names the wrong GID"
  assert_contains "$out" "groupmod -g 64700 quarantine-vpn" "says how to fix it"
  [[ -e "$QUARANTINE_VPN_DIR/server.key" ]] && fail "install with the wrong GID made a key"
  if grep -q '^groupadd' "$CALLS"; then fail "groupadd ran"; fi
}

test_vpn_install_refusals() {
  fresh_host
  local out
  out="$(QUARANTINE_IN_CONTAINER=1 "$q" vpn install 2>&1)" && fail "vpn install ran in a container"
  assert_contains "$out" "run it on the server" "install in a container"
  if grep -qE "^(docker run|apt-get|groupadd)" "$CALLS"; then fail "install in a container did something"; fi
  out="$(FAKE_UID=1000 "$q" vpn install 2>&1)" && fail "vpn install ran as non-root"
  assert_contains "$out" "root" "install as non-root"
  [[ -e "$QUARANTINE_VPN_DIR/server.key" ]] && fail "non-root install made a key"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_vpn_'); do "$t"; done
