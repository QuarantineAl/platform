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
