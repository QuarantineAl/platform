# shellcheck shell=bash
# Shared setup for the `quarantine panel` tests: source it at the top.
#
# Fake docker, systemctl, getent, groupadd, chgrp, id, flock and curl on PATH
# log their calls to $CALLS; nothing touches the real host. FAKE_* variables
# change what they print. It also makes a temp repo with a copy of
# bin/quarantine ($q), and `fresh`, which resets the panel's state.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
d="$(mktemp -d "$HARNESS_TMP/panel.XXXXXX")"
d="$(cd -P "$d" && pwd)"
fakes="$d/fakes"
mkdir -p "$fakes"
export CALLS="$d/calls.log" GROUPS_FILE="$d/groups" QUARANTINE_IN_CONTAINER=0

cat > "$fakes/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in
  ps) [[ "${FAKE_DOCKER_DOWN:-}" == 1 ]] && { echo "docker is down" >&2; exit 1; } ;;
  info) echo / ;;
  container|inspect) [[ -n "${FAKE_PANEL_IP:-}" ]] || exit 1; echo "$FAKE_PANEL_IP" ;;
esac
exit 0
FAKE
cat > "$fakes/systemctl" <<'FAKE'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
[[ "$*" != *is-active* ]]
FAKE
cat > "$fakes/getent" <<'FAKE'
#!/usr/bin/env bash
[[ "$1" == group ]] && grep "^$2:" "$GROUPS_FILE"
FAKE
cat > "$fakes/groupadd" <<'FAKE'
#!/usr/bin/env bash
echo "groupadd $*" >> "$CALLS"
echo "$3:x:$2:" >> "$GROUPS_FILE"
FAKE
cat > "$fakes/id" <<'FAKE'
#!/usr/bin/env bash
echo "${FAKE_UID:-0}"
FAKE
# The body arrives on stdin. Prints the reply, then the status on a line of
# its own, as the real one does with --write-out '\n%{http_code}'.
cat > "$fakes/curl" <<'FAKE'
#!/usr/bin/env bash
echo "curl $*" >> "$CALLS"
cat > "$CURL_BODY"
[[ -n "${FAKE_CURL_FAIL:-}" ]] && exit 7
printf '%s\n%s' "${FAKE_REPLY-}" "${FAKE_STATUS:-200}"
FAKE
for c in flock chgrp chown; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$CALLS"\nexit 0\n' "$c" > "$fakes/$c"
done
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"

repo="$(mk_repo)"
repo="$(cd -P "$repo" && pwd)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
cp -R "$root/infra" "$repo/"
cp "$root/components.yaml" "$root/defaults.env" "$root/VERSION" "$repo/"
printf 'apps: []\n' > "$repo/environments/dev/manifest.yaml"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
# shellcheck disable=SC2034  # q is read by the tests that source this file
q="$repo/bin/quarantine"

# use_env <env> <domain> — what this server is.
use_env() {
  mkdir -p "$repo/environments/$1"
  cp "$repo/environments/dev/manifest.yaml" "$repo/environments/$1/manifest.yaml" 2>/dev/null || true
  printf 'repo: %s\nenv: %s\ndomain: %s\nemail: ops@example.test\n' "$repo" "$1" "$2" > "$QUARANTINE_CONFIG_FILE"
}

# fresh [bare] — a new, empty state folder for the next test; with "bare" the
# panel was never installed. Nothing is deleted: helpers.sh cleans up at exit.
fresh() {
  local state
  state="$(mktemp -d "$d/state.XXXXXX")"
  export QUARANTINE_PANEL_DIR="$state/panel" QUARANTINE_HOST_ROOT="$state/host" CURL_BODY="$state/curl.body"
  mkdir -p "$QUARANTINE_HOST_ROOT"
  [[ "${1:-}" == bare ]] || mkdir -p "$QUARANTINE_PANEL_DIR"
  # shellcheck disable=SC2034  # read by the tests that source this file
  units="$QUARANTINE_HOST_ROOT/etc/systemd/system" file="$QUARANTINE_PANEL_DIR/panels.json"
  : > "$CALLS"; : > "$GROUPS_FILE"
  use_env dev dev.example.test
}

# mode <file> — its permission bits, on Linux and macOS.
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
