#!/usr/bin/env bash
# Tests for provisioners/postgres.sh: the SQL it sends for an app's and for
# Zitadel's role and database. A stub docker records what psql would get.
source "$(dirname "$0")/helpers.sh"

root="$(cd "$(dirname "$0")/.." && pwd)"

stubs="$HARNESS_TMP/stubs"
mkdir -p "$stubs"
# `docker inspect` succeeds; `docker exec ... psql` saves its input.
cat > "$stubs/docker" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == inspect ]] && exit 0
cat > "$PSQL_INPUT"
EOF
# Only checked for; never run with a password already in the secrets file.
printf '#!/bin/sh\nexit 1\n' > "$stubs/sops"
chmod +x "$stubs/docker" "$stubs/sops"
export PATH="$stubs:$PATH"
export PSQL_INPUT="$HARNESS_TMP/psql.sql"

repo="$(mk_repo)"
cat > "$repo/catalog.yaml" <<'EOF'
apps:
  - name: shop-api
    needs_db: true
  - name: notify
    needs_db: true
    db_connection_limit: 30
    db_statement_timeout: 2min
  - name: bad-limit
    needs_db: true
    db_connection_limit: lots
  - name: bad-timeout
    needs_db: true
    db_statement_timeout: "30s'; DROP DATABASE x; --"
EOF
secrets="$HARNESS_TMP/secrets.yaml"
cat > "$secrets" <<'EOF'
core:
  zitadel:
    db_password: zitadelpw
apps:
  shop-api:
    db_password: shoppw
  notify:
    db_password: notifypw
  bad-limit:
    db_password: x
  bad-timeout:
    db_password: x
EOF

# assert_line <text> <line> <msg>: <line> is one whole line of <text>, so a
# commented-out statement does not count.
assert_line() {
  grep -qxF -- "$2" <<<"$1" || fail "$3 (no line '$2')"
}

provision() {
  rm -f "$PSQL_INPUT"
  QUARANTINE_CATALOG_FILE="$repo/catalog.yaml" \
    "$root/provisioners/postgres.sh" "$repo" dev "$secrets" "$1" >/dev/null 2>&1
}

# An app with no fields of its own and no .env yet: the built-in defaults.
provision shop-api || fail "shop-api: the provisioner failed"
sql="$(cat "$PSQL_INPUT" 2>/dev/null)"
assert_line "$sql" 'ALTER ROLE "shop_api" CONNECTION LIMIT 20;' "default connection limit"
assert_line "$sql" "ALTER ROLE \"shop_api\" SET statement_timeout = '30s';" "default statement timeout"
assert_line "$sql" 'REVOKE CONNECT ON DATABASE "shop_api" FROM PUBLIC;' "PUBLIC loses CONNECT"
assert_line "$sql" 'GRANT CONNECT ON DATABASE "shop_api" TO "shop_api";' "the owner keeps CONNECT"
assert_contains "$sql" "GRANT CONNECT ON DATABASE \"shop_api\" TO quarantine_monitor'" "the metrics agent keeps CONNECT"
assert_contains "$sql" "rolname = 'quarantine_monitor'" "the monitor grant only runs when the role exists"

# The environment's .env (defaults.env, then settings.env) changes the defaults.
printf 'POSTGRES_APP_CONNECTION_LIMIT=25\nPOSTGRES_APP_STATEMENT_TIMEOUT=45s\nPOSTGRES_ZITADEL_CONNECTION_LIMIT=60\n' \
  > "$repo/environments/dev/.env"
provision shop-api || fail "shop-api with a .env: the provisioner failed"
sql="$(cat "$PSQL_INPUT" 2>/dev/null)"
assert_contains "$sql" 'CONNECTION LIMIT 25;' "connection limit from .env"
assert_contains "$sql" "statement_timeout = '45s';" "statement timeout from .env"

# The catalog's fields win over the .env.
provision notify || fail "notify: the provisioner failed"
sql="$(cat "$PSQL_INPUT" 2>/dev/null)"
assert_line "$sql" 'ALTER ROLE "notify" CONNECTION LIMIT 30;' "db_connection_limit wins"
assert_contains "$sql" "statement_timeout = '2min';" "db_statement_timeout wins"

# Zitadel: its own limit, and no statement timeout.
provision zitadel || fail "zitadel: the provisioner failed"
sql="$(cat "$PSQL_INPUT" 2>/dev/null)"
assert_line "$sql" 'ALTER ROLE "zitadel" CONNECTION LIMIT 60;' "Zitadel's connection limit"
assert_line "$sql" 'ALTER ROLE "zitadel" RESET statement_timeout;' "Zitadel has no statement timeout"
assert_line "$sql" 'REVOKE CONNECT ON DATABASE "zitadel" FROM PUBLIC;' "Zitadel's database is closed to PUBLIC too"

# A second run sends the same SQL: nothing depends on what ran before.
provision notify
first="$(cat "$PSQL_INPUT")"
provision notify
assert_eq "$first" "$(cat "$PSQL_INPUT")" "a second run sends the same SQL"

# Bad values stop before any SQL is sent.
if provision bad-limit; then fail "a connection limit that is not a number is refused"; fi
[ ! -e "$PSQL_INPUT" ] || fail "no SQL is sent for a bad connection limit"
if provision bad-timeout; then fail "a statement timeout that is not a duration is refused"; fi
[ ! -e "$PSQL_INPUT" ] || fail "no SQL is sent for a bad statement timeout"
printf 'POSTGRES_APP_STATEMENT_TIMEOUT=forever\n' > "$repo/environments/dev/.env"
if provision shop-api; then fail "a bad POSTGRES_APP_STATEMENT_TIMEOUT is refused"; fi
printf 'POSTGRES_ZITADEL_CONNECTION_LIMIT=0\n' > "$repo/environments/dev/.env"
if provision zitadel; then fail "a connection limit of 0 is refused"; fi

# The metrics agent's role gets CONNECT on databases made before it.
assert_contains "$(cat "$root/bin/quarantine")" \
  "SELECT format('GRANT CONNECT ON DATABASE %I TO quarantine_monitor', datname)" \
  "ensure_postgres_monitor grants CONNECT on every database"
