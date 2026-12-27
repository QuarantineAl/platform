#!/usr/bin/env bash
# provisioners/postgres.sh — idempotently ensure a database + role exist on
# the shared Postgres instance (one per environment).
#
# Usage: provisioners/postgres.sh <org_root> <env> <plaintext_secrets_file> <name>
#   <name>  "zitadel" (core bootstrap) or a catalog.yaml app name (e.g. "uptime-kuma")
#
# Not app-specific: reads the target database/role name from <name> itself
# (hyphens -> underscores) and the password from the already-decrypted
# secrets file the caller passes in (see secrets_decrypt_to_tmpfs in
# lib/common.sh) — generating and persisting one via secrets_set if it's
# still a "CHANGEME..." placeholder or missing. Connects through the
# already-running postgres container's own psql via `docker exec`, so
# nothing beyond docker/yq/sops is required on the CLI host.
#
# Called directly for "zitadel" (its own db must exist before it can start
# — DSN mode doesn't auto-create it) and in a loop over catalog apps with
# needs_db: true (see bin/quarantine's cmd_start).
#
# Limits, set again on every run so a changed value takes effect:
#   - CONNECTION LIMIT: the catalog's db_connection_limit, else
#     POSTGRES_APP_CONNECTION_LIMIT (Zitadel: POSTGRES_ZITADEL_CONNECTION_LIMIT),
#     so one busy app cannot take every connection from the others.
#   - statement_timeout: the catalog's db_statement_timeout, else
#     POSTGRES_APP_STATEMENT_TIMEOUT. A default for the role, not a cap: a
#     migration or data move that needs longer runs
#     `SET statement_timeout = 0` in its own session. Zitadel gets none: its
#     own setup steps can run long.
#   - Only the owner (and quarantine_monitor, the metrics agent's read-only
#     role, when it exists) may connect to the database: PUBLIC loses
#     CONNECT, so a leaked app password opens no other app's database.
# Values come from environments/<env>/.env, which `quarantine start` writes
# from defaults.env and settings.env just before.

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
CORE_ROOT="$(cd -P "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
# shellcheck source=../lib/common.sh
source "${CORE_ROOT}/lib/common.sh"
# shellcheck source=../lib/catalog.sh
source "${CORE_ROOT}/lib/catalog.sh"

require_bash4
require_cmd docker sops yq

