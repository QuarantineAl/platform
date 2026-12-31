#!/usr/bin/env bash
# Tests for secrets from the panel (lib/sealed.sh, and `quarantine change
# secret`): with real age and sops, and a bare repository for GitHub.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export TMPDIR="$base" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 QUARANTINE_IN_CONTAINER=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
unset QUARANTINE_CATALOG_FILE QUARANTINE_REPO GITHUB_ACTIONS SOPS_AGE_KEY_FILE
g() { git -c init.defaultBranch=main "$@" >/dev/null 2>&1; }

export QUARANTINE_KEYS_DIR="$base/keys"; mkdir "$QUARANTINE_KEYS_DIR"
age-keygen -o "$QUARANTINE_KEYS_DIR/age-dev.txt" 2>/dev/null; age-keygen -o "$base/thief" 2>/dev/null
pub="$(age-keygen -y "$QUARANTINE_KEYS_DIR/age-dev.txt")"; thief="$(age-keygen -y "$base/thief")"
A=environments/dev/apps/shop.sops.env
encrypt() { sops --config "$1/.sops.yaml" -e --input-type "$3" --output-type "$3" --filename-override "$2" /dev/stdin; }

n=0
fresh() {
  n=$((n + 1)); w="$base/w$n"; l="$w/laptop"; mkdir -p "$l/environments/dev" "$w/panel"
  g init "$l"
  printf 'schema: 1\n' > "$l/quarantine.yaml"
  printf 'creation_rules:\n  - path_regex: environments/dev/.*\n    age: %s\n' "$pub" > "$l/.sops.yaml"
  printf 'apps:\n  - name: shop\n    compose_path: shop.yaml\n    settings:\n      - {env: SHOP_NAME, title: Name, type: text}\n      - {env: SHOP_KEY, title: Payment key, type: secret}\n      - {env: SHOP_MAIL, title: Mail password, type: secret}\n' > "$l/catalog.org.yaml"
  printf 'services:\n  shop:\n    image: busybox\n    profiles: [shop]\n    env_file:\n      - path: ./environments/${QUARANTINE_ENV}/apps/shop.env\n        required: false\n' > "$l/shop.yaml"
  printf 'apps:\n  - name: shop\n    version: dev\n' > "$l/environments/dev/manifest.yaml"
  printf 'a: 1\n' | encrypt "$l" environments/dev/secrets.sops.yaml yaml > "$l/environments/dev/secrets.sops.yaml"
  "$@"
  g -C "$l" add -A; g -C "$l" commit -m first
  g clone --bare "$l" "$w/origin.git"
  g -C "$l" remote add origin "$w/origin.git"; g -C "$l" fetch
  g clone "$w/origin.git" "$w/org"
  # As actions/checkout makes it: without what came before.
  g clone --depth 1 "file://$w/origin.git" "$w/ci"
  printf 'org: %s\nenv: dev\ndomain: example.test\nemail: a@example.test\n' "$w/org" > "$w/server.yaml"
  export QUARANTINE_CONFIG_FILE="$w/server.yaml" QUARANTINE_PANEL_DIR="$w/panel"
  echo manage > "$w/panel/access"
}
with_file() { mkdir -p "$l/environments/dev/apps"; printf '# ours\nSHOP_KEY=old\nOTHER=stays $X\n' | encrypt "$l" "$A" dotenv > "$l/$A"; }
push() { g -C "$l" pull --ff-only origin main; "$@"; g -C "$l" add -A; g -C "$l" commit -m other; g -C "$l" push origin HEAD:main; }

