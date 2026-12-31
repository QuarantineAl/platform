# The panel: one web page to run an organization's platform

Date: 2026-12-30. Status: approved by the owner on 2026-12-30. Stage 1 is built:
since 2026-12-30 a panel on a prod server shows both prod and dev, and prod
refuses to join a panel on dev.

## Why

Running a platform today means knowing the `quarantine` CLI, SSH, the
organization's git repository, GitHub Actions and the Zitadel Console. The
owner knows them all and still wants one place. Other organizations are
going to use the platform, and the panel is meant to be **the entry point
for each of them**.

In the owner's words: configure everything related to the platform in one
web app, the way the CLI does now; add users, machines and apps; see every
component as a node or rectangle to enable, disable or configure; modern,
with beautiful animation.

**Who uses it.** First the owner, then the platform admins of each
organization. Not the staff who only open apps.

## Goals

- One address per organization, covering all of its servers.
- Every component is visible, with its real state, on every server.
- What an admin does weekly with the CLI can be done here.
- A new organization runs one install command, and the panel guides the
  rest (last stage).

## Non-goals

- Replacing the CLI. It stays complete and works when the panel is down.
- A page hosted by us that manages several organizations.
- An app launcher for all staff. Possible later.
- Creating servers. "Machine" here means what the CLI means: a machine
  user, an account for a program.
- Replacing SigNoz, Uptime Kuma or Portainer. The panel links to them.
- Phones as a main target. Pages must be usable on one, nothing more.

## Anti-goals (it has failed if any of these happen)

- A change made here blocks the next deploy, or is undone by it.
- The panel shows a component as running or saved when it is not.
- A break-in on dev reaches prod.
- Someone without the admin role sees or changes anything.
- A secret appears in the browser, a log, or git in plain text.

## Approaches

1. **One panel per organization, a small agent on each server (the owner's
   choice, 2026-12-30).** One address and a full view. Costs an agent and a
   connection between servers.
2. **One panel per server**, like `vpn-ui`. Least to build, but separate
   addresses and logins, and no view of the organization: a weak entry
   point.
3. **One panel hosted by us for everyone.** Easiest sign-up, but one
   break-in reaches every customer, and the platform's promise is servers
   you own.

## How it fits together

```text
 browser ── Traefik ── oauth2-proxy ── panel ──── GitHub (stage 3)
                                        │  └───── Postgres
              agents call the panel;    │
              it never calls them       │
                  ┌─────────────────────┴───────┐
        prod: panel-agent              dev: panel-agent
                  │ unix socket                 │ unix socket
        `quarantine panel api`         `quarantine panel api`
```

**panel** (container). The web page, its database, and later the GitHub
connection. Runs on one server per organization, at `panel.<domain>`.

