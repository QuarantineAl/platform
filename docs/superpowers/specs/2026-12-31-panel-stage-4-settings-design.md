# Panel stage 4: settings, secrets, machine users, SigNoz and the VPN

Date: 2026-12-31. Status: waiting for the owner's approval; nothing is built.
Part of [the panel's design](2026-12-30-panel-design.md). It uses the way into
git from [stage 3](2026-12-30-panel-stage-3-components-design.md), and all of
that stage's rules apply here too.

## Why

After stage 3 the page turns apps on and off. Four things still need the
command line and a pull request: SigNoz and the VPN, a setting such as
Postgres's connection limit, a new API key for an app, and an account for a
program. After this stage they are forms and buttons.

## What you can do

- Turn SigNoz on and off, and the VPN once it is installed.
- Change the settings that an app or a platform service declares.
- Give an app a new value for a secret. Nobody can read the old one back.
- Add and remove machine users, and give and take their roles.
- See each change in the history, and undo a setting or a secret.

```text
┌ Postgres ─────────────────────── ✕ ┐   ┌ Billing ──────────────────────── ✕ ┐
│ ● Running                          │   │ ● Running                          │
│                                    │   │                                    │
│ Settings on dev                    │   │ Secrets on dev                     │
│                                    │   │                                    │
│ Connections, all apps together     │   │ Payment key       set   [Replace]  │
│ [ 150        ]  default 100        │   │ Mail password     set   [Replace]  │
│                                    │   │ Text message key  not set   [Set]  │
│ Memory limit                       │   │                                    │
│ [ 1g         ]  the default        │   │ Saved values can't be shown.       │
│                                    │   │                                    │
│ ▲ Saving restarts Postgres. Every  │   │                                    │
│   app loses its database for a few │   │                                    │
│   seconds.                         │   │                                    │
│ [ Save and deploy ]                │   │                                    │
└────────────────────────────────────┘   └────────────────────────────────────┘
```

## Not in this stage

- **The platform's own tokens:** Cloudflare, GitHub runner, image registry. A
  wrong runner token stops deploys, so the page could not repair its own
  mistake. A wrong Cloudflare token shows weeks later, when certificates end.
- **Generated passwords**, such as an app's database password. Changing one
  takes a change in the database at the same moment.
- **Settings that can lock you out:** ports, the VPN's network, runner groups.
- **Installing the VPN.** It adds system packages, opens a port, and often
  needs a change in your router. The page shows the command, and has the
  switch once that is done.
- VPN profiles: they stay in `vpn-ui`, linked from the node.
- Settings that nobody declared. The page doesn't show them.

## Settings

A catalog entry gets an optional list, and so does a platform service in
`components.yaml`. Your own apps can have one in `catalog.org.yaml`:

```yaml
settings:
  - env: BILLING_DAILY_LIMIT
    title: Invoices a day
    help: More than this wait until tomorrow.
    type: number          # text, number, size, choice, switch or secret
    default: 100
    min: 1
    max: 10000
```

- The page can change what is declared, and nothing else. So the catalog, which
  only changes through a pull request, decides how far the page reaches.
- Values are saved to `environments/<env>/settings.env`. "Back to the default"
  removes the line.
- Several fields of one component are saved together, with one deploy.
- `restarts: true` makes the page say who is interrupted before you save.
- The page reads the values when you open the component. The panel doesn't
  keep them, except old and new value of a change, in the history.
- Your own apps have settings here too, although stage 3 can't switch them:
  their deploys don't touch `settings.env`.

First list for the platform: Postgres (connections, connections for one app,
memory, cache, longest statement), Traefik (memory, log level), Zitadel
(memory of its two parts) and the panel (name, logo).

**Text can't contain `$`, quotes, a backslash, `#` or a line break.** Docker
Compose fills in `${…}` in a settings file. Tried on 31 December: a title set
to `${SOME_PASSWORD}` came out as the password. Without this rule, anyone on
the page could show any secret.

## Secrets

A setting with `type: secret` is saved to the app's own encrypted file,
`environments/<env>/apps/<app>.sops.env`. How the value gets there:

| Way | For | Against |
|---|---|---|
| The panel passes the value on | simple | the value is in the panel's memory, and easily in a log, its database or a backup |
| Secrets stay in the CLI | nothing new to protect | the most common reason to open SSH remains |
| **The browser encrypts it for the server** (recommended) | the panel, its database and GitHub only ever hold something they can't open | one small library in the page |

```text
 page     encrypts the value with the server's public key
 panel    passes it on, can't read it
 GitHub   change.yml:
   allow    on the server: opens it, checks what it is for
   prepare  on the server: puts it into main's copy of the app's file, encrypted
   write    checks that only this one line changed, and commits
   deploy   as today; the app restarts with the new value
```

- The app, the secret's name, the server and the time are encrypted together
  with the value. So it can't be used for another app or server, or again
  after 15 minutes.
- `write` accepts a file only when every value in it is encrypted, for the same
  keys as before, and no other line changed. Tried on 31 December: SOPS leaves
  the other lines exactly as they are.
- The page says "set" or "not set", and when it was last changed from here.
  No operation returns a value.
- Undo puts the previous encrypted file back from git, as long as nothing else
  changed in it since.
- **After replacing a leaked key, cancel the old one where it was made.** The
  old value stays in git, encrypted. The page says so after saving.

What this can't do: someone who takes over the panel's own code can send you a
page that copies what you type. It protects what is stored and passed on.

## SigNoz and the VPN

Both are a line in the server's `manifest.yaml`, `observability` and `vpn`.
Today, setting one to `false` stops nothing, so that a routine deploy never
ends a search for an error. That stays. Only a change from the page adds a
last step:

```text
 Turn off SigNoz on dev
 ✓ dev agrees
 ✓ Saved in git
 ✓ Deployed
 ◌ Stopping it
```

- A new command, `quarantine component stop signoz|vpn`, does that step. It
  refuses while the server's manifest still says `true`.
- **Data stays:** SigNoz's logs and dashboards, the VPN's profiles.
- Before SigNoz goes on, the page shows the memory that is free. SigNoz uses
  about 1.2 GB on our dev. If less than 2 GB is free, it warns.
- Turning SigNoz off warns that apps lose logs and traces until it is back, and
  that alerts stop.
- Turning the VPN off needs its name typed: everyone connected drops out.
- Traefik's access logs in SigNoz (`traefik_logs`) are a setting of SigNoz.

## Machine users

A new tab, "Programs", next to People. For each: its name, its roles, and
whether its password is saved.

- **Add:** a name, one role in one app, and which of your apps uses it. The
  server makes the password and puts it into that app's encrypted file, as
  `quarantine machine onboard --deliver-to` does. It goes through the same
  four steps as a secret, so the server's files never differ from git.
- **For a program somewhere else**, such as an n8n workflow, the page
  can't show the password: no secret ever appears in the browser. It shows the
  command that prints it, `quarantine machine show <name>`.
- **Roles** are given and taken at once, as for people.
- **Remove** needs the name typed. Whatever uses it stops working at once.
- The platform's own accounts are listed and locked: `quarantine-provisioner`,
  `login-client`, and any with rights in Zitadel itself.
- A machine user can't get `panel:admin`.

## Rules

On top of those from stage 3, checked on the server:

1. Every change here needs the level `manage`.
2. A value must fit what its setting declares, on the server too.
3. A setting that is not declared, or that the platform sets itself, is refused.
4. No secret is in a log, in a workflow's inputs, in the panel's database or in
   the history, except encrypted for the server.
5. Prod needs `prod` typed, after the list of all that the deploy brings.

**What a stolen panel key could do now, beyond stage 3:** change declared
settings, overwrite declared secrets, and switch SigNoz and the VPN. It could
still read none. The worst case is a setting that says where an app sends a
password, such as a mail server's address: pointed elsewhere, the app hands
the password over. So the guide says not to declare such an address.

## When something goes wrong

| What | What the page shows |
|---|---|
| The value doesn't fit | next to the field, before anything starts |
| The app doesn't stay up with it | the reason from its log, and **Undo** |
| Someone changed the same file meanwhile | nothing is saved; **Try again** starts from the new file |
| The app needs the secret but doesn't load its file | the server refuses, and names the lines the app's compose file lacks |
| Stopping SigNoz fails | it is off in git and still runs, with **Try again** for that step |
| Postgres doesn't come back | the panel needs it too. The deploy puts the server back by itself, and the page continues after that |

The last case is why Postgres's memory has a lowest value of 512 MB.

## What gets built, in this order

Each part is a release of its own, first on dev.

| # | Part | Why there |
|---|---|---|
| 1 | SigNoz and VPN switches | smallest; adds the "stop" step |
| 2 | Settings | adds the declarations and the forms |
| 3 | Secrets | adds encryption in the page and the `prepare` step |
| 4 | Machine users | uses the `prepare` step |

`change.yml` in the organization's repository gets new inputs, once, with
part 1. They are made to be enough for all four.

## Done when

On dev, from the page only:

- SigNoz is turned off, its containers are gone, and it comes back with
  yesterday's logs;
- a Postgres setting is changed, is active, and is put back;
- an app gets a new secret and uses it, and the value is found nowhere in the
  workflow's log, the panel's database, the panel's log or plain in git;
- a value with `${…}`, a setting nobody declared, and a secret sent a second
  time or for another app are refused by the server;
- a machine user made here gets a token from Zitadel, and none after it was
  removed;
- the deploy after each of these runs without a manual step.

## To find out while planning

- Whether `age-encryption`, the library by the author of `age` (BSD licence,
  about 100 KB before the page is packed), encrypts in the browser what the
  server's `age` opens.

## Calls made while writing (the owner can overrule any)

- Platform tokens and the VPN's installation stay in the CLI.
- A machine user's password is never shown, also not once.
- The page shows only declared settings. Ours for our own apps are declared by
  us, one app at a time.
- Turning SigNoz off stops it at once, instead of asking a second time.
- No second admin role: `panel:admin` covers all of this.
