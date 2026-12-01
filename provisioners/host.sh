#!/usr/bin/env bash
# provisioners/host.sh — keep a server's disk from filling up.
#
# Run it through `quarantine host ...` (bin/quarantine).
#
# setup (once per server, safe to run again):
#   - Docker keeps at most 3 log files of 10 MB per container. Without this
#     a chatty container's log grows until the disk is full. It applies to
#     each container the next time it is created (every deploy does that).
#   - Docker's live-restore is switched on first, so restarting Docker to
#     read the new log settings leaves every container running.
#   - The system journal is capped at 500 MB.
#   - A nightly timer runs `quarantine host prune`.
#
# prune (nightly, or by hand):
#   Removes images no container uses and build cache, both only when older
#   than 3 days. Volumes are never touched. A rollback to an older image
#   pulls it again from the registry.
#
# Usage:
#   host.sh setup <org_root> <env> <config_file>
#   host.sh prune

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
CORE_ROOT="$(cd -P "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
# shellcheck source=../lib/common.sh
source "${CORE_ROOT}/lib/common.sh"

require_bash4

# Tests point this at a scratch folder; on a server it is /.
HOST_ROOT="${QUARANTINE_HOST_ROOT:-}"

LOG_MAX_SIZE="10m"
LOG_MAX_FILE="3"
JOURNAL_MAX="500M"
PRUNE_AFTER="72h"

