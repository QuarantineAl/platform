# quarantine

`quarantine` is a self-hosted platform bootstrapper: a CLI plus a Docker
Compose graph that stands up TLS-terminated edge routing, OIDC identity,
shared Postgres, and observability on a single host, then reconciles a
catalog of apps on top of it. It is **not** a Kubernetes/Helm tool and
**not** a PaaS — there is no scheduler, no multi-node orchestration, no
managed control plane. Everything runs as Docker Compose projects on the
host(s) you point it at, driven by one `quarantine.yaml` config file and a
per-environment `manifest.yaml`. If you want Kubernetes, this isn't it.

## How it fits together

This repository is the public **core**: the CLI, the shared services and
the shared apps. An organization does not run it as it is. It keeps its own
private repository with its environments, apps and encrypted secrets, and
that repository names one core release to run.

```text
QuarantineAl/platform (public core, this repository)
  │  each release is a git tag, such as v1.8.0
  ▼
QualiSoft/platform (your private repository)
  only your files: environments/, apps, secrets,
  and quarantine.yaml, which pins one core release
  │  each server clones it with a read-only deploy key,
  │  then fetches the release it pins
  ▼
dev server (dev.qualisoft.example)    prod server (qualisoft.example)
```

This is the **pinned layout**, and the one to use for a new organization
(platform 1.8.0 and newer). See
[Pin a platform release](docs/site/guides/organizations/pinned.md).

The older **fork layout** still works until platform 2.0.0: your repository
is a copy of a core release plus your own files, and you merge each new
release into it. A server on it can move to the pinned layout with
[`quarantine migrate-to-pinned`](docs/site/cli/migrate-to-pinned.md).

`QualiSoft` is the made-up company the guides use; put your own names in
its place.

## Start here

[Use the platform for your organization](docs/site/guides/organizations/start.md)
is the short way: one command on an empty server, then a web page. It is new
and not complete yet, so for servers you need today follow
[Set up by hand](docs/site/guides/organizations/by-hand.md). You need a GitHub
organization, a Debian or Ubuntu server, and a domain whose DNS is on
Cloudflare.

To try the core alone on a fresh server:

```bash
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh | sudo bash
```

This installs the core by itself, from this public repository. An
organization installs its own private repository instead, as the
[guide](docs/site/guides/organizations/by-hand.md) shows. Then, as root:
`quarantine init` (asks for the domain, the environment name, an admin
email and a Cloudflare API token) and `quarantine start`.

The rest of the docs start at [docs/site/index.md](docs/site/index.md).

## What comes up by default

Every `quarantine start` brings up this stack, whichever apps are in the
manifest:

| Service | Role |
|---|---|
| Traefik v3.8.0 | HTTPS and routing; certificates through Cloudflare's DNS-01 challenge |
| Postgres 17.10-alpine | Shared database: one database and role per app that asks for one |
| Zitadel v4.16.1 (`zitadel-api` and `zitadel-login`) | Sign-in (OIDC) for the platform's own tools and for every app with `needs_oidc: true` |

Off unless you turn them on:

- **Observability** (SigNoz and an OpenTelemetry collector): set
  `observability: true` in the environment's `manifest.yaml`.
- **GitHub Actions runners**: `quarantine runner configure`.
- **A WireGuard VPN** for laptops and phones: set `vpn: true` in the
  manifest, then `quarantine vpn install` once per server. Add the `vpn-ui`
  app for a web page to make and revoke profiles. See the
  [VPN guide](docs/site/guides/vpn.md).
- **The panel**, a web page that shows every server of the organization and
  what runs on it, and manages its people and apps: apps `panel` and
  `panel-agent`. See
  [The panel](docs/site/guides/panel.md).
- **Shared apps** from [`catalog.yaml`](catalog.yaml), each added with
  `quarantine app add <name>`: Uptime Kuma, Vaultwarden, n8n, Listmonk
  (newsletters and campaigns), notify (notifications for your own apps;
  see [Notifications](docs/site/guides/apps/notifications.md)), Portainer, SearXNG, Garage (S3 file storage)
  and its web UI, Garage UI, and VPN UI (the VPN's web page).
- **Your own apps**, listed in your repository's `catalog.org.yaml`; see
  [Add an app](docs/site/guides/apps/add-an-app.md).

`infra/data/redis/` (Valkey) is there for apps that will need it, but
nothing starts it today.

## Command reference

Run `quarantine help` for every option. Each command is described in the
[CLI reference](docs/site/cli/index.md).

| Command | What it does |
|---|---|
| `quarantine init` | One-time setup of an environment on this server |
| `quarantine start` | Bring the environment to the state its files describe; safe to run again |
| `quarantine status` | Show the environment's containers |
| `quarantine app add` / `app remove` | Turn an app from the catalog on or off in this environment |
| `quarantine app ...` | Also: OIDC redirect URIs and roles of an app's sign-in |
| `quarantine user ...` | People in Zitadel: add, invite, grant and revoke roles |
| `quarantine machine ...` | Service accounts in Zitadel, for automation |
| `quarantine signup` | Turn self sign-up on or off |
| `quarantine backup ...` | Set up, run, check and restore backups |
| `quarantine vpn ...` | Install the VPN, add, list and remove device profiles, bring it up or down |
| `quarantine panel ...` | Let the web panel show this server: install, join, leave |
| `quarantine runner configure` | Set up the GitHub Actions runners |
| `quarantine repo use-deploy-key` | Read a private repository with a deploy key |
| `quarantine version` | Print the platform version, then the checkout's git version |
| `quarantine deploy` | Pinned layout: bring your repository to `main`, fetch the release it pins, check, start, then switch to that release |
| `quarantine app deploy` | Start one app at a new build (used by an app's deploy workflow) |
| `quarantine sandbox up` / `sandbox down` | Start or remove a pull request's preview of an app |
| `quarantine migrate-to-pinned` | Move a server once from the fork layout to the pinned layout |
| `quarantine upgrade` | Fork layout only: pull `main` (fast-forward only), then `start` |
| `quarantine core update` | Fork layout, on a laptop: merge a new release into your repository |
| `quarantine check` | Check your repository's files against a release, before a deploy |
| `quarantine destroy` | Stop and remove the containers; volumes are kept |

An organization can add commands of its own under `extensions/commands/`
(see [What is yours and what is the platform's](docs/site/guides/organizations/what-goes-where.md));
`quarantine help` lists them separately.

## Updates

The core is released as `vX.Y.Z` tags. What changed in each release is in
[CHANGELOG.md](CHANGELOG.md).

- **Pinned layout:** change `core.version` and `core.commit` in your
  repository's `quarantine.yaml` through a pull request, and deploy. To go
  back, revert that pull request. See
  [Pin a platform release](docs/site/guides/organizations/pinned.md#upgrade).
- **Fork layout:** merge the release's tag into your repository through a
  pull request; see
  [Take a platform update](docs/site/guides/organizations/upgrade.md).

## Contributing

The one rule: an organization never edits a core file, and the core never
edits an organization's files. If the core needs to change, open an issue
or a pull request here. See
[CONTRIBUTING.md](https://github.com/QuarantineAl/.github/blob/main/CONTRIBUTING.md).
Maintainers release as described in [docs/releasing.md](docs/releasing.md).

## License

[Apache License 2.0](LICENSE).
