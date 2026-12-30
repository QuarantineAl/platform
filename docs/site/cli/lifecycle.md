---
title: Lifecycle commands
description: quarantine init, start, status, version, upgrade and destroy.
sidebar:
  order: 1
---

These commands manage the environment as a whole. Run them on the VM, as root.

| Command | Changes things? |
|---|---|
| `quarantine init` | Yes: creates keys, secrets and host config |
| `quarantine start` | Yes: reconciles every container in the environment |
| `quarantine status [--json]` | No |
| `quarantine version` | No |
| `quarantine upgrade` | Yes: pulls `main` and runs `start`. Fork layout only; in the pinned layout use [`quarantine deploy`](deploy.md) |
| `quarantine repo use-deploy-key` | Yes: switches the checkout to a deploy key |
| `quarantine destroy` | Yes, destructive: removes every container |

## init

```text
quarantine init [--domain DOMAIN] [--env NAME] [--email EMAIL] [--cf-token TOKEN] [--age-key-file PATH] [--org-dir DIR]
```

One-time setup of an environment on a host. You run it when
[standing up a new environment](../guides/environments/new-environment.md)
or rebuilding a host.

| Flag | Meaning | Required non-interactively |
|---|---|---|
| `--env NAME` | Environment name, `^[a-z][a-z0-9-]*$`. Prompted with default `prod`. | Yes |
| `--domain DOMAIN` | Base domain, e.g. `dev.qualisoft.example` | Yes |
| `--email EMAIL` | ACME account email; also becomes Zitadel's first admin user's email | Yes |
| `--cf-token TOKEN` | Cloudflare API token (Zone / DNS / Edit and Zone / Zone / Read) for the DNS-01 challenge | Only when new secrets are generated |
| `--age-key-file PATH` | Restore an existing age private key from a file | Only when restoring and no key is on the host |
| `--org-dir DIR` | The organization's repository to set up: the environment, the `.sops.yaml` rule and the secrets are written there, and the config's `repo:` points to it. Default: the folder the CLI lives in. The folder must exist and hold a `.sops.yaml`. If it is not the CLI's own folder, `quarantine start` does not work yet (that comes in a later step). | No |
| `-h`, `--help` | Print init's usage | |

What it does, in order:

1. Takes the environment lock.
2. Uses `/opt/quarantine/keys/age-<env>.txt` if it exists; otherwise restores
   it from `--age-key-file`, or asks `[g]enerate new or [r]estore from backup?`.
3. Copies `environments/_template/{compose,manifest}.yaml` to
   `environments/<env>/` in the organization's folder (see `--org-dir`) if
   that directory does not exist.
4. If `secrets.sops.yaml` exists, decrypts it and checks every required key
   is filled (restore). Otherwise writes the age public key into `.sops.yaml`
   and generates fresh secrets (Postgres admin password, Zitadel masterkey,
   admin and DB passwords, oauth2-proxy cookie secret, and the Cloudflare
   token you supply).
5. Writes `/opt/quarantine/quarantine.yaml` (mode 0600).
6. Warns (never fails) if `<domain>` or `auth.<domain>` do not resolve to this
   host's public IP.

```bash title="Non-interactive init for a new environment (on the new dev server)"
quarantine init --env dev --domain dev.qualisoft.example \
  --email admin@qualisoft.example --cf-token "$CF_API_TOKEN"
```

```text title="Expected tail of the output"
[quarantine] generated and encrypted secrets for 'dev'
[quarantine] remember to git add/commit/push environments/dev/secrets.sops.yaml (and .sops.yaml if this is the first environment of its name)
[quarantine] wrote /opt/quarantine/quarantine.yaml
[quarantine] init complete for environment 'dev'. Next: quarantine start
```

:::danger[Back up the age key]
`/opt/quarantine/keys/age-<env>.txt` is the only key that decrypts the
environment's secrets. There is no recovery if it is lost. Copy it somewhere
durable and access-controlled immediately after `init` generates it.
:::

Errors:

| Error | Fix |
|---|---|
| `--env is required when not running interactively` (also `--domain`, `--email`, `--cf-token`) | Pass the flag |
| `invalid environment name 'Dev'` | Lowercase letters, digits, hyphens; start with a letter |
| `secrets.sops.yaml is missing or has placeholder values for: ...` | The backup predates the current schema; add the missing keys |
| `failed to decrypt secrets for '<env>'` | The restored key is the wrong one |