if [[ $# -ne 4 ]]; then
  die "usage: provisioners/postgres.sh <org_root> <env> <plaintext_secrets_file> <name>"
fi

org_root="$1"
env="$2"
plaintext_file="$3"
name="$4"

[[ -f "$plaintext_file" ]] || die "plaintext secrets file not found: $plaintext_file"

# This script is documented above as directly invocable with a bare 4th
# argument, not only reached via bin/quarantine's now-validated
# `app add`/manifest path — so validate here too, independent of any
# caller-side gate, before `name` is used to build SQL role/database names.
[[ "$name" == "zitadel" || "$name" =~ ^[a-z][a-z0-9-]*$ ]] \
  || die "invalid name '${name}': lowercase letters, digits, hyphens only, must start with a letter"

# sql_escape <value> — doubles single quotes for safe embedding in a
# single-quoted SQL string literal. Values normally come from gen_password()
# (alphanumeric only, nothing to escape), but a restore-flow secrets file
# could contain operator-supplied passwords with arbitrary characters, so
# this is defensive, not decorative.
sql_escape() {
  printf '%s' "$1" | sed "s/'/''/g"
}

# sql_ident <value> — doubles embedded double-quotes for safe embedding in a
# double-quoted SQL identifier (e.g. `"foo""bar"` for an identifier
# containing a literal `"`). Applied to db_role/db_name below, which
# ultimately derive from the `name` argument above.
sql_ident() {
  printf '%s' "$1" | sed 's/"/""/g'
}

db_role="$(printf '%s' "$name" | tr '-' '_')"
db_name="$db_role"

# _env_setting <KEY> <fallback> — KEY's value in the environment's
# generated .env, read the way compose reads it (surrounding quotes and a
# trailing " # comment" dropped); <fallback> when the .env is older than
# the key.
_env_setting() {
  local file="${org_root}/environments/${env}/.env" line val
  if [[ -f "$file" ]] && line="$(grep -E "^${1}=" "$file" | tail -n 1)" && [[ -n "$line" ]]; then
    val="${line#*=}"
    if [[ "$val" =~ ^\"([^\"]*)\" || "$val" =~ ^\'([^\']*)\' ]]; then
      val="${BASH_REMATCH[1]}"
    else
      val="${val%%[[:space:]]#*}"
      val="${val%"${val##*[![:space:]]}"}"
    fi
    printf '%s\n' "$val"
  else
    printf '%s\n' "$2"
  fi
}

# _catalog_setting <field> — the app's catalog field, empty when unset.
_catalog_setting() {
  local v
  v="$(yq eval ".apps[] | select(.name == \"${name}\") | .${1} // \"\"" "$(catalog_file "$CORE_ROOT" "$org_root")")" \
    || die "failed to read the catalog for '${name}' — check for syntax errors"
  printf '%s\n' "$v"
}

if [[ "$name" == "zitadel" ]]; then
  conn_limit="$(_env_setting POSTGRES_ZITADEL_CONNECTION_LIMIT 40)"
  conn_from="POSTGRES_ZITADEL_CONNECTION_LIMIT"
  stmt_timeout=""
else
  conn_limit="$(_catalog_setting db_connection_limit)"
  conn_from="db_connection_limit of '${name}' in the catalog"
  if [[ -z "$conn_limit" ]]; then
    conn_limit="$(_env_setting POSTGRES_APP_CONNECTION_LIMIT 20)"
    conn_from="POSTGRES_APP_CONNECTION_LIMIT"
  fi
  stmt_timeout="$(_catalog_setting db_statement_timeout)"
  stmt_from="db_statement_timeout of '${name}' in the catalog"
  if [[ -z "$stmt_timeout" ]]; then
    stmt_timeout="$(_env_setting POSTGRES_APP_STATEMENT_TIMEOUT 30s)"
    stmt_from="POSTGRES_APP_STATEMENT_TIMEOUT"
  fi
  # Postgres's own duration form, and nothing else: the value goes into SQL.
  [[ "$stmt_timeout" =~ ^(0|[1-9][0-9]*(ms|s|min|h)?)$ ]] \
    || die "${stmt_from} must be 0 or a number with ms, s, min or h (like 30s), got '${stmt_timeout}'"
fi
[[ "$conn_limit" =~ ^[1-9][0-9]{0,3}$ ]] \
  || die "${conn_from} must be a whole number from 1 to 9999, got '${conn_limit}'"

if [[ "$name" == "zitadel" ]]; then
  secret_key='.core.zitadel.db_password'
else
  secret_key=".apps[\"${name}\"].db_password"
fi

password="$(secrets_get "$plaintext_file" "$secret_key")"

if [[ -z "$password" || "$password" == CHANGEME* ]]; then
  log "generating a new Postgres password for '${name}' (${secret_key})"
  password="$(gen_password 32)"
  secrets_set "$org_root" "$env" "$secret_key" "$password"
fi

postgres_container="quarantine-postgres"
admin_user="${POSTGRES_ADMIN_USER:-postgres}"

docker inspect "$postgres_container" >/dev/null 2>&1 \
  || die "postgres container not running: ${postgres_container} (must be healthy before provisioning)"

# Password goes through sql_escape (single-quote doubling, for the
# single-quoted literal it's embedded in). db_role/db_name go through BOTH
# sql_escape (for the `rolname = '...'` / `datname = '...'` literal
# comparisons) and sql_ident (for the double-quoted identifier positions,
# e.g. CREATE ROLE "..."). `name` is already gated by the regex check above,
# so today these can never actually contain a quote — but this script is
# documented as directly invocable with an unvalidated 4th argument, so the
# escaping stays as real defense in depth, not just decoration.
password_sql="$(sql_escape "$password")"
db_role_lit="$(sql_escape "$db_role")"
db_name_lit="$(sql_escape "$db_name")"
db_role_ident="\"$(sql_ident "$db_role")\""
db_name_ident="\"$(sql_ident "$db_name")\""
if [[ -n "$stmt_timeout" ]]; then
  stmt_sql="ALTER ROLE ${db_role_ident} SET statement_timeout = '${stmt_timeout}';"
else
  stmt_sql="ALTER ROLE ${db_role_ident} RESET statement_timeout;"
fi

log "ensuring Postgres role + database for '${name}' (role=${db_role}, db=${db_name}, connection limit ${conn_limit}, statement timeout ${stmt_timeout:-none})"

# Output captured (not streamed live) and stdout/stderr merged: on failure,
# Postgres's own error diagnostics often quote the offending SQL line
# verbatim, including the plaintext password embedded in it — withheld by
# default rather than dumped into terminal scrollback/CI logs/journald,
# consistent with how this codebase otherwise goes out of its way to keep
# secrets off of anything but the tmpfs plaintext file.
sql_output=""
sql_ok=1
sql_output="$(docker exec -i "$postgres_container" psql -U "$admin_user" -d postgres -v ON_ERROR_STOP=1 2>&1 <<SQL
DO \$\$
BEGIN
  -- A PR preview's database (provisioners/postgres-preview.sh) can have
  -- this app's name: foo's preview 3 is foo_pr_3, like app foo-pr-3's own
  -- database. Never adopt it: sandbox down would drop it under the app.
  IF EXISTS (SELECT FROM pg_catalog.pg_database WHERE datname = '${db_name_lit}'
             AND starts_with(coalesce(pg_catalog.shobj_description(oid, 'pg_database'), ''), 'quarantine-preview ')) THEN
    RAISE EXCEPTION 'database ${db_name_lit} is a PR preview''s database: rename the app or remove that preview first';
  END IF;
  -- The same for a preview database whose create stopped before the mark:
  -- named <owner>_pr_<n> and owned by another role than this app's. Only
  -- for a new app (no role yet), so an existing app is never blocked.
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${db_role_lit}')
     AND EXISTS (SELECT FROM pg_catalog.pg_database WHERE datname = '${db_name_lit}'
             AND pg_catalog.pg_get_userbyid(datdba) <> '${db_role_lit}'
             AND datname ~ ('^' || pg_catalog.pg_get_userbyid(datdba) || '_pr_[1-9][0-9]*\$')
             AND pg_catalog.shobj_description(oid, 'pg_database') IS NULL) THEN
    RAISE EXCEPTION 'database ${db_name_lit} looks like an unfinished PR preview''s database: rename the app or drop it first';
  END IF;
  IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${db_role_lit}') THEN
    CREATE ROLE ${db_role_ident} LOGIN PASSWORD '${password_sql}';
  ELSE
    ALTER ROLE ${db_role_ident} WITH LOGIN PASSWORD '${password_sql}';
  END IF;
END
\$\$;

SELECT 'CREATE DATABASE ${db_name_ident} OWNER ${db_role_ident}'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${db_name_lit}')
\gexec

GRANT ALL PRIVILEGES ON DATABASE ${db_name_ident} TO ${db_role_ident};

ALTER ROLE ${db_role_ident} CONNECTION LIMIT ${conn_limit};
${stmt_sql}

REVOKE CONNECT ON DATABASE ${db_name_ident} FROM PUBLIC;
GRANT CONNECT ON DATABASE ${db_name_ident} TO ${db_role_ident};
-- The metrics agent's role exists only where observability is on, and may
-- be created after this database (ensure_postgres_monitor in bin/quarantine
-- grants it CONNECT on every database too).
SELECT 'GRANT CONNECT ON DATABASE ${db_name_ident} TO quarantine_monitor'
WHERE EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'quarantine_monitor')
\gexec
SQL
)" || sql_ok=0

if (( sql_ok == 0 )); then
  if [[ -n "${QUARANTINE_DEBUG:-}" ]]; then
    printf '%s\n' "$sql_output" >&2
  fi
  die "failed to provision Postgres role/database for '${name}' (set QUARANTINE_DEBUG=1 and re-run to see full psql output — it may include the plaintext password)"
fi

# The limits only protect Zitadel and the other apps if, added up, they fit
# in what Postgres accepts from non-superusers. Only a warning: the app
# works, but under load the last one to connect is refused.
limits="$(docker exec -i "$postgres_container" psql -U "$admin_user" -d postgres -At 2>/dev/null <<'SQL'
SELECT coalesce(sum(rolconnlimit), 0) || ' ' ||
       (current_setting('max_connections')::int - current_setting('superuser_reserved_connections')::int)
FROM pg_catalog.pg_roles WHERE rolconnlimit > 0 AND NOT rolsuper;
SQL
)" || limits=""
if [[ "$limits" =~ ^([0-9]+)\ ([0-9]+)$ ]] && (( BASH_REMATCH[1] > BASH_REMATCH[2] )); then
  warn "the roles' connection limits add up to ${BASH_REMATCH[1]}, more than the ${BASH_REMATCH[2]} connections Postgres accepts from them: under load Zitadel or an app can be refused. Raise POSTGRES_MAX_CONNECTIONS, or lower POSTGRES_APP_CONNECTION_LIMIT or an app's db_connection_limit."
fi

log "Postgres role + database ready for '${name}'"
