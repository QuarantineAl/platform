---
title: Notifications (notify)
description: Run notify, let an app publish notifications with its own machine user, and let its people read them through the app's own host.
sidebar:
  order: 6
---

[notify](https://github.com/QuarantineAl/notify) gives your own apps a
notification inbox per person, with a live unread count. An app publishes
events ("Ana reserved your gift"); notify turns them into notifications for
the people they are for; the app's pages read them back and get a signal the
moment something new arrives ([SSE](live-updates.md)).

It is a catalog app, off until you add it. It runs as two containers from one
image, `notify-api` and `notify-worker`, with its own database on the shared
Postgres. The examples use the app `shop` on the dev server.

## Turn it on

```bash title="dev server"
quarantine app add notify
quarantine start
```

This creates the `notify` database, an OIDC client for notify (it uses it
only to check publishers' tokens; nobody signs in to notify) and the role
`notify:publish`. Commit `manifest.yaml` and `secrets.sops.yaml` as usual.
Nothing reaches anyone yet: no app is allowed to publish, and no host routes
people to notify.

Who reaches what:

| Who | Path | How |
|---|---|---|
| Your app's backend | `http://quarantine-notify-api:3000/v1/...` | the internal network, with its machine user's token |
| Your app's people | `https://<app's host>/api/notify/v1/me/...` | the app's own host; the app says who is asking (below) |
| Anyone | `https://notify.<domain>/v1/unsubscribe` | the unsubscribe links in emails |

## Let an app publish

Each app publishes with a machine user of its own, so one app can never
publish as another. Create it and hand its credentials to the app:

```bash title="dev server"
quarantine machine onboard shop-notify --grant notify notify:publish --deliver-to shop
quarantine machine list --json
```

Commit both files `onboard` changed (see
[machine onboard](../../cli/machine.md#deliver-the-credentials-to-an-app)).
Then tell notify which app the machine user is: take its `userId` from the
list, and add it to the environment's `settings.env` (more apps are
comma-separated):

```bash title="environments/dev/settings.env"
NOTIFY_PUBLISHERS=shop=312909075212468632
```

Run `quarantine start` again. In the app's compose file, give the app the
rest of what it needs. Load the credentials with the preview-safe `env_file`
from [Keep secrets out of PR previews](../secrets.md#keep-secrets-out-of-pr-previews),
so a pull request's code never holds them:

```yaml title="apps/first-party/shop/compose.yaml (the backend)"
    env_file:
      - path: ../../../environments/${QUARANTINE_ENV}/apps/shop${QUARANTINE_PREVIEW:+-preview}.env
        required: false
    environment:
      NOTIFY_URL: http://quarantine-notify-api:3000
      # notify's Zitadel project: the token must name it as its audience.
      NOTIFY_PROJECT_ID: ${ZITADEL_PROJECT_ID_NOTIFY}
      OIDC_ISSUER: https://auth.${DOMAIN}
      # MACHINE_CLIENT_ID_SHOP_NOTIFY and MACHINE_CLIENT_SECRET_SHOP_NOTIFY
      # come from the env_file above; the app reads them by those names.
```

The app uses [`@quarantineal/notify-client`](https://github.com/QuarantineAl/notify/tree/main/packages/client):
it registers the app's notification types and its public keys on every
deploy, and publishes through an outbox in the app's own database, so an
event is never lost when notify is down. The backend must be on the `edge`
network, where `quarantine-notify-api` is.

## Let people read

A person's page asks its own host, `/api/notify/v1/me/...`. Traefik first
asks the app who is asking, then passes the request to notify with the app's
answer and without the person's cookie or bearer token. notify never sees
either, and trusts only a token signed by that app's key.

The app answers that question at an endpoint of its own, here
`/api/auth/notify-token`:

- signed in: `200` with a header `X-Notify-Token`, a JWT signed with a key
  the app registered with notify (`putKeys`) and these claims:
  - `sub`: the person;
  - `app`: the app's name (`shop`);
  - `email`: the person's confirmed address, only if the app wants notify to
    send emails ([below](#send-a-daily-email)); never one nobody confirmed;
  - `tenant`: only if the app has tenants; leave it out otherwise (notify
    refuses an empty string);
  - `iat` and `exp`: at most 60 seconds apart (notify refuses a token
    issued more than 90 seconds ago);
- not signed in: `401`, and Traefik answers the page with that.

Keep the private key in the app's own secrets file,
`environments/<env>/apps/<app>.sops.env`, loaded with the preview-safe
`env_file` above. Never put it in `generated_secrets`, `settings.env` or a
`${}` in the compose file: those reach PR previews too, and a pull request's
code could then sign a token for anyone.

Add these labels to the app's backend, next to its own router. Replace
`<app>` with the app's name and `<port>` with the backend's port, and use the
host the backend's own router matches (on a server of its own, the app's own
domain):

<!-- notify-labels -->
```yaml title="apps/first-party/shop/compose.yaml (the backend's labels)"
# Only /api/notify/v1/me/* goes to notify, after the app says who is
# asking. Traefik replaces X-Notify-Token on every request, then removes
# the cookie and the bearer token: notify never sees either.
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.rule=Host(`${SUBDOMAIN:-<app>}.${DOMAIN}`) && PathPrefix(`/api/notify/v1/me`)
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.entrypoints=websecure
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.tls=true
# Above the app's own /api router.
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.priority=200
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.middlewares=${SUBDOMAIN:-<app>}-notify-auth,${SUBDOMAIN:-<app>}-notify-clean,${SUBDOMAIN:-<app>}-notify-strip
- traefik.http.routers.${SUBDOMAIN:-<app>}-notify.service=notify-api@docker
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-auth.forwardauth.address=http://quarantine-${SUBDOMAIN:-<app>}-backend:<port>/api/auth/notify-token
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-auth.forwardauth.authResponseHeaders=X-Notify-Token
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-clean.headers.customrequestheaders.Cookie=
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-clean.headers.customrequestheaders.Authorization=
- traefik.http.middlewares.${SUBDOMAIN:-<app>}-notify-strip.stripprefix.prefixes=/api/notify
```

The `forwardauth.address` is the backend's container name and port. The
example assumes the app names its backend `quarantine-<app>-backend` and
`quarantine-${SUBDOMAIN}-backend` in a preview; use the names your compose
file gives it.

Keep `compress` and `retry` middlewares off this router: the stream at
`/v1/me/stream` must not be held back or repeated
([Live updates](live-updates.md#labels)).

## Send pushes to phones

notify can also push to the phones of an app's people, through
[Expo's push service](https://docs.expo.dev/push-notifications/overview/).
It needs notify 0.3.0 or newer and an Expo access token. Without the token
the inbox works as before and no push is sent.

**1. Create the token** on [expo.dev](https://expo.dev), in the account that
owns the app, under Account settings, Access tokens. Use a robot user, not
your own token: yours can do everything you can. Give the robot the lowest
role that still sends. Expo's documentation does not say which one that is,
so start low and raise it if the worker's log says that pushes failed.

**2. Save it** as `NOTIFY_EXPO_ACCESS_TOKEN` in notify's own
[secrets file](../secrets.md#secrets-you-supply-for-one-app). Only
`notify-worker` reads it, and PR previews never do. Do not put it in
`settings.env`, which is not encrypted.

```bash title="dev server"
cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
mkdir -p environments/dev/apps
SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt sops --config .sops.yaml \
  --input-type dotenv --output-type dotenv environments/dev/apps/notify.sops.env
quarantine start
```

In the editor that opens, write one line, `NOTIFY_EXPO_ACCESS_TOKEN=` and the
token, without quotes. Commit `notify.sops.env` (it is encrypted) through a
pull request.

**3. Check it.** The worker says at start when it has no token:

```bash title="dev server: prints nothing once pushes are on"
docker logs quarantine-notify-worker 2>&1 | grep 'pushes are off' | tail -1
```

The app then registers each phone with
`PUT /api/notify/v1/me/devices/<installation id>`, and turns push on for the
types that should send one (`channels.push` and a `push` text).

## Send a daily email

notify can email people what they have not read: one email a day at most,
with what has been unread for four hours, and nothing when they have read it
all. Each email has an unsubscribe link that works without signing in. It
needs notify 0.4.0 or newer and a mail account that speaks SMTP. Without one
the inbox works as before and no email is sent.

**1. Save the mail account** in notify's own secrets file, the same way as
the Expo token above, one setting per line and without quotes:

```bash title="environments/dev/apps/notify.sops.env (in the editor)"
NOTIFY_SMTP_HOST=smtp.example.com
NOTIFY_SMTP_PORT=587
NOTIFY_SMTP_USER=notifications@example.com
NOTIFY_SMTP_PASSWORD=<the account's password>
NOTIFY_SMTP_FROM=notifications@example.com
```

The connection is always encrypted: from the start on port 465, and with
STARTTLS on any other. Run `quarantine start` and commit the file through a
pull request. The worker says at start when it has no mail server:

```bash title="dev server: prints nothing once emails are on"
docker logs quarantine-notify-worker 2>&1 | grep 'emails are off' | tail -1
```

**2. Let the app ask for it.** The app registers its name, address and the
email's words with its types, sets `channels.email` to `digest` on the types
that belong in it, and puts the claim `email` in the token above. notify
remembers a person's address when they read their notifications, so nobody
is emailed before their next visit.

People change the same choice in the app with `GET` and `PUT` on
`/api/notify/v1/me/preferences`.

## PR previews

A [PR preview](../pr-sandboxes.md) never reaches notify as the app. Its
labels come from `${SUBDOMAIN}` (`pr-12-shop`), so its router asks the
preview's own backend. That backend loads `shop-preview.env`, which has no
signing key and no machine user, so it answers `401` and publishes nothing.

## Check it

```bash title="dev server: what a person's page gets without signing in"
curl -s -o /dev/null -w '%{http_code}\n' https://shop.dev.example/api/notify/v1/me/count
```

```text title="Expected output"
401
```

Signed in (in the browser's developer tools), the same request answers
`{"unread": 0}`. The notify containers' logs name a machine user that has
`notify:publish` but is missing from `NOTIFY_PUBLISHERS`.

## What was checked

On Traefik v3.8.3 (the version the core pins), with these middlewares in
front of a stand-in app and a stand-in notify, on 2026-12-27:

| Request | notify received |
|---|---|
| Signed in, with a cookie, a bearer token and a forged `X-Notify-Token` | the app's token only; no `Cookie`, no `Authorization`; path `/v1/me/...` |
| The app answers `200` without a token, and the request carries a forged one | no `X-Notify-Token` at all |
| Not signed in | nothing: the page gets the app's `401` |
| `/api/notify/v1/events` | nothing: only `/api/notify/v1/me` is routed |
| A stream of one event a second | each event within 60 ms |

`tests/test_notify.sh` checks the labels above as Compose renders them, for
an app and for its preview.
