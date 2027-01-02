#!/usr/bin/env bash
# Tests for `quarantine change` (lib/change.sh): what a panel may change, the
# commit that does it, and saving the secrets a server generated. A bare
# repository stands in for GitHub, and a fake docker knows which images exist.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export TMPDIR="$base" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 QUARANTINE_IN_CONTAINER=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
unset QUARANTINE_CATALOG_FILE QUARANTINE_REPO GITHUB_ACTIONS
real_docker="$(command -v docker)"
mkdir "$base/fakes"
cat > "$base/fakes/docker" <<FAKE
#!/usr/bin/env bash
[[ "\$1" == manifest ]] || exec "$real_docker" "\$@"
echo "\$3" >> "$base/images"
[[ "\$3" == *:9.* || "\$3" == *:v9.* ]]
FAKE
chmod +x "$base/fakes/docker"; export PATH="$base/fakes:$PATH"
g() { git -c init.defaultBranch=main "$@" >/dev/null 2>&1; }

# fresh: origin.git, a server's checkout (org), a person's clone (laptop) and
# the clone on GitHub's machine (ci).
n=0
fresh() {
  n=$((n + 1)); w="$base/w$n"; mkdir -p "$w/laptop/environments/dev" "$w/panel"
  g init "$w/laptop"
  printf 'schema: 1\n' > "$w/laptop/quarantine.yaml"
  printf 'apps:\n  - name: shop\n    compose_path: shop.yaml\n    settings:\n      - {env: SHOP_NAME, title: Name, type: text}\n      - {env: SHOP_KEY, title: Key, type: secret}\n' > "$w/laptop/catalog.org.yaml"
  printf 'services:\n  shop:\n    image: busybox\n    profiles: [shop]\n' > "$w/laptop/shop.yaml"
  printf '# ours\napps:\n  - name: shop\n    version: dev\n  - name: n8n # automations\n' > "$w/laptop/environments/dev/manifest.yaml"
  printf 'ORG_NAME=QualiSoft\n' > "$w/laptop/environments/dev/settings.env"
  secrets a=1 b=2 > "$w/laptop/$S"
  g -C "$w/laptop" add -A; g -C "$w/laptop" commit -m first
  g clone --bare "$w/laptop" "$w/origin.git"
  g -C "$w/laptop" remote add origin "$w/origin.git"; g -C "$w/laptop" fetch
  g clone "$w/origin.git" "$w/org"; g clone "$w/origin.git" "$w/ci"
  printf 'org: %s\nenv: dev\ndomain: example.test\nemail: a@example.test\n' "$w/org" > "$w/server.yaml"
  export QUARANTINE_CONFIG_FILE="$w/server.yaml" QUARANTINE_PANEL_DIR="$w/panel"
  echo manage > "$w/panel/access"
  : > "$base/images"
}
S=environments/dev/secrets.sops.yaml
M=environments/dev/manifest.yaml
# secrets <key=value...>: a file as sops writes it. Each value names itself.
# In two parts, so that the check for real secrets in this repository passes.
E=ENC; E+='[AES256_GCM'
secrets() {
  local one
  echo "apps:"
  for one in "$@"; do printf '    %s: %s,data:%s,iv:x,tag:y,type:str]\n' "${one%%=*}" "$E" "${one#*=}"; done
  printf 'empty: ""\nsops:\n    age:\n        - recipient: %s\n          enc: |\n            %s\n    lastmodified: "%s"\n    mac: %s]\n    unencrypted_suffix: _unencrypted\n    version: 3.13.3\n' "${KEY:-age1dev}" "${ENC:-datakey}" "$RANDOM" "$E,$RANDOM"
}
change() { "$root/bin/quarantine" change "$@" 2>&1; }
allow() { change allow "$@" --asked-at "${AT:-$(date +%s)}"; }
# GitHub's machine has no server config.
write() { QUARANTINE_CONFIG_FILE=/nonexistent GITHUB_ACTIONS=true "$root/bin/quarantine" change write --org "$w/ci" --env dev "$@" 2>"$base/err"; }
said() { cat "$base/err"; }
main() { git -C "$w/origin.git" show "main:$1"; }
tip() { git -C "$w/origin.git" rev-parse main; }
subject() { git -C "$w/origin.git" log -1 --format=%s main; }
push() { g -C "$w/laptop" pull --ff-only origin main; "$@"; g -C "$w/laptop" add -A; g -C "$w/laptop" commit -m other; g -C "$w/laptop" push origin HEAD:main; }