# seal <KEY> <value> [yq that changes the payload]
seal() {
  KEY="$1" VALUE="$2" yq -n -o json -I0 '{"app": "shop", "key": strenv(KEY), "environment": "dev", "at": '"${AT:-$(date +%s)}"', "value": strenv(VALUE)} | '"${3:-.}" | age -r "${TO:-$pub}" | base64 | tr -d '\n'
}
data() { printf '{"key":"%s","sealed":"%s"}' "$1" "$2"; }
change() { "$root/bin/quarantine" change "$@" 2>&1; }
allow() { change allow secret "${APP:-shop}" --asked-at "$(date +%s)" --data "$1"; }
prepare() { rm -rf "$w/new"; change prepare secret shop "$w/new" --data "$1"; }
id=0
write() { # <action> <data>; prints the commit
  id=$((id + 1)); ID="$(printf '%08d-7f0a-4c1e-9d55-0123456789ab' "$id")"
  QUARANTINE_CONFIG_FILE=/nonexistent QUARANTINE_KEYS_DIR=/nonexistent GITHUB_ACTIONS=true "$root/bin/quarantine" change write --org "$w/ci" --env dev --change-id "$ID" --prepared "$w/new" --data "$2" "$1" shop 2>"$base/err"
}
said() { cat "$base/err"; }
main() { git -C "$w/origin.git" show "main:$1"; }
tip() { git -C "$w/origin.git" rev-parse main; }
decrypted() { main "$A" > "$base/now.env"; SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" sops -d --input-type dotenv --output-type dotenv "$base/now.env"; }

test_allow() {
  local out
  fresh
  out="$(allow "$(data SHOP_KEY "$(seal SHOP_KEY 's3cr3t $x')")")" || fail "allowed: $out"
  push sed -i.bak 's/shop\.env/shop${QUARANTINE_PREVIEW:+-preview}.env/' "$l/shop.yaml"; g -C "$w/org" pull
  out="$(allow "$(data SHOP_KEY "$(seal SHOP_KEY x)")")" || fail "an app with previews loads it too: $out"
  no() { # <why> <expected words> <data>
    out="$(allow "$3")" && fail "$1 must be refused"
    assert_contains "$out" "$2" "$1"
    [[ "$out" != *hunter2* ]] || fail "$1: the value is printed"
  }
  no "another app" "for something else" "$(data SHOP_KEY "$(seal SHOP_KEY hunter2 '.app = "blog"')")"
  no "another secret" "for something else" "$(data SHOP_KEY "$(seal SHOP_MAIL hunter2)")"
  no "another server" "for something else" "$(data SHOP_KEY "$(seal SHOP_KEY hunter2 '.environment = "prod"')")"
  no "an old one" "15 minutes ago" "$(data SHOP_KEY "$(AT=$(( $(date +%s) - 1000 )) seal SHOP_KEY hunter2)")"
  no "for another key" "can't be opened" "$(data SHOP_KEY "$(TO="$thief" seal SHOP_KEY hunter2)")"
  no "not a secret" "is not a secret" "$(data SHOP_NAME "$(seal SHOP_NAME hunter2)")"
  no "not declared" "doesn't declare" "$(data SHOP_X "$(seal SHOP_X hunter2)")"
  no "an empty one" "can't be saved" "$(data SHOP_KEY "$(seal SHOP_KEY '')")"
  no 'a typed \n' "can't be saved" "$(data SHOP_KEY "$(seal SHOP_KEY 'hunter2\nx')")"
  no "a number" "can't be read" "$(data SHOP_KEY "$(seal SHOP_KEY hunter2 '.value = 5')")"
  no "not sealed" "can't be read" "$(data SHOP_KEY 'hunter2!')"
  no "nothing" "can't be read" '{}'
  no "more" "can't be read" '{"key":"SHOP_KEY","sealed":"aa","x":1}'
  out="$(APP=postgres allow "$(data SHOP_KEY aa)")" && fail "only apps have secrets"
  push sed -i.bak '/env_file/,$d' "$l/shop.yaml"; g -C "$w/org" pull
  no "an app that doesn't load the file" 'path: ../../../environments/${QUARANTINE_ENV}/apps/shop.env' "$(data SHOP_KEY "$(seal SHOP_KEY hunter2)")"
}

test_replace() {
  local d before old
  fresh with_file; before="$(main "$A")"
  d="$(data SHOP_KEY "$(seal SHOP_KEY $'new ${X} #1 "q" \'s\' a=b é\nline 2\n')")"
  prepare "$d" >/dev/null || fail "prepare"
  assert_eq "$before" "$(cat "$w/org/$A")" "the server's own file is left alone"
  write secret "$d" >/dev/null || fail "$(said)"
  assert_eq $'# ours\nSHOP_KEY=new ${X} #1 "q" \'s\' a=b é\\nline 2\\n\nOTHER=stays $X' "$(decrypted)" "the new value, and the rest as it was"
  assert_eq "Set the secret SHOP_KEY of shop on dev" "$(git -C "$w/origin.git" log -1 --format=%s main)" "the commit"
  assert_eq 1 "$(git -C "$w/origin.git" show --numstat --format= main | wc -l | tr -d ' ')" "one file"
  g -C "$w/org" pull
  assert_eq 'SHOP_KEY true SHOP_MAIL false' "$(printf '%s\n' '{"op":"settings.get","args":{"app":"shop"}}' | "$root/bin/quarantine" panel api 2>/dev/null | yq -p json '.result.secrets | map(.key + " " + (.set | tostring)) | join(" ")')" "says which are set, and no value"

  push yq -i 'del(.apps[].settings[] | select(.type != "secret"))' "$l/catalog.org.yaml"; g -C "$w/org" pull
  assert_eq '[]' "$(printf '%s\n' '{"op":"settings.get","args":{"app":"shop"}}' | "$root/bin/quarantine" panel api 2>/dev/null | yq -p json -o json -I0 '.result.settings')" "only secrets: no settings"

  # Undo: the file from before, as long as nobody changed it.
  old="$ID"
  push touch "$l/x"
  write secret-undo '{"key":"SHOP_KEY","change":"'"$old"'"}' >/dev/null || fail "undo: $(said)"
  assert_eq "$before" "$(main "$A")" "the file from before"
  before="$(tip)"
  write secret-undo '{"key":"SHOP_KEY","change":"'"$old"'"}' >/dev/null || fail "again: $(said)"
  assert_eq "$before" "$(tip)" "again: nothing to do"
  write secret-undo '{"key":"SHOP_KEY","change":"00000099-7f0a-4c1e-9d55-0123456789ab"}' >/dev/null && fail "nobody made that change"
  assert_contains "$(said)" "is not in git" "says so"
}

test_first_one() {
  local d first
  fresh
  d="$(data SHOP_KEY "$(seal SHOP_KEY one)")"
  prepare "$d" >/dev/null || fail prepare; write secret "$d" >/dev/null || fail "$(said)"; first="$ID"
  assert_eq "SHOP_KEY=one" "$(decrypted)" "a new file"
  d="$(data SHOP_MAIL "$(seal SHOP_MAIL two)")"
  prepare "$d" >/dev/null || fail prepare; write secret "$d" >/dev/null || fail "$(said)"
  assert_eq $'SHOP_KEY=one\nSHOP_MAIL=two' "$(decrypted)" "and a second one in it"
  write secret-undo '{"key":"SHOP_KEY","change":"'"$first"'"}' >/dev/null && fail "the file changed since"
  assert_contains "$(said)" "changed since" "says so"
}

test_undo_first_one() {
  local d
  fresh
  d="$(data SHOP_KEY "$(seal SHOP_KEY one)")"
  prepare "$d" >/dev/null || fail prepare; write secret "$d" >/dev/null || fail "$(said)"
  write secret-undo '{"key":"SHOP_KEY","change":"'"$ID"'"}' >/dev/null || fail "undo: $(said)"
  main "$A" >/dev/null 2>&1 && fail "the file is gone again"
  assert_eq "Put back the secret SHOP_KEY of shop on dev" "$(git -C "$w/origin.git" log -1 --format=%s main)" "the commit"
}

# What the server hands over is not trusted: only the asked line may differ.
test_write_refuses() {
  local before d f
  fresh with_file; before="$(tip)"
  d="$(data SHOP_KEY "$(seal SHOP_KEY new)")"
  prepare "$d" >/dev/null || fail prepare
  f="$w/new/app.sops.env"; cp "$f" "$w/good"
  no() { # <why> <expected words>; the file is $f
    write secret "$d" >/dev/null && fail "$1 must be refused"
    assert_contains "$(said)" "$2" "$1"
    assert_eq "$before" "$(tip)" "$1: nothing committed"
    [[ "$(said)" != *hunter2* ]] || fail "$1: the value is printed"
    cp "$w/good" "$f"
  }
  sed -i.bak 's/^SHOP_KEY=.*/SHOP_KEY=hunter2/' "$f"; no "a plain value" "not encrypted"
  sed -i.bak 's/^SHOP_KEY=.*/&hunter2/' "$f"; no "a plain end" "not encrypted"
  sed -i.bak '/^OTHER=/d' "$f"; no "a line less" "something else"
  { cat "$w/good"; echo X=hunter2; } > "$f"; no "a line more" "something else"
  { cat "$w/good"; grep ^SHOP_KEY= "$w/good"; } > "$f"; no "twice" "not encrypted"
  sed -i.bak "s/^\\(sops_age__list_0__map_recipient=\\).*/\\1$thief/" "$f"; no "another recipient" "something else"
  rm "$f"; no "nothing" "no new secrets file"
  push eval 'sed -i.bak "s/^OTHER=.*//" "$l/$A"'; before="$(tip)"; no "a file changed in git meanwhile" "something else"
  fresh; before="$(tip)"
  prepare "$d" >/dev/null || fail prepare; f="$w/new/app.sops.env"; cp "$f" "$w/good"
  sed -i.bak "s/^\\(sops_age__list_0__map_recipient=\\).*/\\1$thief/" "$f"; no "a first one for someone else" "for someone else"
  { cat "$w/good"; echo sops_pgp__list_0__map_fp=x; } > "$f"; no "a first one with another kind of key" "something else"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do [[ -n "${ONLY:-}" && "$t" != "$ONLY" ]] || "$t"; done
