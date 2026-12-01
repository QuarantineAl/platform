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
| `host prune` | removes unused images and build cache older than 3 days |

## host setup

Run it once on each server, as root. Running it again changes nothing that
is already in place.

```bash title="Dev server, as root"
quarantine host setup
```

It does four things:

1. **Switches on Docker's live-restore.** With it on, containers keep
   running while Docker itself restarts. Docker reads this setting on a
   reload, so nothing restarts for it.
2. **Caps each container's log at 3 files of 10 MB.** Docker reads this only
   when it starts, so setup restarts Docker once. Thanks to step 1 the
   containers keep running. The cap applies to a container the next time it
   is created, which every deploy does.
3. **Caps the system journal at 500 MB.**
4. **Schedules `host prune` every night** at about 04:00
   (`systemctl list-timers quarantine-prune.timer`).

Settings already in `/etc/docker/daemon.json` stay. A log size you set
yourself is kept, and if you use a log driver other than Docker's default
(`json-file`), setup leaves your log settings alone. The first time it
changes the file, setup keeps the original as
`/etc/docker/daemon.json.before-quarantine`.

Setup takes the same lock as a deploy, so it does not restart Docker in the
middle of one. It does not wait for the lock: if a deploy is running, run it
again when the deploy is done.

## host prune

```bash title="Dev server, as root"
quarantine host prune
```

Removes images that no container uses and build cache, both only when they
are more than 3 days old. It never touches volumes, so no data is lost. To
roll back to an older image, a deploy pulls it again from the registry.

`journalctl -u quarantine-prune.service` shows what each nightly run
removed.
