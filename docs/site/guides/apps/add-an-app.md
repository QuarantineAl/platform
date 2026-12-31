---
title: Add an app
description: Put a new first-party or third-party app into the catalog and run it in an environment.
sidebar:
  order: 1
---

Adding an app has two phases: a **catalog** change in your organization's
platform repository (for example `QualiSoft/platform`, through a pull
request), then enabling it **per environment** with `quarantine app add`.
`scripts/new-app.sh` scaffolds the mechanical part; the rest is a checklist.

## 1. Scaffold

From a checkout of your platform repository on your laptop (needs Bash 4.4+
and mikefarah `yq`). Use `first-party` for your own app and `third-party`
for someone else's image:

```text
scripts/new-app.sh <name> <kind> [--subdomain <sub>] [--image <ref>]

  <name>   catalog/profile name, lowercase, hyphens ok
  <kind>   third-party | first-party
  --subdomain  host prefix, default <name>
  --image      image reference; default CHANGEME-vendor/<name>
               (first-party: ghcr.io/CHANGEME-org/<name>)
```

```bash title="Laptop, in QualiSoft/platform, on a branch"
scripts/new-app.sh billing first-party --image ghcr.io/qualisoft/billing
```

It refuses to overwrite an existing `apps/<kind>/<name>/` or catalog entry, and
creates:

- `apps/<kind>/<name>/compose.yaml`: on the `edge` network, Traefik labels for
  `<subdomain>.${DOMAIN}`, image pinned as `${<APP>_VERSION:-CHANGEME}`, a
  placeholder healthcheck, `container_name: quarantine-<name>`, and
  `profiles: [<name>]`.
