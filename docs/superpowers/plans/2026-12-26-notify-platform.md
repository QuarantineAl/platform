# Notify on the platform (core) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** what the core platform needs so any organization can run `notify` next to its apps, and so apps can publish to it and their people can read from it.

**Architecture:** notify is a shared catalog app of the core (two services, `notify-api` and `notify-worker`, one `notify` database on the shared Postgres). Apps publish with a Zitadel machine user the platform delivers to them (C9). People reach notify through their app's own host at `/api/notify`, with a Traefik ForwardAuth call to the app. Long-lived SSE streams go through Traefik (C8).

**Spec:** `docs/superpowers/specs/2026-12-26-notify-design.md` (read it first). Depends on the scaling design (`docs/superpowers/specs/2026-12-06-scaling-design.md`, PR #43) and its plan (`docs/superpowers/plans/2026-12-06-scaling.md`): C4, C8 and C9 are written here too (Tasks 1 to 3, the same content as the scaling plan's Tasks 1 and 4); C6 and C5 are only in the scaling plan (its Tasks 2 and 3); C1, C2, C3, C7 and C12 only when the scaling triggers in the spec are hit.

## Global Constraints

- Off unless an organization adds `notify` to an environment's manifest.
- notify gets nothing special from the core: it is an app like the others
  (`needs_db`, `needs_oidc` for its machine-user checks, generated
  secrets). If notify needs a core feature, another app could use it too.
- `LISTEN` needs a direct Postgres connection; never point it at PgBouncer
  (scaling pitfall 19).
- No secret in git. Provider keys (the Expo access token, the SMTP login) go into
  each organization's `environments/<env>/apps/notify.sops.env` (loaded
  with `env_file`); this plan only names them.

## Review Focus

1. **A person can't read someone else's notifications.** The ForwardAuth
   header is overwritten by Traefik on every request; notify trusts only a
   token signed by that app's key; the request's `Cookie` and
   `Authorization` never reach notify; only `/api/notify/v1/me/*` is routed.
   Pinned in Task 4's snippet test.
2. **A PR preview can't reach notify** as dev's app (spec, *PR previews
   never reach notify*): its router names come from `${SUBDOMAIN}`, its
   ForwardAuth asks its own backend, which has no signing key and answers
   401. It has no signing key and no publisher credentials because it
   loads `apps/<app>-preview.env`, not `apps/<app>.env` (Task 3,
   `QUARANTINE_PREVIEW`).
3. **An SSE stream survives 10 minutes through Traefik** with heartbeats
   every 25 s, and Traefik doesn't buffer it. Pinned in Task 2.
4. **App A can't publish as app B.** Each machine user maps to one app.
   Pinned in notify's own tests; the platform only delivers credentials
   (Task 3).

---

### Task 1: C4 Postgres safety settings (from PR #43)

Needed before any app with real traffic moves to Postgres, and before
notify shares the server.

The same task as the scaling plan's Task 1, which has the files and
tests.

- [ ] `max_connections`, `POSTGRES_SHARED_BUFFERS`,
      `idle_in_transaction_session_timeout`, `max_slot_wal_keep_size`,
      `pg_stat_statements` from `defaults.env`.
- [ ] Per app role: `CONNECTION LIMIT` and `statement_timeout` (catalog
      `db_connection_limit` and `db_statement_timeout`, defaults 20 and
      30 s), `REVOKE CONNECT ... FROM PUBLIC`, then `CONNECT` granted to
      the owner and to `quarantine_monitor` (the metrics agent reads every
      database).
- [ ] Guide: a migration or data move that needs longer sets
      `SET statement_timeout = 0` in its own session.
- [ ] Fix the `catalog.yaml` comment that says `DATABASE_URL_<APP>` is
      injected (scaling pitfall 15). Apps use
      `generated_secrets: [{key: db_password, env: DATABASE_PASSWORD_<APP>}]`,
      as n8n and listmonk do.

Why first: small, no new component, and it protects Zitadel's connections
from a busy app.

### Task 2: C8 SSE through Traefik

Part of the scaling plan's Task 4, with Task 3.

- [ ] A test app (or notify's own `/v1/health/stream`) that streams one
      event every 25 s for 10 minutes; check through Traefik at the pinned
      version (v3.8.3 today), run locally, that nothing buffers and
      nothing cuts the stream.
- [ ] Set `respondingTimeouts` on `websecure` if the defaults cut it;
      write down what was measured.
- [ ] Guide page `docs/site/guides/apps/live-updates.md`: SSE labels,
      heartbeats, `Last-Event-ID`, why not WebSockets.

Why: both notify and Wishora's own chat stream (Wishora D15) depend on it,
and a timeout found in production shows up as reconnect storms.

### Task 3: C9 machine users delivered to the caller

- [ ] `quarantine machine onboard <user> --grant <app> <role> --deliver-to <caller-app>`
      writes `MACHINE_CLIENT_ID_<USER>` and `MACHINE_CLIENT_SECRET_<USER>`
      into the caller's `environments/<env>/apps/<caller>.sops.env` and
      prints the commit to make. The caller's compose loads that file with
      `env_file` (as the start guide shows); the values are not there for
      `${}` in the compose file, so the app reads the variables by these
      names itself.
- [ ] `sandbox up` exports `QUARANTINE_PREVIEW=pr-<n>-<app>`; the docs'
      `env_file` form for an app whose previews must not hold its secrets
      is `apps/<app>${QUARANTINE_PREVIEW:+-preview}.env`. Without it, a
      preview loads the same file and gets the delivered credentials.
- [ ] Docs: "Let your app publish to notify" (one command per app and
      environment).

Why: without it, each app's publisher secret is copied by hand into each
environment, which drifts and leaks.

### Task 4: notify in the catalog

- [ ] `catalog.yaml` entry `notify`, with its compose file in
      `apps/third-party/notify/compose.yaml`: the core's place for shared
      apps, even though we write this one. `kind: app`, `needs_db: true`,
      `needs_oidc: true`, `zitadel_roles: ["notify:publish"]`,
      `db_connection_limit` sized from notify's pools (one `LISTEN`
      connection per notify-api copy, the API's pool and pg-boss's pool;
      about 30 at S0, above the default 20), and

