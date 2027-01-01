# shellcheck shell=bash
# lib/panelbackup.sh — backups from the web panel: one storage, set up once.
# Needs lib/panel.sh, lib/job.sh and lib/sealed.sh sourced first. The work
# itself is `quarantine backup init` and `run` (provisioners/backup.sh).
#
#   backup_report          {state, last, public_key} for setup.get.
#     off      no storage
#     waiting  an SFTP storage that must let this server in first: public_key
#              is the line to add there
#     on       it has a storage; last is the time of the last good backup
#   _panel_backup_set <request>   the operation backup.set. {"sealed": ...}
#     holds the address, which can have a password in it; {} tries the one
#     from before again. The job opens it itself, so it is in no file.
#
# Once a backup was made, another storage can only be set on the server: who
# got into the panel could else quietly send them nowhere.

_backup_address() { yq '.backup.repository // ""' "$QUARANTINE_CONFIG_FILE"; }
_backup_last() { cat "${QUARANTINE_BACKUP_DIR:-/opt/quarantine/backups}/last-success" 2>/dev/null || true; }

backup_report() {
  local address last="" state=off key=""
  address="$(_backup_address)"
  if [[ -n "$address" ]]; then
    state=on last="$(_backup_last)"
    if [[ "$address" == sftp:* && -z "$last" ]]; then
      state=waiting
      key="$(cat "${QUARANTINE_KEYS_DIR}/backup-ssh/id_ed25519.pub" 2>/dev/null)" || key=""
    fi
  fi
  STATE="$state" LAST="$last" KEY="$key" yq -n -o json -I0 '{"state": strenv(STATE), "last": strenv(LAST), "public_key": strenv(KEY)}'
}

# _backup_open <sealed> — the address in it. Never a folder on this server,
# and no host or user that ssh could take for an option.
_backup_open() {
  local value
  value="$(sealed_open backup BACKUP_REPOSITORY "$1" | yq -p json '.')" || return 1
  [[ "$value" =~ ^rest:https?://([A-Za-z0-9._~%-]+(:[A-Za-z0-9._~%-]*)?@)?[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?(/[A-Za-z0-9._~%/-]*)?$ \
    || "$value" =~ ^sftp:([A-Za-z0-9_][A-Za-z0-9._-]*@)?[A-Za-z0-9][A-Za-z0-9.-]*:/?[A-Za-z0-9._][A-Za-z0-9._/-]*$ ]] || return 1
  printf '%s\n' "$value"
}

_panel_backup_set() {
  local sealed
  sealed="$(yq -p json '.args.sealed // ""' <<<"$1")"
  if [[ -n "$(_backup_last)" && -n "$(_backup_address)" ]]; then
    _panel_api_error already_on "backups are on; another storage is set on the server"
  elif [[ -z "$sealed" && -z "$(_backup_address)" ]]; then
    _panel_api_error no_storage "there is no storage to try again"
  elif [[ -n "$sealed" ]] && ! (_backup_open "$sealed") >/dev/null; then
    _panel_api_error bad_address "that is not the address of a backup storage"
  else
    _panel_job backup.set "$sealed"
  fi
}

_job_backup_set() {
  local sealed address status=0
  sealed="$(cat)"
  if [[ -n "$sealed" ]]; then address="$(_backup_open "$sealed")"; else address="$(_backup_address)"; fi
  [[ -n "$address" ]] || die "the address of the storage can't be read"
  job_step storage
  "$BASH" "${QUARANTINE_HOME}/bin/quarantine" backup init --stdin <<<"$address" || status=$?
  # 5: the storage doesn't know this server's key yet. backup_report says so.
  (( status != 5 )) || return 0
  (( status == 0 )) || return 1
  job_step backup
  "$BASH" "${QUARANTINE_HOME}/bin/quarantine" backup run
}
