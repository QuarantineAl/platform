---
title: The panel
description: Turn on the web page that shows every server of an organization, and let servers report to it.
sidebar:
  order: 17
---

The panel is one web page for a whole organization. It draws each server as
a map: what runs on it, what needs attention, and what is off. It follows
the servers by itself, within about 15 seconds.

It only looks. Changes are still made with the commands on this site, and
the page shows which one to use for each component.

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

It prints `view` (the default): the panel sees the state. `manage` will let
it make changes; no panel can do that yet, so leave it on `view`.

The agent sends names, states, versions, addresses and the use of memory
and disk. It never sends secrets or logs.

## When something is wrong

| The page says | Do this |
|---|---|
| `dev is not reachable` | Its agent has not reported for 30 seconds. The apps may be fine. On that server, look at `docker logs quarantine-panel-agent` |
| `Waiting for dev` | It joined, but nothing came yet. Is `panel-agent` in its manifest and deployed? |
| `dev's status can't be read` | Run `quarantine status --json` on that server: it prints the reason. If it works, the platform there and the panel are too far apart: update the older one |
| `You don't have access` | Grant the role (step 3), then sign in again |

To stop showing a server, run `quarantine panel leave <address>` on it, and
remove it on the panel's **Servers** page. If you can't reach the server
any more, removing it on the page is enough: its token stops working.

After a server is rebuilt, run `quarantine panel install` and join again.
The tokens in `/opt/quarantine/panel` are not part of the backup.
