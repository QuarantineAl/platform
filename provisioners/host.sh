#!/usr/bin/env bash
# provisioners/host.sh — keep a server's disk from filling up.
#
# Run it through `quarantine host ...` (bin/quarantine).
#
# setup (once per server, safe to run again):
#   - Docker keeps at most 3 log files of 10 MB per container. Without this
#     a chatty container's log grows until the disk is full. A container gets
#     the cap when it is next created; setup lists the ones still without it.
#   - Docker's live-restore is switched on first, so restarting Docker to
#     read the new log settings leaves every container running.
#   - The system journal is capped at 500 MB.
#   - A nightly timer runs `quarantine host prune`.
#
# prune (nightly, or by hand):
#   Removes images no container uses that were built more than 3 days ago,
#   and build cache older than 3 days. Keeps the images backups run.
#   Volumes are never touched. A rollback to an older image pulls it again.
#
# Both skip their Docker work while a deploy or an image build is running.
#
# Usage:
#   host.sh setup <config_file>
#   host.sh prune

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
CORE_ROOT="$(cd -P "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
# shellcheck source=../lib/common.sh
source "${CORE_ROOT}/lib/common.sh"
# shellcheck source=../lib/versions.sh
source "${CORE_ROOT}/lib/versions.sh"

require_bash4

# Tests point this at a scratch folder; on a server it is /.
HOST_ROOT="${QUARANTINE_HOST_ROOT:-}"

LOG_MAX_SIZE="10m"
LOG_MAX_FILE="3"
JOURNAL_MAX="500M"
PRUNE_AFTER_HOURS=72
KEEP_IMAGES=("$BACKUP_RESTIC_IMAGE" "$BACKUP_SQLITE_IMAGE")

# What counts as busy: a quarantine command that recreates containers, or an
# image build. Runner jobs run in containers, but their processes show here.
BUSY_PATTERN='quarantine (deploy|upgrade|start|app deploy|sandbox)|docker[- ](buildx|build)|compose (build|up|pull)|buildkitd'

# _json_current <file>: the file's content, or {} when it is missing or empty.
_json_current() {
  if [[ -s "$1" ]]; then cat "$1"; else printf '{}\n'; fi
}

