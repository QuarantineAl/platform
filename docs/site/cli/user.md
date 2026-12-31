---
title: quarantine user
description: Create, list, inspect, invite, grant roles to and remove Zitadel human users.
sidebar:
  order: 3
---

`quarantine user` manages **human** Zitadel users in the VM's own environment.
A dev user and a prod user are different accounts in different Zitadel
instances.

Every subcommand takes an **email** and resolves it to a Zitadel user id
itself (exact match on the email address). None of them takes the environment
lock or writes anything to the repository.

Two users can have the same address, for example in two Zitadel
organizations. A command that gets an email then changes and shows nothing:
it stops with `more than one Zitadel user has the email '...'` and lists each
user's id and organization id. Open `https://auth.<domain>/ui/console`, look
both up by their user id, and make your change there, or delete the account
that shouldn't exist (or change its email) and run the command again.
(`user list` takes no email and still shows everyone.)

| Command | Mutates |
|---|---|
| `user add <email> [--given-name G] [--family-name F] [--invite] [--password-stdin]` | creates a user |
| `user list [--query S] [--json]` | nothing |
| `user show <email> [--json]` | nothing |
| `user invite <email>` | issues a new invite code |
| `user password <email\|admin>` | sets a new password |
| `user grant <email> <app> <role>` | adds a project role |
| `user revoke <email> <app> <role>` | removes a project role |
| `user remove <email>` | **deletes the user** |

An identity alone opens only apps whose catalog entry sets
`zitadel_role_check: false`. Every other app's Zitadel project requires a
role, granted with `user grant` below. An app can also check its own list of
allowed people on top. See [Add a user](../guides/users/add-a-user.md) for
the whole procedure.

## user add

```text
quarantine user add <email> [--given-name G] [--family-name F] [--invite] [--password-stdin]
```

Creates a human user whose username and email are `<email>`. If a user with
that email exists, it prints `already exists (...) — nothing to do` and exits 0
without changing the profile.

| Flag | Meaning |
|---|---|
| `--given-name G`, `--family-name F` | Profile names. Both default to the part of the email before `@`. |
| `--invite` | After creating, issue an invite so the person sets their own password. Preferred. |
| `--password-stdin` | Read an initial password from stdin. The user must change it at first login (`changeRequired: true`). |

