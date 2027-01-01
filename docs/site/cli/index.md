---
title: The quarantine CLI
description: What the quarantine command is, where it runs, how it handles secrets, and an overview of every command group.
sidebar:
  order: 0
---

`quarantine` is a single Bash script, [`bin/quarantine`](https://github.com/QuarantineAl/platform/blob/main/bin/quarantine),
that operates **one environment on the machine it runs on**: it reads that
environment's manifest and encrypted secrets, drives Docker Compose against the
local Docker daemon, and calls the local Zitadel through the Docker network.
It has no remote mode, and only `check` takes an `--env` flag.

## Where it runs

On each VM, as root. With the example organization QualiSoft:

| | dev | prod |
|---|---|---|
| Binary | `/usr/local/bin/quarantine` (symlink into the platform release, or into the repo in the fork layout) | same |
| Repository | `/opt/quarantine/org`, a checkout of your platform repo (for example `QualiSoft/platform`) on `main`; `/opt/quarantine/repo` in the fork layout | same |
| Config | `/opt/quarantine/quarantine.yaml` | same |
| Acts on | environment `dev`, domain `dev.qualisoft.example` | environment `prod`, domain `qualisoft.example` |

```bash title="Laptop: log in to the dev server"
ssh <user>@<dev-server>
```

Then become root (skip this if you logged in as root). If `sudo` asks for
your password, type it before you go on:

```bash title="Dev server"
sudo -i
```

```bash title="Dev server, as root"
quarantine version
```

The config file decides which environment a command touches:

```yaml title="/opt/quarantine/quarantine.yaml (dev)"
org: /opt/quarantine/org
env: dev
domain: dev.qualisoft.example
email: admin@qualisoft.example
```

That is the [pinned layout](../guides/organizations/pinned.md): your
repository is at `/opt/quarantine/org`, and the binary links to
`/opt/quarantine/core/current/bin/quarantine`, the platform release your
repository pins. In the fork layout the config says
`repo: /opt/quarantine/repo` instead of `org:`, and the binary links to
`/opt/quarantine/repo/bin/quarantine`.

Set `QUARANTINE_CONFIG_FILE` to point at a different config. CI does this
explicitly (`QUARANTINE_CONFIG_FILE=/opt/quarantine/quarantine.yaml`) because
the runner container mounts `/opt/quarantine` at the same path.

:::caution[Not a laptop tool]
The CLI needs the environment's age key (`/opt/quarantine/keys/age-<env>.txt`),
the running Zitadel container and the local Docker daemon. None of these exist
on a laptop, and the age key must not be copied off the VM. To use the CLI,
SSH to the VM. The exceptions are [`core update`](core.md), which takes a
platform release into your repository on your laptop, and
[`check`](check.md), which checks your repository before a deploy.

`install.sh` is for provisioning a new Debian/Ubuntu **host**; see [Stand up a new environment](../guides/environments/new-environment.md).
:::

## Requirements

`bin/quarantine` checks for these on every server command and stops with
`missing required command(s): ...` if any is absent: Bash 4.4 or newer,
`docker` with the Compose v2 plugin, `yq` (mikefarah/yq v4, **not** the Python
`yq` that Debian's apt installs), `sops`, `age-keygen`, `curl`, `git` and
`flock`. `install.sh` installs pinned, checksum-verified `sops` 3.13.3 and `yq`
4.53.3, plus `age` from apt.

`core update` is an exception: it runs on a laptop and needs only Bash 4.4
and `git`. `check` needs Bash 4.4, `docker` with the Compose v2 plugin and
`yq`, and no config file.

## How secrets are handled

Each command that needs secrets:

1. Decrypts `environments/<env>/secrets.sops.yaml` with
   `SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-<env>.txt` into a 0600 file on
   tmpfs (`/dev/shm/quarantine-secrets.XXXXXX`).
2. Passes that file's path to the provisioner it calls.
3. Shreds it when the process exits.

Passwords and tokens are never put on a command line: the Zitadel PAT is fed
to `curl` on stdin (`curl -K -`), and `user add --password-stdin` reads the
password from stdin.

Commands that *generate* a secret (a first-run app key, a machine user's
client secret) or store one you supply (the GitHub runner token, given to
`runner configure`) write it into `secrets.sops.yaml` and print a reminder. That file is tracked in git, so
commit it. See [Secrets](../guides/secrets.md).

## Conventions

- **Idempotent.** Re-running a command converges instead of failing:
  `user add` for an existing email does nothing, `app add-role` for an
  existing role does nothing, `start` twice changes nothing.
- **Locks.** Commands that rewrite `manifest.yaml` or `secrets.sops.yaml`
  (`init`, `start`, `app add`, `app remove`, `destroy`, `machine add`/`remove`/`onboard`,
  `runner configure`, `repo use-deploy-key`, the manifest edit of
  `app deploy`) take a non-blocking `flock` on
  `.quarantine-locks/<env>.lock` in your repository's checkout
  (`/opt/quarantine/repo`, or `/opt/quarantine/org` in the pinned layout).
  `deploy` and `migrate-to-pinned` also take
  `/opt/quarantine/core/.deploy.lock`. If another one is
  running you get
  `another quarantine operation is already running for environment 'dev'`;
  wait and retry. Read-only commands and the `user` commands take no lock.
- **Output.** Log lines go to stderr prefixed `[quarantine]`, warnings
  `[quarantine] WARN:`, errors `[quarantine] ERROR:` (exit code 1). Data (lists,
  `--json`) goes to stdout, so `--json` output pipes cleanly into `jq`.
- **No git operations.** Commands edit tracked files but never commit or push.
- **The curl image.** Every Zitadel-backed command runs
  `docker run --rm curlimages/curl:8.11.1`. The first time on a host, Docker
  prints `Unable to find image 'curlimages/curl:8.11.1' locally` and pull
  progress before the real output. That is harmless.

## Command overview

| Group | Commands | Page |
|---|---|---|
| Setting up a new server | `setup` | [setup](setup.md) |
| Lifecycle | `init`, `start`, `status`, `version`, `upgrade`, `repo use-deploy-key`, `destroy` | [Lifecycle](lifecycle.md) |
| Deploys | `deploy` | [deploy](deploy.md) |
| App builds | `app deploy` | [app deploy](app-deploy.md) |
| Changes from the web panel | `change allow`, `change write`, `change unsaved`, `change save` | [change](change.md) |
| Pull request previews | `sandbox up`, `sandbox down` | [sandbox](sandbox.md) |
| Moving to the pinned layout | `migrate-to-pinned` | [migrate-to-pinned](migrate-to-pinned.md) |
| Apps | `app add`, `app remove`, `app add-redirect`, `app remove-redirect`, `app list-redirects`, `app add-role`, `app list-roles` | [app](app.md) |
| People | `user add`, `user list`, `user show`, `user invite`, `user password`, `user grant`, `user revoke`, `user remove` | [user](user.md) |
| Service accounts | `machine onboard`, `machine add`, `machine list`, `machine show`, `machine grant`, `machine revoke`, `machine remove` | [machine](machine.md) |
| Self sign-up | `signup status`, `signup on`, `signup off` | [signup](signup.md) |
| Mail server | `smtp test` | [smtp](smtp.md) |
| Backups | `backup init`, `backup run`, `backup list`, `backup status`, `backup restore`, `backup restore-volume` | [backup](backup.md) |
| VPN | `vpn install`, `vpn add`, `vpn remove`, `vpn list`, `vpn up`, `vpn down`, `vpn api` | [vpn](vpn.md) |
| Panel | `panel install`, `panel join`, `panel leave`, `panel list`, `panel access`, `panel api` | [panel](panel.md) |
| Disk cleanup | `host setup`, `host prune` | [host](host.md) |
| GitHub runners | `runner configure` | below |
| Platform releases (on a laptop) | `core update` | [core update](core.md) |
| Checks (CI or a laptop) | `check` | [check](check.md) |

An organization can add its own commands next to these; see
[What is yours and what is the platform's](../guides/organizations/what-goes-where.md#your-own-commands-and-hooks).

`quarantine help` (or `-h`, `--help`, or no argument) prints the built-in usage;
it is the `usage` function of [`bin/quarantine`](https://github.com/QuarantineAl/platform/blob/main/bin/quarantine).
Commands an organization adds live in `extensions/commands/`; `help` lists
them by name under "Organization commands".
`quarantine init --help` prints init's own options.

## runner configure

```text
quarantine runner configure [--org O] [--group G] [--deploy-group G] [--pat-stdin]
```

Sets up the GitHub Actions runners of this environment, which are off in a
new one. It writes `ORG_NAME`, `RUNNER_GROUP` and `RUNNER_GROUP_DEPLOY` to
`environments/<env>/settings.env` (both groups default to GitHub's
`Default`), stores the GitHub token at `core.github_runner.pat` in the
secrets, and turns the runners on: `runner: true` in
`environments/<env>/manifest.yaml`, and the runner line in
`environments/<env>/compose.yaml` when the environment has that file.
It asks for anything missing when run in a terminal; `--pat-stdin` reads the
token from stdin instead.

```bash title="dev server"
quarantine runner configure --org QualiSoft
quarantine start
```

Then commit `settings.env`, `manifest.yaml`, `compose.yaml` (if any) and `secrets.sops.yaml` from
`environments/dev/` through a pull request. The other settings
`settings.env` can hold are listed in
[What is yours and what is the platform's](../guides/organizations/what-goes-where.md#settings).

## Common errors

| Error | Cause | Fix |
|---|---|---|
| `no config at /opt/quarantine/quarantine.yaml — run 'quarantine init' first` | Not on a VM, or not root (the file is 0600 root) | SSH to the VM and become root |
| `age key not found for environment 'dev': /opt/quarantine/keys/age-dev.txt` | Running somewhere without the key | Run on the VM |
| `failed to decrypt secrets for 'dev' (check age key at ...)` | Key does not match the file's recipient | See [Secrets](../guides/secrets.md) |
| `zitadel-api container not running: quarantine-zitadel-api` | Zitadel is down | `quarantine status`, then `quarantine start` |
| `unknown 'user' subcommand: frob` | Typo; usage is printed first | Check the group page |
