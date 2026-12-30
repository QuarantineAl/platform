# shellcheck shell=bash
# notify (catalog.yaml) and the labels an app adds so its people can read
# their notifications (docs/site/guides/apps/notifications.md):
#   - the labels, rendered for an app and for its PR preview: names follow
#     ${SUBDOMAIN}, only /api/notify/v1/me goes to notify, the app is asked
#     first, and the cookie and bearer token never reach notify;
#   - notify's own compose file: one public route, /v1/unsubscribe, and the
#     admin page behind its login proxy; apps and accounts are entered on
#     that page, so no container gets one from a variable or from notify.env;
#     only the worker and the page get the key for saved secrets, and the old
#     key during a change;
#   - the check for Uptime Kuma: the address in the guide, that Kuma reaches it
#     and nobody outside does without a login, and that it is no container's
#     health check;
#   - the steps of "Change the key" in the guide, stopped at every point;
#   - the command that empties notify's database, in "Move from 0.5.0".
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
# The check for Uptime Kuma is there since 0.8.0. 0.7.0 has no such address,
# and one before 0.6.0 would send nothing.
assert_eq "ghcr.io/quarantineal/notify:\${NOTIFY_VERSION:-0.8.0}" \
  "$(yq '[.services[] | select(.environment.ROLE != null) | .image] | unique | .[]' "$compose")" "the pinned version"
assert_eq "NOTIFY_VERSION=0.8.0" "$(grep '^NOTIFY_VERSION=' "$root/tests/fixtures/ci.env")" "CI renders the same version"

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
assert_eq "notify:publish notify:admin notify:member" "$(notify_entry '.zitadel_roles[]' | xargs)" "the roles"
assert_eq "$(proxy_env OAUTH2_PROXY_REDIRECT_URL)" "$(notify_entry '.oidc_redirect_uris[]')" "Zitadel knows the proxy's callback"
assert_eq "hex32" "$(notify_entry '.generated_secrets[] | select(.key == "settings_key" and .env == "NOTIFY_SETTINGS_KEY") | .generator')" \
  "start makes the key for saved secrets"
# oauth2-proxy takes 16, 24 or 32 bytes, so not hex32, which is 64 letters.
assert_eq "alnum32" "$(notify_entry '.generated_secrets[] | select(.key == "cookie_secret" and .env == "NOTIFY_COOKIE_SECRET") | .generator')" \
  "start makes the proxy's cookie secret"
assert_eq "38" "$(notify_entry '.db_connection_limit')" "room for the page's connections"
# What the three can hold at once: each pool, pg-boss (3 in the api and the
# page, 5 in the worker), one LISTEN in the api and one in the worker, and one
# for the check for Uptime Kuma.
pools="$(yq '[.services[].environment.DATABASE_POOL_MAX | select(. != null)] | .[]' "$compose" | paste -sd+ -)"
held=$((pools + 3 + 5 + 3 + 1 + 1 + 1))
[[ "$held" -lt "$(notify_entry '.db_connection_limit')" ]] \
  || fail "notify can hold $held connections, which leaves none to spare"

# The check for Uptime Kuma, on the page's container. The guide gives its
# address, and Kuma reaches it over a network they share. From outside only the
# login proxy leads to that container, and nothing skips the login (above).
page() { yq ".services[\"notify-admin\"].$1" "$compose"; }
check_url="http://$(page container_name):$(page environment.PORT)/health/channels"
assert_contains "$(cat "$guide")" "\`$check_url\`" "the guide gives the address of the check"
kuma="$root/apps/third-party/uptime-kuma/compose.yaml"
assert_contains " $(yq '.services["uptime-kuma"].networks[]' "$kuma" | xargs) " " edge " "Uptime Kuma is on edge"
assert_contains " $(page 'networks[]' | xargs) " " edge " "so is the page"
assert_eq "true true" "$(yq '.networks.edge.external' "$kuma" "$compose" | grep -v -- --- | xargs)" \
  "and both mean the same network"
# A stuck queue must not mark the page itself as broken.
assert_eq "$(yq -o json '.services["notify-api"].healthcheck.test' "$compose")" \
  "$(yq -o json '.services["notify-admin"].healthcheck.test' "$compose")" "the page's health check stays /v1/health"
assert_eq "0" "$(yq '.services[].healthcheck.test[]' "$compose" | grep -c 'health/channels' || true)" \
  "no container's health check is the check for Uptime Kuma"
