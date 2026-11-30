---
title: Change a platform service
description: Three ways to change what the platform runs, from a setting to an override file to leaving a service out, and how an environment's compose file is put together.
sidebar:
  order: 4
---

Sometimes the platform's defaults are not right for you: Traefik should
listen on another port, SigNoz needs more memory, or you run your own
Redis. There are three ways to change that. Use the first one that works;
each one after it is more work to keep up to date.

| Level | Where | Use it for |
|---|---|---|
| 1. A setting | `environments/<env>/settings.env` | A value listed in the core's `defaults.env` |
| 2. An override | `environments/<env>/overrides/<component>.yaml` | Anything else in a platform compose file |
| 3. Leave it out | `disable:` in `quarantine.yaml` | A platform service you do not want at all |

The examples use the company QualiSoft and its `dev` environment.

## 1. A setting

The core's `defaults.env` lists the values meant to be changed: host ports
and memory caps of Traefik, Zitadel, Postgres and the OpenTelemetry
collector, and Traefik's log level. Set the same key in `settings.env`:

```bash title="environments/dev/settings.env"
TRAEFIK_HTTPS_PORT=8443
POSTGRES_MEM_LIMIT=2g
```

[What is yours and what is the platform's](what-goes-where.md#settings)
lists every key.

## 2. An override

An override is a compose file layered on top of one platform compose file.
It has only the lines you change:

```yaml title="environments/dev/overrides/signoz.yaml"
services:
  signoz-signoz-0:
    mem_limit: 2g
```

Name the file after the component it changes:

| Component | What it is |
|---|---|
| `traefik` | The reverse proxy and TLS certificates |
| `zitadel` | Sign-in (`zitadel-api`, `zitadel-login`) |
| `postgres` | The shared database |
| `redis` | The shared cache |
| `otel-collector` | Collects traces, logs and metrics |
| `signoz` | Shows them |
| `github-runner` | The GitHub Actions runners |
| an app name | An app in your manifest, for example `uptime-kuma` or one of your own |

Docker Compose merges the two files: a key in the override replaces the
same key in the platform file, and a list such as `volumes:` is added to.
Name only services the platform file has. A service it does not have makes
`quarantine start` fail, unless the override gives it a full definition
(with an `image:`); then it is a new service. `quarantine check` warns about
both, since they are usually a typo.

Relative paths in an override (a bind mount, an `env_file:`) are read from
the folder of the platform file it is layered on, not from `overrides/`.
To mount a file of your own, give its full path, for example
`/opt/quarantine/repo/environments/dev/files/traefik-extra.yaml`.

## 3. Leave a service out

To run without a platform service, list it under `disable:` in
`quarantine.yaml` at the root of your repository:

```yaml title="quarantine.yaml"
schema: 1
disable:
  - redis
```

`disable:` takes the components in the table above, not apps. To drop an
app, remove it from the environment's `manifest.yaml`. The runners are off
unless the manifest has `runner: true`
([`quarantine runner configure`](../../cli/index.md#runner-configure) sets it).

If you need a change none of this allows, ask for it on
[QuarantineAl/platform](https://github.com/QuarantineAl/platform) before
you fork a platform file. A fork is the last resort: every update can
conflict with it.

## How the compose file is put together

An environment with its own `environments/<env>/compose.yaml` uses that
file, as before, and ignores `overrides/` (`quarantine check` warns). An
environment without one gets `environments/<env>/compose.generated.yaml`,
written by every `quarantine start`:

1. each platform component, in a fixed order, minus the ones in `disable:`,
   and minus `github-runner` unless the manifest has `runner: true`;
2. then each app in `manifest.yaml`, in order;
3. with `overrides/<name>.yaml` layered on top of the component or app of
   that name.

Do not edit or commit `compose.generated.yaml`. New environments get a
`.gitignore` for it. An environment created before platform 1.7.0 does not
have one: add a line `compose.generated.yaml` to
`environments/<env>/.gitignore`.

Things to know:

- After you take platform 1.7.0, run `quarantine start` once on each
  server (every deploy does). Until then the server's `.env` lacks the new
  `defaults.env` keys.
- In an environment with a generated file, `quarantine start` stops and
  removes the containers of anything that left the file: an app removed
  from the manifest, a component added to `disable:`, or the runners after
  `runner: true` is removed. Volumes are kept.
- Some apps need another one: `garage-ui` needs `garage` in the same
  manifest.
- Check your changes before you deploy with
  [`quarantine check`](../../cli/check.md).
