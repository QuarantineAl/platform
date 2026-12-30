---
title: Platform
description: What the platform is, what runs on it, and where to start.
sidebar:
  order: 0
---

The platform is shared infrastructure for running a small organization's
apps on its own servers, plus the `quarantine` CLI that operates it. Its
core lives in [QuarantineAl/platform](https://github.com/QuarantineAl/platform);
each organization runs it from a private copy of its own.

It is deliberately small: no Kubernetes, no PaaS, no scheduler. Each
environment is **one VM** running Docker Compose projects, described by files
in the repository:

- `catalog.yaml` (shared apps) and `catalog.org.yaml` (your organization's
  own apps) declare every app the platform knows how to run.
- `environments/<env>/manifest.yaml` says which of those apps run in that
  environment, and at which version.
- `environments/<env>/secrets.sops.yaml` holds that environment's secrets,
  encrypted with an [age](https://github.com/FiloSottile/age) key that only
  lives on the VM.
- `quarantine start` reconciles the VM to match.

## Environments

An environment is one VM with its own domain, usually `dev` and `prod`. Each
environment is fully separate: its own Traefik, Postgres, Zitadel, age key and
CI runner. **A Zitadel account on dev does not exist on prod**, and the other
way round.

Which apps an environment runs, and at which version, is in its
`environments/<env>/manifest.yaml`.

## Start here

| I want to... | Go to |
|---|---|
| Set the platform up for my organization | [Use the platform for your organization](guides/organizations/start.md) |
| Take a new platform release | [Take a platform update](guides/organizations/upgrade.md) |
| Know which files are mine to change | [What is yours and what is the platform's](guides/organizations/what-goes-where.md) |
| Understand how the pieces fit together | [Architecture](architecture.md) |
| Learn the `quarantine` command | [The quarantine CLI](cli/index.md) |
| Give someone an account | [Add a user](guides/users/add-a-user.md) |
| Fix "email not verified" at sign-in | [Verify a user's email](guides/users/verify-email.md) |
| Let people make their own account | [Self sign-up](guides/users/self-sign-up.md) |
| Give someone admin rights in an app | [Grant a role](guides/users/grant-a-role.md) |
| Let an automation call an API | [Machine users](guides/users/machine-users.md) |
| Add a new app to the platform | [Add an app](guides/apps/add-an-app.md) |
| Store files (uploads, images, documents) | [Object storage (Garage)](guides/apps/garage.md) |
| Put an app behind Zitadel sign-in | [Add OIDC to an app](guides/apps/add-oidc.md) |
| Update open pages without polling | [Live updates (SSE)](guides/apps/live-updates.md) |
| Understand how a merge reaches a VM | [Deploys](guides/apps/deploy.md) |
| Get a preview URL for a pull request | [PR sandboxes](guides/pr-sandboxes.md) |
| Read or change a secret | [Secrets](guides/secrets.md) |
| See every server and what runs on it, on one page | [The panel](guides/panel.md) |
| Connect a laptop or phone to the server's private services | [VPN](guides/vpn.md) |
| Call the Zitadel API directly | [Zitadel API cookbook](api/zitadel.md) |
| Stand up a new environment | [Stand up a new environment](guides/environments/new-environment.md) |
| Size or grow a VM | [VM sizing](guides/environments/vm-sizing.md) |

## Core services

Every environment runs these, whatever its manifest says:

| Service | Image | Role |
|---|---|---|
| Traefik | `traefik:v3.8.0` | TLS termination (Let's Encrypt wildcard certificate via Cloudflare DNS-01) and routing by Docker labels |
| Zitadel | `ghcr.io/zitadel/zitadel:v4.16.1` + `zitadel-login:v4.16.1` | OIDC identity provider at `auth.<domain>` |
| Postgres | `postgres:17.12-alpine` | Shared database, one database and role per consumer |
| oauth2-proxy | `quay.io/oauth2-proxy/oauth2-proxy:v7.15.6` | Forward-auth sidecar, one instance per app that needs it |
| GitHub Actions runner | `myoung34/github-runner:2.338.2` | Self-hosted CI runner pool for that environment, off until `quarantine runner configure` |

Observability (OpenTelemetry collector and SigNoz) and Redis (Valkey) are
defined but off: observability is opt-in per environment (off in a new
one), and Redis has no consumer yet.
