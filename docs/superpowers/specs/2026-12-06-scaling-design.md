# Scaling first-party apps: replicas, pooled Postgres, point-in-time recovery

Date: 2026-12-06. Status: draft, for discussion. Not scheduled.

Implementation plan: `docs/superpowers/plans/2026-12-06-scaling.md`.

## Why

Today every first-party app runs as one container, deploys with a short
outage, and is limited to the size of one VM. Recovering from a database
mistake is limited to last night's dump. That is right for small apps,
and it stays the default. But an app that grows needs a path that doesn't
mean leaving the platform:

- run several copies of its backend and frontend behind Traefik,
- deploy without dropping requests,
- share the one Postgres safely with every other app and Zitadel,
- recover to a point in time, not to last night,
- give each pull request preview its own database,
- have server-side infrastructure for background jobs, real-time updates
  (SSE) and a shared notification service.

This document says what the core must change for that, in which order, and
which mistakes to avoid. Apps keep their own migration plans (for example,
moving from a SQLite file to the shared Postgres) in their own repos.

## Where things stand (core v1.10.1)

| Area | Today | Where |
|---|---|---|
| Host | One VM per environment. The docs' example puts dev and prod VMs on one hypervisor. Multi-node orchestration is explicitly out of scope. | `README.md:6-10`, `docs/site/guides/environments/vm-sizing.md:9-11` |
| Containers | Every app and infra service sets `container_name`, so a service can't have more than one replica. The scaffold does the same. | `scripts/new-app.sh:121` |
| Deploy | `quarantine app deploy` runs `docker compose up -d`: the old container stops, then the new one starts. Short outage on every deploy. | `bin/quarantine:1405-1475` |
| Postgres | One `postgres:17.12-alpine`, `mem_limit` 1g, stock settings (`max_connections` 100), no pooler. | `infra/data/postgres/compose.yaml`, `defaults.env:20` |
| Provisioning | Role + database per app. No `CONNECTION LIMIT`, and `PUBLIC` keeps `CONNECT` on every database. | `provisioners/postgres.sh:112-128` |
| Backups | Nightly `pg_dumpall` plus restic. Up to 24 h of data lost; a restore is all-or-nothing (all apps and Zitadel go back together). | `provisioners/backup.sh:323-365`, `docs/site/guides/backups.md:135-140` |
| PR sandboxes | Their own compose project, but a `needs_db` sandbox writes to the **persistent** database. No hooks around `sandbox up`/`down`. | `docs/site/guides/pr-sandboxes.md:149-151` |
| Traefik | v3.8.0, Docker provider, default timeouts, no rate limiting, no trusted-proxy list. DNS records are DNS-only (not proxied by Cloudflare). | `infra/edge/traefik/compose.yaml`, `docs/site/guides/environments/new-environment.md:24` |
| Valkey | Defined, but no password, no memory limit, and nothing ever starts it. | `infra/data/redis/compose.yaml`, `docs/site/architecture.md:187-188` |
| Garage | Single node, `replication_factor = 1`, data on the same host. Backed up as plain files while running. | `apps/third-party/garage/` |
| Machine users | Created with `quarantine machine onboard`; the secret is stored but not delivered to the calling app. | `docs/site/guides/users/machine-users.md` |
| Networks | `edge` is one flat network shared by all projects. A service name is a DNS alias there, so a persistent app and its sandboxes can share an alias and get round-robin traffic. | `bin/quarantine:703-708`, `docs/site/guides/apps/add-oidc.md:70` |

## Goals

- An app can declare N replicas of a stateless service, and Traefik
  balances across them.
- `quarantine app deploy` can roll out with no outage for apps that have a
  health check.
- Apps reach Postgres through a pooler, with a connection budget per app,
  so N replicas can't exhaust `max_connections` for everyone else.
- Point-in-time recovery for the shared Postgres, off-host, with a restore
  that can be tested, and a per-database restore for the common
  "one app broke its data" case.
- `sandbox up` can give a `needs_db` app a database of its own, dropped by
  `sandbox down`.
- Valkey, when an app opts in, starts with auth and a memory limit.
- A machine user's secret can be delivered to the app that calls with it.
- Everything above is opt-in. An app that changes nothing deploys exactly
  as today.

## Non-goals

- Multi-host orchestration (Kubernetes, Swarm, Nomad). The README rules it
  out; stage 2 below records the path, not a feature.
