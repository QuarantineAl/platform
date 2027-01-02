# shellcheck shell=bash
# lib/status.sh — `quarantine status --json`: every component of this
# server, what the manifest wants and what Docker has. The web panel reads
# it every 10 seconds, so it makes few calls and never runs `docker compose`.
# Needs lib/common.sh, lib/catalog.sh and lib/vpn.sh (VPN_IF) and
# lib/panel.sh (panel_level), and load_config first.
#
#   status_json    prints the report as one line of JSON. Dies, with nothing
#                  on stdout, when any part of it cannot be read.
#
# Containers' environment variables hold secrets, so Docker is only asked
# for the fields below, never for a whole container.

_STATUS_INSPECT='{"service":{{json (index .Config.Labels "com.docker.compose.service")}},"oneoff":{{json (index .Config.Labels "com.docker.compose.oneoff")}},"state":{{json .State.Status}},"health":{{if .State.Health}}{{json .State.Health.Status}}{{else}}""{{end}},"exit_code":{{.State.ExitCode}},"restart":{{json .HostConfig.RestartPolicy.Name}},"started_at":{{json .State.StartedAt}},"finished_at":{{json .State.FinishedAt}}}'

# _status_containers — one JSON object per line for each container of this
# environment, stopped ones included. A container can be removed between the
# two calls (every deploy does that), so a failed inspect is tried again.
_status_containers() {
  local ids out try
  for try in 1 2 3; do
    ids="$(docker ps -aq --filter "label=com.docker.compose.project=quarantine-${QUARANTINE_ENV}")" \
      || die "could not ask Docker for the containers"
    [[ -n "$ids" ]] || return 0
    # shellcheck disable=SC2086 # one id per word
    if out="$(docker inspect --type container --format "$_STATUS_INSPECT" $ids 2>/dev/null)"; then
      printf '%s\n' "$out"
      return 0
    fi
    (( try < 3 )) && sleep 0.3
  done
  die "could not read the containers from Docker"
}

