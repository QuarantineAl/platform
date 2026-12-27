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
# databases), $FAIL_DUMP (a database whose dump fails), $OWNER (a
# database's owner), $COUNTS (what a swap finds), $FAIL_RESTORE and $NO_PG
# (no postgres container). restic finds the paths in $SNAP_FILES, and an
# upload copies what it would send, so the test can look at it.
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
      if [[ "$sql" == *"SELECT coalesce("* ]]; then printf '%s\n' "${OWNER:-}"; fi
      if [[ "$sql" == *"pg_stat_activity"* ]]; then printf '%s\n' "${COUNTS:-}"; fi
      exit 0
    fi
    if [[ "$args" == *"pg_restore"* ]]; then
      printf -- '--- RESTORE %s\n' "$(cat)" >> "$STUB_LOG"
      [[ -z "${FAIL_RESTORE:-}" ]]; exit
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
    if [[ "$args" == *" ls "* ]]; then
      path="${args##*:}"
      [[ " ${SNAP_FILES:-} " == *" ${path} "* ]]; exit
    fi
    if [[ "$args" == *" dump "* ]]; then echo "dumpdata ${args##* }"; exit 0; fi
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

# --- restore-db: next to the database in use, then swapped in on request ----
reset
out="$(SNAP_FILES="/staging/postgres/shop.dump" OWNER=shop backup restore-db shop latest 2>&1)" \
  || fail "restore-db fails: $out"
log="$(cat "$STUB_LOG")"
assert_contains "$log" 'CREATE DATABASE "shop_restored" OWNER "shop";' "into <db>_restored, owned like the original"
assert_contains "$log" 'REVOKE CONNECT ON DATABASE "shop_restored" FROM PUBLIC;' "closed to other roles"
assert_contains "$log" "ls --tag dev,complete latest:/staging/postgres/shop.dump" "latest means the newest complete backup"
assert_contains "$log" "--- RESTORE dumpdata /staging/postgres/shop.dump" "the dump goes straight into pg_restore"
assert_contains "$log" "pg_restore -U postgres -d shop_restored --exit-on-error" "into the new database only"
[[ "$log" != *"RENAME"* && "$log" != *"DROP DATABASE"* ]] || fail "nothing is renamed or dropped without --swap"
assert_contains "$out" "restore-db shop --swap" "says how to swap it in"

# A failed restore drops the half-restored copy and leaves the original.
reset
out="$(SNAP_FILES="/staging/postgres/shop.dump" OWNER=shop FAIL_RESTORE=1 backup restore-db shop latest 2>&1)" \
  && fail "a failed pg_restore succeeds"
assert_contains "$(cat "$STUB_LOG")" 'DROP DATABASE IF EXISTS "shop_restored" WITH (FORCE);' "the half-restored copy goes"
assert_contains "$out" "shop is unchanged" "and says the original is untouched"

# Not in the backup, or a backup from before the dumps per database.
reset
out="$(SNAP_FILES="" backup restore-db shop latest 2>&1)" && fail "restore-db of a missing database succeeds"
assert_contains "$out" "database 'shop' is not in snapshot 'latest'" "says it is not there"
out="$(SNAP_FILES="/staging/postgres/dumpall.sql" backup restore-db shop latest 2>&1)" && fail "restore-db from an old snapshot succeeds"
assert_contains "$out" "predates the dumps per database" "says why an old backup cannot be used"
out="$(SNAP_FILES="/staging/postgres/shop.dump" OWNER="" backup restore-db shop latest 2>&1)" && fail "restore-db without an owner succeeds"
assert_contains "$out" "no database or role named 'shop'" "needs the role first"
assert_fails "a name that is not a database's is refused" backup restore-db 'shop;drop' latest
assert_fails "restore-db needs two arguments" backup restore-db shop

# --swap renames both in one transaction, keeping the old database.
reset
out="$(COUNTS='1|1|0' QUARANTINE_ASSUME_YES=true backup restore-db shop --swap 2>&1)" || fail "swap fails: $out"
sql="$(cat "$STUB_LOG")"
[[ "$sql" =~ BEGIN\;.*ALTER\ DATABASE\ \"shop\"\ RENAME\ TO\ \"shop_before_[0-9]{14}\"\;.*ALTER\ DATABASE\ \"shop_restored\"\ RENAME\ TO\ \"shop\"\;.*COMMIT\; ]] \
  || fail "swap renames shop to shop_before_<time>, then shop_restored to shop, in one transaction: $sql"
assert_contains "$out" "DROP DATABASE" "says how to drop the old copy later"
# Refused while the app is connected, or with nothing to swap in.
reset
out="$(COUNTS='1|1|3' QUARANTINE_ASSUME_YES=true backup restore-db shop --swap 2>&1)" && fail "swap with connections succeeds"
assert_contains "$out" "3 connection(s)" "says the app is still connected"
[[ "$(cat "$STUB_LOG")" != *RENAME* ]] || fail "nothing is renamed while connected"
out="$(COUNTS='0|1|0' QUARANTINE_ASSUME_YES=true backup restore-db shop --swap 2>&1)" && fail "swap without a restored copy succeeds"
assert_contains "$out" "no shop_restored to swap in" "says to restore first"
# Without the database in use (a new server), the copy just takes its name.
reset
COUNTS='1|0|0' QUARANTINE_ASSUME_YES=true backup restore-db shop --swap >/dev/null 2>&1 || fail "swap onto a missing database fails"
sql="$(cat "$STUB_LOG")"
[[ "$sql" != *'RENAME TO "shop_before_'* ]] || fail "nothing to keep when shop does not exist"
assert_contains "$sql" 'ALTER DATABASE "shop_restored" RENAME TO "shop";' "the copy becomes shop"