**panel-agent** (container, one per server, the panel's own included). Only
carries messages. It has no Docker socket, no keys of the platform and no
published port. It uses the same image as the panel with another `ROLE`,
as `notify` does.

**`quarantine panel api`** (on the host, root). Bash in the core, started by
a systemd socket for each request, exactly like `quarantine vpn api`: one
JSON line in, one JSON line out. It holds the fixed list of operations. This
is the security boundary: whoever takes over the panel or the agent can do
only what is on this list.

### Rules

- **Where the panel runs:** on prod if the organization has a prod. An
  organization with one server uses that one. `quarantine panel join` on an
  environment named `prod` refuses a panel on another server. So dev can
  never control prod.
- **A server can join more than one panel.** The agent keeps a list, one
  token each. This lets a new panel version run on dev, showing dev only,
  while the real one runs on prod. It is also how a panel moves, for example
  when an organization that began with dev adds prod: start the new panel,
  join the servers to it, then leave the old one. The audit log and the
  GitHub connection do not move with it.
- **The server decides what is allowed.** Each server stores its own level,
  `view` or `manage`, set only on that server with
  `quarantine panel access view|manage`. Default `view`. With `view`, the
  host refuses every changing operation, whatever the panel asks.
- **Two sources of truth, both existing.** Git for what runs, Zitadel for
  people and roles. The panel's database holds only its own things: joined
  servers, last known status, change jobs, the GitHub connection and the
  audit log. Losing it loses no platform configuration.
- **What an agent sends is data, not trusted.** It is checked against a
  schema and always shown as text.

### Agent and panel

- The agent only makes HTTPS requests to the panel: it posts status, and it
  holds one request open to receive the next operation. No WebSocket, and no
  open port on the server.
- Joining: the panel shows a one-time code (valid 15 minutes). On the server,
  `quarantine panel join https://panel.<domain>` asks for it. The agent
  exchanges it for its own token. The panel stores only the token's hash. The
  token identifies one server and can be revoked in the panel.
- The agent's path on the panel's host skips the login proxy, and accepts
  nothing but a join code or an agent token. The panel's own agent joins the
  same way, over the server's internal Docker network.
- From stage 2 on (stage 1 only reports status): every operation has an id and a deadline. The host remembers finished ids
  for a day, so a repeated request returns the first answer instead of
  running twice.
- No contact for 30 seconds: the server is shown as "not reachable since …"
  and its nodes keep their last state, greyed.

### Signing in

Catalog entry `panel`: `needs_oidc: true`, `needs_db: true`, one role,
`panel:admin`. As `notify-admin` does, the panel checks the login token and
the role itself on every request instead of trusting a header. Sessions last
12 hours.

The admin role is that of the Zitadel on the panel's server. It covers all
joined servers.

### What the core adds to the catalog

Optional fields, so older catalogs still work: `title`, `summary`,
`category`, and later `settings` (stage 4). Connections between nodes come
from the existing `needs_db`, `needs_oidc` and `needs_bucket`. The built-in
services (Traefik, Postgres, Zitadel, SigNoz, the runner, the VPN) get
entries in a separate core file, so `quarantine app add` does not offer them.

## The stages

Each stage is useful alone, and gets its own plan and release.

| # | Stage | You can then |
|---|---|---|
| 1 | Live map | see every component on every server; changes nothing |
| 2 | People | add, invite and remove users, give and take roles |
| 3 | Components | switch apps on and off, change versions, through GitHub |
| 4 | Settings | edit settings and secrets, machine users, SigNoz, VPN |
| 5 | First setup | take a new organization from install to running |

**Stage 1 is what gets planned after this document is approved.** Stages 2
to 5 are described far enough to show that stage 1 leads to them. Each gets a
short design of its own before it is planned.

## Stage 1: the live map

### Home

```text
┌──────────────────────────────────────────────────────────────────────┐
│ ◉ QualiSoft            [ prod ● ]  [ dev ● ]            alice ▾      │
├──────────────────────────────────────────────────────────────────────┤
│ prod.  14 running, 1 needs attention.   Memory 61%   Disk 48%        │
│                                                                      │
│  ENTRY            APPS                          SHARED SERVICES      │
│ ┌───────────┐   ┌────────────┐ ┌────────────┐   ┌────────────┐       │
│ │ Traefik   │───│ Billing    │ │ n8n        │───│ Postgres   │       │
│ │ ● running │   │ ● running  │ │ ● running  │   │ ● running  │       │
│ │ always on │   └────────────┘ └────────────┘   │ always on  │       │
│ └───────────┘   ┌────────────┐ ┌────────────┐   └────────────┘       │
│                 │ Uptime Kuma│ │ Vaultwarden│   ┌────────────┐       │
│                 │ ▲ unhealthy│ │ ● running  │───│ Zitadel    │       │
│                 └────────────┘ └────────────┘   └────────────┘       │
│                                                 ┌────────────┐       │
│  OFF, AVAILABLE                                 │ SigNoz     │       │
│  ┌ Listmonk ┐ ┌ SearXNG ┐ ┌ Portainer ┐         │ ○ off      │       │
│                                                 └────────────┘       │
└──────────────────────────────────────────────────────────────────────┘
```

Choosing a node opens a side panel. The map stays in view:

```text
┌ Uptime Kuma ─────────────────── ✕ ┐
│ ▲ Unhealthy for 12 min            │
│ Checks that your sites are up.    │
│                                   │
│ Open       status.qualisoft…  ↗   │
│ Version    the platform's default │
│ Needs      Zitadel                │
│ Containers uptime-kuma   ▲        │
│            oauth2-proxy  ●        │
│                                   │
│ Do it with the CLI                │
│ quarantine app remove uptime-kuma │
└───────────────────────────────────┘
```

- Until stage 3, the side panel shows the CLI command for each change, so
  the page is useful before it can act.
- Lines are drawn for the node you point at or select, not all at once. With
  20 apps, every line together is unreadable.
- The same content is available as a plain table, for keyboards, screen
  readers and quick searching.

### States

Compared from two facts: what the manifest wants, and what Docker reports.

| Wanted | Real | Shown |
|---|---|---|
| on | all containers running and healthy, or with no health check | running |
| on | any container starting | starting |
| on | any container unhealthy, restarting or stopped, except as below | needs attention |
| on | one of its containers is missing | needs attention |
| on | no containers | not started |
| off | containers running | running, not in the configuration |
| off | none | off |

"Starting" is shown only while nothing else in the app needs attention.

Three cases need their own rule:

- **Containers that finish.** One that exited with code 0 and is not set to
  restart after that (`restart: "no"` or `on-failure`) is done, not stopped.
  SigNoz has two of these.
- **The CI runner** exits after every job and starts again. It needs
  attention only after 2 minutes without a running container.
- **The VPN** is a network interface on the host plus a container. It is
  running only when both are up. One without the other needs attention.

Docker does not report since when something is unhealthy. The panel records
each change it sees, and shows no time when it did not see the change.

### Look and motion

- Built with the toolkit, like `vpn-ui`: its tokens, light and dark. The
  organization's name is a new optional setting, `PANEL_ORG_TITLE`, and
  otherwise the panel's domain (`ORG_NAME` is the GitHub login, for the
  runners). Its logo is optional.
