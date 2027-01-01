#!/usr/bin/env bash
# provisioners/backup.sh — back up one environment's data, and get it back.
#
# Run it through `quarantine backup ...` (bin/quarantine), which decrypts the
# secrets first.
#
# WHAT A BACKUP HOLDS
#   - every named Docker volume on the host, except the ones listed in
#     DEFAULT_EXCLUDES below and in the host config
#   - the shared Postgres as one dump per database (pg_dump -Fc, in
#     /staging/postgres/<database>.dump) plus the roles (globals.sql), so one
#     app's database can be restored without rolling back the others. The
#     raw postgres-data volume is skipped: copying a running database's
#     files gives a broken copy. A PR preview's database is not saved.
#   - a clean copy of every SQLite database found in those volumes, for the
#     same reason
#   - the VPN folder (keys and peers), when the environment has `vpn: true`;
#     stored as /host/vpn
#   - quarantine.yaml, and any host folders that extensions/hooks/backup-paths.sh
#     prints (one absolute path per line; each is stored as /host/<name>)
#
#   Not in it: the age key. The backup is encrypted with a password stored in
#   secrets.sops.yaml, and that file needs the age key to open. Keep the age
#   key somewhere off this host, or no backup can be read.
#
# HOW
#   restic (run from its Docker image, nothing to install) encrypts the data
#   on this host and sends it to the repository. Only changed data is sent,
#   so nightly runs are small.
#
# CONFIG (host config, /opt/quarantine/quarantine.yaml)
#   backup:
#     repository: rest:http://10.0.0.1:8000/prod   # or sftp:..., or a local path
#     keep_daily: 7                # optional, these three are the defaults
#     keep_weekly: 4
#     keep_monthly: 0
#     ping_url: https://...        # optional, fetched after each good run
#     drill_ping_url: https://...  # optional, fetched after each passed drill
#     exclude_volumes: ["pr-*"]    # optional, shell patterns
#     # Optional: point-in-time recovery with pgBackRest, see below.
#     pitr_repository: s3:s3.eu-central-1.example.com/my-bucket/prod
#     pitr_s3_region: eu-central-1 # s3 only; default us-east-1
#     pitr_s3_uri_style: host      # s3 only; "path" for some S3 services
#     pitr_sftp_port: 22           # sftp only
#     pitr_retention_days: 14      # full backups (and the WAL to replay them) kept
#
# POINT-IN-TIME RECOVERY (opt-in, docs/site/guides/point-in-time-recovery.md)
#   With backup.pitr_repository set (by `pitr-init`), pgBackRest keeps base
#   backups of the whole Postgres plus every WAL file in that repository,
#   encrypted with .core.backup.pitr_cipher_pass, so Postgres can be put
#   back as it was at any second of the last pitr_retention_days. Postgres
#   copies each finished WAL file into its spool volume (archive_command in
#   infra/data/postgres/compose.yaml); `pitr-push`, every minute, sends the
#   spool off. pgBackRest runs from an image built on the server
#   (infra/data/pgbackrest/Dockerfile), one container per command. Without
#   pitr_repository none of this runs, and the nightly dumps above are the
#   only Postgres backup.
#
# Usage:
#   backup.sh init           <org_root> <env> <secrets> <repository>|--stdin
#   backup.sh run            <org_root> <env> <secrets>
#   backup.sh list           <org_root> <env> <secrets>
#   backup.sh status         <org_root> <env> <secrets>
#   backup.sh restore        <org_root> <env> <secrets> <snapshot> <dir>
#   backup.sh restore-volume <org_root> <env> <secrets> <snapshot> <volume>
#   backup.sh restore-db     <org_root> <env> <secrets> <database> <snapshot>
#   backup.sh restore-db     <org_root> <env> <secrets> <database> --swap
#   backup.sh drill          <org_root> <env> <secrets>
#   backup.sh pitr-init      <org_root> <env> <secrets> <repository>
#   backup.sh pitr-push      <org_root> <env> <secrets>
#   backup.sh pitr-backup    <org_root> <env> <secrets> [full|diff|auto]
#   backup.sh pitr-restore   <org_root> <env> <secrets> <latest|"YYYY-MM-DD HH:MM:SS+00">
#   backup.sh pitr-disable   <org_root> <env> <secrets>

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
CORE_ROOT="$(cd -P "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
# shellcheck source=../lib/common.sh
source "${CORE_ROOT}/lib/common.sh"
# shellcheck source=../lib/extensions.sh
source "${CORE_ROOT}/lib/extensions.sh"
# shellcheck source=../lib/vpn.sh
source "${CORE_ROOT}/lib/vpn.sh"

require_bash4

