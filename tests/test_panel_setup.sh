#!/usr/bin/env bash
# Tests for `setup.get`: how far this server's first setup is.
# shellcheck source=tests/panel_fakes.sh
source "$(dirname "$0")/panel_fakes.sh"

mkdir -p "$repo/provisioners" "$d/keys"
export QUARANTINE_KEYS_DIR="$d/keys" QUARANTINE_BACKUP_DIR="$d/backups"
printf '#!/usr/bin/env bash\n[[ "$1" == mail-get ]] && echo "${FAKE_MAIL-{\\"on\\":false\\}}"\nexit "${FAKE_EXIT:-0}"\n' > "$repo/provisioners/zitadel.sh"
printf '#!/usr/bin/env bash\necho "apps: {}"\n' > "$fakes/sops"
chmod +x "$repo/provisioners/zitadel.sh" "$fakes/sops"
age-keygen -o "$d/keys/age-dev.txt" 2>/dev/null
recipient="$(age-keygen -y "$d/keys/age-dev.txt")"
touch "$repo/environments/dev/secrets.sops.yaml" "$repo/.sops.yaml"
here=(git -C "$repo" -c user.name=t -c user.email=t@example.test)

no_git() { [[ ! -e "$repo/.git" ]] || mv "$repo/.git" "$(mktemp -d "$d/git.XXXXXX")/"; }
result() { printf '{"op":"setup.get","args":{}}\n' | "$q" panel api 2>/dev/null | yq -p json -o json -I0 '.result'; }
field() { result | yq -p json "$1"; }

test_panel_setup_get() {
  fresh
  assert_eq false "$(field .fresh)" "a server that was not made with setup"
  echo '{"step":"done"}' > "$d/setup.json"
  no_git; "${here[@]}" init -q
  assert_eq "{\"fresh\":true,\"git\":\"local\",\"app\":\"\",\"repository\":\"\",\"email\":false,\"backup\":{\"state\":\"off\",\"last\":\"\",\"public_key\":\"\"},\"job\":null,\"recipient\":\"${recipient}\"}" \
    "$(result)" "the first day"
  assert_eq true "$(FAKE_MAIL='{"on":true}' field .email)" "a mail server"
  assert_eq false "$(FAKE_EXIT=1 field .email)" "Zitadel is down: the rest is still told"
}

test_panel_setup_by_hand() {
  fresh
  no_git; "${here[@]}" init -q
  mkdir -p "$d/backups"
  "${here[@]}" remote add origin git@github.com:QualiSoft/platform.git
  printf 'backup:\n  repository: rest:https://user:geheim@backup.example.test/\n' >> "$QUARANTINE_CONFIG_FILE"
  assert_eq "connected QualiSoft/platform on" "$(field '.git + " " + .repository + " " + .backup.state')" "as the guide does it"
  assert_eq "" "$(field .backup.last)" "no backup yet"
  echo 2026-12-31T02:00:00Z > "$d/backups/last-success"
  assert_eq 2026-12-31T02:00:00Z "$(field .backup.last)" "the last backup"
  ! result | grep -q geheim || fail "the backup's address holds a password and was told"
  "${here[@]}" add environments && "${here[@]}" commit -qm x
  assert_eq saved "$(field "(.git)")" "its files are in git"
  "${here[@]}" remote set-url origin https://geheim@github.com/QualiSoft/platform
  assert_eq QualiSoft/platform "$(field .repository)" "another kind of address"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_panel_setup'); do "$t"; done
