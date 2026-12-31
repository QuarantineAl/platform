---
title: quarantine check
description: Check your repository's environments against this platform version before a deploy, on a laptop or in CI.
sidebar:
  order: 10
---

```text
quarantine check [--org <path>] [--env <env>]...
```

Checks your organization's files against this platform version before a
deploy, for example in a pull request or right after you take a platform
update. It runs anywhere with Docker (the Compose v2 plugin), `yq` and
Bash 4.4: no server, no `/opt/quarantine` config and no secrets.

```bash title="Laptop, in qualisoft-platform"
bin/quarantine check
bin/quarantine check --env dev
```

```text title="Output"
ok: dev
ok: prod
check passed
```

The `lint-and-validate` workflow runs it on every pull request for each
environment in your repository.

## What it checks

It checks `quarantine.yaml` once, then each environment: all folders under
`environments/` except `_template`, or only the ones you name with `--env`.

- `quarantine.yaml` has a `schema:` this version reads. No file is fine.
- `settings.env` changes only keys listed in the core's `defaults.env`,
  never a value the platform sets, such as `DOMAIN` or a secret. This is
  the same rule `quarantine start` uses, with the same error.
- Each `settings:` entry in the catalogs is complete, and no two are for the
  same variable. See [Let people change settings](../guides/apps/settings.md).
- Each `overrides/<name>.yaml` (see
  [Change a platform service](../guides/organizations/overrides.md)):
  - an override for a component in `disable:`, for the runners when the
    manifest has no `runner: true`, or for an app not in the manifest is
    not used: a `warn:` line;
  - a service the override names that `<name>`'s own compose file does not
    have is a `warn:` line, usually a typo. If the override does not give
    that service a full definition (with an `image:`), the render below
    fails too.
- The compose file renders with `docker compose config`, using the core's
  `defaults.env`, then dummy values (`tests/fixtures/ci.env`, plus your
  `extensions/tests/ci.env` when you have one), then your `settings.env`. An environment with no `compose.yaml`
  is assembled into a temporary file; your repository is not changed.

It does not check keys added by `extensions/hooks/env.sh`: that hook needs
the decrypted secrets, so only `quarantine start` runs it.

## Options and exit codes

| Option | Meaning |
|---|---|
| `--org <path>` | Your repository. Default: `$QUARANTINE_REPO`, else the folder the CLI is in. |
| `--env <env>` | Check only this environment. Repeat it for more. |

| Exit code | Meaning |
|---|---|
| `0` | `check passed`, perhaps with `warn:` lines |
| `1` | At least one error; the last line is `check failed: fix the errors above before you deploy` |

Every environment is checked even when an earlier one fails.
