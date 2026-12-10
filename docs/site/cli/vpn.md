---
title: quarantine vpn
description: Install the WireGuard VPN on a server, make and revoke device profiles, and bring it up or down.
sidebar:
  order: 16
---

Runs a WireGuard VPN on the server, so laptops and phones can reach the
environment's internal services or send their traffic out through it. It is
off unless the environment's `manifest.yaml` has `vpn: true`. See
[VPN](../guides/vpn.md) for what each profile kind reaches, the settings
and the restore steps.

| Command | Mutates |
|---|---|
| `vpn install` | packages, the server key, systemd units (once per server, as root) |
| `vpn add <name> --full\|--internet-only` | adds a peer; prints its profile and a QR code once |
| `vpn remove <name>` | removes a peer; its device is cut off at once |
| `vpn list [--json]` | nothing |
| `vpn up` / `vpn down` | the interface and firewall rules; profiles are kept |
| `vpn api` | nothing by itself; the web page's JSON API, run by systemd |

```bash title="server, as root"
quarantine vpn install
quarantine start
quarantine vpn add laptop --full > laptop.conf
```

`add` writes the profile to standard output and the "shown only once" note
to standard error, so `> laptop.conf` saves a clean file. The private key
is never stored: lose the file and you `remove` the profile and make a new
one.

```bash title="server"
quarantine vpn list
```

```text title="Output"
NAME    KIND           ADDRESS      CREATED     LAST-SEEN  IN      OUT
laptop  full           10.67.0.2    2026-12-10  2m ago     1.2MiB  18MiB
phone   internet-only  10.67.0.128  2026-12-10  never      0B      0B
```

For a web page instead of the command line, add the `vpn-ui` app; see
[The web page](../guides/vpn.md#the-web-page).
