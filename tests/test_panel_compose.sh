#!/usr/bin/env bash
# Tests for the catalog entries panel and panel-agent: what is reachable from
# where, and how little the containers may do.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
panel="$root/apps/third-party/panel/compose.yaml"
agent="$root/apps/third-party/panel-agent/compose.yaml"

both() { yq ea "$@" "$panel" "$agent" | grep -v '^---$' | xargs; }
label() { SVC="$1" yq '.services[strenv(SVC)].labels[]' "$panel" | awk -v key="$2=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'; }
entry() { NAME="$1" yq ".apps[] | select(.name == strenv(NAME)) | $2" "$root/catalog.yaml"; }

test_nothing_open() {
  assert_eq "" "$(both '.services[] | select(has("ports")) | .container_name')" "no published ports"
  if grep -v '^ *#' "$panel" "$agent" | grep -q 'docker\.sock'; then fail "mounts docker.sock"; fi
  assert_eq "true true true" "$(both '.services[].read_only')" "read-only containers"
  assert_eq "ALL ALL ALL" "$(both '.services[].cap_drop[]')" "no capabilities"
  assert_eq "no-new-privileges:true no-new-privileges:true no-new-privileges:true" "$(both '.services[].security_opt[]')" "no new privileges"
}

test_agent() {
  assert_eq "null" "$(yq '.services.panel-agent.labels' "$agent")" "the agent has no route"
  # The number is PANEL_GID in lib/panel.sh.
  assert_eq "$(sed -n 's/^PANEL_GID=//p' "$root/lib/panel.sh")" "$(yq '.services.panel-agent.group_add[]' "$agent")" "the group's number"
  assert_eq "/run/quarantine-panel:/run/quarantine-panel:ro /opt/quarantine/panel:/config:ro" \
    "$(yq '.services.panel-agent.volumes[]' "$agent" | xargs)" "folders, read-only"
}

test_routes() {
  assert_eq "Host(\`panel.\${DOMAIN}\`) && PathPrefix(\`/agent/\`)" "$(label panel traefik.http.routers.panel-agents.rule)" "without a login: only /agent/"
  assert_eq "1" "$(yq '.services.panel.labels[]' "$panel" | grep -c '\.rule=')" "and nothing else"
  assert_eq "50" "$(label panel traefik.http.routers.panel-agents.priority)" "above the login"
  assert_eq "10" "$(label oauth2-proxy-panel traefik.http.routers.oauth2-proxy-panel.priority)" "the rest needs a login"
}

test_names() {
  # lib/panel.sh asks for the container by this name.
  assert_eq "quarantine-panel" "$(yq '.services.panel.container_name' "$panel")" "container name"
  assert_contains "$(cat "$root/lib/panel.sh")" 'http://quarantine-panel:8080' "the address the agent gets"
}

test_same_image() {
  assert_eq "$(yq '.services.panel.image' "$panel" | sed 's/.*:-//')" "$(yq '.services.panel-agent.image' "$agent" | sed 's/.*:-//')" "both pin one version"
}

test_catalog_entries() {
  assert_eq "panel:admin" "$(entry panel '.zitadel_roles[]')" "one role"
  assert_eq "DATABASE_PASSWORD_PANEL PANEL_COOKIE_SECRET PANEL_ENCRYPTION_KEY" "$(entry panel '.generated_secrets[].env' | xargs)" "generated secrets"
  assert_eq "8" "$(entry panel .db_connection_limit)" "more than the pool of 5"
  assert_eq "false null" "$(entry panel-agent '[.needs_db, .subdomain] | .[]' | xargs)" "the agent has no database or address"
}

test_login_tokens() {
  local name
  for name in OAUTH2_PROXY_PASS_AUTHORIZATION_HEADER OAUTH2_PROXY_PASS_ACCESS_TOKEN; do
    assert_eq "true" "$(yq ".services.oauth2-proxy-panel.environment.$name" "$panel")" "the panel gets who is asking: $name"
  done
}

for t in test_nothing_open test_agent test_routes test_names test_same_image test_catalog_entries test_login_tokens; do "$t"; done
