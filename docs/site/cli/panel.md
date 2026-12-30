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
| `panel access [view\|manage]` | what panels may do here; without a value it prints it |
| `panel api` | nothing; the agent's JSON API, run by systemd |

```bash title="On the server, as root"
quarantine panel install
quarantine panel join https://panel.qualisoft.example
quarantine panel list
```

`--code-stdin` reads the code from standard input, for scripts.

What the agent sends is what this prints:

```bash title="On the server"
quarantine status --json
```