- A catalog entry with `kind: app`, `needs_db: false`, `needs_oidc: false`
  and a `CHANGEME` note: in `catalog.org.yaml` for a first-party app, in
  `catalog.yaml` for a third-party one. `catalog.yaml` [belongs to the
  platform](../organizations/what-goes-where.md#who-owns-which-path), so a third-party app you add there is a change to propose to the
  platform itself rather than to keep in your own copy.

### In the pinned layout

In the [pinned layout](../organizations/pinned.md) your repository has no
`scripts/` folder: the script is part of the platform release. Run it from
a copy of the release you pin (put your `core.version` in the `--branch`
tag), then move what it wrote into your repository:

```bash title="Laptop, in qualisoft-platform, on a branch"
git clone --depth 1 --branch v1.38.0 https://github.com/QuarantineAl/platform.git ../platform-core
../platform-core/scripts/new-app.sh billing first-party --image ghcr.io/qualisoft/billing
mkdir -p apps/first-party
mv ../platform-core/apps/first-party/billing apps/first-party/
```

Skip the `git clone` line if you already have that copy. The script wrote
the catalog entry to `../platform-core/catalog.org.yaml`. If your
repository has no `catalog.org.yaml` yet, move that file into it:

```bash title="Laptop, in qualisoft-platform"
mv ../platform-core/catalog.org.yaml .
```

Otherwise, copy the new entry from the end of that file to the end of your
own `catalog.org.yaml`, then delete `../platform-core/catalog.org.yaml`.
The script only checks the copy's catalogs for a name that is already
taken, so make sure your `catalog.org.yaml` has no app of the same name.

## 2. Fill in the details

| Item | What to do |
|---|---|
| Image and healthcheck | Replace every `CHANGEME` in the compose file. Keep `${<APP>_VERSION}` so `--version` works. Use a real healthcheck; `quarantine start` waits on core services, and CI waits on app health. |
| `needs_db: true` | `provisioners/postgres.sh` creates a database and role named after the app (hyphens become underscores) and stores the password at `.apps["<name>"].db_password`. To get it into your container, add `generated_secrets: [{key: db_password, env: DATABASE_PASSWORD_<APP>, generator: alnum32}]` and reference `${DATABASE_PASSWORD_<APP>}` (n8n does this). Nothing else is injected (there is no `DATABASE_URL_<APP>`): connect to host `postgres`, port 5432, with the database and role named as above. The role may hold 20 connections and each statement may run 30 s; set `db_connection_limit` and `db_statement_timeout` in the catalog entry to change that (see [Database limits](#database-limits)). PR previews use this database too, unless the entry sets `sandbox_db: own` ([A database per preview](../../cli/sandbox.md#a-database-per-preview)). |
| `needs_bucket: true` | `garage` must be in the same manifest. `quarantine start` brings Garage up first, then `provisioners/garage.sh` creates a bucket named after the app and a key that can only use that bucket, stored at `.apps["<name>"].s3_access_key_id` / `s3_secret_access_key`. Reference `${S3_BUCKET_<APP>}`, `${S3_ACCESS_KEY_ID_<APP>}` and `${S3_SECRET_ACCESS_KEY_<APP>}` in your compose file. Endpoint: `http://garage:3900` inside the platform, `https://s3.${DOMAIN}` outside; region `garage`; turn on path-style addressing in your S3 client. |
| `needs_oidc: true` | Add `oidc_redirect_uris`. `quarantine start` creates the Zitadel application and exports `OIDC_CLIENT_ID_<APP>` / `OIDC_CLIENT_SECRET_<APP>`. Then follow [Add OIDC to an app](add-oidc.md). |
| App-owned random secrets | Declare them under `generated_secrets` (`key`, `env`, `generator: hex32` or `alnum32`). Generated once on first `start`, stored in `secrets.sops.yaml`, never regenerated. |
| Secrets you supply (API keys) | Not generated. Put them in `environments/<env>/apps/<name>.sops.env` and load that app's decrypted `<name>.env` with `env_file` (`required: false`) in its compose file ([Secrets](../secrets.md#secrets-you-supply-for-one-app)). |
| Compose graph | Nothing to do in an environment without a `compose.yaml` of its own (every pinned environment, and a fork-layout environment that was switched to a generated file): its generated compose file includes every app in the manifest. An environment that has `environments/<env>/compose.yaml` (the fork layout; `quarantine init` writes one there) needs `- path: ../../apps/<kind>/<name>/compose.yaml` added to its `include:` list. A third-party app also goes in `environments/_template/compose.yaml`; a first-party app does not (the template lists no organization apps). Environment copies are not re-synced from the template. |

`<APP>` is the name upper-cased with hyphens turned into underscores
(`my-app` becomes `MY_APP`).

### Settings

To let people change some of the app's settings on the web panel, list them.
See [Let people change settings](settings.md).

### Database limits

Every app shares one Postgres with Zitadel and the other apps, so each app's
role has two limits, set again on every `quarantine start`:

| Limit | Default | Change it for one app | Change the default |
|---|---|---|---|
| Connections the role may hold at once | 20 | `db_connection_limit: 40` | `POSTGRES_APP_CONNECTION_LIMIT` |
| Longest one statement may run | 30 s | `db_statement_timeout: 2min` (`0`: no limit) | `POSTGRES_APP_STATEMENT_TIMEOUT` |

The defaults are in the core's `defaults.env`; an environment changes them
in its `settings.env`. For the connection limit, add up every pool of every
container of the app (a web container, a worker), plus one for each
connection that stays open to `LISTEN`. Past the limit, Postgres refuses
the next connection with `too many connections for role`.

The limits only protect Zitadel and the other apps while, added up, they fit
in `POSTGRES_MAX_CONNECTIONS` (minus the 3 Postgres keeps for the admin).
Zitadel's 40 plus 20 per app fits two apps; `quarantine start` warns when
they no longer fit. Then raise `POSTGRES_MAX_CONNECTIONS` (and
`POSTGRES_MEM_LIMIT` with it), or lower the limits. The shared apps n8n and
listmonk keep no statement timeout, because their own migrations can run long.

The statement timeout is a default for the role, not a cap. A migration or
a data move that needs longer lifts it for its own session only:

```sql
SET statement_timeout = 0;
```

Only the app's own role (and the metrics agent's read-only role) may
connect to the app's database; other apps' roles are refused.

Open a pull request. In the fork layout, CI (`lint-and-validate.yml`) runs
shellcheck, checks the catalog (both files), and runs
`docker compose config` on the template graph. In the pinned layout your
repository has no such workflow; run
[`quarantine check`](../organizations/pinned.md#check-your-repository)
instead. Every deploy runs it too.

## 3. Enable it in an environment

After the PR is merged, wait for the deploy workflow to bring it to the dev
server (a merge to `main` deploys dev), or run `quarantine deploy` there
yourself. Then, on the VM:

```bash title="dev server"
quarantine app add billing --version 1.2.3
quarantine start
quarantine status
docker logs -f quarantine-billing
```

In an environment that still has its own `environments/dev/compose.yaml`,
`app add` stops with an error if that file has no `include:` line for the
app's compose file; add it first (step 2).

To deploy prod, run your deploy workflow by hand first (see
[Deploys](deploy.md)), so the prod server has the new catalog entry.

`app add` only edits `environments/dev/manifest.yaml`. Commit that change (and
`secrets.sops.yaml` if `start` generated secrets) in a PR, or the host's
checkout stays dirty and the next deploy refuses to run.

Create a DNS record only if `<subdomain>.<domain>` is not already covered by the
wildcard record.

## First-party apps and CI

A first-party app's images are built and deployed by its own repository's
workflows. Two-image apps (backend + frontend) can call the reusable
`deploy-app.yml`; apps of another shape need their own workflows. See [Deploys](deploy.md).

## Removing an app from an environment

```bash
quarantine app remove billing
quarantine start          # stops its containers; volumes and Zitadel app are kept
```