# daemon_json_merge <file>: prints the file's Docker settings with our
# additions. A missing or empty file counts as {}. Settings already there are
# kept. Log limits are added only for the json-file driver (Docker's default):
# other drivers have their own limits, or none we can set the same way.
daemon_json_merge() {
  local file="$1" current="{}"
  if [[ -s "$file" ]]; then
    current="$(cat "$file")"
  fi
  printf '%s\n' "$current" | yq -p=json -o=json -I=2 "
    .\"live-restore\" = true
    | with(select((.\"log-driver\" // \"json-file\") == \"json-file\");
        .\"log-opts\".\"max-size\" = (.\"log-opts\".\"max-size\" // \"${LOG_MAX_SIZE}\")
        | .\"log-opts\".\"max-file\" = (.\"log-opts\".\"max-file\" // \"${LOG_MAX_FILE}\"))
  "
}

# daemon_json_live_restore_only <file>: the file's settings plus only
# live-restore. Written first, so Docker can switch it on without a restart.
daemon_json_live_restore_only() {
  local file="$1" current="{}"
  if [[ -s "$file" ]]; then
    current="$(cat "$file")"
  fi
  printf '%s\n' "$current" | yq -p=json -o=json -I=2 '."live-restore" = true'
}

# _same_json <a> <b>: true when both strings hold the same JSON.
_same_json() {
  [[ "$(printf '%s\n' "$1" | yq -p=json -o=json -I=0 'sort_keys(..)')" \
    == "$(printf '%s\n' "$2" | yq -p=json -o=json -I=0 'sort_keys(..)')" ]]
}

# _write_file <path> <mode>: stdin to path, through a temp file next to it.
_write_file() {
  local path="$1" mode="$2" tmp
  mkdir -p "$(dirname "$path")"
  tmp="$(mktemp "${path}.XXXXXX")"
  cat > "$tmp"
  chmod "$mode" "$tmp"
  mv "$tmp" "$path"
}

# _wait_for_docker: up to a minute for the Docker daemon to answer.
_wait_for_docker() {
  local i
  for (( i = 0; i < 60; i++ )); do
    docker info >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

_live_restore_on() {
  [[ "$(docker info -f '{{.LiveRestoreEnabled}}' 2>/dev/null)" == "true" ]]
}

setup_docker() {
  local file="${HOST_ROOT}/etc/docker/daemon.json" current="{}" desired
  [[ -s "$file" ]] && current="$(cat "$file")"
  printf '%s\n' "$current" | yq -p=json -o=json . >/dev/null 2>&1 \
    || die "${file} is not valid JSON; fix it, then run 'quarantine host setup' again"

  desired="$(daemon_json_merge "$file")"
  if [[ "$(printf '%s\n' "$desired" | yq -p=json '."log-opts"."max-size" // ""')" == "" ]]; then
    warn "Docker uses the '$(printf '%s\n' "$current" | yq -p=json '."log-driver"')' log driver; container log limits left as they are"
  fi
  if _same_json "$current" "$desired" && _live_restore_on; then
    log "Docker settings already in place"
    return 0
  fi

  # Keep the first original, so the change can be undone by hand.
  if [[ -f "$file" && ! -e "${file}.before-quarantine" ]]; then
    cp -p "$file" "${file}.before-quarantine"
  fi

  # 1. live-restore, which Docker reads on reload: nothing restarts.
  if ! _live_restore_on; then
    daemon_json_live_restore_only "$file" | _write_file "$file" 644
    systemctl reload docker
    _wait_for_docker || die "Docker did not answer after reloading its settings"
    _live_restore_on \
      || die "Docker did not switch on live-restore; nothing was restarted. Check 'journalctl -u docker'"
    log "Docker live-restore is on"
  fi

  # 2. Log limits, which Docker reads only on restart. With live-restore on,
  #    the containers keep running while Docker restarts.
  if ! _same_json "$(cat "$file")" "$desired"; then
    local before after
    before="$(docker ps -q | wc -l | tr -d ' ')"
    printf '%s\n' "$desired" | _write_file "$file" 644
    systemctl restart docker
    _wait_for_docker || die "Docker did not come back after a restart; check 'journalctl -u docker'"
    after="$(docker ps -q | wc -l | tr -d ' ')"
    [[ "$after" == "$before" ]] \
      || warn "${before} containers were running before Docker restarted and ${after} are now; check 'docker ps -a'"
    log "Docker log limits set (${LOG_MAX_FILE} files of ${LOG_MAX_SIZE} per container, from each container's next deploy)"
  fi
}

setup_journal() {
  local file="${HOST_ROOT}/etc/systemd/journald.conf.d/quarantine.conf" want
  want="$(printf '# Written by quarantine host setup.\n[Journal]\nSystemMaxUse=%s\n' "$JOURNAL_MAX")"
  if [[ -f "$file" && "$(cat "$file")" == "$want" ]]; then
    log "journal size limit already in place"
    return 0
  fi
  printf '%s\n' "$want" | _write_file "$file" 644
  systemctl restart systemd-journald
  log "system journal capped at ${JOURNAL_MAX}"
}

setup_prune_timer() {
  local config_file="$1" units="${HOST_ROOT}/etc/systemd/system"
  _write_file "${units}/quarantine-prune.service" 644 <<EOF
[Unit]
Description=Remove old Docker images and build cache
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
Environment=QUARANTINE_CONFIG_FILE=${config_file}
ExecStart=/usr/local/bin/quarantine host prune
EOF
  _write_file "${units}/quarantine-prune.timer" 644 <<'EOF'
[Unit]
Description=Nightly cleanup of old Docker images and build cache

[Timer]
OnCalendar=*-*-* 04:00:00
RandomizedDelaySec=15min
Persistent=true

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now quarantine-prune.timer >/dev/null
  log "nightly cleanup scheduled (systemctl list-timers quarantine-prune.timer)"
}

do_setup() {
  local org_root="$1" env="$2" config_file="$3"
  [[ "$(id -u)" == "0" ]] || die "run 'quarantine host setup' as root"
  [[ -d "${HOST_ROOT}/run/systemd/system" ]] || die "'quarantine host setup' needs systemd"
  # A deploy also talks to Docker; do not restart Docker under one.
  acquire_lock "$org_root" "$env"
  setup_docker
  setup_journal
  setup_prune_timer "$config_file"
}

do_prune() {
  log "removing unused images older than ${PRUNE_AFTER}"
  docker image prune -af --filter "until=${PRUNE_AFTER}" | tail -1
  log "removing build cache older than ${PRUNE_AFTER}"
  docker builder prune -af --filter "until=${PRUNE_AFTER}" | tail -1
}

main() {
  local action="${1:-}"
  [[ $# -gt 0 ]] && shift
  case "$action" in
    setup) do_setup "$@" ;;
    prune) do_prune ;;
    *) die "usage: host.sh setup <org_root> <env> <config_file> | host.sh prune" ;;
  esac
}

# Sourced by the tests: only define the functions.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
