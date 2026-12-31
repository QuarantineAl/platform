#!/usr/bin/env bash
# Declared settings (lib/settings.sh): what may be declared, which values fit,
# and reading them.
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
for lib in common catalog envfile settings; do source "$root/lib/$lib.sh"; done
set -o pipefail # as in bin/quarantine
export QUARANTINE_CORE="$root" QUARANTINE_REPO="$HARNESS_TMP/org" QUARANTINE_ENV=dev
env_dir="$QUARANTINE_REPO/environments/dev"
mkdir -p "$env_dir"
printf 'apps:\n  - name: shop\n' > "$env_dir/manifest.yaml"
: > "$env_dir/settings.env"

# org <settings as yaml, indented by 6> — the catalog with one own app.
org() {
  unset QUARANTINE_CATALOG_FILE
  { printf 'apps:\n  - name: shop\n    compose_path: shop.yaml\n    needs_oidc: true\n    settings:\n'; cat; } > "$QUARANTINE_REPO/catalog.org.yaml"
}
get() { yq -p json -r "$2" <<<"$1"; }
declared() { (settings_check_declared) 2>&1; }

org <<'Y'
      - {env: SHOP_LIMIT, title: Invoices a day, help: More wait., type: number, default: 100, min: 1, max: 1000}
      - {env: SHOP_SPACE, title: Space, type: size, default: 1GB, min: 512MB, max: 4GB}
      - {env: SHOP_MODE, title: Mode, type: choice, default: 0, options: [{value: 0, title: No limit}, 30s]}
      - {env: SHOP_NEWS, title: News, type: switch, default: false, restarts: true}
      - {env: SHOP_NAME, title: Name, type: text}
      - {env: SHOP_KEY, title: Key, type: secret}
Y
out="$(declared)" || fail "a good list: $out"
list="$(settings_of shop)"
assert_eq "SHOP_LIMIT number 100 1 1000 false" "$(get "$list" '.[0] | [.key, .type, .default, .min, .max, .restarts] | join(" ")')" "a number"
assert_eq "0=No limit 30s=30s" "$(get "$list" '[.[2].options[] | .value + "=" + .title] | join(" ")')" "options, with and without a title"
assert_eq "true" "$(get "$list" '.[3].restarts')" "restarts"
assert_eq "[]" "$(settings_of n8n)" "an app without any"
(settings_of nothere) >/dev/null 2>&1 && fail "an app nobody knows"

one() { KEY="$1" yq -p json -o json -I0 '.[] | select(.key == strenv(KEY))' <<<"$list"; }
fits() { local why; why="$(setting_misfit "$(one "$1")" "$2")"; [[ -z "$why" ]] || fail "$1 must take '$2': $why"; }
misfits() { [[ -n "$(setting_misfit "$(one "$1")" "$2")" ]] || fail "$1 must refuse '$2'"; }
for v in 1 1000; do fits SHOP_LIMIT "$v"; done
for v in 0 1001 12.5 '' abc 1e3 007 '1 ' 0x10 '1;2' '-1' '${X}'; do misfits SHOP_LIMIT "$v"; done
# 1g and 512m: written by hand before there was a page. An undo puts that back.
for v in 512MB 1GB 4GB 4096MB 1g 512m 2G; do fits SHOP_SPACE "$v"; done
for v in 511MB 5GB 511m 5g 0MB 1024 '' '1 GB' 1TB; do misfits SHOP_SPACE "$v"; done
for v in 0 30s 30S; do fits SHOP_MODE "$v"; done
for v in 1 '' 30X '*' '3*'; do misfits SHOP_MODE "$v"; done
for v in true false; do fits SHOP_NEWS "$v"; done
for v in yes 1 '' True; do misfits SHOP_NEWS "$v"; done
for v in 'QualiSoft Ltd' 'a=b' true 007 'ë 😀' '' "$(printf 'a%.0s' {1..500})"; do fits SHOP_NAME "$v"; done
for v in 'a${B}' 'a$B' 'a"b' "a'b" 'a\b' 'a`b' 'a #b' '#' ' a' 'a ' $'a\nb' $'a\tb' $'a\rb' "$(printf 'a%.0s' {1..501})"; do misfits SHOP_NAME "$v"; done
misfits SHOP_KEY abc

