# Architecture

This document covers the repository layout and the reasoning behind each
top-level folder. See [Status](#status) at the bottom for exactly what's
built and what's still open.

## Repository layout

```
platform/
├── bin/quarantine                 # the CLI
├── install.sh                     # curl-able bootstrapper
├── VERSION                        # the platform version, printed by `quarantine version`
├── catalog.yaml                   # shared apps: name, kind, compose path, subdomain, needs_db, needs_oidc, needs_bucket
├── catalog.org.yaml               # your organization's own apps, same format (optional; not in the core)
├── .sops.yaml                     # one age key per environment, enforced by path
│
├── infra/                         # shared platform services, grouped by function
│   ├── edge/
│   │   ├── traefik/                 # TLS termination, ACME, routing
│   │   └── oauth2-proxy/            # leftover: just the `edge` network (sidecars live in each app's compose.yaml)
│   ├── identity/
│   │   └── zitadel/                 # OIDC identity provider (API + Login v2 UI)
│   ├── data/
│   │   ├── postgres/                # shared Postgres — one database + role per consumer
│   │   └── redis/                   # shared Valkey/Redis — no consumer yet, provisioned ahead of need
│   ├── observability/                # compose profile: "observability" (opt-in per environment)
│   │   ├── otel-collector/           # OTLP ingestion
│   │   └── signoz/                   # SigNoz UI/API + its ClickHouse telemetry store
│   └── ci/
│       └── github-runner/            # self-hosted Actions runners, one pair per environment
│
├── apps/
│   ├── third-party/                 # compose + config only, never source: uptime-kuma, vaultwarden,
│   │                                #   n8n, listmonk, notify, portainer, searxng, garage, garage-ui
│   └── first-party/                  # your own apps' deploy fragments (empty in the core)
│
├── environments/
│   ├── _template/                    # copied by `quarantine init` for new environments
│   │   ├── compose.yaml               # include: graph; copied only in the fork layout (see below)
│   │   ├── manifest.yaml              # desired state: which apps/versions are active
│   │   └── secrets.example.yaml       # PLAINTEXT key-list template — see Secrets below
│   └── <env>/                         # one per environment, created by `quarantine init` (not in the core)
│
├── extensions/                      # your organization's own commands and hooks (empty in the core)
├── provisioners/                    # postgres.sh, zitadel.sh, garage.sh, backup.sh
├── lib/                             # shared shell code: common.sh, catalog.sh, appenv.sh,
│                                    #   envfile.sh, extensions.sh, repoaccess.sh, versions.sh
├── scripts/                         # helpers never run by `quarantine start` (see below)
├── tests/                           # `bash tests/run.sh`
├── docs/
├── .github/workflows/
└── README.md
```

## Rationale per top-level folder

**`bin/`** — the single CLI entry point end users and CI invoke:
`quarantine init/start/app add/app remove/status/version/upgrade/destroy`. See
`bin/quarantine`'s own top-of-file comment for its conventions
(`QUARANTINE_HOME` resolution, `qcompose()`, secrets threading).

**`install.sh`** — the curl-able bootstrapper referenced by the README
quickstart: installs Docker + compose plugin, git, curl, age, sops, yq,
verifies flock is present, clones this repo, and symlinks
`bin/quarantine` onto `PATH`. Debian/Ubuntu only.

**`catalog.yaml`** and **`catalog.org.yaml`** — where every app is
declared: name, kind, compose path, subdomain, whether it needs the
shared Postgres or an OIDC client. `catalog.yaml` holds the shared
(third-party) apps, `catalog.org.yaml` this organization's own
(first-party) apps; the CLI reads both (`lib/catalog.sh`).
`scripts/new-app.sh` writes new entries to the right one, and
`quarantine app add` reads them; nothing app-specific is hardcoded
anywhere else.

**`.sops.yaml`** — enforces one age key per environment by path
(`environments/dev/.*` → dev key, `environments/prod/.*` → prod key).
The core ships it with no rules (`creation_rules: []`); `quarantine init`'s
`ensure_sops_rule` adds one rule per environment, with that environment's
own age public key, the first time it runs for that environment name (see
the comment above `ensure_sops_rule` in `bin/quarantine`).

**`infra/`** — shared platform services, one function per subfolder,
never more than two levels deep:
- `edge/` — the boundary between the internet and everything else:
  Traefik (TLS/routing) and oauth2-proxy (forward-auth for apps without
  native OIDC).
- `identity/` — Zitadel, the OIDC provider every authenticated app and
  the CLI's own provisioners depend on.
- `data/` — shared, reusable datastores: Postgres (serves Zitadel and any
  future catalog app via one database + role each — plain stock
  `postgres:17.12-alpine`, see the pin note in
  `infra/data/postgres/compose.yaml` for why an earlier Immich-specific
  vector-extension fork was reverted when Immich was deferred out of the
  initial catalog), Redis/Valkey (no consumer yet, provisioned ahead of
  need for first-party apps). Deliberately excludes datastores that are
  tightly coupled to a single consumer and not meant to be shared —
  SigNoz's ClickHouse lives inside `observability/signoz/`, because
  reaching into `infra/data/` for it would suggest a sharing model that
  doesn't actually exist.
- `observability/` — OpenTelemetry collection (`otel-collector/`) and
  SigNoz (`signoz/`), split into two fragments sharing one Docker network
  so the collector and the telemetry store it feeds can be reasoned about
  independently. Profile-gated behind `observability`, and OPT-IN per
  environment: `quarantine start` brings it up only when that environment's
  `manifest.yaml` sets `observability: true`. Seven containers and roughly
  1.5 GB of RAM — the largest single line item in the shared-infra footprint,
  and worth not paying for on a small host, or on an environment nobody is
  currently instrumenting.

  The flag is deliberately skip-only: `false` means "do not start it", never
  "stop it". A reconcile loop that silently killed a SigNoz stack somebody
  had brought up by hand to debug something would be a far worse failure than
  leaving seven containers running, so turning observability off is two
  explicit steps — set the flag, then stop it yourself. `quarantine status`
  and `quarantine destroy` both still cover the profile unconditionally, so a
  stack running against a false flag stays visible and removable.
- `ci/` — the self-hosted GitHub Actions runner pool (`github-runner/`).
  Every environment gets its own pool, switched on by
  `quarantine runner configure`: `runner: true` in the environment's
  `manifest.yaml`, plus the include line in its `compose.yaml` if it still
  has one (the template has that line commented out) — see
  `docs/runners-and-sandboxing.md` for the label/ownership model.

**`apps/`** — catalog-managed applications, split by provenance:
`third-party/` holds compose + config for vendored apps and must never
contain source code; `first-party/` holds thin deploy fragments
referencing `ghcr.io/...` images for your organization's own apps — never
their source, which lives in each app's own repository. Third-party apps
are listed in `catalog.yaml`, first-party ones in `catalog.org.yaml`. The
core ships `first-party/` empty.

**`environments/`** — an environment is just a directory: `_template/` is
the only one in the core; real environments (`dev`, `prod`) get created by
`quarantine init` in your organization's own repository and are committed
there once they exist (their `secrets.sops.yaml` is safe in git —
encrypted). An environment may also hold `settings.env` (plain settings)
and `apps/<app>.sops.env` (encrypted secrets for one app).

**`extensions/`** — your organization's own commands and hooks. The core
ships it empty; see
[What is yours and what is the platform's](site/guides/organizations/what-goes-where.md).

**`provisioners/`** — idempotent scripts that ensure a database+role
(`postgres.sh`), a Zitadel project+OIDC client (`zitadel.sh`) or an S3
bucket+key (`garage.sh`) exist for whatever the manifest currently lists.
`backup.sh` runs the `quarantine backup` commands. Both are called from `bin/quarantine`
— never invoked by an operator directly, though both accept the same
`<repo_root> <env> <plaintext_secrets_file> <name>` per-app signature if
invoked standalone (e.g. for debugging). `zitadel.sh` additionally has an
`ensure-features` mode that's instance-wide rather than per-app — it takes
no `<name>` argument (`<repo_root> <env> <plaintext_secrets_file>` only) and
self-heals the live instance's `loginV2.required` feature flag via
Zitadel's `SetInstanceFeatures` API; `bin/quarantine` calls it on every
`start`, right after `zitadel-login` reports healthy.

**`lib/`** — shared shell code, so every script (CLI, provisioners,
`scripts/new-app.sh`) behaves the same way. `common.sh` holds the output
helpers, the yq/sops wrappers, the compose wrapper (`qcompose`),
health-gating and secret handling. The others each do one thing:
`catalog.sh` reads both catalog files, `appenv.sh` decrypts per-app
secrets files, `envfile.sh` reads `settings.env`, `extensions.sh` loads
`extensions/`, `repoaccess.sh` sets up a deploy key, `versions.sh` pins
tool versions.

**`scripts/`** — dev/maintenance helpers that are never invoked by
`quarantine start` itself, as opposed to `provisioners/`, which is:
`new-app.sh` (scaffolds an app), `install-deps.sh` (installs sops, yq and
age in CI), `export-core.sh` and `check-core-tree.sh` (build and check the
public core tree; `org-paths.txt` lists the paths that stay out of it).

**`docs/`** — this file, plus [`adding-an-app.md`](adding-an-app.md),
[`adding-oidc-to-your-app.md`](adding-oidc-to-your-app.md),
[`runners-and-sandboxing.md`](runners-and-sandboxing.md) and
[`vm-sizing-and-provisioning.md`](vm-sizing-and-provisioning.md).
`docs/site/` holds the guides and CLI reference
([start here](site/index.md)). The guide for setting the platform up for an
organization is
[`docs/site/guides/organizations/start.md`](site/guides/organizations/start.md).

**`.github/workflows/`** — `verify-secrets-encrypted.yml` (fails CI if any
`secrets.sops.yaml` anywhere in the repo is missing SOPS's `sops:` metadata
stanza, i.e. isn't actually encrypted) plus `lint-and-validate.yml`
(shellcheck on every shell script, a catalog check, and `docker compose
config` validation of `environments/_template/compose.yaml` and every
`environments/<env>/compose.yaml`, on every PR).

**`README.md`** — what the platform is and where to start.

## Core root and org root

The CLI works with two folders. In the fork layout they are the same
folder, `/opt/quarantine/repo`. In the pinned layout (platform 1.8.0 and
newer) they differ: the core root is the release in use,
`/opt/quarantine/core/<version>` (reached through `core/current`), and
the org root is the organization's repository, `/opt/quarantine/org`. See
[Pin a platform release](site/guides/organizations/pinned.md).

- **Core root** is the folder the `quarantine` command lives in (also
  exported to extensions as `QUARANTINE_CORE`). The platform's own files
  are read from here: `lib/`, `provisioners/`, `catalog.yaml`,
  `environments/_template/`, `VERSION`, `infra/` and `apps/third-party/`.
- **Org root** is the repository named by `org:` (pinned layout) or
  `repo:` (fork layout) in `/opt/quarantine/quarantine.yaml`
  (`QUARANTINE_REPO`). The organization's
  files are read from here: `environments/<env>/`, `.sops.yaml`,
  `catalog.org.yaml`, `extensions/` and `.quarantine-locks/`.

`quarantine init --org-dir DIR` writes the new environment into the org
root. Extension commands are looked up in the org root, and hooks and
commands both get `QUARANTINE_CORE`.

An environment in a separated layout has no `compose.yaml`: `quarantine
init` does not write one there, and `quarantine start` refuses to run while
one exists, because a hand-written file includes platform files by relative
path. `start` writes `compose.generated.yaml` from the manifest instead
(`lib/assemble.sh`). In the fork layout `init` still copies the template's
`compose.yaml`, and `start` uses it while it exists.

`quarantine upgrade` refuses while the two folders differ; in the pinned
layout `quarantine deploy` fetches and switches releases instead.

## Secrets

See `.sops.yaml` and `environments/_template/secrets.example.yaml` for the
full model. In short: `secrets.example.yaml` is a plaintext list of
required keys, never encrypted and never deployed as-is — `quarantine
init` reads it only to know which keys to fill, then writes
`environments/<env>/secrets.sops.yaml` directly in already-encrypted form.
Plaintext must never exist at a deployable path, not even transiently.
Two backstops enforce this: the CI workflow above, and `.gitignore`
patterns rejecting any `environments/*/secrets*.yaml` variant that isn't
the `.sops.yaml`-suffixed, actually-encrypted file.

## Zitadel API

`provisioners/zitadel.sh` uses Zitadel's v2 resource APIs — Connect
protocol (`POST /<package>.<Service>/<Method>`, JSON body), confirmed
directly against `zitadel/zitadel`'s own `.proto` sources
(`zitadel.project.v2.ProjectService`, `zitadel.application.v2.
ApplicationService`) rather than the older v1 gRPC-gateway "management"
API. Authentication is a Personal Access Token (PAT), not a machine JSON
key: `infra/identity/zitadel/compose.yaml` bootstraps a dedicated
`quarantine-provisioner` machine user via `ZITADEL_FIRSTINSTANCE_ORG_
MACHINE_*` on first boot, writing its PAT to a volume the provisioner
reads exactly once and persists into `secrets.sops.yaml`. A PAT was chosen
over a machine key file because it needs no token-exchange step and
avoids the `urn:zitadel:iam:org:project:id:zitadel:aud` audience-scope
requirement that applies to regular OAuth2 access tokens — a Bearer PAT
works directly against every v1 and v2 endpoint.

Two things worth knowing if you're extending `zitadel.sh`:

- **Every API call goes over the internal `edge` Docker network**
  (`http://zitadel-api:8080/...`, via a throwaway `curlimages/curl`
  container), never through the public `https://auth.${DOMAIN}/api/...`
  route. The public route depends on DNS propagation and ACME (DNS-01)
  cert issuance, neither guaranteed to have completed the moment
  `zitadel-api` reports healthy; going in-network sidesteps both.
- **Every call needs an explicit `Host: auth.${DOMAIN}` header.** Zitadel
  resolves which instance (tenant) a request belongs to from the request's
  Host/origin matched against `ZITADEL_EXTERNALDOMAIN` — not from how the
  TCP connection was actually addressed. Omitting it fails with
  `{"code":5,"message":"... Instance not found"}` (verified empirically).

Each catalog app with `needs_oidc` gets its own project (catalog
`zitadel_project`, default the app's name) holding its roles and one OIDC application; `client_id`/`client_secret` are captured and
persisted immediately (Zitadel only returns the secret once, at creation).
If a prior provisioning run created the Zitadel-side application but was
killed before persisting its credentials, the next run finds it by name
and calls `GenerateClientSecret` to mint fresh, usable credentials for the
*existing* application rather than creating a duplicate.

`infra/identity/zitadel/compose.yaml` also adds one manager role to
Zitadel's own: `ORG_USER_DELETER`, which can only delete people. The
variable for it, `ZITADEL_INTERNALAUTHZ_ROLEPERMISSIONMAPPINGS`, replaces
Zitadel's whole list, so the file holds a copy of that list. When a new
Zitadel version changes the list, `tests/test_zitadel_roles.sh` fails and
prints the lines to add or remove. Make those changes in the same pull
request as the new version. The test downloads Zitadel's list; without
internet it is skipped, except in CI.

## Status

Built and in use: everything in the layout above. `init` → `start` →
idempotent re-`start` → `app add`/`app remove` → `status` → `destroy`
has been run end to end, including real OIDC provisioning against a live
Zitadel. The open gaps are listed where they apply, for example
"Known gaps" in [PR sandboxes](site/guides/pr-sandboxes.md) and
"Open items" in [VM sizing](vm-sizing-and-provisioning.md#open-items).
