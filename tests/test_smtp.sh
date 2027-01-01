#!/usr/bin/env bash
# Tests for the mail server (lib/smtp.sh): setting it in Zitadel, trying it,
# and `quarantine change email`. Zitadel is a fake; age, sops and git are real.
# shellcheck disable=SC2034,SC2154 # the fakes read and set some of these
# shellcheck source=tests/people_fakes.sh
source "$(dirname "$0")/people_fakes.sh"
# shellcheck source=../lib/smtp.sh
source "$root/lib/smtp.sh"
base="$(cd -P "$HARNESS_TMP" && pwd)"
printf 'core: {zitadel: {masterkey: "0123456789abcdef0123456789abcdef"}}\n' > "$plaintext_file"

MAIL='{"host":"smtp.example.com","port":"587","user":"mailer","from":"noreply@example.test","name":"QualiSoft \"HQ\"","password":"pa\"ss\\w0rd"}'
set_mail() { ask smtp_set <<<"${1:-$MAIL}"; }
body() { grep -F "$1 " "$calls" | head -n1 | cut -d' ' -f3- | sed 's/ $//'; }
# What Zitadel says it has, after our own request.
have() { SMTP="$(ID=s1 STATE="${2:-SMTP_CONFIG_ACTIVE}" yq -p json -o json -I0 'del(.password) | .id = strenv(ID) | .state = strenv(STATE)' <<<"$1")"; }

test_set() {
  local sent out
  reset; SMTP=""
  _fake_new='{"id":"s1"}'
  out="$(set_mail)" || fail "new: $(cat "$errors")"
  assert_eq '{"changed":true}' "$out" "says that it did something"
  sent="$(body "POST /admin/v1/smtp")"
  assert_eq 'smtp.example.com:587 mailer noreply@example.test QualiSoft "HQ" true pa"ss\w0rd' "$(field "$sent" '[.host, .user, .senderAddress, .senderName, .tls, .password] | map(tostring) | join(" ")')" "what it sends"
  assert_contains "$(cat "$calls")" "POST /admin/v1/smtp/s1/_activate" "and switches it on"
  assert_eq 0 "$(grep -cF 'w0rd' <<<"$out$(cat "$errors")")" "the password is not printed"

  reset; have "$sent"
  assert_eq '{"changed":false}' "$(set_mail)" "the same again"
  assert_eq 1 "$(wc -l < "$calls" | tr -d ' ')" "only asks"

  reset; have "$sent" SMTP_CONFIG_INACTIVE; set_mail >/dev/null || fail "switched off: $(cat "$errors")"
  assert_eq "POST /admin/v1/smtp/s1/_activate" "$(tail -n1 "$calls" | cut -d' ' -f1,2)" "switched off in the Console: on again"
  assert_eq 2 "$(wc -l < "$calls" | tr -d ' ')" "and nothing else"

  reset; have "$sent"; set_mail "${MAIL/w0rd/other}" >/dev/null || fail "a new password: $(cat "$errors")"
  assert_eq 'pa"ss\other' "$(field "$(body "PUT /admin/v1/smtp/s1")" .password)" "a new password is sent, with the rest"
  assert_eq 2 "$(wc -l < "$calls" | tr -d ' ')" "it was on already"

  # Someone else's, set by hand.
  reset; SMTP='{"id":"h1","description":"ours","host":"smtp.example.com:587","state":"SMTP_CONFIG_ACTIVE"}'
  set_mail >/dev/null || fail "beside another: $(cat "$errors")"
  [[ "$(cat "$calls")" != */h1* ]] || fail "one that was set by hand is never changed"

  reset; BROKEN=/admin/v1/smtp
  out="$(set_mail)" && fail "Zitadel fails: must fail"
  assert_eq "" "$out" "and prints nothing"
}

