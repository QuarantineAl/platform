# shellcheck shell=bash
# notify (catalog.yaml) and the labels an app adds so its people can read
# their notifications (docs/site/guides/apps/notifications.md):
#   - the labels, rendered for an app and for its PR preview: names follow
#     ${SUBDOMAIN}, only /api/notify/v1/me goes to notify, the app is asked
#     first, and the cookie and bearer token never reach notify;
#   - notify's own compose file: one public route, /v1/unsubscribe, and the
#     admin page behind its login proxy; only the worker gets the
#     organization's notify.env, and starts without one; only the worker and
#     the page get the key for saved secrets, and the old key during a change.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"

guide="$root/docs/site/guides/apps/notifications.md"
compose="$root/apps/third-party/notify/compose.yaml"

# The yaml block right after the <!-- notify-labels --> line, as written.
snippet="$(awk '
  /^<!-- notify-labels -->$/ { marked = 1; next }
  marked && /^```yaml/      { inside = 1; next }
  inside && /^```$/         { exit }
  inside                    { print }
' "$guide")"
[[ -n "$snippet" ]] || fail "no yaml block after <!-- notify-labels --> in the guide"

labels="$(grep -v '^#' <<< "$snippet" | sed -e 's/^- //' -e 's/<app>/shop/g' -e 's/<port>/8080/g')"
assert_eq "0" "$(grep -c '<' <<< "$labels" || true)" "no placeholder left once <app> and <port> are filled in"

# Settings that must be there, whatever the app: written once each.
for want in \
  'notify-auth.forwardauth.authResponseHeaders=X-Notify-Token' \
  'notify-clean.headers.customrequestheaders.Cookie=' \
  'notify-clean.headers.customrequestheaders.Authorization=' \
  'notify-strip.stripprefix.prefixes=/api/notify' \
  'notify.service=notify-api@docker' \
  'notify.priority=200'; do
  assert_eq "1" "$(grep -c -- "$want\$" <<< "$labels")" "the snippet sets $want"
done

# Render the labels the way Compose does, on a stand-in backend service.
render_labels() {
  local file="$HARNESS_TMP/app-compose.yaml"
  {
    printf 'services:\n  backend:\n    image: example.invalid/shop\n    labels:\n'
    while IFS= read -r line; do printf '      - %s\n' "$line"; done <<< "$labels"
  } > "$file"
  env -i PATH="$PATH" HOME="$HOME" DOMAIN=example.test "$@" \
    docker compose -f "$file" config --format json 2>/dev/null \
    | yq -p json -o props '.services.backend.labels'
}

check_rendered() {
  local name="$1" host="$2" out
  out="$(render_labels "${@:3}")"
  assert_eq "traefik.http.routers.${name}-notify.rule = Host(\`${host}\`) && PathPrefix(\`/api/notify/v1/me\`)" \
    "$(grep "^traefik.http.routers.${name}-notify.rule = " <<< "$out")" \
    "$name: only /api/notify/v1/me on its own host"
  assert_contains "$out" "traefik.http.routers.${name}-notify.middlewares = ${name}-notify-auth,${name}-notify-clean,${name}-notify-strip" \
    "$name: the app is asked first, then the cookie and token are removed, then the prefix"
  assert_contains "$out" "traefik.http.middlewares.${name}-notify-auth.forwardauth.address = http://quarantine-${name}-backend:8080/api/auth/notify-token" \
    "$name: asks its own backend who is asking"
  assert_contains "$out" "traefik.http.middlewares.${name}-notify-auth.forwardauth.authResponseHeaders = X-Notify-Token" \
    "$name: only X-Notify-Token comes back from the app"
  assert_contains "$out" "traefik.http.middlewares.${name}-notify-clean.headers.customrequestheaders.Cookie = " \
    "$name: the cookie is removed"
  assert_contains "$out" "traefik.http.middlewares.${name}-notify-clean.headers.customrequestheaders.Authorization = " \
    "$name: the bearer token is removed"
  assert_eq "0" "$(grep -c -E '(Cookie|Authorization) = .+' <<< "$out" || true)" \
    "$name: the cleared headers are empty, not set to something"
}

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  check_rendered shop shop.example.test
  # A PR preview: every name is its own, so it asks the preview's backend,
  # which has no signing key.
  check_rendered pr-1-shop pr-1-shop.example.test SUBDOMAIN=pr-1-shop
  preview="$(render_labels SUBDOMAIN=pr-1-shop)"
  assert_eq "0" "$(grep -c -E '(routers|middlewares)\.shop-' <<< "$preview" || true)" \
    "a preview defines nothing under the app's own names"
else
  echo "  skip: docker compose not available, labels not rendered"
fi

# notify's own compose file.
assert_eq "notify-api notify-worker notify-admin oauth2-proxy-notify" \
  "$(yq '.services | keys | .[]' "$compose" | xargs)" "three containers of notify, and the login proxy"