test_change_allow() {
  local level out
  fresh
  out="$(allow on uptime-kuma)" || fail "manage allows it: $out"
  out="$(allow version n8n --version 9.1)" || fail "a version: $out"
  for level in view people ""; do
    echo "$level" > "$w/panel/access"
    out="$(allow on uptime-kuma)" && fail "'$level' must refuse"
    assert_contains "$out" "quarantine panel access manage" "'$level' says how to allow it"
  done
  echo manage > "$w/panel/access"
  AT=$(( $(date +%s) - 1000 )) allow on uptime-kuma >/dev/null && fail "an old request"
  AT=$(( $(date +%s) + 1000 )) allow on uptime-kuma >/dev/null && fail "a request from the future"
  AT="1; id" allow on uptime-kuma >/dev/null && fail "a time that is none"
  AT="" change allow on uptime-kuma >/dev/null && fail "no time"
  local app
  for app in traefik postgres zitadel runner panel panel-agent nothere '../x' 'a"b' 'A'; do
    allow off "$app" >/dev/null && fail "off $app must be refused"
    allow on "$app" >/dev/null && fail "on $app must be refused"
  done
  allow restart n8n >/dev/null && fail "an unknown change"
  for app in '1 2' '$(id)' '-x' 'a/b' "$(printf 'a%.0s' {1..129})"; do allow version n8n --version "$app" >/dev/null && fail "version '$app'"; done
  out="$(allow off shop)" || fail "your own app can go off: $out"
  out="$(allow on shop)" || fail "and on: $out"
  out="$(allow on shop --version dev)" || fail "with the version it has: $out"
  allow on shop --version 9.1 >/dev/null && fail "not with another one"
  assert_contains "$(allow version shop --version 9.1 || true)" "its own deploys set its version" "why its version is refused"
}

test_change_allow_switches() {
  local out
  fresh
  export QUARANTINE_VPN_DIR="$w/vpn"
  out="$(allow on signoz)" || fail "SigNoz on: $out"
  out="$(allow off signoz)" || fail "SigNoz off: $out"
  allow version signoz --version 9.1 >/dev/null && fail "SigNoz has no version"
  allow on signoz --version 9.1 >/dev/null && fail "also not when it goes on"
  assert_contains "$(allow on vpn || true)" "quarantine vpn install" "a VPN that was never installed"
  mkdir -p "$w/vpn"; : > "$w/vpn/server.key"
  out="$(allow on vpn)" || fail "the VPN: $out"
  rm -r "$w/vpn"
  out="$(allow off vpn)" || fail "it can always go off: $out"
  allow on signoz --data '{"a":1}' >/dev/null && fail "on takes no data"
  unset QUARANTINE_VPN_DIR
}

test_change_garage() {
  fresh
  push eval 'printf "apps:\n  - name: shop\n    compose_path: shop.yaml\n    needs_bucket: true\n" > "$w/laptop/catalog.org.yaml"; printf "apps:\n  - name: shop\n  - name: garage\n" > "$w/laptop/$M"'
  g -C "$w/org" pull
  assert_contains "$(allow off garage || true)" "an app keeps files" "garage in use"
  allow version garage --version v9.0.0 >/dev/null || fail "its version may change"
  push eval 'printf "apps:\n  - name: shop\n    stopped: true\n  - name: garage\n    stopped: true\n" > "$w/laptop/$M"'
  write on shop >/dev/null && fail "a stopped Garage keeps no files"
  assert_contains "$(said)" "needs Garage" "says so, before anything is in git"
}

