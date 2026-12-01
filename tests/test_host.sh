#!/usr/bin/env bash
# quarantine host setup / prune (provisioners/host.sh).
#
# Everything runs against a scratch folder (QUARANTINE_HOST_ROOT) with fake
# docker, dockerd, systemctl, pgrep and id commands that log their calls.
# The fake Docker switches live-restore on when it is reloaded with
# live-restore in its settings, like the real one. FAKE_* variables make
# the fakes fail or report other things.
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
    [[ "${FAKE_DOCKER_DOWN:-}" == 1 ]] && exit 1
    if [[ "${2:-}" == "-f" ]]; then
      [[ "$3" == "{{.LiveRestoreEnabled}}" ]] || { echo "unexpected format $3" >&2; exit 1; }
      cat "$HOSTR/live" 2>/dev/null || echo false
    fi
    ;;
  # c3 is a CI job's container that is gone by the time it is inspected:
  # like the real docker, inspect prints the others and then fails.
  ps) printf "c1\nc2\nc3\n" ;;
  inspect)
    case "$*" in
      *LogConfig*)
        case "$4" in
          c1) echo "/web json-file " ;;
          c2) echo "/db json-file 10m" ;;
        esac
        ;;
      *) echo "sha256:used" ;;
    esac
    [[ "$*" == *c3* ]] && { echo "No such container: c3" >&2; exit 1; }
    exit 0
    ;;
  image)
    case "$2" in
      ls) printf '%s\n' "${FAKE_IMAGES:-}" ;;
      inspect) echo "${FAKE_CREATED:-2020-01-01T00:00:00Z}" ;;
    esac
    ;;
  rmi) echo "removed $2" ;;
  builder) echo "Total: 0B" ;;
esac
EOF
cat > "$fakes/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
case "$1 ${2:-}" in
  "show docker")
    case "$*" in *ExecStart*) echo "${FAKE_EXECSTART:-/usr/bin/dockerd -H fd://}" ;; *) echo "@${FAKE_STARTED:-9999999999}" ;; esac
    ;;
  "reload docker")
    if [[ "${FAKE_RELOAD_BROKEN:-}" != 1 ]] && grep -q '"live-restore": true' "$HOSTR/etc/docker/daemon.json" 2>/dev/null; then
      echo true > "$HOSTR/live"
    fi
    ;;
  "restart docker")
    if [[ -n "${FAKE_RESTART_FAILS:-}" ]] && grep -q max-size "$HOSTR/etc/docker/daemon.json" 2>/dev/null; then
      exit 1
    fi
    ;;
esac
exit 0
EOF
cat > "$fakes/dockerd" <<'EOF'
#!/usr/bin/env bash
echo "dockerd $*" >> "$CALLS"
[[ "${FAKE_INVALID:-}" == 1 ]] && { echo "unknown setting" >&2; exit 1; }
exit 0
EOF
cat > "$fakes/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ -n "${FAKE_BUSY:-}" ]] && { echo "4242 $FAKE_BUSY"; exit 0; }
exit 1
EOF
printf '#!/usr/bin/env bash\necho "${FAKE_UID:-0}"\n' > "$fakes/id"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakes/sleep"
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$fakes/timeout"
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"
export QUARANTINE_HOST_ROOT="$HOSTR"

# fresh_host: an empty host with systemd and Docker without live-restore.
fresh_host() {
  rm -rf "$HOSTR"
  mkdir -p "$HOSTR/run/systemd/system"
  : > "$CALLS"
}

setup() { bash "$root/provisioners/host.sh" setup /opt/quarantine/quarantine.yaml 2>&1; }
daemon_json() { yq -p=json -o=json -I=0 . "$HOSTR/etc/docker/daemon.json"; }
merge() {
  printf '%s' "$1" > "$base/in.json"
  ( source "$root/provisioners/host.sh" && daemon_json_merge "$base/in.json" ) | yq -p=json -o=json -I=0 .
}
want='{"live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}'

