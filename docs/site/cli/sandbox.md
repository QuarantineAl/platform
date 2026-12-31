---
title: quarantine sandbox
description: Start and remove a pull request's preview of one app, and the reusable pr-sandbox workflows that call it.
sidebar:
  order: 13
---

```text
quarantine sandbox up <app> <pr> --ref <sha>
quarantine sandbox down <app> <pr>
```

A preview of one pull request, at `https://pr-<pr>-<app>.<domain>`, on the
server it runs on. It is a compose project of its own, `pr-<pr>-<app>`,
and is not in the manifest, so `quarantine start` and `status` leave it
alone. The platform's `pr-sandbox-up.yml` and `pr-sandbox-down.yml`
workflows run these commands. From platform 1.8.0.
[PR sandboxes](../guides/pr-sandboxes.md) explains how previews work.

```bash title="Dev server, as root"
quarantine sandbox up billing 153 --ref 0123456789abcdef0123456789abcdef01234567
quarantine sandbox down billing 153
```

## up

1. Checks that the app is in the catalog, that `<pr>` is a number and that
   `--ref` is a full commit (40 hex characters).
2. Runs `docker compose up -d` for the app's compose file in the project
   `pr-153-billing`, with `SUBDOMAIN=pr-153-billing`,
   `QUARANTINE_PREVIEW=pr-153-billing` and `BILLING_VERSION=<sha>`. For an
   app with `needs_oidc: true` it adds the platform's oauth2-proxy compose
   file too. `QUARANTINE_PREVIEW` is set only for previews, so the compose
   file can keep a preview away from the app's secrets
   ([Secrets](../guides/secrets.md#keep-secrets-out-of-pr-previews)).
   For an app with `needs_db: true` and `sandbox_db: own`, it first creates
   the preview's own database (see [A database per preview](#a-database-per-preview))
   and also sets `DATABASE_NAME_<APP>` to its name.
3. For an app with `needs_oidc: true`, adds the sign-in redirect
   `https://pr-153-billing.<domain>/oauth2/callback` to the app in
   Zitadel.
4. Prints the preview's address, and only that, on stdout.

Running it again for a new commit replaces the containers; adding the same
redirect again does nothing.

## down

Runs `docker compose down -v` for the same project, which **deletes its
containers and volumes**, then removes the redirect. For an app with
`needs_bucket: true`, it then deletes every file under `pr-<pr>-<app>/` in
the app's Garage bucket, with the app's own key. The bucket itself, and
the files the app's own deployment keeps, stay. Last, it drops the
preview's own database (an app with `sandbox_db: own`). A failure to remove
the redirect, the files or the database still fails the command, so
leftovers get noticed.
The app must still be in the catalog.

## gc

```text
quarantine sandbox gc
```

Drops each preview database whose preview (the compose project
`pr-<n>-<app>`) no longer exists, for example because the runner was offline
when the pull request closed, or `sandbox_db: own` was removed from the
app's entry while previews ran. It keeps:

- the database of a running preview, however old;
- a database that `sandbox up` created or reused in the last hour, as that
  up may still be starting the containers (`QUARANTINE_SANDBOX_GC_MIN_AGE`,
  in seconds, changes the hour; keep it longer than your slowest
  `sandbox up`, image pulls included);
- every database that `sandbox up` did not create. `sandbox up` marks a
  preview database with a comment (`quarantine-preview app=<app> pr=<n>
  created=<time>`), and gc, `sandbox down` and `sandbox up` act only on
  databases with that mark (or on one whose `sandbox up` stopped between
  creating and marking it: named `<role>_pr_<n>`, owned by `<role>`, no
  comment). So app `foo-pr-3`'s own database, also called
  `foo_pr_3`, is never taken for a preview of `foo`, and `quarantine start`
  refuses to give app `foo-pr-3` a database that is a preview's.

Prints how many it dropped. A database that fails to drop is reported, the
others still go, and gc then fails. gc drops a database only while its
mark is the one it listed, so a preview that `sandbox up` starts again
meanwhile keeps its new database.

## A database per preview

By default the preview of a `needs_db` app uses the app's own database, so it
can change that data. With `sandbox_db: own` in the app's catalog entry, each
preview gets an empty database of its own:

```yaml title="catalog.org.yaml"
  - name: billing
    needs_db: true
    sandbox_db: own
```

| | The app | Its preview `pr-153-billing` |
|---|---|---|
| Database | `billing` | `billing_pr_153`, created by `sandbox up`, dropped by `sandbox down` |
| Role and password | `billing`, `DATABASE_PASSWORD_BILLING` | the same |
| `DATABASE_NAME_BILLING` | not set | `billing_pr_153` |

The app's compose file passes the name on, with the app's own database as
the default:

```yaml title="apps/first-party/billing/compose.yaml"
    environment:
      DATABASE_NAME: ${DATABASE_NAME_BILLING:-billing}
```

`sandbox up` refuses to start the preview when the compose file never
mentions `DATABASE_NAME_BILLING`, when `sandbox_db` has another value than
`own`, or when the app lacks `needs_db: true`: each would leave the preview
on the app's own data without a word.

The preview's database starts empty: the app creates its tables at start,
as it does on a new environment. Later pushes keep its data while the
preview runs; a preview that is not running (a reopened pull request, say)
starts from an empty database again. Only the app's role (and the metrics
agent's) may connect to it, and it has the same connection limit as the
app's role, shared with the app itself.

`sandbox down` drops the database last, after the containers, the redirect
URI and the files. If the drop fails, the command fails, and the next
`sandbox gc` drops the database. Nothing runs gc for you: run it by hand
after a failed `sandbox down`, or from a schedule (a cron entry on the
server) if pull requests often close while the runner is offline. After you remove `sandbox_db: own` from an app,
`sandbox down` no longer drops its previews' databases: run `sandbox gc`
once the previews are gone.

## The pr-sandbox workflows

Call both from the app's repository, at the release your server runs:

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
    if: github.event.action != 'closed' && github.event.pull_request.head.repo.full_name == github.repository
    uses: QuarantineAl/platform/.github/workflows/pr-sandbox-up.yml@v1.33.0
    with:
      app: billing
      environment: dev
      pr_number: ${{ github.event.pull_request.number }}
      ref: ${{ github.event.pull_request.head.sha }}
      images: '[{"name": "backend", "context": "backend"}, {"name": "frontend", "context": "frontend"}]'

  down:
    if: github.event.action == 'closed' && github.event.pull_request.head.repo.full_name == github.repository
    uses: QuarantineAl/platform/.github/workflows/pr-sandbox-down.yml@v1.33.0
    with:
      app: billing
      environment: dev
      pr_number: ${{ github.event.pull_request.number }}
```

`pr-sandbox-up.yml` builds and pushes the images with the tags `pr-<n>` and
`<ref>`, runs `quarantine sandbox up`, and keeps one comment on the pull
request up to date: building, then ready (the preview's address, the commit
and the time) or failed (a link to the logs). Later pushes edit the same
comment. `pr-sandbox-down.yml` runs `quarantine sandbox down` and marks the
comment as removed; the images stay in the registry. Without
`pull-requests: write` the preview still comes up and goes away, only
without the comment.

| Input | Workflow | Default | Meaning |
|---|---|---|---|
| `app` | both | required | The app's name in the catalog |
| `environment` | both | required | Which server; its runner has the label `quarantine-<environment>`. Use the same one for up and down. |
| `pr_number` | both | required | The pull request's number |
| `ref` | up | required | Commit to build, 40 hex characters (`github.event.pull_request.head.sha`) |
| `images` | up | one image at the repository root | Same format as in [`deploy-app.yml`](app-deploy.md#the-deploy-app-workflow) |
| `image_prefix` | up | `ghcr.io/<repository owner, lower case>` | Where images go |
| `package_token` | up | `false` | Same as in [`deploy-app.yml`](app-deploy.md#packages-from-github-packages) |
| `rebuild_hint` | up | `Rebuilt on every push while the PR is ready for review, with its own empty data.` | The first sentence of the small print under a ready preview. Set it when the caller builds previews only on request, for example `Comment /preview-web to build again.` |

Things to know:

- **Images.** The default builds one image from the repository root. An app
  with a backend and a frontend image must pass `images`, as above.
- **No secrets in `build_args`.** `pr-sandbox-up.yml` prints them in the
  job log (and they stay in the image's history). The only secret a build
  can get is the job's GitHub token, with `package_token`.
- **The server's release.** The workflows run the `quarantine` command of
  the release the server runs (`/opt/quarantine/core/current`, or
  `/opt/quarantine/repo` in the fork layout). `sandbox` exists from 1.8.0,
  so the server must run 1.8.0 or newer.
- **Trusted code only.** The runner is root on the server. The `if:` lines
  above skip pull requests from forks.
