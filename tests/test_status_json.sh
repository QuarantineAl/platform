#!/usr/bin/env bash
# Tests for `quarantine status --json` (lib/status.sh, components.yaml): the
# facts the web panel shows. A fake docker answers from fixture lines.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

d="$(mktemp -d "$HARNESS_TMP/status.XXXXXX")"
fakes="$d/fakes"
mkdir -p "$fakes"
export CALLS="$d/calls.log" FIXTURE="$d/containers" FAKE_VPN_UP=0
export QUARANTINE_IN_CONTAINER=0 QUARANTINE_PANEL_DIR="$d/panel" QUARANTINE_HOST_ROOT="$d/host"

# `ps -aq` prints one id per fixture line. `inspect --format` prints the
# lines; without --format it prints everything, like the real one, secrets
# included.
cat > "$fakes/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in
  ps) [[ "${FAKE_DOCKER_DOWN:-}" == 1 ]] && { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
      awk '{ print "id" NR }' "$FIXTURE" ;;
  inspect)
      if [[ -n "${FAKE_GONE:-}" && ! -e "$FAKE_GONE" ]]; then
        : > "$FAKE_GONE"; head -n 1 "$FIXTURE"; echo "Error: No such object: id2" >&2; exit 1
      fi
      [[ "$*" == *--format* ]] || echo '{"Config":{"Env":["SECRET_X=hunter2"]}}'
      cat "$FIXTURE" ;;
  info) echo "${FAKE_DOCKER_ROOT:-/}" ;;
