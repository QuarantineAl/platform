---
title: Let people change settings
description: List what people may change about your app on the web panel, without opening a file.
sidebar:
  order: 7
---

Your app probably reads some values from its environment: a title, a limit, a
feature that can be off. List them in the catalog, and people can change them
on [the web panel](../panel.md#settings).

## 1. Read the value in the compose file

```yaml title="apps/first-party/billing/compose.yaml"
services:
  billing:
    environment:
      BILLING_FOOTER: ${BILLING_FOOTER:-}
      BILLING_REMIND_DAYS: ${BILLING_REMIND_DAYS:-14}
```

## 2. List it in the catalog

```yaml title="catalog.org.yaml"
apps:
  - name: billing
    settings:
      - env: BILLING_FOOTER
        title: Line at the end of each invoice
        help: For example your bank details.
        type: text
      - env: BILLING_REMIND_DAYS
        title: Days until a reminder
        type: number
        default: 14
        min: 1
        max: 90
        restarts: true
```

| Field | Meaning |
|---|---|
| `env` | The variable. Start it with your app's name: all apps share one file. |
| `title`, `help` | What the page calls it, and one sentence more. `help` is optional. |
| `type` | `text`, `number` (whole numbers), `size` (`512MB`, `2GB`), `choice`, `switch` (`true` or `false`), or [`secret`](#secrets) |
| `default` | What the app uses without it. Write the same value as in the compose file. |
| `min`, `max` | For `number` and `size`. |
| `options` | For `choice`: values, or `{value: 30s, title: 30 seconds}`. |
| `restarts` | `true` when saving interrupts people. The page then says so. |

Run `quarantine check`, commit both files and merge. The panel shows the
settings after the deploy.

## Secrets

A key that a person gets somewhere, such as a payment key, can be replaced on
the panel too:

```yaml title="catalog.org.yaml"
    settings:
      - env: BILLING_PAYMENT_KEY
        title: Payment key
        help: From your payment provider, under Developers.
        type: secret
```

It is saved in the app's own encrypted file,
`environments/<env>/apps/billing.sops.env`, so the app must load that file:

```yaml title="apps/first-party/billing/compose.yaml"
services:
  billing:
    env_file:
      - path: ../../../environments/${QUARANTINE_ENV}/apps/billing.env
        required: false
```

The browser encrypts the value for the one server that can open it. The panel,
its database and GitHub never see it, and no page shows a saved value.
A secret has no default, and can't contain a backslash followed by `n`.

If the old key leaked, also cancel it where you got it: it stays in git,
encrypted.

## What not to list

Whoever breaks into the panel can change everything on this list. Don't list:

- passwords and keys with `type: text`. `settings.env` is not encrypted. Use
  `type: secret`.
- an address that your app sends a password or people's data to.

A text can't contain `$`, quotes, a backslash, a backtick, `#` or a line break,
because Docker Compose gives those a meaning.

## Where the values are

Settings are in `environments/<env>/settings.env`, one line for each. You can also change
that file yourself and merge it. Going back to the default removes the line.
