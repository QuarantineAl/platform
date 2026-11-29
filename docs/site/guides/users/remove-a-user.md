---
title: Remove a user
description: Offboard a person - app access lists, roles, and the Zitadel identity.
sidebar:
  order: 4
---

Offboarding has up to three parts, in this order. Do it on every environment
where the person has an account (dev and prod are separate).

## 1. Remove them from app access lists

Some apps keep their own list of allowed people on top of Zitadel roles. If
your organization added such a list with an
[extension](../organizations/what-goes-where.md#your-own-commands-and-hooks), remove the person
from it first, with the command that extension provides. A plain platform
has none, so you can skip this step.

## 2. Revoke roles (optional)

Deleting the user removes their grants too, so this only matters if you keep
the account:

```bash
quarantine user revoke alice@qualisoft.example billing billing:admin
```

## 3. Delete the Zitadel user

:::danger
This cannot be undone. Re-adding the email later creates a new user with a new
id, which apps may treat as a different person.
:::

```bash
quarantine user remove alice@qualisoft.example
```

```text
[quarantine] deleted Zitadel user 'alice@qualisoft.example' (<user-id>)
[quarantine] note: this removes the IDENTITY only. If your organization keeps its own access lists through an extension, remove alice@qualisoft.example there too.
```

If your organization has no such lists, ignore the note (see step 1).

## Check

```bash
quarantine user show alice@qualisoft.example     # ERROR: no Zitadel user with email 'alice@qualisoft.example' — create one first: ...
```

Data the person created inside apps is not touched by any of this; handle it
in the app.
