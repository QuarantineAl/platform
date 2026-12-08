---
title: Deploys
description: How app images and platform changes reach the dev and prod VMs, the reusable deploy-app workflow, releases and rollback.
sidebar:
  order: 3
---

Two different things reach a VM, by two routes:

| What | Workflow | Trigger | Runs on |
|---|---|---|---|
| An app (new images) | App repo's caller → the platform's [`deploy-app.yml`](../../cli/app-deploy.md#the-deploy-app-workflow), or the app's own workflow | Merge to the app's deploy branch | `[self-hosted, quarantine-<env>]` |
| The platform (your platform repo) | Pinned layout: your `deploy.yml`, which calls the platform's [`deploy-platform.yml`](../organizations/pinned.md#deploys). Fork layout: `.github/workflows/deploy.yml`, which you copy from [`deploy.yml.example`](https://github.com/QuarantineAl/platform/blob/main/.github/workflows/deploy.yml.example) | Push to `main` (dev only); manual dispatch for dev or prod | `[self-hosted, quarantine-<env>]` on the second runner, `runner-platform-deploy` |

The runner label picks the **host**. Both runners mount `/opt/quarantine`, so
the workflows act on the host's own copy of your repository and run the
host's own `quarantine`:

- In the [pinned layout](../organizations/pinned.md): your repository at
  `/opt/quarantine/org`, and the platform release at
  `/opt/quarantine/core/current`.
- In the fork layout: the one checkout at `/opt/quarantine/repo`.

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

From platform 1.8.0 the platform ships `deploy-app.yml` as a reusable
workflow. It builds and pushes an app's images, then runs
[`quarantine app deploy`](../../cli/app-deploy.md) on the server, which
starts only that app at the new build. Its inputs are listed on that page.
By default it builds one image, from the root of the app's repository; an
app with several images passes the `images` input.

```yaml title="QualiSoft/billing: .github/workflows/deploy-main.yml"
name: Deploy main

on:
  push:
    branches: [main]
  # By hand, for example to deploy an older commit again.
  workflow_dispatch:

permissions:
  contents: write
  packages: write

jobs:
  deploy:
    uses: QuarantineAl/platform/.github/workflows/deploy-app.yml@v1.11.0
    with:
      app: billing
      environment: prod
      ref: ${{ github.sha }}
      images: '[{"name": "backend", "context": "backend"}, {"name": "frontend", "context": "frontend"}]'
      create_release: true
```

Use the platform release your server runs: the workflow calls that
server's `quarantine` command, and `app deploy` needs 1.8.0 or newer.
Check the app's own `.github/workflows/` for its real callers.

### What it does

```mermaid
sequenceDiagram
  participant GH as GitHub (app repo)
  participant R as Runner on <env> VM
  participant GHCR as ghcr.io
  participant VM as quarantine on the VM
  GH->>R: deploy-app.yml (app, environment, ref)
  R->>R: checkout app at ref
  R->>GHCR: build + push each image<br/>tags :<environment> and :<ref>
  R->>R: install sops, yq and age
  R->>VM: quarantine app deploy <app> --ref <ref>
  opt create_release
    GH->>GH: tag vYYYY.MM.DD-N at <ref>, publish release with the rollback command
  end
```

Points worth knowing:

- It uses your repository's checkout on the VM as it is and never updates
  it. Only a platform deploy (below) does that. So if you change an app's
  `compose.yaml` in your repository, the app gets the change with the next
  platform deploy of that environment, not with its own deploy. This keeps
  platform changes off prod until you deploy the platform there.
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
body lists the image references and the rollback command for that build. It is
the record of what prod is serving.

To roll back, on the target VM, with the SHA from the release:

```bash title="prod server"
quarantine app deploy billing --ref <sha>
```

This lasts only until the next `quarantine start` or platform deploy:
those start the app from the `:<environment>` tag, which still points at
the newest build. To make the rollback stick, deploy the older commit
through the workflow again. That builds it again and moves
`:<environment>` to it:

- Within about 30 days, re-run that commit's run: in the app repository's
  **Actions** tab, open the run, then **Re-run jobs**. GitHub does not
  allow re-running older runs.
- After that, start the workflow by hand at the older commit. `deploy-app.yml`
  deploys its `ref` input, and the caller above passes `github.sha`, the
  commit the run starts at. With `workflow_dispatch:` in the caller (at
  that commit too), start it at the release tag that `create_release`
  made, or at a tag you push for that commit:

  ```bash title="Laptop"
  gh workflow run deploy-main.yml -R QualiSoft/billing --ref v2026.08.12-1
  ```

  A commit from before you added `workflow_dispatch:` cannot be started
  this way. Make a branch from it, add the trigger there in one commit,
  push the branch, and start the workflow on it:

  ```bash title="Laptop, in the billing repository"
  git switch -c redeploy-old <older-sha>
  # add "workflow_dispatch:" under "on:" in .github/workflows/deploy-main.yml
  git commit -am "Allow deploying this commit by hand"
  git push -u origin redeploy-old
  gh workflow run deploy-main.yml -R QualiSoft/billing --ref redeploy-old
  ```

  The run builds and deploys the branch's new commit (`github.sha`), whose
  code is the same as the older commit's; only the workflow file differs.
  With `create_release: true`, that run also tags and releases the branch's
  new commit, so the new release's rollback command names that commit.
  That is expected.

## Platform deploys: deploy.yml

Ships changes to your platform repository. It builds nothing: it updates the host
checkout and reconciles. The steps below are the fork layout's
`deploy.yml.example`; in the [pinned layout](../organizations/pinned.md#deploys)
your `deploy.yml` calls the platform's `deploy-platform.yml`, which does the
same with [`quarantine deploy`](../../cli/deploy.md).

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

On the VM, the equivalent of a platform deploy in the
[pinned layout](../organizations/pinned.md) is:

```bash
git -C /opt/quarantine/org status --short    # must be clean
quarantine deploy
```

In the fork layout:

```bash
cd /opt/quarantine/repo
git status --short           # must be clean
quarantine upgrade
```

See [`quarantine deploy`](../../cli/deploy.md).

For an app, either re-run its workflow from GitHub, or run its last step
with an image that is already in the registry:

```bash title="dev VM"
quarantine app deploy billing --ref <sha>
```

## Checking what is deployed

```bash title="On the VM"
docker ps --format '{{.Names}}\t{{.Image}}' | grep billing
quarantine version              # which platform version the checkout is
```
