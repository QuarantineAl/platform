# Listmonk — one-time manual setup

`quarantine start` handles the mechanical part once `listmonk` is in an
environment's `manifest.yaml`: the database, the Zitadel OIDC client, the
database password and the first admin's password. Everything below lives in
Listmonk's own settings, which it keeps in its database and which override
environment variables, so it is done once in the web UI. The settings are
backed up with the shared Postgres dump.

Do the steps in order, after the first `quarantine start` that brings
Listmonk up healthy. `campaigns.example.com` stands for
`campaigns.${DOMAIN}` below.

## 1. Sign in as the first admin

The user is `admin`. The password was generated on the first start; read it
on the VM the way [Read one value](../../../docs/site/guides/secrets.md#read-one-value)
shows, with the path `["apps"]["listmonk"]["admin_password"]`.

Sign in at `https://campaigns.example.com/admin`. Keep this account as the
way in when Zitadel is down; everyone else signs in through Zitadel (step 3).

## 2. Settings → General

- **Root URL:** `https://campaigns.example.com`, no trailing slash. Every
  unsubscribe, tracking and view-in-browser link in every email is built
  from it, and so is the OIDC redirect. The default, `http://localhost:9000`,
  produces broken links.
- **Default 'from' email:** an address on the domain verified in SES, for
  example `Your App <hello@news.example.com>`.

## 3. Settings → Security → OIDC

Read the client id and secret the same way as step 1, from
`["apps"]["listmonk"]["oidc_client_id"]` and `["oidc_client_secret"]`.

| Field | Value |
| --- | --- |
| Enabled | on |
| Provider URL | `https://auth.example.com` (no trailing slash) |
| Client ID / Client secret | the two values above |
| Auto-create users | on |
| Default user role | the role new people get, for example a campaign manager role made under Users → User roles |

Zitadel registers `https://campaigns.example.com/auth/oidc` as the redirect
and lets in only people holding `listmonk:access`:

```bash
quarantine user grant alice@example.com listmonk listmonk:access
```

Listmonk does not check `email_verified`, and it matches people by email.
Only grant the role to people whose email Zitadel has verified.

## 4. Settings → SMTP: Amazon SES

Delete or disable the default `localhost` server, then add one:

| Field | Value |
| --- | --- |
| Host | `email-smtp.<region>.amazonaws.com`, the region of the SES account |
| Port | `587` |
| Auth protocol | `LOGIN` |
| Username / Password | SES **SMTP credentials** (SES console → SMTP settings → Create SMTP credentials). Not the IAM user's access key. |
| TLS | `STARTTLS` |
| Max connections | at or below the SES account's maximum send rate per second |

Use "Send test email" before the first campaign. Under Settings →
Performance, keep the message rate under the SES maximum send rate.

## 5. Settings → Bounces: SES bounces and complaints

Without this, SES bounces and complaints never reach Listmonk and it keeps
mailing addresses that hurt the SES account's reputation.

1. In Listmonk, turn on **Enable bounce webhooks** and **Enable SES**. Keep
   the default actions (hard bounce and complaint: blocklist). Saving
   reloads the app, and the endpoint `/webhooks/service/ses` exists from
   then on.
2. In AWS, create an SNS topic and add an **HTTPS** subscription to
   `https://campaigns.example.com/webhooks/service/ses`. Listmonk confirms
   the subscription itself and checks SNS signatures on every message.
3. In SES, send **Bounce** and **Complaint** notifications of the sending
   identity (or of its configuration set) to that topic.

## 6. Sending domain, outside the platform

Set these in SES and DNS for the domain in the 'from' address. Gmail and
Yahoo refuse bulk mail without them.

- Easy DKIM on the SES identity.
- A custom MAIL FROM domain, so SPF aligns with the 'from' domain.
- A DMARC record (`p=none` to start, tightened once reports are clean).
- Production access for the SES account (new accounts can only send to
  verified addresses).

Listmonk already adds `List-Unsubscribe` and one-click
`List-Unsubscribe-Post` headers (Settings → Privacy → "Include
List-Unsubscribe header", on by default). Leave it on.

## 7. API access for other systems (optional)

For a system that imports or blocklists subscribers, create an API user
under Users with a role that has only `subscribers:import` and
`subscribers:manage`. Calls send `Authorization: token <api-user>:<token>`.
The token is shown once; keep it in that system's own secrets.