esac
exit 0
FAKE
cat > "$fakes/systemctl" <<'FAKE'
#!/usr/bin/env bash
[[ "$*" == *is-active*wg-quick@wg-quarantine* && "$FAKE_VPN_UP" == 1 ]]
FAKE
chmod +x "$fakes"/*
export PATH="$fakes:$PATH"

repo="$(mk_repo)"
repo="$(cd -P "$repo" && pwd)"
mkdir -p "$repo/bin" "$repo/lib" "$d/host/proc"
cp "$root/bin/quarantine" "$repo/bin/"
cp "$root"/lib/*.sh "$repo/lib/"
cp -R "$root/infra" "$root/apps" "$repo/"
cp "$root/catalog.yaml" "$root/defaults.env" "$root/VERSION" "$repo/"
[[ -f "$root/components.yaml" ]] && cp "$root/components.yaml" "$repo/"
printf 'MemTotal:       16000 kB\nMemFree: 1 kB\nMemAvailable:    4000 kB\n' > "$d/host/proc/meminfo"
export QUARANTINE_CONFIG_FILE="$d/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
q="$repo/bin/quarantine"
manifest="$repo/environments/dev/manifest.yaml"

# c <service> <state> [health] [exit] [restart] [oneoff] — one fixture line.
c() {
  printf '{"service":"%s","oneoff":"%s","state":"%s","health":"%s","exit_code":%s,"restart":"%s","started_at":"2026-12-30T10:00:00.123456789Z","finished_at":"0001-01-01T00:00:00Z"}\n' \
    "$1" "${6:-False}" "$2" "${3:-}" "${4:-0}" "${5:-unless-stopped}" >> "$FIXTURE"
}
fresh() {
  : > "$FIXTURE"; : > "$CALLS"
  rm -rf "$QUARANTINE_PANEL_DIR" "$repo/catalog.org.yaml" "$repo/quarantine.yaml" "$repo/environments/dev/settings.env" "$repo/environments/dev/overrides"
  printf 'apps:\n  - name: uptime-kuma\n    version: 2.1.4\n  - name: garage\n' > "$manifest"
}
status() { "$q" status --json 2>/dev/null; }
get() { printf '%s' "$1" | yq -p json -o json -I0 "$2"; }
comp() { get "$1" ".components[] | select(.name == \"$2\") | $3"; }

test_status_wanted_and_real() {
  fresh
  c uptime-kuma running healthy
  c oauth2-proxy-uptime-kuma running
  c traefik running healthy
  local out; out="$(status)"
  assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "one line"
  assert_eq 1 "$(get "$out" .schema)" "schema"
  assert_eq '"dev"' "$(get "$out" .environment)" "environment"
  assert_eq '"example.test"' "$(get "$out" .domain)" "domain"
  assert_eq "\"$(head -n1 "$root/VERSION")\"" "$(get "$out" .core_version)" "core version"
  assert_eq '["status"]' "$(get "$out" .operations)" "operations"
  assert_eq true "$(comp "$out" uptime-kuma .wanted)" "wanted"
  assert_eq '"2.1.4"' "$(comp "$out" uptime-kuma .version)" "version"
  assert_eq '"https://status.example.test"' "$(comp "$out" uptime-kuma .url)" "url"
  assert_eq '["zitadel"]' "$(comp "$out" uptime-kuma .needs)" "needs"
  assert_eq '["uptime-kuma","oauth2-proxy-uptime-kuma"]' "$(comp "$out" uptime-kuma '[.containers[].service]')" "containers"
  assert_eq '"healthy"' "$(comp "$out" uptime-kuma '.containers[0].health')" "health"
  assert_eq '""' "$(comp "$out" uptime-kuma '.containers[1].health')" "no health check"
  assert_eq false "$(comp "$out" n8n .wanted)" "only in the catalog"
  assert_eq '[]' "$(comp "$out" n8n .containers)" "no containers"
  assert_eq '["postgres","zitadel"]' "$(comp "$out" n8n .needs)" "n8n needs"
  assert_eq '""' "$(comp "$out" searxng .url)" "no address without a subdomain"
  assert_eq true "$(comp "$out" traefik '(.wanted and .always_on)')" "traefik always on"
  assert_eq null "$(comp "$out" traefik .interface_up)" "interface_up only for the VPN"
  assert_eq 16384000 "$(get "$out" .host.memory_total)" "memory total"
  assert_eq 4096000 "$(get "$out" .host.memory_available)" "memory available"
  assert_eq true "$(get "$out" '.host.disk_total > .host.disk_available and .host.disk_available > 0')" "disk"
}

# "garage" must not pick up garage-ui's container, or the reverse.
test_status_similar_names() {
  fresh
  c garage-ui running healthy
  local out; out="$(status)"
  assert_eq '[]' "$(comp "$out" garage .containers)" "garage has none"
  assert_eq '["garage-ui"]' "$(comp "$out" garage-ui '[.containers[].service]')" "garage-ui has its own"
}

test_status_stopped_containers_are_listed() {
  fresh
  c uptime-kuma exited "" 1
  c traefik running "" 0 no True
  local out; out="$(status)"
  assert_eq '"exited"' "$(comp "$out" uptime-kuma '.containers[0].state')" "state"
  assert_eq 1 "$(comp "$out" uptime-kuma '.containers[0].exit_code')" "exit code"
  assert_eq '[]' "$(comp "$out" traefik .containers)" "one-off containers are left out"
  assert_contains "$(cat "$CALLS")" "ps -aq" "asks for stopped ones too"
  assert_contains "$(cat "$CALLS")" "com.docker.compose.project=quarantine-dev" "own project only"
}

test_status_signoz_is_one_component() {
  fresh
  printf 'apps: []\nobservability: true\n' > "$manifest"
  c signoz-telemetrystore-migrator exited "" 0 on-failure
  c signoz-signoz-0 running healthy
  c ingester running
  local out; out="$(status)"
  assert_eq true "$(comp "$out" signoz .wanted)" "wanted"
  assert_eq 3 "$(comp "$out" signoz '.containers | length')" "both files"
  assert_eq '"on-failure"' "$(comp "$out" signoz '.containers[] | select(.service == "signoz-telemetrystore-migrator") | .restart')" "restart rule"
}

test_status_platform_switches() {
  fresh
  printf 'apps: []\nvpn: true\nrunner: true\n' > "$manifest"
  local out; out="$(status)"
  assert_eq false "$(comp "$out" signoz .wanted)" "observability missing"
  assert_eq true "$(comp "$out" runner .wanted)" "runner"
  assert_eq true "$(comp "$out" vpn .wanted)" "vpn"
  assert_eq false "$(comp "$out" vpn .interface_up)" "interface down"
  out="$(FAKE_VPN_UP=1 status)"
  assert_eq true "$(comp "$out" vpn .interface_up)" "interface up"
  printf 'disable: [traefik]\n' > "$repo/quarantine.yaml"
  out="$(status)"
  assert_eq false "$(comp "$out" traefik .wanted)" "a disabled component is not wanted"
}

test_status_no_env_leaks() {
  fresh
  c uptime-kuma running
  local out; out="$("$q" status --json 2>&1)"
  [[ "$out" == *'"components"'* ]] || fail "no report: $out"
  [[ "$out" != *hunter2* && "$out" != *SECRET_X* ]] || fail "a container's environment is in the output"
}

test_status_docker_down() {
  fresh
  local out rc=0
  out="$(FAKE_DOCKER_DOWN=1 "$q" status --json 2>/dev/null)" || rc=$?
  [[ "$rc" != 0 ]] || fail "docker down: exit status is 0"
  assert_eq "" "$out" "docker down: nothing on stdout"
}

# A container may be removed between `ps` and `inspect` (every deploy).
test_status_container_goes_away() {
  fresh
  c uptime-kuma running
  c garage running
  local out; out="$(FAKE_GONE="$d/gone1" status)"
  assert_eq '["garage"]' "$(comp "$out" garage '[.containers[].service]')" "asked again"
}

# An organization's own app: paths and names come from its files, and text
# with quotes or markup goes through unchanged.
test_status_org_app() {
  fresh
  mkdir -p "$repo/apps/first-party/my-app" "$repo/environments/dev/overrides"
  printf 'services:\n  my-app: {image: x}\n' > "$repo/apps/first-party/my-app/compose.yaml"
  printf 'services:\n  my-app: {image: x}\n  extra: {image: x}\n' > "$repo/environments/dev/overrides/my-app.yaml"
  cat > "$repo/catalog.org.yaml" <<'YAML'
apps:
  - {name: my-app, kind: app, compose_path: apps/first-party/my-app/compose.yaml, subdomain: my, needs_db: true, needs_bucket: true, summary: 'A "quoted" <b>line</b>'}
  - {name: not-there, kind: app, compose_path: apps/first-party/gone/compose.yaml}
YAML
  printf 'apps: [{name: my-app}]\n' > "$manifest"
  printf 'PANEL_ORG_TITLE=Quali & Söhne "AG"\n' > "$repo/environments/dev/settings.env"
  c my-app running
  c extra running
  local out; out="$(status)"
  assert_eq '"My app"' "$(comp "$out" my-app .title)" "title from the name"
  assert_eq '"apps"' "$(comp "$out" my-app .category)" "category"
  assert_eq '["postgres","garage"]' "$(comp "$out" my-app .needs)" "needs"
  assert_eq '["my-app","extra"]' "$(comp "$out" my-app '[.containers[].service]')" "override's service too"
  assert_eq 'A "quoted" <b>line</b>' "$(printf '%s' "$out" | yq -p json -r '.components[] | select(.name == "my-app") | .summary')" "summary"
  assert_eq 'Quali & Söhne "AG"' "$(printf '%s' "$out" | yq -p json -r .org_title)" "org title"
  assert_eq '[]' "$(comp "$out" not-there .containers)" "a missing compose file does not stop the report"
}

test_status_access() {
  fresh
  assert_eq '"view"' "$(get "$(status)" .access)" "default"
  mkdir -p "$QUARANTINE_PANEL_DIR"
  echo manage > "$QUARANTINE_PANEL_DIR/access"
  assert_eq '"manage"' "$(get "$(status)" .access)" "manage"
  echo nonsense > "$QUARANTINE_PANEL_DIR/access"
  assert_eq '"view"' "$(get "$(status)" .access)" "anything else is view"
}

test_status_every_component_file_exists() {
  local paths f listed
  paths="$(yq '.components[].compose_paths[]' "$root/components.yaml")" || { fail "components.yaml"; return; }
  while IFS= read -r f; do [[ -f "$root/$f" ]] || fail "components.yaml lists $f, which does not exist"; done <<< "$paths"
  listed="$(grep -v '^#' "$root/infra/components.txt" | grep -v /redis/ | sort)"
  assert_eq "$listed" "$(sort <<< "$paths")" "components.yaml covers infra/components.txt except redis"
}

test_status_catalog_texts() {
  local bad
  bad="$(yq '.apps[] | select((.title // "") == "" or (.summary // "") == "" or (.summary | length) > 90 or (.category != "tools" and .category != "shared" and .category != "apps")) | .name' "$root/catalog.yaml")"
  assert_eq "" "$bad" "every catalog app has a title, a category and a summary of at most 90 characters"
}

test_status_plain_unchanged() {
  fresh
  : > "$repo/environments/dev/.env"
  printf 'services: {}\n' > "$repo/environments/dev/compose.yaml"
  "$q" status >/dev/null 2>&1 || fail "plain status failed"
  assert_contains "$(cat "$CALLS")" "docker compose --project-name quarantine-dev" "compose"
  assert_contains "$(cat "$CALLS")" "--profile uptime-kuma" "profiles"
  [[ "$(cat "$CALLS")" == *" ps" ]] || fail "plain status does not end in ps"
  assert_fails "unknown option" "$q" status --yaml
}

for t in $(declare -F | awk '{print $3}' | grep '^test_status'); do "$t"; done