- App code changes (async database calls, object storage, job queues).
  Each app plans its own.
- A notification service in the core. It is an organization app; the core
  only provides the building blocks (pooler, machine users, ForwardAuth,
  optional Valkey).
- Read replicas for Postgres. Not needed at this size.

## Anti-goals

- Breaking a single-container app or forcing every app to change its
  compose file.
- A pooler or archiver that becomes a new single point of failure with no
  way around it. Apps keep a direct connection for migrations and
  `LISTEN`.
- Secrets in logs, in compose files in git, or in process lists.
- Infrastructure that runs idle "just in case". Each piece starts only
  when a manifest or catalog entry asks for it.
- Restores that silently roll back Zitadel or other apps.

## Target architecture

### Stage 1: one VM per environment, ready to scale

```
              Cloudflare DNS (DNS-only, as today)
                            │
                  ┌─────────▼──────────┐
                  │ Traefik v3.8       │ TLS, routing, health-checked load balancing,
                  │                    │ ForwardAuth, rate limits, retries
                  └───┬───────┬────────┘
       ┌──────────────┘       │        └───────────────┐
┌──────▼──────┐   ┌───────────▼─────────┐   ┌──────────▼──────────┐
│ app web ×N  │   │ app api ×N          │   │ org services        │
│ (stateless) │   │ (stateless)         │   │ e.g. notifications  │
└─────────────┘   │ app worker ×1..M    │   └──────────┬──────────┘
                  └───────────┬─────────┘              │
                  ┌───────────▼────────────────────────▼──┐
                  │ PgBouncer (transaction mode)          │
                  └───────────────────┬───────────────────┘
                  ┌───────────────────▼───────────────────┐   WAL + base backups
                  │ Postgres 17: one database per app,    │──▶ off-host (pgBackRest)
                  │ plus Zitadel                          │
                  └───────────────────────────────────────┘
   Garage (S3 objects)     Valkey (opt-in)     Zitadel     OTel → SigNoz
```

Rules every scalable app follows (documented in the adding-an-app guide,
not enforced by the core):

1. **Stateless containers.** Data in Postgres, files in Garage, sessions in
   signed or encrypted cookies or the database. Nothing that matters lives
   in a container's memory or filesystem.
2. **API and worker are separate services from the same image.** HTTP
   replicas never run scheduled jobs; workers take jobs from a queue
   (for example pg-boss on Postgres), so a job runs once, not once per replica.
3. **A health check that means "ready".** Traefik routes only to healthy
   containers, and the rolling deploy waits on it.
4. **Graceful shutdown.** On `SIGTERM`: stop accepting, finish in-flight
   requests, close long-lived connections (SSE) with a reconnect hint, exit
   inside `stop_grace_period`.
5. **Apps never read each other's databases.** They talk over HTTP APIs
   (machine-user tokens) or events.

### Stage 2: more than one host (later, if ever)

Only when a measured trigger says so: an uptime target one machine can't
meet, CPU above about 70% sustained after growing the VM, or a business
need to survive a hardware failure. Then:

