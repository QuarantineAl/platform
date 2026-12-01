---
title: Stand up a new environment
description: Take a fresh Debian/Ubuntu host to a running quarantine environment - install.sh, init, start, verification and backups.
sidebar:
  order: 1
---

Setting up the platform for your organization for the first time? Start at
[Use the platform for your organization](../organizations/start.md): it
covers your repository, both servers and your first app, in order.

This page is the reference for one server: building a new environment (a
test host, another environment) or rebuilding one on new hardware. Size the
VM first: [VM sizing](vm-sizing.md).

## Prerequisites

| Requirement | Why |
|---|---|
| Debian/Ubuntu host, x86_64 or arm64, root access | `install.sh` uses apt and must run as root |
| Ports 80 and 443 free | Traefik binds both |
| A domain whose DNS is on Cloudflare | Certificates use the DNS-01 challenge |
| A Cloudflare API token with Zone / DNS / Edit and Zone / Zone / Read, on that zone only | Passed to `init` |
| DNS A records for `<domain>` and `*.<domain>` (or each subdomain) pointing at the host, DNS only (not proxied by Cloudflare) | For traffic to arrive; certificates issue even before this |

On another Linux distribution, install the same tools by hand (the versions
are pinned at the top of
[`install.sh`](https://github.com/QuarantineAl/platform/blob/main/install.sh))
and clone the repository to `/opt/quarantine/repo`; this page does not cover
it.

## 1. Install

```bash title="New host, as root"
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh | sudo bash
```

It installs `git curl age ca-certificates` from apt, Docker (via
get.docker.com, only if missing), checksum-verified `sops` 3.13.3 and `yq`
4.53.3, checks for `flock`, clones the repo to `/opt/quarantine/repo` (or
fast-forwards an existing clone) and links `/usr/local/bin/quarantine`.

| Variable (set on the `sudo ... bash` side) | Default |
|---|---|
| `QUARANTINE_REPO_URL` | `https://github.com/QuarantineAl/platform.git` |
| `QUARANTINE_DEPLOY_KEY` | empty; the path of a read-only deploy key, for a private repo |
| `QUARANTINE_KEYS_DIR` | `/opt/quarantine/keys` |
| `QUARANTINE_INSTALL_DIR` | `/opt/quarantine/repo` |
| `QUARANTINE_BIN_LINK` | `/usr/local/bin/quarantine` |

The default URL installs the platform core alone. An organization installs
its own private platform repository instead (`QualiSoft/platform` in the
examples; [Use the platform for your organization](../organizations/start.md)
explains how to create it). The server reads that repository with a
**deploy key**, which must exist before `install.sh` runs. Create it on the
new host, as root:

```bash title="New host, as root"
install -d -m 700 /opt/quarantine/keys
ssh-keygen -t ed25519 -N '' -C 'new server' -f /opt/quarantine/keys/repo_deploy_key
cat /opt/quarantine/keys/repo_deploy_key.pub
```

`ssh-keygen` writes the private key with mode 600, owned by root, which is
what `install.sh` checks for. Add the printed `.pub` line as a read-only
deploy key on `QualiSoft/platform` (**Settings → Deploy keys → Add deploy
key**, with **Allow write access** off). Then install with the key and the
repository's SSH address:

```bash title="New host, as root, for QualiSoft's private repo"
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh \
  | sudo QUARANTINE_DEPLOY_KEY=/opt/quarantine/keys/repo_deploy_key \
      QUARANTINE_REPO_URL=git@github.com:QualiSoft/platform.git bash
```

That is the fork layout: one checkout at `/opt/quarantine/repo`. If your
repository pins a platform release in `quarantine.yaml` (the
[pinned layout](../organizations/pinned.md)), pass its SSH address with
`--org` instead of `QUARANTINE_REPO_URL`:

```bash title="New host, as root, pinned layout"
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh \
  | sudo QUARANTINE_DEPLOY_KEY=/opt/quarantine/keys/repo_deploy_key \
      bash -s -- --org git@github.com:QualiSoft/platform.git
```

It clones your repository to `/opt/quarantine/org`, fetches the release it
pins to `/opt/quarantine/core/<version>`, links `/opt/quarantine/core/current`
and `/usr/local/bin/quarantine` to it, and writes `org:` to
`/opt/quarantine/quarantine.yaml`.

To switch an existing checkout to a deploy key later, use
[`quarantine repo use-deploy-key`](../../cli/lifecycle.md#repo-use-deploy-key).

It also writes `/etc/docker/daemon.json` so each container keeps at most 5
log files of 20 MB. Without that, Docker keeps every log line and the disk
fills up. An existing `daemon.json` is left alone.

On a host that was installed before this existed, add the file by hand and
restart Docker when a short outage is fine. Only containers created after
the restart get the cap, so run `quarantine start` afterwards:

```json title="/etc/docker/daemon.json"
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "5" }
}
```

Stay root for every `quarantine` command afterwards.

## 2. Init

```bash title="Brand-new environment"
quarantine init --env dev --domain dev.qualisoft.example --email admin@qualisoft.example --cf-token "$CF_API_TOKEN"
```

```bash title="Rebuild an existing environment on a new host"
quarantine init --env dev --domain dev.qualisoft.example --email admin@qualisoft.example \
  --age-key-file /root/age-dev.txt      # the backed-up key; delete this copy afterwards
```

All flags are described in [Lifecycle commands](../../cli/lifecycle.md#init).
Running `init` again is safe: it never overwrites an existing
`environments/<env>/` or `secrets.sops.yaml`, and checks them instead.

A warning such as
`DNS not configured for dev.qualisoft.example — create an A record: dev.qualisoft.example -> 203.0.113.10`
does not stop anything. Certificates are issued through Cloudflare's API
(the DNS-01 challenge), so they work before the A records exist, but no
traffic reaches the server until they do. The address in the warning is
the one to use.

:::danger[Back up the age key now]
Copy `/opt/quarantine/keys/age-<env>.txt` to durable, access-controlled
storage before doing anything else. Without it the environment's secrets
cannot be decrypted, and there is no recovery.
:::

For a new environment, commit `environments/<env>/` and `.sops.yaml` through a
pull request ([Secrets](../secrets.md#committing-generated-secrets)).

## 3. Start

```bash
quarantine start
```

The first run is slow (Zitadel runs its migrations). It brings up Traefik,
Postgres and Zitadel; the manifest is empty for a new environment.

## 4. Verify

```bash
quarantine status
curl -s https://auth.dev.qualisoft.example/.well-known/openid-configuration | head -c 200
```

Open `https://auth.<domain>` in a browser: a valid certificate and the Zitadel
login page. The first admin is `admin` with the email you passed to `init`;
its password is `core.zitadel.admin_password` in the secrets
([Secrets](../secrets.md#read-one-value)).

## 5. Add apps and a runner

- Apps: `quarantine app add <name>` then `quarantine start`
  ([quarantine app](../../cli/app.md)).
- CI runner: `quarantine runner configure --org QualiSoft` (it asks for a
  GitHub token that can register organization runners), then
  `quarantine start`. It writes `environments/<env>/settings.env`, stores the
  token in the secrets and switches the runner on in `compose.yaml`. The
  runner registers with label `quarantine-<env>`. See
  [the CLI overview](../../cli/index.md#runner-configure).
- Private images: set `core.ghcr.pull_username` / `pull_token` (read:packages).
- Disk cleanup: `quarantine host setup` caps container logs and the system
  journal, and removes old images and build cache every night
  ([quarantine host](../../cli/host.md)).

## What to back up

| What | How |
|---|---|
| `/opt/quarantine/keys/age-<env>.txt` | Offline, immediately. The only irreplaceable piece. |
| `secrets.sops.yaml`, `manifest.yaml`, `compose.yaml` | Already in git |
| Docker volumes, Postgres, app data, `quarantine.yaml` | `quarantine backup`, once set up. See [Backups and restore](../backups.md) |
