---
title: Self sign-up
description: Who can make their own Zitadel account, what that account opens, and how to turn sign-up on or off.
sidebar:
  order: 6
---

## What it is

Zitadel's login page can show a **Register** button. An app can also open
the sign-up form directly by adding `prompt=create` to its login request
(a "Sign up" button in the app can do this).

It is one switch for the whole Zitadel instance: the instance's default
login policy, field `allowRegister`. The platform's Zitadel organisation
uses the default policy, so there is nothing to set per org.

## What a new account can open

Each app has its own Zitadel project. Every project has the role check on
(no role in the project, no login), unless the app's catalog entry sets
`zitadel_role_check: false`. So an account someone made themselves opens
**only those apps**. Anything else needs an admin:

- An app: `quarantine user grant <email> <app> <app>:access`. See
  [Grant a role](grant-a-role.md) and [Add a user](add-a-user.md).

To make a new app open to anyone with an account, set
`zitadel_role_check: false` on its catalog entry (only do this when the app
decides access itself). See [Add OIDC to an app](../apps/add-oidc.md).

## Roles a new account gets

An app's catalog entry can give people who sign up **from that app** a
role straight away, so they can log in without waiting for an admin.
Signing up from another app, or being added with `quarantine user add`
or the Console, gives none of these roles.

- `zitadel_signup_roles`: the default. Everyone who signs up from the
  app gets these roles.
- `zitadel_signup_role_choices`: optional, a short list the person picks
  **one** role from while signing up. Admin roles are never allowed on
  the list.

```yaml
zitadel_roles: ["myapp:client", "myapp:pro", "myapp:supplier", "myapp:admin"]
zitadel_signup_roles: ["myapp:client"]
zitadel_signup_role_choices: ["myapp:pro", "myapp:supplier", "myapp:client"]
```

Both take effect on the next `quarantine start`. Nothing changes a
person's roles after their account exists. Change them with
`quarantine user grant` / `revoke` ([Grant a role](grant-a-role.md)).

### Sign-ups from a phone app

A phone app has its own client in Zitadel, so its sign-ups don't count as
the web app's and would get no role. To give them the same roles:

1. In the Zitadel Console, create the client inside the app's **own
   project** and copy its client ID. It is not a secret.
2. Put it in `environments/<env>/settings.env`. Each environment has its own
   Zitadel, so each has its own ID:

   ```bash
   MYAPP_MOBILE_CLIENT_ID=403675568719003656
   ```

3. Name that setting in the app's catalog entry:

   ```yaml
   zitadel_signup_extra_clients: ["MYAPP_MOBILE_CLIENT_ID"]
   ```

It takes effect on the next `quarantine start`. An empty setting is skipped,
so you can add it before the client exists. A missing one gives a warning,
and a value that can't be a client ID stops the start.

If the app has its own Zitadel organization (`zitadel_org`), the phone app
must also ask for the scope `urn:zitadel:iam:org:id:<id>`, or its people are
created in the wrong organization and get no role.

### How the app sends the choice

The app runs its own OIDC login. An app behind oauth2-proxy can't do
this, because oauth2-proxy always sends the same scopes. For sign-up,
the app adds `prompt=create` and exactly one more scope:

```text
scope=openid email profile urn:zitadel:iam:org:project:role:myapp:pro
```

Add the role scope on sign-up only. On a normal sign-in it would hide the
person's other roles from that token.

### What the person gets

| The sign-up request carries                           | Roles granted             |
|-------------------------------------------------------|---------------------------|
| exactly one role scope, for a role on the list        | that role only            |
| no role scope                                         | `zitadel_signup_roles`    |
| two or more role scopes                               | `zitadel_signup_roles`    |
| one role scope for a role not on the list (an admin role, another app's role, a made-up one) | `zitadel_signup_roles` |
| anything, but started from another app                | nothing from this app     |

The person controls the whole login URL, so the scope is treated as
untrusted. Choosing a listed role by editing the URL gets them nothing
they couldn't pick on the page. Any other value gives the default, never
more. "Exactly one" matters because when a request names no role, Zitadel
adds a scope for every role of the project by itself.

`quarantine start` stops with an error when the list has fewer than two
roles, repeats a role, has a role that is not in `zitadel_roles`, or has
an admin role. A role is an admin role when the part after the last `:`
is `admin` or starts with `admin_` or `admin-`, in any case. There is no
way to override this. Admin roles are only granted by hand.

The design and how it was checked against Zitadel's source:
[signup role choices](https://github.com/QuarantineAl/platform/blob/main/docs/superpowers/specs/2026-12-20-signup-role-choices-design.md).

## Without an email server

:::note
A new environment has no SMTP provider until you add one in the Zitadel
Console. The points below describe an environment without one. They have
not been checked with SMTP on, so test a sign-up before relying on either
behaviour.
:::

Without an SMTP provider, self sign-up means:

- The email is **not verified**. Zitadel still lets the person log in, and
  apps that talk to Zitadel themselves may let them in. Apps behind
  oauth2-proxy refuse unverified emails, so before granting such an app to
  a self-made account, [verify the email](verify-email.md).
- Anyone can type any address. Before granting a role by email, make sure
  the account really belongs to that person (ask them, or check
  `quarantine user show <email>` for when it was created).
- "Forgot password" emails never arrive. Reset the password by hand in the
  Console (Users → the person → set password).

## Check whether sign-up is on

On the VM:

```bash
quarantine signup status
```

It prints `sign-up: on` or `sign-up: off`, and whether the platform's
organisation uses the instance default (it should say `yes`). See
[quarantine signup](../../cli/signup.md).

## Turn sign-up on or off

Changing it is the owner's call, and on prod it opens the door to anyone on
the internet.

```bash
quarantine signup on     # on prod, asks you to type "prod" first
quarantine signup off
```

The command changes only `allowRegister`, then re-reads the policy and
stops with an error if anything else changed. It takes effect at once; the
login page shows or hides Register on the next load.

### By hand

If you can't use the CLI, this is what it does. In a throwaway shell on the
VM, with the `z` helper from
[Verify a user's email](verify-email.md) (steps 1–2):

```bash
z GET /admin/v1/policies/login | yq -p json '.policy.allowRegister'     # instance default
z GET /management/v1/policies/login | yq -p json '.policy.isDefault'    # true: the org uses it
```

`true` means on. `null` or `false` means off. The PUT replaces the whole
policy, so send back everything you read with only `allowRegister` changed,
then compare:

```bash
before="$(z GET /admin/v1/policies/login | yq -p json -o json '.policy')"
body="$(printf '%s' "$before" | yq -p json -o json -I0 \
  'del(.details, .isDefault, .secondFactors, .multiFactors, .idps) | .allowRegister = true')"
z PUT /admin/v1/policies/login "$body"; echo
after="$(z GET /admin/v1/policies/login | yq -p json -o json '.policy')"
diff <(printf '%s' "$before" | yq -p json -o json 'del(.details)') \
     <(printf '%s' "$after"  | yq -p json -o json 'del(.details)')
```

The diff must show only `allowRegister`. Use `= false` to turn it off.
