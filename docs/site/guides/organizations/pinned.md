---
title: Pin a platform release
description: Keep only your own files in your repository and pin one platform release in quarantine.yaml. Servers fetch that release; you upgrade and roll back by changing one line.
sidebar:
  order: 5
---

There are two ways to run the platform from your organization's repository:

- **A copy** (the "fork layout"): your repository holds the platform's
  files plus your own, and you merge each release into it. This is what
  [Use the platform for your organization](start.md) and
  [Take a platform update](upgrade.md) describe.
- **A pin** (the "pinned layout", from platform 1.8.0): your repository
  holds only your own files, and `quarantine.yaml` names the one platform
  release it runs on. Each server fetches that release by itself.

This page is about the pin. The copy keeps working until platform 2.0.0;
to move a server from a copy to a pin, see
[`quarantine migrate-to-pinned`](../../cli/migrate-to-pinned.md).

The examples use the company QualiSoft and its repository
`QualiSoft/platform`. `X.Y.Z` stands for the release you pin.

## Your repository

```text
QualiSoft/platform (private)
├── quarantine.yaml                     which platform release to run
├── environments/
│   ├── dev/                            manifest.yaml, settings.env,
│   │                                   secrets.sops.yaml, overrides/, …
│   └── prod/ …
├── apps/first-party/billing/           your own apps
├── catalog.org.yaml
├── extensions/                         your own commands and hooks
├── .sops.yaml
├── .gitignore
└── .github/workflows/deploy.yml        calls the platform's deploy workflow
```