test_change_write() {
  local out before
  fresh
  out="$(write on uptime-kuma)" || fail "turn on: $(said)"
  assert_eq "$(tip)" "$out" "prints the commit"
  assert_eq "Turn on uptime-kuma on dev" "$(subject)" "the commit names the change"
  assert_eq "$M" "$(git -C "$w/origin.git" show --format= --name-only main)" "only the manifest"
  assert_contains "$(main $M)" "name: uptime-kuma" "it is in the manifest"
  assert_contains "$(main $M)" "# automations" "comments stay"
  before="$(tip)"
  assert_eq "$before" "$(write on uptime-kuma)" "a repeat finds it done"
  assert_eq "$before" "$(tip)" "and commits nothing"
  write version n8n --version 9.1 >/dev/null || fail "version: $(said)"
  assert_eq "9.1" "$(main $M | yq '.apps[] | select(.name == "n8n") | .version')" "the version"
  assert_eq "docker.n8n.io/n8nio/n8n:9.1" "$(tail -n1 "$base/images")" "its image was looked up"
  assert_eq "Run n8n 9.1 on dev" "$(subject)" "the commit names the version"
  write version n8n >/dev/null || fail "back to the default: $(said)"
  assert_eq null "$(main $M | yq '.apps[] | select(.name == "n8n") | .version')" "no version means the default"
  write off n8n >/dev/null || fail "off: $(said)"
  assert_eq "shop uptime-kuma" "$(main $M | yq '[.apps[].name] | join(" ")')" "only that one is gone"
  before="$(tip)"
  write version uptime-kuma --version 1.0 >/dev/null && fail "a version without an image"
  assert_contains "$(said)" "no image louislam/uptime-kuma:1.0" "says which"
  write version portainer --version 9.1 >/dev/null && fail "portainer is off"
  write on portainer --version 9.1 >/dev/null && fail "portainer has no version of its own"
  write on vpn-ui >/dev/null && fail "the check refuses it: no VPN"
  assert_contains "$(said)" "nothing was changed" "says nothing was changed"
  assert_eq "$before" "$(tip)" "nothing was committed"
}

# An own app keeps its entry, or its next deploy would turn it on again.
test_change_write_own() {
  local before
  fresh
  before="$(main $M)"
  write off shop >/dev/null || fail "off: $(said)"
  assert_eq "Turn off shop on dev" "$(subject)" "the commit names the change"
  assert_eq "dev true" "$(main $M | yq '.apps[] | select(.name == "shop") | .version + " " + (.stopped | tostring)')" "off, and its version is kept"
  write off shop >/dev/null || fail "a repeat: $(said)"
  : > "$base/images"
  write on shop --version dev >/dev/null || fail "on: $(said)"
  assert_eq "$before" "$(main $M)" "on again: the file is as it was"
  assert_eq "" "$(cat "$base/images")" "its image is its deploys' business"
  push eval 'printf "apps:\n  - name: n8n\n    stopped: true\n" > "$w/laptop/$M"'
  g -C "$w/org" pull
  assert_contains "$(allow on shop || true)" "first deploy" "never deployed here: nothing to turn on"
  assert_contains "$(allow off shop || true)" "not on" "nor off"
  write on shop >/dev/null && fail "also not when it is written"
  write on n8n >/dev/null || fail "a tool that someone stopped by hand: $(said)"
  assert_eq "null" "$(main $M | yq '.apps[] | select(.name == "n8n") | .stopped')" "goes on again"
}