# daemon_json_merge <file>: prints the file's Docker settings with our
# additions. Settings already there are kept. Log limits are added only for
# the json-file driver (Docker's default): other drivers have their own.
daemon_json_merge() {
  _json_current "$1" | yq -p=json -o=json -I=2 "
    .\"live-restore\" = true
    | with(select((.\"log-driver\" // \"json-file\") == \"json-file\");
        .\"log-opts\".\"max-size\" = (.\"log-opts\".\"max-size\" // \"${LOG_MAX_SIZE}\")
        | .\"log-opts\".\"max-file\" = (.\"log-opts\".\"max-file\" // \"${LOG_MAX_FILE}\"))
  "
}

# daemon_json_live_restore_only <file>: the file's settings plus only
# live-restore. Written first, so Docker can switch it on without a restart.
daemon_json_live_restore_only() {
  _json_current "$1" | yq -p=json -o=json -I=2 '."live-restore" = true'
}

# _same_json <a> <b>: true when both strings hold the same JSON.
_same_json() {
  [[ "$(printf '%s\n' "$1" | yq -p=json -o=json -I=0 'sort_keys(..)')" \
    == "$(printf '%s\n' "$2" | yq -p=json -o=json -I=0 'sort_keys(..)')" ]]
}

# _write_file <path> <mode>: stdin to path, through a temp file next to it.
# Prints nothing; returns 0 when the content changed, 1 when it was the same.
# Stops the script on a write error (a full disk), so a half-written file
# never replaces a good one. Callers test the return value, which switches
# off set -e in here, hence the explicit checks.
_write_file() {
  local path="$1" mode="$2" tmp
  mkdir -p "$(dirname "$path")" || die "could not create $(dirname "$path")"
  tmp="$(mktemp "${path}.XXXXXX")" || die "could not create a temp file next to ${path}"
  if ! cat > "$tmp" || ! chmod "$mode" "$tmp"; then
    rm -f "$tmp"
    die "could not write ${path} (is the disk full?)"
  fi
  if [[ -f "$path" ]] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
    return 1
  fi
  mv "$tmp" "$path" || { rm -f "$tmp"; die "could not replace ${path}"; }
}

# busy: prints what is running, and succeeds, when a deploy or a build is.
busy() {
  pgrep -af "$BUSY_PATTERN" | grep -v "^$$ " || return 1
}

# _wait_for <seconds> <command...>: retries the command once a second.
_wait_for() {
  local tries="$1" i
  shift
  for (( i = 0; i < tries; i++ )); do
    "$@" && return 0
    sleep 1
  done
  return 1
}

# timeout: a stuck Docker can make `docker info` hang forever.
_docker_up() { timeout 5 docker info >/dev/null 2>&1; }
_live_restore_on() { [[ "$(timeout 5 docker info -f '{{.LiveRestoreEnabled}}' 2>/dev/null)" == "true" ]]; }

# _docker_read_file <file>: true when Docker started after the file last
# changed, so the running Docker uses what is in it. Unknown counts as yes.
_docker_read_file() {
  local file="$1" started changed
  [[ -f "$file" ]] || return 0
  started="$(systemctl show docker -p ActiveEnterTimestamp --value --timestamp=unix 2>/dev/null || true)"
  started="${started#@}"
  [[ "$started" =~ ^[0-9]+$ ]] || return 0
  changed="$(date -r "$file" +%s)"
  (( started >= changed ))
}

# _check_docker_flags: settings given on dockerd's command line cannot also
# be in daemon.json; Docker would refuse to start.
_check_docker_flags() {
  local cmdline flag
  cmdline="$(systemctl show docker -p ExecStart --value 2>/dev/null || true)"
  for flag in --live-restore --log-driver --log-opt; do
    [[ "$cmdline" == *"$flag"* ]] \
      && die "Docker is started with ${flag} (systemctl cat docker). Move it into /etc/docker/daemon.json, then run 'quarantine host setup' again"
  done
  return 0
}

# _restore_daemon_json <file> <saved>: put back what the file held before
# this run (<saved> is empty when there was no file), and restart Docker.
_restore_daemon_json() {
  local file="$1" saved="$2"
  if [[ -n "$saved" ]]; then mv "$saved" "$file"; else rm -f "$file"; fi
  # systemd refuses a unit that failed to start too often in a row; clear
  # that count, or this restart could be refused.
  systemctl reset-failed docker.service docker.socket || true
  systemctl restart docker || true
  _wait_for 60 _docker_up \
    || die "Docker does not start even with its old settings; check 'journalctl -u docker' now"
}

# unlimited_containers: running containers whose log has no size cap. A
# container that goes away meanwhile (a CI job's `docker run --rm`) is skipped.
unlimited_containers() {
  local id
  docker ps -q | while read -r id; do
    docker inspect -f '{{.Name}} {{.HostConfig.LogConfig.Type}} {{index .HostConfig.LogConfig.Config "max-size"}}' "$id" 2>/dev/null || true
  done | awk '$2 == "json-file" && $3 == "" { sub("^/", "", $1); print $1 }'
}

setup_docker() {
  local file="${HOST_ROOT}/etc/docker/daemon.json" desired saved="" before after
  _json_current "$file" | yq -p=json -o=json . >/dev/null 2>&1 \
    || die "${file} is not valid JSON; fix it, then run 'quarantine host setup' again"
  _check_docker_flags

  desired="$(daemon_json_merge "$file")"
  if [[ -z "$(printf '%s\n' "$desired" | yq -p=json '."log-opts"."max-size" // ""')" ]]; then
    warn "Docker uses the '$(_json_current "$file" | yq -p=json '."log-driver"')' log driver; container log limits left as they are"
  fi
  if _same_json "$(_json_current "$file")" "$desired" && _live_restore_on && _docker_read_file "$file"; then
    log "Docker settings already in place"
    return 0
  fi

  mkdir -p "$(dirname "$file")"
  if command -v dockerd >/dev/null 2>&1; then
    printf '%s\n' "$desired" > "${file}.check"
    local out
    out="$(dockerd --validate --config-file "${file}.check" 2>&1)" \
      || { rm -f "${file}.check"; die "Docker would not accept the new settings: ${out}"; }
    rm -f "${file}.check"
  fi

  local found
  if found="$(busy)"; then
    die "a deploy or an image build is running, and setup restarts Docker. Run it again when this is done:"$'\n'"${found}"
  fi

  # Keep this run's starting point, to put back if Docker does not restart,
  # and the very first original, to undo the change by hand.
  if [[ -f "$file" ]]; then
    saved="${file}.quarantine-saved"
    cp -p "$file" "$saved"
    [[ -e "${file}.before-quarantine" ]] || cp -p "$file" "${file}.before-quarantine"
  fi

  # 1. live-restore, which Docker reads on reload: nothing restarts.
  if ! _live_restore_on; then
    local live_only
    live_only="$(daemon_json_live_restore_only "$file")"
    _write_file "$file" 644 <<< "$live_only" || true
    systemctl reload docker
    if ! _wait_for 10 _live_restore_on; then
      if [[ -n "$saved" ]]; then mv "$saved" "$file"; else rm -f "$file"; fi
      systemctl reload docker || true
      die "Docker did not switch on live-restore, so nothing was restarted and daemon.json is as before. Check 'journalctl -u docker'"
    fi
    log "Docker live-restore is on"
  fi

  # 2. Log limits, which Docker reads only on restart. With live-restore on,
  #    the containers keep running while Docker restarts.
  before="$(docker ps -q | wc -l | tr -d ' ')"
  _write_file "$file" 644 <<< "$desired" || true
  if ! systemctl restart docker || ! _wait_for 60 _docker_up; then
    warn "Docker did not restart with the new settings; putting the old ones back"
    _restore_daemon_json "$file" "$saved"
    die "Docker is running with its old settings again. Check 'journalctl -u docker' for why the new ones failed"
  fi
  [[ -n "$saved" ]] && rm -f "$saved"
  after="$(docker ps -q | wc -l | tr -d ' ')"
  [[ "$after" == "$before" ]] \
    || warn "${before} containers were running before Docker restarted and ${after} are now; check 'docker ps -a'"
  log "Docker log limits set (${LOG_MAX_FILE} files of ${LOG_MAX_SIZE} per container)"
}

report_unlimited() {
  local names
  names="$(unlimited_containers)"
  [[ -z "$names" ]] && { log "every running container has a log size cap"; return 0; }
  warn "these containers keep an uncapped log until they are next created (a deploy that changes them, or 'docker compose up -d --force-recreate <service>' at a quiet time):"
  sed 's/^/  /' <<< "$names" >&2
}

setup_journal() {
  local file="${HOST_ROOT}/etc/systemd/journald.conf.d/quarantine.conf"
  # Not through a pipe: _write_file must be able to stop the whole script.
  if _write_file "$file" 644 < <(printf '# Written by quarantine host setup.\n[Journal]\nSystemMaxUse=%s\n' "$JOURNAL_MAX"); then
    systemctl restart systemd-journald
    log "system journal capped at ${JOURNAL_MAX}"
  else
    log "journal size limit already in place"
  fi
}

setup_prune_timer() {
  local config_file="$1" units="${HOST_ROOT}/etc/systemd/system" changed=0
  _write_file "${units}/quarantine-prune.service" 644 <<EOF && changed=1
[Unit]
Description=Remove old Docker images and build cache
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
Environment=QUARANTINE_CONFIG_FILE=${config_file}
ExecStart=/usr/local/bin/quarantine host prune
EOF
  _write_file "${units}/quarantine-prune.timer" 644 <<'EOF' && changed=1
[Unit]
Description=Nightly cleanup of old Docker images and build cache

[Timer]
OnCalendar=*-*-* 04:00:00
RandomizedDelaySec=15min
Persistent=true

[Install]
WantedBy=timers.target
EOF
  if (( changed )); then
    systemctl daemon-reload
  fi
  systemctl enable --now quarantine-prune.timer >/dev/null
  log "nightly cleanup scheduled (systemctl list-timers quarantine-prune.timer)"
}

do_setup() {
  local config_file="$1"
  [[ "$(id -u)" == "0" ]] || die "run 'quarantine host setup' as root"
  [[ -d "${HOST_ROOT}/run/systemd/system" ]] || die "'quarantine host setup' needs systemd"
  setup_docker
  report_unlimited
  setup_journal
  setup_prune_timer "$config_file"
}

# prune_images: unused images built more than PRUNE_AFTER_HOURS ago, except
# KEEP_IMAGES. `docker rmi` without -f refuses an image a container uses.
prune_images() {
  local used now id ref created removed=0 keep
  # A container removed meanwhile is skipped; rmi still refuses images in use.
  used="$(docker ps -aq | xargs -r docker inspect -f '{{.Image}}' 2>/dev/null | sort -u || true)"
  now="$(date +%s)"
  while read -r id ref; do
    [[ -z "$id" ]] && continue
    grep -qxF "$id" <<< "$used" && continue
    for keep in "${KEEP_IMAGES[@]}"; do
      [[ "$ref" == "$keep" ]] && continue 2
    done
    # Built on this server for point-in-time recovery (backup.sh): a
    # restore must not depend on building it again.
    [[ "$ref" == quarantine-pgbackrest:* ]] && continue
    created="$(docker image inspect -f '{{.Created}}' "$id" 2>/dev/null)" || continue
    created="$(yq -n "\"${created}\" | to_unix" 2>/dev/null)" || continue
    created="${created%%.*}"
    (( now - created > PRUNE_AFTER_HOURS * 3600 )) || continue
    # Untagged images (<none>, or a repository known only by digest) go by id.
    [[ "$ref" == *":<none>" ]] && ref="$id"
    docker rmi "$ref" >/dev/null 2>&1 && removed=$(( removed + 1 ))
  done < <(docker image ls --no-trunc --format '{{.ID}} {{.Repository}}:{{.Tag}}')
  log "removed ${removed} unused image(s) built more than ${PRUNE_AFTER_HOURS} hours ago"
}

do_prune() {
  local found
  # Fails when it skips, so a night after night skip shows up in
  # `systemctl --failed` instead of going unnoticed.
  if found="$(busy)"; then
    die "a deploy or an image build is running; skipped the cleanup:"$'\n'"${found}"
  fi
  prune_images
  log "removing build cache older than ${PRUNE_AFTER_HOURS} hours"
  docker builder prune -af --filter "until=${PRUNE_AFTER_HOURS}h" | tail -1
}

main() {
  local action="${1:-}"
  [[ $# -gt 0 ]] && shift
  case "$action" in
    setup) do_setup "$@" ;;
    prune) do_prune ;;
    *) die "usage: host.sh setup <config_file> | host.sh prune" ;;
  esac
}

# Sourced by the tests: only define the functions.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
