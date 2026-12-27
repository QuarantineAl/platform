#!/usr/bin/env bash
# provisioners/postgres-preview.sh — a PR preview's own database, for a
# needs_db app with `sandbox_db: own` in the catalog.
#
# Usage:
#   provisioners/postgres-preview.sh create <app> <pr>   prints the database name
#   provisioners/postgres-preview.sh drop   <app> <pr> [<created>]
#       with <created>, only while the mark still says that time: gc passes
#       what it listed, so a database a new `sandbox up` made since stays.
#   provisioners/postgres-preview.sh list
#       prints "<app> <pr> <created, Unix time>" for each preview database,
#       one per line, for `quarantine sandbox gc`; created is 0 for one
#       whose create stopped before the mark.
#
# The database is <app>_pr_<pr> (hyphens in the app's name become
# underscores, as for the app's own database), owned by the app's role, so
# the preview logs in with the app's usual password. The admin creates it:
# the app's role never gets CREATEDB. Only the owner and the metrics agent
# (quarantine_monitor, when it exists) may connect, as for the app's own
# database.
#
# A name alone does not prove a database is a preview's: app foo-pr-3's own
# database is also called foo_pr_3. So `create` marks the database with a
# comment, "quarantine-preview app=<app> pr=<pr> created=<Unix time>", and
# create, drop and list act only on databases that carry the marker for
# that app and pull request (provisioners/postgres.sh, in turn, never
# adopts a marked database as an app's own). Each `create` writes the mark
# again with the current time, which `sandbox gc` reads as the age.
# CREATE DATABASE cannot share a transaction with the COMMENT, so `create`
# also takes over an unmarked database the app's role owns, the trace of a
# create that stopped in between, and so does `drop`. `drop` ends the preview's connections
# first (DROP ... WITH (FORCE), Postgres 13+).
#
# Called by bin/quarantine's cmd_sandbox. Connects through the running
# postgres container's psql, like provisioners/postgres.sh.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
CORE_ROOT="$(cd -P "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
# shellcheck source=../lib/common.sh
source "${CORE_ROOT}/lib/common.sh"

require_bash4
require_cmd docker

usage() {
  die "usage: provisioners/postgres-preview.sh create <app> <pr>, drop <app> <pr> [<created>], or list"
}

mode="${1:-}"
postgres_container="quarantine-postgres"
admin_user="${POSTGRES_ADMIN_USER:-postgres}"

docker inspect "$postgres_container" >/dev/null 2>&1 \
  || die "postgres container not running: ${postgres_container}"

# _psql — runs stdin as the admin, stops at the first error.
_psql() {
  docker exec -i "$postgres_container" psql -U "$admin_user" -d postgres -v ON_ERROR_STOP=1 -qAt
}

marker_re='^quarantine-preview app=[a-z][a-z0-9-]* pr=[1-9][0-9]{0,8} created=[0-9]+$'