```yaml
    generated_secrets:
      - key: db_password
        env: DATABASE_PASSWORD_NOTIFY
        generator: alnum32
      # Signs unsubscribe links. Rotating it breaks links in emails
      # already sent.
      - key: unsubscribe_secret
        env: NOTIFY_UNSUBSCRIBE_SECRET
        generator: hex32
```

- [ ] Compose: `notify-api` and `notify-worker`, one image
      (`ghcr.io/quarantineal/notify`, public, pinned by version) with
      `ROLE=api` and `ROLE=worker`. notify-api's only public router is
      `/v1/unsubscribe` on `notify.<domain>`; people reach the rest through
      their app's host (below); apps call it on the internal network.
      Health checks; `mem_limit` 256m each; `stop_grace_period` 30s so
      streams close cleanly; `env_file` for `notify.env`.
- [ ] Settings named, not set: `NOTIFY_EXPO_ACCESS_TOKEN`,
      `NOTIFY_SMTP_HOST`, `NOTIFY_SMTP_USER`, `NOTIFY_SMTP_PASSWORD`, in
      `environments/<env>/apps/notify.sops.env`.
- [ ] Label snippet for an app's compose, in
      `docs/site/guides/apps/notifications.md`. Names come from
      `${SUBDOMAIN}` like the app's own labels, so each PR preview gets
      its own router that asks its own backend. The host is the one the
      app's backend router already matches: `${SUBDOMAIN:-<app>}.${DOMAIN}`
      on a shared server, the app's own domain where it has one (Wishora
      on prod: `${WISHORA_HOST}`, plus `www` if that router serves pages).

```yaml
# Only /api/notify/v1/me/* goes to notify, after the app says who is
# asking. Traefik replaces X-Notify-Token on every request, then removes
# the cookie and the bearer token: notify never sees either.
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.rule=Host(`${SUBDOMAIN:-<app>}.${DOMAIN}`) && PathPrefix(`/api/notify/v1/me`)
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.entrypoints=websecure
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.tls=true
# Above the app's own /api router (Wishora's backend router uses 100).
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.priority=200
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.middlewares=${SUBDOMAIN:-<app>}-notify-auth,${SUBDOMAIN:-<app>}-notify-clean,${SUBDOMAIN:-<app>}-notify-strip
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.service=notify-api@docker
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-auth.forwardauth.address=http://quarantine-${SUBDOMAIN:-<app>}-backend:<port>/api/auth/notify-token
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-auth.forwardauth.authResponseHeaders=X-Notify-Token
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-clean.headers.customrequestheaders.Cookie=
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-clean.headers.customrequestheaders.Authorization=
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-strip.stripprefix.prefixes=/api/notify
```

- [ ] A test that renders the snippet for a sample app and for a preview
      (`SUBDOMAIN=pr-1-<app>`) and checks names, rule, priority, the header
      list and that `Cookie` and `Authorization` are cleared (the repo's
      `tests/` harness). Check on a real Traefik v3.8 that an empty
      `customrequestheaders` value removes the header.
- [ ] Release note: "notify is in the catalog; nothing changes unless you
      add it."

Why a core catalog app and not one per organization: every organization
runs the same version, fixes reach everyone with a core release, and each
organization still runs its own copy with its own data.

### Task 4b: the preview comment says how to rebuild

- [ ] `pr-sandbox-up.yml` says "Rebuilt on every push" in its comment.
      Apps that build previews only on request (Wishora since 2026-12-26)
      need other words: an optional input, for example
      `rebuild_hint: "Comment /preview-web to build again."`, used when
      set. Small; can ship with Task 1.

### Task 5: Backups and watching

- [ ] The `notify` database is in the nightly dump (today's
      `pg_dumpall`, one `pg_dump` per database after C5); nothing to add.
      With C5, it gets point-in-time recovery like the others.
- [ ] SigNoz dashboard and alerts from the spec's *What we watch* table,
      shipped as a file the organization imports.

### Later, only on a trigger (spec, *Scaling*)

| Trigger | Task |
|---|---|
| notify-api CPU over 70%, or over about 5,000 streams per copy | C1 and C2: replicas and rolling deploy for notify-api and notify-worker |
| Connections over 80% of a role's limit | C3: PgBouncer; notify queries go pooled, `LISTEN` stays direct |
| notify's writes slow other apps down | notify's own Postgres server: a second `postgres` service in core, opted into per app (`db_server: notify`) |
| `NOTIFY` slows commits (over about 1,000–2,000 signals per second) | C7: Valkey with auth and limits, `needs_redis: true` on notify |
| Many consumers of the same events, more than one server, or over about 5,000–10,000 durable events per second | A NATS JetStream catalog entry, with its own design |

## Order

Step names are those of QuarantineAl/notify `docs/ROADMAP.md`.

1. Task 1 (C4) with Task 4b: one minor release (C-1). C6 and C5 follow the
   scaling plan's Tasks 2 and 3 (C-2, C-3).
2. Task 3 (C9) and Task 2 (C8): one minor release (C-4).
3. Task 4 and Task 5: one minor release (C-5), after notify's first image
   and packages are published (N-2).