## start

```bash
quarantine start
```

The idempotent reconcile. Safe to run at any time; a second run changes
nothing. In order it:

1. Takes the environment lock and creates the `edge` network if missing.
   Uses `environments/<env>/compose.yaml`; an environment without one gets
   `compose.generated.yaml`, written now from the manifest
   ([Change a platform service](../guides/organizations/overrides.md#how-the-compose-file-is-put-together)).
2. Decrypts secrets and regenerates `environments/<env>/.env`. The core's
   `defaults.env` goes first. The lines from `extensions/hooks/env.sh` (if
   your organization has one) and from `environments/<env>/settings.env` go
   last; they may change a key from `defaults.env`, but any other key the
   platform already set stops `start` with
   `<key> is set by the platform and cannot be overridden`.
   Then decrypts each `environments/<env>/apps/<app>.sops.env` to
   `<app>.env` and runs `extensions/hooks/pre-start.sh`, if there is one.
3. Starts Traefik, then Postgres (waiting for each to be healthy), ensures
   Zitadel's own database, then starts `zitadel-api` and `zitadel-login`.
4. Forces Zitadel's `loginV2.required` instance feature off (the Console's
   redirect into Login V2 is broken upstream).
5. Starts observability if `observability: true` in the manifest.
6. Starts every `runner*` service, unless `QUARANTINE_SKIP_RUNNER=true`
   (set only by `deploy.yml`, which runs *inside* a runner).
7. Logs Docker into `ghcr.io` if `core.ghcr.pull_token` is set.
8. For each app in the manifest: creates its Postgres database
   (`needs_db`) and its Zitadel OIDC application (`needs_oidc`), generating
   any `generated_secrets`, then starts all of them in one `up -d`.
9. Stops any catalog app that is running but no longer in the manifest.
   With a generated compose file it also stops and removes the containers
   of every service no longer in that file (a removed app, a component in
   `disable:`, the runners without `runner: true`); volumes are kept.
   Under `QUARANTINE_SKIP_RUNNER=true` (every deploy) runners are left
   alone, so switched-off runners keep running until a manual `start`.
10. Runs `extensions/hooks/post-start.sh`, if there is one.

```text title="Typical output on dev (abridged)"
[quarantine] edge network already exists
[quarantine] generated /opt/quarantine/repo/environments/dev/.env
[quarantine] starting traefik
[quarantine] quarantine-traefik is healthy
...
[quarantine] observability not enabled for 'dev' — skipping (set 'observability: true' in environments/dev/manifest.yaml to enable)
[quarantine] starting ci runner pool: runner
[quarantine] Zitadel OIDC application for 'billing' already provisioned in project 'billing' — skipping
[quarantine] starting apps: billing searxng uptime-kuma
[quarantine] quarantine start complete for environment 'dev'
```

:::caution
`start` recreates any container whose configuration changed, including core
services. On prod that means a brief interruption of every app, and it
recreates the CI runner unless `QUARANTINE_SKIP_RUNNER=true`. App deploys from
CI never call it; see [Deploys](../guides/apps/deploy.md).
:::

If `start` printed `secrets.sops.yaml was updated — remember to git add/commit/push ...`,
commit that file (see [Secrets](../guides/secrets.md)).

| Error | Fix |
|---|---|
| `timed out after 120s waiting for quarantine-zitadel-api to be healthy` | `docker logs quarantine-zitadel-api` |
| `secret '.core...' is empty or still a template placeholder` | The secrets file is incomplete; fill the key |
| `failed to read catalog.yaml — check for syntax errors` | Fix the YAML (merge markers, indentation) |
| `environments/dev/settings.env:3: ORG_NAME is already set on line 1` (or `... is set by the platform and cannot be overridden`) | Fix that line of `settings.env` |

## status

```bash
quarantine status
```

Read-only. Runs `docker compose ps` for the environment project with every
catalog profile and `observability` enabled, so it shows everything the
environment could run. It does **not** show PR sandboxes or other separate
Compose projects; use `docker ps` for those.

```text title="Example output on dev (abridged)"
[quarantine] environment: dev  domain: dev.qualisoft.example
time="..." level=warning msg="The \"N8N_ENCRYPTION_KEY\" variable is not set. Defaulting to a blank string."
NAME                                       IMAGE                                          SERVICE                         STATUS
quarantine-billing                         ghcr.io/qualisoft/billing:dev                  billing                         Up 33 hours (healthy)
quarantine-dev-runner-1                    myoung34/github-runner:2.338.2                 runner                          Up About an hour
quarantine-oauth2-proxy-billing            quay.io/oauth2-proxy/oauth2-proxy:v7.15.6      oauth2-proxy-billing            Up 22 hours
quarantine-postgres                        postgres:17.12-alpine                          postgres                        Up 33 hours (healthy)
quarantine-traefik                         traefik:v3.8.0                                 traefik                         Up 33 hours (healthy)
quarantine-zitadel-api                     ghcr.io/zitadel/zitadel:v4.16.1                zitadel-api                     Up 33 hours (healthy)
quarantine-zitadel-login                   ghcr.io/zitadel/zitadel-login:v4.16.1          zitadel-login                   Up 33 hours (healthy)
```

The `variable is not set` warnings come from apps in the compose graph that are
not in this environment's manifest (here n8n); they are harmless.

`quarantine status --json` prints one line of JSON instead: every platform
service and catalog app, whether `manifest.yaml` wants it, the services it
should have, and its containers (stopped ones too), with the server's memory and disk. The web panel reads
it. It holds no secrets and no environment variables. When Docker does not
answer, it prints nothing and exits with an error.

## version

```bash
quarantine version
```

Read-only. Prints two lines: `platform <x.y.z>` from the `VERSION` file at
the repo root (`platform unknown` if it is missing), then
`git describe --tags --dirty --always` of the checkout the binary lives in.
Hosts are shallow clones and usually have no tags, so the second line is
often a short commit SHA, with `-dirty` if the checkout has uncommitted
changes. The first line is the one to trust.

```text title="Example output"
platform 1.0.0
1a2b3c4
```

## upgrade

```bash
quarantine upgrade
```

For the fork layout only. On a server in the
[pinned layout](../guides/organizations/pinned.md) it stops with
`this server uses the pinned layout; use 'quarantine deploy'`; see
[`quarantine deploy`](deploy.md).

Updates the platform code on the host and applies it:

1. Checks that the configured repo and the CLI's own checkout are the same
   directory, and that it is on branch `main`.
2. `git fetch origin main` and `git merge --ff-only origin/main`.
3. Re-executes itself as `quarantine start`.

This is what your `.github/workflows/deploy.yml` (copied from
`deploy.yml.example`) runs. [`quarantine deploy`](deploy.md) does the same
in this layout, and is the command for the pinned layout. It fails if the
checkout has local changes that conflict, typically a generated secret nobody
committed; see [Secrets](../guides/secrets.md#committing-generated-secrets).

| Error | Fix |
|---|---|
| `expected /opt/quarantine/repo to be on branch 'main' (found '...')` | `git -C /opt/quarantine/repo checkout main` |
| `configured repo (...) is not the same checkout as this CLI's own location (...)` | Fix `repo:` in `quarantine.yaml` |
| `this server uses the pinned layout; use 'quarantine deploy'` | The server config has `org:`; run [`quarantine deploy`](deploy.md). (Run through your repository's own copy, `/opt/quarantine/repo/bin/quarantine`, `upgrade` still works while that copy exists, as the old `deploy.yml` does on a migrated server.) |
| `Not possible to fast-forward` / local changes would be overwritten | Commit what the host changed (via a PR), then retry |

## repo use-deploy-key

```text
quarantine repo use-deploy-key --url git@github.com:<org>/<repo>.git [--key PATH]
```

For a private repo: the host reads it over SSH with a read-only deploy key
(default `/opt/quarantine/keys/repo_deploy_key`). The first run makes the key
and prints the public key to add on GitHub. The second run tests it and only
then switches `origin` and sets `core.sshCommand`. Code: `lib/repoaccess.sh`.

## destroy

```bash
quarantine destroy
```

:::danger
Stops and removes **every container** of the environment (core services,
apps, runners, observability). Every app on that VM goes down until the next
`quarantine start`. Volumes are kept, so data survives, but use this only for
a host migration or a full rebuild.
:::

It asks you to type the environment name:

```text
[quarantine] WARN: this stops and removes all containers for environment 'dev' (volumes are preserved)
Type the environment name to confirm destruction (type 'dev' to confirm): dev
[quarantine] environment 'dev' destroyed (volumes preserved) — 'quarantine start' recreates containers from the same state
```

PR sandboxes and other separate Compose projects are not touched.
