# Changelog

What changed in each release of the platform core. Read the "Do this by
hand" part of every release between your version and the one you take; see
[Take a platform update](docs/site/guides/organizations/upgrade.md).
Maintainers: [docs/releasing.md](docs/releasing.md).

## 1.7.0

### Added

- An environment no longer needs its own `compose.yaml`. Without one,
  `quarantine start` writes `environments/<env>/compose.generated.yaml`
  (git-ignored) from the platform's components and the manifest's apps.
  An environment with a `compose.yaml` works exactly as before, and
  `quarantine init` still writes one. To opt in, delete
  `environments/<env>/compose.yaml`; see "Change a platform service" in
  the organization guides.
- Overrides: `environments/<env>/overrides/<component>.yaml` is layered on
  one platform compose file (or an app's), for changes no setting covers.
  Only in an environment without `compose.yaml`.
- `disable:` in `quarantine.yaml` (with `schema: 1`) leaves a platform
  component out, such as `redis`. Infra components only; drop an app by
  removing it from the manifest. Only in an environment without
  `compose.yaml`.
- `defaults.env` in the core: host ports, memory caps and Traefik's log
  level, each changeable per environment in `settings.env` (or by
  `extensions/hooks/env.sh`). Any other value the platform sets still
  cannot be changed.
- `quarantine check`, run on a laptop or in CI: checks `quarantine.yaml`,
  `settings.env`, overrides, and that each environment's compose file
  renders. No server or secrets needed. The `lint-and-validate` workflow
  runs it on your repository's environments.
- `runner: true` in `manifest.yaml` turns the GitHub runners on in an
  environment with a generated compose file. `quarantine runner configure`
  sets it.

### Changed

- In an environment with a generated compose file, `quarantine start`
  stops and removes the containers of services no longer in it: an app
  removed from the manifest, a component in `disable:`, the runners
  without `runner: true`. Volumes are kept. Deploys run `start` with
  `QUARANTINE_SKIP_RUNNER=true`, so runners switched off this way keep
  running until you run `quarantine start` on the server yourself.
- Every compose command reads the core's `defaults.env` before the
  environment's `.env`, so an `.env` from an older release keeps working
  until the next `start` rewrites it.
- `quarantine start` also recreates a container when a config file it
  mounts from the core folder changed, not only one from your repository.
- `quarantine.yaml` at the root of your repository is no longer
  git-ignored: it is your organization's file now (`disable:`). The host
  config stays in `/opt/quarantine/quarantine.yaml`.

### Removed

- `manifest_export_versions` in `lib/common.sh`. It was undocumented and
  only the platform used it.

### Fixed

Nothing.

### Do this by hand

Nothing for an environment that keeps its `compose.yaml`. When you switch
one to a generated compose file:

- An environment in a repository that is not a copy of the platform (it has
  its own `.gitignore`) and has no `compose.yaml`: add a line
  `compose.generated.yaml` to `environments/<env>/.gitignore`. Copies of
  the platform get it from the platform's `.gitignore`.
- If your manifest has `garage-ui` and you drop `compose.yaml`, keep
  `garage` in the manifest too.

## 1.6.4

### Changed

Nothing.

### Fixed

- Traefik records each request's full path in traces (1.5.0), so a token
  in a path, such as `/invite/<token>`, was stored in SigNoz. The collector
  now replaces long opaque path segments with `{redacted}`: 20 or more
  letters, digits, `-` and `_` (hex, base64url, UUIDs), or a JWT. Short
  ids such as `/users/42` stay readable. Long slugs are hidden too.

### Do this by hand

Nothing. Spans already stored keep their paths until they expire.

## 1.6.3

### Changed

Nothing.

### Fixed

- `quarantine core update`, the laptop command that takes a release:
  - When `main` has commits not yet on origin, it now says so and how to
    move them to a branch, instead of suggesting `git pull --ff-only`.
  - A plain local tag on the same commit as upstream's release is used,
    not refused.
  - Ctrl-C during the merge (even pressed twice) undoes it and goes back
    to `main`, like a failed merge, and exits with 130. So does a failure
    while copying the deploy workflow.
  - The command itself uses `git checkout` instead of `git switch`, so it
    also runs with git older than 2.23. (The guides still show
    `git switch` for the steps you type yourself.)
  - It always merges the release tag, even if you have a branch with the
    same name.
  - Clearer messages for a detached HEAD, a missing subcommand and a
    `VERSION` newer than upstream's newest release.

### Do this by hand

Nothing.

## 1.6.2

### Changed

Nothing.

### Fixed

- A deploy that changed only a config file a container mounts (for
  example the collector's `ingester.yaml` in 1.6.1) left the container
  running on the old file: Compose does not notice such a change.
  `quarantine start` now recreates any running container that mounts a
  file from the repository newer than the container itself, and logs
  which file it was.

### Do this by hand

Nothing. If you took 1.6.1, this deploy also recreates the collector, so
its Docker API filter starts working.

## 1.6.1

### Changed

Nothing.

### Fixed

- With Traefik tracing on (1.5.0), Traefik's Docker client also traced
  every call it made to the Docker socket: thousands of `GET /v1.54/...`
  spans after each Traefik restart. The collector now drops spans sent to
  the Docker socket, so SigNoz shows only real requests.

### Do this by hand

Nothing. Spans already stored stay until they expire.

## 1.6.0

### Changed

- New: `quarantine core update [vX.Y.Z]`, run on your laptop in your
  organization's repository. It makes the branch `upgrade/core-vX.Y.Z`,
  merges the release into it, copies the deploy workflow, and prints the
  "Do this by hand" part of every release it brings in. It pushes nothing.
  Without a version it takes the newest release. It needs only `git` and
  Bash 4.4.

### Fixed

Nothing.

### Do this by hand

Nothing. Take this release the old way, with `git merge`, as in "Take a
platform update"; use `bin/quarantine core update` for the next one.

## 1.5.0

### Changed

- Traefik traces requests where `observability: true`. It starts a trace
  for every HTTPS request, sends its span to the collector, and passes the
  trace id to the app in the `traceparent` header, so an app with
  OpenTelemetry joins the same trace. Elsewhere it traces nothing. See
  "Traces" in [architecture.md](docs/site/architecture.md).
- The generated `.env` has a new line, `TRAEFIK_TRACING`, written from the
  manifest. Do not set it in `settings.env`: a key the platform writes
  cannot be set there.

### Fixed

Nothing.

### Do this by hand

Nothing. Traefik restarts once on the next deploy, which drops open
connections for a moment.

## 1.4.0

### Changed

- SigNoz goes from v0.143.0 to v0.152.0, and its collector from v0.144.11
  to v0.144.17. ClickHouse stays on 25.12.5.
- Logs are now written twice for a while: SigNoz is moving log bodies to
  a new storage format and fills both the old and the new one. Expect
  more disk for logs (up to the size of the log bodies, reached one
  retention period after the upgrade) and roughly 25% more CPU and memory
  for the collector. See SigNoz's
  [guide](https://signoz.io/guides/json-logs-migration).
- The collector drops data older than 15 days when it arrives, and tidies
  log fields before they are stored (`filter/drop_stale`,
  `signozlogsnormalizer`, as in SigNoz's own example).
- Alert rules move to SigNoz's new format on the first start. SigNoz does
  this by itself.

### Fixed

Nothing.

### Do this by hand

Only if `observability` is on in an environment:

- Take 1.3.0 first and deploy it everywhere `observability` is on.
  SigNoz cannot go from v0.134.0 straight to v0.152.0.
- Check there is room for the extra log data, and give the collector more
  memory if you limit it.
- Scripts that call SigNoz's old v1 alert rules or saved views APIs stop
  working. If you have none, there is nothing to do.

## 1.3.0

### Changed

- SigNoz goes from v0.134.0 to v0.143.0, and its collector from v0.144.6
  to v0.144.11. This is the first of two steps to SigNoz v0.152.0:
  SigNoz requires every install to run v0.143.0 before any later release,
  so 1.4.0 takes it the rest of the way.
- The collector's traces pipeline gets the two processors SigNoz v0.143.0
  expects (`signozspanmapper`, `signozllmpricing`). They are what SigNoz's
  new AI Observability pages read.
- Dashboards move to SigNoz's new format and alert channels are checked
  on the first start. SigNoz does this by itself.

### Fixed

Nothing.

### Do this by hand

Only if `observability` is on in an environment:

- Deploy this release and wait until SigNoz is up before you take 1.4.0.
  Check with `docker ps --filter name=quarantine-signoz` on the server:
  `quarantine-signoz` should say `healthy` and `quarantine-signoz-migrator`
  should have exited with code 0.
- Everyone who uses the SigNoz web UI has to sign in again once. SigNoz
  now uses a different kind of login session.
- Scripts that call SigNoz's old v1 dashboard API stop working. If you have
  none, there is nothing to do.

## 1.2.0

### Changed

- The CLI reads core files from its own folder and organization files from
  the configured repo (no change when they are the same folder). New:
  `QUARANTINE_CORE` for extensions, `quarantine init --org-dir`. Extensions
  that source the core library through `extensions/../../lib` should use
  `${QUARANTINE_CORE}/lib` instead.

### Fixed

- Extension commands are now looked up in the organization's repo, not the
  CLI's folder. This only matters when the two differ.

### Do this by hand

Nothing is required. If one of your extensions sources the core library
through `extensions/../../lib`, switch it to
`"${QUARANTINE_CORE}/lib/common.sh"`.

## 1.1.1

### Changed

Nothing.

### Fixed

- Switching observability on (`observability: true`) no longer stops a
  deploy halfway. `quarantine start` started SigNoz without naming its
  services, so Docker Compose could also replace other containers,
  including the CI runner the deploy was running on. The deploy then ended
  with "The operation was canceled". It now starts only the observability
  services.

### Do this by hand

Nothing. If a deploy already stopped this way, the runner containers are
left stopped on the server; start them again with `quarantine start` on the
server, then deploy this release.

## 1.1.0

### Changed

- A new environment no longer includes `infra/edge/oauth2-proxy/compose.yaml`.
  The file has held no service for a while, only the `edge` network, which
  other files declare too. It stays, as a stub, until the next major
  release, so environments that still include it keep starting. Its notes
  on who can sign in moved to "Add OIDC to an app" in the docs.
- The start guide uses this release, and the release steps keep it current.

### Fixed

- `quarantine start` no longer prints "stopping '<app>' (no longer in
  manifest)" for apps that are not running. On a first start that was every
  app you had not switched on.
- The start guide now runs `gh repo set-default`. Without it, `gh pr create`
  in an organization's checkout aimed at the public platform repository.

### Do this by hand

Nothing has to be done to take this release. Before the next major release
(2.0.0), which deletes the file, remove this line and the two comment lines
above it from every `environments/<env>/compose.yaml` in your repository,
through a pull request:

```yaml
  - path: ../../infra/edge/oauth2-proxy/compose.yaml
```

Also remove the file from any script of your own that passes it to
`docker compose` with `-f`.

If you made your repository before this release, also run this once in your
checkout, with your own repository's name:

```bash
gh repo set-default QualiSoft/platform
```

## 1.0.1

### Changed

Nothing.

### Fixed

- The tests now fail when `VERSION` and the newest entry in this file
  disagree, so a release cannot ship with one of them forgotten.

### Do this by hand

Nothing.

## 1.0.0

The first public release.

### Changed

- The platform core is public. It holds the `quarantine` CLI, the shared
  services (Traefik, Postgres, Zitadel, optional observability and GitHub
  Actions runners), the shared apps in `catalog.yaml`, and the template for
  a new environment.
- An organization runs it from its own private repository, created from
  this release. Its environments, its apps (`catalog.org.yaml`,
  `apps/first-party/`), its settings (`settings.env`), its secrets and its
  own commands (`extensions/`) live there, and it takes later releases by
  merging their tags.

### Fixed

Nothing.

### Do this by hand

Nothing.
