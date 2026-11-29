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

:::caution[Written for one organization]
The reusable workflows in `QuarantineAl/.github` (`pr-sandbox-up.yml`,
`pr-sandbox-down.yml` and the `build-push-images` action they use) are
currently written for the QuarantineAl organization: the image registry
(`ghcr.io/quarantineal/...`), the base domain and the GitHub owner are fixed
in them. To use them for your organization, copy them into your own
`.github` repository and change those values, or write your own. The example
below calls your copy, `QualiSoft/.github`.
:::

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
    if: github.event.action != 'closed' && (github.event.pull_request.base.ref == 'develop' || github.event.pull_request.base.ref == 'main')
    uses: QualiSoft/.github/.github/workflows/pr-sandbox-up.yml@main
    with:
      app: billing
      environment: ${{ github.event.pull_request.base.ref == 'develop' && 'dev' || 'prod' }}
      pr_number: ${{ github.event.pull_request.number }}
      ref: ${{ github.event.pull_request.head.sha }}
    secrets: inherit

  down:
    if: github.event.action == 'closed' && (github.event.pull_request.base.ref == 'develop' || github.event.pull_request.base.ref == 'main')
    uses: QualiSoft/.github/.github/workflows/pr-sandbox-down.yml@main
    with:
      app: billing
      environment: ${{ github.event.pull_request.base.ref == 'develop' && 'dev' || 'prod' }}
      pr_number: ${{ github.event.pull_request.number }}
    secrets: inherit
```

Requirements on the app:

- Images: by default the workflow builds two, from `backend/` and
  `frontend/`. Pass the optional `images` input (same format as in
  [`deploy-app.yml`](apps/deploy.md#inputs)) for any other shape.
- Its compose fragment templates every hostname, container name and Traefik
  router name from `${SUBDOMAIN}` (in `apps/first-party/billing/compose.yaml`).
- If `needs_oidc: true`, its oauth2-proxy block is `${SUBDOMAIN}`-templated too
  ([Add OIDC to an app](apps/add-oidc.md)).
- Sandboxes only run trusted code: the runner is root-equivalent on the VM.

## What pr-sandbox-up.yml does

Inputs: `app`, `environment`, `pr_number`, `ref` (all required), and
`images` (optional, defaults to `backend` and `frontend`).

```mermaid
sequenceDiagram
  participant GH as Pull request event
  participant R as Runner [self-hosted, quarantine-<env>]
  participant GHCR as ghcr.io
  participant VM as /opt/quarantine/repo
  participant Z as Zitadel
  GH->>R: opened / synchronize / reopened
  R->>GHCR: build + push <app>-<image>:pr-<n> for each image
  R->>VM: git pull --ff-only, read needs_oidc from catalog.yaml and catalog.org.yaml
  R->>VM: docker compose -p pr-<n>-<app> --env-file environments/<env>/.env<br/>-f apps/first-party/<app>/compose.yaml [-f infra/edge/oauth2-proxy/compose.yaml]<br/>--profile <app> up -d  (SUBDOMAIN=pr-<n>-<app>)
  opt needs_oidc
    R->>Z: quarantine app add-redirect <app> https://pr-<n>-<app>.<domain>/oauth2/callback
  end
  R->>GH: comment "Preview: https://pr-<n>-<app>.<domain>"
```

- The Compose project `pr-<n>-<app>` is the isolation unit: its own containers,
  network and volumes.
- It is not in any manifest, so `quarantine start` and `quarantine status`
  ignore it.
- Every push rebuilds `:pr-<n>` and re-runs `up -d`. Re-adding the same redirect
  URI is a no-op.
- The sandbox shares the app's Zitadel application (same client id/secret) and
  session cookie, so someone signed in to the persistent instance is signed in
  to its sandboxes. The same role check applies: only people with a role on
  the app's Zitadel project get in.

## What pr-sandbox-down.yml does

Inputs: `app`, `environment`, `pr_number`. On `closed` (merged or not):

1. `docker compose -p pr-<n>-<app> ... down -v`: containers **and volumes** are
   deleted.
2. If `needs_oidc`, `quarantine app remove-redirect <app> <callback>`. A failure
   here fails the job, so a stale URI is noticed.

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
cd /opt/quarantine/repo
docker compose --project-name pr-153-billing \
  -f apps/first-party/billing/compose.yaml -f infra/edge/oauth2-proxy/compose.yaml \
  --profile billing down -v
quarantine app remove-redirect billing https://pr-153-billing.dev.qualisoft.example/oauth2/callback
```

## Known gaps

- No database of its own: a sandbox runs with the environment's `.env`, so
  the sandbox of a `needs_db` app uses the persistent instance's database.
  That means a sandbox can change that data.
- Each sandbox takes the memory limits of the app's compose file, which adds
  up on a small VM when several PRs are open.
