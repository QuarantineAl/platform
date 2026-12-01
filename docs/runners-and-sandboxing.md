# CI runners and sandboxing

This document describes the CI/runner model. The runner is defined in
`infra/ci/github-runner/`, and every environment, prod included, runs its
own.

Prod has its own runner rather than a pull-based deploy agent, because a
pull-based agent that reconciles the host can recreate itself in the middle
of a deploy. A runner whose deploys touch only the app's own services avoids
that, and closes most of the security gap between the two approaches.

## The model

- **GitHub-hosted runners** for anything touching untrusted code — in
  particular, fork PRs on public repos. Untrusted code never runs on
  infrastructure this org controls.
- **One shared pool of ephemeral self-hosted runners per environment** for
  trusted CI across *all* first-party apps — never one runner per app.
  Every first-party app's workflows target that environment's pool by
  label:

  ```yaml
  runs-on: [self-hosted, quarantine-dev]   # or quarantine-prod
  ```

  A shared pool, not per-app runners, keeps the number of things with
  Docker-socket access on a given host fixed regardless of how many
  first-party apps exist. dev's and prod's pools are entirely separate
  runners on entirely separate hosts — no runner ever has access to both
  environments' Docker sockets or age keys.

- **Implementation home**: the runner pool's compose fragment lives at
  `infra/ci/github-runner/` in the platform core. It is off in a new
  environment, since not every environment needs a runner;
  `quarantine runner configure --org <your GitHub org>` turns it on
  (`runner: true` in that environment's `manifest.yaml`, and the include
  line in its `compose.yaml` if it still has one) and writes the
  organization and runner groups to `environments/<env>/settings.env`. The CLI sets each
  environment's `RUNNER_LABELS` (`quarantine-dev` / `quarantine-prod`).
  Registration secrets (the runner PAT) live in that environment's own
  `secrets.sops.yaml`, encrypted with that environment's own age key —
  dev's runner secret is never readable from prod's checkout or vice
  versa.

- **Two runners per environment**: `runner` takes app deploys and PR
  sandboxes; `runner-platform-deploy` takes only your platform repo's
  deploy workflow: `deploy.yml` in the fork layout, or, in the pinned
  layout, the workflow (any file name) that calls the platform's
  `deploy-platform.yml`. It is registered in its own runner group,
  `RUNNER_GROUP_DEPLOY` in `settings.env`, set by
  `quarantine runner configure --deploy-group <group>`. Both runners carry
  the same labels, so the label alone does not pick this runner; the group
  does. Both groups default to GitHub's built-in `Default` group, and that
  is not enough: the two groups must differ, the deploy group must list
  only the platform repository, and the app group (`RUNNER_GROUP`) must not
  include it. Otherwise a platform deploy can land on the app runner.

- **Ownership split** — four distinct concerns, four distinct owners:
  | Concern | Owner |
  |---|---|
  | Runner compute (the container running the agent) | this repo, `infra/ci/`, one instance per environment |
  | Runner registration/permissions | GitHub org runner groups: `RUNNER_GROUP` for app repos (restricted to first-party repos, public-repo access off, fork-PR approval required), and `RUNNER_GROUP_DEPLOY` listing only the platform repo |
  | Reusable workflow definitions | this repo's `.github/workflows/` (`deploy-platform.yml`, `deploy-app.yml`, `pr-sandbox-up.yml`, `pr-sandbox-down.yml`), from platform 1.8.0 |
  | Thin workflow callers | each app repo, calling the reusable workflows above |

  There is deliberately **no separate CI/CD repo**. Deployment logic is
  the same self-hosted-runner-driven reusable workflows for both
  environments — a caller workflow parameterizes `environment: dev` or
  `environment: prod`, which the reusable workflow uses to pick the
  matching runner label and target the app's own service(s) only (never
  the shared core infra — see the warning below).

