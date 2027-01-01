---
title: quarantine setup
description: Turn an empty server into a running platform with a web panel, from the terminal.
sidebar:
  order: 0.5
---

```text
quarantine setup [--env dev|prod] [--domain <name>] [--join <panel>]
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

The panel shows what is left to do. Until GitHub is connected, this server holds
the only copy of its settings, so keep one somewhere else too. The passwords in
it are encrypted:

```bash title="Your laptop"
ssh root@qualisoft.example tar -C /opt/quarantine -cz org > qualisoft-platform.tar.gz
```

## Connect GitHub

:::caution[Not open yet]
The repository that yours is made from is not public yet, and this part was
tested only against a stand-in for GitHub. This note goes away when both are
done.
:::

On the panel's first page, press **Connect**. You need an
[organization on GitHub](https://github.com/organizations/plan), and must be an
owner of it. Then there are three steps:

1. **Create the repository.** GitHub's form opens, already filled in.
2. **Connect this server.** GitHub creates an app that belongs to your
   organization. Install it on that one repository.
3. **Connect the panel.** One more app, installed on the same repository.

Then the server's own files are saved there by themselves. From now on, a merge
to `main` deploys.

| | The server's app | The panel's app |
|---|---|---|
| May | read the repository, register the server's runners | start, stop and read workflow runs |
| Can't | write files | write files |
| Its key is | on the server, encrypted in its secrets | in the panel's database, encrypted |

What goes to GitHub: the manifest, `settings.env`, and the secrets file, where
every password and the server app's key are encrypted. The recovery key stays on
the server and with you.

If a step stops, the page says why. Correct it, then press **Check again**. To
cut a server off, delete its app on GitHub.

**You have a week for it.** The workflows of the connected organization run as
root on the server, so a server doesn't wait for one for ever. To get another
week: `sudo quarantine panel access manage`.

## Email and backups

Both are on the same list. You can set them aside and come back later.

- **Email:** the address, name and password of your mail server. Your browser
  encrypts the password for your server; the panel can't read it. The server
  sends a test message to your address first, and saves nothing when that
  fails. It needs GitHub connected, because it is a change like any other.
  See [quarantine smtp](smtp.md). The panel sets only the first one. Later you
  change it [in the files](smtp.md#set-the-mail-server).
- **Backups:** the address of a [backup storage](../guides/backups.md). The first
  backup starts at once, then one runs every night. An SFTP storage must let
  this server in first: the page shows the line to add there. To move to
  another storage later, use [`quarantine backup init`](backup.md) on the server.

Until backups are on, the map keeps a reminder.

## Add a dev server

A dev server is where you try changes before everyone gets them. You need an
empty server like the first one, and a Cloudflare token for its name.

1. On the panel's **Servers** page, type its address, such as
   `dev.qualisoft.example`. The page shows one command and a code.
2. Run the command on the new server. It asks the same questions as before and
   shows **this server's own** recovery key. Save that one too.
3. At the end it asks for the code. It works once, for an hour. If it is too
   old, make a new one on the page and type that: nothing else is lost.

The server then shows up on the panel. Its list has the same steps, but the
repository is already there: you only connect the server to it.

Each server has its own key, passwords and accounts, and can't open the other's.
From now on, a merge deploys dev, and you
[start prod's deploy yourself](../guides/organizations/by-hand.md#9-do-it-again-for-prod).

Only a dev server can join another server's panel. Prod keeps its own, so that
someone who gets into dev can't reach prod from there. If your first server is
dev, set up prod the same way as the first one, then join dev to its panel with
[`quarantine panel join`](panel.md).

## Options

| | |
|---|---|
| `--env dev` or `--env prod` | what this server is. Default: `prod` |
| `--domain <name>` | its domain, so that setup doesn't ask for it |
| `--join <panel>` | no panel of its own: it joins the one at this address. It is then a dev server |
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
