---
title: Point-in-time recovery
description: Put the shared Postgres back as it was at any second of the last two weeks, with pgBackRest and a repository off the server.
sidebar:
  order: 15
---

The [nightly backup](backups.md) dumps each database once a day, so a
restore from it loses up to a day. With point-in-time recovery on, Postgres
can be put back as it was at any second of the last 14 days, losing at most
about two minutes. It is opt-in: nothing of it runs until you set it up.

| | Nightly dumps | Point-in-time recovery |
|---|---|---|
| Restores | One database, or all | All databases together |
| To | The night of a backup | Any second in the window |
| Loses at most | A day | About two minutes |
| Needs | `backup init` | `backup init` first, then a repository for pgBackRest and `backup pitr-init` |

Keep the nightly dumps either way: they are what puts **one** app's
database back ([`backup restore-db`](backups.md#one-apps-database)).
Point-in-time recovery always rolls back every database at once, Zitadel's
included.

## How it works

- Postgres copies each finished WAL file (its log of every change) into a
  spool volume. Until `pitr-init` switches it on, that copy does nothing.
  Once `pitr-init` has run, a file is finished at least every minute
  (`backup.pitr_archive_timeout`).
- Every minute, `quarantine backup pitr-push` sends the spool to the
  repository with [pgBackRest](https://pgbackrest.org/).
- Every night, `quarantine backup pitr-backup` takes a base backup: a full
  one once a week, the changes since that full one the other nights.
- A restore copies the last base backup before the time you pick, then
  replays the WAL up to that second.

Everything in the repository is encrypted on the server with
`.core.backup.pitr_cipher_pass` from `secrets.sops.yaml`. Base backups and
WAL are kept 14 days (`backup.pitr_retention_days`).

pgBackRest runs from an image built on the server the first time it is
needed: the server's own Postgres image plus Alpine's `pgbackrest` package
(`infra/data/pgbackrest/Dockerfile`), so it restores with exactly the
Postgres version that wrote the data. Each command runs in a container
that is removed afterwards; no new service runs all the time.

## Choose a repository

Off the server, so it survives losing the server, and not the platform's
own Garage. One of:

| Repository | `pitr-init` argument |
|---|---|
| S3 or an S3-compatible service | `s3:<endpoint>/<bucket>[/<path>]`, for example `s3:s3.eu-central-1.example.com/acme-pitr/prod` |
| Another machine over SFTP | `sftp:<user>@<host>:/<path>`, for example `sftp:backup@10.0.0.1:/srv/pitr/prod` |
| A path on the server that is another disk | `/mnt/backup-disk/pitr/prod` |

Plan for about two full copies of the database plus two weeks of WAL. The
nightly backup's repository can be the same machine or bucket, in another
folder.

Settings in `/opt/quarantine/quarantine.yaml`, all optional:

```yaml
backup:
  pitr_s3_region: eu-central-1   # s3; default us-east-1
  pitr_s3_uri_style: path        # s3; "host" (default) or "path", as your provider says
  pitr_sftp_port: 2222           # sftp; default 22
  pitr_retention_days: 14
  pitr_archive_timeout: 60s      # longest a WAL file stays open; rerun pitr-init after a change
```

## Set it up (once per environment)

Run `quarantine start` with this release first: it gives Postgres its WAL
spool. Then, on the server, as root:

```bash title="S3: the key is read from the environment, never typed on the command line"
read -rp 'S3 access key: ' PITR_S3_KEY
read -rsp 'S3 secret key: ' PITR_S3_KEY_SECRET; echo
PITR_S3_KEY="$PITR_S3_KEY" PITR_S3_KEY_SECRET="$PITR_S3_KEY_SECRET" \
  quarantine backup pitr-init s3:s3.eu-central-1.example.com/acme-pitr/prod
```

```bash title="SFTP or a local disk"
quarantine backup pitr-init sftp:backup@10.0.0.1:/srv/pitr/prod
```

`pitr-init`:

1. Generates the encryption password and, for S3, stores the key, in
   `secrets.sops.yaml`. This changes the file on the server;
   [commit it through a PR](secrets.md).
2. For SFTP, creates an SSH key in `/opt/quarantine/keys/pitr-ssh/`,
   records the server's host key, and prints the public key. Add it to the
   backup user's `authorized_keys` on the other machine, then run the same
   `pitr-init` again.
3. Builds the pgBackRest image, switches archiving on, creates the
   repository and checks that a WAL file reaches it. If the check fails on
   a first run, archiving goes off again and nothing is saved in
   `quarantine.yaml`. If point-in-time recovery was already on, it stays as
   it was, and the WAL not yet sent stays in the spool. When it moves to
   another repository, `backup status` fails until `pitr-backup` has taken
   a base backup there.
4. Installs systemd timers: `quarantine-pitr-push` every minute,
   `quarantine-pitr-backup` every night at 03:15, and the monthly
   [drill](backups.md#test-a-restore).

Then take the first full backup, and run a drill to see that it restores:

```bash
quarantine backup pitr-backup full
quarantine backup drill
```

Switching archiving on or off never restarts Postgres.

## Check that it runs

`quarantine backup status` also reports point-in-time recovery, and fails
when archiving is off, when a WAL file has waited more than 15 minutes to
be sent, or when the last base backup is more than 26 hours old.

WAL that cannot be sent waits in the spool volume and grows with every
change, until the disk is full. Watch `backup status` (or its
`ping_url`), and with observability on, alert in SigNoz on the metrics
`postgresql.archiver.failed` (rising) and `postgresql.wal.directory.size`.

## Restore

```bash title="Everything as it was at 15:04:05 UTC"
quarantine backup pitr-restore "2026-12-24 15:04:05+00"
```

```bash title="Everything up to the last WAL that left the server"
quarantine backup pitr-restore latest
```

:::caution[Every database goes back]
Zitadel and every app go back to that second together; what was written
after it is lost. It asks you to type the environment name. To put back
one app's database, use [`backup restore-db`](backups.md#one-apps-database)
instead.
:::

`pitr-restore` closes the WAL file in use, stops Postgres, sends the WAL
still in the spool, restores into its volume and replays the WAL in a
pgBackRest container, then starts Postgres again. With `latest`, what the
apps write in the few seconds between closing the file and the stop is not
kept: stop the apps first to keep everything. It takes as long as copying the database plus replaying
the WAL since the base backup. A time after the newest WAL in the
repository cannot be reached: the restore fails and leaves Postgres
stopped; run it again with an earlier time or `latest`. If replay pauses
(a setting such as `max_connections` is lower now than when the WAL was
written), it fails the same way and shows Postgres's log. While it runs, a
deploy, `quarantine start` or a backup of the environment is refused.

Afterwards:

```bash
docker restart $(docker ps -q --filter network=quarantine-db)
quarantine backup pitr-backup full
```

The full backup starts a fresh chain: after a restore, Postgres writes its
WAL on a new timeline.

## After a Postgres major upgrade

A repository holds one cluster: after a major upgrade (or a cluster
rebuilt from dumps) pgBackRest refuses the new cluster's WAL, it waits in
the spool, and `backup status` reports it. Start a new repository: run
`quarantine backup pitr-init` with a new path or bucket folder, then
`quarantine backup pitr-backup full`. Keep the old repository until its
14 days have passed, in case you need to go back to before the upgrade.

## Switch it off

```bash
quarantine backup pitr-disable
```

Archiving goes off, the timers are removed and the spool is emptied. The
backups in the repository stay until you delete them.

## Do this by hand (owner)

The code ships in a release; each organization chooses and pays for the
repository:

1. Choose the off-server repository and create the bucket, folder or SFTP
   user.
2. Run `quarantine backup pitr-init` with it, and commit the changed
   `secrets.sops.yaml` through a PR.
3. Run `quarantine backup pitr-backup full`.
4. Run `quarantine backup drill` once, and see that it passes.
