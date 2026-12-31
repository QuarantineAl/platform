---
title: What is yours and what is the platform's
description: Which files in your platform repository belong to the platform and which are yours, where settings and secrets go, and how to add your own commands.
sidebar:
  order: 3
---

Your organization runs the platform from its own private repository, for
example `QualiSoft/platform`. This page uses two words for the files
involved:

- **The platform**: the files of a platform release, from the public
  repository [QuarantineAl/platform](https://github.com/QuarantineAl/platform).
  A platform update replaces them.
- **Yours**: the files you add. No platform update touches them.

Where the platform's files live depends on the layout:

- **Pinned layout** (what [Use the platform for your organization](start.md)
  sets up): your repository holds only your own files. `quarantine.yaml`
  names one platform release, and each server fetches that release into
  `/opt/quarantine/core/<version>`. See [Pin a platform release](pinned.md).
- **Fork layout** (older, works until platform 2.0.0): your repository is a
  copy of a platform release plus your own files, with the public platform
  as a second git remote called `upstream`. You take an update by merging
  it ([Take a platform update](upgrade.md)).

## The one rule

Never edit a platform file. The platform never edits yours.

In the pinned layout the platform's files are not in your repository, and
the release on the server is a clean copy that a deploy refuses to use if
it was changed. In the fork layout they are in your repository, and an
update is a git merge: if you changed a platform file and the update
changes the same lines, git stops with a conflict, and you have to sort it
out by hand every time.

Everything you normally need (your own apps, settings, secrets, commands)
has a place of its own, listed below.

## Who owns which path

Your files, in both layouts:

| Path | What goes here |
|---|---|
| `environments/<env>/` | Everything about one environment (`dev`, `prod`): which apps run, settings, encrypted secrets |
| `quarantine.yaml` | Settings for the whole repository: `core:` with the platform release you pin (pinned layout, [Pin a platform release](pinned.md)), `schema: 1`, and `disable:` to leave out a platform service ([Change a platform service](overrides.md)) |
| `catalog.org.yaml` | Catalog entries for your own apps, in the same format as the platform's `catalog.yaml` |
| `apps/first-party/<app>/` | The compose file of each of your own apps |
| `extensions/` | Your own `quarantine` commands and hooks ([below](#your-own-commands-and-hooks)) |
| `.sops.yaml` | Which encryption key belongs to which environment. `quarantine init` adds a rule for each environment. |
| `.github/workflows/deploy.yml` | Your deploy workflow. Pinned layout: you write it; it calls the platform's `deploy-platform.yml` ([Deploys](pinned.md#deploys)). Fork layout: your copy of `deploy.yml.example`, without its header comment. There a check fails if the two differ, so do not edit it; copy the example again after each platform update ([Take a platform update](upgrade.md#take-a-release)). |
| `.github/workflows/change.yml` | Optional. Lets [the panel](../panel.md#change-components) turn apps on and off |
| `.gitignore` | Pinned layout: yours, started from the platform's. Fork layout: the platform's (below). |

The platform's files. In the pinned layout they are in the release on each
server, never in your repository. In the fork layout they are also in your
repository:

| Path | What it is |
|---|---|
| `bin/`, `lib/`, `provisioners/`, `scripts/`, `install.sh` | The `quarantine` command and its helpers |
| `infra/` | Compose files for the shared services: Traefik, Zitadel, Postgres, the GitHub runners |
| `defaults.env` | Values you may change per environment in `settings.env` ([below](#settings)) |
| `catalog.yaml`, `apps/third-party/` | Shared apps anyone can switch on, such as Uptime Kuma, Vaultwarden and n8n |
| `environments/_template/` | What `quarantine init` copies when it creates an environment |
| `docs/`, `tests/`, `README.md`, `LICENSE`, `VERSION` | Documentation, tests, and the platform version |
| `.github/workflows/lint-and-validate.yml`, `verify-secrets-encrypted.yml`, `deploy.yml.example`, the reusable `deploy-*.yml` and `pr-sandbox-*.yml`, `.github/dependabot.yml`, `.gitignore` | Checks that run on pull requests, the example deploy workflow, and the workflows your repositories call |

An **environment** is one server with its own domain, such as `dev` on
`dev.qualisoft.example` and `prod` on `qualisoft.example`. Its folder holds:

| File | What it is |
|---|---|
| `manifest.yaml` | Which apps run, and at which version. `quarantine app add` edits it. `runner: true` turns on the GitHub runners. |
| `.gitignore` | Written by `quarantine init`; keeps `compose.generated.yaml` out of git |
| `compose.generated.yaml` | The environment's compose file, written by `quarantine start` from the manifest; git-ignored, never edit it |
| `overrides/<component>.yaml` | Optional. Your changes to one platform compose file ([Change a platform service](overrides.md)) |
| `settings.env` | Your plain settings ([below](#settings)) |
| `secrets.sops.yaml` | The platform's secrets, encrypted |
| `apps/<app>.sops.env` | Secrets you set for one app, encrypted |
| `compose.yaml` | Fork layout only: which compose files make up the environment, written by hand. `quarantine init` copies it from the template in the fork layout. While it exists, `quarantine start` uses it instead of writing `compose.generated.yaml`, and ignores `overrides/` and `disable:`. Delete it to switch ([Switch an environment](overrides.md#switch-an-environment-to-a-generated-compose-file)). In the pinned layout `quarantine start` refuses to run while it exists. |

## Settings

`environments/<env>/settings.env` holds plain, non-secret settings for one
environment, one `KEY=value` per line. Blank lines and lines starting with
`#` are allowed; nothing else is (no `export`, no spaces around `=`).

```bash title="environments/dev/settings.env"
ORG_NAME=QualiSoft
RUNNER_GROUP=Default
RUNNER_GROUP_DEPLOY=Default
ZITADEL_ORG_NAME=QualiSoft
```

`quarantine start` adds these lines to the environment's generated `.env`
file, which every compose file reads. Settings the platform reads:

| Key | Default | What it does |
|---|---|---|
| `ORG_NAME` | none | Your GitHub organization, where the runners register. Needed once the runner is on. `quarantine runner configure` writes it. |
| `RUNNER_GROUP` | `Default` | GitHub runner group of the runner for app jobs. Written by `runner configure`. |
| `RUNNER_GROUP_DEPLOY` | `Default` | Runner group of the runner for your platform deploys. Written by `runner configure`. |
| `RUNNER_SCOPE`, `REPO_URL` | `org`, empty | Set `RUNNER_SCOPE=repo` and `REPO_URL=https://github.com/QualiSoft/<repo>` to register the runners to one repository instead of the organization |
| `ZITADEL_ORG_NAME` | `quarantine` | Name of the organization Zitadel creates. Read only on the very first `quarantine start`. |
| `ZITADEL_ADMIN_USERNAME` | `admin` | User name of the first Zitadel admin. Read only on the very first `quarantine start`. |

Your own apps' compose files can read any key you add, as `${KEY}`.

The core's `defaults.env` lists more values you can change the same way.
Each key there has a comment and its default:

| Key | Default | What it does |
|---|---|---|
| `TRAEFIK_HTTP_PORT`, `TRAEFIK_HTTPS_PORT` | `80`, `443` | Host ports Traefik listens on |
| `TRAEFIK_MEM_LIMIT` | `256MB` | Traefik's memory cap |
| `TRAEFIK_LOG_LEVEL` | `INFO` | Traefik's log level (`DEBUG`, `INFO`, `WARN`, `ERROR`) |
| `ZITADEL_MEM_LIMIT`, `ZITADEL_LOGIN_MEM_LIMIT` | `768MB`, `1GB` | Memory caps of `zitadel-api` and `zitadel-login` |
| `POSTGRES_MEM_LIMIT` | `1GB` | Postgres's memory cap |
| `POSTGRES_SHARED_BUFFERS` | `256MB` | Postgres's own cache; about a quarter of `POSTGRES_MEM_LIMIT`, so raise both together |
| `POSTGRES_MAX_CONNECTIONS` | `100` | Connections Postgres accepts from everyone together |
| `POSTGRES_IDLE_IN_TRANSACTION_TIMEOUT` | `60s` | Closes a connection left in an open transaction this long |
| `POSTGRES_MAX_SLOT_WAL_KEEP_SIZE` | `2GB` | Most WAL a replication slot may hold back before Postgres drops it |
| `POSTGRES_APP_CONNECTION_LIMIT` | `20` | Connections each app's database role may hold, unless its catalog entry sets `db_connection_limit` |
| `POSTGRES_APP_STATEMENT_TIMEOUT` | `30s` | Longest one statement of an app may run (`0`: no limit), unless its catalog entry sets `db_statement_timeout` |
| `POSTGRES_ZITADEL_CONNECTION_LIMIT` | `40` | Connections Zitadel's database role may hold |
| `OTEL_COLLECTOR_GRPC_PORT`, `OTEL_COLLECTOR_HTTP_PORT` | `4317`, `4318` | Host ports of the OpenTelemetry collector |

Some of these can also be changed on [the web panel](../panel.md#settings).

For example, `TRAEFIK_HTTPS_PORT=8443` in `settings.env` makes Traefik
listen on port 8443. For anything not listed, see
[Change a platform service](overrides.md).

A setting fills in a default; it can never replace a value the platform
works out itself, such as `DOMAIN`, a secret, or the runner labels. If
`settings.env` tries, `quarantine start` stops before it writes the new `.env`:

```text
[quarantine] ERROR: environments/dev/settings.env:2: DOMAIN is set by the platform and cannot be overridden
```

The other two errors you can get name the line too:
`expected KEY=value` (a line in the wrong form) and
`ORG_NAME is already set on line 1` (the same key twice).

## Secrets

Secrets are encrypted with [SOPS](https://github.com/getsops/sops) and an
[age](https://github.com/FiloSottile/age) key, one key per environment. The
encrypted files are committed to your repository; the key stays on the
server. Each kind of secret has its own home:

| Kind | Where | Example |
|---|---|---|
| Needed to run the platform | `secrets.sops.yaml`, under `core:` | The Postgres admin password, the Cloudflare token, the runner token |
| Issued by the platform to an app | `secrets.sops.yaml`, under `apps.<app>:` | `billing`'s sign-in client ID and secret, its database password |
| Generated once for an app | `secrets.sops.yaml`, under `apps.<app>:` | `billing`'s session secret, declared under `generated_secrets` in `catalog.org.yaml` |
| Set by a person for one app | `environments/<env>/apps/<app>.sops.env` | `billing`'s SMTP password and its payment provider's API key |
| Changed by an admin while the app runs | The app's own admin page and database | Vaultwarden's SMTP settings |

The platform writes the first three itself. You write the fourth; the
platform never reads the keys inside it and passes the file only to that
app's containers. [Secrets](../secrets.md) shows how to create, read and
change each file.

## Your own commands and hooks

Put a script in `extensions/commands/<name>.sh` and `quarantine <name>` runs
it. `quarantine help` lists it under "Organization commands". A name the
platform already uses (`app`, `user`, `start`, ...) always runs the
platform's command, and the CLI warns that your script is ignored.

The CLI runs the script with `bash`, passes your arguments through, and
returns its exit status. Before that it sets these variables:

| Variable | Value |
|---|---|
| `QUARANTINE_REPO` | Your organization's repository checkout, `/opt/quarantine/repo` (`/opt/quarantine/org` in the [pinned layout](pinned.md)) |
| `QUARANTINE_CORE` | The folder the `quarantine` command itself lives in, where the platform's `lib/`, `provisioners/` and `catalog.yaml` are. The same folder as `QUARANTINE_REPO`, except in the pinned layout, where it is the release in use, such as `/opt/quarantine/core/1.8.0`. |
| `QUARANTINE_ENV` | The environment name, such as `dev` |
| `DOMAIN` | The environment's domain |
| `ACME_EMAIL` | The admin email given to `quarantine init` |
| `QUARANTINE_CATALOG_FILE` | Both catalogs merged into one file |

A script can use the platform's helpers with
`source "${QUARANTINE_CORE}/lib/common.sh"` (for example `log`, `die`, and
`secrets_decrypt_to_tmpfs` to read the secrets).

An example, `quarantine inventory`, which lists the apps an environment
runs:

```bash title="extensions/commands/inventory.sh"
#!/usr/bin/env bash
# extensions/commands/inventory.sh: `quarantine inventory` lists the apps
# this environment runs and the version each one is pinned to.
# The CLI sets QUARANTINE_CORE, QUARANTINE_REPO, QUARANTINE_ENV and DOMAIN
# before running it.
set -euo pipefail

manifest="${QUARANTINE_REPO}/environments/${QUARANTINE_ENV}/manifest.yaml"
echo "Apps on ${QUARANTINE_ENV} (${DOMAIN}):"
yq '.apps[] | "  " + .name + "  " + (.version // "default")' "$manifest"
```

<!-- example-extension -->
```bash title="Dev server, as root"
quarantine inventory
```

```text
Apps on dev (dev.qualisoft.example):
  billing  1.0.0
```

Hooks are scripts the platform calls at fixed moments. Each one is optional:
a missing script is skipped.

| Script | When it runs | What it does |
|---|---|---|
| `extensions/hooks/env.sh` | While `quarantine start` writes `.env` | Prints extra `KEY=value` lines for `.env`. The same rules as `settings.env` apply, and `settings.env` comes after it: for a `defaults.env` key both set, `settings.env` wins; any other key in both stops `start`. Its output is never shown, so it may print secrets. `quarantine check` does not run it. |
| `extensions/hooks/pre-start.sh` | In `quarantine start`, after `.env` is written and before Traefik starts | Anything that must be in place before containers start |
| `extensions/hooks/post-start.sh` | At the end of `quarantine start` | Anything that needs the running services |
| `extensions/hooks/backup-paths.sh` | In `quarantine backup run` | Prints extra host folders to back up, one absolute path per line |

Every hook gets three arguments: your organization's repository path, the
environment name, and the path of a temporary decrypted copy of
`secrets.sops.yaml` (removed when the command ends). Hooks also get
`QUARANTINE_CORE`, as above. If `env.sh`, `pre-start.sh` or `post-start.sh`
fails, `quarantine start` stops. If `backup-paths.sh` fails, the backup goes
on without its folders and says so.

## When you need to change the platform itself

If something can only be done by changing a platform file, do not patch it.
Open an issue or a pull request on
[QuarantineAl/platform](https://github.com/QuarantineAl/platform). Once the
change is in a release, you get it with your next update, and nothing in
your repository conflicts with it.
