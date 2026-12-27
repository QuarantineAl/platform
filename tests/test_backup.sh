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
# For point-in-time recovery: the postgres container's mounts (none with
# $NO_SPOOL), image and command; $IMAGE_BUILT (the pgBackRest image
# exists), $FAIL_PITR (a pgBackRest container fails), $PITR_INFO
# (`pgbackrest info`), $SPOOL_ENABLED, $SPOOL_OLDEST and $SPOOL_WAIT.
cat > "$stubs/docker" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$1" in
  inspect)
    [[ -z "${NO_PG:-}" ]] || exit 1
    case "$*" in
      *'.Destination "/var/lib/postgresql/data"'*) echo "quarantine-dev_postgres-data" ;;
      *'.Destination "/var/lib/pgbackrest-spool"'*) [[ -n "${NO_SPOOL:-}" ]] || echo "quarantine-dev_postgres-wal-spool" ;;
      *'.Destination "/var/run/postgresql"'*) [[ -n "${NO_SPOOL:-}" ]] || echo "quarantine-dev_postgres-socket" ;;
      *'.Config.Image'*) echo "postgres:17.12-alpine" ;;
      *'.Config.Cmd'*) echo '["postgres","-c","max_connections=150","-c","shared_buffers=256MB"]' ;;
      *'.State.Health.Status'*) echo healthy ;;
    esac
    exit 0 ;;
  image) [[ -n "${IMAGE_BUILT:-}" ]]; exit ;;
  build|stop|start) exit 0 ;;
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
    if [[ "$args" == *"test -f /var/lib/pgbackrest-spool/enabled"* ]]; then [[ -n "${SPOOL_ENABLED:-}" ]]; exit; fi
    if [[ "$args" == *"ls | grep"* ]]; then printf '%s\n' "${SPOOL_OLDEST:-}"; exit 0; fi
    if [[ "$args" == *"stat -c"* ]]; then printf '%s\n' "${SPOOL_WAIT:-0}"; exit 0; fi
    if [[ "$args" == *"pg_dump "* ]]; then
      db="${args##* -d }"
      [[ "$db" == "${FAIL_DUMP:-}" ]] && exit 1
      echo "dump of ${db}"; exit 0
    fi
    exit 0 ;;
  run)
    args="$*"
    if [[ "$args" == *"quarantine-pgbackrest:"* ]]; then
      printf -- '--- PITR ENV repo=%s path=%s endpoint=%s bucket=%s region=%s style=%s key=%s cipher=%s type=%s target=%s maxconn=%s\n' \
        "${PGBACKREST_REPO1_TYPE:-}" "${PGBACKREST_REPO1_PATH:-}" "${PGBACKREST_REPO1_S3_ENDPOINT:-}" \
        "${PGBACKREST_REPO1_S3_BUCKET:-}" "${PGBACKREST_REPO1_S3_REGION:-}" "${PGBACKREST_REPO1_S3_URI_STYLE:-}" \
        "${PGBACKREST_REPO1_S3_KEY:-}" "${PGBACKREST_REPO1_CIPHER_PASS:+set}" "${PITR_TYPE:-}" "${PITR_TARGET:-}" \
        "${PITR_MAX_CONNECTIONS:-}" >> "$STUB_LOG"
      [[ -z "${FAIL_PITR:-}" ]] || exit 1
      [[ "$args" == *"pgbackrest --log-level-console=off --log-level-stderr=warn info --output=json"* ]] && printf '%s\n' "${PITR_INFO:-[]}"
      exit 0
    fi
    if [[ "$args" == *" ls "*" /staging/postgres" ]]; then
      [[ -z "${FAIL_LS:-}" ]] || exit 1
      printf 'snapshot abc of [/staging] filtered by [/staging/postgres]:\n/staging/postgres\n'
      for f in ${SNAP_FILES:-}; do printf '%s\n' "$f"; done
      exit 0
    fi
    if [[ "$args" == *" ls "* ]]; then
      path="${args##*:}"
      [[ " ${SNAP_FILES:-} " == *" ${path} "* ]]; exit
    fi
    if [[ "$args" == *" dump "* ]]; then echo "dumpdata ${args##* }"; exit 0; fi
    # The drill: restic restores the dumps, then a throwaway Postgres loads them.
    if [[ "$args" == *" restore "*"--include /staging/postgres"* ]]; then
      target="$(sed -E 's/.* -v ([^ ]+):\/target.*/\1/' <<<"$args")"
      # As a backup taken with umask 077 restores them.
      mkdir -p "$target/staging/postgres"; echo roles > "$target/staging/postgres/globals.sql"
      chmod 600 "$target/staging/postgres/globals.sql"; chmod 700 "$target/staging/postgres"; exit 0
    fi
    if [[ "$args" == *":/dumps:ro"* ]]; then
      dumps="${args%%:/dumps:ro*}"; dumps="${dumps##* -v }"
      printf -- '--- DUMPS MODES %s %s\n' "$(stat -c %a "$dumps")" "$(stat -c %a "$dumps/globals.sql")" >> "$STUB_LOG"
      [[ -z "${FAIL_DRILL_DUMPS:-}" ]]; exit
    fi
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
printf '#!/usr/bin/env bash\necho "curl $*" >> "$STUB_LOG"\n' > "$stubs/curl"; chmod +x "$stubs/curl"
# Giving the repository to postgres (uid 70) needs root, which CI is not.
printf '#!/usr/bin/env bash\necho "chown $*" >> "$STUB_LOG"\n' > "$stubs/chown"; chmod +x "$stubs/chown"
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
assert_contains "$log" 'CREATE DATABASE "shop_restored" OWNER "shop" TEMPLATE template0;' "into an empty <db>_restored, owned like the original"
assert_contains "$log" 'REVOKE CONNECT ON DATABASE "shop_restored" FROM PUBLIC;' "closed to other roles"
assert_contains "$log" "ls --tag dev,complete latest /staging/postgres" "latest means the newest complete backup"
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
out="$(FAIL_LS=1 backup restore-db shop latest 2>&1)" && fail "restore-db succeeds although the snapshot cannot be listed"
assert_contains "$out" "could not list snapshot 'latest'" "says the snapshot could not be listed"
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