`--password VALUE` is refused on purpose (argv is visible to other processes).
The email is created **unverified**; Zitadel is asked to send a verification
code, which only arrives if the environment has an SMTP provider (set up by
hand in the Zitadel Console; see
[Verify a user's email](../guides/users/verify-email.md)).

:::caution
Pass `--invite` or `--password-stdin`. Without either, the user exists with no
password and no code; fix it with `quarantine user invite <email>`.
:::

```bash title="Preferred: invite (dev server)"
quarantine user add alice@qualisoft.example --given-name Alice --family-name Example --invite
```

With an SMTP provider the invite is emailed and the command prints
`invite emailed to alice@qualisoft.example`. Without one, or if the
send fails, the invite is printed for you to hand over:

```text
[quarantine] created Zitadel user 'alice@qualisoft.example' (<user-id>)
[quarantine] WARN: this Zitadel instance has NO SMTP provider configured, so it cannot deliver mail.
[quarantine] WARN: Nothing was emailed. Configure one in the Console (Default Settings -> SMTP Provider),
[quarantine] WARN: or relay this code to alice@qualisoft.example yourself:
[quarantine] WARN:   invite code for alice@qualisoft.example: ABC123
[quarantine] WARN:   they redeem it at https://auth.dev.qualisoft.example/ui/login/user/init?userID=<user-id>&code=ABC123
```

```bash title="With an initial password (dev server)"
read -rs PASSWORD          # type it; nothing is echoed
printf '%s\n' "$PASSWORD" | quarantine user add alice@qualisoft.example \
  --given-name Alice --family-name Example --password-stdin
unset PASSWORD
```

A user created this way has an unverified email and is rejected by
oauth2-proxy until it is verified: see
[Verify a user's email](../guides/users/verify-email.md).

| Error | Fix |
|---|---|
| `invalid email '...'` | Use a plain address |
| `user-add --password-stdin: no password was read from stdin` | Pipe the password in |
| `invalid value '...': double quotes and backslashes are not allowed` | Remove `"` or `\` from names |

## user list

```text
quarantine user list [--query S] [--json]
```

Read-only. Every human user (machine users are excluded), sorted by email, as
`email<TAB>state<TAB>display name`. `--query` filters by display name
(case-insensitive substring). If Zitadel reports more matches than it returned,
a `TRUNCATED` warning is printed.

```text title="Example output"
admin@qualisoft.example	USER_STATE_ACTIVE	Admin Admin
alice@qualisoft.example	USER_STATE_ACTIVE	Alice Example
jane@qualisoft.example	USER_STATE_ACTIVE	Jane Doe
```

```bash title="JSON, filtered"
quarantine user list --query jane --json
```

```json
{
  "users": [
    {
      "userId": "<user-id>",
      "email": "jane@qualisoft.example",
      "emailVerified": true,
      "username": "jane@qualisoft.example",
      "givenName": "Jane",
      "familyName": "Doe",
      "displayName": "Jane Doe",
      "state": "USER_STATE_ACTIVE"
    }
  ]
}
```

## user show

```text
quarantine user show <email> [--json]
```

Read-only. One user, same fields as `--json` above.

```text title="Example output"
userId: <user-id>
email: jane@qualisoft.example
emailVerified: true
username: jane@qualisoft.example
givenName: Jane
familyName: Doe
displayName: Jane Doe
state: USER_STATE_ACTIVE
```

`emailVerified: false` means oauth2-proxy-fronted apps will reject the user.
Unknown email: `ERROR: no Zitadel user with email 'nobody@qualisoft.example' — create one first: ...`.

## user invite

```text
quarantine user invite <email>
```

Issues a fresh invite for an existing user. With SMTP it resends the email;
without SMTP it prints a new code and redemption URL, as in `user add
--invite`. Use it when a code was lost or expired, or the user was created
without `--invite`.

```bash
quarantine user invite alice@qualisoft.example
```

## user password

```text
quarantine user password <email|admin>
```

Prints a new password, which the person must change when they sign in. Use it
when someone lost their password and the server can't send email yet. `admin`
is the first account, made by [`quarantine setup`](setup.md). The old password
stops working at once.

## user grant / user revoke

```text
quarantine user grant <email> <app> <role>
quarantine user revoke <email> <app> <role>
```

Adds or removes one role in the user's grant on `<app>`'s own Zitadel project
(named after the app by default). `<app>` must be a `needs_oidc` catalog
app. The role must already exist (`quarantine app list-roles <app>`); most
apps have `<app>:access` and `<app>:admin`, created by `quarantine start`.
Without any role in a project, Zitadel refuses to log the user in to that app.

A user has at most one grant on the project, holding a list of roles; revoking
the last role deletes the grant. Re-running is a no-op.

```bash title="dev server"
quarantine user grant alice@qualisoft.example billing billing:admin
```

```text
[quarantine] using existing Zitadel project 'billing' (<project-id>)
[quarantine] granted 'billing:admin' to alice@qualisoft.example on 'billing'
```

When the user already had another role, the message reads
`grantd 'billing:admin' for alice@qualisoft.example on 'billing'` (a cosmetic
typo in the CLI; the grant is correct).

```bash
quarantine user revoke alice@qualisoft.example billing billing:admin
```

```text
[quarantine] revoked 'billing:admin' from alice@qualisoft.example — that was the last role, so the grant itself was removed
```

| Error | Fix |
|---|---|
| `role 'x' does not exist on project 'billing' — create it first: quarantine app add-role ...` | Create the role |
| `no Zitadel user with email '...' — create one first` | `quarantine user add` |

The user gets the role in new tokens only, so they need to sign in again. See
[Grant a role](../guides/users/grant-a-role.md).

## user remove

```text
quarantine user remove <email>
```

:::danger
Deletes the Zitadel user (`DELETE /v2/users/{id}`). Their sessions stop working
and the account cannot be restored; re-adding creates a new user with a new id.
:::

```bash
quarantine user remove alice@qualisoft.example
```

```text
[quarantine] deleted Zitadel user 'alice@qualisoft.example' (<user-id>)
[quarantine] note: this removes the IDENTITY only. If your organization keeps its own access lists through an extension, remove alice@qualisoft.example there too.
```

The note matters only if your organization keeps its own access lists
through an [extension](../guides/organizations/what-goes-where.md#your-own-commands-and-hooks). A missing user is a no-op. See [Remove a user](../guides/users/remove-a-user.md).
