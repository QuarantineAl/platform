---
title: quarantine change
description: Turn a component on or off, or change its version or settings, through git. For workflows and the web panel.
sidebar:
  order: 18
---

Turns an app of the platform's catalog, `signoz` or `vpn` on or off, or changes
an app's version, by changing one entry in the environment's manifest on `main`.
One of your own apps stays in the manifest when it is off, with
[`stopped: true`](app.md#app-stop--app-start).
`set` changes [settings](../guides/apps/settings.md), in `settings.env`, and
`secret` a [secret](../guides/apps/settings.md#secrets) of an app.
`machine-add` makes a [machine user](machine.md), and `email` sets the
[mail server](smtp.md). Workflows run
this: [the panel](../guides/panel.md#change-components) starts them. By hand,
use [`quarantine app`](app.md) and git.

| Command | Runs | Mutates |
|---|---|---|
| `change allow <action> <app> [--version <v>] [--data <json>] --asked-at <seconds>` | on the server | nothing. Fails when this server doesn't let a panel do that |
| `change prepare --data <json> secret <app> <folder>` | on the server | writes `<folder>`: the app's secrets file from `main`, with the new value, encrypted |
| `change prepare --data <json> machine-add <app> <folder>` | on the server | Zitadel: makes the machine user, its password and its role. Writes `<folder>`: `secrets.sops.yaml` and the app's secrets file from `main`, with the password, encrypted |
| `change prepare --data <json> email zitadel <folder>` | on the server | sends a test message. Writes `<folder>`: `secrets.sops.yaml` from `main`, with the mail server's password, encrypted |
| `change prepare first-save panel <folder>` | on a new server | writes `<folder>`: this server's manifest, `settings.env`, `.gitignore` and `secrets.sops.yaml` |
| `change write --org <clone> --env <env> <action> <app> [--version <v>] [--data <json>] [--expect <commit>] [--change-id <id>] [--prepared <folder>]` | in GitHub Actions | the manifest, `settings.env`, `secrets.sops.yaml` or the app's secrets file: commits and pushes to `main`. Prints the commit |
| `change unsaved <folder>` | on the server | writes `<folder>` when the server has secrets that git does not. Prints `true` or `false` |
| `change save --org <clone> --env <env> <folder>` | in GitHub Actions | `secrets.sops.yaml`: commits and pushes to `main` |

`<action>` is one of:

| Action | `--data` |
|---|---|
| `on`, `off`, `version` | nothing. An empty version is the platform's default |
| `set` | `{"values": {"POSTGRES_MAX_CONNECTIONS": "200", "POSTGRES_MEM_LIMIT": null}}`. `null` is the default |
| `secret` | `{"key": "BILLING_PAYMENT_KEY", "sealed": "…"}`. `sealed` is encrypted with [age](https://age-encryption.org) for the server |
| `secret-undo` | `{"key": "BILLING_PAYMENT_KEY", "change": "<id>"}`: the file from before that change |
| `machine-add` | `{"name": "report-bot", "app": "billing", "role": "billing:access"}`: the machine user and its first role. `<app>` is the app that uses it, or `zitadel` for a program somewhere else |
| `email` | `{"values": {"ZITADEL_SMTP_HOST": "smtp.example.com", …}, "sealed": "…"}`: all five settings and the password. `<app>` is `zitadel`. Only on a server made with [`quarantine setup`](setup.md), and only while it has no mail server |
| `first-save` | nothing. Puts a new server's own files in git; `<app>` is `panel`. It comes after [connecting GitHub](setup.md#connect-github) |

`--change-id` goes into the commit, so the panel can see which changes
have reached the server.

## What it refuses

- An app outside the platform's catalog, and one that is part of the
  platform: Postgres, Zitadel, Traefik, the runner and the panel itself.
- Turning on the VPN on a server where `quarantine vpn install` never ran.
- A new version for one of your own apps, and turning one on that was never
  deployed there. Their own deploys do that.
- Turning off Garage while an app keeps files in it.
- A setting that the catalog doesn't declare, a value that doesn't fit it, and
  a Postgres cache of more than half its memory limit.
- A secret that was encrypted for another app, name or server, or more than
  15 minutes ago, and one for an app whose compose file doesn't load its
  secrets file.
- A machine user whose name exists already, or with a role the app doesn't
  have, or `panel:admin`.
- A prepared file where anything but the new lines differs from git, or whose
  value is not encrypted.
- A first save when the repository already has a server of that name, when a
  secret isn't encrypted, or when another file looks like it holds one.
- An undo after the app's secrets file changed again.
- A version whose image doesn't exist.
- A change that `quarantine check` doesn't accept.
- With `--expect`: when `main` is at another commit by now.
- A server whose level is not `manage`
  ([`quarantine panel access`](panel.md#panel-access)), and a request older
  than 15 minutes.

## What `save` accepts

The file comes from a server, so it is checked first. Every value must be
encrypted, for the same keys as the file in git, and nothing that git has may
be missing. A server only adds secrets: when a value that git has is another
one on the server, `save` stops. If someone changed it there on purpose,
commit it through a pull request.