No `bin/`, `lib/`, `infra/` or other platform files: those come from the
release you pin. [What is yours and what is the platform's](what-goes-where.md)
explains each of your files; they work the same way here.

An environment has no `compose.yaml` in this layout. `quarantine start`
writes `compose.generated.yaml` from the manifest and refuses to run while
`environments/<env>/compose.yaml` exists
([how the file is put together](overrides.md#how-the-compose-file-is-put-together)).

## quarantine.yaml

```yaml title="quarantine.yaml"
core:
  version: X.Y.Z
  commit: <the commit of tag vX.Y.Z, 40 hex characters>
  # source: https://github.com/QuarantineAl/platform.git
schema: 1
disable: []
```

| Key | Meaning |
|---|---|
| `core.version` | The release, as `X.Y.Z` with no `v`. The server fetches the tag `vX.Y.Z`. |
| `core.commit` | The commit that tag points at: 40 lower-case hex characters. |
| `core.source` | Optional. Where to fetch the platform from. The default is the public platform; point it at your own fork only as a last resort. |
| `schema`, `disable` | As before; see [Change a platform service](overrides.md#3-leave-a-service-out). |

Find the commit of a release with git, on your laptop. Put the release
in place of `X.Y.Z`:

```bash title="Laptop"
git ls-remote https://github.com/QuarantineAl/platform.git 'refs/tags/vX.Y.Z^{}'
```

The first word it prints is the commit. A server refuses a release whose
tag does not point at the pinned commit, with
`tag vX.Y.Z at <source> is commit <A>, but the org pins <B>; refusing (was the tag moved?)`.
So a tag that is moved later, by mistake or by an attacker, never reaches
your servers.

## The server

```text
/opt/quarantine/
├── core/
│   ├── W.V.U/            the previous release, kept for a rollback
│   ├── X.Y.Z/            a clone of tag vX.Y.Z; never edit it
│   └── current -> X.Y.Z
├── org/                  a clone of your repository, on main
├── keys/                 age keys and the deploy key
└── quarantine.yaml       this server: env, domain, email, org: /opt/quarantine/org
```

`/usr/local/bin/quarantine` points at
`/opt/quarantine/core/current/bin/quarantine`. A server keeps two releases:
the one in use and the one before it.

The server config names your repository with `org:`. With `repo:`
instead, the server uses the fork layout.

```yaml title="/opt/quarantine/quarantine.yaml (dev)"
org: /opt/quarantine/org
env: dev
domain: dev.qualisoft.example
email: admin@qualisoft.example
```

`quarantine version` prints the release in use: `platform X.Y.Z`, then
`vX.Y.Z`.

## Deploys

Your `deploy.yml` calls the platform's reusable workflow. Use the same
release in its `uses:` line as in `core.version` (below it is the newest
release when this page was written):

```yaml title=".github/workflows/deploy.yml"
name: Deploy platform

on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs:
      environment:
        description: Which server to deploy
        type: choice
        options: [dev, prod]
        default: dev

permissions:
  contents: read

jobs:
  deploy:
    uses: QuarantineAl/platform/.github/workflows/deploy-platform.yml@v1.8.0
    with:
      environment: ${{ github.event_name == 'workflow_dispatch' && inputs.environment || 'dev' }}
      ref: ${{ github.sha }}
```

A merge to `main` deploys dev; deploy prod by hand:

```bash title="Laptop"
gh workflow run deploy.yml -R QualiSoft/platform -f environment=prod
```

The job runs [`quarantine deploy`](../../cli/deploy.md) on the server's own
runner. That brings `/opt/quarantine/org` to the merged commit, fetches the
release it pins if the server does not have it yet, runs that release's
`check`, then its `start`, and only then points `core/current` at it.

App repositories call the platform's `deploy-app.yml`, `pr-sandbox-up.yml`
and `pr-sandbox-down.yml` workflows the same way; see
[`quarantine app deploy`](../../cli/app-deploy.md) and
[`quarantine sandbox`](../../cli/sandbox.md).

## Set up a new server

You need a repository with at least `quarantine.yaml` (the pin), a
`.sops.yaml` and a `.gitignore`. Start the last two from the platform's:

```bash title="Laptop, in qualisoft-platform"
curl -fsSLo .sops.yaml https://raw.githubusercontent.com/QuarantineAl/platform/v1.8.0/.sops.yaml
curl -fsSLo .gitignore https://raw.githubusercontent.com/QuarantineAl/platform/v1.8.0/.gitignore
```

Then follow [Use the platform for your organization](start.md) from step 2,
with these differences:

- Install with `--org` and your repository's SSH address. It clones your
  repository to `/opt/quarantine/org`, fetches the pinned release, and
  writes `org:` to the server config:

  ```bash title="Dev server, as root"
  curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/v1.8.0/install.sh \
    | QUARANTINE_DEPLOY_KEY=/opt/quarantine/keys/repo_deploy_key \
      bash -s -- --org git@github.com:QualiSoft/platform.git
  ```

- `quarantine init` writes no `compose.yaml` for the new environment;
  `quarantine start` generates the compose file from the manifest.
- Wherever the guide says `/opt/quarantine/repo`, use `/opt/quarantine/org`.
- Use the `deploy.yml` [above](#deploys), not `deploy.yml.example`.
- To add an app, put it in the manifest with `quarantine app add`; there
  is no `include:` line to add.

## Check your repository

The platform's [`quarantine check`](../../cli/check.md) runs from a copy
of the release you pin. On your laptop, or in your repository's CI, with
your `core.version` in the `--branch` tag:

```bash title="Laptop, in qualisoft-platform"
git clone --depth 1 --branch v1.8.0 https://github.com/QuarantineAl/platform.git ../platform-core
../platform-core/bin/quarantine check --org .
```

Every deploy runs the same check first, with the new release, and stops if
it fails.

## Upgrade

An upgrade is a pull request that changes `core.version` and `core.commit`
together. Read the release note of every release in between first,
especially "Do this by hand"
([releases page](https://github.com/QuarantineAl/platform/releases)).
Below, `X.Y.Z` is the new release.

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
git switch -c upgrade/core-vX.Y.Z
git ls-remote https://github.com/QuarantineAl/platform.git 'refs/tags/vX.Y.Z^{}'
```

Put the new version and that commit in `quarantine.yaml`, and the same tag
in `deploy.yml`'s `uses:` line. Then commit, push and open the pull request.
Merging it deploys dev; deploy prod by hand once dev looks right.

`quarantine core update` is for the fork layout. In the pinned layout the
pin is the update.

### Let Renovate open the pull request

[Renovate](https://docs.renovatebot.com/) can watch the platform's tags and
open the upgrade for you. Add this to your repository's `renovate.json`:

```json title="renovate.json"
{
  "customManagers": [
    {
      "customType": "regex",
      "description": "The platform release pinned in quarantine.yaml",
      "managerFilePatterns": ["/^quarantine\\.yaml$/"],
      "matchStrings": [
        "core:\\s*\\n\\s+version:\\s*(?<currentValue>\\d+\\.\\d+\\.\\d+)\\s*\\n\\s+commit:\\s*(?<currentDigest>[0-9a-f]{40})"
      ],
      "datasourceTemplate": "github-tags",
      "depNameTemplate": "QuarantineAl/platform",
      "extractVersionTemplate": "^v(?<version>\\d+\\.\\d+\\.\\d+)$"
    }
  ]
}
```

Renovate versions older than 41 call `managerFilePatterns` `fileMatch`,
and take the pattern without the slashes.

The pattern expects `version:` and then `commit:` right under `core:`, as
in the example above. It updates both lines in one pull request. Before you
merge, compare the commit with the `git ls-remote` line above; if they
differ, the deploy refuses the release, so nothing breaks, but fix the pin.
Renovate does not change `deploy.yml`'s `uses:` line through this manager;
its `github-actions` manager can, or change it by hand.

## Roll back

Revert the upgrade's pull request and deploy. The previous release is
still on the server, so nothing is fetched. As with a copy, a revert does
not undo what a release already did to data (a database migration, for
example); the release note says when going back is not safe.

`quarantine deploy` also goes back by itself when a release does not
start:

- If the new release's `check` fails, nothing is started and
  `core/current` stays as it was.
- If its `start` fails, the deploy puts `/opt/quarantine/org` back at the
  commit it was on, runs `start` again with the previous release, leaves
  `core/current` alone, and fails with
  `deploy failed; core/current still points at <previous>`.
  Some containers may have been recreated by the new release before that.
- Any other failure after the org was updated (a bad pin, a moved tag, a
  failed fetch) also puts the org back first.
- Only one deploy runs at a time per server. A second one fails at once
  with `another deploy is running (lock: /opt/quarantine/core/.deploy.lock)`.
- A deploy stopped with Ctrl-C, a closed SSH session or SIGTERM puts the
  org back and prints
  `deploy interrupted: org put back at <commit>; services may be half-started; core/current still points at <version> — run 'quarantine deploy' again or 'quarantine start'`.
  It does not start the previous release again: a cancel means stop.

## Things to know

- **A short gap on every upgrade.** Services that mount a config file from
  the platform (the OpenTelemetry collector, SigNoz's ClickHouse and
  keeper, Garage, SearXNG) are recreated each time the release changes,
  because the file's path includes the version. Expect a few seconds
  without them.
- **The deploy workflow leaves the runners alone.** It runs on one of
  them, so it skips them (`QUARANTINE_SKIP_RUNNER=true`). If a release
  changes them, the workflow warns; run `quarantine start` on the server
  over SSH.
- **Old paths.** A server moved by `migrate-to-pinned` keeps the link
  `/opt/quarantine/repo -> org`, so `cd /opt/quarantine/repo` still works.
- **The workflows use the server's release.** The platform's workflows
  call the `quarantine` command of the release the server runs
  (`core/current`), not the one in their `uses:` line. `app deploy`,
  `sandbox` and `deploy --ref` exist from 1.8.0, so a server must run 1.8.0
  or newer before an app or your `deploy.yml` uses them.

## Changing the platform's behaviour

You change what the platform does at one of three levels; use the lowest
one that works. [Change a platform service](overrides.md) shows each.

1. **A setting**: a key from the platform's `defaults.env`, set in
   `environments/<env>/settings.env`.
2. **An override**: `environments/<env>/overrides/<name>.yaml`, merged on
   top of one platform compose file. You own it: an upgrade can change what
   it sits on, and `quarantine check` warns when it names a service the new
   release no longer has.
3. **Leave a service out**: `disable:` in `quarantine.yaml`, and run your
   own under `apps/` if you need one. The platform promises nothing about a
   service you replaced. As a last resort, `core.source` can point at your
   own fork of the platform.

If you find yourself writing the same override as other organizations, ask
for a setting on
[QuarantineAl/platform](https://github.com/QuarantineAl/platform).

## What a release promises

These may change only in a new major version (2.0.0, 3.0.0, …), with the
steps in the release note's "Do this by hand":

- the layout of your repository and of `quarantine.yaml` (`schema`);
- every key in `defaults.env`;
- the names of the platform's services and components, which your
  overrides and `disable:` refer to;
- the extension commands and hooks, and the arguments they get;
- the inputs of the reusable workflows.

Anything else, such as how a service is set up inside its compose file, can
change in any release. `quarantine check` is how you find out before a
deploy does.
