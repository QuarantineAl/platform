---
title: Notifications (notify)
description: Run notify, use its admin page, let an app publish notifications with its own machine user, and let its people read them through the app's own host.
sidebar:
  order: 6
---

[notify](https://github.com/QuarantineAl/notify) gives your own apps a
notification inbox per person, with a live unread count. An app publishes
events ("Ana reserved your gift"); notify turns them into notifications for
the people they are for; the app's pages read them back and get a signal the
moment something new arrives ([SSE](live-updates.md)).

It is a catalog app, off until you add it. It runs as three containers from
one image, `notify-api`, `notify-worker` and `notify-admin`, with its own
database on the shared Postgres. A fourth, `oauth2-proxy-notify`, is the login
of [the admin page](#open-the-admin-page). The examples use the app `shop` on
the dev server.

## Turn it on

```bash title="dev server"
quarantine app add notify
quarantine start
```

This creates the `notify` database, an OIDC client for notify and two roles:
`notify:publish` for the machine users of your apps, and `notify:admin` for
the people who may use the admin page. Commit `manifest.yaml` and
`secrets.sops.yaml` as usual.
Nothing reaches anyone yet: no app is allowed to publish, and no host routes
people to notify.

Who reaches what:

| Who | Path | How |
|---|---|---|
| Your app's backend | `http://quarantine-notify-api:3000/v1/...` | the internal network, with its machine user's token |
| Your app's people | `https://<app's host>/api/notify/v1/me/...` | the app's own host; the app says who is asking (below) |
| Anyone | `https://notify.<domain>/v1/unsubscribe` | the unsubscribe links in emails |
| People with `notify:admin` | `https://notify.<domain>` | the admin page, after signing in |

## Open the admin page

The page at `https://notify.<domain>` says whether the bell, push and email
work, and if not, why. Under *Settings* you enter the mail account and the
Expo token, test them, and see who changed what. It needs notify 0.5.0 or
newer.

**1. Verify their email address.** The login fails with an address that isn't
[verified](../users/verify-email.md).

**2. Ask for a second factor.** A password alone should not open this page.
Each person adds a second factor, such as an authenticator app or a passkey,
to their own account at `https://auth.<domain>/ui/console`. From then on
Zitadel asks for it when they sign in. To see whether someone has one, open
them under Users in the same Console.

**3. Give the role.** Whoever has it sees every app on this server and may
change everything on the page, so give it to few people:

```bash title="dev server"
quarantine user grant ana@example.com notify notify:admin
```

Give people only `notify:admin`, never `notify:publish`: that one is for
machine users. Someone with only `notify:publish` could sign in, but the page
would refuse them.

**4. Take the role away** when someone no longer needs it:

```bash title="dev server"
quarantine user revoke ana@example.com notify notify:admin
```

This counts at their next login, 12 hours later at most. To lock them out at
once, also [end all sessions](#end-all-sessions).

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
It needs an Expo access token. Without one the inbox works as before and no
push is sent.

**1. Create the token** on [expo.dev](https://expo.dev), in the account that
owns the app, under Account settings, Access tokens. Use a robot user, not
your own token: yours can do everything you can. Give the robot the lowest
role that still sends. Expo's documentation does not say which one that is,
so start low and raise it if the worker's log says that pushes failed.

**2. Save it** on [the admin page](#open-the-admin-page), under *Settings*,
*Push*, and press *Check it*. It is used from the next push on, without a
restart. notify keeps it encrypted and never shows it again.

You can also keep it in git, encrypted, as a variable. A token saved on the
page wins over the variable, and *Remove* on the page goes back to the
variable. Save it as `NOTIFY_EXPO_ACCESS_TOKEN` in notify's own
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

**3. Check it.** The page's *Overview* says whether push works. For a
variable, the worker also says at start what it uses:

```bash title="dev server"
docker logs quarantine-notify-worker 2>&1 | grep 'Email: ' | tail -1
```

The line should end with `push: on (variables)`. `on (page)` means that a
token saved on the page is used instead.

The app then registers each phone with
`PUT /api/notify/v1/me/devices/<installation id>`, and turns push on for the
types that should send one (`channels.push` and a `push` text).

## Send a daily email

notify can email people what they have not read: one email a day at most,
with what has been unread for four hours, and nothing when they have read it
all. Each email has an unsubscribe link that works without signing in. It
needs a mail account that speaks SMTP. Without one the inbox works as before
and no email is sent.

**1. Save the mail account** on [the admin page](#open-the-admin-page), under
*Settings*, *Email*: the mail server, port (465, 587 or 2525), user, password
and the address emails come from. Then press *Send me a test*: it sends an
email to the address in your own login. The account is used from the next
email on, without a restart. notify keeps the password encrypted and never
shows it again. To change the server, port or user, enter the password again.

You can also keep the account in git, encrypted, as variables. An account
saved on the page wins over the variables, and *Remove* on the page goes back
to them. Save them in notify's own secrets file, the same way as the Expo
token above, one setting per line and without quotes:

```bash title="environments/dev/apps/notify.sops.env (in the editor)"
NOTIFY_SMTP_HOST=smtp.example.com
NOTIFY_SMTP_PORT=587
NOTIFY_SMTP_USER=notifications@example.com
NOTIFY_SMTP_PASSWORD=<the account's password>
NOTIFY_SMTP_FROM=notifications@example.com
```

The connection is always encrypted: from the start on port 465, and with
STARTTLS on any other. Run `quarantine start` and commit the file through a
pull request. The page's *Overview* says whether email works, and the
worker's log line from above then has `Email: on (variables)`.

**2. Let the app ask for it.** The app registers its name, address and the
email's words with its types, sets `channels.email` to `digest` on the types
that belong in it, and puts the claim `email` in the token above. notify
remembers a person's address when they read their notifications, so nobody
is emailed before their next visit.

People change the same choice in the app with `GET` and `PUT` on
`/api/notify/v1/me/preferences`.

## Change the key

The password and the token saved on the admin page are encrypted with a key
that `quarantine start` made, `apps.notify.settings_key` in
`secrets.sops.yaml`. Change it when someone may have seen it. For a short
while notify needs both keys: the old one to open what is saved, the new one
to encrypt it again.

Run the steps as root. A key that is lost can't be brought back, so every step
can stop halfway without harm: solve what it says and run the same step again.

**1. Keep the old key and ask for a new one.** This saves the old key,
encrypted, in a file of its own, and then writes `CHANGEME` in its place, so
that `quarantine start` makes a new one.

<!-- notify-key-1 -->
```bash title="dev server"
(
  set -e
  cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
  export SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt
  secrets=environments/dev/secrets.sops.yaml
  previous=environments/dev/apps/notify-previous-key.sops.env
  key="$(sops -d --extract '["apps"]["notify"]["settings_key"]' "$secrets")"

  if [ -e "$previous" ]; then
    echo "Finishing an earlier change. For another new key, run all steps again afterwards"
  else
    [ "${#key}" -ge 32 ] || { echo "There is no key to change"; exit 1; }
    mkdir -p environments/dev/apps
    tmp="$(mktemp environments/dev/apps/.notify-previous-key.sops.env.XXXXXX)"
    trap 'rm -f "$tmp"' EXIT
    printf 'NOTIFY_SETTINGS_KEY_PREVIOUS=%s\n' "$key" |
      sops --config .sops.yaml -e --input-type dotenv --output-type dotenv \
        --filename-override "$previous" /dev/stdin > "$tmp"
    mv "$tmp" "$previous"
  fi

  saved="$(sops -d --input-type dotenv --output-type dotenv "$previous")"
  if [ "$saved" = "NOTIFY_SETTINGS_KEY_PREVIOUS=$key" ]; then
    sops --config .sops.yaml \
      --set '["apps"]["notify"]["settings_key"] "CHANGEME"' "$secrets"
  fi
  echo "The old key is kept. Go on with step 2"
)
```

**2. Start with both keys, and check.** The worker and the page get both. The
worker then starts once more, in case someone saved something in between.

<!-- notify-key-2 -->
```bash title="dev server"
(
  set -e
  cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
  export SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt
  quarantine start
  key="$(sops -d --extract '["apps"]["notify"]["settings_key"]' environments/dev/secrets.sops.yaml)"
  for name in worker admin; do
    # The key goes in through a pipe, and nothing prints it.
    printf '%s\n' "$key" | docker exec -i "quarantine-notify-$name" sh -c '
      read -r key
      [ "$NOTIFY_SETTINGS_KEY" = "$key" ] &&
      [ -n "$NOTIFY_SETTINGS_KEY_PREVIOUS" ] &&
      [ "$NOTIFY_SETTINGS_KEY_PREVIOUS" != "$key" ]' ||
      { echo "notify-$name does not have both keys"; exit 1; }
  done
  since="$(date +%s)"
  docker restart quarantine-notify-worker
  sleep 15
  log="$(docker logs --since "$since" quarantine-notify-worker 2>&1 | grep -E 'Email: |could not be' || true)"
  echo "$log"
  case "$log" in
    *unreadable* | *"could not be"*) echo "Keep the old key" ;;
    *"Email: "*) echo "It is safe to remove the old key" ;;
    *) echo "No answer from the worker yet. See: docker logs quarantine-notify-worker" ;;
  esac
)
```

**Go on only when the last line is `It is safe to remove the old key`.** With
anything else, keep both keys, solve what it says and run this step again. If
it says that a container does not have both keys, run step 1 again first.

**3. Remove the old key:**

<!-- notify-key-3 -->
```bash title="dev server"
cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
rm -f environments/dev/apps/notify-previous-key.sops.env
quarantine start
```

Then [commit `secrets.sops.yaml`](../secrets.md#committing-generated-secrets).

If the old key went too early, the page says that the saved secret can't be
opened, and that channel stops. Enter the password or token again on the page.

## End all sessions

This signs everyone out of the admin page at once, for example after you took
the role away from someone. It signs nobody out of other pages.

Someone who is still signed in to Zitadel and has the role gets back in
without a password. So for a lost or stolen device, take the role away first.
Giving it back while that Zitadel session still lives lets the device in again.

```bash title="dev server"
cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt sops --config .sops.yaml \
  --set '["apps"]["notify"]["cookie_secret"] "CHANGEME"' environments/dev/secrets.sops.yaml
quarantine start
```

`quarantine start` makes a new secret and starts the login proxy again. Commit
`secrets.sops.yaml` as above.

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
an app and for its preview, and who gets which key and route in notify's own
compose file.