# --- point-in-time recovery --------------------------------------------------
# Off by default: nothing about pgBackRest runs.
reset
DBS=$'shop\n' backup run >/dev/null 2>&1 || fail "backup run fails without pitr_repository"
[[ "$(cat "$STUB_LOG")" != *pgbackrest* ]] || fail "no pgBackRest without pitr_repository"
out="$(backup pitr-push 2>&1)" && fail "pitr-push works without pitr_repository"
assert_contains "$out" "point-in-time recovery is off" "says how to switch it on"

# pitr-init with a path on another disk (the encryption password already in
# the secrets): builds the image, switches archiving on, creates the stanza
# and checks that WAL reaches the repository.
printf 'core:\n  backup:\n    password: testpassword\n    pitr_cipher_pass: cipher-SECRET-1\n    pitr_s3_key: AKIDTEST\n    pitr_s3_key_secret: s3-SECRET-2\n' > "$secrets"
pitr_repo="$base/pitr-repo"
reset
out="$(backup pitr-init "$pitr_repo" 2>&1)" || fail "pitr-init fails: $out"
log="$(cat "$STUB_LOG")"
assert_contains "$log" "build -q --build-arg POSTGRES_IMAGE=postgres:17.12-alpine -t quarantine-pgbackrest:17.12-alpine $root/infra/data/pgbackrest" \
  "builds pgBackRest on the server's own Postgres image"
