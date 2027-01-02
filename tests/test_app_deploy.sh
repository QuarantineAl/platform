#!/usr/bin/env bash
# `quarantine app deploy` and `quarantine sandbox up|down`: what the reusable
# workflows run on the server. A stub `docker` writes each call to a log, so
# the tests check the exact compose arguments without a real Docker.
source "$(dirname "$0")/helpers.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
base="$(cd -P "$HARNESS_TMP" && pwd)"
export TMPDIR="$base"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.test
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# --- stubs: docker, sops, and a git that logs its subcommand ---------------
stubs="$base/stubs"
mkdir -p "$stubs"
export STUB_LOG="$base/docker.log" GIT_LOG="$base/git.log"
cat > "$stubs/docker" <<'EOF'
#!/usr/bin/env bash
# One line per call: the variables compose reads, then the arguments.
[[ "$1 $2" == "compose version" ]] && exit 0
# A preview database's psql: the SQL goes to its own log, the query that
# lists preview databases gets $PREVIEW_DBS, and SQL naming $FAIL_DB fails.
if [[ "$1" == exec ]]; then
  sql="$(cat)"
  printf '%s\n' "--- DB=${DATABASE_NAME_SHOP_DB:-} $*" "$sql" >> "$STUB_LOG.sql"
  if [[ -n "${FAIL_DB:-}" && "$sql" == *"$FAIL_DB"* ]]; then exit 1; fi
  if [[ "$sql" == *"'pg_database') AS c"* ]]; then printf '%s' "${PREVIEW_DBS:-}"; fi
  exit 0
fi
[[ "$1" == inspect ]] && exit 0
if [[ "$1 $2" == "compose ls" ]]; then printf '%s\n' "${COMPOSE_LS:-[]}"; exit 0; fi
# The environment lock must be free while compose runs (a long pull or
# --wait must not block another deploy).
if [[ -n "${LOCK_FILE:-}" && -f "$LOCK_FILE" ]] && ! flock -n "$LOCK_FILE" true; then
  echo "LOCK HELD during docker $*" >> "$STUB_LOG"
fi
if [[ -n "${APP_LOCK:-}" ]] && ! flock -n "$APP_LOCK" true; then echo "APP LOCK HELD" >> "$STUB_LOG"; fi
if [[ -n "${STOP_DURING_UP:-}" && "$*" == *" up -d"* ]]; then yq -i '.apps[0].stopped = true' "$STOP_DURING_UP"; fi
echo "DB=${DATABASE_NAME_SHOP_DB:-} PREVIEW=${QUARANTINE_PREVIEW:-} SUBDOMAIN=${SUBDOMAIN:-} SHOP_VERSION=${SHOP_VERSION:-} SHOP_ID_VERSION=${SHOP_ID_VERSION:-} S3_KEY=${RCLONE_S3_ACCESS_KEY_ID:-}:${RCLONE_S3_SECRET_ACCESS_KEY:-} | $*" >> "$STUB_LOG"
EOF
cat > "$stubs/sops" <<'EOF'
#!/usr/bin/env bash
cat "${@: -1}"
EOF
real_git="$(command -v git)"
cat > "$stubs/git" <<EOF
#!/usr/bin/env bash
# Log the subcommand (the first word that is not an option or -C's path).
args=("\$@"); i=0
while [[ "\${args[i]:-}" == -* ]]; do
  [[ "\${args[i]}" == -C || "\${args[i]}" == -c ]] && i=\$((i + 1))
  i=\$((i + 1))
