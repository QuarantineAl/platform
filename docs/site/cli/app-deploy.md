---
title: quarantine app deploy
description: Start a new build of one app on the server, and the reusable deploy-app workflow that builds the images and calls it.
sidebar:
  order: 12
---

```text
quarantine app deploy <app> --ref <sha> [--wait] [--health-url URL] [--tenants]
```

Starts one app at a new build, on this server, without touching anything
else. The image must already be in the registry with the tag `<sha>`; the
platform's `deploy-app.yml` workflow builds and pushes it, then runs this
command. From platform 1.8.0.

```bash title="Dev server, as root"
quarantine app deploy billing --ref 0123456789abcdef0123456789abcdef01234567 --wait
```

## What it does

1. Checks that `billing` is in `catalog.yaml` or `catalog.org.yaml`, and
   that `--ref` is a full commit (40 hex characters).
2. Sets billing's version in `environments/<env>/manifest.yaml` to the
   environment's name (`dev`): the tag every build for dev also gets. The
   file stays the same from one deploy to the next. If it now differs from
   git, it warns and shows the diff. Nothing is committed.
3. Runs `docker compose up -d` for billing's compose file only, plus
   `environments/<env>/overrides/billing.yaml` when the environment has no
   `compose.yaml`, in the environment's own project (`quarantine-dev`),
   with `BILLING_VERSION=<sha>`. Traefik, Postgres and the runner running
   the job are not recreated.
4. With `--wait`: waits up to 180 seconds for the containers to be healthy.
5. With `--health-url`: waits up to 2 minutes for that URL to answer
   2xx, and fails if it does not (the tenants are then left alone).
6. With `--tenants`: runs your organization's
   `extensions/commands/tenant.sh upgrade-all <sha>`, if you have one, and
   warns if you do not. This is opt-in, for organizations that run
   tenants of an app.

An app that is [turned off](app.md#app-stop--app-start) stays off: the command
says so, starts nothing, doesn't wait, and ends well. Its tenants are still
upgraded, and `create_release` makes no release. Turning it on later runs its newest build.

The environment lock is held only for step 2, so a slow image pull does
not block another app's deploy.

It does not run `quarantine start` and does not provision anything: an app
new to the manifest needs one `quarantine start` first (see
[`app add`](app.md)).

## The deploy-app workflow

The platform ships it as a reusable workflow. Call it from the app's own
repository, at the release your server runs:

```yaml title="QualiSoft/billing: .github/workflows/deploy.yml"
name: Deploy

on:
  push:
    branches: [main]
  # By hand, for example to deploy an older commit again.
  workflow_dispatch:

permissions:
  contents: read
  packages: write

jobs:
  deploy:
    uses: QuarantineAl/platform/.github/workflows/deploy-app.yml@v1.42.0
    with:
      app: billing
      environment: dev
      ref: ${{ github.sha }}
      images: '[{"name": "backend", "context": "backend"}, {"name": "frontend", "context": "frontend"}]'
      wait: true
```

It runs on the server's own runner (labels `self-hosted` and
`quarantine-<environment>`). It checks out the app at `ref`, builds and
pushes every image with the tags `<environment>` and `<ref>`, then runs
`quarantine app deploy`. It never updates the org checkout on the server;
only the platform deploy does.

| Input | Default | Meaning |
|---|---|---|
| `app` | required | The app's name in the catalog |
| `environment` | required | Which server; its runner has the label `quarantine-<environment>` |
| `ref` | required | Commit to build and deploy, 40 hex characters (`github.sha`) |
| `images` | one image at the repository root | JSON list of `{name, context, file, build_args}`. An image is `<image_prefix>/<app>-<name>`, or `<image_prefix>/<app>` when `name` is empty. |
| `image_prefix` | `ghcr.io/<repository owner, lower case>` | Where images go |
| `package_token` | `false` | Give the image builds the job's GitHub token as the build secret `github_token` (see [below](#packages-from-github-packages)) |
| `health_url` | none | Passed as `--health-url` |
| `wait` | `false` | Passed as `--wait` |
| `upgrade_tenants` | `false` | Passed as `--tenants` |
| `create_release` | `false` | After the deploy, tag `<ref>` as `vYYYY.MM.DD-N` and publish a release on the app's repository, with the command to roll back to this build. The caller must grant `contents: write`. |
| `timeout_minutes` | `30` | Job timeout |

Things to know:

- **Images.** The default builds one image, from `Dockerfile` at the root of
  the app's repository. An app with a backend and a frontend image must pass
  `images`, as above. Every image gets the build argument `BUILD_SHA=<ref>`.
- **No secrets in `build_args`.** The workflow prints them in the job log
  (and they stay in the image's history). The only secret a build can get
  is the job's GitHub token, with `package_token`.
- **Tags.** The app's compose file must read its image tag from
  `<APP>_VERSION` (`billing` → `BILLING_VERSION`, `shop-api` →
  `SHOP_API_VERSION`).
- **The server's release.** The workflow runs the `quarantine` command of
  the release the server runs (`/opt/quarantine/core/current`, or
  `/opt/quarantine/repo` in the fork layout), not of the tag in `uses:`.
  `app deploy` exists from 1.8.0, so the server must run 1.8.0 or newer.
- **Trusted code only.** The runner is root on the server. Never run this
  for a pull request from a fork.

### Packages from GitHub Packages

GitHub Packages' npm registry asks for a token even for a public package. With
`package_token: true` (from platform 1.22.0), every image
build can read the job's own GitHub token as the build secret
`github_token`. The caller must grant `packages: read`; the `packages: write`
above includes it. The package must be public, or give the app's
repository access.

1. In the app, an `.npmrc` that names the registry, and no token in it:

   ```ini title=".npmrc"
   @acme:registry=https://npm.pkg.github.com
   //npm.pkg.github.com/:_authToken=${NODE_AUTH_TOKEN}
   ```

2. In the Dockerfile, mount the secret in the one step that installs:

   ```dockerfile title="Dockerfile"
   COPY package.json package-lock.json .npmrc ./
   RUN --mount=type=secret,id=github_token,env=NODE_AUTH_TOKEN,required=true npm ci
   ```

3. In the caller, add `package_token: true` under `with:`.

The token exists only while that `RUN` runs. It is not in the image, its
history or the bake file in the job log. Never copy it into an `ARG`, an
`ENV` or a file. Without `package_token`, a build with `required=true` stops
with `secret github_token: not found`.

## Roll back an app

Run the same command with the earlier commit (a release made by
`create_release` lists it), on the server:

```bash title="Prod server, as root"
quarantine app deploy billing --ref <earlier-sha>
```

The image with that tag must still be in the registry.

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
  gh workflow run deploy.yml -R QualiSoft/billing --ref v2026.08.12-1
  ```

  A commit from before you added `workflow_dispatch:` cannot be started
  this way. Make a branch from it, add the trigger there in one commit,
  push the branch, and start the workflow on it:

  ```bash title="Laptop, in the billing repository"
  git switch -c redeploy-old <older-sha>
  # add "workflow_dispatch:" under "on:" in .github/workflows/deploy.yml
  git commit -am "Allow deploying this commit by hand"
  git push -u origin redeploy-old
  gh workflow run deploy.yml -R QualiSoft/billing --ref redeploy-old
  ```

  The run builds and deploys the branch's new commit (`github.sha`), whose
  code is the same as the older commit's; only the workflow file differs.
