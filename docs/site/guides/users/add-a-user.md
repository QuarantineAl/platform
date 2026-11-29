---
title: Add a user
description: Create a Zitadel user that can sign in to the apps of one environment, and hand over their invite.
sidebar:
  order: 1
---

This creates a person's account in **one** environment's Zitadel. Dev
(`auth.dev.qualisoft.example` in the example) and prod
(`auth.qualisoft.example`) are separate instances: someone who needs both
gets two accounts, one per VM.

Run everything on the VM of the target environment, as root.

## 1. Create the user

Preferred: let them set their own password with an invite.

```bash title="dev server"
quarantine user add alice@qualisoft.example --given-name Alice --family-name Example --invite
```

If the environment has an SMTP provider (set up by hand in the Zitadel
Console, see [Verify a user's email](verify-email.md)), the invite is
emailed and the command prints `invite emailed to alice@qualisoft.example`.
Without one, nothing is emailed and the command prints the code and a
redemption URL instead:

```text
[quarantine] created Zitadel user 'alice@qualisoft.example' (<user-id>)
[quarantine] WARN: this Zitadel instance has NO SMTP provider configured, so it cannot deliver mail.
[quarantine] WARN: Nothing was emailed. Configure one in the Console (Default Settings -> SMTP Provider),
[quarantine] WARN: or relay this code to alice@qualisoft.example yourself:
[quarantine] WARN:   invite code for alice@qualisoft.example: ABC123
[quarantine] WARN:   they redeem it at https://auth.dev.qualisoft.example/ui/login/user/init?userID=<user-id>&code=ABC123
```

In that case, send the URL to the person over a private channel. Opening it lets them set a
password. Lost code: `quarantine user invite alice@qualisoft.example` prints a new one.

### Alternative: set an initial password

Use this for shared or test accounts. The password is read from stdin, never
from argv:

```bash title="dev server"
read -rs PASSWORD      # type the password, press Enter
printf '%s\n' "$PASSWORD" | quarantine user add test@qualisoft.example \
  --given-name Test --family-name User --password-stdin
unset PASSWORD
```

The password is created with `changeRequired: true`, so Zitadel asks for a new
one at first login. The email stays **unverified**, and oauth2-proxy rejects
unverified emails, so continue with
[Verify a user's email](verify-email.md) before handing it
over. (An invited user verifies by redeeming the code.)

## 2. Check the result

```bash
quarantine user show alice@qualisoft.example
```

```text
userId: <user-id>
email: alice@qualisoft.example
emailVerified: true
...
state: USER_STATE_ACTIVE
```

`emailVerified: false` is expected until the invite is redeemed (or you run the
verify-email procedure).

## 3. What the user can now reach

Anyone can register on Zitadel's login page
([Self sign-up](self-sign-up.md)), so an account on its own opens only apps
whose catalog entry sets `zitadel_role_check: false`. Every other app's
Zitadel project requires a role.

- **An app** (`billing`, n8n, ...): grant its access role,
  `quarantine user grant <email> <app> <app>:access` (or `<app>:admin`). See
  [Grant a role](grant-a-role.md). n8n then asks for its own login too.
- **Admin rights inside an app**: a project role such as `billing:admin`.
  See [Grant a role](grant-a-role.md).
- **An app that signs people in itself** (Vaultwarden, or your own app):
  what a signed-in user can do there is up to the app.
- **Portainer** has its own accounts and does not use Zitadel.

An app can also check its own list of allowed people on top of the role; an
organization can add such a list, and a command to manage it, with an
[extension](../organizations/what-goes-where.md#your-own-commands-and-hooks).

## 4. The user is not a Zitadel admin

`user add` creates a plain user: no instance (IAM), organisation or project
memberships, so they cannot open the Zitadel Console's admin views or change
anything. To confirm, list their memberships with the provisioner token (see
the [Zitadel API cookbook](../../api/zitadel.md) for the `z` helper):

```bash title="dev server, after setting up z and USER_ID"
z POST /management/v1/users/$USER_ID/memberships/_search '{}'
```

```json title="No memberships: there is no result array"
{"details":{"viewTimestamp":"2026-10-23T18:56:32.736985Z"}}
```

An administrator, by contrast, shows `"roles":["ORG_OWNER"]` and
`"roles":["IAM_OWNER"]` entries.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `already exists (...) — nothing to do` | The account exists; use `user invite` for a new code |
| Zitadel login succeeds but the app's `/oauth2/callback` shows an error page | [Verify a user's email](verify-email.md) |
| "The user is required to have at least one grant on the application" | Grant a role: [Grant a role](grant-a-role.md) |
| "User could not be found" on prod | The account was created on dev; create it on prod too |
