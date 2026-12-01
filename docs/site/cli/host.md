---
title: quarantine host
description: Keep a server's disk from filling up with container logs, old images and build cache.
sidebar:
  order: 15
---

Every deploy and pull request preview leaves images and build cache behind,
and Docker keeps every line a container logs. Without limits a server's disk
slowly fills up. `host setup` sets the limits once; `host prune` cleans up
every night.

| Command | Mutates |
|---|---|
| `host setup` | `/etc/docker/daemon.json`, a journald setting, a systemd timer; restarts Docker once |
| `host prune` | removes old unused images and build cache |

## host setup

Run it once on each server, as root, when no deploy or CI job is running.
Running it again changes nothing that is already in place.

Run it at a quiet time on a server people use. While Docker restarts,
Traefik loses its connection to Docker and answers 404 for about 10
seconds, until it reads the routes again. The apps themselves keep
running.

```bash title="Dev server, as root"
quarantine host setup
```

It does four things:

1. **Switches on Docker's live-restore.** With it on, containers keep
   running while Docker itself restarts. Docker reads this setting on a
   reload, so nothing restarts for it.
2. **Caps each container's log at 3 files of 10 MB.** Docker reads this only
   when it starts, so setup restarts Docker once. Thanks to step 1 the
   containers keep running. A container gets the cap the next time it is
   created. Setup lists the running containers that do not have it yet;
   they get it at their next deploy that changes them, or when you run
   `docker compose up -d --force-recreate <service>` at a quiet time.
3. **Caps the system journal at 500 MB.**
4. **Schedules `host prune` every night** at about 04:00
   (`systemctl list-timers quarantine-prune.timer`).

Before it restarts anything, setup checks that Docker accepts the new
settings (`dockerd --validate`), and stops if a deploy or an image build is
running. If Docker does not come back after the restart, setup puts the old
settings back and restarts Docker with them.

Settings already in `/etc/docker/daemon.json` stay. A log size you set
yourself is kept, and if you use a log driver other than Docker's default
(`json-file`), setup leaves your log settings alone. If Docker is started
with `--live-restore`, `--log-driver` or `--log-opt` on its command line
(`systemctl cat docker`), setup stops: move those into `daemon.json` first.
The first time it changes the file, setup keeps the original as
`/etc/docker/daemon.json.before-quarantine`.

## host prune

```bash title="Dev server, as root"
quarantine host prune
```

Removes images that no container uses and that were built more than 3 days
ago, and build cache older than 3 days. It keeps the images the nightly
backup runs, so a backup never waits on the registry. It never touches
volumes, so no data is lost. To roll back to an older image, a deploy pulls
it again from the registry. If a deploy or an image build is running, it
skips that night and fails, so the skip shows in `systemctl --failed`.

`journalctl -u quarantine-prune.service` shows what each nightly run
removed.
