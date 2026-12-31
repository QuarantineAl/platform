---
title: quarantine change
description: Turn a component on or off, or change its version or settings, through git. For workflows and the web panel.
sidebar:
  order: 18
---

Turns an app of the platform's catalog, `signoz` or `vpn` on or off, or changes
an app's version, by changing one entry in the environment's manifest on `main`.
`set` changes [settings](../guides/apps/settings.md), in `settings.env`. Workflows run
this: [the panel](../guides/panel.md#change-components) starts them. By hand,
use [`quarantine app`](app.md) and git.

| Command | Runs | Mutates |
|---|---|---|
| `change allow <on\|off\|version\|set> <app> [--version <v>] [--data <json>] --asked-at <seconds>` | on the server | nothing. Fails when this server doesn't let a panel do that |
| `change write --org <clone> --env <env> <on\|off\|version\|set> <app> [--version <v>] [--data <json>] [--expect <commit>] [--change-id <id>]` | in GitHub Actions | the manifest or `settings.env`: commits and pushes to `main`. Prints the commit |
| `change unsaved <folder>` | on the server | writes `<folder>` when the server has secrets that git does not. Prints `true` or `false` |
| `change save --org <clone> --env <env> <folder>` | in GitHub Actions | `secrets.sops.yaml`: commits and pushes to `main` |

An empty version is the platform's default. `--data` is only for `set`:

```json
{"values": {"POSTGRES_MAX_CONNECTIONS": "200", "POSTGRES_MEM_LIMIT": null}}
```

`null` takes a setting back to its default. `--change-id` goes into the commit, so the panel can see which changes
have reached the server.

## What it refuses

- An app outside the platform's catalog, and one that is part of the
  platform: Postgres, Zitadel, Traefik, the runner and the panel itself.
- Turning on the VPN on a server where `quarantine vpn install` never ran.
- Your own apps. Their own deploys add them and set their version.
- Turning off Garage while an app keeps files in it.
- A setting that the catalog doesn't declare, a value that doesn't fit it, and
  a Postgres cache of more than half its memory limit.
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