assert_contains "$log" "exec -u 0 quarantine-postgres chown postgres:postgres /var/lib/pgbackrest-spool" "the spool belongs to postgres"
assert_contains "$log" "exec -u postgres quarantine-postgres touch /var/lib/pgbackrest-spool/enabled" "switches archiving on"
assert_contains "$log" "pgbackrest stanza-create" "creates the stanza"
assert_contains "$log" "pgbackrest check" "and checks that WAL reaches the repository"
assert_contains "$log" "-v quarantine-dev_postgres-data:/var/lib/postgresql/data:ro" "reads the data, read-only"
assert_contains "$log" "-v quarantine-dev_postgres-wal-spool:/var/lib/pgbackrest-spool -v quarantine-dev_postgres-socket:/var/run/postgresql" "with the spool and the socket"
assert_contains "$log" "chown 70:70 ${pitr_repo}" "a local repository belongs to postgres"
assert_contains "$log" "-v ${pitr_repo}:/repo" "a local repository is mounted"
assert_contains "$log" "repo=posix path=/repo" "as a posix repository"
assert_contains "$log" "cipher=set" "encrypted with the password from the secrets"
assert_contains "$log" "ALTER SYSTEM SET archive_timeout = '60s';" "closes a WAL file at least every minute from now on"
[[ "$log" != *cipher-SECRET-1* ]] || fail "the encryption password is never on a command line"
assert_eq "$pitr_repo" "$(yq '.backup.pitr_repository' "$config")" "the repository is saved in the host config"

# A failed check leaves archiving off and the config as it was.
yq -i 'del(.backup.pitr_repository)' "$config"
reset
out="$(FAIL_PITR=1 IMAGE_BUILT=1 backup pitr-init "$pitr_repo" 2>&1)" && fail "pitr-init succeeds although the check failed"
assert_contains "$out" "point-in-time recovery is NOT on" "says it is not on"
assert_contains "$(cat "$STUB_LOG")" "rm -f /var/lib/pgbackrest-spool/enabled" "archiving goes off again"
assert_eq "null" "$(yq '.backup.pitr_repository' "$config")" "and the repository is not saved"
# Before `quarantine start` with this release there is no spool volume:
# nothing is switched on or saved.
reset
out="$(NO_SPOOL=1 IMAGE_BUILT=1 backup pitr-init "$pitr_repo" 2>&1)" && fail "pitr-init without a spool volume succeeds"
assert_contains "$out" "run 'quarantine start' with this release first" "says to run start first"
[[ "$(cat "$STUB_LOG")" != *"touch /var/lib/pgbackrest-spool/enabled"* ]] || fail "archiving is not switched on without a spool"
assert_eq "null" "$(yq '.backup.pitr_repository' "$config")" "and the repository is not saved"
# A failed re-run while it is on keeps archiving on and the WAL not yet sent.
yq -i ".backup.pitr_repository = \"$pitr_repo\"" "$config"
reset
out="$(SPOOL_ENABLED=1 FAIL_PITR=1 IMAGE_BUILT=1 backup pitr-init "$pitr_repo" 2>&1)" && fail "a failed re-run of pitr-init succeeds"
assert_contains "$out" "stays as it was" "says nothing changed"
[[ "$(cat "$STUB_LOG")" != *"rm -f"* ]] || fail "a failed re-run leaves archiving on and the spool as it was"
assert_eq "$pitr_repo" "$(yq '.backup.pitr_repository' "$config")" "and the repository saved"
# Configured, but archiving was off (a rebuilt spool): it goes off again,
# and the spool keeps what may still be waiting.
reset
out="$(FAIL_PITR=1 IMAGE_BUILT=1 backup pitr-init "$pitr_repo" 2>&1)" && fail "a failed pitr-init with archiving off succeeds"
assert_contains "$out" "point-in-time recovery is NOT on" "says it is not on"
assert_contains "$(cat "$STUB_LOG")" "exec -u postgres quarantine-postgres rm -f /var/lib/pgbackrest-spool/enabled" "archiving goes off again"
[[ "$(cat "$STUB_LOG")" != *"rm -f 0*"* ]] || fail "the spool is not emptied"
# Moving to another repository forgets the base backup in the old one.
date -u +%Y-%m-%dT%H:%M:%SZ > "$base/backups/last-pitr-backup"
reset
SPOOL_ENABLED=1 IMAGE_BUILT=1 backup pitr-init "$base/pitr-repo-2" >/dev/null 2>&1 || fail "pitr-init to a new repository fails"
[[ ! -e "$base/backups/last-pitr-backup" ]] || fail "the old repository's base backup is forgotten"
assert_eq "$base/pitr-repo-2" "$(yq '.backup.pitr_repository' "$config")" "the new repository is saved"
yq -i 'del(.backup.pitr_repository)' "$config"
# A bad archive_timeout is refused before anything changes.
yq -i '.backup.pitr_archive_timeout = "1 hour"' "$config"
reset
out="$(IMAGE_BUILT=1 backup pitr-init "$pitr_repo" 2>&1)" && fail "pitr-init with a bad archive_timeout succeeds"
assert_contains "$out" "backup.pitr_archive_timeout must be like 60s" "says what it must look like"
[[ "$(cat "$STUB_LOG")" != *"touch /var/lib/pgbackrest-spool/enabled"* ]] || fail "nothing is switched on"
yq -i 'del(.backup.pitr_archive_timeout)' "$config"
# The nightly backup comes first.
mv "$config" "$config.bak"; printf 'backup: {}\n' > "$config"
out="$(IMAGE_BUILT=1 backup pitr-init "$pitr_repo" 2>&1)" && fail "pitr-init without backup init succeeds"
assert_contains "$out" "run 'quarantine backup init" "says to run backup init first"
mv "$config.bak" "$config"