assert_eq "notify notify notify notify" "$(yq '.services[].profiles[]' "$compose" | xargs)" "all behind the notify profile"
assert_eq "0" "$(yq '[.services[] | select(has("ports"))] | length' "$compose")" "no service publishes a port"
# routers_of <service>: the names of the Traefik routers its labels define.
routers_of() {
  SVC="$1" yq '.services[strenv(SVC)].labels // [] | .[]' "$compose" \
    | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u | xargs
}
# label_of <service> <label>: its value.
label_of() {
  SVC="$1" yq '.services[strenv(SVC)].labels[]' "$compose" | awk -v key="$2=" 'index($0, key) == 1 { print substr($0, length(key) + 1) }'
}
assert_eq "notify-unsubscribe" "$(routers_of notify-api)" "notify-api has one router of its own"
assert_eq "Host(\`notify.\${DOMAIN}\`) && PathPrefix(\`/v1/unsubscribe\`)" \
  "$(label_of notify-api traefik.http.routers.notify-unsubscribe.rule)" \
  "its only public route is /v1/unsubscribe"
assert_eq "" "$(yq '.services["notify-worker"].labels // [] | .[]' "$compose")" "the worker has no route"
assert_eq "edge db" "$(yq '.services["notify-worker"].networks[]' "$compose" | xargs)" \
  "the worker reaches the internet (Expo, the mail server) and the database"
assert_eq "api worker admin" "$(yq '.services[].environment.ROLE | select(. != null)' "$compose" | xargs)" "one image, three roles"
assert_eq "1" "$(yq '[.services[] | select(.environment.ROLE != null) | .image] | unique | length' "$compose")" \
  "the three run the same version"

# The admin page: only the login proxy leads to it from outside.
assert_eq "" "$(yq '.services["notify-admin"].labels // [] | .[]' "$compose")" "the page has no Traefik labels"
assert_eq "edge db" "$(yq '.services["notify-admin"].networks[]' "$compose" | xargs)" \
  "the page reaches Zitadel's keys and the database"
for setting in read_only tmpfs cap_drop security_opt mem_limit; do
  assert_eq "$(yq -o json ".services[\"notify-worker\"].${setting}" "$compose")" \
    "$(yq -o json ".services[\"notify-admin\"].${setting}" "$compose")" "the page has the worker's $setting"
done
assert_eq "3" "$(yq '.services["notify-admin"].environment.DATABASE_POOL_MAX' "$compose")" "the page's small pool"
oidc_of() { SVC="$1" yq -o json '.services[strenv(SVC)].environment | with_entries(select(.key | test("^OIDC_")))' "$compose"; }
assert_eq "$(oidc_of notify-api)" "$(oidc_of notify-admin)" \
  "the page checks logins with the same Zitadel client as notify-api"

# The login proxy.
proxy_env() { KEY="$1" yq '.services["oauth2-proxy-notify"].environment[strenv(KEY)]' "$compose"; }
assert_eq "oauth2-proxy-notify" "$(routers_of oauth2-proxy-notify)" "the proxy has one router"
assert_eq "Host(\`notify.\${DOMAIN}\`)" "$(label_of oauth2-proxy-notify traefik.http.routers.oauth2-proxy-notify.rule)" \
  "it takes the whole host"
# Traefik takes the matching router with the highest priority.
unsubscribe_priority="$(label_of notify-api traefik.http.routers.notify-unsubscribe.priority)"
proxy_priority="$(label_of oauth2-proxy-notify traefik.http.routers.oauth2-proxy-notify.priority)"
[[ "${proxy_priority:-0}" -gt 0 && "${unsubscribe_priority:-0}" -gt "${proxy_priority:-0}" ]] \
  || fail "/v1/unsubscribe must win from the proxy (priorities '$unsubscribe_priority' and '$proxy_priority')"
assert_eq "http://notify-admin:3000" "$(proxy_env OAUTH2_PROXY_UPSTREAMS)" "signed-in people go to the page"
assert_eq "true" "$(proxy_env OAUTH2_PROXY_PASS_AUTHORIZATION_HEADER)" "the page gets the ID token"
assert_eq "12h" "$(proxy_env OAUTH2_PROXY_COOKIE_EXPIRE)" "a session lasts 12 hours"
assert_eq "\${NOTIFY_COOKIE_SECRET}" "$(proxy_env OAUTH2_PROXY_COOKIE_SECRET)" \
  "its own cookie secret: changing it signs nobody out elsewhere"
assert_eq "openid email profile urn:zitadel:iam:org:projects:roles" "$(proxy_env OAUTH2_PROXY_SCOPE)" \
  "the login asks for the email and the roles"
