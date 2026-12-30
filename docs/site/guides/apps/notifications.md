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

One notify can serve several **customers**. A customer is an organization whose
apps send with notify; your own organization is one too. Each has its own apps,
and its own mail server and Expo account to send with. This page is about notify
0.6.0 and newer. A customer's own people can use the admin page from 0.7.0. The
[dashboard, Activity](#the-dashboard-and-activity) and the
[check for Uptime Kuma](#get-told-when-notify-has-a-problem) need 0.8.0. If
you run 0.5.0, read [Move from 0.5.0](#move-from-050) before you upgrade.

## Turn it on

```bash title="dev server"
quarantine app add notify
quarantine start
```

This creates the `notify` database, an OIDC client for notify and three roles:
`notify:publish` for the machine users of your apps, `notify:admin` for the
people who run notify, and `notify:member` for
[a customer's people](#give-a-customers-people-access). Commit `manifest.yaml`
and `secrets.sops.yaml` as usual.
Nothing reaches anyone yet: notify knows no app, and no host routes people to
it. The next sections do both. In short: open the admin page, add a customer,
add its app with the app's machine user, and add the accounts it sends with.

Who reaches what:

| Who | Path | How |
|---|---|---|
| Your app's backend | `http://quarantine-notify-api:3000/v1/...` | the internal network, with its machine user's token |
| Your app's people | `https://<app's host>/api/notify/v1/me/...` | the app's own host; the app says who is asking (below) |
| Anyone | `https://notify.<domain>/v1/unsubscribe` | the unsubscribe links in emails |
| People with `notify:admin` | `https://notify.<domain>` | the admin page, after signing in |
| A customer's people, with `notify:member` | `https://notify.<domain>` | the same page, only their own organization |
| Uptime Kuma | `http://quarantine-notify-admin:3000/health/channels` | the internal network, without a login; [answers only whether notify works](#get-told-when-notify-has-a-problem) |

## Open the admin page

The page at `https://notify.<domain>` opens on the
[dashboard](#the-dashboard-and-activity), with what is broken on top. Under
*Customers* you add customers, their apps and accounts, and test them.
*History* says who changed what. To give someone the whole page:

**1. Verify their email address.** The login fails with an address that isn't
[verified](../users/verify-email.md).

**2. Ask for a second factor.** A password alone should not open this page.
Each person adds a second factor, such as an authenticator app or a passkey,
to their own account at `https://auth.<domain>/ui/console`. From then on
Zitadel asks for it when they sign in. To see whether someone has one, open
them under Users in the same Console.

**3. Give the role.** Whoever has it sees every customer and may change
everything on the page, so give it to few people:

```bash title="dev server"
quarantine user grant ana@example.com notify notify:admin
```

Never give a person `notify:publish`: that one is for machine users. Someone with only `notify:publish` could sign in, but the page
would refuse them.

**4. Take the role away** when someone no longer needs it:

```bash title="dev server"
quarantine user revoke ana@example.com notify notify:admin
```

This counts at their next login, 12 hours later at most. To lock them out at
once, also [end all sessions](#end-all-sessions).

## The dashboard and Activity

**Dashboard** is the first page. What is broken is on top, with the button that
repairs it where there is one. Below, pick 7, 30 or 90 days, and narrow it down
by customer, app, channel or type. You see how much was sent and failed, how
much was read in the bell, what waits now, a chart for pushes and one for
emails, and a table: click a row to see only that one. The filters are in the
address, so you can bookmark a view. The numbers are counted every hour. A
daily email holds several types, so it isn't counted when you pick a type. A
customer's people see the same page, only about their own organization.

**Activity** is for single cases. It lists the events that failed for good, so
their people are missing that news. *Retry* sends one again, and *Discard*
deletes it, which can't be undone. A retried event that is more than an hour old
still comes to the bell and, if its type goes in the daily email and it stays
unread, to that email. Only phones stay quiet. One that was only a push can then
only be discarded. *Retry all* and *Discard all* work in steps: if you leave the
page or change the filters meanwhile, they stop after the step under way. *Find a
person* shows what notify did for one person of an app: choose the app, then
enter their id or email address. It covers 30 days and never shows the text of
a message. The history records that someone was looked up, but not who it was.
Someone who *Can only look* can't retry, discard or find a person.

## Add a customer

On the admin page, press *Add a customer* and enter the organization's name. You
can rename a customer later, and *Pause sending* stops its pushes and emails.

## Give a customer's people access

A customer can look after its own part of the page. Its people see only their
own organization. This needs notify 0.7.0.

On the page, each person either *Can change settings* or *Can only look*. Who
can change settings adds, tests and changes the accounts, chooses which account
each app sends with, and can change or remove the organization's people. Only
you can add people.

**If your server already ran notify**, take the platform release and deploy.
The deploy runs `quarantine start`, which creates the role `notify:member`, so
you don't need `quarantine app add-role`. If `manifest.yaml` sets a `version`
for `notify`, remove that line, or set it to `0.7.0` or newer. To check the
role:

```bash title="dev server"
quarantine app list-roles notify
```

**1. Create the person**, unless they can already sign in here:

```bash title="dev server"
quarantine user add eva@example.com --given-name Eva --family-name Example --invite
```

If a user with that address exists, this changes nothing. The person may belong
to another Zitadel organization: they need nothing extra (tried on Zitadel
v4.23.2).

**2. Verify their email address and ask for a second factor**, as in steps 1
and 2 of [Open the admin page](#open-the-admin-page). Someone who redeems the
invite has verified their address.

**3. Give the role:**

```bash title="dev server"
quarantine user grant eva@example.com notify notify:member
```

The role alone shows nothing. It only lets them sign in.

**4. Look up their Zitadel user id:**

```bash title="dev server"
quarantine user show eva@example.com --json | yq -p json '.user.userId'
```

If the command says that more than one user has the address, see
[quarantine user](../../cli/user.md).

**5. Add them on the page.** Open the customer and press *Add* next to
*People*. Enter the id as *Their Zitadel user id*, choose *Can change settings*
or *Can only look*, and press *Add*.

### Take access away

First remove the person from the customer on the page: under *People*, press
*Edit* next to them, then *Remove*. That works at their next click. Then take the role away, unless they are also on another customer's list:

```bash title="dev server"
quarantine user revoke eva@example.com notify notify:member
```

## Remove a customer

Removing a customer deletes its apps, accounts, people and data. **This can't be
undone.** Its list of people goes too, so note who they are first.

**1. Note its people.** On the admin page, open the customer and write down the
email address of each of its people under *People*. Someone who never visited
shows *Not signed in yet* and an id, which is their Zitadel user id. `quarantine user list --json` shows the address
that belongs to it.

**2. Remove the customer** on that page: press *Remove this customer*, enter its
name and press *Remove for good*. The removal runs in the background: its apps are refused from the start,
and the list of customers says *Being removed* until it is done.

**3. Take the role away** from each of its people who isn't on another
customer's list:

```bash title="dev server"
quarantine user revoke <email> notify notify:member
```

A role left behind still lets that person sign in, but the page shows them
nothing except their own id.

What stays afterwards:

- one line in the history;
- the names of its apps. No new app can ever use one;
- [backups](../backups.md) made before, until they expire.

## Let an app publish

Each app publishes with a machine user of its own, so one app can never
publish as another.

**1. Create the machine user** and hand its credentials to the app:

```bash title="dev server"
quarantine machine onboard shop-notify --grant notify notify:publish --deliver-to shop
quarantine machine list --json
```

Commit both files `onboard` changed (see
[machine onboard](../../cli/machine.md#deliver-the-credentials-to-an-app)).
The list shows the machine user's `userId`. You need it in the next step.

**2. Add the app** on the admin page: open the customer and press *Add an app*.

- *App*: the app's name, here `shop`. The app itself must use the same name.
  Check it well: **an app can't be renamed or removed later**.
- *Machine user*: the `userId` from the list. This one can be changed later. If
  you entered another app's, correct it and restart the backends of both apps:
  what one of them registered under the wrong name stays there until then.

Do this before the app starts with notify for the first time. Until then notify
answers its machine user with `401`. The client below takes that as "try again
later", so its events wait in the app.

If the app is running already, restart its backend after you added it. It then
registers its types and keys, and its waiting events go out.

**3. Give the app the rest of what it needs**, in its compose file. Load the
credentials with the preview-safe `env_file` from
[Keep secrets out of PR previews](../secrets.md#keep-secrets-out-of-pr-previews),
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

Deploy the app. The customer's page says *Not connected yet* under the app's
name until the app has registered its types, which it does when it starts.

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
That needs an Expo account, with an access token. Each customer has its own.
Without one the inbox works as before and no push is sent.

**1. Create the token** on [expo.dev](https://expo.dev), in the account that
owns the app, under Account settings, Access tokens. Use a robot user, not
your own token: yours can do everything you can. Give the robot the lowest
role that still sends. Expo's documentation does not say which one that is,
so start low and raise it if the worker's log says that pushes failed.

**2. Add the account.** On [the admin page](#open-the-admin-page), open the
customer, press *Add an account* and choose *Expo*. Enter the token, save it and
press *Check it*. notify keeps the token encrypted and never shows it again.

**3. Choose it for the app.** Under *Apps*, press *Edit* next to the app and
choose the account for *Push*. It counts from the next push on, without a
restart. *Off* means that the app sends no pushes. notify never uses another
customer's account instead.

If the app was running before you added it, events may have waited in it. They go
out within about ten minutes after its backend started. If phones shouldn't ring
for old news, choose the account only after that.

The page says whether the account works, and if not, why.

The app then registers each phone with
`PUT /api/notify/v1/me/devices/<installation id>`, and turns push on for the
types that should send one (`channels.push` and a `push` text).

## Send a daily email

notify can email people what they have not read: one email a day at most,
with what has been unread for four hours, and nothing when they have read it
all. Each email has an unsubscribe link that works without signing in. It
needs a mail account that speaks SMTP. Each customer has its own. Without one the
inbox works as before and no email is sent.

**1. Add the mail account.** On [the admin page](#open-the-admin-page), open the
customer, press *Add an account* and choose *Mail server*. Enter the server, the
port (587, 465 or 2525), the user, the password and the address emails come
from. Save it, then press *Send me a test*: it sends an email to the address in
your own login. Then choose the account for *Email* in the app, as for pushes
above.

The connection is always encrypted: from the start on port 465, and with
STARTTLS on the others. notify keeps the password encrypted and never shows it
again. To change the server, port or user, enter the password again.

**2. Let the app ask for it.** The app registers its name, address and the
email's words with its types, sets `channels.email` to `digest` on the types
that belong in it, and puts the claim `email` in the token above. notify
remembers a person's address when they read their notifications, so nobody
is emailed before their next visit.

People change the same choice in the app with `GET` and `PUT` on
`/api/notify/v1/me/preferences`.

## Get told when notify has a problem

notify can tell Uptime Kuma whether it does its work, and Uptime Kuma tells you.
This needs notify 0.8.0.

The address is `http://quarantine-notify-admin:3000/health/channels`. It works
only on the server itself, so add the check in the Uptime Kuma of the same
server as notify, once on each server. If that server has none, run
`quarantine app add uptime-kuma` and `quarantine start`, then do the first
steps at the top of its
[compose file](https://github.com/QuarantineAl/platform/blob/main/apps/third-party/uptime-kuma/compose.yaml).
It needs no login, and says only `ok` or `failing`.

**1.** Open `https://status.<domain>` and press *Add New Monitor*.

**2.** Fill in:

| Field | Enter |
|---|---|
| Monitor Type | `HTTP(s)` |
| Friendly Name | `notify` |
| URL | `http://quarantine-notify-admin:3000/health/channels` |
| Heartbeat Interval | `60` seconds |
| Retries | `2`, so it takes three tries in a row to turn red |

**3.** Under *Notifications*, switch on the Telegram notification that your
other checks use. If there is none yet, press *Set Up Notification* and choose
Telegram.

**4.** Press *Save*. After a minute it is green.

**Green** means that notify does its work. **Red** means that something of
notify itself needs you, or that the page's container doesn't answer at all.
You get a message when it turns red, and another when it is green again.

It stays green for what is only one customer's trouble, such as a wrong mail
password or a mail server that refuses: one of those would keep the check red
and hide the next real fault. It also stays green when Expo is down for
everybody, so Telegram doesn't tell you about that. Both are on the
[dashboard](#the-dashboard-and-activity), which shows the failing accounts to
you and to the customer. Many pushes or emails at once don't turn it red either.
Of a paused customer only its events count, and a customer that is being removed
doesn't count.

### When it turns red

Open the [dashboard](#the-dashboard-and-activity) first: it shows what is broken
in words, often with the button that repairs it. It doesn't show everything the
check looks at, so then read the check's log:

```bash title="dev server"
docker logs quarantine-notify-admin 2>&1 | grep ChannelsHealth | tail -20
```

A line is written when a problem starts, with the time in UTC, and one that says
`Over:` when it ends. Since the container last started, a problem without an
`Over:` line after it is still there. What was written before that start doesn't
tell: a problem that ended during a restart never gets its line. The lines are
written when the check is asked, and a new container, for example after a deploy,
starts an empty log.

For most of them you need the worker's log too. Read it from the time that stands
after `since` in the check's line, or a little earlier. For
`Pushes are not sent, since 2026-12-30T14:05:00.000Z`:

```bash title="dev server"
docker logs --since 2026-12-30T14:00:00Z quarantine-notify-worker
```

If the line has no time, leave out `--since` and its value.

| What the log says | What it means | What to do |
|---|---|---|
| `No worker is there` | notify-worker hasn't been heard of for 5 minutes, or never. Nothing is sent | Read the worker's log, then `docker restart quarantine-notify-worker`. If there is no such container, run `quarantine start` |
| `Events are not put in the bell` | An event has waited more than 10 minutes. A large backlog can cause this too | Read the worker's log before you restart anything. If lines like `Event <id>: 3 recipients` keep coming, it is working through them: wait. If not, and there is no reason in it, restart the worker |
| `Events failed for good` | An event could not be put in the bell after all tries | Read the worker's log, repair the cause, then press *Retry* or *Discard* in *Activity* (for one that failed under 0.7.0, [read this first](#update-from-070)). Left alone, it is deleted after 7 days, or 14 if it failed under 0.7.0 |
| `Pushes are not sent` | A push is more than 30 minutes late, and the customer's Expo account hasn't worked or failed once in 30 minutes | Read the worker's log. If there is no reason in it, restart the worker |
| `Daily emails are not sent` | The same for a daily email and the mail account | The same |
| `Pushes were given up` | notify dropped a push, and not because of the customer's account | Read the worker's log. It can't be sent again. Green one hour after the last one |
| `Daily emails were given up` | The same for a daily email | The same |
| `The secret of an account can not be opened` | A saved password or token that an app uses can't be read | Open the account that is *Unreadable* and enter it again. If all of them are, the worker has the wrong key: see [Change the key](#change-the-key) |
| `The numbers of the dashboard are not counted` | The last count is more than 3 hours old | Look for `Counting the days` in the worker's log. A worker that was away counts at once when it starts, so after a restart this clears by itself |
| `The database does not answer` | Postgres is down, too slow (more than 5 seconds) or refuses the connection | `docker logs quarantine-postgres` and `quarantine status`. The line ends with the reason |
| `The check could not be made` | The check itself failed | The line ends with the reason. It can follow an update that went wrong: see the log of notify-admin around it |

If there is no such line and the check is red, the page's container may not run:
`docker logs quarantine-notify-admin`.

A push or email that notify lost track of counts as not sent. The nightly
clean-up (03:17 UTC) ends those older than a day, and the check then stays red
for one more hour.

## Change the key

The passwords and tokens saved on the admin page are encrypted with one key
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

**2. Start with both keys, and check.** Do this right after step 1, and let
nothing deploy to this server in between. The commands first stop the worker and
the page: one that still runs with only the old key couldn't read what the other
encrypts with the new one, and pushes would be lost without a word. Then both start
with both keys. When the worker starts, it encrypts every saved secret again with
the new key. It then starts once more, for a clean log to judge by.

<!-- notify-key-2 -->
```bash title="dev server"
(
  set -e
  cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
  export SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt
  docker stop quarantine-notify-admin quarantine-notify-worker
  for name in admin worker; do
    [ "$(docker inspect -f '{{.State.Running}}' "quarantine-notify-$name")" = false ] ||
      { echo "notify-$name still runs. Stop it, then run this step again"; exit 1; }
  done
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
  docker restart quarantine-notify-worker
  # Only what it logs from this start on.
  since="$(docker inspect -f '{{.State.StartedAt}}' quarantine-notify-worker)"
  sleep 15
  log="$(docker logs --since "$since" quarantine-notify-worker 2>&1 |
    grep -E 'Listening on|Encrypted|can not be read|could not be' || true)"
  echo "$log"
  case "$log" in
    *"can not be read"* | *"could not be"*) echo "Keep the old key" ;;
    *"Listening on"*) echo "It is safe to remove the old key" ;;
    *) echo "No answer from the worker yet. See: docker logs quarantine-notify-worker" ;;
  esac
)
```

**Go on only when the last line is `It is safe to remove the old key`.** With
anything else, keep both keys, solve what it says and run this step again. If
it says that a container does not have both keys, run step 1 again first. If it
says `No such container`, run `quarantine start` once and then this step again.
Until the step gets past `quarantine start`, no push or email goes out.

What the worker's lines mean:

| Line | Meaning |
|---|---|
| `Listening on :3000 as worker` | It is up, and has looked at every account. With no other line, every secret has the new key |
| `Encrypted 2 secret(s) of accounts again, with the current key` | It just did that, for two accounts. Mostly the first of the two starts does it, and then this line isn't shown here |
| `Account <id> can not be read, so its secret keeps its old key. ...` | Neither key opens this account. On the admin page it is *Unreadable* |
| `... could not be encrypted with the new key: ...` | Something else went wrong, for example with the database. The line ends with the reason |

For an account that is *Unreadable*, open it on the admin page, enter the
password or token again and save. Then run this step again.

The old key may go only when the worker's last start logged neither of the last
two lines, and no account is *Unreadable*. The page alone doesn't tell: an account
that wasn't encrypted again still works, as long as the old key is there.

**3. Remove the old key:**

<!-- notify-key-3 -->
```bash title="dev server"
cd /opt/quarantine/org      # fork layout: /opt/quarantine/repo
rm -f environments/dev/apps/notify-previous-key.sops.env
quarantine start
```

Then [commit `secrets.sops.yaml`](../secrets.md#committing-generated-secrets).

If the old key went too early, the page shows the account as *Unreadable*, and
nothing is sent with it. Enter its password or token again on the page.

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

## Update from 0.7.0

Take the platform release and deploy. The update itself needs nothing by hand. If
`manifest.yaml` sets a `version` for `notify`, remove that line or set it to
`0.8.0`.

- The database gets three new, empty columns at start. 0.7.0 still runs on it,
  so you can go back. Pause the check in Uptime Kuma first, since 0.7.0 doesn't
  have its address. While 0.7.0 runs again, a deleted account or withdrawn news
  doesn't reach events that have failed. So after returning to 0.8.0, press
  *Discard* on those that were already there, not *Retry*.
- Events that had already failed under 0.7.0 are kept for 14 days, as before.
  Newer ones are kept for 7. The old ones are in *Activity* too, and the check is
  red while one is left. Press *Discard* on them: under 0.7.0, an account that
  was deleted or news that an app withdrew didn't reach them, and *Retry* sends
  them as they are. Use *Retry* only if you know that neither happened.
- Until the first count, at 7 minutes past the hour, the dashboard may say that
  nothing was counted yet.

Then [add the check in Uptime Kuma](#get-told-when-notify-has-a-problem).

## Move from 0.5.0

Only for a server that already ran notify 0.5.0. Do it once on each such server,
right before that server's own deploy.

**notify starts empty, and everything it had is lost.** The new version can't
take the old database over: it wouldn't know which customer an app belongs to.
Gone for good are:

- every notification so far, also what was waiting to be sent: people's bells
  are empty;
- what people chose in notify, such as "no emails". They get emails again until
  they choose it again;
- the mail account and the Expo token. Have both at hand, you enter them again;
- the numbers per day and the history on the admin page;
- the registered phones and people's email addresses. These come back by
  themselves when people open the app.

The apps' own databases are not touched, and the apps keep running. Only the bell
doesn't load while you work on it. Events that an app sends with
`@quarantineal/notify-client` wait in the app and go out afterwards. An app that
calls notify directly must send them again itself.

Don't do this while the nightly backup runs. It starts between 02:30 and 02:45.

**1. Prepare the pull request** that takes the new platform release, and don't
merge it yet. In the same pull request:

- if `manifest.yaml` sets a `version` for `notify`, remove that line, so that
  you get the release's version;
- remove `NOTIFY_PUBLISHERS` from `environments/<env>/settings.env`;
- delete `environments/<env>/apps/notify.sops.env`. Nothing reads it any more.
  Keep `notify-previous-key.sops.env` if it is there: then a
  [change of the key](#change-the-key) isn't finished.

**2. Stop notify and empty its database, right before this server's deploy:**

- if a merge deploys this server, as it usually does for dev: right before you
  merge;
- if you start its deploy by hand, as for prod: right before you start it. The
  merge is long done then, and that is fine.

From here until that deploy is done, let nothing else deploy to this server, and
don't run `quarantine start`. Both would start 0.5.0 again, on an empty database.
It refuses every event then, and what an app sends to it is lost.

This deletes the database called `notify` and no other, with everything in it
(the schemas `public`, `pgboss` and `drizzle`). It can't be undone:

<!-- notify-empty -->
```bash title="dev server"
(
  set -e
  docker stop quarantine-notify-api quarantine-notify-worker quarantine-notify-admin
  docker exec quarantine-postgres psql -U postgres -v ON_ERROR_STOP=1 \
    -c 'DROP DATABASE IF EXISTS notify WITH (FORCE)'
)
```

It ends with `DROP DATABASE`. `FORCE` closes connections that are still open,
such as the one that measures the database. Before 0.5.0 there was no
`quarantine-notify-admin`: if you come from there, leave that name out.

**3. Deploy this server**, by merging or by hand. The deploy makes the database
again. It belongs to notify's own user, as before, and notify makes its
tables in it. Check that all three are up:

```bash title="dev server"
for name in api worker admin; do
  docker logs "quarantine-notify-$name" 2>&1 | grep 'Listening on' | tail -1
done
```

**4. Add the customer and the app** on the page: [add the customer](#add-a-customer),
then [add the app](#let-an-app-publish) with the same name and machine user as
before.

**5. Restart the app's backend:**

```bash title="dev server"
docker restart quarantine-shop-backend
```

It registers its types and keys, and *Not connected yet* goes away on the page.
The events that waited go out by themselves, within about ten minutes.

**6. Add the accounts** for [push](#send-pushes-to-phones) and
[email](#send-a-daily-email), test them, and choose them for the app. If phones
shouldn't ring for old news, choose the push account about ten minutes after step
5: the events that waited are through by then.

notify's README has more about it:
[Coming from 0.5.0](https://github.com/QuarantineAl/notify#coming-from-050). It
empties the database in another way. Here, use step 2.

**If the new version was deployed first,** nothing is lost yet: it doesn't start
on a database that 0.5.0 has used, and leaves it as it was. The containers' logs
say why. Do step 2, run `quarantine start`, and go on with the check in step 3.

**If the deploy failed after step 2,** look at what runs:

- *notify is still stopped.* The deploy ended before it started anything. Solve
  what it says and deploy again. Don't run `quarantine start` instead: it would
  start 0.5.0.
- *0.5.0 runs again*, because the failed deploy went back to it. Do step 2 again at
  once, solve what the deploy says, and deploy again. What an app sent to 0.5.0 in
  between is lost.

Going back to 0.5.0 to stay also needs an empty database, the variables you
removed, and a restart of the app's backend.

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
`{"unread": 0}`.

If an app's events don't arrive, look for a machine user that notify doesn't
know. The line has the id to enter on the admin page:

```bash title="dev server"
docker logs quarantine-notify-api 2>&1 | grep 'no app here is its' | tail -1
```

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
an app and for its preview, who gets which key and route in notify's own compose
file, and that Uptime Kuma can reach the check. It runs the commands of "Change
the key" and step 2 of "Move from 0.5.0" with stand-ins.
