---
title: quarantine machine
description: Create and manage Zitadel machine users (service accounts) for the client_credentials flow.
sidebar:
  order: 4
---

`quarantine machine` manages Zitadel **machine users**: service accounts with
no person behind them, such as an n8n workflow that calls the `billing`
app's API. A machine user's **username is its OAuth2 `client_id`**; the CLI
generates a client secret, prints it once, and stores it in the environment's
`secrets.sops.yaml` at `.machines["<username>"].client_secret`.

Machine users are not OIDC applications: there are no redirect URIs and no
catalog entry. To get a token, see [Machine users](../guides/users/machine-users.md).

| Command | Mutates | Env lock |
|---|---|---|
| `machine onboard <username> --grant <app> <role> [--deliver-to <caller-app>] [--display-name D]` | creates user + secret + grant; with `--deliver-to`, also writes the caller's `apps/<caller-app>.sops.env` | yes |
| `machine add <username> [--display-name D]` | creates user + secret | yes |
| `machine list [--query S] [--json]` | nothing | no |
| `machine show <username> [--json]` | nothing (prints the secret) | no |
| `machine grant <username> <app> <role>` | adds a project role | no |
| `machine revoke <username> <app> <role>` | removes a project role | no |
| `machine remove <username>` | **deletes the user** | yes |

Usernames may contain letters, digits, `.`, `_` and `-`.

## machine onboard

```text
quarantine machine onboard <username> --grant <app> <role> [--deliver-to <caller-app>] [--display-name D]
```

Runs `machine add` then `machine grant` in one call. `--grant` is required and
must be followed by two non-flag arguments; this is checked before anything is
created. The role must already exist (`quarantine app add-role`).

`--deliver-to <caller-app>` then hands the credentials to the app that will
call with them (see [Deliver the credentials to an app](#deliver-the-credentials-to-an-app)).
The caller must be in the catalog; that is checked before anything is created
too.

```bash title="An account for an n8n workflow that calls billing (prod server)"
quarantine app add-role billing billing:api --display-name "Call the billing API"
quarantine machine onboard n8n-automation --grant billing billing:api \
  --display-name "n8n workflow automation"
```

```text title="Expected output (secret shown here as a placeholder)"
[quarantine] onboard 1/2: Zitadel machine identity for n8n-automation
[quarantine] created Zitadel machine user 'n8n-automation' (<user-id>)
[quarantine] Zitadel machine user 'n8n-automation' ready — client_id=n8n-automation
[quarantine] WARN: client_secret (shown once, now persisted to secrets.sops.yaml — retrieve again later with 'quarantine machine show n8n-automation'):
[quarantine] WARN:   <client-secret>
[quarantine] onboard 2/2: granting 'billing:api' on 'billing'
[quarantine] granted 'billing:api' to n8n-automation on 'billing'
```

Then commit `environments/<env>/secrets.sops.yaml` (it now holds the secret).

### Deliver the credentials to an app

When the caller is one of your own apps (here `shop`, calling `billing`'s
API), `--deliver-to` writes two variables into that app's own secrets file,
`environments/<env>/apps/<caller-app>.sops.env`. The file is created when
missing, and its other keys are kept:

| Variable | Value |
|---|---|
| `MACHINE_CLIENT_ID_<USER>` | the username (the client id) |
| `MACHINE_CLIENT_SECRET_<USER>` | the stored client secret |

`<USER>` is the username upper-cased, with `.` and `-` turned into `_`
(`shop-billing` becomes `SHOP_BILLING`). With `--deliver-to`, the secret is
not printed (step 1 says it was stored instead) and never goes into a
command's arguments. If another machine user already wrote the same variable
names (`shop.billing` and `shop-billing` both become `SHOP_BILLING`), it
stops and writes nothing.

```bash title="dev server: let shop call billing's API"
quarantine machine onboard shop-billing --grant billing billing:api --deliver-to shop
```

```text title="Expected output, after the lines above"
[quarantine] onboard 3/3: delivering shop-billing's credentials to 'shop'
[quarantine] wrote MACHINE_CLIENT_ID_SHOP_BILLING and MACHINE_CLIENT_SECRET_SHOP_BILLING to environments/dev/apps/shop.sops.env
[quarantine] commit it through a pull request, as with secrets.sops.yaml:
[quarantine]   git -C /opt/quarantine/org add environments/dev/apps/shop.sops.env
[quarantine]   git -C /opt/quarantine/org commit -m 'shop: credentials of machine user shop-billing (dev)'
```

Commit both files it changed (`secrets.sops.yaml` and the app's
`.sops.env`). The next `quarantine start` decrypts the app's file to
`apps/<caller-app>.env`. The app's compose file loads that file with
`env_file` ([Secrets](../guides/secrets.md#secrets-you-supply-for-one-app)),
so the values reach the container but are not there for `${}` in the compose
file: the app reads `MACHINE_CLIENT_ID_SHOP_BILLING` and
`MACHINE_CLIENT_SECRET_SHOP_BILLING` by these names itself.

Run it once per app and environment: each environment has its own Zitadel and
its own machine user. Running it again rewrites the same two variables.

## machine add

```text
quarantine machine add <username> [--display-name D]
```

Creates the machine user (access token type JWT, description
`quarantine-managed automation account`), generates a client secret, stores
it, and prints it. The display name defaults to the username.

Idempotent: if the user exists and a secret is stored, it does nothing. If the
user exists but no secret is stored (an interrupted earlier run), it generates
a new secret.

## machine list

```text
quarantine machine list [--query S] [--json]
```

Read-only. `username<TAB>state<TAB>display name`. The two bootstrap accounts
always appear.

```text title="Example output on prod"
login-client	USER_STATE_ACTIVE	quarantine login-client (auto)
n8n-automation	USER_STATE_ACTIVE	n8n workflow automation
quarantine-provisioner	USER_STATE_ACTIVE	quarantine provisioner (auto)
```

`--query` reuses the human display-name filter; it is not confirmed to match
machine names.

## machine show

```text
quarantine machine show <username> [--json]
```

Re-displays the stored client secret **without regenerating it** (regenerating
would break whatever credential already uses the old one).

:::caution
This prints a live credential to your terminal (`clientSecret:` on stderr, or
the `clientSecret` field with `--json`). Do not paste the output anywhere.
:::

```text title="Output shape"
userId: <user-id>
username: n8n-automation
displayName: n8n workflow automation
description: quarantine-managed automation account
state: USER_STATE_ACTIVE
[quarantine] clientSecret: <client-secret>
```

For a machine user created outside the CLI (e.g. `quarantine-provisioner`) it
prints `<none persisted — was this user created outside machine-add?>`.

## machine grant / machine revoke

```text
quarantine machine grant <username> <app> <role>
quarantine machine revoke <username> <app> <role>
```

Same behaviour as [`user grant`/`user revoke`](user.md#user-grant--user-revoke),
keyed by username.

```bash
quarantine machine grant n8n-automation billing billing:api
```

## machine remove

```text
quarantine machine remove <username>
```

:::danger
Deletes the machine user. Every token and integration using it stops working.
:::

```text
[quarantine] deleted Zitadel machine user 'n8n-automation' (<user-id>)
[quarantine] note: this removes the IDENTITY only. secrets.sops.yaml still carries its now-orphaned client secret at .machines["n8n-automation"].client_secret — harmless ...
```

Remove the orphaned key with `sops` if you want the file tidy
([Secrets](../guides/secrets.md)).

:::note
The source marks the `machine-*` modes as not confirmed end to end against a
live instance when written. These docs did not re-run `machine add`.
:::