- Motion shows change: a node settles into its new state, the side panel
  slides from the node, switching servers moves nodes to their new places.
  Healthy nodes do not pulse, so the one that needs attention stands out.
  With "reduce motion" on, changes are instant.
- The positions are laid out by the page, not dragged by hand.
- **A clickable mock-up of this page, with invented data, is made and
  approved before the real page is built.** The look is the owner's decision
  and text sketches cannot settle it.
- **Decided on 2026-12-30** from the mock-up
  (`2026-12-30-panel-mockup.html`): the owner approved this direction as the
  starting point.
  - The server is drawn as the brand's sealed box, with Traefik in its one
    opening. Apps and tools are inside, shared services on the right, and
    components that are off sit in dashed boxes at the bottom.
  - Lines run at right angles through the gaps, for the chosen node only.
    Small dots move along them only to components that are running.
  - Details open beside the map on wide screens and over it on narrow ones.
    On phones the lines are left out, and the details list the connections.
  - **More animation is wanted, later.** It is a pass of its own after the
    first real page works. Until then the mock-up's motion is the target.

### What the core needs for stage 1

- `quarantine status --json`: environment, domain, core version, deployed
  organization commit, each catalog component with wanted state, version,
  address, the services it should have, and its containers (service, state,
  health, exit code, start time),
  whether the VPN interface is up, and the host's memory and disk use.
  Stopped containers are included, which the text command leaves out today.
  No environment variables and no secrets.
- `quarantine panel install | join | leave | access | api`, plus the systemd
  units. `install` and `join` are run once per server, as root.
- `api` has one operation in this stage: `status`.
- Catalog entries: `panel` and `panel-agent`. The agent's token lives in
  `/opt/quarantine/panel/`, outside git, so joining leaves the checkout
  clean. It is left out of backups: a rebuilt server joins again.
- The first deploy of `panel` writes generated secrets on the server, which
  must be committed by hand as for every app today.

The agent asks the host for status every 10 seconds, and the page updates
without a reload.

### Stage 1 is done when

- the owner's dev and prod both appear on one page, and match
  `docker ps -a` on each server, with SigNoz shown as running;
- stopping a container shows on the page within 20 seconds;
- a server whose agent is stopped is shown as not reachable, not as healthy;
- someone without `panel:admin` gets a "no access" page, and an agent's
  token opens nothing but the agent's path;
- `quarantine panel join` on prod refuses a panel on dev;
- the panel, its agent and database use under 400 MB on the panel's server
  (Postgres is already there).

## Stage 2: people (built 2026-12-30)

Its own design: [people](2026-12-30-panel-stage-2-people-design.md), approved on
2026-12-30. Where the two differ, that one is newer.

Users, invitations and roles per app, for the chosen server: dev and prod
have different users, and the page says which it is showing. Uses the CLI's
existing `user` commands through new host operations. Immediate, no git.
Removing a user, and turning on public sign-up on prod, need typed
confirmation. An admin cannot remove their own admin role here.

Every change is written to the audit log: who, what, which server, when,
result. The host logs it too, so the panel cannot hide what it did.

## Stage 3: components, through git

Switching on Uptime Kuma, as the page shows it:

```text
 Turn on Uptime Kuma on dev
 ✓ Change prepared      environments/dev/manifest.yaml, 1 line
 ✓ Checks passed        pull request 41
 ✓ Merged
 ◌ Deploying            starting containers …
 ○ Saving new secrets
```

- **GitHub:** a GitHub App that each organization owns, created from the
  panel with GitHub's app-manifest flow, installed on the platform
  repository only. Permissions: contents, pull requests and actions (write),
  checks (read). Its key is stored encrypted in the panel's database.
