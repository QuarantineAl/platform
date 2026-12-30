---
title: PR sandboxes
description: Per-pull-request preview environments - how pr-sandbox-up and pr-sandbox-down work, and how to inspect or clean one up.
sidebar:
  order: 20
---

An app can get a live preview of every pull request at
`https://pr-<n>-<app>.<domain>`. The sandbox runs on the same VM as the
environment it targets, next to the persistent deployment, sharing its Traefik,
wildcard certificate, Zitadel and (for OIDC apps) the app's Zitadel
application. The examples below use the example app `billing` of the
example organization QualiSoft.

## Which environment

The caller decides from the PR's **base branch**:

| Base branch | Sandbox on | Hostname |
|---|---|---|
| `develop` | dev VM | `pr-<n>-<app>.dev.qualisoft.example` |
| `main` | prod VM | `pr-<n>-<app>.qualisoft.example` |
| anything else | no sandbox | |

No DNS or certificate work is needed per PR: the environment's wildcard
certificate already covers the hostname.

## Wiring it into an app

From platform 1.8.0 the platform ships `pr-sandbox-up.yml` and
`pr-sandbox-down.yml` as reusable workflows. They run
[`quarantine sandbox up` and `down`](../cli/sandbox.md) on the server, so
the server must run 1.8.0 or newer. Their inputs are listed on that page.

```yaml title="QualiSoft/billing: .github/workflows/pr-preview.yml"
name: PR preview

on:
  pull_request:
    types: [opened, synchronize, reopened, closed]

permissions:
  contents: read
  packages: write
  pull-requests: write

jobs:
  up:
    if: github.event.action != 'closed' && (github.event.pull_request.base.ref == 'develop' || github.event.pull_request.base.ref == 'main') && github.event.pull_request.head.repo.full_name == github.repository
    uses: QuarantineAl/platform/.github/workflows/pr-sandbox-up.yml@v1.27.0
    with:
      app: billing
      environment: ${{ github.event.pull_request.base.ref == 'develop' && 'dev' || 'prod' }}
      pr_number: ${{ github.event.pull_request.number }}
      ref: ${{ github.event.pull_request.head.sha }}

  down:
    if: github.event.action == 'closed' && (github.event.pull_request.base.ref == 'develop' || github.event.pull_request.base.ref == 'main') && github.event.pull_request.head.repo.full_name == github.repository
    uses: QuarantineAl/platform/.github/workflows/pr-sandbox-down.yml@v1.27.0
    with:
      app: billing
      environment: ${{ github.event.pull_request.base.ref == 'develop' && 'dev' || 'prod' }}
      pr_number: ${{ github.event.pull_request.number }}
```

Requirements on the app:

- Images: by default the workflow builds one, from the root of the app's
  repository. An app with a backend and a frontend image passes the
  `images` input (same format as in
  [`deploy-app.yml`](../cli/app-deploy.md#the-deploy-app-workflow)), for
  example
  `'[{"name": "backend", "context": "backend"}, {"name": "frontend", "context": "frontend"}]'`.
- Its compose fragment templates every hostname, container name and Traefik
  router name from `${SUBDOMAIN}` (in `apps/first-party/billing/compose.yaml`).
- If `needs_oidc: true`, its oauth2-proxy block is `${SUBDOMAIN}`-templated too
  ([Add OIDC to an app](apps/add-oidc.md)).
- Sandboxes only run trusted code: the runner is root-equivalent on the VM.

## What pr-sandbox-up.yml does

Inputs: `app`, `environment`, `pr_number`, `ref` (all required), and
`images`, `image_prefix` and `package_token` (optional; see
[`quarantine sandbox`](../cli/sandbox.md#the-pr-sandbox-workflows)).

```mermaid
sequenceDiagram
  participant GH as Pull request event
  participant R as Runner [self-hosted, quarantine-<env>]
  participant GHCR as ghcr.io
  participant VM as quarantine on the VM
  participant Z as Zitadel
  GH->>R: opened / synchronize / reopened
  R->>GH: comment "Preview building" (commit, link to the logs)
  R->>GHCR: build + push each image, tags :pr-<n> and :<ref>
  R->>VM: quarantine sandbox up <app> <n> --ref <ref>
  VM->>VM: docker compose -p pr-<n>-<app> ... up -d  (SUBDOMAIN=pr-<n>-<app>)
  opt needs_oidc
    VM->>Z: add redirect https://pr-<n>-<app>.<domain>/oauth2/callback
  end
  R->>GH: edit the comment: "Preview ready" (link, commit, time) or "Preview failed" (logs)
```

The pull request has one preview comment, edited in place as the preview
changes: building, then ready (a table with the link
`https://pr-<n>-<app>.<domain>`, the commit and the time) or failed (with a
link to the logs), and "Preview removed" once the pull request closes.

- The Compose project `pr-<n>-<app>` is the isolation unit: its own containers,
  network and volumes.
- It is not in any manifest, so `quarantine start` and `quarantine status`
  ignore it.
- Every push rebuilds the images and re-runs `up -d` with that push's
  `:<ref>` image. Re-adding the same redirect URI is a no-op.
- The sandbox shares the app's Zitadel application (same client id/secret) and
  session cookie, so someone signed in to the persistent instance is signed in
  to its sandboxes. The same role check applies: only people with a role on
  the app's Zitadel project get in.

## What pr-sandbox-down.yml does

Inputs: `app`, `environment`, `pr_number`. On `closed` (merged or not) it
runs `quarantine sandbox down <app> <n>`:

1. `docker compose -p pr-<n>-<app> ... down -v`: containers **and volumes** are
   deleted.
2. If `needs_oidc`, the redirect URI is removed. A failure here fails the
   job, so a stale URI is noticed.
3. If `needs_bucket`, every file under `pr-<n>-<app>/` in the app's Garage
   bucket is deleted (see [Object storage](apps/garage.md)). A failure here
   fails the job too.

## Inspecting and cleaning up by hand

```bash title="dev server: list sandboxes"
docker compose ls --all | grep '^pr-'
quarantine app list-redirects billing
```

```bash title="dev server: containers of one sandbox, then the logs of one"
docker ps --filter label=com.docker.compose.project=pr-153-billing
docker logs -f <container-name>
```

If a PR closed but its sandbox stayed (for example the runner was offline), tear
it down the way the workflow does:

:::danger
`down -v` deletes the sandbox's volumes.
:::

```bash title="dev server, for PR 153 of billing"
quarantine sandbox down billing 153
```

## Known gaps

- No database of its own unless the app asks: by default the sandbox of a
  `needs_db` app uses the persistent instance's database, so it can change
  that data. Set `sandbox_db: own` in the app's catalog entry to give each
  sandbox an empty database of its own
  ([A database per preview](../cli/sandbox.md#a-database-per-preview)).
- The same secrets as the app: a sandbox loads the app's
  `apps/<app>.env` unless the compose file names
  `apps/<app>${QUARANTINE_PREVIEW:+-preview}.env` instead
  ([Keep secrets out of PR previews](secrets.md#keep-secrets-out-of-pr-previews)).
- Each sandbox takes the memory limits of the app's compose file, which adds
  up on a small VM when several PRs are open.
