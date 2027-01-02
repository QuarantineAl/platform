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
allow the panel to change those, to turn components on and off, and to add
[accounts for programs](#programs). Everything else
is still done with the commands on this site, and the page shows which one to
use.

There are two apps:

- `panel`, the page. It runs on **one** server of the organization: prod, if
  there is one.
- `panel-agent`, on **every** server that should be on the page, the
  panel's own included. It sends the server's state to the panel, and opens
  no port.

A server made with [`quarantine setup`](../cli/setup.md) has both already. Its
page also lists what is left to do: GitHub, email, backups and a second server.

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
   `secrets.sops.yaml` on the server. Commit that file if your `deploy.yml`
   doesn't do it; see [Secrets](secrets.md#committing-generated-secrets).

3. Give people the role. Nobody gets in without it:

   ```bash
   quarantine user grant ada@qualisoft.example panel panel:admin
   ```

4. Open `https://panel.<domain>`, sign in, and join the server as below.

The page shows the domain as the organization's name. To change that, set
`PANEL_ORG_TITLE` (and `PANEL_ORG_LOGO_URL`, an `https` address of a logo)
in `environments/<env>/settings.env`.

## Join a server

An empty server for dev is set up and joined in one go: see
[Add a dev server](../cli/setup.md#add-a-dev-server). This section is for a
server that runs the platform already.

On the panel, open **Servers** and press **Make a join code**. The code
works once, for 15 minutes. Then, on the server:

```bash title="On the server, as root"
quarantine panel join https://panel.qualisoft.example
```

It asks for the code. After about ten seconds the server is on the page.

A second server needs steps 1 and 2 above with `panel-agent` only, then its
own code. An environment named `prod` joins only the panel on its own
server: otherwise a break-in on another server could reach prod.

## Change components

Choose an app on the map to turn it on or off, or to change its version. The
page follows the change step by step, and when it fails it shows why, with
**Undo** and **Try again**. A change also fails when the app does not stay up.
Turning off keeps the data.

**Your own apps** can be turned off and on too, once they were deployed there.
Their version comes from their own deploys. While an app is off, its deploys
still build the new version, but don't start it. Turning it on runs the newest
one.

**Restart** restarts an app as it is, in a few seconds. It doesn't go through
git, needs no GitHub connection, and is in the history like every change. The
parts that everything depends on, such as Postgres and Traefik, can't be
restarted from the page.

You can also switch SigNoz and the VPN:

- **SigNoz** needs about 1.2 GB of memory. The page shows how much the server
  has free. While it is off, no logs and traces are kept, and its alerts are
  silent.
- **The VPN** can be turned on once it was installed: run `quarantine vpn
  install` on the server, as root. While it is off, nobody gets in through it.

### Settings

Some components have settings, for example how many connections Postgres
accepts, or the name of your organization on the panel. **Change settings**
opens a form. It checks each value, and says when saving restarts something and
who uses it. Afterwards you can undo it, and the history shows the old and the
new value.

### Secrets

An app can also list its secrets, such as a payment key. The page shows which
ones are set, never their value. **Replace** takes a new one: your browser
encrypts it for the server, and nothing in between can open it. You can undo it,
as long as the app's secrets didn't change again.

Only what the catalog lists can be changed here. To let people change something
of your own app, see [Let people change settings](apps/settings.md).

### How it works

The panel can't write to your repository. It starts a workflow there:

1. The server says whether it allows this.
2. GitHub's own machine changes the manifest or `settings.env` on `main`, after
   `quarantine check` accepts it.
3. The server deploys that commit, like after any merge. SigNoz and the VPN are
   then stopped, if you turned them off.
4. If the server made new passwords, GitHub's machine commits them,
   encrypted.

### Set it up

1. In your platform repository, make sure `deploy.yml` has the `secrets` job
   from [Deploy on every merge](organizations/by-hand.md#deploy-on-every-merge).
   Then add this file, with the same release as `core.version`, and merge it:

   ```yaml title=".github/workflows/change.yml"
   name: Change a component
   run-name: ${{ inputs.action }} ${{ inputs.app }} on ${{ inputs.environment }} (${{ inputs.change_id }})

   # The web panel starts this. By hand, change manifest.yaml instead.
   on:
     workflow_dispatch:
       inputs:
         environment: { type: string, required: true }
         action: { type: string, required: true }
         app: { type: string, required: true }
         version: { type: string, default: "" }
         expect: { type: string, default: "" }
         asked_at: { type: string, required: true }
         change_id: { type: string, required: true }
         data: { type: string, default: "" }

   permissions:
     contents: read

   jobs:
     change:
       permissions:
         contents: write
       uses: QuarantineAl/platform/.github/workflows/change-component.yml@v1.42.0
       with:
         environment: ${{ inputs.environment }}
         action: ${{ inputs.action }}
         app: ${{ inputs.app }}
         version: ${{ inputs.version }}
         expect: ${{ inputs.expect }}
         asked_at: ${{ inputs.asked_at }}
         change_id: ${{ inputs.change_id }}
         data: ${{ inputs.data }}
   ```

2. On the panel, open **Servers** and press **Connect GitHub**. You must be
   an owner of the organization on GitHub. GitHub creates an app that belongs
   to you, then asks where to install it: choose **only** your platform
   repository. The app may start and stop workflow runs and read their logs,
   and can't change files or read secrets.
3. On each server you want to change from the page:

   ```bash title="On the server, as root"
   quarantine panel access manage
   ```

Think before you do the last step on prod. Whoever breaks into the panel could
then turn apps off there, and deploy what is already merged.

On prod the page first lists everything that is merged and not deployed there,
because it goes along, and you type `prod` to start. To turn something off or
restart it there, you type its name.

These stay on the command line: the runner and the panel itself.

Each change uses one or two of your GitHub minutes, or none if you let
[your own servers](#write-to-git-from-your-own-servers) do it. If your `main` branch is
protected, let GitHub Actions push to it. To disconnect, use the **Servers**
page, then delete the app on GitHub.

### Write to git from your own servers

Two short jobs write to your repository: the one that changes the manifest and
the one that saves new passwords. They run on GitHub's machines, which cost
minutes when your repository is private. To run them on the server that
changes instead, add one line under `with:` in the `change` job of `change.yml`
and in the `secrets` job of `deploy.yml`:

```yaml
      writes-on-server: true
```

Know what you give up. These jobs hold a token that can write to the
repository for as long as they run. Someone who has broken into one of your
servers could take it, and then change what your other servers run at their
next deploy. On GitHub's machines they can't.

## Move the panel to another server

Say you began on dev and now have a prod. A server can report to two panels
at once, so nothing goes dark:

1. Turn the panel on on prod, and join prod to it.
2. Join dev to it too.
3. On dev, run `quarantine panel leave https://panel.dev.qualisoft.example`,
   then `quarantine app remove panel`, commit, and deploy.

## Programs

A program that calls one of your apps by itself, such as a nightly report,
needs an account too: a [machine user](users/machine-users.md). The page
**Programs** lists them, and there you can add one, change its roles, and
remove it. This needs the level `manage` and the
[GitHub connection](#set-it-up).

To add one, choose its name, its first role, and who uses it:

- **An app on this server.** It gets the name and the password as
  `MACHINE_CLIENT_ID_<NAME>` and `MACHINE_CLIENT_SECRET_<NAME>`, and restarts.
- **A program somewhere else.** Read the password on the server, as root, with
  `quarantine machine show <name>`.

The server makes the password and encrypts it before it leaves. Neither the
panel nor the page ever has it. If saving it in git fails, the account exists
without a password anyone knows: press **Try again**, or remove it and add it
again.

The accounts that the platform itself uses, and those with rights in Zitadel,
are on the list but can't be changed there.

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

To turn apps on and off and manage [programs](#programs) as well, use
`manage`; see [Change components](#change-components).

With either, the page can add, invite and remove people, change their roles, and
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
| `connect GitHub` | See [Change components](#change-components) |
| `Waiting for dev's runner` | The server's CI runner is busy or off. After 15 minutes the change is dropped |
| `Password not saved` | The program's account exists, but this server doesn't have its password. If nobody else has it, remove the program and add it again |
| `The deploy failed` | For example, the app does not stay up. The server runs what it ran before, but git has the change. Press **Undo**. If the reason was on the server, such as a full disk, fix it and press **Try again**. If you fixed it with a merge, deploy again instead: **Try again** repeats the old commit |
| `Not saved in git`, without a log | GitHub did not start its machine. The run on GitHub says why. For a private repository it is often the month's free minutes or a failed payment: see **Billing** in your organization's settings, or [use your own servers](#write-to-git-from-your-own-servers) |
| `still runs` | It is off in git, but the last step failed. Press **Try again**, or run [`quarantine component stop`](../cli/component.md) on the server |
| `could not write to the repository` | `main` is protected: let GitHub Actions push to it |
| `You don't have access` | Grant the role (step 3), then sign in again |

To stop showing a server, run `quarantine panel leave <address>` on it, and
remove it on the panel's **Servers** page. If you can't reach the server
any more, removing it on the page is enough: its token stops working.

After a server is rebuilt, run `quarantine panel install` and join again.
The tokens in `/opt/quarantine/panel` are not part of the backup.
