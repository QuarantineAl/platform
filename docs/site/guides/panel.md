---
title: The panel
description: Turn on the web page that shows every server of an organization, and let servers report to it.
sidebar:
  order: 17
---

The panel is one web page for a whole organization. It draws each server as
a map: what runs on it, what needs attention, and what is off. It follows
the servers by itself, within about 15 seconds.

It also shows the people who can sign in, and their roles. A server can
allow the panel to change those. Everything else is still done with the
commands on this site, and the page shows which one to use.

There are two apps:

- `panel`, the page. It runs on **one** server of the organization: prod, if
  there is one.
- `panel-agent`, on **every** server that should be on the page, the
  panel's own included. It sends the server's state to the panel, and opens
  no port.

## Turn it on

1. On the server, let the agent ask for its state. Once per server, as root:

   ```bash title="On the server, as root"
   quarantine panel install
   ```

2. Add both apps to the environment's manifest, commit, and deploy:

   ```bash
   quarantine app add panel
   quarantine app add panel-agent
   ```

   The first deploy writes the panel's new secrets to the environment's
   `secrets.sops.yaml` on the server. Commit that file, or the next deploy
   refuses to run; see [Secrets](secrets.md).

3. Give people the role. Nobody gets in without it:

   ```bash
   quarantine user grant ada@qualisoft.example panel panel:admin
   ```

4. Open `https://panel.<domain>`, sign in, and join the server as below.

The page shows the domain as the organization's name. To change that, set
`PANEL_ORG_TITLE` (and `PANEL_ORG_LOGO_URL`, an `https` address of a logo)
in `environments/<env>/settings.env`.

## Join a server

On the panel, open **Servers** and press **Make a join code**. The code
works once, for 15 minutes. Then, on the server:

```bash title="On the server, as root"
quarantine panel join https://panel.qualisoft.example
```

It asks for the code. After about ten seconds the server is on the page.

A second server needs steps 1 and 2 above with `panel-agent` only, then its
own code. An environment named `prod` joins only the panel on its own
server: otherwise a break-in on another server could reach prod.

## Move the panel to another server

Say you began on dev and now have a prod. A server can report to two panels
at once, so nothing goes dark:

1. Turn the panel on on prod, and join prod to it.
2. Join dev to it too.
3. On dev, run `quarantine panel leave https://panel.dev.qualisoft.example`,
   then `quarantine app remove panel`, commit, and deploy.

## What the panel may do on a server

Each server decides that itself, as root, never the panel:

```bash title="On the server, as root"
quarantine panel access
```

It prints `view` (the default): the panel sees the server's state and its
people, and changes nothing. To manage people from the page:

```bash title="On the server, as root"
quarantine panel access people
```

Then the page can add, invite and remove people, change their roles, and
switch [public sign-up](users/self-sign-up.md). Think before you allow it on
prod: whoever breaks into the panel could then give an account almost any
role on that server, such as the VPN's. `quarantine panel access view` takes
it back at once.

The server refuses these whatever the panel asks. Use the command line or the
Zitadel Console:

- giving or taking `panel:admin`, and removing someone who has it;
- removing a Zitadel admin, or inviting one again;
- removing someone who signed up through an app with its own Zitadel
  organization. The app holds their data, so it has to do that.

Each change is on the page under **History** for 12 months, and in the
server's own log, which the panel can't change:

```bash title="On the server, as root"
journalctl -t quarantine-panel --since today | grep 'panel change'
```

The agent sends names, states, versions, addresses and the use of memory
and disk. When someone opens **People**, it also sends the names, emails and
roles of the people on that page; the panel doesn't store them. It never sends
secrets, invite codes or logs.

## When something is wrong

| The page says | Do this |
|---|---|
| `dev is not reachable` | Its agent has not reported for 30 seconds. The apps may be fine. On that server, look at `docker logs quarantine-panel-agent` |
| `Waiting for dev` | It joined, but nothing came yet. Is `panel-agent` in its manifest and deployed? |
| `dev's status can't be read` | Run `quarantine status --json` on that server: it prints the reason. If it works, the platform there and the panel are too far apart: update the older one |
| `needs a newer platform` | That server's platform can't show people yet. [Update it](organizations/upgrade.md) |
| `The server didn't answer` | Its agent is older than 0.3.0 and never asks for work, or it stopped. On the server, look at `docker logs quarantine-panel-agent` |
| `can't tell whether this worked` | The server or its agent stopped in the middle. The page shows the person as they are now; do it again if it is missing |
| `no email went out` | The server has no mail server set up, or it refused. The account exists. Run the command the page shows |
| `You don't have access` | Grant the role (step 3), then sign in again |

To stop showing a server, run `quarantine panel leave <address>` on it, and
remove it on the panel's **Servers** page. If you can't reach the server
any more, removing it on the page is enough: its token stops working.

After a server is rebuilt, run `quarantine panel install` and join again.
The tokens in `/opt/quarantine/panel` are not part of the backup.
