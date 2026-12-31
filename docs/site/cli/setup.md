---
title: quarantine setup
description: Turn an empty server into a running platform with a web panel, from the terminal.
sidebar:
  order: 0.5
---

```text
quarantine setup [--env dev|prod]
```

You don't run this first. On an empty Debian or Ubuntu server, this command
installs everything and starts it:

```bash title="On the server"
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh | sudo bash -s -- --setup
```

You need a domain on Cloudflare and a
[Cloudflare token](../guides/organizations/start.md#what-you-need) for it. The
server needs 4 GB of memory, 30 GB of free disk, and ports 80 and 443 open to
the internet.

## What happens

1. **It checks the server** before it changes anything, and lists every problem
   at once.
2. **It asks** for your domain, your email and the Cloudflare token.
3. **It shows two DNS records** that will point to this server, and adds them
   when you say yes. It never changes a record that exists: it shows it, and
   you delete it yourself or choose another name, such as
   `dev.qualisoft.example`.
4. **It shows your recovery key.** Save it in your password manager. It is the
   only thing that opens this server's passwords, and nobody can make it again.
5. **It starts the platform** and prints the panel's address, the name `admin`
   and a first password. You choose your own when you sign in.

## After setup

The panel shows what is left to do. Connecting GitHub from that page comes with
the next release. Until then this server holds the only copy of its settings, so
keep one somewhere else too. The passwords in it are encrypted:

```bash title="Your laptop"
ssh root@qualisoft.example tar -C /opt/quarantine -cz org > qualisoft-platform.tar.gz
```

## Options

| | |
|---|---|
| `--env dev` or `--env prod` | what this server is. Default: `prod` |
| `--version X.Y.Z` | only for `install.sh`: a release of your choice. Default: the newest |

## If it stops

Run `sudo quarantine setup` again. It goes on where it stopped, with the same
answers and the same key. Until the token is stored, it asks for that again.
What the commands printed is in `/opt/quarantine/setup.log`.

- **The page doesn't open:** ports 80 and 443 must be open at your provider's
  firewall or your router. The server can't check this itself.
- **You lost the first password:** `sudo quarantine user password admin`.
- **"already in use":** setup only works on an empty server. To rebuild one
  that you had, use [`quarantine init`](lifecycle.md) with its saved key.

## Good to know

- The panel may change this server (`manage`), since you set it up from there.
  To let it only look: `sudo quarantine panel access view`.
