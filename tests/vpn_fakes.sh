# shellcheck shell=bash
# Shared setup for the `quarantine vpn` tests (test_vpn_cli.sh,
# test_vpn_api.sh, test_vpn_units.sh): source it at the top of the file.
#
# Fake docker, wg, flock, sops, age-keygen, qrencode, iptables and systemctl
# on PATH log their calls to $CALLS; nothing touches the real host. FAKE_*
# variables change what they print. It also makes a temp repo with a copy of
# bin/quarantine ($q) and `fresh`, which resets to an empty, installed VPN.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"

fakes="$base/fakes"
mkdir -p "$fakes"
export CALLS="$base/calls.log"
PRIV="PPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPPP="
PUB="UUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUUU="
SERVER_KEY="SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS="
SERVER_PUB="VVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVV="
export PRIV PUB SERVER_KEY SERVER_PUB

cat > "$fakes/wg" <<'FAKE'
#!/usr/bin/env bash
echo "wg $*" >> "$CALLS"
case "$1" in
  genkey) echo "$PRIV" ;;
  pubkey) if [[ -t 0 ]]; then exit 1; fi
          k="$(cat)"
          if [[ "$k" == "$SERVER_KEY" ]]; then [[ "${FAKE_SERVER_PUB_FAIL:-}" == 1 ]] && exit 1; echo "$SERVER_PUB"; else echo "$PUB"; fi ;;
  show) printf 'SERVERPRIV\tSERVERPUB\t51820\toff\n'
        [[ -n "${FAKE_DUMP_PEER:-}" ]] && printf '%s\t(none)\t1.2.3.4:5555\t10.67.0.2/32\t%s\t%s\t%s\t25\n' "$FAKE_DUMP_PEER" "$FAKE_HANDSHAKE" "$FAKE_RX" "$FAKE_TX"
        exit 0 ;;
esac
exit 0
FAKE
cat > "$fakes/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in
  inspect) case "$*" in *State.Health*) echo healthy ;; *) echo "sha256:ownimage" ;; esac ;;
esac
exit 0
FAKE
# sops prints just the platform secrets `start` insists on.
cat > "$fakes/sops" <<'FAKE'
#!/usr/bin/env bash
cat <<'YAML'
core:
  traefik: {cloudflare_api_token: t}
  postgres: {admin_password: p}
  zitadel: {masterkey: m, admin_password: a, db_password: d}
  oauth2_proxy: {cookie_secret: c}
YAML
FAKE
cat > "$fakes/qrencode" <<'FAKE'
#!/usr/bin/env bash
echo "qrencode $*" >> "$CALLS"
FAKE
for c in flock age-keygen iptables systemctl; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$CALLS"\nexit 0\n' "$c" > "$fakes/$c"
done
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"

d="$(mktemp -d "$HARNESS_TMP/vpn.XXXXXX")"
repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
mkdir -p "$repo/infra"
cp -R "$root/infra/vpn" "$repo/infra/"
cp "$root/defaults.env" "$repo/"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
export QUARANTINE_VPN_DIR="$d/vpn"
export QUARANTINE_IN_CONTAINER=0
# shellcheck disable=SC2034  # q and home are read by the tests that source this file
q="$repo/bin/quarantine"
# shellcheck disable=SC2034
home="$(cd -P "$repo" && pwd)"

# fresh — an empty, installed VPN state.
fresh() {
  rm -rf "$QUARANTINE_VPN_DIR"; mkdir -p "$QUARANTINE_VPN_DIR"; chmod 700 "$QUARANTINE_VPN_DIR"
  printf '%s\n' "$SERVER_KEY" > "$QUARANTINE_VPN_DIR/server.key"
  : > "$CALLS"
}