test_try() {
  local out
  reset
  ask smtp_try <<<"$(TO=ana@example.com yq -p json -o json -I0 '.to = strenv(TO)' <<<"$MAIL")" >/dev/null || fail "try: $(cat "$errors")"
  assert_eq 'POST /admin/v1/smtp/_test' "$(cut -d' ' -f1,2 "$calls")" "tries it without saving it"
  assert_eq 'ana@example.com pa"ss\w0rd' "$(field "$(body "POST /admin/v1/smtp/_test")" '.receiverAddress + " " + .password')" "with these values"
  refused() { # <Zitadel's answer> <code>
    reset
    _fake_mail="$1"
    out="$(ask smtp_try <<<"$MAIL")"
    assert_eq 3 "$?" "$2: refused"
    assert_eq "{\"code\":\"$2\"}" "$out" "$2"
    _fake_mail=""
  }
  refused '{"code":13,"message":"could not auth (EMAIL-s9kfs)"}' mail_login
  refused '{"code":13,"message":"could not dial (EMAIL-skwos)"}' mail_unreachable
  refused '{"code":13,"message":"could not dial tls (EMAIL-sl39s)"}' mail_unreachable
  refused '{"code":13,"message":"no starttls (EMAIL-guvsQ)"}' mail_tls
  refused '{"code":13,"message":"sender (EMAIL-s5is5)"}' mail_sender
  refused '{"code":13,"message":"recipient (EMAIL-s6is6)"}' mail_recipient
  refused '{"code":2,"message":"554 5.7.1 rejected as spam"}' mail_refused
  assert_contains "$(cat "$errors")" "554 5.7.1 rejected as spam" "the server's own words are in the journal"
}

test_test() {
  reset; SMTP='{"id":"off1","state":"SMTP_CONFIG_INACTIVE"},{"id":"h1","state":"SMTP_CONFIG_ACTIVE"}'
  ask smtp_test <<<'{"email":"ana@example.com"}' >/dev/null || fail "test: $(cat "$errors")"
  assert_eq '{"receiverAddress":"ana@example.com"}' "$(body "POST /admin/v1/smtp/h1/_test")" "the one that is on, also one set by hand"
  reset; SMTP='{"id":"off1","state":"SMTP_CONFIG_INACTIVE"}'
  assert_eq '{"code":"no_mail_server"}' "$(ask smtp_test <<<'{"email":"ana@example.com"}')" "none is on"
  assert_eq '{"on":false}' "$(ask people_mail)" "and that is no email"
}
eval "_before_mail() $(declare -f _fake_answer | tail -n +2)"
_fake_mail="" _fake_new='{"id":"s1"}'
_fake_answer() {
  if [[ "$2" == */_test && -n "$_fake_mail" ]]; then printf '%s\n' "$_fake_mail"; return 1; fi
  if [[ "$1 $2" == "POST /admin/v1/smtp" && -z "$BROKEN" ]]; then printf '%s\n' "$_fake_new"; return; fi
  _before_mail "$@"
}
test_set; test_try; test_test