# Every line the check can log has its row in the guide.
for said in \
  'No worker is there' \
  'Events are not put in the bell' \
  'Events failed for good' \
  'Pushes are not sent' \
  'Daily emails are not sent' \
  'Pushes were given up' \
  'Daily emails were given up' \
  'The secret of an account can not be opened' \
  'The numbers of the dashboard are not counted' \
  'The database does not answer' \
  'The check could not be made'; do
  assert_eq "1" "$(grep -c -F -- "| \`$said\` |" "$guide")" "the guide says what to do about: $said"
done
assert_eq "1" "$(grep -c -x -F -- 'docker logs quarantine-notify-admin 2>&1 | grep ChannelsHealth | tail -20' "$guide")" \
  "the guide says how to read the check's log"

# The guide's commands for a customer's person: the role given and taken away,
# and the id to enter on the page.
for want in \
  'quarantine user grant eva@example.com notify notify:member' \
  "quarantine user show eva@example.com --json | yq -p json '.user.userId'" \
  'quarantine user revoke eva@example.com notify notify:member'; do
  assert_eq "1" "$(grep -c -x -F -- "$want" "$guide")" "the guide says: $want"
done

# The worker signs the unsubscribe links in its emails, notify-api checks them.
assert_eq "\${NOTIFY_UNSUBSCRIBE_SECRET} \${NOTIFY_UNSUBSCRIBE_SECRET}" \
  "$(yq '.services["notify-api", "notify-worker"].environment.NOTIFY_UNSUBSCRIBE_SECRET' "$compose" | xargs)" \
  "both containers get the same unsubscribe secret"
assert_eq "https://notify.\${DOMAIN} https://notify.\${DOMAIN}" \
  "$(yq '.services["notify-worker", "notify-admin"].environment.NOTIFY_PUBLIC_URL' "$compose" | xargs)" \
  "the links go to the host of the public route, and the page takes changes from it"

# What Compose gives each container. environments/ is in the organization's
# repository, not next to this compose file, so the paths in it start at
# QUARANTINE_REPO, which the CLI exports.
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  org="$HARNESS_TMP/org"
  mkdir -p "$org/environments/dev/apps"
  # rendered: notify's compose file as Compose reads it.
  rendered() {
    env -i PATH="$PATH" HOME="$HOME" QUARANTINE_REPO="$org" QUARANTINE_ENV=dev \
      NOTIFY_PUBLISHERS=shop=1 NOTIFY_SMTP_SECURITY=starttls \
      docker compose --env-file "$root/tests/fixtures/ci.env" --profile notify -f "$compose" config --format json 2>/dev/null
  }
  # variable_of <service> <name>: what the container gets, or "none".
  variable_of() {
    rendered | yq -p json ".services[\"$1\"].environment | select(has(\"$2\")) | .$2" | grep . || echo none
  }
  # have <name>: the services that get the variable, also when it is empty.
  have() {
    rendered | KEY="$1" yq -p json '.services | to_entries | .[] | select(.value.environment | has(strenv(KEY))) | .key' | xargs
  }
  # An organization that ran 0.5.0 may still have these in settings.env and
  # notify.sops.env. Nothing reads them any more.
  printf '%s=dummy\n' NOTIFY_EXPO_ACCESS_TOKEN NOTIFY_SMTP_HOST NOTIFY_SMTP_PORT NOTIFY_SMTP_USER \
    NOTIFY_SMTP_PASSWORD NOTIFY_SMTP_FROM > "$org/environments/dev/apps/notify.env"
  for gone in NOTIFY_PUBLISHERS NOTIFY_EXPO_ACCESS_TOKEN NOTIFY_SMTP_HOST NOTIFY_SMTP_PORT NOTIFY_SMTP_USER \
    NOTIFY_SMTP_PASSWORD NOTIFY_SMTP_FROM; do
    assert_eq "" "$(have "$gone")" "no container gets $gone"
  done
  # Any value but "none" stops notify, and "none" is for tests.
  assert_eq "" "$(have NOTIFY_SMTP_SECURITY)" "no container gets NOTIFY_SMTP_SECURITY"
  # The worker does not start without these three.
  for needed in NOTIFY_PUBLIC_URL NOTIFY_UNSUBSCRIBE_SECRET NOTIFY_SETTINGS_KEY; do
    [[ "$(variable_of notify-worker "$needed")" != none ]] || fail "the worker has no $needed"
  done

  # The key that encrypts what is saved on the page.
  assert_eq "notify-admin notify-worker" "$(have NOTIFY_SETTINGS_KEY)" "only the worker and the page get the key"
  assert_eq "$(variable_of notify-worker NOTIFY_SETTINGS_KEY)" "$(variable_of notify-admin NOTIFY_SETTINGS_KEY)" "the same key"
  # The old key: absent, not empty, unless the key is being changed.
  assert_eq "" "$(have NOTIFY_SETTINGS_KEY_PREVIOUS)" "no old key without a file for it"
  printf 'NOTIFY_SETTINGS_KEY_PREVIOUS=dummy-old-key\n' > "$org/environments/dev/apps/notify-previous-key.env"
  assert_eq "notify-admin notify-worker" "$(have NOTIFY_SETTINGS_KEY_PREVIOUS)" "both get the old key while it is changed"
  assert_eq "dummy-old-key" "$(variable_of notify-admin NOTIFY_SETTINGS_KEY_PREVIOUS)" "the old key itself"
fi

# "Change the key" in the guide, run as written with the real sops, a
# throwaway age key, and stand-ins for docker and `quarantine start`. A lost
# key can't be brought back, so whatever stops halfway, the old one may only
# go once the saved secret is encrypted with the new one.
if command -v sops >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
  k="$HARNESS_TMP/keychange"
  mkdir -p "$k/bin" "$k/blocks" "$k/org/environments/dev"
  key_file="$k/age-dev.txt"
  age-keygen -o "$key_file" 2>/dev/null
  printf 'creation_rules:\n  - path_regex: environments/dev/.*\n    age: %s\n' "$(age-keygen -y "$key_file")" > "$k/org/.sops.yaml"
  for n in 1 2 3; do
    awk -v mark="<!-- notify-key-$n -->" '
      $0 == mark             { marked = 1; next }
      marked && /^```bash/   { inside = 1; next }
      inside && /^```$/      { exit }
      inside                 { print }
    ' "$guide" | sed -e "s#/opt/quarantine/org#$k/org#" -e "s#/opt/quarantine/keys/age-dev.txt#$key_file#" > "$k/blocks/$n"
    [[ -s "$k/blocks/$n" ]] || fail "no bash block after <!-- notify-key-$n --> in the guide"
  done
  secrets="$k/org/environments/dev/secrets.sops.yaml"
  previous="$k/org/environments/dev/apps/notify-previous-key.sops.env"
  real_sops="$(command -v sops)"
  export K="$k" REAL_SOPS="$real_sops" SECRETS="$secrets" PREVIOUS="$previous" KEY_FILE="$key_file"

  # sops, which fails when called with $STOP_AT.
  cat > "$k/bin/sops" <<'STUB'
#!/usr/bin/env bash
for arg in "$@"; do [[ "$arg" != "${STOP_AT:-}" ]] || exit 1; done
exec "$REAL_SOPS" "$@"
STUB
  # What the worker logs is in notify's service/src/accounts/accounts.service.ts
  # and main.ts. It says nothing about secrets when there is nothing to do.
  # start: a new key for CHANGEME, then the worker, then the page. $STOP_AT
  # stops it before one of these. "sealed" is the key the saved secret is
  # encrypted with; a starting worker encrypts it again if it can open it.
  # $WORKER: "cannot-encrypt", "cannot-look" (at any account) or "silent" (it
  # logs nothing).
  cat > "$k/bin/quarantine" <<'STUB'
#!/usr/bin/env bash
export SOPS_AGE_KEY_FILE="$KEY_FILE"
at='["apps"]["notify"]["settings_key"]'
[[ "${STOP_AT:-}" != new-key ]] || exit 1
key="$("$REAL_SOPS" -d --extract "$at" "$SECRETS")"
if [[ "$key" == CHANGEME* ]]; then
  key="new-key-$RANDOM-0123456789012345678901234567890"
  "$REAL_SOPS" --config "$K/org/.sops.yaml" --set "$at \"$key\"" "$SECRETS" || exit 1
fi
old=""
if [[ -e "$PREVIOUS" ]]; then
  old="$("$REAL_SOPS" -d --input-type dotenv --output-type dotenv "$PREVIOUS")" || exit 1
fi
# One that still runs with another key can't read what the first to start
# encrypts anew, and loses pushes.
for c in worker admin; do
  [[ ! -e "$K/$c.running" ]] || grep -qx "NOTIFY_SETTINGS_KEY=$key" "$K/$c.env" || echo "$c" >> "$K/mixed"
done
for c in worker admin; do
  [[ "${STOP_AT:-}" != "$c" ]] || exit 1
  : > "$K/$c.running"
  printf 'NOTIFY_SETTINGS_KEY=%s\n%s\n' "$key" "$old" > "$K/$c.env"
  [[ "$c" != worker ]] || docker restart quarantine-notify-worker
done
STUB
  cat > "$k/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  exec) # -i quarantine-notify-<name> sh -c <script>
    # shellcheck disable=SC2046
    exec env -i PATH="$PATH" $(cat "$K/${3#quarantine-notify-}.env") sh -c "$6" ;;
  restart)
    key="$(sed -n 's/^NOTIFY_SETTINGS_KEY=//p' "$K/worker.env")"
    old="$(sed -n 's/^NOTIFY_SETTINGS_KEY_PREVIOUS=//p' "$K/worker.env")"
    sealed="$(cat "$K/sealed")"
    up='Listening on :3000 as worker'
    if [[ "${WORKER:-}" == silent ]]; then
      up=""
    elif [[ "${WORKER:-}" == cannot-encrypt ]]; then
      echo 'The secret of account 7d1f could not be encrypted with the new key: timeout'
    elif [[ "${WORKER:-}" == cannot-look ]]; then
      echo 'Secrets of accounts could not be encrypted with the new key: timeout'
    elif [[ "$sealed" == "$key" ]]; then
      :
    elif [[ "$sealed" == "$old" ]]; then
      printf '%s' "$key" > "$K/sealed"; echo 'Encrypted 1 secret(s) of accounts again, with the current key'
    else
      echo 'Account 7d1f can not be read, so its secret keeps its old key. Enter it again on the page'
    fi > "$K/log"
    echo "$up" >> "$K/log" ;;
  stop) # $DOCKER_STOP: "fails", or "ignored" (it says yes, but one still runs).
    [[ "${DOCKER_STOP:-}" != fails ]] || exit 1
    for c in "${@:2}"; do
      [[ "${DOCKER_STOP:-}" == ignored && "$c" == *worker ]] || rm -f "$K/${c#quarantine-notify-}.running"
    done ;;
  inspect) # -f <what> <container>
    case "$3" in
      *Running*) [[ -e "$K/${4#quarantine-notify-}.running" ]] && echo true || echo false ;;
      *StartedAt*) echo "started-now" ;;
    esac ;;
  logs) # --since <when> <container>: only what this start logged counts.
    [[ "$2 $3" == "--since started-now" ]] || { echo "logs of earlier starts"; exit 0; }
    cat "$K/log" ;;
esac
STUB
  printf '#!/bin/sh\n' > "$k/bin/sleep"
  chmod +x "$k/bin/"*

  # block <n> [stop at]: what the reader sees.
  block() { STOP_AT="${2:-}" PATH="$k/bin:$PATH" bash "$k/blocks/$1" 2>&1 || true; }
  current_key() { SOPS_AGE_KEY_FILE="$key_file" "$real_sops" -d --extract '["apps"]["notify"]["settings_key"]' "$secrets"; }
  safe="It is safe to remove the old key"
  first="old-key-01234567890123456789012345678901234567890"

  # A server where the key was never changed.
  fresh() {
    rm -rf "$k/org/environments/dev/apps"
    printf 'apps:\n  notify:\n    settings_key: %s\n' "$first" > "$secrets"
    (cd "$k/org" && SOPS_AGE_KEY_FILE="$key_file" "$real_sops" --config .sops.yaml -e -i "$secrets")
    printf '%s' "$first" > "$k/sealed"
    rm -f "$k/mixed"
    touch "$k/worker.running" "$k/admin.running"
    printf 'NOTIFY_SETTINGS_KEY=%s\n' "$first" | tee "$k/worker.env" > "$k/admin.env"
  }

  # <block>:<where it stops>. "none": nothing stops.
  for stop in none 1:-e 1:--set 2:new-key 2:worker 2:admin; do
    fresh
    if [[ "$stop" == 1:* ]]; then
      block 1 "${stop#1:}" >/dev/null
      assert_eq "$first" "$(current_key)" "stop at $stop: the old key is still in use"
      if [[ -e "$previous" && ! -s "$previous" ]]; then fail "stop at $stop: an empty file for the old key stays"; fi
      # Going on by mistake.
      assert_eq "0" "$(block 2 | grep -c "$safe" || true)" "stop at $stop: step 2 does not call it safe"
    fi
    block 1 >/dev/null
    if [[ "$stop" == 2:* ]]; then
      assert_eq "0" "$(block 2 "${stop#2:}" | grep -c "$safe" || true)" "stop at $stop: step 2 does not call it safe"
      # Beginning again must not replace the old key that was kept.
      block 1 >/dev/null
    fi
    assert_contains "$(block 2)" "$safe" "stop at $stop: safe in the end"
    assert_eq "0" "$(grep -rlE 'old-key-0123' "$k/org" | grep -c . || true)" "stop at $stop: no plain key on disk"
    assert_eq "0" "$(find "$k/org/environments/dev/apps" -name '.*' -type f | grep -c . || true)" "stop at $stop: no temporary file left"
    block 3 >/dev/null
    [[ ! -e "$previous" ]] || fail "stop at $stop: step 3 removes the old key"
    [[ "$(current_key)" != "$first" ]] || fail "stop at $stop: the key was not changed"
    assert_eq "$(current_key)" "$(cat "$k/sealed")" "stop at $stop: the saved secret opens with the new key alone"
    assert_eq "Listening on :3000 as worker" "$(cat "$k/log")" "stop at $stop: the worker has nothing to complain about"
    [[ ! -e "$k/mixed" ]] || fail "stop at $stop: $(xargs < "$k/mixed") still ran with another key"
  done

  # One of the two can't be stopped: nothing starts with the new key.
  for how in fails ignored; do
    fresh
    block 1 >/dev/null
    assert_eq "0" "$(DOCKER_STOP=$how block 2 | grep -c "$safe" || true)" "stopping $how: not called safe"
    assert_eq "NOTIFY_SETTINGS_KEY=$first" "$(cat "$k/worker.env")" "stopping $how: the worker keeps running as it was"
  done

  # Everything starts, but the worker says that the old key must stay.
  fresh
  assert_eq "0" "$(block 1 | grep -c 'earlier change' || true)" "a first change is not called an earlier one"
  assert_eq "Keep the old key" "$(WORKER=cannot-encrypt block 2 | tail -1)" "not encrypted again: the old key must stay"
  assert_eq "Keep the old key" "$(WORKER=cannot-look block 2 | tail -1)" "no account was looked at: the old key must stay"
  assert_contains "$(WORKER=silent block 2)" "docker logs quarantine-notify-worker" "a silent worker: says where to look"
  assert_eq "0" "$(WORKER=silent block 2 | grep -c "$safe" || true)" "a silent worker: not called safe"
  assert_contains "$(block 1)" "earlier change" "step 1 says that it goes on with an unfinished change"
  # A kept key that is not the one the secret was encrypted with.
  fresh
  block 1 >/dev/null
  printf 'NOTIFY_SETTINGS_KEY_PREVIOUS=wrong-key-0123456789012345678901234567890\n' \
    | (cd "$k/org" && "$real_sops" --config .sops.yaml -e --input-type dotenv --output-type dotenv \
      --filename-override "$previous" /dev/stdin) > "$k/wrong"
  mv "$k/wrong" "$previous"
  assert_eq "Keep the old key" "$(block 2 | tail -1)" "a wrong old key: nothing may be removed"
else
  echo "  skip: sops or age not available, the key change not run"
fi

# "Move from 0.5.0" in the guide: the command that empties the database, as
# written, with a stand-in for docker that writes down its calls.
m="$HARNESS_TMP/empty"
mkdir -p "$m/bin"
awk '
  $0 == "<!-- notify-empty -->" { marked = 1; next }
  marked && /^```bash/          { inside = 1; next }
  inside && /^```$/             { exit }
  inside                        { print }
' "$guide" > "$m/block"
[[ -s "$m/block" ]] || fail "no bash block after <!-- notify-empty --> in the guide"
cat > "$m/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS"
[[ "$1" != "${STOP_AT:-}" ]]
STUB
chmod +x "$m/bin/docker"
# empty [stop at]: the calls it makes.
empty() {
  : > "$m/calls"
  CALLS="$m/calls" STOP_AT="${1:-}" PATH="$m/bin:$PATH" bash "$m/block" >/dev/null 2>&1 || true
  cat "$m/calls"
}
stopped="stop quarantine-notify-api quarantine-notify-worker quarantine-notify-admin"
assert_eq "$stopped
exec quarantine-postgres psql -U postgres -v ON_ERROR_STOP=1 -c DROP DATABASE IF EXISTS notify WITH (FORCE)" \
  "$(empty)" "stops notify, then drops the one database called notify"
assert_eq "$stopped" "$(empty stop)" "notify could not be stopped: nothing is dropped"
