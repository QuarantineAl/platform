#!/usr/bin/env bash
# An app with `stopped: true` in the manifest is off and stays there. `start`
# stops it and sets nothing up for it. docker and the provisioners are stubs.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
source "$root/lib/common.sh"
eval "$(sed -n '/^profile_services() {/,/^}/p; /^reconcile_apps() {/,/^}/p' "$root/bin/quarantine")"
declare -F reconcile_apps >/dev/null || fail "reconcile_apps not found in bin/quarantine"

export QUARANTINE_CORE="$base/core" CALLS="$base/calls"
mkdir -p "$QUARANTINE_CORE/provisioners"
for p in postgres garage zitadel; do
  printf '#!/usr/bin/env bash\necho "%s ${@: -1}" >> "$CALLS"\n' "$p" > "$QUARANTINE_CORE/provisioners/$p.sh"
  chmod +x "$QUARANTINE_CORE/provisioners/$p.sh"
done
log() { echo "log $*" >> "$CALLS"; }
catalog_names() { printf '%s\n' shop wiki files garage; }
catalog_field() {
  case "$1 $2" in "shop needs_db"|"wiki needs_db"|"shop needs_oidc"|"files needs_bucket") echo true ;; *) echo false ;; esac
}
secrets_decrypt_to_tmpfs() { mktemp "$base/plain.XXXXXX"; }
generate_env_file() { :; }
shred_file() { rm -f "$1"; }
wait_healthy() { :; }
stop_removed_services() { :; }
qcompose() {
  shift # env
  local args="$*" name
  if [[ "$args" == *"config --services" ]]; then
    echo traefik
    for name in shop wiki files garage; do [[ "$args" != *"--profile $name "* ]] || echo "$name"; done
  elif [[ "$args" == *" ps -q "* ]]; then echo id1
  else echo "compose $args" >> "$CALLS"; fi
}
manifest="$base/manifest.yaml"

printf 'apps:\n  - {name: shop, version: dev, stopped: true}\n  - {name: wiki}\n' > "$manifest"
: > "$CALLS"
( reconcile_apps "$base" dev "$manifest" plain ) || fail "start with a stopped app fails"
did="$(cat "$CALLS")"
assert_contains "$did" "compose --profile wiki up -d traefik wiki" "only the other app is started"
assert_contains "$did" "postgres wiki" "the other app is set up"
[[ "$did" != *"postgres shop"* && "$did" != *"zitadel shop"* ]] || fail "nothing is set up for a stopped app: $did"
assert_contains "$did" "compose --profile shop stop shop" "a stopped app is stopped"
assert_contains "$did" "stopping 'shop' (turned off in the manifest)" "and the log says why"
assert_contains "$did" "stopping 'garage' (no longer in manifest)" "an app that left the manifest has its own words"

# A stopped app needs no Garage, and a Garage that is stopped is not there.
printf 'apps:\n  - {name: files, stopped: true}\n' > "$manifest"
: > "$CALLS"
( reconcile_apps "$base" dev "$manifest" plain ) || fail "a stopped app must not ask for Garage"
printf 'apps:\n  - {name: files}\n  - {name: garage, stopped: true}\n' > "$manifest"
out="$( (reconcile_apps "$base" dev "$manifest" plain) 2>&1)" && fail "an app with files needs a Garage that is on"
assert_contains "$out" "garage" "says so"

printf 'apps: [\n' > "$base/broken.yaml"
out="$( (app_stopped "$base/broken.yaml" shop; echo went on) 2>&1)" && fail "a broken manifest must not look like a stopped app"
[[ "$out" != *"went on"* ]] || fail "it must stop there: $out"

printf 'apps:\n  - {name: shop, stopped: false}\n' > "$manifest"
app_stopped "$manifest" shop && fail "stopped: false is on"
app_stopped "$manifest" nope && fail "an app that is not there is not stopped"

# `quarantine app stop` and `app start` write the line.
repo="$(mk_repo)"
mkdir -p "$repo/bin" "$repo/lib"
cp "$root/bin/quarantine" "$repo/bin/"; cp "$root"/lib/*.sh "$repo/lib/"
printf 'apps:\n  - {name: shop, compose_path: shop.yaml}\n  - {name: wiki, compose_path: wiki.yaml}\n' > "$repo/catalog.yaml"
manifest="$repo/environments/dev/manifest.yaml"
printf 'apps:\n  - name: shop # ours\n    version: dev\n' > "$manifest"
export TMPDIR="$base" QUARANTINE_CONFIG_FILE="$base/quarantine.yaml"
printf 'repo: %s\nenv: dev\ndomain: example.test\nemail: ops@example.test\n' "$repo" > "$QUARANTINE_CONFIG_FILE"
unset QUARANTINE_CORE QUARANTINE_REPO QUARANTINE_ENV
q="$repo/bin/quarantine"
before="$(cat "$manifest")"
out="$("$q" app stop shop 2>&1)" || fail "app stop: $out"
assert_eq "dev true" "$(yq '.apps[0] | .version + " " + (.stopped | tostring)' "$manifest")" "the entry stays, with one new line"
assert_contains "$out" "quarantine start" "says what comes next"
"$q" app stop shop >/dev/null 2>&1 || fail "twice is fine"
assert_contains "$("$q" app add shop 2>&1)" "app start shop" "app add says that it stays off"
"$q" app start shop >/dev/null 2>&1 || fail "app start fails"
assert_eq "$before" "$(cat "$manifest")" "and then the file is as it was"
assert_fails "an app that is not in the manifest can't be stopped" "$q" app stop wiki
assert_fails "nor started" "$q" app start wiki
assert_fails "a bad name" "$q" app stop 'a"b'
assert_fails "no name" "$q" app stop