**⚠️ A runner with access to the host's Docker socket is effectively root
on that host.** Each environment's runner is trusted with root-equivalent
access to *that environment's* host only — never the other environment's
age key, Docker daemon, or Traefik instance (one age key per environment,
enforced by `.sops.yaml` path). Untrusted code (any fork PR
on a public repo) stays on GitHub-hosted runners in both environments,
full stop, regardless of how convenient a self-hosted runner might seem
for a one-off case. An **app** deploy scopes its `docker compose up`
to the app's own service(s), never a bare `quarantine start` that could
recreate the runner's own container mid-job (confirmed empirically to kill
the job doing the recreating).

The one exception is deploying **the platform itself**
(`.github/workflows/deploy.yml`, which an organization copies from
`deploy.yml.example`), which has no per-app profile to
scope to and genuinely needs the full reconcile — so it exports
`QUARANTINE_SKIP_RUNNER=true` instead, the only consumer of that flag
anywhere. The corollary is that a change to the runner's own compose
fragment can never be applied by CI, because applying it is exactly what
kills the job; that workflow detects such a change and warns rather than
pretending it shipped. See `QUARANTINE_SKIP_RUNNER` in `bin/quarantine`.

## Per-PR sandboxes

`pr-<n>-<app>` Compose project names on the target host are already the
isolation unit — many PR sandboxes can run side by side on the same host
with no extra infrastructure, since a distinct project name namespaces
containers/networks/volumes on its own. Which host a given PR's sandbox
lands on is decided by the PR's *base* branch, not by anything in the PR
itself: a PR opened against `develop` gets a dev sandbox, a PR opened
against `main` gets a prod sandbox, and a PR against any other base
branch gets no sandbox and triggers no runner at all.

**Shared core infra, not a separate stack per PR.** A PR sandbox uses the
environment's own Traefik, Postgres and Zitadel. For an OIDC app it shares
the app's existing Zitadel application: the sandbox workflow adds its own
callback with `quarantine app add-redirect` and removes it again with
`quarantine app remove-redirect` when the PR closes. It creates no database
of its own. Rejected: a fully separate Postgres+Zitadel per PR — spinning up
a whole second Zitadel (bootstrap, admin-user creation, PAT capture) is
genuinely slow, and multiplies badly the moment more than one PR is open at
once.

The provisioners only *create/heal*; they never tear down. An app that
needs a database per sandbox would also need a way to drop it when the PR
closes, which does not exist yet.

One edge case worth naming, not solving now: a PR that changes the
provisioners themselves (`bin/quarantine`, `postgres.sh`, `zitadel.sh`) is
testing the thing that manages shared infra — the one case where isolation
might matter more than convenience. Not designed for; worth remembering if
it comes up.

**Browsable previews, made cheap by one structural choice.** PR sandboxes
get a real hostname rather than existing only for automated tests hit over
the internal compose network. This is affordable in both environments, for
the same underlying reason via two different shapes:

- **dev**: `DOMAIN` is one level below the root (`dev.qualisoft.example` in
  the example), so the wildcard-cert mechanism already in
  `infra/edge/traefik/` (`main=${DOMAIN}` + `sans=*.${DOMAIN}`) already
  covers a PR hostname one level below *that* —
  `pr-<n>-<app>.dev.qualisoft.example`.
- **prod**: `DOMAIN` *is* the bare root (`qualisoft.example`), so its own
  wildcard (`sans=*.qualisoft.example`) already covers a PR hostname one
  level below the root directly — `pr-<n>-<app>.qualisoft.example` — with
  no separate case needed.

Either way: **zero additional cert or DNS work per PR** — no per-PR
Cloudflare API calls, no per-PR ACME requests.

Routing itself needs no new mechanism: Traefik already does dynamic
label-based discovery for every service in this platform. A PR sandbox's
compose invocation just needs its own Traefik labels with a templated
`Host()` rule (`pr-${PR_NUMBER}-${APP_NAME}.${DOMAIN}`, where `DOMAIN` is
whichever environment's sandbox this is) — same mechanism every other
service already uses, just parameterized per PR.

A first-party app with no reviewer-facing UI (headless/API-only) can opt
out of the preview labels and run its CI against the sandbox over the
internal compose network only — an escape hatch, not the default.

## What this doc does not cover

A database per PR sandbox, and dropping it when the PR closes — not built.
