---
title: quarantine migrate-to-pinned
description: Move a server once from the fork layout (one checkout at /opt/quarantine/repo) to the pinned layout (your repository at /opt/quarantine/org, platform releases under /opt/quarantine/core).
sidebar:
  order: 14
---

```text
quarantine migrate-to-pinned [--ref <sha>]
```

Moves one server from the fork layout (`repo:` in the server config, the
platform and your files in one checkout at `/opt/quarantine/repo`) to the
pinned layout described in
[Pin a platform release](../guides/organizations/pinned.md). Run it once
per server, dev first. Nothing else changes for the fork layout, which
keeps working until platform 2.0.0, so moving is optional.

## Before you run it

1. Your server runs platform 1.8.0 or newer (`quarantine version`), so
   that the command exists.
2. Your repository pins a release in `quarantine.yaml`
   ([how](../guides/organizations/pinned.md#quarantineyaml)), at 1.8.0 or
   newer. Without the pin the command refuses and changes nothing.
3. No environment has its own `compose.yaml`: delete
   `environments/<env>/compose.yaml` in your repository first
   ([Switch an environment](../guides/organizations/overrides.md#switch-an-environment-to-a-generated-compose-file)).
4. Commit everything the server wrote (`git -C /opt/quarantine/repo status`
   shows nothing under `environments/`).

Your repository can keep the platform's files while you move. Remove them
in a later pull request, once every server is moved.

## Run it

On the server, as root:

```bash title="Dev server, as root"
quarantine migrate-to-pinned
```

Or from your deploy workflow, inside the runner, with the commit being
deployed:

```bash title="Inside the deploy job, in /opt/quarantine/repo"
./bin/quarantine migrate-to-pinned --ref "$GITHUB_SHA"
```

With `--ref` (40 hex characters), the pin is read from that commit instead
of from the files on disk. Use it when the checkout on the server is older
than the commit that adds the pin: the checkout itself is moved forward
only by the deploy at the end.

## What it does

The checkout's own `quarantine` command cannot move the folder it runs
from, so the work is in two parts.

From the old command, nothing on the server changes yet:

1. Checks that the server config says `repo: /opt/quarantine/repo` and
   that the checkout is on `main`.
2. Runs `git fetch`, then refuses if `environments/<env>/compose.yaml`
   exists in the commit to deploy (`--ref`, or `origin/main`), or on disk
   but not in git, or with local changes. A tracked, unchanged copy that the
   commit to deploy deletes is fine: the deploy removes it.
3. Reads the pin, and refuses without one. With `--ref`, the checkout must
   be able to fast-forward to that commit.
4. Fetches the pinned release into `/opt/quarantine/core/<version>` (the
   same checks as [`deploy`](deploy.md)), then hands over to that release's
   command.

From the new release, holding the environment lock and the deploy lock:

5. Renames `/opt/quarantine/repo` to `/opt/quarantine/org`, and makes the
   link `/opt/quarantine/repo -> org`, so older workflows and your own
   `cd /opt/quarantine/repo` keep working. Compose projects keep their
   names, and volumes are not touched.
6. Points `/opt/quarantine/core/current` at the release, if it is not
   set yet.
7. Points `/usr/local/bin/quarantine` at
   `/opt/quarantine/core/current/bin/quarantine` (see below for the runner).
8. Changes `repo:` to `org: /opt/quarantine/org` in the server config.
9. Runs [`quarantine deploy`](deploy.md) (with `--ref` when given). The
   first start rewrites the compose file with the new paths, so the
   services that mount a config file from the platform or your repository
   are recreated once.

It never touches `/opt/quarantine/keys/`, `/opt/quarantine/tenants/` or
anything else in `/opt/quarantine`. It stops nothing.

**Run it again any time.** If it stops part way, the next run skips the
steps already done. On a migrated server (`org:` in the config) it only
checks the command link and runs `quarantine deploy`. If the deploy at the
end fails, the server is already migrated; fix the error and run it again.

## In the runner

Inside the CI runner, `/usr/local/bin` is the container's, not the
server's. The command then fixes the server's link through the server's
Docker socket: it starts a short-lived container from the runner's own
image (nothing is downloaded, no network) with the server's
`/usr/local/bin` mounted. If that fails, it prints the one command to run
on the server:

```text
[quarantine] WARN: running in a container: /usr/local/bin/quarantine here is not the server's, and fixing it through Docker failed (...). On the server, run once: ln -sfn /opt/quarantine/core/current/bin/quarantine /usr/local/bin/quarantine
```

Until the link is fixed, the old link still reaches a `quarantine` command
through `/opt/quarantine/repo -> org`, but only while your repository still
holds the platform's files. Fix it before you remove them. Check on the
server:

```bash title="Server, as root"
readlink /usr/local/bin/quarantine
```

It should print `/opt/quarantine/core/current/bin/quarantine`.

## The container watchdog (by hand)

Some servers run the container watchdog, a systemd timer installed by hand
from the checkout. Its unit files are links into
`/opt/quarantine/repo/infra/`, which stop working once your repository no
longer holds the platform's files. Right after the migration, as root on
each server that has them:

```bash title="Server, as root"
ls -l /etc/systemd/system/quarantine-container-watchdog.* \
      /etc/systemd/system/timers.target.wants/quarantine-container-watchdog.timer
```

If that lists nothing, the server has no watchdog; you are done.
Otherwise:

```bash title="Server, as root"
ln -sfn /opt/quarantine/core/current/infra/ci/github-runner/quarantine-container-watchdog.service /etc/systemd/system/
ln -sfn /opt/quarantine/core/current/infra/ci/github-runner/quarantine-container-watchdog.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable quarantine-container-watchdog.timer
systemctl restart quarantine-container-watchdog.timer
```

`enable` remakes the `timers.target.wants` link, which may still point into
`/opt/quarantine/repo/infra/`. The command prints a reminder of this at the
end.

## After every server is moved

1. Replace `.github/workflows/deploy.yml` with the one in
   [Pin a platform release](../guides/organizations/pinned.md#deploys).
2. Check that every server's command link points at `core/current` (above),
   and relink the watchdog where there is one.
3. Remove the platform's files from your repository in one pull request:
   every path that
   [What is yours and what is the platform's](../guides/organizations/what-goes-where.md#who-owns-which-path)
   lists as the platform's, plus `CHANGELOG.md`. Keep `.gitignore`.
4. Move each app repository to the platform's workflows:
   [`app deploy`](app-deploy.md#the-deploy-app-workflow) and
   [`sandbox`](sandbox.md#the-pr-sandbox-workflows).

## Errors

| Error | Fix |
|---|---|
| `no /opt/quarantine/repo/quarantine.yaml: the org must pin a core release (core.version, core.commit) before migrate-to-pinned` | Add the pin and merge it, or pass `--ref` with the commit that adds it |
| `environments/dev/compose.yaml exists at origin/main; ...` | Delete it in your repository first |
| `repo: in /opt/quarantine/quarantine.yaml is ..., but migrate-to-pinned only moves /opt/quarantine/repo` | Only the standard path is supported; move the checkout there first |
| `both /opt/quarantine/repo and /opt/quarantine/org exist; ...` | Find out which one the server uses and move the other away |
| `the server is migrated, but deploy failed; ...` | Fix the error above it, then run `quarantine migrate-to-pinned` again |
