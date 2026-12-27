#!/usr/bin/env bash
# Tests for `quarantine check`: it checks an organization's files against
# this core before a deploy, with dummy values only (no secrets, no server).
# Renders with Docker.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
export TMPDIR="$HARNESS_TMP"
base="$(cd -P "$HARNESS_TMP" && pwd)"
version="$(tr -d '[:space:]' < "$root/VERSION")"

# check <args...> — runs the CLI; sets $out (stdout+stderr) and $rc.
check() {
  rc=0
  out="$(unset QUARANTINE_CATALOG_FILE QUARANTINE_REPO; bash "$root/bin/quarantine" check "$@" 2>&1)" || rc=$?
}

# A fixture org in the new layout (dev: no compose.yaml, so it is
# assembled), plus one in the old layout (old: its own compose.yaml).
org="$base/org"
dev="$org/environments/dev"
mkdir -p "$dev/overrides" "$org/apps/first-party/shop" "$org/environments/old" "$org/environments/_template"
printf 'schema: 1\n' > "$org/quarantine.yaml"
printf 'apps:\n  - name: shop\n    compose_path: apps/first-party/shop/compose.yaml\n' > "$org/catalog.org.yaml"
printf 'services:\n  shop:\n    image: busybox\n    profiles: [shop]\n' > "$org/apps/first-party/shop/compose.yaml"
printf 'apps:\n  - name: uptime-kuma\n  - name: shop\n' > "$dev/manifest.yaml"
printf 'ORG_NAME=QualiSoft\nTRAEFIK_MEM_LIMIT=300m\n' > "$dev/settings.env"
printf 'services:\n  signoz-signoz-0:\n    mem_limit: 777m\n' > "$dev/overrides/signoz.yaml"
printf 'services:\n  shop:\n    environment:\n      COLOUR: blue\n' > "$dev/overrides/shop.yaml"
printf 'services:\n  x:\n    image: busybox\n' > "$org/environments/old/compose.yaml"
# _template is never checked: this one would fail.
printf 'services: [broken\n' > "$org/environments/_template/compose.yaml"

# --- check_ok_on_fixture ----------------------------------------------------
check --org "$org"
assert_eq "0" "$rc" "a good org passes: $out"
assert_eq "0" "$(grep -c 'warn:' <<< "$out")" "no warnings on a good org"
assert_contains "$out" "dev" "names the dev environment"
assert_contains "$out" "old" "names the old-layout environment"
[[ ! -e "$dev/compose.generated.yaml" ]] || fail "check must not leave compose.generated.yaml in the org"
printf '# mine\n' > "$dev/compose.generated.yaml"
check --org "$org" --env dev
assert_eq "0" "$rc" "--env dev passes: $out"
assert_eq "# mine" "$(cat "$dev/compose.generated.yaml")" "check must not change an existing compose.generated.yaml"
rm -f "$dev/compose.generated.yaml"
assert_eq "" "$(find "$base" -mindepth 1 -maxdepth 1 ! -name org ! -name .failed)" "no temp files left behind"
# --org defaults to QUARANTINE_REPO.
rc=0
out="$(unset QUARANTINE_CATALOG_FILE; QUARANTINE_REPO="$org" bash "$root/bin/quarantine" check --env old 2>&1)" || rc=$?
assert_eq "0" "$rc" "QUARANTINE_REPO is the default org: $out"
check --org "$org" --env nope
assert_eq "1" "$rc" "an unknown environment is an error"
for bad in ../org dev/x .hidden; do
  check --org "$org" --env "$bad"
  assert_eq "1" "$rc" "--env $bad is refused"
  assert_contains "$out" "not an environment name" "--env $bad: message"
done

# --- check_bad_settings_key -------------------------------------------------
printf 'ORG_NAME=QualiSoft\nZITADEL_MASTERKEY=x\n' > "$dev/settings.env"
check --org "$org" --env dev
assert_eq "1" "$rc" "settings.env may not set a platform key"
assert_contains "$out" "ZITADEL_MASTERKEY" "the error names the key"
printf 'OIDC_CLIENT_SECRET_UPTIME_KUMA=x\n' > "$dev/settings.env"
check --org "$org" --env dev
assert_eq "1" "$rc" "settings.env may not set a catalog-generated key"
assert_contains "$out" "OIDC_CLIENT_SECRET_UPTIME_KUMA" "the error names the catalog key"
printf 'ORG_NAME=QualiSoft\nTRAEFIK_MEM_LIMIT=300m\n' > "$dev/settings.env"

