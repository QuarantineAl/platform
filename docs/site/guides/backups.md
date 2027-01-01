---
title: Backups and restore
description: What the nightly backup holds, where it goes, how to check it ran, and how to get data back.
sidebar:
  order: 15
---

`quarantine backup` saves an environment's data to a place off the VM, every
night. This page covers setting it up, checking it, and restoring. To lose
minutes of Postgres data instead of up to a day, add
[point-in-time recovery](point-in-time-recovery.md).

## What is in a backup

| Data | How it is saved |
|---|---|
| Every named Docker volume | Copied as files |
| The shared Postgres (Zitadel, n8n, ...) | One dump per database (`pg_dump -Fc`), plus the roles in `globals.sql`, so one app's database can be restored without rolling back the others. The raw `postgres-data` volume is skipped, because copying a running database's files gives a broken copy. PR previews' own databases are left out. |
| Every SQLite database inside those volumes | A clean copy taken through SQLite itself, for the same reason. They are found by file header, so an app does not have to declare anything. |
| `quarantine.yaml`, and any host folders your organization's [`extensions/hooks/backup-paths.sh`](organizations/what-goes-where.md#your-own-commands-and-hooks) prints | Copied as files |

Not saved: SigNoz volumes (telemetry) and volumes nobody named.

:::danger[Keep the age key somewhere else]
Backups are encrypted with a password stored in `secrets.sops.yaml`. That
file only opens with `/opt/quarantine/keys/age-<env>.txt`, which is **not**
in the backup. If the VM is lost and the age key was only on the VM, no
backup can be read. Keep a copy of the age key off the VM, and not only
inside an app that runs on this platform.
:::

## Set it up (once per environment)

You need a place to send backups to. Either:

