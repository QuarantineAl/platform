# infra/data/pgbackrest/Dockerfile — pgBackRest for point-in-time recovery
# (provisioners/backup.sh, docs/site/guides/point-in-time-recovery.md).
#
# Built on the server by `quarantine backup pitr-init` (and rebuilt when the
# Postgres image changes), tagged quarantine-pgbackrest:<Postgres tag>. It
# is the server's own Postgres image plus Alpine's pgbackrest package, so:
#   - no image from outside the stock Postgres one and Alpine's packages;
#   - pgBackRest restores and replays with exactly the Postgres version the
#     data was written by, which a restore needs;
#   - the postgres user (uid 70) is the same, so it can read the data.
# No container runs it for long: backup.sh starts one per push, backup,
# restore or drill, with `docker run --rm`.
#
# PIN CHECKPOINT: the pgbackrest version is whatever the Alpine release of
# the Postgres image ships (2.60.1 in Alpine 3.25, 2026-12-27). `backup
# drill` prints it.

ARG POSTGRES_IMAGE
FROM ${POSTGRES_IMAGE}
RUN apk add --no-cache pgbackrest \
  && mkdir -p /tmp/pgbackrest \
  && chown postgres:postgres /tmp/pgbackrest
USER postgres