assert_eq "\${OIDC_CLIENT_ID_NOTIFY}" "$(proxy_env OAUTH2_PROXY_CLIENT_ID)" "notify's own client"
assert_eq "[]" "$(yq -o json -I 0 '.services["oauth2-proxy-notify"].environment | keys | map(select(test("SKIP_AUTH|INSECURE")))' "$compose")" \
  "nothing skips the login"

# catalog.yaml: what the page needs.
notify_entry() { yq ".apps[] | select(.name == \"notify\") | $1" "$root/catalog.yaml"; }
assert_eq "notify:publish notify:admin" "$(notify_entry '.zitadel_roles[]' | xargs)" "the roles"
assert_eq "$(proxy_env OAUTH2_PROXY_REDIRECT_URL)" "$(notify_entry '.oidc_redirect_uris[]')" "Zitadel knows the proxy's callback"
assert_eq "hex32" "$(notify_entry '.generated_secrets[] | select(.key == "settings_key" and .env == "NOTIFY_SETTINGS_KEY") | .generator')" \
  "start makes the key for saved secrets"
# oauth2-proxy takes 16, 24 or 32 bytes, so not hex32, which is 64 letters.
assert_eq "alnum32" "$(notify_entry '.generated_secrets[] | select(.key == "cookie_secret" and .env == "NOTIFY_COOKIE_SECRET") | .generator')" \
  "start makes the proxy's cookie secret"
assert_eq "38" "$(notify_entry '.db_connection_limit')" "room for the page's connections"

# The worker signs the unsubscribe links in its emails, notify-api checks them.
assert_eq "\${NOTIFY_UNSUBSCRIBE_SECRET} \${NOTIFY_UNSUBSCRIBE_SECRET}" \
  "$(yq '.services["notify-api", "notify-worker"].environment.NOTIFY_UNSUBSCRIBE_SECRET' "$compose" | xargs)" \
  "both containers get the same unsubscribe secret"
assert_eq "https://notify.\${DOMAIN} https://notify.\${DOMAIN}" \
  "$(yq '.services["notify-worker", "notify-admin"].environment.NOTIFY_PUBLIC_URL' "$compose" | xargs)" \
  "the links go to the host of the public route, and the page takes changes from it"

# environments/<env>/apps/notify.env, decrypted by `quarantine start`, holds
# the Expo token. It is in the organization's repository, not next to this
# compose file, so the path starts at QUARANTINE_REPO, which the CLI exports.
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  org="$HARNESS_TMP/org"
  mkdir -p "$org/environments/dev/apps"
  # variable_of <service> <name>: what the container gets, or "none".
  variable_of() {
    env -i PATH="$PATH" HOME="$HOME" QUARANTINE_REPO="$org" QUARANTINE_ENV=dev \
      docker compose --env-file "$root/tests/fixtures/ci.env" --profile notify -f "$compose" config --format json 2>/dev/null \
      | yq -p json ".services[\"$1\"].environment | select(has(\"$2\")) | .$2" | grep . || echo none
  }
  services="notify-api notify-worker notify-admin oauth2-proxy-notify"
  # have <name>: the services that get the variable.
  have() {
    local svc
    for svc in $services; do
      [[ "$(variable_of "$svc" "$1")" == none ]] || printf '%s ' "$svc"
    done | xargs
  }
  assert_eq "none" "$(variable_of notify-worker NOTIFY_EXPO_ACCESS_TOKEN)" "with no notify.env the worker still starts, without a token"
  printf 'NOTIFY_EXPO_ACCESS_TOKEN=dummy-expo-token\n' > "$org/environments/dev/apps/notify.env"
  assert_eq "dummy-expo-token" "$(variable_of notify-worker NOTIFY_EXPO_ACCESS_TOKEN)" "the worker gets the Expo token from the organization's notify.env"
  assert_eq "notify-worker" "$(have NOTIFY_EXPO_ACCESS_TOKEN)" "nothing else, which never sends, gets it"

  # The key that encrypts what is saved on the page.
  assert_eq "notify-worker notify-admin" "$(have NOTIFY_SETTINGS_KEY)" "only the worker and the page get the key"
  assert_eq "$(variable_of notify-worker NOTIFY_SETTINGS_KEY)" "$(variable_of notify-admin NOTIFY_SETTINGS_KEY)" "the same key"
  # The old key: absent, not empty, unless the key is being changed.
  assert_eq "" "$(have NOTIFY_SETTINGS_KEY_PREVIOUS)" "no old key without a file for it"
  printf 'NOTIFY_SETTINGS_KEY_PREVIOUS=dummy-old-key\n' > "$org/environments/dev/apps/notify-previous-key.env"
  assert_eq "notify-worker notify-admin" "$(have NOTIFY_SETTINGS_KEY_PREVIOUS)" "both get the old key while it is changed"
  assert_eq "dummy-old-key" "$(variable_of notify-admin NOTIFY_SETTINGS_KEY_PREVIOUS)" "the old key itself"
fi
