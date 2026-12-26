# Notify on the platform (core) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** what the core platform needs so any organization can run `notify` next to its apps, and so apps can publish to it and their people can read from it.

**Architecture:** notify is a first-party catalog app (two services, `notify-api` and `notify-worker`, one `notify` database on the shared Postgres). Apps publish with a Zitadel machine user the platform delivers to them (C9). People reach notify through their app's own host at `/api/notify`, with a Traefik ForwardAuth call to the app. Long-lived SSE streams go through Traefik (C8).

**Spec:** `docs/superpowers/specs/2026-12-26-notify-design.md` (read it first). Depends on the scaling design (PR #43): C4, C8 and C9 here; C1, C2, C3 and C7 only when the scaling triggers in the spec are hit.

## Global Constraints

- Off unless an organization adds `notify` to an environment's manifest.
- notify gets nothing special from the core: it is an app like the others
  (`needs_db`, `needs_oidc` for its machine-user checks, generated
  secrets). If notify needs a core feature, another app could use it too.
- `LISTEN` needs a direct Postgres connection; never point it at PgBouncer
  (scaling pitfall 19).
- No secret in git. Provider keys (the Expo access token, the SMTP login) go into
  each organization's `apps/notify.sops.env`; this plan only names them.

## Review Focus

1. **A person can't read someone else's notifications.** The ForwardAuth
   header is overwritten by Traefik on every request; notify trusts only a
   token signed by that app's key. Pinned in Task 4's snippet test.
2. **An SSE stream survives 10 minutes through Traefik** with heartbeats
   every 25 s, and Traefik doesn't buffer it. Pinned in Task 2.
3. **App A can't publish as app B.** Each machine user maps to one app.
   Pinned in notify's own tests; the platform only delivers credentials
   (Task 3).

---

### Task 1: C4 Postgres safety settings (from PR #43)

Needed before any app with real traffic moves to Postgres, and before
notify shares the server.

- [ ] `max_connections`, `shared_buffers`, `idle_in_transaction_session_timeout`,
      `pg_stat_statements` from `defaults.env`.
- [ ] Per app role: `CONNECTION LIMIT`, `statement_timeout`,
      `REVOKE CONNECT ... FROM PUBLIC`.
- [ ] Fix the `catalog.yaml` comment that says `DATABASE_URL_<APP>` is
      injected (scaling pitfall 15). Apps use
      `generated_secrets: [{key: db_password, env: DATABASE_PASSWORD_<APP>}]`,
      as n8n and listmonk do.

Why first: small, no new component, and it protects Zitadel's connections
from a busy app.

### Task 2: C8 SSE through Traefik

- [ ] A test app (or notify's own `/v1/health/stream`) that streams one
      event every 25 s for 10 minutes; check through Traefik v3.8 that
      nothing buffers and nothing cuts the stream.
- [ ] Set `respondingTimeouts` on `websecure` if the defaults cut it;
      write down what was measured.
- [ ] Guide page `docs/site/guides/apps/live-updates.md`: SSE labels,
      heartbeats, `Last-Event-ID`, why not WebSockets.

Why: both notify and Wishora's own chat stream (Wishora D15) depend on it,
and a timeout found in production shows up as reconnect storms.

### Task 3: C9 machine users delivered to the caller

- [ ] `quarantine machine onboard <user> --grant <app> <role> --deliver-to <caller-app>`
      writes `MACHINE_CLIENT_ID_<USER>` and `MACHINE_CLIENT_SECRET_<USER>`
      into the caller's `apps/<caller>.sops.env` and prints the commit to
      make.
- [ ] Docs: "Let your app publish to notify" (one command per app and
      environment).

Why: without it, each app's publisher secret is copied by hand into each
environment, which drifts and leaks.

### Task 4: notify in the catalog

- [ ] `catalog.yaml` entry `notify` (`kind: app`, `needs_db: true`,
      `needs_oidc: true`, `zitadel_roles: ["notify:publish"]`,
      `generated_secrets`: `db_password` as `DATABASE_PASSWORD_NOTIFY`,
      `unsubscribe_secret` as `NOTIFY_UNSUBSCRIBE_SECRET`).
- [ ] `apps/first-party/notify/compose.yaml`: `notify-api` (Traefik router
      only for `/v1/unsubscribe` on `notify.<domain>`; everything else
      reaches it through app hosts) and `notify-worker` (no router). Image
      `ghcr.io/quarantineal/notify` pinned by version; health checks;
      `mem_limit` 256m each; `stop_grace_period` 30s so streams close
      cleanly.
- [ ] Settings named, not set: `NOTIFY_EXPO_ACCESS_TOKEN`,
      `NOTIFY_SMTP_HOST`, `NOTIFY_SMTP_USER`, `NOTIFY_SMTP_PASSWORD`, in the organization's
      `apps/notify.sops.env`.
- [ ] Label snippet for an app's compose, in
      `docs/site/guides/apps/notifications.md`:

```yaml
# On the app's own host: /api/notify goes to notify, after the app says
# who is asking. Traefik replaces X-Notify-Token on every request.
traefik.http.routers.<app>-notify.rule: Host(`<app>.${DOMAIN}`) && PathPrefix(`/api/notify`)
# Above the app's own /api router (Wishora's backend router uses 100).
traefik.http.routers.<app>-notify.priority: "200"
traefik.http.routers.<app>-notify.middlewares: <app>-notify-auth,<app>-notify-strip
traefik.http.routers.<app>-notify.service: notify-api@docker
traefik.http.middlewares.<app>-notify-auth.forwardauth.address: http://<app backend container>:<port>/api/auth/notify-token
traefik.http.middlewares.<app>-notify-auth.forwardauth.authResponseHeaders: X-Notify-Token
traefik.http.middlewares.<app>-notify-strip.stripprefix.prefixes: /api/notify
```

- [ ] A test that renders the snippet for a sample app and checks the
      rule, priority and header (the repo's `tests/` harness).
- [ ] Release note: "notify is in the catalog; nothing changes unless you
      add it."

Why a core catalog app and not one per organization: every organization
runs the same version, fixes reach everyone with a core release, and each
organization still runs its own copy with its own data.

### Task 5: Backups and watching

- [ ] The `notify` database is in today's nightly `pg_dumpall`; nothing to
      add. With C5, it gets point-in-time recovery like the others.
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

1. Task 1 (C4) and Task 3 (C9): one minor release.
2. Task 2 (C8): can ship with 1, or alone.
3. Task 4 and Task 5: one minor release, after notify's first image
   exists (notify repo, step N1 in the spec).
