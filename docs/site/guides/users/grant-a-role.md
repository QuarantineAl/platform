---
title: Grant a role
description: Create project roles and grant them to users, and how roles reach an app's tokens.
sidebar:
  order: 2
---

Apps that have their own admin features check a **Zitadel project role** in
the user's token, for example the example app `billing` checks
`billing:admin`. Each app has its own Zitadel project with its roles; keys
keep the app prefix. A role in an app's project is also what lets someone
log in to that app at all: most apps have `<app>:access` for that and
`<app>:admin` for admin features.

Someone without any role on an app sees this on the Zitadel login page:

```text
Login not possible. The user is required to have at least one grant on the
application. Please contact your administrator. (APP-asb43)
```

That goes for a brand-new app too: nobody can log in to it, admins
included, until the first `quarantine user grant`.

Run on the VM of the environment where the user exists.

## 1. See which roles exist

```bash
quarantine app list-roles billing
```

```text title="Example output"
[quarantine] using existing Zitadel project 'billing' (<project-id>)
[quarantine] roles on project 'billing' (<project-id>):
billing:access
billing:admin
```

Check the app's own docs for which key it looks for.

## 2. Create the role if it is missing

The roles in the app's `zitadel_roles` catalog field are created by
`quarantine start`. For anything else, once per environment:

```bash
quarantine app add-role billing billing:admin --display-name "Billing admin"
```

`user grant` refuses a role that does not exist, so a typo cannot silently
create a claim nothing checks.

## 3. Grant it

```bash
quarantine user grant alice@qualisoft.example billing billing:admin
```

```text
[quarantine] granted 'billing:admin' to alice@qualisoft.example on 'billing'
```

The user has to **sign in again** (or wait for their session to refresh) to get
a token carrying the role.

To check what a user holds, use the grants search in the
[Zitadel API cookbook](../../api/zitadel.md#list-a-users-project-roles-grants).

## 4. Revoke it

```bash
quarantine user revoke alice@qualisoft.example billing billing:admin
```

Revoking the last role deletes the user's grant entirely.

## How roles appear in tokens

- Apps request the scope `urn:zitadel:iam:org:projects:roles`, and Zitadel
  adds the claim `urn:zitadel:iam:org:project:<project-id>:roles`, an object
  keyed by role:

  ```json
  "urn:zitadel:iam:org:project:<project-id>:roles": {
    "billing:admin": { "<org-id>": "quarantine.auth.dev.qualisoft.example" }
  }
  ```

- Whether roles are written into the **ID token** (which is what an app behind
  oauth2-proxy receives in `Authorization: Bearer`) is the application's "User
  Roles Inside ID Token" setting (`idTokenRoleAssertion`).
- The project setting "Assert Roles on Authentication"
  (`projectRoleAssertion`) must be on too, or no token carries the roles.
- `quarantine start` creates new applications with `idTokenRoleAssertion`
  and `idTokenUserinfoAssertion` (email and name inside the ID token) on. It
  turns `projectRoleAssertion` on for each app project and turns it back on
  if someone switches it off. It does not change an application that already
  exists. If an app's role check never matches, check these settings in the
  Console (the app's project → application → Token Settings) before changing
  code.

Machine users get roles the same way: `quarantine machine grant`. See
[Machine users](machine-users.md).