if [[ "$mode" == list ]]; then
  [[ $# -eq 1 ]] || usage
  _psql <<SQL | sed -E 's/^quarantine-preview app=([^ ]+) pr=([^ ]+) created=([^ ]+)$/\1 \2 \3/'
SELECT c FROM (
  SELECT pg_catalog.shobj_description(oid, 'pg_database') AS c FROM pg_catalog.pg_database
) d WHERE c ~ '${marker_re}' ORDER BY c;
-- Unfinished: <role>_pr_<n>, owned by <role>, no comment. App names have
-- no underscores, so the role's are the app's hyphens.
SELECT 'quarantine-preview app=' || replace(r.rolname, '_', '-')
       || ' pr=' || substring(d.datname FROM '_pr_([1-9][0-9]{0,8})\$') || ' created=0'
FROM pg_catalog.pg_database d JOIN pg_catalog.pg_roles r ON r.oid = d.datdba
WHERE d.datname ~ ('^' || r.rolname || '_pr_[1-9][0-9]{0,8}\$')
  AND pg_catalog.shobj_description(d.oid, 'pg_database') IS NULL
ORDER BY 1;
SQL
  exit 0
fi

[[ "$mode" == create || "$mode" == drop ]] || usage
[[ $# -eq 3 || ( "$mode" == drop && $# -eq 4 ) ]] || usage
app="$2" pr="$3" created="${4:-}"
[[ -z "$created" || "$created" =~ ^[0-9]{1,12}$ ]] || die "invalid creation time '${created}'"
# Both go into SQL names, so only these shapes are accepted.
[[ "$app" =~ ^[a-z][a-z0-9-]*$ ]] || die "invalid app name '${app}'"
[[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] || die "invalid pull request number '${pr}'"
role="$(printf '%s' "$app" | tr '-' '_')"
db="${role}_pr_${pr}"
(( ${#db} <= 63 )) || die "database name '${db}' is longer than Postgres allows (63)"

marker="quarantine-preview app=${app} pr=${pr} "
# _is_preview_sql — true when ${db} exists and carries this preview's marker.
_is_preview_sql="EXISTS (SELECT FROM pg_catalog.pg_database
  WHERE datname = '${db}'
    AND starts_with(coalesce(pg_catalog.shobj_description(oid, 'pg_database'), ''), '${marker}'))"
_exists_sql="EXISTS (SELECT FROM pg_catalog.pg_database WHERE datname = '${db}')"
# _unfinished_sql — true when ${db} is owned by the app's role and has no
# comment at all: a create that stopped between CREATE and COMMENT.
_unfinished_sql="EXISTS (SELECT FROM pg_catalog.pg_database
  WHERE datname = '${db}' AND pg_catalog.pg_get_userbyid(datdba) = '${role}'
    AND pg_catalog.shobj_description(oid, 'pg_database') IS NULL)"

if [[ "$mode" == create ]]; then
  log "ensuring preview database ${db} (owner ${role})"
  _psql >/dev/null <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${role}') THEN
    RAISE EXCEPTION 'role ${role} does not exist: run quarantine start with ${app} in the manifest first';
  END IF;
  IF ${_exists_sql} AND NOT ${_is_preview_sql} AND NOT ${_unfinished_sql} THEN
    RAISE EXCEPTION 'database ${db} exists and is not the preview database of ${app} #${pr}: refusing to use it';
  END IF;
END
\$\$;
SELECT 'CREATE DATABASE "${db}" OWNER "${role}"' WHERE NOT ${_exists_sql}
\gexec
SELECT format('COMMENT ON DATABASE %I IS %L', '${db}',
  '${marker}created=' || floor(extract(epoch FROM now()))::bigint)
\gexec
REVOKE CONNECT ON DATABASE "${db}" FROM PUBLIC;
GRANT CONNECT ON DATABASE "${db}" TO "${role}";
SELECT 'GRANT CONNECT ON DATABASE "${db}" TO quarantine_monitor'
WHERE EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'quarantine_monitor')
\gexec
SQL
  printf '%s\n' "$db"
else
  # With <created>: only the database gc listed, not one made since.
  if [[ -n "$created" ]]; then
    _drop_sql="EXISTS (SELECT FROM pg_catalog.pg_database WHERE datname = '${db}'
      AND pg_catalog.shobj_description(oid, 'pg_database') = '${marker}created=${created}')"
  else
    _drop_sql="(${_is_preview_sql} OR ${_unfinished_sql})"
  fi
  log "dropping preview database ${db}"
  _psql >/dev/null <<SQL
DO \$\$
BEGIN
  IF ${_exists_sql} AND NOT ${_is_preview_sql} AND NOT ${_unfinished_sql} THEN
    RAISE EXCEPTION 'database ${db} is not the preview database of ${app} #${pr}: refusing to drop it';
  END IF;
END
\$\$;
SELECT 'DROP DATABASE "${db}" WITH (FORCE)' WHERE ${_drop_sql}
\gexec
SQL
fi