# daemon_json_merge: adds live-restore and log limits, keeps what is there.
assert_eq "$want" "$(merge '')" "an empty file gets live-restore and log limits"
assert_eq '{"dns":["1.1.1.1"],"live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}' \
  "$(merge '{"dns":["1.1.1.1"]}')" "other settings are kept"
assert_eq '{"log-opts":{"max-size":"50m","max-file":"3"},"live-restore":true}' \
  "$(merge '{"log-opts":{"max-size":"50m"}}')" "a log size already set is kept"
assert_eq '{"log-driver":"local","live-restore":true}' "$(merge '{"log-driver":"local"}')" \
  "another log driver gets no json-file limits"
assert_eq '{"log-driver":"json-file","live-restore":true,"log-opts":{"max-size":"10m","max-file":"3"}}' \
  "$(merge '{"log-driver":"json-file","live-restore":false}')" "live-restore false is switched on"

# setup on a new server: checks the settings, live-restore by reload first,
# then a restart for the log limits; journal cap; prune timer.
fresh_host
out="$(setup)" || fail "setup on a new server fails: $out"
calls="$(cat "$CALLS")"
validate_line="$(grep -n '^dockerd --validate' "$CALLS" | cut -d: -f1)"
reload_line="$(grep -n 'systemctl reload docker' "$CALLS" | cut -d: -f1)"
restart_line="$(grep -n 'systemctl restart docker' "$CALLS" | cut -d: -f1)"
[[ -n "$validate_line" && -n "$reload_line" && -n "$restart_line" ]] \
  && (( validate_line < reload_line && reload_line < restart_line )) \
  || fail "settings are validated, then Docker reloads (live-restore), then restarts (log limits): $calls"
assert_eq "$want" "$(daemon_json)" "daemon.json has the new settings"
[[ ! -e "$HOSTR/etc/docker/daemon.json.before-quarantine" ]] || fail "no copy is kept when there was no daemon.json"
[[ ! -e "$HOSTR/etc/docker/daemon.json.quarantine-saved" ]] || fail "this run's copy is removed after success"
[[ ! -e "$HOSTR/etc/docker/daemon.json.check" ]] || fail "the file checked by dockerd is removed"
assert_contains "$out" "web" "setup lists the running containers without a log cap"
case "$out" in *"  db"*) fail "setup lists a container that has a log cap: $out" ;; esac
assert_contains "$(cat "$HOSTR/etc/systemd/journald.conf.d/quarantine.conf")" "SystemMaxUse=500M" "the journal is capped"
assert_contains "$calls" "systemctl restart systemd-journald" "journald reads its new cap"
assert_contains "$(cat "$HOSTR/etc/systemd/system/quarantine-prune.service")" \
  "ExecStart=/usr/local/bin/quarantine host prune" "the service runs host prune"
assert_contains "$(cat "$HOSTR/etc/systemd/system/quarantine-prune.service")" \
  "QUARANTINE_CONFIG_FILE=/opt/quarantine/quarantine.yaml" "the service names the config"
assert_contains "$(cat "$HOSTR/etc/systemd/system/quarantine-prune.timer")" "OnCalendar=" "the timer has a schedule"
assert_contains "$calls" "systemctl daemon-reload" "systemd reads the new units"
assert_contains "$calls" "systemctl enable --now quarantine-prune.timer" "the timer is switched on"

# setup again: nothing changed, so nothing restarts or is rewritten.
: > "$CALLS"
out="$(setup)" || fail "a second setup fails: $out"
calls="$(cat "$CALLS")"
assert_contains "$out" "already in place" "a second setup says the settings are in place"
case "$calls" in *"systemctl reload docker"*|*"systemctl restart docker"*) fail "a second setup touches Docker: $calls" ;; esac
case "$calls" in *"restart systemd-journald"*) fail "a second setup restarts journald: $calls" ;; esac
case "$calls" in *"daemon-reload"*) fail "a second setup reloads systemd for unchanged units: $calls" ;; esac

