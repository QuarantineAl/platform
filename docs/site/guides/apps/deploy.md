---
title: Deploys
description: How app images and platform changes reach the dev and prod VMs, the reusable deploy-app workflow, releases and rollback.
sidebar:
  order: 3
---

Two different things reach a VM, by two routes:

| What | Workflow | Trigger | Runs on |
|---|---|---|---|
| An app (new images) | App repo's caller → your copy of [`deploy-app.yml`](https://github.com/QuarantineAl/.github/blob/main/.github/workflows/deploy-app.yml) (see the caution below), or the app's own workflow | Merge to the app's deploy branch | `[self-hosted, quarantine-<env>]` |
| The platform (your platform repo) | `.github/workflows/deploy.yml`, which you copy from [`deploy.yml.example`](https://github.com/QuarantineAl/platform/blob/main/.github/workflows/deploy.yml.example) | Push to `main` (dev only); manual dispatch for dev or prod | `[self-hosted, quarantine-<env>]` on the second runner, `runner-platform-deploy` |

The runner label picks the **host**. Both runners mount `/opt/quarantine`, so
the workflows act on the host's own checkout at `/opt/quarantine/repo`.

The platform deploy runs on a second runner, `runner-platform-deploy`,
registered in its own GitHub runner group: `RUNNER_GROUP_DEPLOY` in
`environments/<env>/settings.env`, set by
`quarantine runner configure --deploy-group <group>`. Both runners carry
the same labels, so the label alone does not pick this runner; the group
does. That only works if the two groups differ: the deploy group lists only
your platform repository, and the app group (`RUNNER_GROUP`, set with
`--group`) must not include it. If both stay `Default`, a platform deploy
can land on the app runner.

## App deploys: deploy-app.yml

:::caution[Written for one organization]
The reusable workflows in `QuarantineAl/.github` (`deploy-app.yml`,
`pr-sandbox-up.yml`, `pr-sandbox-down.yml` and the `build-push-images`
action) are currently written for the QuarantineAl organization: the image
registry (`ghcr.io/quarantineal/...`), the base domain and the GitHub owner
are fixed in them. To use them for your organization, copy them into your
own `.github` repository and change those values, or write your own. The
examples below call your copy, `QualiSoft/.github`.
:::

A reusable workflow that builds an app's images and deploys them. By default
it builds two images, from `backend/` and `frontend/`; the optional `images`
input lists other images instead.

### Inputs

| Input | Required | Meaning |
|---|---|---|
| `app` | yes | Catalog name, also the repository name in your GitHub organization |
| `environment` | yes | `dev` or `prod`; selects the runner and the image tag |
| `ref` | yes | Commit SHA to deploy |
| `upgrade_tenants` | no (`false`) | Only for an organization that added a per-tenant command as an [extension](../organizations/what-goes-where.md#your-own-commands-and-hooks); leave it off |
| `create_release` | no (`false`) | Afterwards, tag and publish a GitHub Release on the app repo (caller must grant `contents: write`) |
| `images` | no (`backend` and `frontend`) | JSON list of images to build, each `{name, context, file, build_args}` |
| `health_url` | no | URL that must answer 2xx after the deploy |
| `wait` | no (`false`) | Pass `--wait` to `docker compose up`, so the job fails if a container does not become healthy |
| `timeout_minutes` | no (`30`) | Job timeout, for apps with slow image builds |

```yaml title="QualiSoft/billing: .github/workflows/deploy-main.yml"
name: Deploy main

on:
  push:
    branches: [main]

permissions:
  contents: write
  packages: write

jobs:
  deploy:
    uses: QualiSoft/.github/.github/workflows/deploy-app.yml@main
    with:
      app: billing
      environment: prod
      ref: ${{ github.sha }}
      create_release: true
    secrets: inherit
```

Check the app's own `.github/workflows/` for its real callers.

### What it does

```mermaid
sequenceDiagram
  participant GH as GitHub (app repo)
  participant R as Runner on <env> VM
  participant GHCR as ghcr.io
  participant VM as /opt/quarantine/repo
  GH->>R: deploy-app.yml (app, environment, ref)
  R->>R: checkout app at ref
  R->>GHCR: build + push <app>-<image> for each image<br/>tags :<environment> and :<ref>
  R->>R: install sops 3.13.3, yq 4.53.3, age 1.3.1
  R->>VM: quarantine app add <app> --version <environment>
  R->>VM: docker compose -p quarantine-<env> -f apps/first-party/<app>/compose.yaml<br/>--profile <app> up -d  (with <APP>_VERSION=<ref>)
  opt create_release
    GH->>GH: tag vYYYY.MM.DD-N at <ref>, publish release with rollback commands
  end
```

Points worth knowing:

- It uses the platform checkout on the VM as it is and never updates it. Only
  a platform deploy (below) does that. So if you change an app's
  `compose.yaml` in the platform repository, the app gets the change with the
  next platform deploy of that environment, not with its own deploy. This
  keeps platform changes off prod until you deploy the platform there.
- Images get two tags. The deploy runs the **SHA** tag, so a concurrent merge
  cannot swap the build under it. The manifest records the moving
  `:<environment>` tag, so the host checkout stays clean.
- It deliberately does **not** run `quarantine start`. That would reconcile the
  whole environment and could recreate the runner executing the job. It only
  brings up the app's own services, using `environments/<env>/.env` for OIDC
  and secret variables.
- Because of that, a later `quarantine start` moves the shared instance to
  whatever `:<environment>` points at (the newest build).
- Every image gets `BUILD_SHA=<ref>` as a build argument, so
  the running app can report its commit.

### Releases and rollback

With `create_release`, the release is tagged CalVer (`v2026.08.12-1`) and its
body lists the image references and the rollback commands for that build. It is
the record of what prod is serving.

To roll back, on the target VM, with the SHA from the release:

```bash title="prod server"
cd /opt/quarantine/repo
./bin/quarantine app add billing --version <sha>
./bin/quarantine start
```

:::caution
`app add` edits the tracked `manifest.yaml`. Commit the change, or the next
platform deploy can fail when its `git merge` meets the changed file. The next deploy of the
app sets the version back to `:<environment>`.
:::

## Platform deploys: deploy.yml

Ships changes to your platform repository. It builds nothing: it updates the host
checkout and reconciles.

1. Installs sops, yq and age in the runner.
2. **Refuses to run** if `git status` shows changes under `environments/`.
   These are almost always secrets the host generated and nobody committed.
3. Runs `./bin/quarantine upgrade` (`git fetch` + fast-forward of `main`, then
   `quarantine start`) with `QUARANTINE_SKIP_RUNNER=true`, so it does not
   recreate the runner it is running on.
4. Warns if the merge touched `infra/ci/github-runner/`: those changes are
   pulled but not applied; run `quarantine start` on the VM over SSH.

A push to `main` deploys **dev only**. Prod is a manual run, started from
your laptop with the GitHub CLI. Put your own repository after `-R`
(`QualiSoft/platform` here is an example):

```bash title="Laptop, with gh"
gh workflow run deploy.yml -R QualiSoft/platform -f environment=prod
```

Runs are serialised per host (`concurrency: deploy-platform-<env>`).

:::caution[Dirty checkout]
If the deploy fails with "Host checkout has uncommitted changes under
environments/", do **not** discard them. Copy the file off the host, open a PR
with it, merge, then restore the host copy from `origin/main`. See
[Committing generated secrets](../secrets.md#committing-generated-secrets).
:::

## Deploying by hand

On the VM, the equivalent of a platform deploy is:

```bash
cd /opt/quarantine/repo
git status --short           # must be clean
quarantine upgrade
```

For an app, either re-run its workflow from GitHub, or replicate the scoped
deploy step. For an example app called `billing` on a dev environment whose
domain is `dev.qualisoft.example`:

```bash title="dev VM"
cd /opt/quarantine/repo
export DOMAIN=dev.qualisoft.example BILLING_VERSION=<sha>
docker compose --project-name quarantine-dev --env-file environments/dev/.env \
  -f apps/first-party/billing/compose.yaml --profile billing up -d
```

## Checking what is deployed

```bash title="On the VM"
docker ps --format '{{.Names}}\t{{.Image}}' | grep billing
quarantine version              # which platform version the checkout is
```