ID=0b8f6a52-7f0a-4c1e-9d55-0123456789ab
test_change_write_switches() {
  local before
  fresh
  write on signoz --change-id "$ID" >/dev/null || fail "SigNoz on: $(said)"
  assert_eq true "$(main $M | yq .observability)" "the manifest's own key"
  assert_contains "$(main $M)" "# automations" "comments stay"
  assert_eq "Turn on signoz on dev" "$(subject)" "the commit"
  assert_eq "Change-Id: $ID" "$(git -C "$w/origin.git" log -1 --format=%b main)" "the panel finds it again by its id"
  before="$(tip)"
  assert_eq "$before" "$(write on signoz --change-id "$ID")" "a repeat commits nothing"
  write off signoz >/dev/null || fail "off: $(said)"
  assert_eq false "$(main $M | yq .observability)" "off"
  assert_eq "" "$(git -C "$w/origin.git" log -1 --format=%b main)" "an older panel sends no id"
  before="$(tip)"
  assert_eq "$before" "$(write off vpn)" "off when it was never on: nothing to do"
  write on vpn >/dev/null || fail "the VPN: $(said)"
  assert_eq true "$(main $M | yq .vpn)" "the VPN's key"
  write on runner >/dev/null && fail "the runner is not switched here"
  write on uptime-kuma --change-id 'x
y' >/dev/null && fail "an id that is none"
  assert_contains "$(said)" "id of the change" "says so"
}

data() { printf '{"values":{%s}}' "$1"; }
test_change_allow_set() {
  local out
  fresh
  out="$(allow set postgres --data "$(data '"POSTGRES_MAX_CONNECTIONS":"300","POSTGRES_MEM_LIMIT":null')")" || fail "$out"
  out="$(allow set shop --data "$(data '"SHOP_NAME":"Our shop"')")" || fail "your own app has settings too: $out"
  local app body says
  while IFS='|' read -r app body says; do
    out="$(allow set "$app" --data "$body")" && fail "$app $body must be refused"
    assert_contains "$out" "$says" "$app $body"
  done <<'T'
postgres|{"values":{"POSTGRES_MAX_CONNECTIONS":"5000"}}|the highest is 1000
postgres|{"values":{"POSTGRES_ZITADEL_CONNECTION_LIMIT":"3"}}|can't be changed from a panel
postgres|{"values":{"SHOP_NAME":"x"}}|can't be changed from a panel
shop|{"values":{"SHOP_NAME":"${POSTGRES_ADMIN_PASSWORD}"}}|can't contain
shop|{"values":{"SHOP_KEY":"x"}}|is a secret
shop|{"values":{"SHOP_NAME":5}}|can't be read
shop|{"values":{}}|can't be read
shop|{"values":{"SHOP_NAME":"a"},"x":1}|can't be read
shop|not json|can't be read
shop||can't be read
n8n|{"values":{"N8N_X":"a"}}|can't be changed from a panel
signoz|{"values":{"*":null}}|can't be read
signoz|{"values":{"*s":"true"}}|can't be read
signoz|{"values":{"traefik_log?":"true"}}|can't be read
signoz|{"values":{"traefik_logs\n":"true"}}|can't be read
T
  allow set shop --version 1 --data "$(data '"SHOP_NAME":"a"')" >/dev/null && fail "it takes no version"
  echo people > "$w/panel/access"
  allow set shop --data "$(data '"SHOP_NAME":"a"')" >/dev/null && fail "it needs manage"
}

