---
title: quarantine panel
description: Let the web panel show this server, and say what it may do here.
sidebar:
  order: 17
---

This server's side of the web panel, the page that shows an organization's
servers. See [The panel](../guides/panel.md) for turning the page on. Run
these on the server, as root.

| Command | Mutates |
|---|---|
| `panel install` | a group, `/opt/quarantine/panel`, systemd units (once per server) |
| `panel join <url> [--code-stdin]` | the list of joined panels. Asks for a join code from the panel's **Servers** page |
| `panel leave <url>` | the list of joined panels |
| `panel list` | nothing |
| `panel access [view\|people\|manage]` | what panels may do here; without a value it prints it |
| `panel api` | nothing; the agent's JSON API, run by systemd |

```bash title="On the server, as root"
quarantine panel install
quarantine panel join https://panel.qualisoft.example
quarantine panel list
```

## panel access

| Level | A panel may |
|---|---|
| `view` (default) | see the server's state, its people and their roles |
| `people` | also add, invite and remove people, change their roles, and switch public sign-up |
| `manage` | also turn apps on and off, change their version, settings and secrets, manage machine users, and later whatever new releases add |

`manage` also lets your GitHub App start deploys here. With the levels below
it, only a person can, also on a server that never joined a panel. An app
that merges a pull request deploys like anyone who merges.

It counts for every panel this server has joined. Some things are refused at
every level: see [What the panel may do](../guides/panel.md#what-the-panel-may-do-on-a-server).

## Scripts

`--code-stdin` reads the code from standard input, for scripts.

What the agent sends is what this prints:

```bash title="On the server"
quarantine status --json
```