# daemon.json changed after Docker started: setup restarts Docker so the
# settings are really used, even though the file already holds them.
fresh_host
mkdir -p "$HOSTR/etc/docker"
printf '%s\n' "$want" > "$HOSTR/etc/docker/daemon.json"
echo true > "$HOSTR/live"
out="$(FAKE_STARTED=1 setup)" || fail "setup with an unread daemon.json fails: $out"
assert_contains "$(cat "$CALLS")" "systemctl restart docker" "a daemon.json Docker has not read yet makes setup restart Docker"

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
case "$(cat "$CALLS")" in *"systemctl restart"*|*"systemctl reload"*) fail "setup touches services after a broken daemon.json" ;; esac

# Docker started with a flag that daemon.json would repeat: setup stops.
fresh_host
FAKE_EXECSTART="/usr/bin/dockerd -H fd:// --log-opt max-size=5m" assert_fails "setup stops on a conflicting dockerd flag" setup
[[ ! -e "$HOSTR/etc/docker/daemon.json" ]] || fail "setup writes daemon.json despite a conflicting flag"

# dockerd rejects the new settings: setup stops before touching Docker.
fresh_host
FAKE_INVALID=1 assert_fails "setup stops when dockerd rejects the settings" setup
case "$(cat "$CALLS")" in *"systemctl reload docker"*|*"systemctl restart docker"*) fail "Docker is touched after dockerd rejected the settings" ;; esac

# A deploy or build is running: setup stops before touching Docker.
fresh_host
FAKE_BUSY="bash /usr/local/bin/quarantine app deploy web --ref abc" assert_fails "setup stops during a deploy" setup
case "$(cat "$CALLS")" in *"systemctl reload docker"*|*"systemctl restart docker"*) fail "Docker is touched during a deploy" ;; esac

# Docker does not switch live-restore on: setup stops, nothing restarts,
# and daemon.json is as before.
fresh_host
mkdir -p "$HOSTR/etc/docker"
printf '{"dns":["1.1.1.1"]}\n' > "$HOSTR/etc/docker/daemon.json"
FAKE_RELOAD_BROKEN=1 assert_fails "setup stops when live-restore stays off" setup
case "$(cat "$CALLS")" in *"systemctl restart docker"*) fail "Docker is restarted without live-restore" ;; esac
assert_eq '{"dns":["1.1.1.1"]}' "$(daemon_json)" "daemon.json is put back when live-restore stays off"

# Docker does not restart with the log limits: the old settings go back and
# Docker restarts with them.
fresh_host
mkdir -p "$HOSTR/etc/docker"
printf '{"dns":["1.1.1.1"]}\n' > "$HOSTR/etc/docker/daemon.json"
FAKE_RESTART_FAILS=1 assert_fails "setup fails when Docker does not restart" setup
assert_eq '{"dns":["1.1.1.1"]}' "$(daemon_json)" "the old daemon.json is put back after a failed restart"
assert_eq 2 "$(grep -c 'systemctl restart docker' "$CALLS")" "Docker restarts again with the old settings"
assert_contains "$(cat "$CALLS")" "systemctl reset-failed docker.service docker.socket" "systemd's start limit is cleared before the restart with the old settings"

# Not root, or no systemd: setup refuses.
fresh_host
FAKE_UID=1000 assert_fails "setup needs root" setup
rm -rf "$HOSTR/run"
assert_fails "setup needs systemd" setup