- **A restic REST server on another machine**: `rest:http://10.0.0.1:8000/prod`
  (see [Run a backup server](#run-a-backup-server) below)
- **Another machine over SFTP**: `sftp:backup@10.0.0.1:/srv/backups/prod`
- **A path on this host** that is really another disk: `/mnt/backup-disk/prod`

A folder on the same physical disk as the VM protects against mistakes (a
bad deploy, a deleted volume) but not against that disk failing.

On a new server, you can also do this [from the panel](../cli/setup.md#email-and-backups).

```bash title="On the VM, as root"
quarantine backup init rest:http://10.0.0.1:8000/prod
```

`init` does four things:

1. Uses the backup password in `secrets.sops.yaml`. An environment made before
   1.40.0 has none yet: `init` generates it, which changes the file on the
   host; [commit it through a PR](secrets.md).
2. Saves the repository address in `/opt/quarantine/quarantine.yaml`.
3. For SFTP, creates an SSH key in `/opt/quarantine/keys/backup-ssh/` and
   prints the public half. Add it to the backup user's `authorized_keys` on
   the other machine, then run the same `init` command again.
4. Creates the repository and installs systemd timers that run
   `quarantine backup run` every night at 02:30 and
   [`quarantine backup drill`](#test-a-restore) on the first of each month.

Then take the first backup by hand and look at the result:

```bash
quarantine backup run
quarantine backup list
```

## Run a backup server

The simplest target is restic's own small server, in a container on the
machine that will hold the backups. It needs no system user and no SSH key.

```bash title="On the machine that stores backups"
mkdir -p ~/quarantine-backups
docker run -d --name quarantine-backup-server --restart always \
  --network host --user "$(id -u):$(id -g)" \
  -v ~/quarantine-backups:/data \
  restic/rest-server:0.15.0 rest-server --path /data --listen 10.0.0.1:8000 --no-auth
```

Replace `10.0.0.1` with an address **only the VM can reach** (the host's
side of the VM network). `--no-auth` means anything that can reach the port
can read and delete the encrypted backups, so never listen on a public or
shared network.

## Check that it runs

```bash
quarantine backup status
```

It prints when the last good backup finished and exits with an error if
that is more than 26 hours ago. `systemctl status quarantine-backup.service`
and `journalctl -u quarantine-backup.service` show the last run's output.

To be told when a night is missed, set `backup.ping_url` in
`/opt/quarantine/quarantine.yaml` to a "push" monitor URL (Uptime Kuma has
one). It is fetched after every good backup, so the monitor alerts when the
pings stop.

A run that saves the data but could not dump Postgres or copy a SQLite
database ends with an error and does not count as good. It is still stored,
marked `incomplete` in `backup list`, and `latest` never picks it.

## How long backups are kept

By default: one backup per day for the last 7 days, and one per week for
the last 4 weeks. Older ones are removed after each run. The last two
incomplete backups are also kept, to help find out what went wrong.

Keeping more backups costs little space. Each one only stores what changed
since the one before, so 11 backups take roughly the size of the data once,
plus the changes. Change the numbers in `/opt/quarantine/quarantine.yaml`:

```yaml
backup:
  keep_daily: 7
  keep_weekly: 4
  keep_monthly: 0
```

## Restore

Pick a backup with `quarantine backup list`. Use its ID, or `latest` for
the newest complete one.

### One app's volume

```bash
docker stop quarantine-vaultwarden
quarantine backup restore-volume latest quarantine-prod_vaultwarden-data
docker start quarantine-vaultwarden
```

This replaces everything in the volume with the backup's content, including
the clean SQLite copies. It refuses to run while a container uses the
volume, and asks you to type the volume name.

### One app's database

```bash
quarantine backup restore-db shop latest
```

This restores `shop` from the backup into a new database, `shop_restored`,
owned by the same role. `shop` itself, Zitadel and every other app keep
running unchanged. Look at the copy (for example with
`docker exec -it quarantine-postgres psql -U postgres -d shop_restored`),
then put it in place:

```bash
docker stop quarantine-shop          # every container of the app
quarantine backup restore-db shop --swap
docker start quarantine-shop
```

`--swap` renames `shop` to `shop_before_<time>` and `shop_restored` to
`shop` in one step. It refuses while anything is connected to either, and
asks you to type the database name. The old copy stays until you drop it
(the command prints how).

### Postgres

Every database, as it was in the backup. Stop the apps that use Postgres
first (Zitadel, n8n, ...): this replaces each of their databases.

```bash
quarantine backup restore latest /root/restore
cd /root/restore/staging/postgres
# The roles first. "already exists" errors are expected and harmless.
docker exec -i quarantine-postgres psql -U postgres -f - < globals.sql
for f in *.dump; do
  db="${f%.dump}"
  [ "$db" = postgres ] && continue
  docker exec quarantine-postgres psql -U postgres \
    -c "DROP DATABASE IF EXISTS \"$db\" WITH (FORCE)"
  # --create makes the database as it was: its owner, rights and settings.
  docker exec -i quarantine-postgres pg_restore -U postgres -d postgres --create --exit-on-error < "$f"
done
cd / && rm -rf /root/restore
```

Run `quarantine start` afterwards: it sets each app's connection rights on
its database again. `quarantine backup drill` restores the dumps the same
way, in a throwaway container. A backup taken before 1.20.0 holds one file,
`staging/postgres/dumpall.sql`, instead: load it with
`docker exec -i quarantine-postgres psql -U postgres -f - < dumpall.sql`.

### Look inside without changing anything

```bash
quarantine backup restore latest /root/restore
```

Nothing that is running is touched. The directory holds `volumes/`,
`staging/postgres/` (`<database>.dump` and `globals.sql`), `staging/sqlite/`
and `host/`. It contains
plain data: delete it when done.

### A whole VM

:::caution
This has not been rehearsed end to end. Treat it as an outline and expect
to adapt it.
:::

1. Install the platform and run `quarantine init --age-key-file <your copy>`
   ([New environment](environments/new-environment.md)).
2. `quarantine backup init <the same repository>`. The password comes from
   `secrets.sops.yaml` in git, so the existing repository opens. Over SFTP
   the new VM gets a new SSH key: add it on the backup server first.
   With `vpn: true`, put the VPN folder back now, before any `start`
   (see [VPN: Backups and restore](vpn.md#backups-and-restore)).
3. Start only Postgres, restore every database into it (see
   [Postgres](#postgres) above), then run `quarantine start`. Restoring Postgres first matters: `secrets.sops.yaml`
   holds a Zitadel token that only the old Zitadel database knows, so a
   start against an empty database is likely to fail.
4. Stop the apps, restore each volume as above, and `quarantine start` again.

## Test a restore

A backup nobody has restored is a guess.

```bash
quarantine backup drill
```

```text title="Output"
[quarantine] drill: restoring the latest nightly dumps into a throwaway Postgres
  n8n: 41 table(s)
  shop: 12 table(s)
  zitadel: 96 table(s)
[quarantine] drill passed in 74s
```

The drill restores the latest complete backup's Postgres dumps into an
empty Postgres in a container with no network, and checks that every dump
loads and every database answers. A backup from before 1.20.0 (one
`dumpall.sql`) fails the drill: run `quarantine backup run` first. With [point-in-time recovery](point-in-time-recovery.md)
on, it also restores the latest base backup and replays the WAL after it,
in another throwaway container, after `pgbackrest verify`. It never touches
the running Postgres; it needs free disk for one copy of the data.

It runs on the first of each month (after `backup init`). `backup status`
shows when one last passed and warns after 45 days. To be told when a drill
fails, set `backup.drill_ping_url` to a push monitor, like `ping_url`.

Volumes and SQLite files are not part of the drill: every few months,
restore one volume on dev (or into a throwaway directory with
`backup restore`) and open the app.
