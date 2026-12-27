# Notify: one notification service for every app

Date: 2026-12-26. Status: approved by the owner on 2026-12-26. First app: Wishora
(QualitechAl/wishora). Builds on the scaling design
(`docs/superpowers/specs/2026-12-06-scaling-design.md`, PR #43): C4, C5
and C6 before Wishora moves to Postgres,
C8 and C9 before notify runs, and C1, C2, C3 and C7 only when the scaling
triggers below are hit.

## Why

Every app we build has a web site and a phone app (Expo): Wishora today,
then termini, beaumora, menuqr, kujtime, shoperoo. Each one needs the same
things:

- a bell with a list of notifications and an unread count, read state kept
  across web and phone;
- live updates while a page is open, without polling every few seconds;
- push to phones (Android and iPhone), and later web push;
- email, one at a time or as a digest, with an unsubscribe link;
- later SMS and WhatsApp (termini's ADR-0004);
- per-person settings ("email me about this, never push me about that");
- the same text in every language the app supports;
- delete everything about a person when their account goes.

Built inside each app, that is six copies of the same hard parts (retries,
duplicates, dead phone tokens, digests, preferences, streams). Wishora
already has the first copy (`backend/src/notifications`, a bell that polls
every 30 s), and termini was about to start the second.

## Decision in one page

1. **Our own small service, `notify`**, in its own repo
   (`QuarantineAl/notify`), shipped as a core catalog app. Every
   organization runs its own copy next to its apps (QuarantineAl on its
   servers, QualitechAl on its prod server), so data never crosses
   organizations.
2. **Apps decide, notify delivers.** An app decides *who* is told *what*
   (it knows its own rules: who is in a Secret Santa group, who owns a
   gift list). Notify stores, delivers on each channel, retries, applies
   preferences and tracks read state. Chat is not a notification and stays
   in each app.
3. **Postgres for everything at the start**: a `notify` database on the
   shared core Postgres. Jobs with pg-boss, live fan-out with
   `LISTEN/NOTIFY`, an outbox table in each app. No Redis, no broker.
4. **Server-Sent Events (SSE)** for live updates in browsers, and in the
   phone app while it is open. **Expo push** for phones in the background.
5. **One way in for people**: `https://<app domain>/api/notify/*`. Traefik
   sends it to notify after asking the app (ForwardAuth) who the person
   is. Works the same for a web cookie and a phone's bearer token.
6. **One way in for apps**: a Zitadel machine user per app, role
   `notify:publish`, delivered by `quarantine machine onboard --deliver-to`
   (C9).
7. **Grow in steps, each with a measured trigger** (see *Scaling*): more
   copies, then PgBouncer, then notify's own Postgres server, then Valkey
   for fan-out, then NATS JetStream. Kafka only if we ever have its
   problems.

## What we compared

| Option | Why not (or why) |
|---|---|
| **A copy inside each app** | Six copies of retries, digests, dead-token cleanup, preferences and streams. Read state can't be shared across apps. Fine for one app, wrong for six. |
| **Novu, self-hosted (community)** | Needs MongoDB 8, Redis and S3 and four services, at least 4 vCPU and 8 GB: a second platform next to ours. The free edition lacks translations, SSO, roles, outbound webhooks and email tracking, allows one team member, and keeps Novu branding. The missing parts are in proprietary packages. |
| **Novu Cloud, Knock, Courier, OneSignal** | Simple to start, but pay per notification (Novu: about $1.20 per 1,000 runs beyond the plan), personal data (names, phone numbers, emails) leaves our servers, and every app's core flow depends on a third party. |
| **Firebase only** | Firebase Cloud Messaging is free and good, but it is only the phone transport. It has no bell, read state, email, digests or preferences. We use it underneath Expo push. |
| **WebSockets (Socket.IO)** | Two-way channels we don't need: the server only tells the browser "something changed". SSE is plain HTTP, goes through Traefik like any request, reconnects by itself and resumes with `Last-Event-ID`. |
| **Kafka, RabbitMQ, NATS now** | A new stateful system to run, back up and upgrade, for a load Postgres handles. Each has a clear trigger below. |
| **Our own service (picked)** | Small (one API, one worker), on what we already run (Postgres, Zitadel, Traefik, SigNoz), our data stays on our servers, no per-message cost, and every app gets the same features at once. The cost is building and owning it. |

## How it fits together

```
 app (e.g. Wishora)                             notify
 ─────────────────                              ──────────────────────────────
 use case: one transaction                      notify-api (NestJS)
   change data                                    POST /v1/events  (machine user)
   INSERT INTO notify_outbox                      PUT  /v1/types   (machine user)
                                                  /v1/me/*          (people, via ForwardAuth)
 app worker: relay (pg-boss job)                  GET  /v1/me/stream  (SSE)
   SELECT ... FOR UPDATE SKIP LOCKED   ──POST──▶  INSERT event ... ON CONFLICT DO NOTHING
   mark sent                                      + one fan-out job, same transaction
                                                       │
                                                       ▼
                                                notify-worker (pg-boss)
                                                  fan-out: notification rows and
                                                  pg_notify('notify', recipients)
                                                  in one transaction, so the signal
                                                  reaches streams only once the
                                                  rows exist
                                                  preferences, digests
                                                  ├─ email  ──▶ SMTP (any provider; SES later)
                                                  ├─ push   ──▶ Expo push ──▶ FCM / APNs
                                                  ├─ web push (later)
                                                  └─ SMS / WhatsApp (later)

 browser / phone ──https://<Wishora's host>/api/notify/v1/me/*──▶ Traefik
        ForwardAuth ──▶ Wishora /api/auth/notify-token (cookie or bearer)
                    ◀── X-Notify-Token: 60-second JWT {sub, app, tenant}
        Traefik removes Cookie and Authorization, then ──▶ notify-api
        (checks the JWT with a public key Wishora registered)
```

### Why each part

**Outbox in each app.** The app writes the event in the same transaction
as the change that caused it. If notify is down, events wait in the app's
database; nothing is lost and the user's action never fails because of a
notification. The relay may send an event twice; notify ignores the copy
by `(app, idempotencyKey)`, so each event lands once. This is the only
pattern that is both reliable and simple without a broker.

**NestJS and Drizzle.** Wishora and beaumora already use them, with the
same engineering standards, telemetry setup and tests. A new language would
add nothing.

**Postgres.** We already run it, back it up and watch it. One database
gives us transactions across notifications and deliveries, a job queue
(pg-boss uses `SKIP LOCKED`), and a signal between copies (`LISTEN/NOTIFY`).
At our size one Postgres does thousands of small inserts per second; the
real limits are the providers (see *Scaling*).

**pg-boss.** Retries with backoff, dead letters, delayed jobs (digests,
push receipts) and singleton schedules, stored in the same database. One
job per *event*, not per recipient: the job fans out with batched inserts,
so a message to 5,000 people is one job and a few statements.

**SSE.** The stream carries only "your count changed" or "new notification
<id>", never the text, and the client then fetches. A lost signal costs
nothing: the next fetch or the 60-second fallback poll catches up. Each
notify-api copy `LISTEN`s on one direct connection and forwards signals to
the streams it holds.

**Expo push.** The phone apps are Expo apps. One HTTP API sends to both
FCM (Android) and APNs (iPhone). It is free, and the FCM key and Apple key
are uploaded to Expo once per app instead of living on our servers. The
push sender is an adapter: if Expo's limits or availability become a
problem, a second adapter talks to FCM and APNs directly, and nothing else
changes.

**ForwardAuth through the app's own domain.** The app already knows its
people: Wishora checks a session cookie for the web and a Zitadel bearer
token for the phone app (`AppLogins`). So the app answers one question,
"who is this?", with a 60-second token signed by its own key. Traefik
then removes the request's `Cookie` and `Authorization` headers (a headers
middleware), so notify never sees a session cookie or a Zitadel token. No
CORS (same origin), no Zitadel change. The check runs once when an SSE
stream opens. Traefik overwrites `X-Notify-Token` on every request, so it
can't be forged. Only `/api/notify/v1/me/*` is routed this way; the apps'
endpoints are reached on the internal network only.

**Machine users for publishing.** Each app publishes with its own Zitadel
machine user (`client_credentials`). Notify maps the machine user to one
`app`, so app A can never publish as app B.

**One copy per organization.** Each organization's notify holds only its
own apps' data, runs on its own server and is backed up with its own
Postgres. No cross-organization trust to design.

**PR previews never reach notify.** A preview runs a pull request's code
next to dev's real people. With notify's publisher credentials or the
app's signing key, it could write into their bells, phones and email, or
read their notifications. So previews get neither: no `NOTIFY_*` settings
and no signing key. The core makes this possible (C9): `sandbox up` sets
`QUARANTINE_PREVIEW`, and the app's compose loads
`apps/<app>${QUARANTINE_PREVIEW:+-preview}.env`, so a preview never loads
the file that holds them. Their `/api/notify` route exists (the labels are
shared) but their ForwardAuth answers 401. Without credentials the app
doesn't write to its outbox at all and its relay doesn't run, so previews
log no errors and raise no outbox alerts. Notification changes are tried on dev after merge. If that
becomes too slow, a later step can give each preview its own app name,
machine user and key (a sandbox hook like C6), never dev's.

## Contract

```json
POST /v1/events   (machine user, role notify:publish)
{
  "app": "wishora",
  "tenant": null,
  "type": "group.chat",
  "recipients": [
    { "sub": "<zitadel sub>" },
    { "contact": { "email": "ana@example.com", "locale": "sq" } }
  ],
  "idempotencyKey": "group.chat:<groupId>:<messageId>",
  "collapseKey": "group.chat:<groupId>",
  "href": "/secret-santa/groups/<groupId>/open?tab=chat",
  "params": { "actor": "Ana", "group": "Office Santa" },
  "channels": { "inApp": true, "email": "digest", "push": true },
  "traceparent": "00-..."
}
```

- `tenant`: for apps that serve many businesses (termini: one salon is one
  tenant). Null for Wishora. Preferences and lists are kept per tenant.
- `recipients`: a Zitadel `sub` for people with accounts, or a `contact`
  for people without one (a Wishora guest, a termini client who booked by
  phone). A contact gets email or SMS only: no bell, no push.
- `idempotencyKey`: the same event never lands twice (unique per app).
- `collapseKey`: a newer event updates each recipient's notification with
  the same key (back to unread, to the top) instead of adding one more
  line, like Wishora's chat today. Notify keeps it per recipient, so the
  app never puts a person's id in a key. Without one, every event is a new
  line; with `"once": true`, a recipient gets the key at most once ever.
- `href`: a stable route with no secrets. Web opens it on the app's
  domain, the phone app maps it to a screen.
- `params`: checked against the schema the app registered for `type`;
  unknown keys are refused, so personal data can't slip in by accident.
- `channels`: what the app allows; the person's preferences can only turn
  channels off, never on.

Types and texts: on every deploy the app sends `PUT /v1/types` with its
types, the schema of their params, and a template per language for in-app,
email subject and body, and push. A broken template is refused at that
moment, not when a notification is sent.

People (all through `https://<app domain>/api/notify`):

| Call | What |
|---|---|
| `GET /v1/me/notifications?cursor=` | List, newest first, text in the asked language |
| `GET /v1/me/count` | Unread count |
| `POST /v1/me/notifications/read` | Mark some or all read |
| `GET /v1/me/stream` | SSE, with `Last-Event-ID` |
| `PUT /v1/me/devices/<id>` / `DELETE` | Register or remove a phone's Expo push token |
| `GET` / `PUT /v1/me/preferences` | Per type and channel |
| `GET /v1/unsubscribe?t=` and `POST` (one-click, `List-Unsubscribe-Post`) | From an email, signed, no login; on notify's own host |

Apps (machine user, on the internal network): `POST /v1/events`,
`PUT /v1/types`, `PUT /v1/keys` (the public keys its ForwardAuth tokens
are signed with; sent at every start, so rotating is: add the new key,
sign with it, drop the old one a day later), `DELETE /v1/recipients/<sub>`
(account deleted).

## Data (notify's database)

| Table | Holds |
|---|---|
| `apps` | app, machine user id, public keys for ForwardAuth tokens, email sender |
| `event_types` | app, type, params schema, templates per language, default channels |
| `notifications` | id, app, tenant, type, recipient, href, params, collapse key, read_at, created_at |
| `deliveries` | notification, channel, status, attempts, next_attempt_at, provider id |
| `devices` | recipient, app, Expo push token, platform, language, last_seen |
| `preferences` | recipient, app, tenant, type, channel, setting |
| `idempotency_keys` | app, key, created_at; pruned after 30 days |
| `contacts` | hashed email or phone, language, unsubscribed; for people without accounts |

Kept: read notifications 90 days, unread 180 days, deliveries 30 days.
Pruned by a nightly job. `DELETE /v1/recipients/<sub>` removes everything
about a person at once.

## Phones in detail

- The app asks for permission at a moment that makes sense (after
  joining a Secret Santa, not at first launch), gets an Expo push token and
  registers it with `PUT /v1/me/devices/<installation id>`.
- Notify sends in batches of 100 (Expo's limit per request) and keeps the
  ticket ids. A job 15 minutes later reads the receipts and deletes tokens
  Expo reports as `DeviceNotRegistered`.
- A push carries a title, a body, the notification id and `href`.
  Tapping it opens the screen for `href`, and the app refetches the list.
- Push text shows on the lock screen, so by default a push template may
  use **no** params: each type lists the params its push may show
  (`pushParams`, empty unless the app says otherwise). Wishora keeps its
  rule that a push never says who reserved what, or who is in a group.
- While the app is open it uses the same SSE stream as the web, through
  `expo/fetch` (it streams responses; to be confirmed in the first
  spike, otherwise it refetches on focus and on push).
- Needs, per app, before any push works: a Firebase project for Android
  (free) and an Apple developer account for iPhone (about $99 a year),
  both keys uploaded to Expo.

## Email in detail

- One SMTP adapter, like Wishora's own mail today (an SMTP account set on
  its admin page). The provider is only settings: SES's SMTP later
  (cheapest, already used by Listmonk). Moving is a change of settings,
  not code (owner, 2026-12-26). Each app sets its sender in `apps`.
- Digests: a delayed job per person and app gathers what is still unread
  after the digest window and sends one email.
- Every email has a signed one-click unsubscribe link
  (`List-Unsubscribe` and `List-Unsubscribe-Post` headers).
- Account emails (log in, confirm an address) stay in each app at first.
  They are not notifications and must never be blocked by a preference.

## Scaling

Numbers below are planning estimates; the load test (roadmap step N-3)
replaces them with measurements.

| Stage | What runs | Good for (estimate) | Move to the next stage when |
|---|---|---|---|
| **S0** | 1 notify-api, 1 notify-worker, `notify` database on the shared core Postgres | Tens of events per second, a few thousand open streams | notify-api CPU over 70% for 15 min, or more than about 5,000 open streams on one copy |
| **S1** | 2+ notify-api copies, 2+ workers (C1, C2), PgBouncer for queries (C3); `LISTEN` stays on a direct connection | Hundreds of events per second, 10,000–20,000 streams | Postgres connections over 80% of the role limit, or notify's writes slow other apps down (I/O wait, WAL volume, other apps' p95) |
| **S2** | notify's own Postgres server; `notifications` partitioned by month | A few thousand notification rows per second | Commits slow down because of `NOTIFY` (it takes a cluster-wide lock at commit), sustained over about 1,000–2,000 signals per second |
| **S3** | Valkey (C7) for the live signal (pub/sub) and for unread counts; Postgres keeps the data and the jobs | Tens of thousands of streams, signals no longer touch Postgres | Several services need to read the same event stream on their own (audit, analytics, webhooks, search), or more than one server or region, or sustained over about 5,000–10,000 events per second that must be durable |
| **S4** | NATS JetStream between apps and notify, and inside notify between api and workers | Hundreds of thousands of messages per second on small servers | Tens of thousands of events per second kept for days and replayed, many independent consumers, a data team: only then Kafka (or Redpanda, Kafka's API with less to run) |

What really limits "thousands per second" first:

- **Phone push.** Expo's documented limit is 600 notifications per second
  per project (check the current number when building). Past it: send
  directly to FCM (its default quota is much higher, about 600,000 per
  minute per project; check) and APNs, through the second push adapter.
- **Email.** Provider quotas: SES starts low (a few per second in a new
  account) and is raised on request; other providers by plan. Digests keep the
  numbers small.
- **One event to many people.** One job per event and batched inserts
  (1,000 rows per statement) keep this cheap; a 50,000-person broadcast is
  a few seconds of work for a worker, not 50,000 jobs.

Why NATS before Kafka: one small binary, simple to run, durable streams
(JetStream), fast, and enough for many times our biggest estimate. Kafka
is built for very large, long-kept event logs and needs a team to run it.
RabbitMQ sits in between, but NATS covers the same jobs with less to run.

Why Valkey only at S3: Postgres already does the job well below S3, and
every new stateful service needs backups, upgrades, memory limits and
alerts (C7). Valkey keeps a role later even when we add NATS: counters,
rate limits and caches.

What we watch (SigNoz), with an alert each:

| Signal | Alert when |
|---|---|
| Oldest unsent row in any app's outbox | Over 2 minutes |
| pg-boss queue age per channel; dead letters | Oldest over 5 minutes; any dead letter |
| Delivery failures per channel and provider | Over 2% for 10 minutes |
| Open streams per notify-api copy | Over 5,000, or uneven by more than 2× |
| Push receipts with errors | Over 5% of a batch |
| notify-api p95 latency | Over 300 ms for 10 minutes |

## Failure modes

| Failure | Effect | Handling |
|---|---|---|
| notify down | Events wait in each app's outbox; the bell shows the last known list | The relay retries with backoff; alert on outbox age |
| An email or push provider down | Deliveries wait and retry, then dead-letter | Alert; digests catch up; the bell is unaffected |
| Stream cut | The page or app reconnects with `Last-Event-ID`; the 60-second poll covers gaps | Automatic |
| An app's key leaked | Someone could read that app's people's notifications for 60 s per token | Rotate the app's key in `apps`; the machine user's secret through the platform |
| A bad template | Refused at `PUT /v1/types`; an old one still failing falls back to plain text | Validation, alert |

## Security and data

- Machine user per app; notify refuses an event whose `app` doesn't match
  the caller.
- People reach notify only through their app's domain and ForwardAuth.
  notify-api has no public route of its own except `/v1/unsubscribe`.
- `params` are checked against the registered schema; no free text.
- Contacts without accounts are stored hashed where possible, and only as
  long as needed to deliver.
- No personal data in logs or traces (the platform's collector already
  hides tokens and query strings).
- Deleting an account in an app calls `DELETE /v1/recipients/<sub>`.

## Costs

| Item | Cost |
|---|---|
| notify itself | Server time only: about 512 MB RAM for one api and one worker at S0 |
| FCM (Android push) | Free |
| Expo push | Free |
| Apple developer account (iPhone push), per publishing organization | About $99 a year |
| SES email | About $0.10 per 1,000 |
| Another SMTP provider until then | By its plan |

## Repositories and what each one gets

| Repository | Gets |
|---|---|
| `QuarantineAl/notify` (public, created 2026-12-26) | The service (notify-api, notify-worker), its image, and two packages: `@quarantineal/notify-client` (outbox table, relay, typed publisher for apps' backends) and `@quarantineal/notify-react` (headless hooks for web and Expo: list, count, stream, read, devices). The contract and its clients change together, so they live together. |
| `QuarantineAl/platform` (core) | `notify` in `catalog.yaml` with `apps/third-party/notify/compose.yaml` (the core's place for shared apps); C8 SSE through Traefik; C9 machine-user delivery; the ForwardAuth label snippet for `/api/notify`; docs. Plan: `docs/superpowers/plans/2026-12-26-notify-platform.md`. |
| `QuarantineAl/platform-quarantine` | notify on dev; Wishora on Postgres on dev; the machine user and secrets. |
| `QualitechAl/platform` | notify on prod; Wishora on Postgres on prod; the cutover. |
| `QualitechAl/wishora` | Postgres migration, outbox, `/api/auth/notify-token`, the bell and the phone app on notify. |
| `QuarantineAl/toolkit` | Nothing at first. A shared bell component later, if two apps want the same look. |
| Other apps (termini, beaumora, ...) | The same steps as Wishora, after Wishora runs on it in prod. |

## Order (all repositories)

The list to work from, with what is done, is QuarantineAl/notify
`docs/ROADMAP.md`; it uses the step names below. This is the reasoning.

**Stage 1, Wishora on Postgres.**

1. Wishora prepares on SQLite (W-A1 to W-A4: async services, neutral SQL,
   constraints). Meanwhile the core ships C4, C6 and C5 (C-1 to C-3).
2. Wishora's Postgres code (W-A5, W-A6). The image still runs on SQLite
   unless its database settings are set, so it can deploy at any time.
3. Dev: `needs_db` creates the database (D-1), but Wishora gets the
   settings only in the step that moves its data (D-2). Otherwise dev
   would start on an empty database and collect writes the move then
   loses.
4. Prod: the core release with C4 and C5 and a restore drill (Q-1); a
   timed rehearsal of the move on the prod server itself, so prod's
   personal data never leaves it; the cutover in a window (Q-2). The
   database settings go into the prod compose inside the window.
5. pg-boss and `wishora-worker` (W-A10).

**Stage 2, notify with the bell.** Can start alongside stage 1.

1. notify on its own: skeleton, packages, its own CI (N-1, N-2).
   Meanwhile the core ships C9 and C8 (C-4).
2. The core catalog entry and the `/api/notify` snippet (C-5).
3. notify on dev and Wishora's machine user (D-3). Needs Wishora's worker
   on dev (W-A10).
4. Wishora on dev: outbox and dual write, the token endpoint, backfill,
   the website's bell, the phone app's bell (W-B1 to W-B5). Needs dev on
   Postgres (D-2), not prod. Then the load test (N-3).

**Stage 3, push, email, prod.** Firebase and the Apple account (O-1,
after stage 1), push (N-4, W-B6), email (N-5, W-B7), notify on prod with
each Wishora step switched on after a week on dev (Q-3, needs Q-2), the old
table gone (W-B8), then termini (T-1).

## Decided (owner, 2026-12-26)

1. `QuarantineAl/notify` is created: public, Apache-2.0, like this core.
   Its image and its two packages are public, so another organization's
   builds and servers need no token to use them.
2. Email: as in *Email in detail* above (SMTP; SES later by settings).
3. The Firebase project and the Apple account (QualitechAl's, for
   Wishora) come after Wishora's move to Postgres.
4. Every other recommendation here is accepted. Retention (90 and 180
   days) and digest windows start as written and are tuned with real use.

Where each step stands: QuarantineAl/notify `docs/ROADMAP.md`.
