# shellcheck shell=bash
# lib/status.sh — `quarantine status --json`: every component of this
# server, what the manifest wants and what Docker has. The web panel reads
# it every 10 seconds, so it makes few calls and never runs `docker compose`.
# Needs lib/common.sh, lib/catalog.sh and lib/vpn.sh (VPN_IF), and
# load_config first.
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
# catalog's apps, as one JSON list. `files` are paths of compose files.
_status_components() {
  local manifest="$1" org_apps='[]' disabled='[]' org_catalog settings catalog
  org_catalog="$(catalog_org_path "$QUARANTINE_REPO")"
  settings="${QUARANTINE_REPO}/quarantine.yaml"
  catalog="$(catalog_file "$QUARANTINE_CORE" "$QUARANTINE_REPO")" || return 1
  if [[ -f "$org_catalog" ]]; then
    org_apps="$(yq -o json -I0 '[(.apps // [])[].name]' "$org_catalog")" || return 1
  fi
  if [[ -f "$settings" ]]; then
    disabled="$(yq -o json -I0 '.disable // []' "$settings")" || return 1
  fi
  MANIFEST="$manifest" CATALOG="$catalog" ORG_APPS="$org_apps" DISABLED="$disabled" \
  CORE="$QUARANTINE_CORE" ORG="$QUARANTINE_REPO" yq -o json -I0 '
    (load(strenv(MANIFEST)) // {}) as $m
    | (strenv(ORG_APPS) | @jsond) as $org
    | (strenv(DISABLED) | @jsond) as $off
    | [.components[] | . as $c | {
        "name": .name, "title": .title, "summary": .summary, "category": .category,
        "wanted": ((.wanted == "always" or $m[.wanted] == true)
          and ([.compose_paths[] | split("/") | .[-2] | . as $folder | $off[] | select(. == $folder)] | length) == 0),
        "always_on": (.wanted == "always"),
        "version": "", "subdomain": (.subdomain // ""), "needs": (.needs // []),
        "files": [.compose_paths[] | strenv(CORE) + "/" + .]}]
    + [(load(strenv(CATALOG)).apps // [])[] | . as $a
      | ([$org[] | select(. == $a.name)] | length > 0) as $is_org
      | [($m.apps // [])[] | select(.name == $a.name)] as $entry
      | {
        "name": .name,
        "title": (.title // (.name | sub("-", " ") | (match("^.").string | upcase) + sub("^.", ""))),
        "summary": (.summary // ""),
        "category": (.category // ({"true": "apps", "false": "tools"} | .[$is_org | tostring])),
        "wanted": ($entry | length > 0), "always_on": false,
        "version": ($entry[0].version // "" | tostring), "subdomain": (.subdomain // ""),
        "needs": ([{"on": .needs_db, "name": "postgres"}, {"on": .needs_oidc, "name": "zitadel"}, {"on": .needs_bucket, "name": "garage"}] | map(select(.on == true) | .name)),
        "files": [({"true": strenv(ORG), "false": strenv(CORE)} | .[$is_org | tostring]) + "/" + .compose_path]}]
  ' "${QUARANTINE_CORE}/components.yaml"
}

# _status_services <components> — a JSON object: compose service -> component
# name. An environment's overrides may add services, so they count too.
# A file that is not there is skipped: the app is simply not running.
_status_services() {
  local name file ov list
  local -a files=()
  local -A owner=()
  list="$(printf '%s' "$1" | yq -p json -o tsv '[.[] | .name as $n | .files[] | [$n, .]]')" || return 1
  while IFS=$'\t' read -r name file; do
    ov="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/overrides/$(basename "$(dirname "$file")").yaml"
    [[ -f "$file" ]] && { files+=("$file"); owner["$file"]="$name"; }
    [[ -f "$ov" ]] && { files+=("$ov"); owner["$ov"]="$name"; }
  done <<< "$list"
  (( ${#files[@]} > 0 )) || { echo '{}'; return 0; }
  local out="" service lines
  lines="$(yq -N 'filename as $f | (.services // {} | keys | .[]) | $f + "	" + .' "${files[@]}")" || return 1
  while IFS=$'\t' read -r file service; do
    [[ -n "$service" ]] || continue
    out+="${out:+,}\"$(_json_escape_string "$service")\":\"$(_json_escape_string "${owner[$file]}")\""
  done <<< "$lines"
  printf '{%s}\n' "$out"
}

# _status_host — memory and the disk Docker's data is on, in bytes.
_status_host() {
  local meminfo="${QUARANTINE_HOST_ROOT:-}/proc/meminfo" total=0 avail=0 dtotal=0 davail=0 dir
  if [[ -r "$meminfo" ]]; then
    read -r total avail < <(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { printf "%d %d\n", t * 1024, a * 1024 }' "$meminfo")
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
  local components services containers host version commit title="" access=view interface=false report
  [[ -f "$manifest" ]] || die "no manifest.yaml for environment '${QUARANTINE_ENV}': ${manifest}"

  containers="$(_status_containers)" || exit 1
  components="$(_status_components "$manifest")" || die "could not read the component lists — check for syntax errors"
  services="$(_status_services "$components")" || die "could not read the compose files"
  host="$(_status_host)" || die "could not read memory and disk"
  version="$(head -n 1 "${QUARANTINE_CORE}/VERSION" 2>/dev/null)" || version=""
  # The panel's API runs as root, the checkout may belong to someone else.
  commit="$(git -c "safe.directory=${QUARANTINE_REPO}" -C "$QUARANTINE_REPO" rev-parse HEAD 2>/dev/null)" || commit=""
  if [[ -f "$settings" ]]; then
    title="$(awk '/^PANEL_ORG_TITLE=/ { v = substr($0, 17) } END { print v }' "$settings")"
  fi
  if [[ -f "${PANEL_DIR}/access" && "$(cat "${PANEL_DIR}/access")" == manage ]]; then access=manage; fi
  if systemctl is-active --quiet "wg-quick@${VPN_IF}" 2>/dev/null; then interface=true; fi

  # The containers come in on stdin: there can be more than one environment
  # variable may hold.
  report="$(printf '[%s]' "$(paste -sd, - <<< "$containers")" \
    | COMPONENTS="$components" SERVICES="$services" HOST="$host" VERSION="${version%$'\r'}" COMMIT="$commit" \
      TITLE="$title" ACCESS="$access" INTERFACE="$interface" yq -p json -o json -I0 '
    (strenv(SERVICES) | @jsond) as $owner
    | [.[] | select(.oneoff != "True")] as $containers
    | {"schema": 1, "environment": strenv(QUARANTINE_ENV), "domain": strenv(DOMAIN),
       "core_version": strenv(VERSION), "org_commit": strenv(COMMIT), "org_title": strenv(TITLE),
       "access": strenv(ACCESS), "operations": ["status"], "host": (strenv(HOST) | @jsond),
       "components": [(strenv(COMPONENTS) | @jsond)[] | . as $c | {
         "name": .name, "title": .title, "summary": .summary, "category": .category,
         "wanted": .wanted, "always_on": .always_on, "version": .version,
         "url": ((select(.subdomain != "") | "https://" + .subdomain + "." + strenv(DOMAIN)) // ""),
         "needs": .needs,
         "interface_up": ({"vpn": strenv(INTERFACE) == "true"} | .[$c.name]),
         "containers": [$containers[] | select($owner[.service] == $c.name) | del(.oneoff)]}]}')" \
    || die "could not put the status together"
  [[ -n "$report" ]] || die "could not put the status together"
  printf '%s\n' "$report"
}