# s3: addresses, with the key from the secrets.
yq -i '.backup.pitr_repository = "s3:https://s3.eu-central-1.example.com/my-bucket/prod" | .backup.pitr_s3_region = "eu-central-1"' "$config"
reset
IMAGE_BUILT=1 backup pitr-push >/dev/null 2>&1 || fail "pitr-push to s3 fails"
log="$(cat "$STUB_LOG")"
assert_contains "$log" "repo=s3 path=/prod endpoint=s3.eu-central-1.example.com bucket=my-bucket region=eu-central-1 style=host key=AKIDTEST" \
  "s3:<endpoint>/<bucket>/<path> becomes pgBackRest's settings"
[[ "$log" != *s3-SECRET-2* ]] || fail "the S3 secret is never on a command line"
assert_contains "$log" 'pgbackrest archive-push "/var/lib/pgbackrest-spool/$f"' "pushes what waits in the spool"
yq -i '.backup.pitr_repository = "s3:my-bucket"' "$config"
out="$(IMAGE_BUILT=1 backup pitr-push 2>&1)" && fail "a malformed s3: address is accepted"
assert_contains "$out" "expected s3:<endpoint>/<bucket>[/<path>]" "says what an s3: address looks like"
yq -i ".backup.pitr_repository = \"${pitr_repo}\"" "$config"

# pitr-backup: full when the last full one is a week old, otherwise diff.
now="$(date +%s)"
reset
PITR_INFO="[{\"backup\":[{\"type\":\"full\",\"timestamp\":{\"stop\":$((now - 8 * 86400))}}]}]" IMAGE_BUILT=1 \
  backup pitr-backup >/dev/null 2>&1 || fail "pitr-backup fails"
assert_contains "$(cat "$STUB_LOG")" "pgbackrest backup --type=full" "a full backup after a week"
[[ -f "$base/backups/last-pitr-backup" ]] || fail "a good base backup is recorded"
reset
PITR_INFO="[{\"backup\":[{\"type\":\"full\",\"timestamp\":{\"stop\":$((now - 86400))}}]}]" IMAGE_BUILT=1 \
  backup pitr-backup >/dev/null 2>&1 || fail "pitr-backup fails"
assert_contains "$(cat "$STUB_LOG")" "pgbackrest backup --type=diff" "a differential one the other nights"
reset
PITR_INFO='[]' IMAGE_BUILT=1 backup pitr-backup >/dev/null 2>&1 || fail "pitr-backup fails"
assert_contains "$(cat "$STUB_LOG")" "pgbackrest backup --type=full" "the first one is full"
assert_fails "pitr-backup takes full, diff or auto" env IMAGE_BUILT=1 "$root/provisioners/backup.sh" pitr-backup "$repo" dev "$secrets" weekly

