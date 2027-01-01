# shellcheck shell=bash
# lib/job.sh — work for the web panel that takes longer than one of its
# requests may (90 seconds). It runs as a unit of its own, one at a time, and
# the panel reads its state with setup.get. Needs lib/panel.sh sourced first.
#
#   job_start <name> [data]  starts _job_<name> (dots and hyphens become _).
#                            Fails when another job is running; the same one
#                            again is fine, and not started twice.
#   job_run <name>           what the unit runs (`quarantine panel job`).
#                            The data comes in on the job's stdin.
#   job_step <step>          called by a job: what it does now.
#   job_report               {name, state, step, error} or null. state is
#                            running, done or failed.
#
# State: job.json, and job.data until the job has read it, in $PANEL_DIR.

JOB_UNIT=quarantine-job

_job_write() {
  _panel_write job.json "$(NAME="$1" STATE="$2" STEP="$3" ERROR="$4" AT="$(date +%s)" yq -n -o json -I0 \
    '{"name": strenv(NAME), "state": strenv(STATE), "step": strenv(STEP), "error": strenv(ERROR), "at": env(AT)}')"
}
_job_get() { yq -p json ".$1 // \"\"" "${PANEL_DIR}/job.json" 2>/dev/null; }

# A job that was killed can't say so itself. The unit needs a moment to start.
_job_alive() {
  [[ -f "${PANEL_DIR}/job.json" && "$(_job_get state)" == running ]] || return 1
  (( $(date +%s) - $(_job_get at) < 10 )) || systemctl is-active --quiet "${JOB_UNIT}.service"
}

job_report() {
  [[ -f "${PANEL_DIR}/job.json" ]] || { echo null; return; }
  if [[ "$(_job_get state)" == running ]] && ! _job_alive; then
    yq -p json -o json -I0 'del(.at) | .state = "failed" | .error = "it was stopped before it was done; try again"' "${PANEL_DIR}/job.json"
  else
    yq -p json -o json -I0 'del(.at)' "${PANEL_DIR}/job.json"
  fi
}

job_start() {
  if _job_alive; then
    [[ "$(_job_get name)" == "$1" ]]
    return
  fi
  ( umask 077; printf '%s' "${2:-}" > "${PANEL_DIR}/job.data" ) || die "could not write to ${PANEL_DIR}"
  _job_write "$1" running "" ""
  if ! systemd-run --quiet --collect --unit="$JOB_UNIT" --property=User=root --setenv="QUARANTINE_CONFIG_FILE=${QUARANTINE_CONFIG_FILE}" \
      "${QUARANTINE_HOME}/bin/quarantine" panel job "$1" >&2; then
    _job_write "$1" failed "" "it could not be started; the server's journal says why"
  fi
}

job_step() { _job_write "$JOB_NAME" running "$1" ""; }

job_run() {
  local err error
  JOB_NAME="$1"
  [[ "$(type -t "_job_${1//[.-]/_}")" == function ]] || die "there is no job '$1'"
  err="$(mktemp)" || die "could not make a temporary file"
  _job_write "$1" running "" ""
  if ( "_job_${1//[.-]/_}" < "${PANEL_DIR}/job.data" ) 2> "$err"; then
    _job_write "$1" "done" "" ""
  else
    # The last thing that `die` said, without its colors.
    error="$(sed -n $'s/\033\\[[0-9;]*m//g; s/^\\[quarantine\\] ERROR: //p' "$err" | tail -n 1 | tr -d '[:cntrl:]')"
    _job_write "$1" failed "$(_job_get step)" "$(cut -c1-500 <<< "${error:-"it did not work; the server's journal says why"}")"
  fi
  rm -f "${PANEL_DIR}/job.data"
  cat "$err" >&2
  rm -f "$err"
}
