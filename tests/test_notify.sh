# shellcheck shell=bash
# notify (catalog.yaml) and the labels an app adds so its people can read
# their notifications (docs/site/guides/apps/notifications.md):
#   - the labels, rendered for an app and for its PR preview: names follow
#     ${SUBDOMAIN}, only /api/notify/v1/me goes to notify, the app is asked
#     first, and the cookie and bearer token never reach notify;
#   - notify's own compose file: one public route, /v1/unsubscribe; only the
#     worker gets the organization's notify.env, and starts without one.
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
assert_eq "notify-api notify-worker" "$(yq '.services | keys | .[]' "$compose" | xargs)" "two services"
assert_eq "notify notify" "$(yq '.services[].profiles[]' "$compose" | xargs)" "both behind the notify profile"
assert_eq "notify-unsubscribe" \
  "$(yq '.services[].labels[]' "$compose" | sed -n 's/^traefik\.http\.routers\.\([^.]*\)\..*/\1/p' | sort -u | xargs)" \
  "one router of its own"
assert_eq "traefik.http.routers.notify-unsubscribe.rule=Host(\`notify.\${DOMAIN}\`) && PathPrefix(\`/v1/unsubscribe\`)" \
  "$(yq '.services["notify-api"].labels[] | select(test("routers.notify-unsubscribe.rule"))' "$compose")" \
  "its only public route is /v1/unsubscribe"
assert_eq "" "$(yq '.services["notify-worker"].labels // [] | .[]' "$compose")" "the worker has no route"
assert_eq "edge db" "$(yq '.services["notify-worker"].networks[]' "$compose" | xargs)" \
  "the worker reaches the internet (Expo, the mail server) and the database"
assert_eq "api worker" "$(yq '.services[].environment.ROLE' "$compose" | xargs)" "one image, two roles"

# The worker signs the unsubscribe links in its emails, notify-api checks them.
assert_eq "1" "$(yq '[.services[].environment.NOTIFY_UNSUBSCRIBE_SECRET] | unique | length' "$compose")" \
  "both containers get the same unsubscribe secret"
assert_eq "https://notify.\${DOMAIN}" "$(yq '.services["notify-worker"].environment.NOTIFY_PUBLIC_URL' "$compose")" \
  "the links go to the host of the public route"

# environments/<env>/apps/notify.env, decrypted by `quarantine start`, holds
# the Expo token. It is in the organization's repository, not next to this
# compose file, so the path starts at QUARANTINE_REPO, which the CLI exports.
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  org="$HARNESS_TMP/org"
  mkdir -p "$org/environments/dev/apps"
  # The token that <service> gets.
  token_of() {
    env -i PATH="$PATH" HOME="$HOME" QUARANTINE_REPO="$org" QUARANTINE_ENV=dev \
      docker compose --env-file "$root/tests/fixtures/ci.env" --profile notify -f "$compose" config --format json 2>/dev/null \
      | yq -p json ".services[\"$1\"].environment.NOTIFY_EXPO_ACCESS_TOKEN // \"none\""
  }
  assert_eq "none" "$(token_of notify-worker)" "with no notify.env the worker still starts, without a token"
  printf 'NOTIFY_EXPO_ACCESS_TOKEN=dummy-expo-token\n' > "$org/environments/dev/apps/notify.env"
  assert_eq "dummy-expo-token" "$(token_of notify-worker)" "the worker gets the Expo token from the organization's notify.env"
  assert_eq "none" "$(token_of notify-api)" "notify-api, which never sends, does not get it"
fi