- **Not** the `workflows` permission. So taking a new core release, which
  changes `deploy.yml`, stays a laptop command. The panel says when one is
  available.
- **Dev:** the panel opens the pull request, waits for its checks, and
  merges. It waits itself, because branch rules are not enforced on
  private repositories on GitHub's free plan.
- **Prod:** merging does not deploy prod. A prod deploy ships everything
  merged since the last one, not only this change. The page lists all of it,
  and the admin types `prod` to go on.
- Some organizations deploy a server only by hand. The panel looks for the
  run its merge started, and starts one itself when there is none.
- **New secrets.** Starting an app can write generated secrets to the
  server's checkout, and the next deploy then refuses to run. The panel
  finishes the job: it fetches the changed encrypted files, commits them
  through a second pull request, and has the server take the merged copy.
  The host sends only files under `environments/<env>/` and `.sops.yaml`,
  and only secrets files that are encrypted. It replaces its own copy only
  when main's is identical. That merge is marked `[skip ci]`, so no deploy
  starts before the server is in step.
- **A failed deploy** stays visible with its log and the choice to undo,
  which is another pull request. Jobs are stored, so one continues after the
  panel itself is restarted by the deploy.
- One change at a time per server.
- **Always on:** Traefik, Postgres, Zitadel, and the runner, since the panel
  deploys through it. Garage is locked while an app needs a bucket. The page
  says why.
- Switching off keeps the data, and says so. Deleting data stays in the CLI.

## Stage 4: settings and secrets

Its own design, approved on 2026-12-31:
[settings, secrets, machine users, SigNoz and the VPN](2026-12-31-panel-stage-4-settings-design.md).
Where the two differ, that one is newer.

- Catalog entries declare their settings (variable, label, type, default,
  help), and the page builds the form. Saved to `settings.env`, through git.
- Secrets can be replaced but never read back. The host encrypts them, so
  the panel passes a value on without storing or logging it.
- Machine users. Creating one writes a secret to git, so it uses the
  stage 3 path.
- SigNoz, and the VPN's on/off switch. Today turning SigNoz off does not
  stop it, on purpose, and turning the VPN off removes its container but
  leaves the network interface up. The panel does both steps, "remove from
  the configuration" and "stop now", and shows them as two. The core gets an
  explicit stop command for SigNoz; `quarantine vpn down` exists. Turning the
  VPN on also runs `quarantine vpn install`.
- VPN profiles stay in `vpn-ui`, linked from the node.

## Stage 5: first setup

```bash
curl … install.sh | bash      # the one command, on the new server
```

It ends with a link and a one-time code for a setup page, which then walks
through: domain and Cloudflare token, GitHub, the age key backup (it does not
go on until the key is confirmed saved), email, first components, and later a
second server. This needs a page that works before DNS, certificates and
Zitadel exist, which is the hard part and why it comes last.

## Stays in the CLI

`destroy`, restoring backups, deleting data, core upgrades, moving to the
pinned layout, `host setup`, and `panel access`.

## Constraints

- Core is bash and builds no images. The panel is its own public repository,
  `QuarantineAl/panel`, with a public image that the catalog pins.
- Only the pinned layout is supported.
- An older core on one server must not break the page: the agent reports the
  core version and the operations it has, and the page offers only those.
- The engineering standards apply (`QuarantineAl/engineering-standards`).
- Next.js, React and the toolkit, as in `vpn-ui`, plus Postgres. No app of
  ours combines Next.js, a database and a `ROLE` switch yet, so the plan must
  allow time for that. `notify` (NestJS) is the example for checking logins,
  encrypting stored keys and running one image in several roles. One copy of
  the panel runs, so it needs no queue or Redis.

## Risks

| Risk | What limits it |
|---|---|
| The panel is broken into | fixed operations on the host, `view` by default, own role, prod confirmation, audit on the host too |
| The panel is down | nothing depends on it; the CLI does everything |
| It falls behind the CLI | host operations call the same functions the CLI does |
| It becomes too big to finish | five stages, each useful alone |

## Calls made while writing (the owner can overrule any)

- The panel is view-only on a server until `quarantine panel access manage`
  is run there.
- Order of the stages: people before components, since it needs no GitHub.
- Core upgrades stay on a laptop, so the GitHub App never edits workflows.
- On dev the panel merges its own pull requests once checks pass.
- First setup comes last, although it matters most to new organizations.

## Left to the builder

Table layouts, JSON field names, retry times, component structure, whether
the map uses a library, how the page receives updates, exact wording.