# prune: unused images built more than 3 days ago, except the backup images
# and images in use; build cache older than 3 days; never volumes.
source "$root/lib/versions.sh"
: > "$CALLS"
export FAKE_IMAGES="sha256:old ghcr.io/x/app:old
sha256:used ghcr.io/x/app:live
sha256:restic ${BACKUP_RESTIC_IMAGE}
sha256:py ${BACKUP_SQLITE_IMAGE}
sha256:dangling <none>:<none>
sha256:digest ghcr.io/x/pinned:<none>"
out="$(bash "$root/provisioners/host.sh" prune 2>&1)" || fail "prune fails (a vanished container must not stop it): $out"
calls="$(cat "$CALLS")"
assert_contains "$calls" "docker rmi ghcr.io/x/app:old" "prune removes an old unused image"
assert_contains "$calls" "docker rmi sha256:dangling" "prune removes an old untagged image by id"
assert_contains "$calls" "docker rmi sha256:digest" "prune removes an image known only by digest, by id"
case "$calls" in *"rmi ghcr.io/x/app:live"*) fail "prune removes an image in use" ;; esac
case "$calls" in *"rmi ${BACKUP_RESTIC_IMAGE}"*|*"rmi ${BACKUP_SQLITE_IMAGE}"*) fail "prune removes a backup image" ;; esac
assert_contains "$calls" "docker builder prune -af --filter until=72h" "prune removes build cache older than 3 days"
case "$calls" in *volume*) fail "prune touches volumes: $calls" ;; esac

# prune: a recent image stays.
: > "$CALLS"
FAKE_CREATED="$(yq -n 'now | format_datetime("2006-01-02T15:04:05Z07:00")')" \
  bash "$root/provisioners/host.sh" prune >/dev/null 2>&1 || fail "prune with recent images fails"
case "$(cat "$CALLS")" in *"docker rmi"*) fail "prune removes an image built less than 3 days ago" ;; esac

# prune during a deploy: skips, touches nothing, and fails so the skip
# shows in `systemctl --failed`.
: > "$CALLS"
if out="$(FAKE_BUSY="docker buildx build ." bash "$root/provisioners/host.sh" prune 2>&1)"; then
  fail "a skipped prune exits 0"
fi
assert_contains "$out" "skipped" "prune says it skipped while a build runs"
case "$(cat "$CALLS")" in *prune*|*rmi*) fail "prune removes things while a build runs" ;; esac

# The busy pattern against real command lines (pgrep -af shows "pid cmdline").
busy_pattern="$(source "$root/provisioners/host.sh" && printf '%s' "$BUSY_PATTERN")"
for line in \
  "/bin/bash /usr/local/bin/quarantine deploy --ref abc" \
  "/bin/bash /usr/local/bin/quarantine app deploy web --ref abc" \
  "/bin/bash /usr/local/bin/quarantine sandbox up web 12" \
  "/bin/bash /usr/local/bin/quarantine start" \
  "docker buildx build -t x ." \
  "docker build ." \
  "/usr/libexec/docker/cli-plugins/docker-compose compose build" \
  "/usr/libexec/docker/cli-plugins/docker-compose compose up -d --wait web" \
  "buildkitd --allow-insecure-entitlement=network.host"; do
  grep -qE "$busy_pattern" <<< "$line" || fail "busy misses: $line"
done
for line in \
  "./bin/Runner.Listener run --startuptype service" \
  "/usr/bin/dockerd -H fd:// --containerd=/run/containerd/containerd.sock" \
  "/bin/bash /usr/local/bin/quarantine host prune" \
  "/bin/bash /usr/local/bin/quarantine backup run" \
  "/usr/libexec/docker/cli-plugins/docker-compose compose logs -f"; do
  if grep -qE "$busy_pattern" <<< "$line"; then fail "busy wrongly matches: $line"; fi
done

# A file that cannot be written stops setup; it never reports success.
fresh_host
mkdir -p "$HOSTR/etc/systemd"
: > "$HOSTR/etc/systemd/journald.conf.d"   # a file where a folder must go
if out="$(setup)"; then fail "setup succeeds although the journald setting could not be written: $out"; fi
case "$out" in *"already in place"*) fail "a failed write is reported as already in place: $out" ;; esac