# What must not be declared.
bad() { org; out="$(declared)" && fail "$1 must be refused"; assert_contains "$out" "$1" "says why"; }
bad "is set by the platform" <<< '      - {env: OIDC_CLIENT_SECRET_SHOP, title: x, type: text}'
bad "is set by the platform" <<< '      - {env: DOMAIN, title: x, type: text}'
bad "belongs to the platform" <<< '      - {env: POSTGRES_MEM_LIMIT, title: x, type: size}'
bad "is not a setting's name" <<< '      - {env: shop limit, title: x, type: text}'
bad "belongs to the platform" <<< '      - {manifest: observability, title: x, type: switch}'
bad "unknown type" <<< '      - {env: SHOP_A, title: x, type: password}'
bad "has no title" <<< '      - {env: SHOP_A, type: text}'
bad "has no options" <<< '      - {env: SHOP_A, title: x, type: choice}'
bad "its default" <<< '      - {env: SHOP_A, title: x, type: number, default: 5, max: 4}'
bad "its default" <<< "      - {env: SHOP_A, title: x, type: text, default: 'a#b'}"
bad "has a default" <<< '      - {env: SHOP_A, title: x, type: secret, default: hunter2}'
bad "declared twice" <<< $'      - {env: SHOP_A, title: x, type: text}\n      - {env: SHOP_A, title: y, type: text}'
bad "min or max" <<< '      - {env: SHOP_A, title: x, type: size, min: lots}'

# The platform's own.
org <<< '      - {env: SHOP_NAME, title: Name, type: text}'
out="$(declared)" || fail "the platform's own list: $out"
assert_eq "POSTGRES_MAX_CONNECTIONS POSTGRES_APP_CONNECTION_LIMIT POSTGRES_APP_STATEMENT_TIMEOUT POSTGRES_MEM_LIMIT POSTGRES_SHARED_BUFFERS" \
  "$(get "$(settings_of postgres)" '[.[].key] | join(" ")')" "Postgres"
assert_eq "100" "$(get "$(settings_of postgres)" '.[0].default')" "its defaults come from defaults.env"
for app in traefik zitadel signoz panel; do [[ "$(settings_of "$app")" != '[]' ]] || fail "$app has settings"; done

# Reading.
printf '# ours\nPOSTGRES_MAX_CONNECTIONS=200\nPOSTGRES_MEM_LIMIT="2g"\n' > "$env_dir/settings.env"
now="$(settings_now postgres)"
assert_eq '["200",null,null,"\"2g\"",null]' "$(yq -p json -o json -I0 '[.[].value]' <<<"$now")" "a line, none, and one written by hand as it is"
assert_eq '[null]' "$(settings_now signoz | yq -p json -o json -I0 '[.[].value]')" "a switch of the manifest that is not there"
echo 'traefik_logs: true' >> "$env_dir/manifest.yaml"
assert_eq '["true"]' "$(settings_now signoz | yq -p json -o json -I0 '[.[].value]')" "and one that is"
org <<< '      - {env: SHOP_KEY, title: Key, type: secret}'
echo 'SHOP_KEY=hunter2' >> "$env_dir/settings.env"
assert_eq "[]" "$(settings_now shop)" "a secret is not a setting to read"

# Writing.
f="$env_dir/settings.env"
printf '# ours\nA=1\nAB=2\n# end\nA=3\n' > "$f"
settings_unset "$f" A
assert_eq $'# ours\nAB=2\n# end' "$(cat "$f")" "only that key's lines go"
settings_unset "$f" NOT_THERE
assert_eq $'# ours\nAB=2\n# end' "$(cat "$f")" "not there: nothing changes"
