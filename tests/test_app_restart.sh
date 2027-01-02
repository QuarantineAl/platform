#!/usr/bin/env bash
# Restarting an app, from the panel (app.restart) and by hand: which
# containers, and what is refused. docker is a fake that writes down its calls.
# shellcheck source=tests/panel_fakes.sh
source "$(dirname "$0")/panel_fakes.sh"

command -v sha256sum >/dev/null || { printf '#!/usr/bin/env bash\nshasum -a 256\n' > "$fakes/sha256sum"; chmod +x "$fakes/sha256sum"; }
export FIXTURE="$d/containers"
# `ps` with a service label prints that service's id, without one all ids.
cat > "$fakes/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$CALLS"
case "$1" in
  ps) if [[ "$*" == *compose.service=* ]]; then
        svc="$*"; svc="${svc##*compose.service=}"
        ! grep -q "\"service\":\"$svc\"" "$FIXTURE" || echo "id-$svc"
      else awk '{ print "id" NR }' "$FIXTURE"; fi ;;
  inspect) cat "$FIXTURE" ;;
  info) echo / ;;
  restart) exit "${FAKE_RESTART:-0}" ;;
esac
exit 0
FAKE
# `-n <file> true` is the environment's lock, `-n <fd>` the app's own.
cat > "$fakes/flock" <<'FAKE'
#!/usr/bin/env bash
[[ "${3:-}" != true || "${FAKE_ENV_BUSY:-}" != 1 ]] || exit 1
[[ "$1" != -n || "${3:-}" == true || "${FAKE_APP_BUSY:-}" != 1 ]]
FAKE
chmod +x "$fakes/flock"
mkdir -p "$repo/shop" "$repo/.quarantine-locks"; : > "$repo/.quarantine-locks/dev.lock"
printf 'services:\n  shop: {image: x}\n  shop-db: {image: x}\n  shop-migrate: {image: x}\n' > "$repo/shop/compose.yaml"
printf 'services:\n  wiki: {image: x}\n' > "$repo/shop/wiki.yaml"
printf 'services:\n  garage: {image: x}\n' > "$repo/shop/garage.yaml"
printf 'services:\n  panel: {image: x}\n' > "$repo/shop/panel.yaml"
printf 'apps:\n  - {name: wiki, compose_path: shop/wiki.yaml}\n  - {name: garage, compose_path: shop/garage.yaml}\n  - {name: panel, compose_path: shop/panel.yaml}\n' > "$repo/catalog.yaml"
printf 'apps:\n  - {name: shop, compose_path: shop/compose.yaml, needs_bucket: true}\n' > "$repo/catalog.org.yaml"
on() { printf 'apps:\n  - name: wiki\n  - name: garage\n  - name: panel\n  - name: shop\n    version: dev\n%s' "${1:-}" > "$repo/environments/dev/manifest.yaml"; }
c() { printf '{"service":"%s","oneoff":"False","state":"%s","health":"","exit_code":%s,"restart":"%s","started_at":"","finished_at":""}\n' "$1" "$2" "${3:-0}" "${4:-unless-stopped}" >> "$FIXTURE"; }
begin() {
  fresh; on; printf '%s\n' "${1:-manage}" > "$QUARANTINE_PANEL_DIR/access"; : > "$FIXTURE"
  c shop running; c shop-db exited 1; c shop-migrate exited 0 no; c wiki running; c garage running; c panel running; c traefik running
}
n=0
# ask <app> — the panel's request, each with an id of its own.
ask() {
  n=$((n + 1))
  printf '{"op":"app.restart","id":"0b6e2c1a-1111-4222-8333-%012d","expires_at":%s,"actor":"alice@example.com","args":{"app":"%s"}}\n' "$n$RANDOM" "$(( $(date +%s) + 600 ))" "$1" \
    | "$q" panel api 2>"$d/journal"
}
code() { yq -p json '.code // "ok"' <<<"$1"; }
restarted() { grep '^docker restart' "$CALLS"; }

begin
before="$(cat "$repo/environments/dev/manifest.yaml")"
assert_eq '{"ok":true,"result":{}}' "$(ask shop)" "the reply"
assert_eq "docker restart id-shop id-shop-db" "$(restarted)" "its own containers, also one that crashed, and not a job that is done"
assert_contains "$(grep 'compose.service=shop$' "$CALLS")" "label=com.docker.compose.project=quarantine-dev" "in this environment's project, never a preview's"
assert_contains "$(cat "$d/journal")" "panel change: app.restart shop: done" "the journal says so"
assert_eq "$before" "$(cat "$repo/environments/dev/manifest.yaml")" "the manifest stays as it is"

begin; assert_eq ok "$(code "$(ask wiki)")" "a tool"
begin; assert_eq ok "$(code "$(ask garage)")" "Garage too, which can't be turned off"

for app in panel traefik postgres signoz vpn nope; do
  begin; assert_eq locked "$(code "$(ask "$app")")" "$app is refused"
  assert_eq "" "$(restarted)" "$app: nothing was restarted"
done
begin; assert_eq bad_request "$(code "$(ask '../x')")" "not a name"
for level in view people; do
  begin "$level"; assert_eq not_allowed "$(code "$(ask shop)")" "level $level"
  assert_eq "" "$(restarted)" "level $level: nothing was restarted"
done
begin; on $'    stopped: true\n'
assert_eq changed "$(code "$(ask shop)")" "an app that is off"
assert_eq "" "$(restarted)" "it stays off"
begin; : > "$FIXTURE"; c traefik running
assert_eq no_containers "$(code "$(ask shop)")" "nothing there to restart"
begin; assert_eq busy "$(code "$(FAKE_ENV_BUSY=1 ask shop)")" "while a deploy runs"
assert_eq "" "$(restarted)" "busy: nothing was restarted"
begin; assert_eq busy "$(code "$(FAKE_APP_BUSY=1 ask shop)")" "while its own deploy starts it"
assert_eq "" "$(restarted)" "busy with a deploy: nothing was restarted"
begin; assert_eq unconfirmed "$(code "$(FAKE_RESTART=1 ask shop)")" "Docker failed: nobody can say what happened"

# By hand.
begin; out="$("$q" app restart shop 2>&1)" || fail "app restart: $out"
assert_eq "docker restart id-shop id-shop-db" "$(restarted)" "the same by hand"
begin; out="$("$q" app restart traefik 2>&1)" && fail "part of the platform"
assert_contains "$out" "part of the platform" "says why"
assert_fails "Docker failed" env FAKE_RESTART=1 "$q" app restart shop
assert_fails "no name" "$q" app restart