# _status_components <manifest> — the platform's own components, then the
# catalog's apps, as one JSON list. `files` are its compose files (`on` is
# false for one that `disable:` leaves out), `overrides` the names its
# override files may have. `lock` is why a panel may not change it: always
# (the platform needs it), platform (part of it), own (the organization's own
# app; its own deploys add it), bucket (an app keeps files in it, so it can't
# be turned off), or nothing. status_json adds install: the VPN, on a server
# where it was never installed. `stopped`: turned off, and its entry stays in
# the manifest (`stopped: true`); `wanted` is false then.
_status_components() {
  local manifest="$1" org_apps='[]' disabled='[]' org_catalog settings catalog defaults
  org_catalog="$(catalog_org_path "$QUARANTINE_REPO")"
  settings="${QUARANTINE_REPO}/quarantine.yaml"
  catalog="$(catalog_file "$QUARANTINE_CORE" "$QUARANTINE_REPO")" || return 1
  if [[ -f "$org_catalog" ]]; then
    org_apps="$(yq -o json -I0 '[(.apps // [])[].name]' "$org_catalog")" || return 1
  fi
  if [[ -f "$settings" ]]; then
    disabled="$(yq -o json -I0 '.disable // []' "$settings")" || return 1
  fi
  # The version each app runs when the manifest names none: X in
  # "image: name:${N8N_VERSION:-X}". As {"N8N_VERSION": "X"}.
  defaults="{$(grep -hoE 'image:.*\$\{[A-Z0-9_]+_VERSION:-[^}"]+\}' "${QUARANTINE_CORE}"/apps/third-party/*/compose.yaml 2>/dev/null \
    | sed -E 's/.*\$\{([A-Z0-9_]+):-([^}]+)\}/"\1":"\2"/' | sort -u | paste -sd, -)}"
  DEFAULTS="$defaults" MANIFEST="$manifest" CATALOG="$catalog" ORG_APPS="$org_apps" DISABLED="$disabled" \
  CORE="$QUARANTINE_CORE" ORG="$QUARANTINE_REPO" yq -o json -I0 '
    (load(strenv(MANIFEST)) // {}) as $m
    | (strenv(ORG_APPS) | @jsond) as $org
    | (strenv(DISABLED) | @jsond) as $off
    | (strenv(DEFAULTS) | @jsond) as $defaults
    | [($m.apps // [])[] | .name] as $names
    | ([(load(strenv(CATALOG)).apps // [])[] | select(.needs_bucket == true) | .name as $n | $names[] | select(. == $n)] | length > 0) as $bucket_used
    | [.components[] | . as $c
      | [.compose_paths[] | . as $path | (split("/") | .[-2]) as $folder
          | {"path": strenv(CORE) + "/" + $path, "folder": $folder, "on": ([$off[] | select(. == $folder)] | length) == 0}] as $folders
      | {
        "name": .name, "title": .title, "summary": .summary, "category": .category,
        "wanted": ((.wanted == "always" or $m[.wanted] == true) and ($folders | map(select(.on)) | length) > 0),
        "always_on": (.wanted == "always"),
        "settings": ((.settings // []) | length > 0),
        "lock": ({"always": "always", "runner": "platform"} | .[$c.wanted] // ""), "default_version": "", "start_note": "", "memory": ([.memory | select(type == "!!int")] | .[0] // 0),
        "version": "", "subdomain": (.subdomain // ""), "needs": (.needs // []),
        "profile": .wanted, "files": $folders, "overrides": ($folders | map(select(.on) | .folder))}]
    + [(load(strenv(CATALOG)).apps // [])[] | . as $a
      | ([$org[] | select(. == $a.name)] | length > 0) as $is_org
      | [($m.apps // [])[] | select(.name == $a.name)] as $entry
      | ({"true": "", "false": ($a.name | upcase | sub("-", "_") | . + "_VERSION")} | .[$is_org | tostring]) as $var
      | {
        "name": .name,
        "title": ([(.title // "" | tostring), (.name | sub("-", " ") | (match("^.").string | upcase) + sub("^.", ""))] | map(select(. != "")) | .[0]),
        "summary": (.summary // "" | tostring),
        "category": (.category // ({"true": "apps", "false": "tools"} | .[$is_org | tostring])),
        "wanted": ([$entry[] | select(.stopped != true)] | length > 0), "stopped": ([$entry[] | select(.stopped == true)] | length > 0), "always_on": false, "settings": ((.settings // []) | length > 0),
        "lock": (([$is_org] | map(select(.)) | map("own"))
          + ([$a.name] | map(select(. == "panel" or . == "panel-agent")) | map("platform"))
          + ([$a.name] | map(select(. == "garage" and $bucket_used)) | map("bucket")) | join("")),
        "default_version": ([$defaults | to_entries | .[] | select(.key == $var) | .value] | join("")),
        "start_note": (.start_note // "" | tostring), "memory": ([.memory | select(type == "!!int")] | .[0] // 0),
        "version": ($entry[0].version // "" | tostring), "subdomain": (.subdomain // ""),
        "needs": ([{"on": .needs_db, "name": "postgres"}, {"on": .needs_oidc, "name": "zitadel"}, {"on": .needs_bucket, "name": "garage"}] | map(select(.on == true) | .name)),
        "profile": .name,
        "files": [{"path": ({"true": strenv(ORG), "false": strenv(CORE)} | .[$is_org | tostring]) + "/" + .compose_path, "on": true}],
        "overrides": [$entry[] | .name]}]
  ' "${QUARANTINE_CORE}/components.yaml"
}

# _status_read_files <wanted> <file...> — "<file> TAB <service> TAB <profiles>"
# for each service of these compose files; no profiles is "-". Files that
# are not there are skipped. A file that cannot be read fails for a wanted
# component (no report is better than a false one), and is skipped for one
# that is off: it must not blank the whole server.
_status_read_files() {
  local wanted="$1" f out
  local -a files=()
  shift
  for f in "$@"; do [[ -f "$f" ]] && files+=("$f"); done
  (( ${#files[@]} > 0 )) || return 0
  local expr='filename as $f | (.services // {}) | to_entries | .[] | $f + "	" + .key + "	" + ((.value.profiles // []) | join(",") | select(. != "") // "-")'
  if out="$(yq -N "$expr" "${files[@]}" 2>/dev/null)"; then
    printf '%s\n' "$out"
    return 0
  fi
  for f in "${files[@]}"; do
    if out="$(yq -N "$expr" "$f")"; then
      printf '%s\n' "$out"
    elif [[ "$wanted" == true ]]; then
      return 1
    else
      warn "skipping ${f}: it cannot be read"
    fi
  done
}

# _status_services <components> — {"owner": {service: component},
# "expected": {component: [services]}}. Expected are the services `quarantine
# start` would run, so that a missing container shows.
#
# The compose files decide who owns a service; an environment's overrides
# (overrides/<name>.yaml, as in lib/assemble.sh) only add new ones. They are
# not used with a handwritten compose.yaml, or for an app that is off.
_status_services() {
  local env_dir="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}" list kind name profile wanted on file service profiles lines
  local -A owner=() of=() prof=() active=() expected=()
  local -a on_files=() off_files=() overrides=()
  # Components that are on come first: they win when two share a file.
  list="$(printf '%s' "$1" | yq -p json -r '(map(select(.wanted)) + map(select(.wanted | not))) | .[] | . as $c
    | [$c.files[] | "file	" + $c.name + "	" + $c.profile + "	" + ($c.wanted | tostring) + "	" + (.on | tostring) + "	" + .path]
      + [$c.overrides[] | "override	" + $c.name + "	" + $c.profile + "	true	true	" + .] | .[]')" || return 1
  while IFS=$'\t' read -r kind name profile wanted on file; do
    [[ -n "$name" ]] || continue
    if [[ "$kind" == override ]]; then
      [[ -f "${env_dir}/compose.yaml" ]] && continue
      file="${env_dir}/overrides/${file}.yaml"
      overrides+=("$file")
    fi
    [[ -z "${of[$file]:-}" ]] || continue
    of["$file"]="$name"; prof["$file"]="$profile"; active["$file"]="$on"
    [[ "$kind" == override ]] && continue
    if [[ "$wanted" == true ]]; then on_files+=("$file"); else off_files+=("$file"); fi
  done <<< "$list"

  lines="$(_status_read_files true "${on_files[@]}")" || return 1
  lines+=$'\n'"$(_status_read_files false "${off_files[@]}")" || return 1
  lines+=$'\n'"$(_status_read_files true "${overrides[@]}")" || return 1
  while IFS=$'\t' read -r file service profiles; do
    [[ -n "$service" && -z "${owner[$service]:-}" ]] || continue
    name="${of[$file]}"
    owner["$service"]="$name"
    # `start` turns on the app's own profile; other profiles stay off.
    [[ "${active[$file]}" == true ]] || continue
    [[ "$profiles" == - || ",${profiles}," == *",${prof[$file]},"* ]] || continue
    expected["$name"]+="${expected[$name]:+,}\"$(_json_escape_string "$service")\""
  done <<< "$lines"

  local o="" e=""
  for service in "${!owner[@]}"; do
    o+="${o:+,}\"$(_json_escape_string "$service")\":\"$(_json_escape_string "${owner[$service]}")\""
  done
  for name in "${!expected[@]}"; do
    e+="${e:+,}\"$(_json_escape_string "$name")\":[${expected[$name]}]"
  done
  printf '{"owner":{%s},"expected":{%s}}\n' "$o" "$e"
}

# _status_host — memory and the disk Docker's data is on, in bytes.
_status_host() {
  local meminfo="${QUARANTINE_HOST_ROOT:-}/proc/meminfo" total=0 avail=0 dtotal=0 davail=0 dir
  if [[ -r "$meminfo" ]]; then
    read -r total avail < <(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { printf "%.0f %.0f\n", t * 1024, a * 1024 }' "$meminfo")
  fi
  dir="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)" || dir=""
  [[ -n "$dir" && -d "$dir" ]] || dir=/
  read -r dtotal davail < <(df -Pk "$dir" 2>/dev/null | awk 'NR == 2 { printf "%.0f %.0f\n", $2 * 1024, $4 * 1024 }') || true
  printf '{"memory_total":%s,"memory_available":%s,"disk_total":%s,"disk_available":%s}\n' \
    "$total" "$avail" "${dtotal:-0}" "${davail:-0}"
}

status_json() {
  local manifest="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml"
  local settings="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/settings.env"
  local components services containers host version commit title="" access interface=false installed=false changes report
  [[ -f "$manifest" ]] || die "no manifest.yaml for environment '${QUARANTINE_ENV}': ${manifest}"

  containers="$(_status_containers)" || exit 1
  components="$(_status_components "$manifest")" || die "could not read the component lists — check for syntax errors"
  services="$(_status_services "$components")" || die "could not read the compose files"
  host="$(_status_host)" || die "could not read memory and disk"
  version="$(head -n 1 "${QUARANTINE_CORE}/VERSION" 2>/dev/null)" || version=""
  # The panel's API runs as root, the checkout may belong to someone else.
  commit="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" rev-parse HEAD 2>/dev/null)" || commit=""
  # What a panel changed, as far as this server has it (lib/change.sh).
  changes="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" log --since=30.days --format=%b 2>/dev/null \
    | sed -nE 's/^Change-Id: ([0-9a-f-]{36})$/"\1"/p' | head -n 200 | paste -sd, -)" || changes=""
  if [[ -f "$settings" ]]; then
    title="$(awk '/^PANEL_ORG_TITLE=/ { v = substr($0, 17) } END { print v }' "$settings")"
  fi
  access="$(panel_level)" || exit 1
  if systemctl is-active --quiet "wg-quick@${VPN_IF}" 2>/dev/null; then interface=true; fi
  [[ ! -f "${VPN_DIR}/server.key" ]] || installed=true

  # The containers come in on stdin: there can be more than one environment
  # variable may hold.
  report="$(printf '[%s]' "$(paste -sd, - <<< "$containers")" \
    | COMPONENTS="$components" SERVICES="$services" HOST="$host" VERSION="${version%$'\r'}" COMMIT="$commit" \
      TITLE="$title" ACCESS="$access" OPERATIONS="$(panel_operations)" INTERFACE="$interface" INSTALLED="$installed" CHANGES="[${changes}]" yq -p json -o json -I0 '
    (strenv(SERVICES) | @jsond) as $services
    | $services.owner as $owner
    | $services.expected as $expected
    | [.[] | select(.oneoff != "True")] as $containers
    | {"schema": 1, "environment": strenv(QUARANTINE_ENV), "domain": strenv(DOMAIN),
       "core_version": strenv(VERSION), "org_commit": strenv(COMMIT), "org_title": strenv(TITLE),
       "changes": (strenv(CHANGES) | @jsond), "access": strenv(ACCESS), "operations": (strenv(OPERATIONS) | @jsond), "host": (strenv(HOST) | @jsond),
       "components": [(strenv(COMPONENTS) | @jsond)[] | . as $c | {
         "name": .name, "title": .title, "summary": .summary, "category": .category,
         "wanted": .wanted, "stopped": (.stopped // false), "always_on": .always_on, "version": .version,
         "lock": ([$c.lock, ([$c] | map(select(.name == "vpn" and .wanted == false and strenv(INSTALLED) != "true")) | map("install") | .[])] | join("")), "default_version": .default_version, "start_note": .start_note, "memory": .memory, "settings": .settings,
         "url": ((select(.subdomain != "") | "https://" + .subdomain + "." + strenv(DOMAIN)) // ""),
         "needs": .needs, "services": ($expected[$c.name] // []),
         "interface_up": ({"vpn": strenv(INTERFACE) == "true"} | .[$c.name]),
         "containers": [$containers[] | select($owner[.service] == $c.name) | del(.oneoff)]}]}')" \
    || die "could not put the status together"
  [[ -n "$report" ]] || die "could not put the status together"
  printf '%s\n' "$report"
}