test_change_write_set() {
  local before f=environments/dev/settings.env
  fresh
  push sh -c 'printf "# our name\nORG_NAME=QualiSoft\n# more, for the shop\nPOSTGRES_MAX_CONNECTIONS=200\n" > '"$w/laptop/$f"
  write set postgres --change-id "$ID" --data "$(data '"POSTGRES_MAX_CONNECTIONS":"300","POSTGRES_MEM_LIMIT":"2GB"')" >/dev/null || fail "$(said)"
  assert_eq $'# our name\nORG_NAME=QualiSoft\n# more, for the shop\nPOSTGRES_MAX_CONNECTIONS=300\nPOSTGRES_MEM_LIMIT=2GB' "$(main $f)" "both in one commit, the rest as it was"
  assert_eq "Change the settings of postgres on dev" "$(subject)" "the commit"
  before="$(tip)"
  assert_eq "$before" "$(write set postgres --data "$(data '"POSTGRES_MAX_CONNECTIONS":"300"')")" "again: nothing to do"
  write set postgres --data "$(data '"POSTGRES_MAX_CONNECTIONS":null,"POSTGRES_MEM_LIMIT":null')" >/dev/null || fail "back: $(said)"
  assert_eq $'# our name\nORG_NAME=QualiSoft\n# more, for the shop' "$(main $f)" "the default: no line"
  write set shop --data "$(data '"SHOP_NAME":"a=b; c & d"')" >/dev/null || fail "text: $(said)"
  assert_contains "$(main $f)" "SHOP_NAME=a=b; c & d" "as it was typed"
  write set signoz --data "$(data '"traefik_logs":"true"')" >/dev/null || fail "in the manifest: $(said)"
  assert_eq true "$(main $M | yq .traefik_logs)" "a switch of the manifest"
  assert_contains "$(main $M)" "# automations" "its comments stay"
  write set signoz --data "$(data '"traefik_logs":null')" >/dev/null || fail "and back: $(said)"
  assert_eq null "$(main $M | yq .traefik_logs)" "gone again"
  before="$(tip)"
  write set postgres --data "$(data '"POSTGRES_SHARED_BUFFERS":"900MB"')" >/dev/null && fail "a cache as big as the memory"
  assert_contains "$(said)" "half of its memory limit" "says why"
  assert_eq "$before" "$(tip)" "nothing was written"
  # It was allowed, but main doesn't declare it any more.
  push sed -i.bak '/settings:/,$d' "$w/laptop/catalog.org.yaml"
  write set shop --data "$(data '"SHOP_NAME":"b"')" >/dev/null && fail "main decides"
}

test_change_write_with_others() {
  local seen
  fresh
  seen="$(tip)"
  push eval 'echo x > "$w/laptop/new"'
  write on uptime-kuma --expect "$seen" >/dev/null && fail "something was merged since"
  assert_contains "$(said)" "Look at it again" "says so"
  write on uptime-kuma --expect "$(tip)" >/dev/null || fail "the list is current: $(said)"
  assert_eq x "$(main new)" "what others merged stays"
  # Someone pushes between our look and our push, once.
  cat > "$w/ci/.git/hooks/pre-push" <<'HOOK'
#!/usr/bin/env bash
unset GIT_DIR; rm "$0"
cd "$W/laptop" && git pull -q --ff-only origin main && echo y > late && git add -A && git commit -qm late && git push -q origin HEAD:main
HOOK
  chmod +x "$w/ci/.git/hooks/pre-push"
  W="$w" write off uptime-kuma >/dev/null || fail "tries again: $(said)"
  assert_eq y "$(main late)" "their commit stays"
  assert_eq 0 "$(main $M | grep -c uptime-kuma)" "and ours is on top"
}

unsaved() { rm -rf "$w/out"; change unsaved "$w/out" | tail -n1; }
save() { QUARANTINE_CONFIG_FILE=/nonexistent GITHUB_ACTIONS=true change save --org "$w/ci" --env dev "$w/out"; }

test_change_secrets() {
  local out before
  fresh
  assert_eq false "$(unsaved)" "nothing generated"
  [[ ! -e "$w/out" ]] || fail "nothing copied"
  secrets a=1 b=2 c=3 > "$w/org/$S"
  assert_eq true "$(unsaved)" "a new secret"
  push eval 'echo x > "$w/laptop/new"'
  out="$(save)" || fail "save: $out"
  assert_eq "$(cat "$w/org/$S")" "$(main $S)" "git has the server's file"
  assert_eq "Save the secrets that dev generated" "$(subject)" "the commit"
  before="$(tip)"; save >/dev/null || fail "a repeat"
  assert_eq "$before" "$(tip)" "a repeat commits nothing"
  # Someone adds one in git; the next deploy fails, and the server still has
  # its older file: git misses nothing.
  push eval 'secrets a=1 b=2 c=3 d=4 > "$w/laptop/$S"'; before="$(tip)"
  unsaved >/dev/null
  save >/dev/null || fail "nothing to save is not a failure"
  assert_eq "$before" "$(tip)" "and commits nothing"
}

