# shellcheck shell=bash
# shellcheck source=tests/helpers.sh
source "$(dirname "$0")/helpers.sh"

# provisioners/backup.sh with a stub docker: what a backup run saves from
# Postgres, and the commands that restore and check it. No container runs.

root="$(cd "$(dirname "$0")/.." && pwd)"
base="$HARNESS_TMP/backup"
stubs="$base/stubs"
mkdir -p "$stubs" "$base/keys" "$base/backups" "$base/repo"
export STUB_LOG="$base/docker.log" STUB_BASE="$base"

# The stub: one log line per call. Postgres answers from $DBS (the
# databases), $FAIL_DUMP (a database whose dump fails) and $NO_PG (no
# postgres container). A restic upload copies what it would send, so the
# test can look at it.
cat > "$stubs/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$1" in
  inspect) [[ -z "${NO_PG:-}" ]]; exit ;;
  volume) exit 0 ;;
  exec)
    args="$*"
    if [[ "$args" == *" psql "* ]]; then
      sql="$(cat)"
      printf -- '--- SQL\n%s\n' "$sql" >> "$STUB_LOG"
      if [[ "$sql" == *"SELECT datname FROM pg_catalog.pg_database"* ]]; then printf '%s' "${DBS:-}"; fi
      exit 0
    fi
    if [[ "$args" == *"pg_dumpall"* ]]; then echo "-- roles"; exit 0; fi
    if [[ "$args" == *"pg_dump "* ]]; then
      db="${args##* -d }"
      [[ "$db" == "${FAIL_DUMP:-}" ]] && exit 1
      echo "dump of ${db}"; exit 0
    fi
    exit 0 ;;
  run)
    args="$*"
    if [[ "$args" == *" backup "* ]]; then
      staging="$(sed -E 's/.* -v ([^ ]+):\/staging:ro.*/\1/' <<<"$args")"
      rm -rf "$STUB_BASE/uploaded"; cp -r "$staging" "$STUB_BASE/uploaded"
    fi
    exit 0 ;;
esac
exit 0
EOF
chmod +x "$stubs/docker"
# curl is only used for the ping URL.
printf '#!/usr/bin/env bash\nexit 0\n' > "$stubs/curl"; chmod +x "$stubs/curl"
export PATH="$stubs:$PATH"

repo="$(mk_repo)"
config="$base/quarantine.yaml"
printf 'backup:\n  repository: %s\n' "$base/repo" > "$config"
secrets="$base/secrets.yaml"
printf 'core:\n  backup:\n    password: testpassword\n' > "$secrets"
export QUARANTINE_CONFIG_FILE="$config" QUARANTINE_BACKUP_DIR="$base/backups" QUARANTINE_KEYS_DIR="$base/keys"

backup() { "$root/provisioners/backup.sh" "$1" "$repo" dev "$secrets" "${@:2}"; }
reset() { : > "$STUB_LOG"; rm -rf "$base/uploaded"; }

# --- run: one dump per database, plus the roles -----------------------------
reset
out="$(DBS=$'postgres\nshop\nzitadel\n' backup run 2>&1)" || fail "backup run fails: $out"
assert_eq "dump of shop" "$(cat "$base/uploaded/postgres/shop.dump" 2>/dev/null)" "each database gets its own dump"
assert_eq "dump of zitadel" "$(cat "$base/uploaded/postgres/zitadel.dump" 2>/dev/null)" "zitadel too"
assert_eq "-- roles" "$(cat "$base/uploaded/postgres/globals.sql" 2>/dev/null)" "the roles go in globals.sql"
[[ ! -e "$base/uploaded/postgres/dumpall.sql" ]] || fail "no single dump of everything any more"
assert_contains "$(cat "$STUB_LOG")" "pg_dump -U postgres -Fc -d shop" "custom format, so pg_restore can pick one database"
assert_contains "$(cat "$STUB_LOG")" "'quarantine-preview '" "PR previews' databases are left out"
assert_contains "$(cat "$STUB_LOG")" "--tag complete" "a run with every dump is complete"
[[ ! -e "$base/backups/staging" ]] || fail "the plain staging copy is removed"

# One database that fails to dump: the others are still saved, the run is
# incomplete and fails.
reset
out="$(DBS=$'shop\nzitadel\n' FAIL_DUMP=shop backup run 2>&1)" && fail "a failed dump does not fail the run"
assert_contains "$out" "could not dump database shop" "says which database"
assert_eq "dump of zitadel" "$(cat "$base/uploaded/postgres/zitadel.dump" 2>/dev/null)" "the other databases are still saved"
[[ ! -e "$base/uploaded/postgres/shop.dump" ]] || fail "no half-written dump is kept"
assert_contains "$(cat "$STUB_LOG")" "--tag incomplete" "and the backup is marked incomplete"

# A name that cannot be a file name is reported, not written somewhere odd.
reset
out="$(DBS=$'../evil\nshop\n' backup run 2>&1)" && fail "a database named ../evil is accepted"
assert_contains "$out" "database '../evil' is NOT in this backup" "says which database is missing"
assert_eq "dump of shop" "$(cat "$base/uploaded/postgres/shop.dump" 2>/dev/null)" "the others are still saved"