# --- quarantine change email, and the deploy ----------------------------------------
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 QUARANTINE_IN_CONTAINER=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
unset QUARANTINE_CATALOG_FILE QUARANTINE_REPO GITHUB_ACTIONS SOPS_AGE_KEY_FILE
g() { git -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
export QUARANTINE_KEYS_DIR="$base/keys" ASKED="$base/asked" SAID="$base/said"; mkdir "$QUARANTINE_KEYS_DIR"
age-keygen -o "$QUARANTINE_KEYS_DIR/age-dev.txt" 2>/dev/null; pub="$(age-keygen -y "$QUARANTINE_KEYS_DIR/age-dev.txt")"
core="$base/core"; mkdir "$core"
( cd "$root" && cp -R ./*.yaml ./*.env VERSION bin lib infra apps "$core/" ); mkdir -p "$core/provisioners" "$core/tests"; cp -R "$root/tests/fixtures" "$core/tests/"
printf '#!/usr/bin/env bash\necho "$1 $(cat)" >> "$ASKED"\necho "${FAKE_OUT:-{\}}"; exit "${FAKE_EXIT:-0}"\n' > "$core/provisioners/zitadel.sh"; chmod +x "$core/provisioners/zitadel.sh"
S=environments/dev/secrets.sops.yaml
w="$base/w"; l="$w/laptop"; mkdir -p "$l/environments/dev" "$w/panel"; g init "$l"
printf 'schema: 1\n' > "$l/quarantine.yaml"
printf 'creation_rules:\n  - path_regex: environments/dev/.*\n    age: %s\n' "$pub" > "$l/.sops.yaml"
printf 'apps: []\n' > "$l/environments/dev/manifest.yaml"; printf 'ORG_NAME=QualiSoft\n' > "$l/environments/dev/settings.env"
printf 'core: {zitadel: {masterkey: abc}}\n' | sops --config "$l/.sops.yaml" -e --input-type yaml --output-type yaml --filename-override "$S" /dev/stdin > "$l/$S"
g -C "$l" add -A; g -C "$l" commit -m first; g clone --bare "$l" "$w/origin.git"
g clone "$w/origin.git" "$w/org"; g clone --depth 1 "file://$w/origin.git" "$w/ci"
printf 'org: %s\nenv: dev\ndomain: example.test\nemail: owner@example.test\n' "$w/org" > "$w/server.yaml"
export QUARANTINE_CONFIG_FILE="$w/server.yaml" QUARANTINE_PANEL_DIR="$w/panel"; echo '{"step":"done"}' > "$w/setup.json"; echo manage > "$w/panel/access"

seal() { KEY="${2:-SMTP_PASSWORD}" VALUE="$1" yq -n -o json -I0 '{"app": "zitadel", "key": strenv(KEY), "environment": "dev", "at": '"$(date +%s)"', "value": strenv(VALUE)}' | age -r "$pub" | base64 | tr -d '\n'; }
mail() { # [yq that changes it]
  SEALED="$(seal "${PASS:-hunter2 \"x\"}")" yq -n -o json -I0 '{"values": {"ZITADEL_SMTP_HOST": "smtp.example.com", "ZITADEL_SMTP_PORT": "587", "ZITADEL_SMTP_USER": "mailer", "ZITADEL_SMTP_FROM": "noreply@example.test", "ZITADEL_SMTP_NAME": "QualiSoft Sh.p.k."}, "sealed": strenv(SEALED)} | '"${1:-.}"
}
change() { "$core/bin/quarantine" change "$@" 2>&1; }
allow() { FAKE_OUT="${ON:-{\"on\":false\}}" change allow email "${APP:-zitadel}" --asked-at "$(date +%s)" --data "$1"; }
prepare() { : > "$ASKED"; change prepare email zitadel "$w/new" --data "$1"; }
write() { QUARANTINE_CONFIG_FILE=/nonexistent QUARANTINE_KEYS_DIR=/nonexistent GITHUB_ACTIONS=true "$core/bin/quarantine" change write --org "$w/ci" --env dev --prepared "$w/new" --data "$1" email zitadel 2>"$base/err"; }
tip() { git -C "$w/origin.git" rev-parse main; }

test_change_allow() {
  local out how
  out="$(allow "$(mail)")" || fail "allowed: $out"
  for how in '.values.ZITADEL_SMTP_HOST = "a b"' '.values.ZITADEL_SMTP_HOST = ""' '.values.ZITADEL_SMTP_PORT = "0"' '.values.ZITADEL_SMTP_PORT = "70000"' '.values.ZITADEL_SMTP_PORT = "5;id"' \
      '.values.ZITADEL_SMTP_FROM = "ana"' '.values.ZITADEL_SMTP_NAME = "a\nORG_NAME=x"' '.values.ZITADEL_SMTP_NAME = "$X"' '.values.ZITADEL_SMTP_USER = "a b"' '.values.ORG_NAME = "x"' 'del(.values.ZITADEL_SMTP_USER)' 'del(.sealed)' '.x = 1' '.values.ZITADEL_SMTP_PORT = 587'; do
    allow "$(mail "$how")" >/dev/null && fail "$how must be refused"
  done
  allow "$(mail ".sealed = \"$(seal x SHOP_KEY)\"")" >/dev/null && fail "a secret for something else"
  APP=n8n allow "$(mail)" >/dev/null && fail "only for zitadel"
  # Whoever has the mail server can get a new password for every account, also
  # for the ones a panel may not touch.
  out="$(ON='{"on":true}' allow "$(mail)")" && fail "one that is on may not be replaced"
  assert_contains "$out" "already sends email" "says why"
  ON='{}' allow "$(mail)" >/dev/null && fail "Zitadel did not say"
  mv "$w/setup.json" "$w/away"; allow "$(mail)" >/dev/null && fail "a server that was not made with setup"; mv "$w/away" "$w/setup.json"
  echo view > "$w/panel/access"; allow "$(mail)" >/dev/null && fail "view"; echo manage > "$w/panel/access"
}

test_change_write() {
  local out before d
  d="$(mail)" before="$(tip)"
  out="$(FAKE_EXIT=3 FAKE_OUT='{"code":"mail_login"}' prepare "$d")" && fail "a wrong password must stop it"
  assert_contains "$out" "the mail server refused the name or the password, so nothing was changed" "says what is wrong"
  [[ ! -e "$w/new/secrets.sops.yaml" ]] || fail "something is left to write"
  out="$(prepare "$d")" || fail "prepare: $out"
  [[ "$out" != *hunter2* ]] || fail "the password is printed"
  assert_eq 'smtp-try hunter2 "x" owner@example.test' "$(cut -d' ' -f1 "$ASKED") $(cut -d' ' -f2- "$ASKED" | yq -p json '.password + " " + .to')" "a real message, to the owner"
  write "$d" >/dev/null || fail "write: $(cat "$base/err")"
  assert_eq "Set the mail server of dev" "$(git -C "$w/origin.git" log -1 --format=%s main)" "the commit"
  assert_eq "$S environments/dev/settings.env" "$(git -C "$w/origin.git" show --format= --name-only main | sort | tr '\n' ' ' | sed 's/ $//')" "two files"
  assert_contains "$(git -C "$w/origin.git" show main:environments/dev/settings.env)" $'ORG_NAME=QualiSoft\nZITADEL_SMTP_HOST=smtp.example.com' "the settings"
  git -C "$w/origin.git" show "main:$S" > "$base/now.yaml"
  assert_eq 'hunter2 "x" abc' "$(SOPS_AGE_KEY_FILE="$QUARANTINE_KEYS_DIR/age-dev.txt" sops -d "$base/now.yaml" | yq '.core.smtp.password + " " + .core.zitadel.masterkey')" "the password, encrypted beside the others"
  [[ "$(tip)" != "$before" ]] || fail "nothing was pushed"
  # A server that prepares something else than that one value.
  printf 'evil: 1\n' >> "$w/new/secrets.sops.yaml"
  write "$(mail '.values.ZITADEL_SMTP_PORT = "465"')" >/dev/null && fail "another value in the secrets"
  return 0
}

# What `quarantine start` does, with this environment's own files.
test_start() {
  local out plain="$base/plain.yaml" set="$w/org/environments/dev/settings.env"
  start() { : > "$ASKED"; ( export QUARANTINE_LIB_ONLY=1; source "$core/lib/common.sh"; source "$core/lib/smtp.sh"; QUARANTINE_CORE="$core"; smtp_start "$w/org" dev "$plain" ) 2>&1; }
  printf 'core: {smtp: {password: hunter2}}\n' > "$plain"
  out="$(start)" || fail "no mail server: $out"
  assert_eq "" "$out$(cat "$ASKED")" "nothing set: Zitadel's own is left alone"
  g -C "$w/org" pull
  out="$(start)" || fail "start: $out"
  assert_eq 'smtp-set smtp.example.com 587 mailer noreply@example.test QualiSoft Sh.p.k. hunter2' "$(cut -d' ' -f1 "$ASKED") $(cut -d' ' -f2- "$ASKED" | yq -p json '[.host, .port, .user, .from, .name, .password] | join(" ")')" "what git says"
  out="$(FAKE_EXIT=1 start)" || fail "a server that can't send email must still start"
  assert_contains "$out" "email is not set up" "but it says so"
  echo 'core: {}' > "$plain"; out="$(start)" || fail "no password: $out"
  assert_contains "$out" "core.smtp.password" "the password is missing"
  assert_eq "" "$(cat "$ASKED")" "so Zitadel is not asked"
  : "$set"
}
test_change_allow; test_change_write; test_start