- a second VM **on different hardware** (another VM on the same hypervisor
  doesn't remove the single point of failure),
- a Postgres standby fed by streaming replication (pgBackRest can build it
  from the same backups), with manual failover first,
- Cloudflare Load Balancing or DNS failover in front of the two Traefiks,
- Garage with three nodes (`replication_factor = 3`) if objects must
  survive a host loss.

This is a different platform shape (the README excludes multi-node
orchestration), so it gets its own design when the time comes.

## Load balancing

| Layer | What | Notes |
|---|---|---|
| Between hosts | None today (DNS-only). Stage 2: Cloudflare Load Balancing or DNS failover. | Proxying through Cloudflare would change client IPs (needs Traefik `forwardedHeaders.trustedIPs` with Cloudflare's ranges, and the apps' `trust proxy` hop count) and may buffer SSE. Not part of this design. |
| Inside a host | Traefik's Docker provider finds every healthy replica that has the same labels. | Strategy per service with the label `traefik.http.services.<svc>.loadbalancer.strategy`. v3.8 supports `wrr` (default), `p2c`, `hrw` and `leasttime`. Use `wrr` for short requests and `leasttime` or `p2c` for services that hold long SSE connections. |
| Health | `loadbalancer.healthcheck.path` label plus the container `healthcheck`. | Both. The container health check gates the rollout; Traefik's check takes a replica that stops answering out of rotation. |
| Resilience | Middlewares: `retry` (idempotent routes only), `circuitBreaker`, `rateLimit`, `inFlightReq`. | Provided as documented label snippets, not global defaults. |
| Service to service | A per-project network alias on `edge` (see C1), never a bare service name. | Fixes the round-robin-between-sandboxes problem. |
| Database | PgBouncer. | Pools connections; it doesn't balance load. |

No sticky sessions. An app that needs them is keeping state in a replica,
and that's the thing to fix.

## Capabilities

Each lists the approaches considered and the one picked.

### C1. Replicas for app services

1. **Picked: opt-in per service.** A replicated service drops
   `container_name`, declares `deploy.replicas`, and gets a unique network
   alias on `edge` built from the compose project
   (`${COMPOSE_PROJECT_NAME}-<service>`). Traefik labels stay the same.
   `new-app.sh --replicas` scaffolds it. ForwardAuth addresses (today the
   container name, `add-oidc.md:70`) use the per-project alias, which is
   unique per sandbox but resolves to all replicas of that one project.
2. Remove `container_name` everywhere: simpler rule, but it renames every
   container and breaks `docker logs quarantine-<app>` habits and scripts.
3. `docker compose --scale` at deploy time: replicas wouldn't survive a
   `quarantine start`, which re-runs `up` without the flag.

Sizing: each replica adds its `mem_limit` to the VM formula
(`vm-sizing.md:16-25`). `quarantine check` warns when the sum exceeds the
VM's memory.

### C2. Rolling deploy

1. **Picked: scale-up-then-retire in `quarantine app deploy --rolling`**,
   for replicated services with a health check:
   `docker compose up -d --no-recreate --scale <svc>=2N` with the new image,
   wait until the N new containers are healthy (Traefik then routes to
   them), stop the N old ones by container id (SIGTERM, then
   `stop_grace_period`), and remove them. On failure, remove the new ones
   and leave the old ones serving. This is the algorithm `docker-rollout`
   uses; implementing it in `lib/` avoids a plugin on every host.
2. Blue/green with two compose projects and a Traefik weight switch:
   cleaner cut-over, but it doubles the project and network logic and the
   sandbox code.
3. Keep the outage and document it: fine for the default, not for apps
   that opted in to replicas.

Database migrations aren't part of the rollout. Apps run them under a
Postgres advisory lock at start, or as a one-off `migrate` service before
the rollout. Either way, migrations must stay backward compatible for one
release (expand, then contract), because old and new containers serve
side by side for a short time.

### C3. PgBouncer

1. **Picked: `infra/data/pgbouncer`**, transaction pooling, on the
   `quarantine-db` network, started when any manifest app has
   `needs_db: true` and `db_pooled: true` in the catalog. One pool per app
   database, sized from a catalog field (`db_pool_size`, default 10).
   Credentials from the same generated `db_password` (userlist written by the
   provisioner, never committed). PgBouncer ≥ 1.21 with
   `max_prepared_statements` set, so drivers that use prepared statements
   work in transaction mode.
   Apps get `DATABASE_HOST_POOLED_<APP>`. The direct host stays available
   for migrations, `LISTEN/NOTIFY`, and session-level advisory locks,
   which don't work through transaction pooling.
2. Pooling in each app only (driver pool): no new component, but N
   replicas × pool size still multiply, and nothing protects Zitadel.
3. Pgcat or Supavisor: more features (sharding, load balancing) the
   platform doesn't need, and less operational history.

### C4. Postgres safety settings

- Settings through the compose `command` (`-c` flags) from `defaults.env`:
  `max_connections` (keep about 100; the pooler absorbs replicas),
  `shared_buffers` about 25% of `POSTGRES_MEM_LIMIT`,
  `idle_in_transaction_session_timeout`, and
  `shared_preload_libraries=pg_stat_statements`. `pg_stat_statements` ships
  with the stock image, so the "plain stock Postgres" rule holds.
- Provisioner, per app role: `ALTER ROLE … CONNECTION LIMIT <n>`,
  `ALTER ROLE … SET statement_timeout = '30s'` (overridable per app),
  `REVOKE CONNECT ON DATABASE <db> FROM PUBLIC` then grant it to the owner.
  Zitadel gets the same treatment with limits that fit its needs.
- `POSTGRES_MEM_LIMIT` raised when more apps move to Postgres, with the
  VM-sizing formula updated.

### C5. Point-in-time recovery and restores

1. **Picked: pgBackRest** in its own container: `archive_mode=on`,
   `archive_command` to pgBackRest, weekly full + daily differential base
   backups, WAL kept for the retention window, repository **off the host**
   (SFTP or S3 at the same place as the restic repository, never the
   local Garage). Also keep a **nightly per-database `pg_dump -Fc`** plus
   `pg_dumpall --globals-only`, replacing the single `pg_dumpall`, so one
   app can be restored without rolling back Zitadel or the others. Physical
   point-in-time recovery always restores the whole cluster, so the logical
   dumps cover the per-app case.
2. wal-g: lighter and S3-first, but weaker SFTP support and fewer built-in
   checks (`pgbackrest check`, `verify`).
3. Logical dumps more often (hourly): simple, but it still loses up to an
   hour, and dumps grow with the data.

Restore drill: `quarantine backup drill` restores the latest backup into a
throwaway Postgres container, runs `pgbackrest verify` and a sanity query
per database, reports the time it took, and fetches `ping_url` on success.
Monthly via the existing systemd timer pattern. A drill that has never
passed means there is no backup.

### C6. A database per PR sandbox

1. **Picked: core hooks in `sandbox up`/`down`.** For a `needs_db` app,
   `up` asks the provisioner (admin role) to `CREATE DATABASE <app>_pr_<n>
   OWNER <app>` and exports `DATABASE_NAME_<APP>=<app>_pr_<n>` into that
   sandbox's environment; `down` terminates its connections and drops it.
   The app role never gets `CREATEDB`. The same hook can create a bucket
   prefix or bucket for `needs_bucket` apps, so previews stop sharing the
   persistent bucket.
2. Schema per PR inside the app's own database, created by the app from
   `${SUBDOMAIN}`: works today without core changes (the role owns its
   database), but every app re-implements it, and a broken drop leaves
   schemas behind in the persistent database.
3. Leave it: previews write to the persistent dev database. That's the
   current behaviour and the main reason apps stay on SQLite.

Leftovers: `quarantine sandbox gc` drops `*_pr_<n>` databases whose PR is
closed (GitHub API) or older than N days.

### C7. Valkey, when an app needs it

- Started by a catalog field (`needs_redis: true`), not by hand-edited
  profile lists.
- `requirepass` or an ACL user per app (generated secret, delivered as
  `REDIS_URL_<APP>`), `maxmemory` with `noeviction` (queues and streams must
  never be evicted silently), `mem_limit`, AOF persistence on.
- Backups: an `appendonly` copy taken through `BGREWRITEAOF`/`SAVE` before
  the volume is read, not a raw copy of a live file.
- Postgres stays the first choice for queues (pg-boss) and fan-out
  (`LISTEN/NOTIFY`) at this size. Valkey is for when measurements say so.

### C8. Traefik for long-lived connections

- Document and test SSE through Traefik: response streaming with no
  buffering, `respondingTimeouts` on `websecure` checked against a
  10-minute SSE stream (the v3 defaults haven't been verified for this),
  and the `flushInterval` behaviour for `text/event-stream`.
- Documented label snippets for `rateLimit`, `inFlightReq`, `retry`,
  health checks and the `leasttime` strategy.
- `forwardedHeaders.trustedIPs` left empty while DNS stays unproxied.

### C9. Machine users that reach their app

`quarantine machine onboard <user> --grant <app> <role> --deliver-to <caller-app>`
also writes `MACHINE_CLIENT_ID_<USER>` and `MACHINE_CLIENT_SECRET_<USER>`
into the caller's `apps/<caller>.sops.env`, and prints which commit to
make. Service-to-service calls (for example an app publishing to a shared
notification service) then need no hand-copying of secrets.

### C10. Replicas in telemetry

Replicas set `OTEL_RESOURCE_ATTRIBUTES=service.instance.id=…` from the
container hostname (an app-side entrypoint line, documented), so SigNoz can
tell them apart. The core adds `deployment.environment` for every app.

### C11. Garage backups

Take Garage's metadata snapshot before the volume is backed up, instead of
copying a live LMDB file. Check the exact command for Garage v2.5 when
this is built (unverified here). Until then, document the risk in
`backups.md`.

## Pitfalls found in review, and their fixes

| # | Pitfall | Effect | Fix |
|---|---|---|---|
| 1 | `container_name` on every service | No replicas | C1: opt-in replicated services, per-project alias |
| 2 | Deploy = stop then start | An outage on every deploy | C2: rolling deploy for replicated services |
| 3 | Sandboxes share the persistent database (and bucket, and keys) | A preview can corrupt dev data; apps avoid Postgres because of it | C6: a database (and bucket prefix) per PR, dropped on `down`, plus `gc` |
| 4 | `max_connections` 100, no pooler, 1g memory, shared with Zitadel | N replicas × pool size exhaust connections; login fails for every app | C3 PgBouncer, C4 per-role `CONNECTION LIMIT` and timeouts |
| 5 | Nightly `pg_dumpall` only | Up to 24 h lost; restores roll back every app and Zitadel together | C5 pgBackRest point-in-time recovery off-host, plus per-database dumps |
| 6 | Restore never tested automatically | Unknown recovery time, maybe no recovery | C5 monthly `backup drill` with ping |
| 7 | `PUBLIC` can `CONNECT` to every app database | An app with a leaked password can try others' databases | C4 `REVOKE CONNECT … FROM PUBLIC` |
| 8 | Valkey: no auth, no memory limit, never started | Unsafe the day someone turns it on | C7 |
| 9 | Flat `edge` network, service-name aliases | Round-robin into a sandbox by accident | C1 per-project aliases; document "never address a bare service name" |
| 10 | Traefik timeouts unverified for SSE | Streams cut every N seconds, reconnect storms | C8 test and document; apps send heartbeats and use `Last-Event-ID` |
| 11 | Machine-user secrets not delivered | Hand-copying secrets, drift between environments | C9 `--deliver-to` |
| 12 | Garage LMDB copied live | A backup that may not restore | C11 metadata snapshot first |
| 13 | Each replica and sandbox adds `mem_limit` | OOM, swap thrash on a VM that can't grow memory without a stop/start | `quarantine check` warns; vm-sizing formula counts replicas |
| 14 | Dev and prod on one hypervisor; Postgres, Garage, Zitadel single-instance | One hardware fault takes both environments down | Accept for now, write it down; stage 2 when a trigger is hit |
| 15 | `catalog.yaml` says `DATABASE_URL_<APP>` is injected, but it isn't | Confusing for app authors | Fix the comment, or inject it (and a pooled variant) in C3 |
| 16 | Migrations racing at start when N replicas boot | Corrupt or half-applied schema | Rule in the guide: advisory lock around migrations, or a one-off migrate service; expand/contract migrations |
| 17 | Old and new code side by side during a rolling deploy | Errors from schema or asset skew (for example Next.js chunks or server actions) | Expand/contract migrations; frontends set a build/deployment id and keep the previous assets reachable during the switch (app-side) |
| 18 | Logical replication slots, long transactions, or a stuck archiver fill the disk with WAL | Postgres stops accepting writes | Alert on `pg_wal` size and archiver failures (`pg_stat_archiver`) in SigNoz; `max_slot_wal_keep_size` |
| 19 | PgBouncer transaction mode breaks session features | `LISTEN`, `SET`, session advisory locks and temporary tables misbehave | Direct host kept and documented for those; `SET LOCAL` only through the pooler |
| 20 | Health check that only says "process alive" | Traffic sent to a replica that can't reach the database | Guide: readiness checks the database with a short timeout; liveness stays cheap |

## Order

Each step is useful alone and ships as its own minor release:

1. C4 Postgres safety settings and `REVOKE CONNECT` (small, no new
   components).
2. C5 pgBackRest point-in-time recovery, per-database dumps, `backup drill`.
3. C3 PgBouncer.
4. C6 database per PR sandbox, `sandbox gc`.
5. C1 + C2 replicas and rolling deploy; C8 Traefik/SSE docs; C10.
6. C9 machine-user delivery; C7 Valkey hardening; C11 Garage snapshot.

Steps 1 and 2 make sense even if no app ever runs replicas.

## Open questions

- Off-host repository for pgBackRest: the same place as the restic
  repository (SFTP/REST), or an S3 bucket elsewhere?
- Recovery targets per environment: how much data loss (RPO) and how long a
  restore (RTO) are acceptable on prod?
- Should C6 also cover OIDC (a client per sandbox) or keep sharing the
  app's client, as today?
- When an organization reaches stage 2, is a second VM with
  standby and failover enough, or does it mean moving to an orchestrator?
