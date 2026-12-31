---
title: quarantine deploy
description: Bring the server to the newest commit of your repository and to the platform release it pins, and go back to the previous release if it does not start.
sidebar:
  order: 11
---

```text
quarantine deploy [--ref <sha>]
```

Deploys your organization's repository on this server. Your deploy
workflow runs it (through the platform's `deploy-platform.yml`); you can
also run it by hand, on the server, as root:

```bash title="Dev server, as root"
quarantine deploy
```

What it does depends on the server config, `/opt/quarantine/quarantine.yaml`.

## Pinned layout (`org:` in the server config)

See [Pin a platform release](../guides/organizations/pinned.md) for the
layout. In order:

1. Takes the deploy lock, `/opt/quarantine/core/.deploy.lock`. A second
   deploy fails at once with `another deploy is running`; it does not wait.
2. Checks that `/opt/quarantine/org` is on branch `main`.
   When an app started the run, such as [the panel](../guides/panel.md), it
   also asks for the level `manage` and for a commit that is on `main`. An
   app that merged a pull request counts like a person who did.
   Secrets that this server generated may be uncommitted: it keeps them, and
   stops only when git has a different version of that file.
3. `git fetch origin`, then `git merge --ff-only` to `<sha>` (or
   `origin/main` without `--ref`). If that is not a fast-forward, it stops
   and nothing has changed. It logs `deploying org commit <sha>`.
4. Reads `core.version`, `core.commit` and `core.source` from the org's
   `quarantine.yaml`.
5. If `/opt/quarantine/core/<version>` is missing, clones tag `v<version>`
   and refuses it unless it is the pinned commit. If the folder is there,
   uses it only if it is a clean clone at the pinned commit.
6. Runs that release's `scripts/install-deps.sh`, so `sops`, `yq` and
   `age` are at the versions that release pins. The workflow installed
   them from the release in use, which is older during a pin bump. Tools
   already at the right version are left alone.
7. Runs that release's `quarantine check --org /opt/quarantine/org --env <env>`.
8. Runs that release's `quarantine start`. After a change from
   [the panel](../guides/panel.md) this also waits up to two minutes for the
   app that changed, and fails if it does not stay up.
9. Points `/opt/quarantine/core/current` at the release, then removes
   older releases, keeping the one it switched from.

If step 8 fails, it puts the org back at the commit it was on, runs
`start` with the previous release, leaves `core/current` alone and exits 1.
When the release did not change (only the org did), it runs `start` again
with the same release on the org as it was, so the services go back to the
old org's config, then exits 1. If that start fails too, it says
`start with core <version> failed again on the old org`. On a first
deploy there is no previous release to start: it puts the org back, says
so, and exits 1.

A failure in steps 4 to 7 (a bad pin, a refused or failed fetch, failed
tool installs, a failed check) always puts the org back and exits 1
without starting anything.

If putting the org back fails (`git reset --keep` refuses, for example
because a file the deploy changed also has local edits), deploy starts
nothing more and stops with
`could not put /opt/quarantine/org back at <old commit>: it is at <commit> (git said: ...)`.
First fix the org checkout by hand: put it at the old commit, keeping
files the server wrote. Then:

- If the failure came before step 8, nothing was started: run
  `quarantine deploy` again.
- If step 8 failed, the new release's start already ran, so services may
  be half-started. Run `quarantine start`: it uses the previous release,
  since `core/current` still points there. On a first deploy there is no
  previous release; run `quarantine deploy` again.
- If the deploy was stopped (a signal), services may be half-started. It
  exits with the signal's code (see below). Run `quarantine deploy` again,
  or `quarantine start` (not on a first deploy: with no `core/current`
  there is no release for it to run).

If step 9 cannot switch `core/current` after a good start, the deploy fails
with `could not point core/current at <version>`. The org stays at the new
commit and the new release is running, but `core/current` (and so the
`quarantine` command) is still the old release; run `quarantine deploy`
again.

`--ref` must be a full commit, 40 hex characters. After the merge the org
must be exactly at that commit; a `--ref` older than what is deployed is
refused.

## Fork layout (`repo:` in the server config)

The same as [`quarantine upgrade`](lifecycle.md#upgrade): fast-forward
`/opt/quarantine/repo` to `origin/main`, then `quarantine start`. It takes
no options; `--ref` stops with
`--ref is only supported in the pinned layout (org:)`.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Deployed. A failed cleanup of old releases is only a warning. |
| `1` | Failed; the message says what is left. |
| `129`, `130`, `143` | Stopped by a closed SSH session (HUP), Ctrl-C (INT) or SIGTERM. |

A deploy that is stopped puts the org back and prints:

```text
[quarantine] WARN: deploy interrupted: org put back at <commit>; services may be half-started; core/current still points at 1.8.0 — run 'quarantine deploy' again or 'quarantine start'
```

It does not start the previous release again. On a first deploy (no
`core/current` yet) it says only `run 'quarantine deploy' again`.

## Errors

| Error | Fix |
|---|---|
| `expected /opt/quarantine/org to be on branch 'main' for 'quarantine deploy' (found '...')` | `git -C /opt/quarantine/org switch main` |
| `cannot fast-forward /opt/quarantine/org to origin/main; nothing was changed` | The server's checkout has commits or changes `main` does not; commit what the server wrote through a pull request first |
| `WARN: tag v1.9.0 at <source> is commit <X>, but the org pins <Y>; refusing (was the tag moved?)`, then `ERROR: could not fetch core 1.9.0` | Check `core.commit` with `git ls-remote` ([how](../guides/organizations/pinned.md#quarantineyaml)) |
| `WARN: could not fetch tag v1.9.0 from <source>`, then `ERROR: could not fetch core 1.9.0` | The tag does not exist, or the server cannot reach `core.source` |
| `WARN: /opt/quarantine/core/1.9.0 is at <X>, but the org pins <Y>; remove that folder or fix the pin`, then `ERROR: cannot use /opt/quarantine/core/1.9.0 for core 1.9.0` | The folder holds another commit; remove it, or fix the pin |
| `WARN: /opt/quarantine/core/1.9.0 has local changes; remove that folder so deploy can fetch it again`, then `ERROR: cannot use /opt/quarantine/core/1.9.0 for core 1.9.0` | Someone edited a release folder; remove it |
| `ERROR: <org>/quarantine.yaml has no core.version`, then `ERROR: the core pin in <org>/quarantine.yaml is not usable` | Add the `core:` pin to `quarantine.yaml` |
| `core 1.9.0 check failed; nothing was started and core/current is unchanged` | Fix what `check` printed above |
| `core 1.9.0 could not install its tools (scripts/install-deps.sh); ...` | Read the `install-deps:` lines above: usually a failed download or no `sudo` |