done
echo "\${args[i]:-}" >> "\$GIT_LOG"
exec "$real_git" "\$@"
EOF
chmod +x "$stubs"/*
export PATH="$stubs:$PATH"

# --- the core (a copy of this CLI) and an org in its own folder ------------
core="$base/core"
mkdir -p "$core/bin" "$core/provisioners"
cp "$root/provisioners/postgres-preview.sh" "$core/provisioners/"
cp "$root/bin/quarantine" "$core/bin/"
cp -R "$root/lib" "$core/"
cp "$root/defaults.env" "$core/"
mkdir -p "$core/infra/edge/oauth2-proxy"
printf 'networks:\n  edge:\n    external: true\n' > "$core/infra/edge/oauth2-proxy/compose.yaml"
printf 'apps: []\n' > "$core/catalog.yaml"
# The redirect provisioner only says what it was asked to do.
cat > "$core/provisioners/zitadel.sh" <<'EOF'
#!/usr/bin/env bash
echo "zitadel $1 $5 $6" >> "$STUB_LOG"
EOF
chmod +x "$core/provisioners/zitadel.sh"
q="$core/bin/quarantine"

org="$base/org"
mkdir -p "$org/apps/first-party/shop-db" "$org/environments/dev/overrides" "$org/apps/first-party/shop" "$org/apps/first-party/shop-id" "$org/apps/first-party/shop-files"
printf 'services: {}\n' > "$org/apps/first-party/shop/compose.yaml"
printf 'services: {}\n' > "$org/apps/first-party/shop-id/compose.yaml"
printf 'services: {}\n' > "$org/apps/first-party/shop-files/compose.yaml"
printf '# DATABASE_NAME: ${DATABASE_NAME_SHOP_DB:-shop_db}\nservices: {}\n' > "$org/apps/first-party/shop-db/compose.yaml"
printf 'services: {}\n' > "$org/environments/dev/overrides/shop.yaml"
cat > "$org/catalog.org.yaml" <<'EOF'
apps:
  - name: shop
    compose_path: apps/first-party/shop/compose.yaml
  - name: shop-id
    compose_path: apps/first-party/shop-id/compose.yaml
    needs_oidc: true
  - name: shop-files
    compose_path: apps/first-party/shop-files/compose.yaml
    needs_bucket: true
  - name: shop-db
    compose_path: apps/first-party/shop-db/compose.yaml
    needs_db: true
    sandbox_db: own
  - name: shop-shared-db
    compose_path: apps/first-party/shop-db/compose.yaml
    needs_db: true
  - name: shop-typo-db
    compose_path: apps/first-party/shop-db/compose.yaml
    needs_db: true
    sandbox_db: true
  - name: shop-no-db
    compose_path: apps/first-party/shop-db/compose.yaml
    sandbox_db: own
  - name: shop-unread-db
    compose_path: apps/first-party/shop/compose.yaml
    needs_db: true
    sandbox_db: own
EOF
printf 'apps:\n  - name: shop\n    version: dev\n' > "$org/environments/dev/manifest.yaml"
printf 'DOMAIN=example.test\n' > "$org/environments/dev/.env"
printf 'apps:\n  shop-files:\n    s3_access_key_id: GKfiles\n    s3_secret_access_key: filessecret\n' > "$org/environments/dev/secrets.sops.yaml"
: > "$org/.sops.yaml"
printf '.env\n.quarantine-locks/\n' > "$org/.gitignore"
"$real_git" -c init.defaultBranch=main init -q "$org"
"$real_git" -C "$org" add -A
"$real_git" -C "$org" commit -qm "org"

export QUARANTINE_KEYS_DIR="$base/keys"
mkdir -p "$QUARANTINE_KEYS_DIR"
: > "$QUARANTINE_KEYS_DIR/age-dev.txt"
export QUARANTINE_CONFIG_FILE="$base/quarantine.yaml"
printf 'org: %s\nenv: dev\ndomain: dev.example.test\nemail: ops@example.test\n' "$org" > "$QUARANTINE_CONFIG_FILE"

manifest="$org/environments/dev/manifest.yaml"
export LOCK_FILE="$org/.quarantine-locks/dev.lock"
sha="0123456789abcdef0123456789abcdef01234567"
reset_logs() { : > "$STUB_LOG"; : > "$GIT_LOG"; }

# app_deploy_updates_manifest_and_starts_only_that_app
reset_logs
printf 'apps: []\n' > "$manifest"
out="$("$q" app deploy shop --ref "$sha" 2>&1)" || fail "app deploy fails: $out"
assert_eq "shop dev" "$(yq '.apps[] | .name + " " + .version' "$manifest")" "the manifest has shop at the environment's tag"
log="$(cat "$STUB_LOG")"
assert_eq 1 "$(grep -c . <<< "$log")" "one docker call"
assert_contains "$log" "SHOP_VERSION=$sha " "the containers run the image built from --ref"
assert_contains "$log" "PREVIEW= SUBDOMAIN=" "the app's own deployment has no QUARANTINE_PREVIEW"
reset_logs
QUARANTINE_PREVIEW=pr-9-shop "$q" app deploy shop --ref "$sha" >/dev/null 2>&1 || fail "app deploy with QUARANTINE_PREVIEW in the shell fails"
assert_contains "$(cat "$STUB_LOG")" "PREVIEW= SUBDOMAIN=" "a QUARANTINE_PREVIEW from the shell never reaches the app's own deployment"
assert_contains "$log" "--project-name quarantine-dev" "the environment's own compose project"
assert_contains "$log" "--env-file $org/environments/dev/.env" "the environment's .env"
assert_contains "$log" "-f $org/apps/first-party/shop/compose.yaml -f $org/environments/dev/overrides/shop.yaml --profile shop up -d" "only the app's file (and its override), only its profile"
[[ "$log" != *"--wait"* ]] || fail "no --wait unless asked"
[[ "$log" != *shop-id* ]] || fail "no other app is touched"
[[ "$log" != *"LOCK HELD"* ]] || fail "the environment lock is released before compose runs"

# Running it again changes nothing in the manifest.
before="$(cat "$manifest")"
"$q" app deploy shop --ref "$sha" >/dev/null 2>&1 || fail "a second app deploy fails"
assert_eq "$before" "$(cat "$manifest")" "a second deploy leaves the manifest as it was"

# --wait waits for healthy containers.
reset_logs
"$q" app deploy shop --ref "$sha" --wait >/dev/null 2>&1 || fail "app deploy --wait fails"
assert_contains "$(cat "$STUB_LOG")" "up -d --wait --wait-timeout 180" "--wait is passed to compose"

# An app that is turned off stays off: its new build is only kept for later.
printf 'apps:\n  - name: shop\n    version: dev\n    stopped: true\n' > "$manifest"
before="$(cat "$manifest")"
reset_logs
out="$(QUARANTINE_HEALTH_TRIES=1 QUARANTINE_HEALTH_INTERVAL=0 "$q" app deploy shop --ref "$sha" --wait --health-url http://127.0.0.1:1/ 2>&1)" || fail "a deploy of a stopped app must succeed: $out"
assert_eq "" "$(cat "$STUB_LOG")" "a stopped app is not started, and nothing is waited for"
assert_contains "$out" "shop is turned off" "says so"
assert_eq "$before" "$(cat "$manifest")" "and it stays turned off"
printf 'apps:\n  - name: shop\n    version: dev\n' > "$manifest"

# Someone turns it off while its containers start: it must not stay half on.
reset_logs
out="$(STOP_DURING_UP="$manifest" GITHUB_OUTPUT="$base/outputs" "$q" app deploy shop --ref "$sha" 2>&1)" || fail "turned off during the deploy: $out"
assert_contains "$(tail -n 1 "$STUB_LOG")" "--profile shop stop" "what just started is stopped again"
assert_contains "$out" "shop is turned off" "says so"
assert_eq "stopped=true" "$(cat "$base/outputs")" "the workflow hears it, and makes no release"
printf 'apps:\n  - name: shop\n    version: dev\n' > "$manifest"

# A restart leaves an app alone while its deploy starts it.
reset_logs
APP_LOCK="$org/.quarantine-locks/dev-app-shop.lock" "$q" app deploy shop --ref "$sha" >/dev/null 2>&1 || fail "app deploy fails"
assert_contains "$(cat "$STUB_LOG")" "APP LOCK HELD" "the app's own lock is held while compose runs"

# Bad input is refused before anything runs.
reset_logs
assert_fails "a short --ref is refused" "$q" app deploy shop --ref abc123
assert_fails "--ref is required" "$q" app deploy shop
assert_fails "an app not in the catalog is refused" "$q" app deploy nope --ref "$sha"
assert_fails "a bad app name is refused" "$q" app deploy 'Shop"' --ref "$sha"
assert_fails "an unknown option is refused" "$q" app deploy shop --ref "$sha" --bogus
assert_eq "" "$(cat "$STUB_LOG")" "nothing reached docker"

# app_deploy_does_not_touch_org_git
# Commit a manifest without shop, so the deploy really edits it.
printf 'apps: []\n' > "$manifest"
"$real_git" -C "$org" add -A
"$real_git" -C "$org" commit -qm "manifest"
head_before="$("$real_git" -C "$org" rev-parse HEAD)"
reflog_before="$("$real_git" -C "$org" reflog)"
reset_logs
out="$("$q" app deploy shop --ref "$sha" 2>&1)" || fail "app deploy fails: $out"
assert_eq "$head_before" "$("$real_git" -C "$org" rev-parse HEAD)" "HEAD is unchanged"
assert_eq "$reflog_before" "$("$real_git" -C "$org" reflog)" "the reflog is unchanged"
bad="$(grep -E '^(pull|merge|fetch|reset|checkout|commit|push|stash|switch|restore|rebase)$' "$GIT_LOG" || true)"
assert_eq "" "$bad" "no git command that moves or changes the org"
assert_contains "$out" "manifest.yaml changed" "says the manifest now differs from git"

# --tenants runs the org's `tenant upgrade-all` extension, after the app.
reset_logs
out="$("$q" app deploy shop --ref "$sha" --tenants 2>&1)" || fail "app deploy --tenants without an extension fails: $out"
assert_contains "$out" "no extensions/commands/tenant.sh" "says there is no tenant extension"
mkdir -p "$org/extensions/commands"
printf 'echo "tenant $* $QUARANTINE_ENV" >> "$STUB_LOG"\n' > "$org/extensions/commands/tenant.sh"
reset_logs
"$q" app deploy shop --ref "$sha" --tenants >/dev/null 2>&1 || fail "app deploy --tenants fails"
assert_eq "tenant upgrade-all $sha dev" "$(tail -n 1 "$STUB_LOG")" "tenants are upgraded to --ref, last"
yq -i '(.apps[] | select(.name == "shop") | .stopped) = true' "$manifest"
reset_logs
"$q" app deploy shop --ref "$sha" --tenants >/dev/null 2>&1 || fail "app deploy --tenants of a stopped app fails"
assert_eq "tenant upgrade-all $sha dev" "$(cat "$STUB_LOG")" "tenants are installs of their own: upgraded also while the app is off"
yq -i 'del(.apps[].stopped)' "$manifest"
reset_logs
"$q" app deploy shop --ref "$sha" >/dev/null 2>&1 || fail "app deploy fails"
[[ "$(cat "$STUB_LOG")" != *tenant* ]] || fail "tenants are left alone without --tenants"

# --health-url: tenants only after the shared instance answers.
up="$base/up.txt"; : > "$up"
reset_logs
QUARANTINE_HEALTH_TRIES=2 QUARANTINE_HEALTH_INTERVAL=0 \
  "$q" app deploy shop --ref "$sha" --tenants --health-url "file://$up" >/dev/null 2>&1 \
  || fail "app deploy with a working health URL fails"
assert_contains "$(cat "$STUB_LOG")" "tenant upgrade-all" "tenants run after a good health check"
reset_logs
out="$(QUARANTINE_HEALTH_TRIES=2 QUARANTINE_HEALTH_INTERVAL=0 \
  "$q" app deploy shop --ref "$sha" --tenants --health-url "file://$base/missing" 2>&1)" \
  && fail "a health URL that never answers must fail the deploy"
assert_contains "$out" "did not answer" "says the health URL did not answer"
[[ "$(cat "$STUB_LOG")" != *tenant* ]] || fail "tenants are not touched when the health check fails"
rm -rf "$org/extensions"

# sandbox_up_uses_scoped_project_name
reset_logs
before="$(cat "$manifest")"
out="$("$q" sandbox up shop 7 --ref "$sha" 2>/dev/null)" || fail "sandbox up fails"
assert_eq "https://pr-7-shop.dev.example.test" "$out" "prints the preview URL, and nothing else, on stdout"
log="$(cat "$STUB_LOG")"
assert_eq 1 "$(grep -c . <<< "$log")" "one docker call for a sandbox without OIDC"
assert_contains "$log" "SUBDOMAIN=pr-7-shop SHOP_VERSION=$sha " "the sandbox's hostname and the image built from --ref"
assert_contains "$log" "PREVIEW=pr-7-shop " "a preview's compose file sees QUARANTINE_PREVIEW"
assert_contains "$log" "--project-name pr-7-shop" "its own compose project"
assert_contains "$log" "-f $org/apps/first-party/shop/compose.yaml --profile shop up -d" "the app's file and profile only"
[[ "$log" != *overrides* ]] || fail "a sandbox does not use the environment's override"
assert_eq "$before" "$(cat "$manifest")" "a sandbox does not touch the manifest"
assert_fails "a PR number must be a number" "$q" sandbox up shop 7a --ref "$sha"
assert_fails "sandbox up needs --ref" "$q" sandbox up shop 7

# An OIDC app also gets the edge file and its redirect URI.
reset_logs
"$q" sandbox up shop-id 8 --ref "$sha" >/dev/null 2>&1 || fail "sandbox up of an OIDC app fails"
log="$(cat "$STUB_LOG")"
assert_contains "$log" "SHOP_ID_VERSION=$sha" "the version variable uses upper case and _"
assert_contains "$log" "-f $org/apps/first-party/shop-id/compose.yaml -f $core/infra/edge/oauth2-proxy/compose.yaml --profile shop-id up -d" "the edge file comes with an OIDC app"
assert_eq "zitadel add-redirect shop-id https://pr-8-shop-id.dev.example.test/oauth2/callback" "$(tail -n 1 "$STUB_LOG")" "the redirect URI is added after the containers start"

# sandbox_down_removes_project
reset_logs
"$q" sandbox down shop 7 >/dev/null 2>&1 || fail "sandbox down fails"
log="$(cat "$STUB_LOG")"
assert_contains "$log" "--project-name pr-7-shop" "the same project as up"
assert_contains "$log" "-f $org/apps/first-party/shop/compose.yaml --profile shop down -v" "removes containers and volumes"
reset_logs
"$q" sandbox down shop-id 8 >/dev/null 2>&1 || fail "sandbox down of an OIDC app fails"
assert_contains "$(head -n 1 "$STUB_LOG")" "--project-name pr-8-shop-id" "containers go first"
assert_contains "$(head -n 1 "$STUB_LOG")" "down -v" "and their volumes"
assert_eq "zitadel remove-redirect shop-id https://pr-8-shop-id.dev.example.test/oauth2/callback" "$(tail -n 1 "$STUB_LOG")" "then the redirect URI"
[[ "$(cat "$STUB_LOG")" != *rclone* ]] || fail "an app without needs_bucket has no files to delete"

# sandbox_down_deletes_preview_files
reset_logs
"$q" sandbox down shop-files 9 >/dev/null 2>&1 || fail "sandbox down of a needs_bucket app fails"
log="$(cat "$STUB_LOG")"
assert_eq 2 "$(grep -c . <<< "$log")" "compose down, then one rclone run"
assert_contains "$(head -n 1 "$STUB_LOG")" "down -v" "containers go first"
last="$(tail -n 1 "$STUB_LOG")"
assert_contains "$last" "delete :s3:shop-files/pr-9-shop-files/ " "only the preview's prefix, with the slash, in the app's bucket"
assert_contains "$last" "--network edge" "reaches Garage on the edge network"
assert_contains "$last" "S3_KEY=GKfiles:filessecret |" "with the app's own key from the secrets"
[[ "${last#*|}" != *filessecret* ]] || fail "the secret is never on the command line"
# No key yet: fail loudly rather than leave the files without a word.
cp "$org/environments/dev/secrets.sops.yaml" "$base/secrets.keep"
printf 'apps: {}\n' > "$org/environments/dev/secrets.sops.yaml"
assert_fails "sandbox down fails when the app has no S3 key" "$q" sandbox down shop-files 9
cp "$base/secrets.keep" "$org/environments/dev/secrets.sops.yaml"
assert_fails "sandbox down takes no --ref" "$q" sandbox down shop 7 --ref "$sha"
assert_fails "an unknown sandbox subcommand fails" "$q" sandbox list

# --- sandbox_db: own -------------------------------------------------------
# up creates the preview's database before the containers start, and only
# that compose project sees its name.
reset_logs; : > "$STUB_LOG.sql"
"$q" sandbox up shop-db 12 --ref "$sha" >/dev/null 2>&1 || fail "sandbox up of a sandbox_db: own app fails"
sql="$(cat "$STUB_LOG.sql")"
assert_contains "$sql" 'CREATE DATABASE "shop_db_pr_12" OWNER "shop_db"' "creates <app>_pr_<n> owned by the app's role"
assert_contains "$sql" 'REVOKE CONNECT ON DATABASE "shop_db_pr_12" FROM PUBLIC;' "closed to other roles"
assert_contains "$sql" 'GRANT CONNECT ON DATABASE "shop_db_pr_12" TO quarantine_monitor' "open to the metrics agent"
assert_contains "$sql" "'quarantine-preview app=shop-db pr=12 created='" "marks it as this preview's"
assert_contains "$sql" "exists and is not the preview database of shop-db #12" "refuses a database of that name that is not this preview's"
[[ "$sql" == *'DROP DATABASE "shop_db_pr_12"'*'CREATE DATABASE "shop_db_pr_12"'* ]] \
  || fail "a preview that is not running starts from an empty database"
# A running preview keeps its data on the next push.
reset_logs; : > "$STUB_LOG.sql"
COMPOSE_LS='[{"Name":"pr-12-shop-db"}]' "$q" sandbox up shop-db 12 --ref "$sha" >/dev/null 2>&1 \
  || fail "sandbox up of a running sandbox_db: own preview fails"
[[ "$(cat "$STUB_LOG.sql")" != *"DROP DATABASE"* ]] || fail "a running preview keeps its database"
assert_contains "$(cat "$STUB_LOG")" "DB=shop_db_pr_12 PREVIEW=pr-12-shop-db" "the preview's compose gets DATABASE_NAME_<APP>"
[[ "$sql" != *"DB=shop_db_pr_12 exec"* ]] || fail "the database exists before anything sees its name"

# down drops it after the containers are gone.
reset_logs; : > "$STUB_LOG.sql"
"$q" sandbox down shop-db 12 >/dev/null 2>&1 || fail "sandbox down of a sandbox_db: own app fails"
sql="$(cat "$STUB_LOG.sql")"
assert_contains "$sql" 'DROP DATABASE "shop_db_pr_12" WITH (FORCE)' "down drops the preview's database"
assert_contains "$sql" "starts_with(coalesce(pg_catalog.shobj_description(oid, 'pg_database'), ''), 'quarantine-preview app=shop-db pr=12 ')" "only when it carries this preview's marker"
assert_contains "$sql" "is not the preview database of shop-db #12: refusing to drop it" "and refuses otherwise"
assert_contains "$(cat "$STUB_LOG")" "down -v" "containers go first"

# Without sandbox_db: own nothing changes: no database, no variable.
reset_logs; : > "$STUB_LOG.sql"
"$q" sandbox up shop-shared-db 13 --ref "$sha" >/dev/null 2>&1 || fail "sandbox up of a shared-db app fails"
"$q" sandbox down shop-shared-db 13 >/dev/null 2>&1 || fail "sandbox down of a shared-db app fails"
assert_eq "" "$(cat "$STUB_LOG.sql")" "no preview database without sandbox_db: own"
[[ "$(cat "$STUB_LOG")" != *"DB=shop"* ]] || fail "no DATABASE_NAME_<APP> without sandbox_db: own"

# A sandbox_db that would quietly leave the preview on the app's own data
# stops sandbox up before anything starts.
reset_logs; : > "$STUB_LOG.sql"
out="$("$q" sandbox up shop-typo-db 13 --ref "$sha" 2>&1)" && fail "sandbox_db: true is accepted"
assert_contains "$out" "sandbox_db must be \"own\" or absent, got 'true'" "names the bad value"
out="$("$q" sandbox up shop-no-db 13 --ref "$sha" 2>&1)" && fail "sandbox_db: own without needs_db is accepted"
assert_contains "$out" "sandbox_db: own needs needs_db: true" "says needs_db is missing"
out="$("$q" sandbox up shop-unread-db 13 --ref "$sha" 2>&1)" && fail "a compose file that never reads DATABASE_NAME_<APP> is accepted"
assert_contains "$out" "never reads DATABASE_NAME_SHOP_UNREAD_DB" "names the variable the compose file must read"
assert_eq "" "$(cat "$STUB_LOG.sql")$(cat "$STUB_LOG")" "nothing started"

# gc drops the marked databases whose preview is gone, whatever the catalog
# says now; keeps running previews and ones created in the last hour; a
# failed drop does not stop the others, but fails gc.
reset_logs; : > "$STUB_LOG.sql"
now="$(date +%s)"; old=$((now - 7200))
previews="gone-app 7 ${old}
shop-db 16 0
shop-db 12 ${old}
shop-db 14 ${old}
shop-db 15 $((now - 60))
shop-shared-db 3 ${old}
"
out="$(PREVIEW_DBS="$previews" FAIL_DB=gone_app_pr_7 \
  COMPOSE_LS='[{"Name":"quarantine-dev"},{"Name":"pr-14-shop-db"}]' "$q" sandbox gc 2>&1)" \
  && fail "sandbox gc succeeds although one drop failed: $out"
sql="$(cat "$STUB_LOG.sql")"
assert_contains "$sql" 'DROP DATABASE "shop_db_pr_12"' "drops the database of a preview that is gone"
assert_contains "$sql" "= 'quarantine-preview app=shop-db pr=12 created=${old}')" "only while its mark is the one gc listed"
[[ "$sql" != *'"shop_db_pr_14"'* ]] || fail "keeps the database of a running preview"
[[ "$sql" != *'"shop_db_pr_15"'* ]] || fail "keeps a database created in the last hour"
assert_contains "$sql" 'DROP DATABASE "shop_shared_db_pr_3"' "drops a leftover of an app that no longer has sandbox_db: own"
assert_contains "$out" "could not drop the database of gone-app #7" "reports a failed drop"
assert_contains "$sql" 'DROP DATABASE "shop_db_pr_16"' "drops one whose create stopped before the mark"
[[ "$sql" != *"pr=16 created=0"* ]] || fail "without comparing a mark it does not have"
assert_contains "$out" "dropped 3 preview database" "and still drops the others"
QUARANTINE_SANDBOX_GC_MIN_AGE=0900 assert_fails "gc refuses a min age bash would read as octal" "$q" sandbox gc
QUARANTINE_SANDBOX_GC_MIN_AGE=1h assert_fails "gc refuses a min age that is not seconds" "$q" sandbox gc
assert_fails "sandbox gc takes no arguments" "$q" sandbox gc shop-db