# status: archiving on, nothing waiting long, a recent base backup.
date -u +%Y-%m-%dT%H:%M:%SZ > "$base/backups/last-success"
out="$(SPOOL_ENABLED=1 backup status 2>&1)" || fail "status with everything fine fails: $out"
assert_contains "$out" "point-in-time recovery: ${pitr_repo}" "status names the PITR repository"
out="$(backup status 2>&1)" && fail "status passes with archiving off"
assert_contains "$out" "WAL archiving is off" "says archiving is off"
out="$(SPOOL_ENABLED=1 SPOOL_OLDEST=000000010000000000000007 SPOOL_WAIT=1500 backup status 2>&1)" && fail "status passes with WAL stuck"
assert_contains "$out" "pitr-push is failing" "says WAL is not leaving the server"
rm -f "$base/backups/last-pitr-backup"
out="$(SPOOL_ENABLED=1 backup status 2>&1)" && fail "status passes without a base backup"
assert_contains "$out" "no base backup recorded" "says there is no base backup"

# pitr-restore: every database back, only after typing the environment name.
reset
out="$(QUARANTINE_ASSUME_YES=true IMAGE_BUILT=1 backup pitr-restore latest 2>&1)" || fail "pitr-restore latest fails: $out"
log="$(cat "$STUB_LOG")"
assert_contains "$out" "EVERY database" "warns that every database goes back"
assert_contains "$log" "stop -t 60 quarantine-postgres" "stops Postgres first"
assert_contains "$log" "-v quarantine-dev_postgres-data:/var/lib/postgresql/data:rw" "restores into the data volume"
assert_contains "$log" "type=default target=latest maxconn=150" "to the end of the WAL, with the server's max_connections"
assert_contains "$log" "pgbackrest restore --delta" "with pgBackRest"
[[ "$log" == *"stop -t 60"*"data:rw"*"start quarantine-postgres"* ]] || fail "stop, restore, start, in that order"
[[ "$log" == *"SELECT pg_switch_wal();"*"stop -t 60"*"data:ro"*"data:rw"* ]] \
  || fail "closes the WAL file in use, stops Postgres, then pushes the spool before restoring"
# A deploy or start of the environment holds its lock: no restore then.
mkdir -p "$repo/.quarantine-locks"
exec {held}>"$repo/.quarantine-locks/dev.lock"; flock -n "$held"
out="$(QUARANTINE_ASSUME_YES=true IMAGE_BUILT=1 backup pitr-restore latest 2>&1)" && fail "pitr-restore runs during a deploy"
assert_contains "$out" "already running" "says another operation is running"
exec {held}>&-
reset
QUARANTINE_ASSUME_YES=true IMAGE_BUILT=1 backup pitr-restore "2026-12-24 15:04:05+00" >/dev/null 2>&1 || fail "pitr-restore to a time fails"
assert_contains "$(cat "$STUB_LOG")" "type=time target=2026-12-24 15:04:05+00" "to the time given"
assert_fails "a time without its offset is refused" env QUARANTINE_ASSUME_YES=true "$root/provisioners/backup.sh" pitr-restore "$repo" dev "$secrets" "2026-12-24 15:04"
reset
out="$(QUARANTINE_ASSUME_YES=true IMAGE_BUILT=1 FAIL_PITR=1 backup pitr-restore latest 2>&1)" && fail "a failed restore succeeds"
assert_contains "$out" "the restore failed and quarantine-postgres is stopped" "says Postgres is stopped"
[[ "$(cat "$STUB_LOG")" != *"start quarantine-postgres"* ]] || fail "a half-restored Postgres is not started"
out="$(IMAGE_BUILT=1 backup pitr-restore latest 2>&1 </dev/null)" && fail "pitr-restore without the typed name succeeds"
assert_contains "$out" "confirmation failed" "asks for the environment name"