# backup_extra_paths <org_root> <env> <plaintext_secrets_file>
# Prints the extra host folders to back up, one per line: whatever the
# organization's extensions/hooks/backup-paths.sh hook prints, keeping only
# absolute paths of folders that exist. A path with ":" is skipped (Docker
# could not mount it). No hook: prints nothing. Fails when the hook fails.
backup_extra_paths() {
  local out path
  out="$(ext_run_hook "$1" backup-paths "$1" "$2" "$3")" || return 1
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    if [[ "$path" != /* || "$path" == *:* ]]; then
      warn "backup-paths hook: skipping '${path}' (needs an absolute path without ':')"
      continue
    fi
    [[ -d "$path" ]] && printf '%s\n' "$path"
  done <<< "$out"
  return 0
}

# backup_vpn_path <org_root> <env>
# Prints the VPN state folder when the environment's manifest has `vpn: true`
# and the folder exists. Prints nothing otherwise.
backup_vpn_path() {
  local manifest="$1/environments/$2/manifest.yaml"
  [[ -f "$manifest" ]] || return 0
  vpn_enabled "$manifest" || return 0
  [[ -d "$VPN_DIR" ]] || return 0
  if [[ "$VPN_DIR" == *:* ]]; then
    warn "VPN folder '${VPN_DIR}' is NOT in this backup (Docker cannot mount a path with ':')"
    return 0
  fi
  printf '%s\n' "$VPN_DIR"
}

# Sourced (by the tests): stop here, with the functions above defined.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

require_cmd docker sops yq

# Image pins (lib/versions.sh). restic does the backup; python is only used
# for its built-in SQLite library.
# shellcheck source=../lib/versions.sh
source "${CORE_ROOT}/lib/versions.sh"
RESTIC_IMAGE="${QUARANTINE_RESTIC_IMAGE:-$BACKUP_RESTIC_IMAGE}"
SQLITE_IMAGE="${QUARANTINE_SQLITE_IMAGE:-$BACKUP_SQLITE_IMAGE}"

# How many backups to keep, unless the host config says otherwise
# (backup.keep_daily / keep_weekly / keep_monthly). Each backup only stores
# what changed since the one before, so these cost little space.
declare -A DEFAULT_KEEP=([daily]=7 [weekly]=4 [monthly]=0)

# Volumes never backed up as raw files: Postgres is dumped instead, SigNoz is
# telemetry we can lose, and the last one is restic's own cache.
# The WAL spool and the socket belong to point-in-time recovery, which keeps
# its own copy.
DEFAULT_EXCLUDES=('*_postgres-data' '*_postgres-wal-spool' '*_postgres-socket' '*signoz*' 'quarantine-restic-cache')

# A run older than this many hours makes `status` fail.
MAX_AGE_HOURS=26

[[ $# -ge 4 ]] || die "usage: provisioners/backup.sh <mode> <org_root> <env> <plaintext_secrets_file> [args...]"
mode="$1"; org_root="$2"; env="$3"; plaintext_file="$4"
shift 4

[[ -f "$plaintext_file" ]] || die "plaintext secrets file not found: $plaintext_file"

config_file="${QUARANTINE_CONFIG_FILE:-/opt/quarantine/quarantine.yaml}"
backup_dir="${QUARANTINE_BACKUP_DIR:-/opt/quarantine/backups}"
ssh_dir="${QUARANTINE_KEYS_DIR}/backup-ssh"
staging_dir="${backup_dir}/staging"
last_success_file="${backup_dir}/last-success"
postgres_container="${QUARANTINE_POSTGRES_CONTAINER:-quarantine-postgres}"

repository="$(yq_get "$config_file" '.backup.repository')"
pitr_repository="$(yq_get "$config_file" '.backup.pitr_repository')"
# With point-in-time recovery on, the longest a WAL file stays open; set
# by pitr-init (ALTER SYSTEM), so a server without it switches no files.
pitr_archive_timeout="$(yq_get "$config_file" '.backup.pitr_archive_timeout')"
pitr_archive_timeout="${pitr_archive_timeout:-60s}"
pitr_ssh_dir="${QUARANTINE_KEYS_DIR}/pitr-ssh"
last_pitr_backup_file="${backup_dir}/last-pitr-backup"
last_drill_file="${backup_dir}/last-drill"
password="$(secrets_get "$plaintext_file" '.core.backup.password')"
[[ "$password" == CHANGEME* ]] && password=""

# --- helpers ---------------------------------------------------------------

# _psql_admin — runs stdin in the shared Postgres as the admin, quietly,
# one value per line.
_psql_admin() {
  docker exec -i "$postgres_container" psql -U "${POSTGRES_ADMIN_USER:-postgres}" -d postgres \
    -v ON_ERROR_STOP=1 -qAt
}

# dump_postgres <dir> — the roles into <dir>/globals.sql and each database
# into <dir>/<database>.dump. Templates and PR previews' databases
# (provisioners/postgres-preview.sh marks them) are skipped. Every database
# is tried; fails when any one could not be dumped.
dump_postgres() {
  local dir="$1" admin="${POSTGRES_ADMIN_USER:-postgres}" dbs db rc=0
  if ! docker exec "$postgres_container" pg_dumpall -U "$admin" --globals-only > "${dir}/globals.sql"; then
    warn "could not dump the Postgres roles"
    rm -f "${dir}/globals.sql"
    rc=1
  fi
  dbs="$(_psql_admin <<'SQL'
SELECT datname FROM pg_catalog.pg_database
WHERE datallowconn AND NOT datistemplate
  AND NOT starts_with(coalesce(pg_catalog.shobj_description(oid, 'pg_database'), ''), 'quarantine-preview ')
ORDER BY datname;
SQL
)" || { warn "could not list the Postgres databases"; return 1; }
  while IFS= read -r db; do
    [[ -n "$db" ]] || continue
    # The name becomes a file name.
    if [[ ! "$db" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
      warn "database '${db}' is NOT in this backup: its name cannot be a file name"
      rc=1
      continue
    fi
    if docker exec "$postgres_container" pg_dump -U "$admin" -Fc -d "$db" > "${dir}/${db}.dump"; then
      log "  postgres ok   ${db}"
    else
      warn "could not dump database ${db}"
      rm -f "${dir}/${db}.dump"
      rc=1
    fi
  done <<< "$dbs"
  return "$rc"
}

require_ready() {
  [[ -n "$repository" ]] || die "no backup repository configured — run 'quarantine backup init <repository>' first"
  [[ -n "$password" ]] || die "no backup password in secrets.sops.yaml — run 'quarantine backup init <repository>' first"
}

# restic [--mount <docker -v value>]... <restic args...>
# Runs restic in a container. The password travels as an environment
# variable, never on the command line.
restic() {
  local -a docker_args=(run --rm --network host --hostname "quarantine-${env}"
    -e RESTIC_PASSWORD -e RESTIC_REPOSITORY
    -v "quarantine-restic-cache:/root/.cache/restic")
  local repo_in_container="$repository"

  [[ -d "$ssh_dir" ]] && docker_args+=(-v "${ssh_dir}:/root/.ssh")
  # A repository that is a plain path lives on this host (a mounted disk).
  if [[ "$repository" == /* ]]; then
    docker_args+=(-v "${repository}:/repo")
    repo_in_container="/repo"
  fi
  while [[ "${1:-}" == "--mount" ]]; do
    docker_args+=(-v "$2"); shift 2
  done

  RESTIC_PASSWORD="$password" RESTIC_REPOSITORY="$repo_in_container" \
    ${RESTIC_TIMEOUT:+timeout "$RESTIC_TIMEOUT"} docker "${docker_args[@]}" "$RESTIC_IMAGE" "$@"
}

# keep_args — prints restic's --keep-* flags, one word per line.
keep_args() {
  local kind value
  for kind in daily weekly monthly; do
    value="$(yq_get "$config_file" ".backup.keep_${kind}")"
    [[ -n "$value" ]] || value="${DEFAULT_KEEP[$kind]}"
    [[ "$value" =~ ^[0-9]+$ ]] || die "backup.keep_${kind} must be a number, got '${value}'"
    (( value > 0 )) && printf -- '--keep-%s\n%s\n' "$kind" "$value"
  done
  return 0
}

# volumes_to_back_up — one volume name per line.
volumes_to_back_up() {
  local -a excludes=("${DEFAULT_EXCLUDES[@]}")
  local pattern name skip
  while IFS= read -r pattern; do
    [[ -n "$pattern" ]] && excludes+=("$pattern")
  done < <(yq eval '.backup.exclude_volumes[]?' "$config_file" 2>/dev/null || true)

  local all
  all="$(docker volume ls --format '{{.Name}}' | sort)" || die "could not list Docker volumes"

  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    # 64 hex characters is a volume nobody named: throwaway data.
    [[ "$name" =~ ^[0-9a-f]{64}$ ]] && continue
    skip=0
    for pattern in "${excludes[@]}"; do
      # shellcheck disable=SC2053  # pattern match is the point
      [[ "$name" == $pattern ]] && { skip=1; break; }
    done
    (( skip )) || printf '%s\n' "$name"
  done <<< "$all"
}

# latest_filter <snapshot> — prints the restic flags that make "latest" mean
# the newest COMPLETE backup of this environment. A run that could not dump
# Postgres is still saved, tagged "incomplete", and must not be picked here.
latest_filter() {
  if [[ "$1" == "latest" ]]; then
    printf -- '--tag\n%s,complete\n' "$env"
  fi
}

# The Python that copies SQLite databases. It finds them by file header, not
# by name, so an app does not have to declare anything.
SQLITE_COPY_SCRIPT='
import os, sqlite3, sys, urllib.parse

MAGIC = b"SQLite format 3\x00"
copied = failed = 0

def copy(src_path, dst_path):
    uri = "file:" + urllib.parse.quote(src_path)
    try:
        src = sqlite3.connect(uri + "?mode=ro", uri=True, timeout=60)
        src.execute("select count(*) from sqlite_master").fetchone()
    except sqlite3.Error:
        # A WAL database nobody has open cannot be opened read-only. With no
        # pending WAL file the main file is complete, so read it as-is.
        wal = src_path + "-wal"
        if os.path.exists(wal) and os.path.getsize(wal) > 0:
            raise
        src = sqlite3.connect(uri + "?immutable=1", uri=True)
    dst = sqlite3.connect(dst_path)
    src.backup(dst)
    result = dst.execute("pragma integrity_check").fetchone()[0]
    dst.close()
    src.close()
    if result != "ok":
        raise RuntimeError("integrity check: " + result)
    st = os.stat(src_path)
    os.chown(dst_path, st.st_uid, st.st_gid)
    os.chmod(dst_path, st.st_mode & 0o7777)

# Who owns the top directory of each volume. A restore into a new volume
# needs it: Docker creates that directory as root, and an app that runs as
# another user could then not write to it.
with open("/staging/volume-owners", "w") as fh:
    for vol in sorted(os.listdir("/volumes")):
        st = os.stat(os.path.join("/volumes", vol))
        fh.write("%s %d %d %o\n" % (vol, st.st_uid, st.st_gid, st.st_mode & 0o7777))

for root, _dirs, files in os.walk("/volumes"):
    for name in files:
        path = os.path.join(root, name)
        try:
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            with open(path, "rb") as fh:
                if fh.read(16) != MAGIC:
                    continue
        except OSError:
            continue
        rel = path[len("/volumes/"):]
        dst = os.path.join("/staging/sqlite", rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        try:
            copy(path, dst)
            copied += 1
            print("  sqlite ok   " + rel)
        except Exception as exc:
            failed += 1
            print("  sqlite FAIL " + rel + ": " + str(exc), file=sys.stderr)
            if os.path.exists(dst):
                os.remove(dst)

print("  %d SQLite database(s) copied, %d failed" % (copied, failed))
sys.exit(1 if failed else 0)
'

# --- point-in-time recovery: helpers ---------------------------------------

# Where the postgres container keeps what pgBackRest needs. Its image runs
# Postgres as uid 70 ("postgres"), and so does the pgBackRest image.
PG_DATA=/var/lib/postgresql/data
PG_SOCKET=/var/run/postgresql
SPOOL=/var/lib/pgbackrest-spool
PG_UID=70
# Postgres copies a WAL file to the spool, a push sends it and removes it.
# A lock keeps two pushes (the timer's and a backup's) from overlapping.
PITR_PUSH_SCRIPT='set -eu
cd /var/lib/pgbackrest-spool
exec 9>>.push.lock
flock 9
for f in $(ls | grep -v -e "^enabled$" -e "\.part$" | sort); do
  pgbackrest archive-push "/var/lib/pgbackrest-spool/$f"
  rm -f "$f"
done'
# Run with PITR_PUSH set: pushes every few seconds while a command that
# waits for WAL (backup, check) runs, then once more.
PITR_WITH_PUSHER='( while :; do sh -c "$PITR_PUSH" >/dev/null 2>&1 || true; sleep 3; done ) &
pusher=$!
rc=0
"$@" || rc=$?
kill "$pusher" 2>/dev/null || true
sh -c "$PITR_PUSH" || rc=1
exit "$rc"'

# pitr-restore's steps, in the pgBackRest container. Postgres replays the
# WAL there (the postgres image cannot fetch WAL), and keeps archiving while
# it does: its new timeline must reach the repository too. Then the
# recovery settings are removed, so the postgres container starts normally.
read -r -d '' PITR_RESTORE_SCRIPT <<'SCRIPT' || true
set -eu
if [ "$PITR_TYPE" = time ]; then
  pgbackrest restore --delta --type=time "--target=$PITR_TARGET" --target-action=promote
else
  pgbackrest restore --delta --type=default
fi
cat >> "$PGBACKREST_PG1_PATH/postgresql.auto.conf" <<'CONF'
archive_mode = 'on'
archive_command = '[ -f /var/lib/pgbackrest-spool/enabled ] || exit 0; [ -f /var/lib/pgbackrest-spool/%f ] || { cp %p /var/lib/pgbackrest-spool/%f.part && mv /var/lib/pgbackrest-spool/%f.part /var/lib/pgbackrest-spool/%f; }'
CONF
if ! pg_ctl -D "$PGBACKREST_PG1_PATH" -w -t 86400 -l /tmp/recovery.log start \
    -o "-c listen_addresses= -c unix_socket_directories=/tmp -c max_connections=$PITR_MAX_CONNECTIONS"; then
  tail -n 30 /tmp/recovery.log >&2
  exit 1
fi
# Replay can still stop short (a target after the newest WAL): Postgres
# then exits, and so does this.
until [ "$(psql -h /tmp -U "$PGBACKREST_PG1_USER" -d postgres -Atc 'SELECT pg_is_in_recovery()' 2>/dev/null)" = f ]; do
  if ! pg_ctl -D "$PGBACKREST_PG1_PATH" status >/dev/null; then
    tail -n 30 /tmp/recovery.log >&2
    exit 1
  fi
  # Paused replay never ends by itself (a setting lower than when the WAL
  # was written, such as max_connections).
  if [ "$(psql -h /tmp -U "$PGBACKREST_PG1_USER" -d postgres -Atc 'SELECT pg_get_wal_replay_pause_state()' 2>/dev/null)" = paused ]; then
    tail -n 30 /tmp/recovery.log >&2
    pg_ctl -D "$PGBACKREST_PG1_PATH" -w stop -m fast >/dev/null || true
    exit 1
  fi
  sleep 2
done
psql -h /tmp -U "$PGBACKREST_PG1_USER" -d postgres -v ON_ERROR_STOP=1 -q <<'SQL'
ALTER SYSTEM RESET archive_mode;
ALTER SYSTEM RESET archive_command;
ALTER SYSTEM RESET restore_command;
ALTER SYSTEM RESET recovery_target;
ALTER SYSTEM RESET recovery_target_time;
ALTER SYSTEM RESET recovery_target_action;
ALTER SYSTEM RESET recovery_target_timeline;
SQL
pg_ctl -D "$PGBACKREST_PG1_PATH" -w -t 600 stop -m fast
SCRIPT

require_pitr() {
  [[ -n "$pitr_repository" ]] \
    || die "point-in-time recovery is off: run 'quarantine backup pitr-init <repository>' first"
  docker inspect "$postgres_container" >/dev/null 2>&1 \
    || die "postgres container not running: ${postgres_container}"
}

# _server_max_connections — max_connections the postgres container runs
# with. A restored copy needs at least as many to replay its WAL.
_server_max_connections() {
  local n
  n="$(docker inspect -f '{{json .Config.Cmd}}' "$postgres_container" 2>/dev/null \
    | grep -o 'max_connections=[0-9]*' | head -n 1 | cut -d= -f2)"
  printf '%s\n' "${n:-100}"
}

# _pg_volume <path> — the volume the postgres container mounts at <path>.
_pg_volume() {
  docker inspect -f "{{range .Mounts}}{{if eq .Destination \"$1\"}}{{.Name}}{{end}}{{end}}" "$postgres_container"
}

# pitr_image — prints the pgBackRest image for the running Postgres image,
# building it first when it is missing (a new server, a Postgres upgrade).
pitr_image() {
  local base name tag
  base="$(docker inspect -f '{{.Config.Image}}' "$postgres_container")" \
    || die "postgres container not running: ${postgres_container}"
  name="${base##*/}"
  tag="latest"; [[ "$name" == *:* ]] && tag="${name#*:}"
  tag="quarantine-pgbackrest:$(printf '%s' "$tag" | tr -c 'A-Za-z0-9_.-' '-')"
  if ! docker image inspect "$tag" >/dev/null 2>&1; then
    log "building ${tag}: pgBackRest on ${base}"
    docker build -q --build-arg "POSTGRES_IMAGE=${base}" -t "$tag" "${CORE_ROOT}/infra/data/pgbackrest" >&2 \
      || die "could not build ${tag}"
  fi
  printf '%s\n' "$tag"
}

# pitr_env — exports pgBackRest's settings (PGBACKREST_<OPTION>, which it
# reads like its config file) from the host config and the secrets, and
# lists their names in PITR_ENV_NAMES for `docker run -e`. Secrets travel
# as environment variables, never on a command line or in a file.
PITR_ENV_NAMES=()
_pitr_set() { export "PGBACKREST_$1=$2"; PITR_ENV_NAMES+=("PGBACKREST_$1"); }
pitr_env() {
  local cipher days rest endpoint bucket path region style key secret user host port
  PITR_ENV_NAMES=(PITR_PUSH PITR_TYPE PITR_TARGET PITR_MAX_CONNECTIONS)
  export PITR_MAX_CONNECTIONS="${PITR_MAX_CONNECTIONS:-$(_server_max_connections)}"
  export PITR_PUSH="$PITR_PUSH_SCRIPT"
  cipher="$(secrets_get "$plaintext_file" '.core.backup.pitr_cipher_pass')"
  [[ -n "$cipher" && "$cipher" != CHANGEME* ]] \
    || die "no .core.backup.pitr_cipher_pass in secrets.sops.yaml: run 'quarantine backup pitr-init <repository>'"
  days="$(yq_get "$config_file" '.backup.pitr_retention_days')"
  days="${days:-14}"
  [[ "$days" =~ ^[1-9][0-9]{0,3}$ ]] || die "backup.pitr_retention_days must be a number of days, got '${days}'"
  _pitr_set STANZA quarantine
  _pitr_set PG1_PATH "$PG_DATA"
  _pitr_set PG1_SOCKET_PATH "$PG_SOCKET"
  _pitr_set PG1_USER "${POSTGRES_ADMIN_USER:-postgres}"
  _pitr_set REPO1_CIPHER_TYPE aes-256-cbc
  _pitr_set REPO1_CIPHER_PASS "$cipher"
  _pitr_set REPO1_RETENTION_FULL_TYPE time
  _pitr_set REPO1_RETENTION_FULL "$days"
  _pitr_set START_FAST y
  _pitr_set LOG_LEVEL_CONSOLE warn
  _pitr_set LOG_LEVEL_FILE off
  _pitr_set LOCK_PATH /tmp/pgbackrest
  case "$pitr_repository" in
    s3:*)
      # s3:<endpoint>/<bucket>[/<path>], like restic's s3: addresses.
      rest="${pitr_repository#s3:}"; rest="${rest#https://}"
      [[ "$rest" =~ ^([A-Za-z0-9.:-]+)/([a-z0-9][a-z0-9.-]{1,62})(/[A-Za-z0-9._/-]*)?$ ]] \
        || die "backup.pitr_repository: expected s3:<endpoint>/<bucket>[/<path>], got '${pitr_repository}'"
      endpoint="${BASH_REMATCH[1]}"; bucket="${BASH_REMATCH[2]}"; path="${BASH_REMATCH[3]:-/${env}}"
      region="$(yq_get "$config_file" '.backup.pitr_s3_region')"
      style="$(yq_get "$config_file" '.backup.pitr_s3_uri_style')"
      key="$(secrets_get "$plaintext_file" '.core.backup.pitr_s3_key')"
      secret="$(secrets_get "$plaintext_file" '.core.backup.pitr_s3_key_secret')"
      [[ -n "$key" && -n "$secret" && "$key" != CHANGEME* && "$secret" != CHANGEME* ]] \
        || die "no .core.backup.pitr_s3_key / pitr_s3_key_secret in secrets.sops.yaml (see docs/site/guides/point-in-time-recovery.md)"
      _pitr_set REPO1_TYPE s3
      _pitr_set REPO1_S3_ENDPOINT "$endpoint"
      _pitr_set REPO1_S3_BUCKET "$bucket"
      _pitr_set REPO1_S3_REGION "${region:-us-east-1}"
      _pitr_set REPO1_S3_URI_STYLE "${style:-host}"
      _pitr_set REPO1_S3_KEY "$key"
      _pitr_set REPO1_S3_KEY_SECRET "$secret"
      _pitr_set REPO1_PATH "$path"
      ;;
    sftp:*)
      # sftp:<user>@<host>:/<path>, like restic's sftp: addresses.
      [[ "${pitr_repository#sftp:}" =~ ^([a-z_][a-z0-9_.-]*)@([A-Za-z0-9.-]+):(/[A-Za-z0-9._/-]*)$ ]] \
        || die "backup.pitr_repository: expected sftp:<user>@<host>:/<path>, got '${pitr_repository}'"
      user="${BASH_REMATCH[1]}"; host="${BASH_REMATCH[2]}"; path="${BASH_REMATCH[3]}"
      port="$(yq_get "$config_file" '.backup.pitr_sftp_port')"
      port="${port:-22}"
      [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] || die "backup.pitr_sftp_port must be a port number, got '${port}'"
      _pitr_set REPO1_TYPE sftp
      _pitr_set REPO1_SFTP_HOST "$host"
      _pitr_set REPO1_SFTP_HOST_PORT "$port"
      _pitr_set REPO1_SFTP_HOST_USER "$user"
      _pitr_set REPO1_SFTP_PRIVATE_KEY_FILE /ssh/id_ed25519
      _pitr_set REPO1_SFTP_PUBLIC_KEY_FILE /ssh/id_ed25519.pub
      # Only the host key pitr-init recorded is accepted.
      _pitr_set REPO1_SFTP_HOST_KEY_CHECK_TYPE strict
      _pitr_set REPO1_SFTP_KNOWN_HOST /ssh/known_hosts
      _pitr_set REPO1_PATH "$path"
      ;;
    /*)
      # A path on this host (another disk): mounted at /repo.
      _pitr_set REPO1_TYPE posix
      _pitr_set REPO1_PATH /repo
      ;;
    *) die "backup.pitr_repository must be s3:<endpoint>/<bucket>[/<path>], sftp:<user>@<host>:/<path> or an absolute path, got '${pitr_repository}'" ;;
  esac
}

# pitr_run [--data-rw|--no-pg] <script> [args...] — runs the sh script in
# a pgBackRest container as postgres, with the postgres container's data
# (read-only unless --data-rw), spool and socket, and pitr_env's settings.
# --no-pg: none of the postgres container's volumes (the drill). Call
# pitr_env first.
pitr_run() {
  local data_mode=ro image data spool socket name
  [[ "${1:-}" == --data-rw ]] && { data_mode=rw; shift; }
  [[ "${1:-}" == --no-pg ]] && { data_mode=none; shift; }
  image="$(pitr_image)"
  local -a args=(run --rm -i --user postgres --hostname "quarantine-${env}")
  if [[ "$data_mode" != none ]]; then
    data="$(_pg_volume "$PG_DATA")"
    spool="$(_pg_volume "$SPOOL")"
    socket="$(_pg_volume "$PG_SOCKET")"
    [[ -n "$data" && -n "$spool" && -n "$socket" ]] \
      || die "the postgres container has no WAL spool or socket volume yet: run 'quarantine start' with this release first"
    args+=(-v "${data}:${PG_DATA}:${data_mode}" -v "${spool}:${SPOOL}" -v "${socket}:${PG_SOCKET}")
  fi
  [[ "$pitr_repository" == /* ]] && args+=(-v "${pitr_repository}:/repo")
  [[ "$pitr_repository" == sftp:* ]] && args+=(-v "${pitr_ssh_dir}:/ssh:ro")
  for name in "${PITR_ENV_NAMES[@]}"; do args+=(-e "$name"); done
  docker "${args[@]}" "$image" sh -c "$1" sh "${@:2}"
}

# _secret_put <key> <value> — stores a new secret in secrets.sops.yaml and
# in this run's plaintext copy.
_secret_put() {
  secrets_set "$org_root" "$env" "$1" "$2"
  V="$2" yq -i "${1} = strenv(V)" "$plaintext_file"
}

# _install_unit <name> <description> <command args> <timer lines...> — a
# systemd service running `quarantine <command args>`, and its timer.
_install_unit() {
  local name="$1" description="$2" command="$3"; shift 3
  cat > "${QUARANTINE_HOST_ROOT:-}/etc/systemd/system/${name}.service" <<EOF
[Unit]
Description=${description} (${env})
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
Environment=QUARANTINE_CONFIG_FILE=${config_file}
ExecStart=/usr/local/bin/quarantine ${command}
EOF
  {
    printf '[Unit]\nDescription=%s\n\n[Timer]\n' "$description"
    printf '%s\n' "$@"
    printf '\n[Install]\nWantedBy=timers.target\n'
  } > "${QUARANTINE_HOST_ROOT:-}/etc/systemd/system/${name}.timer"
}

_has_systemd() {
  [[ -d /run/systemd/system && "$(id -u)" == "0" ]]
}

# --- init ------------------------------------------------------------------

# _shown — the repository without the password that its address can hold.
_shown() { sed -E 's#(://[^:/@]*):[^[:space:]]*@#\1:***@#g' <<<"${1:-$repository}"; }

# do_init <repository>, or do_init --stdin: the address comes on stdin (it can
# hold a password, and arguments are visible in `ps`), and a storage that
# doesn't work is an error and is not kept. Exit status 5: an SFTP storage
# that doesn't let this server in yet.
do_init() {
  [[ $# -eq 1 && -n "$1" ]] || die "usage: quarantine backup init <repository>   (e.g. rest:http://10.0.0.1:8000/${env}, sftp:backup@10.0.0.1:/srv/backups/${env}, or a local path)"
  local strict="" said why
  repository="$1"
  if [[ "$1" == --stdin ]]; then
    strict=1
    IFS= read -r repository && [[ -n "$repository" ]] || die "there is no address on stdin"
    RESTIC_TIMEOUT=60 # restic itself goes on trying for 15 minutes
  fi
  acquire_lock "$org_root" "$env"

  mkdir -p "$backup_dir"
  chmod 700 "$backup_dir"

  if [[ -z "$password" ]]; then
    log "generating the backup password (.core.backup.password)"
    password="$(gen_password 48)"
    secrets_set "$org_root" "$env" '.core.backup.password' "$password"
    warn "secrets.sops.yaml changed on this host — commit it through a PR before the next deploy"
  fi

  log "backup repository: $(_shown)"
  [[ -n "$strict" && "$repository" != sftp:* ]] || _save_repository

  if [[ "$repository" == sftp:* ]]; then
    require_cmd ssh-keygen
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    if [[ ! -f "${ssh_dir}/id_ed25519" ]]; then
      ssh-keygen -q -t ed25519 -N '' -C "quarantine-backup-${env}" -f "${ssh_dir}/id_ed25519"
      # First connection records the server's key; a different key later
      # is refused.
      printf 'Host *\n  StrictHostKeyChecking accept-new\n  BatchMode yes\n  ServerAliveInterval 60\n' > "${ssh_dir}/config"
      chmod 600 "${ssh_dir}/config"
    fi
    log "SSH public key for the backup server (add it to the backup user's authorized_keys):"
    cat "${ssh_dir}/id_ed25519.pub" >&2
  elif [[ "$repository" == /* ]]; then
    mkdir -p "$repository"
  fi

  if restic cat config >/dev/null 2>&1; then
    log "repository already exists and the password opens it"
  elif said="$(restic init 2>&1)"; then
    _shown "$said" >&2
    log "repository created"
  else
    _shown "$said" >&2
    if [[ -z "$strict" ]]; then
      warn "could not reach the repository yet — fix access, then run 'quarantine backup init $(_shown)' again"
      return 0
    fi
    [[ "$said" != *"already exists"* ]] || die "this storage already has backups, made with another password. Choose an empty folder there"
    [[ "$repository" != sftp:* ]] || exit 5
    why="$(_shown "$said" | sed -n 's/^Fatal: //p' | tail -n 1)"
    die "the storage did not work: ${why:-no answer within ${RESTIC_TIMEOUT} seconds}"
  fi
  [[ -z "$strict" ]] || _save_repository

  install_timer
}

# The address goes through the environment, not through an argument.
_save_repository() {
  ADDRESS="$repository" yq -i '.backup.repository = strenv(ADDRESS)' "$config_file" || die "could not write ${config_file}"
  chmod 600 "$config_file"
}

# Nightly run through systemd. Skipped where there is no systemd (a laptop).
install_timer() {
  if [[ ! -d "${QUARANTINE_HOST_ROOT:-}/run/systemd/system" || "$(id -u)" != "0" ]]; then
    warn "no systemd here (or not root) — schedule 'quarantine backup run' yourself"
    return 0
  fi
  cat > "${QUARANTINE_HOST_ROOT:-}/etc/systemd/system/quarantine-backup.service" <<EOF
[Unit]
Description=quarantine backup (${env})
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
Environment=QUARANTINE_CONFIG_FILE=${config_file}
ExecStart=/usr/local/bin/quarantine backup run
EOF
  cat > "${QUARANTINE_HOST_ROOT:-}/etc/systemd/system/quarantine-backup.timer" <<'EOF'
[Unit]
Description=Nightly quarantine backup

[Timer]
OnCalendar=*-*-* 02:30:00
RandomizedDelaySec=15min
Persistent=true

[Install]
WantedBy=timers.target
EOF
  _install_unit quarantine-backup-drill "quarantine: monthly restore drill" "backup drill" \
    'OnCalendar=*-*-01 04:30:00' 'RandomizedDelaySec=1h' 'Persistent=true'
  systemctl daemon-reload
  systemctl enable --now quarantine-backup.timer quarantine-backup-drill.timer >/dev/null
  log "nightly backup and monthly drill scheduled (systemctl list-timers 'quarantine-backup*')"
}

# --- run -------------------------------------------------------------------

do_run() {
  require_ready
  acquire_lock "$org_root" "${env}-backup"

  local failed=0 vol
  local -a volumes=() mounts=() paths=()

  rm -rf "$staging_dir"
  mkdir -p "$staging_dir/postgres" "$staging_dir/sqlite"
  chmod 700 "$backup_dir" "$staging_dir"
  # The staging copy holds plain data: never leave it behind.
  trap_add "rm -rf '${staging_dir}'"

  local vol_list
  vol_list="$(volumes_to_back_up)" || die "could not work out which volumes to back up"
  while IFS= read -r vol; do
    [[ -n "$vol" ]] && volumes+=("$vol")
  done <<< "$vol_list"
  log "backing up ${#volumes[@]} volume(s)"

  # 1. Postgres
  if docker inspect "$postgres_container" >/dev/null 2>&1; then
    log "dumping Postgres, one file per database"
    dump_postgres "${staging_dir}/postgres" || failed=1
  else
    warn "no ${postgres_container} container — Postgres is NOT in this backup"
    failed=1
  fi

  # 2. SQLite databases. Mounted read-write on purpose: SQLite needs to
  # take its locks to read a database another process is writing.
  if (( ${#volumes[@]} > 0 )); then
    log "copying SQLite databases"
    local -a sqlite_mounts=()
    for vol in "${volumes[@]}"; do
      sqlite_mounts+=(-v "${vol}:/volumes/${vol}")
    done
    if ! docker run --rm -i "${sqlite_mounts[@]}" -v "${staging_dir}:/staging" \
        "$SQLITE_IMAGE" python - <<< "$SQLITE_COPY_SCRIPT" >&2; then
      warn "at least one SQLite database could not be copied cleanly"
      failed=1
    fi
  fi

  # 3. Everything goes to the repository in one snapshot.
  for vol in "${volumes[@]}"; do
    mounts+=(--mount "${vol}:/volumes/${vol}:ro")
    paths+=("/volumes/${vol}")
  done
  mounts+=(--mount "${staging_dir}:/staging:ro")
  paths+=(/staging)
  local extra_list item
  if extra_list="$(backup_extra_paths "$org_root" "$env" "$plaintext_file")"; then
    while IFS= read -r item; do
      [[ -n "$item" ]] || continue
      mounts+=(--mount "${item}:/host/$(basename "$item"):ro")
      paths+=("/host/$(basename "$item")")
    done <<< "$extra_list"
  else
    warn "extensions/hooks/backup-paths.sh failed — its folders are NOT in this backup"
    failed=1
  fi
  # The VPN folder is always stored as /host/vpn. Its lock file is skipped.
  local vpn_dir
  vpn_dir="$(backup_vpn_path "$org_root" "$env")"
  if [[ -n "$vpn_dir" ]]; then
    mounts+=(--mount "${vpn_dir}:/host/vpn:ro")
    paths+=(/host/vpn)
  fi
  mounts+=(--mount "${config_file}:/host/quarantine.yaml:ro")
  paths+=(/host/quarantine.yaml)

  log "uploading to $(_shown)"
  local rc=0 state=complete
  (( failed )) && state=incomplete
  restic "${mounts[@]}" backup --tag "$env" --tag "$state" --exclude /host/vpn/.lock "${paths[@]}" >&2 || rc=$?
  # restic exits 3 when the backup was saved but some files could not be read.
  if (( rc == 3 )); then
    warn "some files could not be read — the backup is saved without them"
    failed=1
    restic tag --tag "${env},complete" --remove complete --add incomplete latest >&2 \
      || warn "could not mark that backup as incomplete"
  elif (( rc != 0 )); then
    die "upload failed — nothing new was saved"
  fi

  log "removing old backups"
  # Only complete backups count towards what is kept. Otherwise a broken
  # run could push out the good backup from the same day.
  local keep_list
  local -a keep=()
  keep_list="$(keep_args)" || die "invalid backup retention settings"
  mapfile -t keep <<< "$keep_list"
  (( ${#keep[@]} >= 2 )) || die "backup retention keeps nothing — set at least one of backup.keep_daily/weekly/monthly"
  restic forget --tag "${env},complete" --group-by host "${keep[@]}" >&2 \
    && restic forget --tag "${env},incomplete" --group-by host --keep-last 2 --prune >&2 \
    || warn "could not remove old backups (the new one is saved)"

  if (( failed )); then
    die "backup saved, but incomplete — see the warnings above"
  fi

  date -u +%Y-%m-%dT%H:%M:%SZ > "$last_success_file"
  local ping_url
  ping_url="$(yq_get "$config_file" '.backup.ping_url')"
  if [[ -n "$ping_url" ]]; then
    curl -fsS -m 10 -o /dev/null "$ping_url" || warn "could not reach the ping URL"
  fi
  log "backup complete"
}

# --- list / status ---------------------------------------------------------

do_list() {
  require_ready
  restic snapshots --tag "$env"
}

# _iso_to_epoch <YYYY-MM-DDTHH:MM:SSZ> — GNU date first, BSD date (macOS)
# as the fallback.
_iso_to_epoch() {
  date -u -d "$1" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s
}

# WAL waiting in the spool longer than this makes `status` fail: the
# pushes, every minute, are failing.
MAX_SPOOL_WAIT_MINUTES=15
# A drill runs monthly; older than this, `status` warns.
MAX_DRILL_AGE_DAYS=45

do_status() {
  require_ready
  if [[ ! -f "$last_success_file" ]]; then
    die "no successful backup recorded on this host"
  fi
  local last now age_hours oldest wait_s
  local -a problems=()
  last="$(cat "$last_success_file")"
  now="$(date -u +%s)"
  age_hours=$(( (now - $(_iso_to_epoch "$last")) / 3600 ))
  printf 'last successful backup: %s (%s hour(s) ago)\n' "$last" "$age_hours"
  printf 'repository: %s\n' "$(_shown)"
  (( age_hours <= MAX_AGE_HOURS )) || problems+=("last successful backup is older than ${MAX_AGE_HOURS} hours")

  if [[ -n "$pitr_repository" ]]; then
    printf 'point-in-time recovery: %s\n' "$pitr_repository"
    if ! docker exec "$postgres_container" test -f "${SPOOL}/enabled"; then
      problems+=("WAL archiving is off (no ${SPOOL}/enabled): run 'quarantine backup pitr-init ${pitr_repository}'")
    fi
    # The oldest WAL file still waiting to be sent, and for how long.
    oldest="$(docker exec "$postgres_container" sh -c \
      "cd ${SPOOL} && ls | grep -v -e '^enabled\$' -e '\\.part\$' | sort | head -n 1" 2>/dev/null || true)"
    if [[ -n "$oldest" ]]; then
      wait_s="$(docker exec "$postgres_container" sh -c "echo \$(( \$(date +%s) - \$(stat -c %Y '${SPOOL}/${oldest}') ))" 2>/dev/null || echo 0)"
      printf 'WAL waiting to be sent since: %s minute(s)\n' "$(( wait_s / 60 ))"
      (( wait_s <= MAX_SPOOL_WAIT_MINUTES * 60 )) \
        || problems+=("WAL has waited more than ${MAX_SPOOL_WAIT_MINUTES} minutes to be sent: pitr-push is failing (journalctl -u quarantine-pitr-push)")
    fi
    if [[ -f "$last_pitr_backup_file" ]]; then
      last="$(cat "$last_pitr_backup_file")"
      age_hours=$(( (now - $(_iso_to_epoch "$last")) / 3600 ))
      printf 'last base backup: %s (%s hour(s) ago)\n' "$last" "$age_hours"
      (( age_hours <= MAX_AGE_HOURS )) || problems+=("last base backup is older than ${MAX_AGE_HOURS} hours")
    else
      problems+=("no base backup recorded on this host: run 'quarantine backup pitr-backup full'")
    fi
  fi

  # A warning, not a failure: a drill runs monthly, and an older setup may
  # not have run one yet.
  if [[ -f "$last_drill_file" ]]; then
    last="$(cat "$last_drill_file")"
    age_hours=$(( (now - $(_iso_to_epoch "$last")) / 3600 ))
    printf 'last passed drill: %s (%s day(s) ago)\n' "$last" "$(( age_hours / 24 ))"
    (( age_hours <= MAX_DRILL_AGE_DAYS * 24 )) || warn "no drill has passed in ${MAX_DRILL_AGE_DAYS} days: run 'quarantine backup drill'"
  else
    printf 'last passed drill: never\n'
    warn "no drill has passed on this host: run 'quarantine backup drill'"
  fi

  (( ${#problems[@]} == 0 )) && return 0
  local p
  for p in "${problems[@]}"; do warn "$p"; done
  die "backup status: ${#problems[@]} problem(s)"
}

# --- restore ---------------------------------------------------------------

# Copies a whole snapshot into a directory. Changes nothing that is running.
do_restore() {
  [[ $# -eq 2 ]] || die "usage: quarantine backup restore <snapshot|latest> <empty-directory>"
  require_ready
  local snapshot="$1" target="$2"
  mkdir -p "$target"
  [[ -z "$(ls -A "$target")" ]] || die "target directory is not empty: ${target}"
  target="$(cd "$target" && pwd)"
  local -a pick=()
  mapfile -t pick < <(latest_filter "$snapshot")
  restic --mount "${target}:/target" restore "${pick[@]}" "$snapshot" --target /target >&2
  log "restored into ${target} (volumes/, staging/postgres/<database>.dump and globals.sql, staging/sqlite/, host/)"
}

# Puts one volume back the way it was in a snapshot.
do_restore_volume() {
  [[ $# -eq 2 ]] || die "usage: quarantine backup restore-volume <snapshot|latest> <volume>"
  require_ready
  local snapshot="$1" vol="$2" users
  local -a pick=()
  mapfile -t pick < <(latest_filter "$snapshot")

  # "snapshot:/path" fails when the path is missing. A plain "ls snapshot
  # /path" does not: it just lists nothing.
  restic ls "${pick[@]}" "${snapshot}:/volumes/${vol}" >/dev/null 2>&1 \
    || die "volume '${vol}' is not in snapshot '${snapshot}' (see 'quarantine backup list')"

  users="$(docker ps --filter "volume=${vol}" --format '{{.Names}}' | tr '\n' ' ')"
  [[ -z "${users// }" ]] || die "stop the container(s) using this volume first: ${users}"

  warn "this replaces everything in volume '${vol}' with its content from snapshot '${snapshot}'"
  if [[ "${QUARANTINE_ASSUME_YES:-}" != "true" ]]; then
    confirm_typed "Type the volume name to continue" "$vol" || die "confirmation failed — aborted"
  fi

  docker volume create "$vol" >/dev/null

  # Step 1 restores the files. Step 2 puts the clean SQLite copies over the
  # raw ones and removes leftover journal files, which belong to the raw
  # copies and would corrupt the clean ones.
  local has_sqlite=0
  restic ls "${pick[@]}" "${snapshot}:/staging/sqlite/${vol}" >/dev/null 2>&1 && has_sqlite=1

  local script
  script="set -eu
restic restore ${pick[*]} \"${snapshot}:/volumes/${vol}\" --target /target --delete
owner=\$(restic dump ${pick[*]} \"${snapshot}\" /staging/volume-owners 2>/dev/null | awk -v v=\"${vol}\" '\$1 == v { print \$2 \":\" \$3 \" \" \$4 }')
if [ -n \"\$owner\" ]; then
  chown \"\${owner% *}\" /target
  chmod \"\${owner#* }\" /target
fi
if [ \"${has_sqlite}\" = 1 ]; then
  mkdir /overlay
  restic restore ${pick[*]} \"${snapshot}:/staging/sqlite/${vol}\" --target /overlay
  cd /overlay
  find . -type f | while IFS= read -r f; do
    cp -p \"\$f\" \"/target/\$f\"
    rm -f \"/target/\$f-wal\" \"/target/\$f-shm\" \"/target/\$f-journal\"
  done
fi"

  local -a docker_args=(run --rm --network host --hostname "quarantine-${env}"
    -e RESTIC_PASSWORD -e RESTIC_REPOSITORY
    -v "quarantine-restic-cache:/root/.cache/restic"
    -v "${vol}:/target" --entrypoint /bin/sh)
  local repo_in_container="$repository"
  [[ -d "$ssh_dir" ]] && docker_args+=(-v "${ssh_dir}:/root/.ssh")
  if [[ "$repository" == /* ]]; then
    docker_args+=(-v "${repository}:/repo")
    repo_in_container="/repo"
  fi
  RESTIC_PASSWORD="$password" RESTIC_REPOSITORY="$repo_in_container" \
    docker "${docker_args[@]}" "$RESTIC_IMAGE" -c "$script" >&2

  log "volume '${vol}' restored — start its container(s) again"
}

# Restores one database from a backup, next to the one in use: into
# <database>_restored, owned by the same role. Nothing else is touched.
# `--swap` then puts it in place, keeping the old one as
# <database>_before_<time> until someone drops it.
do_restore_db() {
  [[ $# -eq 2 ]] || die "usage: quarantine backup restore-db <database> <snapshot|latest>, then quarantine backup restore-db <database> --swap"
  local db="$1" what="$2"
  # Room for "_before_YYYYmmddHHMMSS" within Postgres's 63 characters.
  [[ "$db" =~ ^[a-z][a-z0-9_]{0,39}$ ]] \
    || die "invalid database name '${db}' (lower case letters, digits and _, at most 40)"
  docker inspect "$postgres_container" >/dev/null 2>&1 \
    || die "postgres container not running: ${postgres_container}"
  local restored="${db}_restored"
  if [[ "$what" == --swap ]]; then
    _swap_restored "$db" "$restored"
    return
  fi

  require_ready
  local -a pick=()
  mapfile -t pick < <(latest_filter "$what")
  # restic's <snapshot>:<path> form takes directories only: list the
  # directory and look for the file.
  local files
  files="$(restic ls "${pick[@]}" "$what" /staging/postgres 2>/dev/null)" \
    || die "could not list snapshot '${what}' (see 'quarantine backup list')"
  if ! grep -Fxq "/staging/postgres/${db}.dump" <<<"$files"; then
    if grep -Fxq /staging/postgres/dumpall.sql <<<"$files"; then
      die "snapshot '${what}' predates the dumps per database: it holds one dump of every database (see 'Postgres' in docs/site/guides/backups.md)"
    fi
    die "database '${db}' is not in snapshot '${what}' (see 'quarantine backup list')"
  fi

  # The same owner as the database in use, or the role of that name (a
  # database that is gone, on a new server after `quarantine start`).
  local owner
  owner="$(_psql_admin <<SQL
SELECT coalesce(
  (SELECT pg_catalog.pg_get_userbyid(datdba) FROM pg_catalog.pg_database WHERE datname = '${db}'),
  (SELECT rolname FROM pg_catalog.pg_roles WHERE rolname = '${db}'));
SQL
)" || die "could not read the owner of database '${db}'"
  [[ -n "$owner" ]] || die "no database or role named '${db}': restore the roles (globals.sql) or run 'quarantine start' first"
  [[ "$owner" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "unexpected owner '${owner}' of database '${db}'"

  log "restoring database ${db} from snapshot ${what} into ${restored} (owner ${owner})"
  _psql_admin >/dev/null <<SQL || die "could not create ${restored}: if it is left from an earlier restore, swap it in (--swap) or drop it"
CREATE DATABASE "${restored}" OWNER "${owner}" TEMPLATE template0;
REVOKE CONNECT ON DATABASE "${restored}" FROM PUBLIC;
GRANT CONNECT ON DATABASE "${restored}" TO "${owner}";
SELECT 'GRANT CONNECT ON DATABASE "${restored}" TO quarantine_monitor'
WHERE EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'quarantine_monitor')
\gexec
SQL
  if ! restic dump "${pick[@]}" "$what" "/staging/postgres/${db}.dump" \
      | docker exec -i "$postgres_container" pg_restore -U "${POSTGRES_ADMIN_USER:-postgres}" \
          -d "$restored" --exit-on-error; then
    _psql_admin >/dev/null <<<"DROP DATABASE IF EXISTS \"${restored}\" WITH (FORCE);" || true
    die "restoring ${db} failed; ${restored} was dropped and ${db} is unchanged"
  fi
  log "restored into ${restored}; ${db} is unchanged. Look at it, then stop the app and run: quarantine backup restore-db ${db} --swap"
}

# _swap_restored <database> <restored> — renames both in one transaction.
# Refuses while anything is connected to either: the app must be stopped.
_swap_restored() {
  local db="$1" restored="$2" counts before has_restored has_db connected
  counts="$(_psql_admin <<SQL
SELECT (SELECT count(*) FROM pg_catalog.pg_database WHERE datname = '${restored}'),
       (SELECT count(*) FROM pg_catalog.pg_database WHERE datname = '${db}'),
       (SELECT count(*) FROM pg_catalog.pg_stat_activity WHERE datname IN ('${db}', '${restored}'));
SQL
)" || die "could not read the databases"
  IFS='|' read -r has_restored has_db connected <<<"$counts"
  [[ "$has_restored" == 1 ]] || die "no ${restored} to swap in: run 'quarantine backup restore-db ${db} <snapshot>' first"
  (( connected == 0 )) \
    || die "${connected} connection(s) to ${db} or ${restored}: stop the app's containers first (docker ps --filter network=quarantine-db)"
  before="${db}_before_$(date -u +%Y%m%d%H%M%S)"

  warn "this puts ${restored} in place of ${db}; the current ${db} is kept as ${before}"
  if [[ "${QUARANTINE_ASSUME_YES:-}" != "true" ]]; then
    confirm_typed "Type the database name to continue" "$db" || die "confirmation failed — aborted"
  fi
  {
    echo "BEGIN;"
    [[ "$has_db" == 1 ]] && echo "ALTER DATABASE \"${db}\" RENAME TO \"${before}\";"
    echo "ALTER DATABASE \"${restored}\" RENAME TO \"${db}\";"
    echo "COMMIT;"
  } | _psql_admin >/dev/null || die "the swap failed; nothing was renamed"
  if [[ "$has_db" == 1 ]]; then
    log "${db} is the restored copy now; the old one is ${before}. Once the app looks right: docker exec quarantine-postgres psql -U ${POSTGRES_ADMIN_USER:-postgres} -c 'DROP DATABASE \"${before}\"'"
  else
    log "${db} is the restored copy now"
  fi
  log "start the app's containers again"
}

# --- drill -----------------------------------------------------------------

# The checks after a restore, in sh, on a Postgres listening on /tmp only:
# every database answers, and how many tables it has. A failure fails.
# DRILL_USER is the copy's admin role.
read -r -d '' DRILL_CHECK_SCRIPT <<'SCRIPT' || true
set -eu
dbs="$(psql -h /tmp -U "$DRILL_USER" -d postgres -v ON_ERROR_STOP=1 -Atc "SELECT datname FROM pg_database WHERE datallowconn AND NOT datistemplate ORDER BY 1")"
for db in $dbs; do
  tables="$(psql -h /tmp -U "$DRILL_USER" -d "$db" -v ON_ERROR_STOP=1 -Atc "SELECT count(*) FROM pg_catalog.pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema')")" || exit 1
  echo "  ${db}: ${tables} table(s)"
done
SCRIPT

# The nightly dumps, restored into an empty Postgres in a container with no
# network, the way docs/site/guides/backups.md restores them: the roles
# first, then each database with its owner, rights and settings (--create).
# The dumps are mounted at /dumps. Every dump must load, and every database
# must be there afterwards.
read -r -d '' DRILL_DUMPS_SCRIPT <<'SCRIPT' || true
set -eu
if [ ! -f /dumps/globals.sql ]; then
  echo "the latest backup has no globals.sql: it predates the dumps per database, run 'quarantine backup run' first" >&2
  exit 1
fi
set -- /dumps/*.dump
if [ ! -e "$1" ]; then
  echo "the latest backup has no database dumps" >&2
  exit 1
fi
initdb -D /tmp/drill -U postgres --auth=trust >/dev/null
pg_ctl -D /tmp/drill -w -l /tmp/drill.log start -o "-c listen_addresses= -c unix_socket_directories=/tmp" >/dev/null
# The admin role exists already when it is called postgres; nothing else
# may fail.
psql -h /tmp -U postgres -d postgres -q -f /dumps/globals.sql >/dev/null 2>/tmp/globals.err || true
if grep ERROR /tmp/globals.err | grep -qv 'role "postgres" already exists'; then
  cat /tmp/globals.err >&2
  exit 1
fi
for f in "$@"; do
  db="$(basename "$f" .dump)"
  if [ "$db" = postgres ]; then
    pg_restore -h /tmp -U postgres -d postgres --exit-on-error "$f"
  else
    pg_restore -h /tmp -U postgres -d postgres --create --exit-on-error "$f"
  fi
done
for f in "$@"; do
  db="$(basename "$f" .dump)"
  [ "$(psql -h /tmp -U postgres -d postgres -Atc "SELECT count(*) FROM pg_database WHERE datname = '$db'")" = 1 ] \
    || { echo "database ${db} is missing after the restore" >&2; exit 1; }
done
DRILL_USER=postgres sh -c "$DRILL_CHECK"
pg_ctl -D /tmp/drill -w stop -m fast >/dev/null
SCRIPT

# The latest base backup plus every WAL after it, restored by pgBackRest
# into the container itself (never the server's data), with archiving off
# so the copy writes nothing to the repository.
read -r -d '' DRILL_PITR_SCRIPT <<'SCRIPT' || true
set -eu
pgbackrest version
pgbackrest verify
export PGBACKREST_PG1_PATH=/tmp/drill
mkdir -m 700 /tmp/drill
pgbackrest restore --type=default --archive-mode=off
if ! pg_ctl -D /tmp/drill -w -t 86400 -l /tmp/drill.log start \
    -o "-c listen_addresses= -c unix_socket_directories=/tmp -c max_connections=$PITR_MAX_CONNECTIONS" >/dev/null; then
  tail -n 30 /tmp/drill.log >&2
  exit 1
fi
until [ "$(psql -h /tmp -U "$PGBACKREST_PG1_USER" -d postgres -Atc 'SELECT pg_is_in_recovery()' 2>/dev/null)" = f ]; do
  if ! pg_ctl -D /tmp/drill status >/dev/null; then
    tail -n 30 /tmp/drill.log >&2
    exit 1
  fi
  # Paused replay never ends by itself (a setting lower than when the WAL
  # was written, such as max_connections).
  if [ "$(psql -h /tmp -U "$PGBACKREST_PG1_USER" -d postgres -Atc 'SELECT pg_get_wal_replay_pause_state()' 2>/dev/null)" = paused ]; then
    tail -n 30 /tmp/drill.log >&2
    pg_ctl -D /tmp/drill -w stop -m fast >/dev/null || true
    exit 1
  fi
  sleep 2
done
DRILL_USER="$PGBACKREST_PG1_USER" sh -c "$DRILL_CHECK"
pg_ctl -D /tmp/drill -w stop -m fast >/dev/null
SCRIPT

# Restores the latest backups somewhere they cannot hurt, and checks that
# every database comes back. A drill that has never passed means there is
# no backup. Monthly through systemd, after `backup init`.
do_drill() {
  [[ $# -eq 0 ]] || die "usage: quarantine backup drill"
  require_ready
  acquire_lock "$org_root" "${env}-drill"
  local start took image work ping_url failed=0
  start="$(date +%s)"

  log "drill: restoring the latest nightly dumps into a throwaway Postgres"
  work="${backup_dir}/drill"
  rm -rf "$work"
  mkdir -p "$work"
  chmod 700 "$backup_dir" "$work"
  # Plain data: never leave it behind.
  trap_add "rm -rf '${work}'"
  restic --mount "${work}:/target" restore --tag "${env},complete" latest \
    --include /staging/postgres --target /target >&2 \
    || die "drill failed: could not restore the latest backup's dumps"
  [[ -d "${work}/staging/postgres" ]] || die "drill failed: the latest backup has no Postgres dumps"
  # The throwaway Postgres runs as postgres; the files keep the modes they
  # were backed up with. $work itself stays closed to everyone but root.
  chmod -R a+rX "${work}/staging/postgres"
  # The postgres container's own image, so the dumps load into the same
  # Postgres; the pinned one when it is not running.
  image="$(docker inspect -f '{{.Config.Image}}' "$postgres_container" 2>/dev/null \
    || yq '.services.postgres.image' "${CORE_ROOT}/infra/data/postgres/compose.yaml")"
  if ! DRILL_CHECK="$DRILL_CHECK_SCRIPT" docker run --rm -i --network none --user postgres -e DRILL_CHECK \
      -v "${work}/staging/postgres:/dumps:ro" "$image" sh -c "$DRILL_DUMPS_SCRIPT" >&2; then
    warn "drill: the nightly dumps did NOT restore"
    failed=1
  fi
  rm -rf "$work"

  if [[ -n "$pitr_repository" ]]; then
    log "drill: restoring the latest base backup and WAL from ${pitr_repository} into a throwaway container"
    require_pitr
    pitr_env
    export DRILL_CHECK="$DRILL_CHECK_SCRIPT"
    PITR_ENV_NAMES+=(DRILL_CHECK)
    if ! pitr_run --no-pg "$DRILL_PITR_SCRIPT" >&2; then
      warn "drill: point-in-time recovery did NOT restore"
      failed=1
    fi
  fi

  took=$(( $(date +%s) - start ))
  (( failed == 0 )) || die "drill failed after ${took}s — see the warnings above"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$last_drill_file"
  ping_url="$(yq_get "$config_file" '.backup.drill_ping_url')"
  if [[ -n "$ping_url" ]]; then
    curl -fsS -m 10 -o /dev/null "$ping_url" || warn "could not reach the drill ping URL"
  fi
  log "drill passed in ${took}s"
}

# --- point-in-time recovery: commands --------------------------------------

# One-time setup: the repository, the encryption password, the stanza
# (pgBackRest's name for this Postgres), archiving on, and the timers. The
# first full backup is left to the operator (`pitr-backup full`).
do_pitr_init() {
  [[ $# -eq 1 ]] || die "usage: quarantine backup pitr-init <repository>   (s3:<endpoint>/<bucket>[/<path>], sftp:<user>@<host>:/<path>, or a path on another disk)"
  # The nightly backup comes first: the drill and status check it too, and
  # it is what restores one database or a server from before PITR.
  require_ready
  [[ "$pitr_archive_timeout" =~ ^[1-9][0-9]{0,5}(s|min)$ ]] \
    || die "backup.pitr_archive_timeout must be like 60s or 5min, got '${pitr_archive_timeout}'"
  acquire_lock "$org_root" "${env}-backup"
  docker inspect "$postgres_container" >/dev/null 2>&1 \
    || die "postgres container not running: ${postgres_container}"
  [[ -n "$(_pg_volume "$SPOOL")" && -n "$(_pg_volume "$PG_SOCKET")" ]] \
    || die "the postgres container has no WAL spool or socket volume yet: run 'quarantine start' with this release first"
  # Already on (a re-run, to check it or after fixing the repository): a
  # failure below must not stop archiving or delete WAL not yet sent.
  local previous="$pitr_repository"
  pitr_repository="$1"
  mkdir -p "$backup_dir"
  chmod 700 "$backup_dir"

  if [[ -z "$(secrets_get "$plaintext_file" '.core.backup.pitr_cipher_pass')" ]]; then
    log "generating the encryption password (.core.backup.pitr_cipher_pass)"
    _secret_put '.core.backup.pitr_cipher_pass' "$(gen_password 64)"
    warn "secrets.sops.yaml changed on this host — commit it through a PR before the next deploy"
  fi
  case "$pitr_repository" in
    s3:*)
      # The key comes from the environment of this one command, so it is
      # never typed on a command line (docs/site/guides/point-in-time-recovery.md).
      if [[ -z "$(secrets_get "$plaintext_file" '.core.backup.pitr_s3_key')" ]]; then
        [[ -n "${PITR_S3_KEY:-}" && -n "${PITR_S3_KEY_SECRET:-}" ]] \
          || die "set PITR_S3_KEY and PITR_S3_KEY_SECRET for this command: the S3 key is stored in secrets.sops.yaml"
        _secret_put '.core.backup.pitr_s3_key' "$PITR_S3_KEY"
        _secret_put '.core.backup.pitr_s3_key_secret' "$PITR_S3_KEY_SECRET"
        warn "secrets.sops.yaml changed on this host — commit it through a PR before the next deploy"
      fi
      ;;
    sftp:*)
      require_cmd ssh-keygen ssh-keyscan
      mkdir -p "$pitr_ssh_dir"
      chmod 700 "$pitr_ssh_dir"
      [[ -f "${pitr_ssh_dir}/id_ed25519" ]] \
        || ssh-keygen -q -t ed25519 -N '' -C "quarantine-pitr-${env}" -f "${pitr_ssh_dir}/id_ed25519"
      ;;
    /*)
      mkdir -p "$pitr_repository"
      chown "${PG_UID}:${PG_UID}" "$pitr_repository"
      chmod 700 "$pitr_repository"
      ;;
  esac
  pitr_env
  if [[ "$pitr_repository" == sftp:* ]]; then
    # The server's key as seen now is the one accepted from then on.
    if [[ ! -s "${pitr_ssh_dir}/known_hosts" ]]; then
      ssh-keyscan -p "$PGBACKREST_REPO1_SFTP_HOST_PORT" "$PGBACKREST_REPO1_SFTP_HOST" > "${pitr_ssh_dir}/known_hosts" 2>/dev/null \
        || die "could not reach ${PGBACKREST_REPO1_SFTP_HOST}:${PGBACKREST_REPO1_SFTP_HOST_PORT} for its host key"
    fi
    chown -R "${PG_UID}:${PG_UID}" "$pitr_ssh_dir"
    log "SSH public key for the backup server (add it to ${PGBACKREST_REPO1_SFTP_HOST_USER}'s authorized_keys there, then run pitr-init again):"
    cat "${pitr_ssh_dir}/id_ed25519.pub" >&2
  fi
  pitr_image >/dev/null
  local was_archiving=0
  docker exec "$postgres_container" test -f "${SPOOL}/enabled" && was_archiving=1

  log "switching WAL archiving on"
  # check waits until a WAL file reaches the repository. The repository is
  # saved in the host config only once it passes.
  if ! { docker exec -u 0 "$postgres_container" chown postgres:postgres "$SPOOL" \
      && docker exec -u postgres "$postgres_container" touch "${SPOOL}/enabled" \
      && pitr_run "set -e
pgbackrest stanza-create
${PITR_WITH_PUSHER}" pgbackrest check; }; then
    if [[ -n "$previous" && "$was_archiving" == 1 ]]; then
      die "the check failed: see the error above. Point-in-time recovery stays as it was (backup.pitr_repository: ${previous}), and WAL not yet sent stays in the spool"
    fi
    (( was_archiving )) || docker exec -u postgres "$postgres_container" rm -f "${SPOOL}/enabled" || true
    # WAL from this attempt only: with a repository configured before, the
    # spool may hold WAL that is still to be sent there.
    [[ -n "$previous" ]] \
      || docker exec -u postgres "$postgres_container" sh -c "cd ${SPOOL} && rm -f 0* *.part *.history *.backup" || true
    die "point-in-time recovery is NOT on: see the error above, then run 'quarantine backup pitr-init ${pitr_repository}' again"
  fi
  # The last base backup was taken in the old repository: the new one has
  # none until pitr-backup runs, and status says so.
  [[ -n "$previous" && "$previous" != "$pitr_repository" ]] && rm -f "$last_pitr_backup_file"
  yq_set_inplace "$config_file" '.backup.pitr_repository' "$pitr_repository"
  _psql_admin >/dev/null <<SQL \
    || warn "could not set archive_timeout: WAL leaves the server only when a 16 MB file fills up"
ALTER SYSTEM SET archive_timeout = '${pitr_archive_timeout}';
SELECT pg_reload_conf();
SQL
  log "WAL now goes to ${pitr_repository}"

  if _has_systemd; then
    _install_unit quarantine-pitr-push "quarantine: send WAL off the server" "backup pitr-push" \
      'OnBootSec=2min' 'OnUnitActiveSec=1min' 'AccuracySec=10s'
    _install_unit quarantine-pitr-backup "quarantine: base backup for point-in-time recovery" "backup pitr-backup" \
      'OnCalendar=*-*-* 03:15:00' 'RandomizedDelaySec=15min' 'Persistent=true'
    _install_unit quarantine-backup-drill "quarantine: monthly restore drill" "backup drill" \
      'OnCalendar=*-*-01 04:30:00' 'RandomizedDelaySec=1h' 'Persistent=true'
    systemctl daemon-reload
    systemctl enable --now quarantine-pitr-push.timer quarantine-pitr-backup.timer quarantine-backup-drill.timer >/dev/null
    log "scheduled: WAL every minute, a base backup every night, a drill every month (systemctl list-timers 'quarantine-*')"
  else
    warn "no systemd here (or not root) — schedule 'quarantine backup pitr-push' every minute and 'quarantine backup pitr-backup' every night yourself"
  fi
  log "next: take the first full backup now (quarantine backup pitr-backup full), then run quarantine backup drill"
}

# Sends the WAL files waiting in the spool to the repository.
do_pitr_push() {
  [[ $# -eq 0 ]] || die "usage: quarantine backup pitr-push"
  require_pitr
  pitr_env
  pitr_run "$PITR_PUSH_SCRIPT" || die "could not send WAL to ${pitr_repository}: it waits in the spool until a push works"
}

# A base backup: full once a week (auto, the default), a differential one
# (what changed since the last full) the other nights.
do_pitr_backup() {
  [[ $# -le 1 ]] || die "usage: quarantine backup pitr-backup [full|diff|auto]"
  local type="${1:-auto}" info last_full now
  [[ "$type" =~ ^(full|diff|auto)$ ]] || die "usage: quarantine backup pitr-backup [full|diff|auto]"
  require_pitr
  acquire_lock "$org_root" "${env}-pitr-backup"
  pitr_env
  if [[ "$type" == auto ]]; then
    info="$(pitr_run 'pgbackrest --log-level-console=off --log-level-stderr=warn info --output=json')" || die "could not read the backups in ${pitr_repository}"
    last_full="$(yq -p json '([.[0].backup[]? | select(.type == "full") | .timestamp.stop] | max) // 0' <<<"$info")"
    now="$(date +%s)"
    type="diff"
    (( now - last_full >= 6 * 86400 + 12 * 3600 )) && type=full
  fi
  log "taking a ${type} base backup"
  pitr_run "$PITR_WITH_PUSHER" pgbackrest backup "--type=${type}" \
    || die "the ${type} base backup failed"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$last_pitr_backup_file"
  log "base backup done"
}

# Puts the whole Postgres back as it was at <target>. Every database goes
# back, Zitadel's included: the operator types the environment name.
do_pitr_restore() {
  [[ $# -eq 1 ]] || die 'usage: quarantine backup pitr-restore <latest|"YYYY-MM-DD HH:MM:SS+00">'
  local target="$1" type health i
  if [[ "$target" == latest ]]; then
    type="default"
  elif [[ "$target" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}(:?[0-9]{2})?$ ]]; then
    type="time"
  else
    die "the time must be like \"2026-12-24 15:04:05+00\" (with its offset from UTC), or latest"
  fi
  require_pitr
  # Nothing else may start Postgres or read its data meanwhile: not a
  # deploy or `quarantine start`, a backup or the nightly base backup.
  acquire_lock "$org_root" "$env"
  acquire_lock "$org_root" "${env}-backup"
  acquire_lock "$org_root" "${env}-pitr-backup"
  pitr_env

  warn "this puts EVERY database back as it was at ${target}: Zitadel and every app. What was written after that is gone."
  warn "To get one app's database back instead, use 'quarantine backup restore-db'."
  if [[ "${QUARANTINE_ASSUME_YES:-}" != "true" ]]; then
    confirm_typed "Type the environment name to continue" "$env" || die "confirmation failed — aborted"
  fi

  # The WAL file in use is archived only once it is closed; on shutdown
  # Postgres archives the closed ones. Then they are pushed.
  log "closing the current WAL file and stopping ${postgres_container}"
  _psql_admin >/dev/null <<<'SELECT pg_switch_wal();' \
    || warn "could not close the current WAL file: the last writes cannot be restored"
  docker stop -t 60 "$postgres_container" >/dev/null
  log "sending the last WAL files"
  pitr_run "$PITR_PUSH_SCRIPT" || warn "could not send the last WAL files: what they hold cannot be restored"
  # Replays in the pgBackRest container: the postgres image cannot fetch
  # WAL. The restored server keeps archiving (its new timeline must reach
  # the repository too), then the recovery settings are removed again.
  log "restoring (this takes as long as copying the data plus replaying the WAL)"
  if ! PITR_TYPE="$type" PITR_TARGET="$target" pitr_run --data-rw "$PITR_RESTORE_SCRIPT"; then
    die "the restore failed and ${postgres_container} is stopped. A time after the newest WAL cannot be reached: try an earlier one, or latest"
  fi
  log "starting ${postgres_container}"
  docker start "$postgres_container" >/dev/null
  for (( i = 0; i < 60; i++ )); do
    health="$(docker inspect -f '{{.State.Health.Status}}' "$postgres_container" 2>/dev/null || true)"
    [[ "$health" == healthy ]] && break
    sleep 2
  done
  [[ "$health" == healthy ]] || die "${postgres_container} did not become healthy: docker logs ${postgres_container}"
  log "Postgres is back as it was at ${target}"
  log "next: restart the apps (docker restart \$(docker ps -q --filter network=quarantine-db)), then take a full backup: quarantine backup pitr-backup full"
}

# Switches point-in-time recovery off. The repository keeps its backups.
do_pitr_disable() {
  [[ $# -eq 0 ]] || die "usage: quarantine backup pitr-disable"
  require_pitr
  acquire_lock "$org_root" "${env}-backup"
  docker exec -u postgres "$postgres_container" rm -f "${SPOOL}/enabled"
  docker exec -u postgres "$postgres_container" sh -c "cd ${SPOOL} && rm -f 0* *.part *.history *.backup" || true
  _psql_admin >/dev/null <<<$'ALTER SYSTEM RESET archive_timeout;\nSELECT pg_reload_conf();' || true
  if _has_systemd; then
    systemctl disable --now quarantine-pitr-push.timer quarantine-pitr-backup.timer >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/quarantine-pitr-{push,backup}.{service,timer}
    systemctl daemon-reload
  fi
  yq -i 'del(.backup.pitr_repository)' "$config_file"
  log "point-in-time recovery is off; the backups in ${pitr_repository} stay until you delete them"
}

case "$mode" in
  init) do_init "$@" ;;
  run) do_run "$@" ;;
  list) do_list "$@" ;;
  status) do_status "$@" ;;
  restore) do_restore "$@" ;;
  restore-volume) do_restore_volume "$@" ;;
  restore-db) do_restore_db "$@" ;;
  drill) do_drill "$@" ;;
  pitr-init) do_pitr_init "$@" ;;
  pitr-push) do_pitr_push "$@" ;;
  pitr-backup) do_pitr_backup "$@" ;;
  pitr-restore) do_pitr_restore "$@" ;;
  pitr-disable) do_pitr_disable "$@" ;;
  *) die "unknown mode: ${mode}" ;;
esac
