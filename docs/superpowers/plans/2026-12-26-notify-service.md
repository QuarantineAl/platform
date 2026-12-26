# Notify service (QuarantineAl/notify) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

This plan lives here until `QuarantineAl/notify` exists; it moves there as
the repository's first commit.

**Goal:** the notify service and its two client packages, steps N1, N6 and
N7 of the spec.

**Spec:** `docs/superpowers/specs/2026-12-26-notify-design.md`.

**Tech stack:** Node (the version Wishora pins), NestJS, Drizzle with
`pg`, pg-boss, `jose` for tokens, Vitest or Jest (as Wishora), PGlite for
unit tests, Postgres in CI. The same engineering standards as Wishora
(`.ai/`).

## Repository layout

```
notify/
  service/                NestJS app, one image, ROLE=api | worker
    src/events/           POST /v1/events: validate, dedupe, fan out
    src/types/            PUT /v1/types: schemas and templates
    src/inbox/            /v1/me/*: list, count, read, preferences
    src/stream/           /v1/me/stream: SSE, LISTEN, Last-Event-ID
    src/devices/          phone tokens
    src/channels/         email, push adapters (one interface per channel)
    src/digests/          delayed jobs
    src/auth/             machine users (Zitadel introspection),
                          app tokens (JWKS per app)
    src/retention/        nightly pruning
  packages/client/        @quarantineal/notify-client: outbox table for
                          Drizzle, relay job for pg-boss, typed publish()
  packages/react/         @quarantineal/notify-react: headless hooks for
                          web and Expo (useNotifications, useUnreadCount,
                          useNotifyStream, registerDevice)
  docs/
```

Why one image with `ROLE`: the api and the worker share all code and
migrations; two roles of one image deploy together and never skew.

Why the packages sit next to the service: the contract and its clients
change in the same pull request, with one version.

## Tasks

### N1: service skeleton (no channels but in-app)

- [ ] Schema and first migration (spec, *Data*); migrations at boot under
      `pg_advisory_lock` on a direct connection.
- [ ] `POST /v1/events`: machine-user check, app match, params schema
      check, `ON CONFLICT (app, idempotency_key) DO NOTHING`,
      `collapseKey` upsert, one fan-out job per event, batched inserts.
- [ ] `PUT /v1/types`: validate templates (every language renders with
      sample params) before saving.
- [ ] `/v1/me/*` behind the app token (`X-Notify-Token`, 60 s, checked
      against the app's public key in `apps`).
- [ ] SSE: one `LISTEN notify` connection per copy, signals only, ids as
      cursors, heartbeat 25 s, `Last-Event-ID` replay from `notifications`.
- [ ] `packages/client`: outbox table, relay job (`SKIP LOCKED`, batch 100,
      backoff with jitter, timeout 5 s), `publish()` typed from the app's
      own type list.
- [ ] `packages/react`: list, count, stream (EventSource on web;
      `expo/fetch` on phones, else refetch on focus), mark read.
- [ ] Tests: unit on PGlite; races on real Postgres (the same event twice
      at once, two relays at once); a contract test per endpoint.
- [ ] CI: lint, types, tests, image to `ghcr.io/quarantineal/notify`,
      packages to GitHub Packages, both on a tag.

Done when Wishora's dev can publish and read through the platform snippet.

### N6: phone push

- [ ] `devices` endpoints; one row per installation, token replaced on
      change.
- [ ] Expo push adapter: batches of 100, timeout, retries on 429 and 5xx
      only, ticket ids saved.
- [ ] Receipt job 15 minutes later; `DeviceNotRegistered` deletes the token.
- [ ] Rate limit per project (Expo's 600 per second, from settings).
- [ ] Second adapter (FCM and APNs directly) is *not* built now; the
      interface makes room for it.

### N7: email, digests, preferences

- [ ] Email adapter interface; SES and Resend adapters.
- [ ] Digest job per person and app; immediate mail for types that ask
      for it.
- [ ] Preferences endpoints; signed unsubscribe link and
      `List-Unsubscribe-Post`.

### Load test (end of N5, with Wishora)

k6 against dev: 2,000 open streams, 200 events per second for 10 minutes,
one 5,000-person event. Pass: no 5xx, publish p95 under 100 ms, stream
signal in under 1 s, outbox never older than 30 s. The numbers replace the
estimates in the spec's *Scaling* table.
