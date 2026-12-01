#!/usr/bin/env bash
# quarantine host setup / prune (provisioners/host.sh).
#
# Everything runs against a scratch folder (QUARANTINE_HOST_ROOT) with fake
# docker, systemctl and id commands that log their calls. The fake Docker
# switches live-restore on when it is reloaded with live-restore in its
# settings, like the real one.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"

fakes="$base/fakes"
mkdir -p "$fakes"
export CALLS="$base/calls.log" HOSTR="$base/host"
cat > "$fakes/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in
  info)
    if [[ "${2:-}" == "-f" ]]; then
      cat "$HOSTR/live" 2>/dev/null || echo false
    fi
    ;;
  ps) printf 'a\nb\n' ;;
  image|builder) echo "Total reclaimed space: 0B" ;;
esac
EOF
cat > "$fakes/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
if [[ "$1 ${2:-}" == "reload docker" && "${FAKE_RELOAD_BROKEN:-}" != 1 ]]; then
  grep -q '"live-restore": true' "$HOSTR/etc/docker/daemon.json" && echo true > "$HOSTR/live"
fi
exit 0
EOF
printf '#!/usr/bin/env bash\necho 0\n' > "$fakes/id"
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"
export QUARANTINE_HOST_ROOT="$HOSTR"

org="$base/org"
mkdir -p "$org"

# fresh_host: an empty host with systemd and Docker without live-restore.
fresh_host() {
  rm -rf "$HOSTR"
  mkdir -p "$HOSTR/run/systemd/system"
  : > "$CALLS"
}

setup() { bash "$root/provisioners/host.sh" setup "$org" dev /opt/quarantine/quarantine.yaml 2>&1; }
merge() {
  printf '%s' "$1" > "$base/in.json"
  ( source "$root/provisioners/host.sh" && daemon_json_merge "$base/in.json" ) | yq -p=json -o=json -I=0 .
}

# daemon_json_merge: adds live-restore and log limits, keeps what is there.
assert_eq '{"live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}' "$(merge '')" \
  "an empty file gets live-restore and log limits"
assert_eq '{"dns":["1.1.1.1"],"live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}' \
  "$(merge '{"dns":["1.1.1.1"]}')" "other settings are kept"
assert_eq '{"log-opts":{"max-size":"50m","max-file":"3"},"live-restore":true}' \
  "$(merge '{"log-opts":{"max-size":"50m"}}')" "a log size already set is kept"
assert_eq '{"log-driver":"local","live-restore":true}' "$(merge '{"log-driver":"local"}')" \
  "another log driver gets no json-file limits"
assert_eq '{"log-driver":"json-file","live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}' \
  "$(merge '{"log-driver":"json-file","live-restore":false}')" "live-restore false is switched on"

# setup on a new server: live-restore by reload first, then a restart for the
# log limits; journal cap; prune timer.
fresh_host
out="$(setup)" || fail "setup on a new server fails: $out"
calls="$(cat "$CALLS")"
reload_line="$(grep -n 'systemctl reload docker' "$CALLS" | cut -d: -f1)"
restart_line="$(grep -n 'systemctl restart docker' "$CALLS" | cut -d: -f1)"
[[ -n "$reload_line" && -n "$restart_line" && "$reload_line" -lt "$restart_line" ]] \
  || fail "Docker is reloaded (live-restore) before it restarts (log limits): $calls"
assert_eq '{"live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}' \
  "$(yq -p=json -o=json -I=0 . "$HOSTR/etc/docker/daemon.json")" "daemon.json has the new settings"
[[ ! -e "$HOSTR/etc/docker/daemon.json.before-quarantine" ]] || fail "no copy is kept when there was no daemon.json"
assert_contains "$(cat "$HOSTR/etc/systemd/journald.conf.d/quarantine.conf")" "SystemMaxUse=500M" "the journal is capped"
assert_contains "$calls" "systemctl restart systemd-journald" "journald reads its new cap"
assert_contains "$(cat "$HOSTR/etc/systemd/system/quarantine-prune.service")" \
  "ExecStart=/usr/local/bin/quarantine host prune" "the service runs host prune"
assert_contains "$(cat "$HOSTR/etc/systemd/system/quarantine-prune.service")" \
  "QUARANTINE_CONFIG_FILE=/opt/quarantine/quarantine.yaml" "the service names the config"
assert_contains "$(cat "$HOSTR/etc/systemd/system/quarantine-prune.timer")" "OnCalendar=" "the timer has a schedule"
assert_contains "$calls" "systemctl enable --now quarantine-prune.timer" "the timer is switched on"
[[ -d "$org/.quarantine-locks" ]] || fail "setup takes the deploy lock"

# setup again: nothing to change, so neither Docker nor journald restarts.
: > "$CALLS"
out="$(setup)" || fail "a second setup fails: $out"
calls="$(cat "$CALLS")"
case "$calls" in *"systemctl reload docker"*|*"systemctl restart docker"*) fail "a second setup touches Docker: $calls" ;; esac
case "$calls" in *"restart systemd-journald"*) fail "a second setup restarts journald: $calls" ;; esac

# An existing daemon.json: its settings stay, and the original is kept once.
fresh_host
mkdir -p "$HOSTR/etc/docker"
printf '{"dns":["1.1.1.1"]}\n' > "$HOSTR/etc/docker/daemon.json"
out="$(setup)" || fail "setup with an existing daemon.json fails: $out"
assert_eq '["1.1.1.1"]' "$(yq -p=json -o=json -I=0 '.dns' "$HOSTR/etc/docker/daemon.json")" "existing settings are kept"
assert_eq '{"dns":["1.1.1.1"]}' "$(yq -p=json -o=json -I=0 . "$HOSTR/etc/docker/daemon.json.before-quarantine")" \
  "the original daemon.json is kept next to it"

# A broken daemon.json: setup stops and changes nothing.
fresh_host
mkdir -p "$HOSTR/etc/docker"
printf '{"dns": [\n' > "$HOSTR/etc/docker/daemon.json"
assert_fails "setup stops on a broken daemon.json" setup
assert_eq '{"dns": [' "$(cat "$HOSTR/etc/docker/daemon.json")" "a broken daemon.json is left as it was"
case "$(cat "$CALLS")" in *"systemctl"*) fail "setup touches systemd after a broken daemon.json" ;; esac

# Docker does not switch live-restore on: setup stops before any restart.
fresh_host
FAKE_RELOAD_BROKEN=1 assert_fails "setup stops when live-restore stays off" setup
case "$(cat "$CALLS")" in *"systemctl restart docker"*) fail "Docker is restarted without live-restore" ;; esac

# Not root, or no systemd: setup refuses.
fresh_host
rm -rf "$HOSTR/run"
assert_fails "setup needs systemd" setup

# prune: images and build cache older than 3 days, never volumes.
: > "$CALLS"
bash "$root/provisioners/host.sh" prune >/dev/null 2>&1 || fail "prune fails"
calls="$(cat "$CALLS")"
assert_contains "$calls" "docker image prune -af --filter until=72h" "prune removes images older than 3 days"
assert_contains "$calls" "docker builder prune -af --filter until=72h" "prune removes build cache older than 3 days"
case "$calls" in *volume*) fail "prune touches volumes: $calls" ;; esac
