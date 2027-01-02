# shellcheck shell=bash
# lib/restart.sh — restarts an app's containers as they are: the same version
# and settings, and nothing in git changes. For `quarantine app restart` and
# the panel's app.restart. Needs lib/status.sh, and load_config first.
#
#   app_restart <app>   prints {} when it is done. When it must not, prints
#                       {"code":"<why>"} and returns 3: locked (part of the
#                       platform), changed (the app is off), busy (a deploy
#                       runs) or no_containers. Returns 1 when it broke off.

app_restart() {
  local status app svc id app_lock lock="${QUARANTINE_REPO}/.quarantine-locks/${QUARANTINE_ENV}.lock"
  local -a ids=()
  status="$(status_json)" || return 1
  app="$(NAME="$1" yq -p json -o json -I0 '.components[] | select(.name == strenv(NAME) and .lock != "platform")' <<<"$status")"
  if [[ -z "$app" || "$(NAME="$1" yq '[.components[] | select(.name == strenv(NAME))] | length' "${QUARANTINE_CORE}/components.yaml")" != 0 ]]; then
    echo '{"code":"locked"}'; return 3
  fi
  [[ "$(yq -p json '.wanted' <<<"$app")" == true ]] || { echo '{"code":"changed"}'; return 3; }
  # Only looked at, not held: a deploy doesn't wait for this lock, it fails.
  [[ ! -f "$lock" ]] || flock -n "$lock" true || { echo '{"code":"busy"}'; return 3; }
  # Not a one-time job that ended well: it would run again.
  while read -r svc; do
    [[ -n "$svc" ]] || continue
    while read -r id; do [[ -z "$id" ]] || ids+=("$id"); done < <(docker ps -aq --filter "label=com.docker.compose.project=quarantine-${QUARANTINE_ENV}" \
      --filter "label=com.docker.compose.oneoff=False" --filter "label=com.docker.compose.service=${svc}")
  done < <(yq -p json '[.containers[] | select((.state == "exited" and .exit_code == 0 and (.restart == "no" or .restart == "" or .restart == "on-failure")) | not) | .service] | unique | .[]' <<<"$app")
  (( ${#ids[@]} > 0 )) || { echo '{"code":"no_containers"}'; return 3; }
  # Its own deploy holds this one while it starts the containers.
  mkdir -p "${lock%/*}"
  exec {app_lock}>"$(app_lock_file "$QUARANTINE_REPO" "$QUARANTINE_ENV" "$1")" || return 1
  flock -n "$app_lock" || { echo '{"code":"busy"}'; return 3; }
  log "restarting $1"
  docker restart "${ids[@]}" >/dev/null || return 1
  echo '{}'
}
