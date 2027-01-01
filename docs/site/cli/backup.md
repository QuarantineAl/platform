---
title: quarantine backup
description: Set up, run, check and restore backups of an environment's data.
sidebar:
  order: 8
---

Saves an environment's volumes, Postgres and SQLite databases to a
repository off the VM. See [Backups and restore](../guides/backups.md)
for what is saved and the restore steps.

| Command | Mutates |
|---|---|
| `backup init <repository>` | `secrets.sops.yaml` (first time), `quarantine.yaml`, an SSH key, two systemd timers |
| `backup run` | adds a backup, removes old ones |
| `backup list` | nothing |
| `backup status` | nothing |
| `backup restore <snapshot\|latest> <dir>` | writes into `<dir>` only |
| `backup restore-volume <snapshot\|latest> <volume>` | replaces that volume's content |
| `backup restore-db <database> <snapshot\|latest>` | creates `<database>_restored` |
| `backup drill` | nothing: restores into throwaway containers |
| `backup pitr-init <repository>` | `secrets.sops.yaml` (first time), `quarantine.yaml`, Postgres archiving, three systemd timers (WAL, base backup, drill) |
| `backup pitr-backup [full\|diff\|auto]` | adds a base backup to the PITR repository |
| `backup pitr-push` | sends waiting WAL to the PITR repository |
| `backup pitr-restore <latest\|"YYYY-MM-DD HH:MM:SS+00">` | puts **every** database back as it was at that time |
| `backup pitr-disable` | Postgres archiving, the timers, `quarantine.yaml` |
| `backup restore-db <database> --swap` | renames `<database>` to `<database>_before_<time>` and `<database>_restored` to `<database>` |

```bash title="prod VM"
quarantine backup status
```

```text title="Output"
last successful backup: 2026-01-15T02:30:00Z (6 hour(s) ago)
repository: rest:http://10.0.0.1:8000/prod
```

`status` exits with an error when the last good backup is older than 26
hours, so it can be used as a health check. With point-in-time recovery on,
it also fails when archiving is off, when WAL has waited more than 15
minutes to leave the server, or when the last base backup is older than 26
hours. See [Point-in-time recovery](../guides/point-in-time-recovery.md).

## Repository

`<repository>` is a restic REST server (`rest:http://host:8000/name`), an
SFTP address (`sftp:user@host:/path`) or a path on the host. If the address has
a password in it, use `backup init --stdin` and give the address on stdin, so it
doesn't show in the process list; then a storage that doesn't work is an error.
No command prints that password. The data is encrypted before it leaves the VM, with the
password at `.core.backup.password` in `secrets.sops.yaml`.

## Optional settings

In `/opt/quarantine/quarantine.yaml`:

```yaml
backup:
  repository: rest:http://10.0.0.1:8000/prod
  ping_url: https://status.example.com/api/push/abc   # fetched after each good run
  drill_ping_url: https://status.example.com/api/push/def  # fetched after each passed drill
  exclude_volumes: ["pr-*"]                           # volume name patterns to skip
  keep_daily: 7                                       # how many backups to keep
  keep_weekly: 4
  keep_monthly: 0
```

## Notes

- `run` takes its own lock, so it never blocks a deploy and two runs never overlap.
- restic and SQLite run from Docker images; nothing is installed on the host.
- `restore-volume` refuses to run while a container uses the volume.
- `restore-db` never touches another database. `--swap` refuses while
  anything is connected to either database, and asks you to type the
  database name. See [One app's database](../guides/backups.md#one-apps-database).