# pitr-disable: archiving off, the repository forgotten.
reset
backup pitr-disable >/dev/null 2>&1 || fail "pitr-disable fails"
assert_contains "$(cat "$STUB_LOG")" "exec -u postgres quarantine-postgres rm -f /var/lib/pgbackrest-spool/enabled" "archiving goes off"
assert_eq "null" "$(yq '.backup.pitr_repository' "$config")" "the repository is no longer configured"
assert_contains "$(cat "$STUB_LOG")" "ALTER SYSTEM RESET archive_timeout;" "and WAL files are no longer closed every minute"

# --- drill ------------------------------------------------------------------
# Without point-in-time recovery: the latest dumps into a throwaway Postgres
# with no network, never the server's own.
yq -i '.backup.drill_ping_url = "https://status.example.com/drill"' "$config"
rm -f "$base/backups/last-drill"
reset
out="$(backup drill 2>&1)" || fail "drill fails: $out"
log="$(cat "$STUB_LOG")"
assert_contains "$log" "restore --tag dev,complete latest --include /staging/postgres" "restores the latest complete backup's dumps"
assert_contains "$log" "run --rm -i --network none --user postgres -e DRILL_CHECK -v $base/backups/drill/staging/postgres:/dumps:ro postgres:17.12-alpine" \
  "loads them into the server's Postgres image, with no network"
[[ "$log" != *quarantine-pgbackrest* ]] || fail "no pgBackRest without point-in-time recovery"
assert_contains "$log" "--- DUMPS MODES 755 644" "the throwaway Postgres can read the dumps"
assert_eq "700" "$(stat -c %a "$base/backups")" "the backup folder stays closed"
assert_contains "$log" "curl -fsS -m 10 -o /dev/null https://status.example.com/drill" "fetches drill_ping_url"
[[ -f "$base/backups/last-drill" ]] || fail "a passed drill is recorded"
[[ ! -e "$base/backups/drill" ]] || fail "the restored dumps are removed"
assert_contains "$out" "drill passed in" "says how long it took"
out="$(SPOOL_ENABLED=1 backup status 2>&1)"
assert_contains "$out" "last passed drill: " "status shows the last passed drill"

# A drill that fails is not recorded and does not ping.
rm -f "$base/backups/last-drill"
reset
out="$(FAIL_DRILL_DUMPS=1 backup drill 2>&1)" && fail "a failed drill passes"
assert_contains "$out" "the nightly dumps did NOT restore" "says what failed"
[[ ! -f "$base/backups/last-drill" ]] || fail "a failed drill is not recorded"
[[ "$(cat "$STUB_LOG")" != *"curl "* ]] || fail "a failed drill does not ping"
[[ ! -e "$base/backups/drill" ]] || fail "the restored dumps are removed after a failure too"

# With point-in-time recovery: also the latest base backup and WAL, in a
# pgBackRest container with none of the server's volumes.
yq -i ".backup.pitr_repository = \"${pitr_repo}\"" "$config"
reset
out="$(IMAGE_BUILT=1 backup drill 2>&1)" || fail "drill with PITR fails: $out"
pitr_line="$(grep -- "quarantine-pgbackrest:17.12-alpine sh -c" "$STUB_LOG" | tail -n 1)"
[[ "$pitr_line" != *postgres-data* && "$pitr_line" != *postgres-wal-spool* ]] || fail "the drill never mounts the server's data or spool"
assert_contains "$(cat "$STUB_LOG")" "pgbackrest verify" "verifies the repository"
assert_contains "$(cat "$STUB_LOG")" "pgbackrest restore --type=default --archive-mode=off" "restores without archiving into the repository"
reset
out="$(IMAGE_BUILT=1 FAIL_PITR=1 backup drill 2>&1)" && fail "a failed PITR drill passes"
assert_contains "$out" "point-in-time recovery did NOT restore" "says PITR failed"