test_change_secrets_refused() {
  local before out
  fresh; before="$(tip)"
  try() { # <why> <expected words>; the file is in $w/org/$S
    unsaved >/dev/null
    out="$(save)" && fail "$1 must be refused"
    assert_contains "$out" "$2" "$1"
    assert_eq "$before" "$(tip)" "$1: nothing committed"
  }
  secrets a=1 b=2 | sed 's/^empty: ""/empty: hunter2/' > "$w/org/$S"; try "a plain value" "not encrypted"
  assert_eq 0 "$(grep -c hunter2 <<<"$out")" "and the value is not printed"
  secrets a=1 b=2 | sed "s/^empty: \"\"/empty: \"$E,data:x]\\\\nhunter2\"/" > "$w/org/$S"; try "a plain second line" "not encrypted"
  KEY=age1thief secrets a=1 b=2 c=3 > "$w/org/$S"; try "another key" "encrypted for someone else"
  secrets a=1 c=3 > "$w/org/$S"; try "a secret less" "lacks"
  echo "x: [" > "$w/org/$S"; try "not YAML" "can't be read"
  head -c 1100000 /dev/zero | tr '\0' a > "$w/org/$S"; try "too big" "too big"
  secrets a=1 b=2 c=3 > "$w/org/$S"
  push eval 'secrets a=9 b=2 > "$w/laptop/$S"'; before="$(tip)"
  try "changed in git too" "is not the one in git"
}

# A server only adds. One that was broken into could else replace the
# secrets of another server.
test_change_secrets_only_new() {
  local before out
  fresh; before="$(tip)"
  secrets a=5 b=2 c=3 > "$w/org/$S"
  unsaved >/dev/null
  out="$(save)" && fail "a changed secret must be refused"
  assert_contains "$out" "is not the one in git" "says which"
  ENC=stolen secrets a=1 b=2 c=3 > "$w/org/$S"
  unsaved >/dev/null
  out="$(save)" && fail "another data key must be refused"
  assert_contains "$out" "encrypted for someone else" "says why"
  assert_eq "$before" "$(tip)" "nothing committed"
}

test_change_secrets_big_and_plain() {
  local out
  fresh
  { echo 'aaa: PLAINTEXT'; secrets a=1 b=2 $(seq -f 'k%g=1' 6000); } > "$w/org/$S"
  unsaved >/dev/null
  out="$(save)" && fail "a plain value in a big file must be refused"
  assert_contains "$out" "not encrypted" "says why"
}

test_change_only_in_actions() {
  fresh
  assert_contains "$(change write --org "$w/ci" --env dev on uptime-kuma || true)" "runs in GitHub Actions" "write by hand"
  assert_contains "$(GITHUB_ACTIONS=true change write --org "$w/ci" --env ../dev on uptime-kuma || true)" "no environment" "a bad environment"
}

test_change_pending() {
  local out api='printf "%s\n" "{\"op\":\"deploy.pending\"}" | "$root/bin/quarantine" panel api 2>/dev/null'
  fresh
  out="$(eval "$api")"
  assert_eq '[]' "$(yq -p json -o json -I0 .result.commits <<<"$out")" "nothing new"
  push eval 'echo x > "$w/laptop/new"'
  g -C "$w/laptop" commit --allow-empty -m 'Say "hi" <b> \n'; g -C "$w/laptop" push origin HEAD:main
  out="$(eval "$api")"
  assert_eq 'Say "hi" <b> \n' "$(yq -p json '.result.commits[0].title' <<<"$out")" "newest first, as written"
  assert_eq "$(tip)" "$(yq -p json .result.head <<<"$out")" "head"
  assert_eq "$(git -C "$w/org" rev-parse HEAD)" "$(yq -p json .result.base <<<"$out")" "base"
  assert_eq "$(git -C "$w/org" rev-parse HEAD)" "$(git -C "$w/org" rev-parse origin/main)" "a deploy's own view is left alone"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do [[ -n "${ONLY:-}" && "$t" != "$ONLY" ]] || "$t"; done
