#!/usr/bin/env bash
# provisioners/postgres-preview.sh — a PR preview's own database, for a
# needs_db app with `sandbox_db: own` in the catalog.
#
# Usage:
#   provisioners/postgres-preview.sh create <app> <pr>   prints the database name
#   provisioners/postgres-preview.sh drop   <app> <pr>
#   provisioners/postgres-preview.sh list
#       prints every database named like a preview's (<name>_pr_<n>), one
#       per line, for `quarantine sandbox gc` to match against its apps.
#
# The database is <app>_pr_<pr> (hyphens in the app's name become
# underscores, as for the app's own database), owned by the app's role, so
# the preview logs in with the app's usual password. The admin creates it:
# the app's role never gets CREATEDB. Only the owner and the metrics agent
# (quarantine_monitor, when it exists) may connect, as for the app's own
# database. `drop` ends the preview's connections first (DROP ... WITH
# (FORCE), Postgres 13+) and never touches a name that isn't a preview's.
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
  die "usage: provisioners/postgres-preview.sh create|drop <app> <pr>, or list"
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

if [[ "$mode" == list ]]; then
  [[ $# -eq 1 ]] || usage
  _psql <<'SQL'
SELECT datname FROM pg_catalog.pg_database
WHERE datname ~ '^[a-z][a-z0-9_]*_pr_[1-9][0-9]*$' ORDER BY datname;
SQL
  exit 0
fi

[[ "$mode" == create || "$mode" == drop ]] || usage
[[ $# -eq 3 ]] || usage
app="$2" pr="$3"
# Both go into SQL names, so only these shapes are accepted.
[[ "$app" =~ ^[a-z][a-z0-9-]*$ ]] || die "invalid app name '${app}'"
[[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] || die "invalid pull request number '${pr}'"
role="$(printf '%s' "$app" | tr '-' '_')"
db="${role}_pr_${pr}"
(( ${#db} <= 63 )) || die "database name '${db}' is longer than Postgres allows (63)"

if [[ "$mode" == create ]]; then
  log "ensuring preview database ${db} (owner ${role})"
  _psql >/dev/null <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${role}') THEN
    RAISE EXCEPTION 'role ${role} does not exist: run quarantine start with ${app} in the manifest first';
  END IF;
END
\$\$;
SELECT 'CREATE DATABASE "${db}" OWNER "${role}"'
WHERE NOT EXISTS (SELECT FROM pg_catalog.pg_database WHERE datname = '${db}')
\gexec
REVOKE CONNECT ON DATABASE "${db}" FROM PUBLIC;
GRANT CONNECT ON DATABASE "${db}" TO "${role}";
SELECT 'GRANT CONNECT ON DATABASE "${db}" TO quarantine_monitor'
WHERE EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'quarantine_monitor')
\gexec
SQL
  printf '%s\n' "$db"
else
  log "dropping preview database ${db}"
  _psql >/dev/null <<SQL
DROP DATABASE IF EXISTS "${db}" WITH (FORCE);
SQL
fi