# --- check_override_unknown_service -----------------------------------------
# A service the core's signoz file does not have. It still renders (it has
# an image), so this is drift, not an error.
printf 'services:\n  signoz-nope:\n    image: busybox\n' > "$dev/overrides/signoz.yaml"
check --org "$org" --env dev
assert_eq "0" "$rc" "an unknown override service is only a warning: $out"
assert_contains "$out" "warn:" "prints a warn: line"
assert_contains "$out" "signoz-nope" "the warning names the service"
# A typo with no image does not render: still the warning, then the error.
printf 'services:\n  signoz-nope:\n    mem_limit: 777m\n' > "$dev/overrides/signoz.yaml"
check --org "$org" --env dev
assert_eq "1" "$rc" "an override service with no image does not render"
assert_contains "$out" "warn: dev: overrides/signoz.yaml sets service signoz-nope" "the warning still comes first"
printf 'services:\n  signoz-signoz-0:\n    mem_limit: 777m\n' > "$dev/overrides/signoz.yaml"

# A service the override lists in x-new-services is new on purpose: no
# warning for it, still one for a service that is not listed.
printf 'x-new-services: [signoz-extra]\nservices:\n  signoz-extra:\n    image: busybox\n  signoz-nope:\n    image: busybox\n' > "$dev/overrides/signoz.yaml"
check --org "$org" --env dev
assert_eq "0" "$rc" "x-new-services renders: $out"
[[ "$out" != *"signoz-extra"* ]] || fail "a listed service is not warned about: $out"
assert_contains "$out" "sets service signoz-nope" "a service that is not listed still is"
printf 'services:\n  signoz-signoz-0:\n    mem_limit: 777m\n' > "$dev/overrides/signoz.yaml"

# An org app's file is named relative to the org folder.
printf 'services:\n  shop-nope:\n    image: busybox\n' > "$dev/overrides/shop.yaml"
check --org "$org" --env dev
assert_contains "$out" "which apps/first-party/shop/compose.yaml does not have" "an org app's file is shown relative to the org"
printf 'services:\n  shop:\n    environment:\n      COLOUR: blue\n' > "$dev/overrides/shop.yaml"

# --- check_override_not_used ------------------------------------------------
# An override for a disabled component, the runner when it is off, or an
# app not in the manifest is not applied: a warning.
printf 'schema: 1\ndisable: [signoz]\n' > "$org/quarantine.yaml"
printf 'services:\n  vaultwarden:\n    mem_limit: 100m\n' > "$dev/overrides/vaultwarden.yaml"
printf 'services:\n  runner:\n    mem_limit: 100m\n' > "$dev/overrides/github-runner.yaml"
check --org "$org" --env dev
assert_eq "0" "$rc" "an unused override is only a warning: $out"
assert_contains "$out" "warn: dev: overrides/signoz.yaml is not used, because signoz is in disable:" "disabled component"
assert_contains "$out" "warn: dev: overrides/vaultwarden.yaml is not used, because vaultwarden is not in the manifest" "app not in the manifest"
assert_contains "$out" "warn: dev: overrides/github-runner.yaml is not used, because the manifest does not have runner: true" "runner off"
rm -f "$dev/overrides/vaultwarden.yaml" "$dev/overrides/github-runner.yaml"
printf 'schema: 1\n' > "$org/quarantine.yaml"

# --- check_bad_quarantine_yaml ----------------------------------------------
printf 'schema: 2\n' > "$org/quarantine.yaml"
check --org "$org" --env old
assert_eq "1" "$rc" "schema 2 is an error"
assert_contains "$out" "schema 2 is not supported by core ${version}" "schema message"
rm -f "$org/quarantine.yaml"
check --org "$org" --env old
assert_eq "0" "$rc" "no quarantine.yaml is fine (schema 1): $out"
printf 'schema: 1\n' > "$org/quarantine.yaml"

# --- check_renders ----------------------------------------------------------
printf 'services:\n  shop: [unclosed\n' > "$dev/overrides/shop.yaml"
check --org "$org" --env dev
assert_eq "1" "$rc" "an override that is not valid YAML is an error"
assert_contains "$out" "shop.yaml" "the error names the file"
printf 'services:\n  shop:\n    environment:\n      COLOUR: blue\n' > "$dev/overrides/shop.yaml"
printf 'services:\n  x:\n    image: busybox\n    ports: "not-a-list"\n' > "$org/environments/old/compose.yaml"
check --org "$org" --env old
assert_eq "1" "$rc" "a compose.yaml that does not render is an error"

# --- vpn-ui renders, and publishes no ports --------------------------------
# The core's own vpn-ui entry, with vpn: true.
vorg="$base/vorg"
mkdir -p "$vorg/environments/dev"
printf 'schema: 1\n' > "$vorg/quarantine.yaml"
printf 'vpn: true\napps:\n  - name: vpn-ui\n' > "$vorg/environments/dev/manifest.yaml"
: > "$vorg/environments/dev/settings.env"
check --org "$vorg" --env dev
assert_eq "0" "$rc" "vpn: true with vpn-ui passes: $out"
rendered="$(cd "$root" && source lib/common.sh && source lib/catalog.sh && source lib/envfile.sh && source lib/assemble.sh \
  && unset QUARANTINE_CATALOG_FILE && catalog_init "$root" "$vorg" >/dev/null \
  && assemble_compose "$root" "$vorg" dev "$base/vui.yaml" >/dev/null \
  && env_files=() && while IFS= read -r f; do env_files+=(--env-file "$f"); done < <(compose_env_files "$root" "$vorg") \
  && docker compose -p vui -f "$base/vui.yaml" "${env_files[@]}" --profile '*' config --format json)"
assert_eq "2" "$(jq '[.services | to_entries[] | select(.key | test("vpn-ui"))] | length' <<< "$rendered")" "vpn-ui and its proxy are rendered"
assert_eq "0" "$(jq '[.services | to_entries[] | select(.key | test("vpn-ui")) | select(.value.ports != null)] | length' <<< "$rendered")" "neither vpn-ui service publishes ports"
assert_eq "edge,vpn-ui-internal" "$(jq -r '.services["oauth2-proxy-vpn-ui"].networks | keys | join(",")' <<< "$rendered")" "the proxy is on edge and the private network"
assert_eq "vpn-ui-internal" "$(jq -r '.services["vpn-ui"].networks | keys | join(",")' <<< "$rendered")" "vpn-ui is not on edge"

# --- vpn: true with a hand-written compose.yaml needs the gateway line -------
printf 'include:\n  # - path: ../../infra/vpn/vpn-gateway/compose.yaml\nservices:\n  x:\n    image: busybox\n' > "$vorg/environments/dev/compose.yaml"
check --org "$vorg" --env dev
assert_eq "1" "$rc" "vpn: true with the gateway line still commented is an error"
assert_contains "$out" "uncomment (or add) the line: - path: ../../infra/vpn/vpn-gateway/compose.yaml" "the error says which line"
printf 'include:\n  - path: %s/infra/vpn/vpn-gateway/compose.yaml\n' "$root" > "$vorg/environments/dev/compose.yaml"
check --org "$vorg" --env dev
assert_eq "0" "$rc" "vpn: true with the gateway line passes: $out"
rm -f "$vorg/environments/dev/compose.yaml"

# --- one list of env files --------------------------------------------------
# compose-snapshot.sh and test_assemble.sh render with the same env files as
# check, from one helper, so the lists cannot drift apart.
assert_contains "$(cat "$root/tests/compose-snapshot.sh")" "compose_env_files" "compose-snapshot.sh uses compose_env_files"
assert_contains "$(cat "$root/tests/test_assemble.sh")" "compose_env_files" "test_assemble.sh uses compose_env_files"
