# Adding an app to the catalog

Every catalog-managed app is declared in one of two files: `catalog.yaml`
(shared, third-party apps) or `catalog.org.yaml` (this organization's own,
first-party apps, same format). `bin/quarantine` and `provisioners/*.sh` read
both at runtime and hardcode nothing app-specific. `quarantine app add <name>`
refuses to touch a manifest unless `<name>` already has an entry in one of
them (it dies with `'<name>' is not in catalog.yaml or catalog.org.yaml — see
docs/adding-an-app.md` if not — that message is what points people here).

In the pinned layout the organization's repository has no `scripts/`; run
the script from a clone of the pinned release and move its output into the
organization's repository, as
[Add an app](site/guides/apps/add-an-app.md#in-the-pinned-layout) shows.

Adding a real app is two phases: `scripts/new-app.sh` scaffolds the
mechanical, always-the-same-shape parts; everything specific to the app you're
actually adding is a manual step afterward. Skipping a manual step doesn't
fail loudly at scaffold time — it fails later, confusingly, at `quarantine
start` or inside the app itself. This doc is the checklist that keeps that
from happening.

## 1. Catalog field reference

Both files use the same fields.

| Field | Meaning |
|---|---|
| `name` | Matches the compose `profile` name and the `manifest.yaml` entry. Also the basis for the exported `<APP>_VERSION` var and the injected `OIDC_CLIENT_ID_<APP>` / `S3_BUCKET_<APP>` / etc. vars (name upper-cased, hyphens → underscores). No database URL is injected; see 3.3. |
| `kind` | `"core"` (always-on infra, not user-removable) or `"app"` (third-party/first-party, catalog-managed via `quarantine app add`/`remove`). **Not** the same axis as the `apps/<kind>/` directory split below — see the note at the end of this section. |
| `title` | Optional. The app's name for people, shown by the web panel. Default: `name` with spaces and a capital first letter. |
| `summary` | Optional. One plain sentence for the web panel, at most 90 characters. |
| `category` | Optional. Where the web panel shows the app: `apps`, `tools` or `shared`. Default: `apps` in `catalog.org.yaml`, `tools` in `catalog.yaml`. |
| `compose_path` | Path to the compose fragment, relative to repo root. |
| `subdomain` | The Traefik `Host()` label prefix; full host is `<subdomain>.${DOMAIN}`. |
| `needs_db` | If `true`, `provisioners/postgres.sh` creates a database + role named after `name` (hyphens → underscores) before the app starts. |
| `needs_oidc` | If `true`, `provisioners/zitadel.sh` creates a Zitadel project + OIDC client before the app starts, and the CLI injects `OIDC_CLIENT_ID_<APP>` / `OIDC_CLIENT_SECRET_<APP>`. |
| `needs_bucket` | If `true`, `provisioners/garage.sh` creates an S3 bucket named after `name` and a key limited to it, and the CLI injects `S3_BUCKET_<APP>` / `S3_ACCESS_KEY_ID_<APP>` / `S3_SECRET_ACCESS_KEY_<APP>`. Needs `garage` in the same manifest. Optional. |
| `oidc_redirect_uris` | Redirect URIs registered on the OIDC client. Only present when `needs_oidc` is true. |
| `notes` | Free-text caveats — surfaced by `quarantine app add` and read by whoever's adding the next app. |

Uptime Kuma's entry, quoted verbatim from `catalog.yaml`, is the worked
example to copy from for a single-origin `needs_oidc: true` app (see
`docs/adding-oidc-to-your-app.md` for the multi-origin shape):

```yaml
  - name: uptime-kuma
    kind: app
    title: Uptime Kuma
    summary: Checks that your sites are up and warns you when they are not.
    category: tools
    compose_path: apps/third-party/uptime-kuma/compose.yaml
    subdomain: status
    needs_db: false
    needs_oidc: true
    oidc_redirect_uris:
      - "https://status.${DOMAIN}/oauth2/callback"
    notes: >-
      Uptime Kuma itself has no native OIDC support — the OIDC client this
      entry provisions is consumed by an oauth2-proxy sidecar (not Uptime
      Kuma directly), which forward-auth-protects the admin UI while public
      status-page paths stay unauthenticated on the same host. Monitors run
      from inside this host only — an external uptime probe is a separate,
      out-of-scope concern (see docs/architecture.md).
```

Note the two unrelated meanings of "kind" in play: `catalog.yaml`'s `kind:
app` field (vs. `core`) is about lifecycle — whether `quarantine app
add`/`remove` manages it. The `<kind>` argument to `scripts/new-app.sh`
(`third-party` vs `first-party`) is about provenance — which `apps/<kind>/`
directory the compose fragment lives in. Every app scaffolded by
`scripts/new-app.sh` gets `kind: app` in its catalog entry regardless of which
`apps/` subdirectory it lands in (the entry goes in `catalog.org.yaml` for
`first-party`, in `catalog.yaml` for `third-party`).

## 2. Scaffold with `scripts/new-app.sh`

```
Usage: scripts/new-app.sh <name> <kind> [--subdomain <sub>] [--image <ref>]

  <name>   catalog/profile name, e.g. "paperless" (lowercase, hyphens ok)
  <kind>   "third-party" or "first-party"

Options:
  --subdomain <sub>   Host prefix for Traefik routing (default: <name>)
  --image <ref>        Image reference to pre-fill (default: a CHANGEME
                        placeholder — third-party apps rarely have a
                        knowable ${<APP>_VERSION}-pinned tag at scaffold
                        time; first-party apps default to
                        ghcr.io/<org>/<name>)
```

Example:

```
scripts/new-app.sh paperless third-party --subdomain docs
```

This is idempotent in the safe direction only: it **refuses to overwrite**
an existing `apps/<kind>/<name>/` folder or an existing catalog entry (in
either file) with that name. If you need to re-scaffold, remove both by hand first.

It produces two things:

- **`apps/<kind>/<name>/compose.yaml`** — joins the `edge` network, carries
  Traefik labels routing `<subdomain>.${DOMAIN}` to the service, a
  `CHANGEME` healthcheck placeholder, and an image pinned via
  `${<APP>_VERSION:-CHANGEME}`.
- **A new catalog entry** (in `catalog.org.yaml` for `first-party`, in
  `catalog.yaml` for `third-party`) — `kind: app`, the right `compose_path` and
  `subdomain`, `needs_db: false`, `needs_oidc: false`, and a `notes:
  "CHANGEME: scaffolded by scripts/new-app.sh, not yet reviewed."` field.

Neither is meant to run as-is. Every `CHANGEME` in both files is a marker for
step 3 below.

## 3. Manual follow-up (the part `scripts/new-app.sh` can't do for you)

### 3.1. Fill in the scaffolded `compose.yaml`

Open `apps/<kind>/<name>/compose.yaml` and replace every `CHANGEME`:

- The real image reference and version (the `${<APP>_VERSION:-CHANGEME}`
  variable is fine to keep — it's how `quarantine app add --version`
  reaches the container — just point `image:` at the real registry path).
- A real `healthcheck.test` command — `["CMD", "true"]` always reports
  healthy and defeats `wait_healthy`'s purpose during `quarantine start`.

### 3.2. Flip `needs_db` / `needs_oidc` in the catalog entry

The entry is in `catalog.org.yaml` for your own (first-party) apps, in
`catalog.yaml` for shared ones.

Leave `false` alone if the app genuinely needs neither. Otherwise:

- **`needs_db: true`** — `provisioners/postgres.sh` will automatically
  create a role + database named after `<name>` the first time `quarantine
  start` reconciles this app. No catalog field beyond the flag itself is
  required.
- **`needs_bucket: true`** — `garage` must be in the same environment's
  manifest. `quarantine start` starts Garage first, then
  `provisioners/garage.sh` creates a bucket named `<name>` and an access
  key that only works on it. Use `${S3_BUCKET_<APP>}`,
  `${S3_ACCESS_KEY_ID_<APP>}` and `${S3_SECRET_ACCESS_KEY_<APP>}` in the
  compose file, endpoint `http://garage:3900`, region `garage`, and
  path-style addressing.
- **`needs_oidc: true`** — add an `oidc_redirect_uris` list (see the
  uptime-kuma entry above for the shape). `provisioners/zitadel.sh` will
  automatically create the app's own Zitadel project (catalog
  `zitadel_project`, default the app's name), its roles (`zitadel_roles`) and one OIDC application.
  The project's role check is on unless `zitadel_role_check: false`. This catalog flip is only the first
  step, not the whole thing — see `docs/adding-oidc-to-your-app.md` for the
  oauth2-proxy consumer block and Traefik middleware wiring the app
  actually needs to be fronted.

Both provisioners are called automatically by `quarantine start` for every
manifest app whose catalog record sets the corresponding flag — you never
invoke `provisioners/*.sh` directly in normal use.

### 3.3. Wire up secrets, if the app needs any

Whether this step applies — and what it looks like — depends on *which*
kind of secret the app needs:

- **The app's Postgres password (`needs_db: true`)** — nothing to wire on
  the secrets.sops.yaml side. `provisioners/postgres.sh` reads
  `.apps["<name>"].db_password` out of `secrets.sops.yaml` and, if it's
  missing or still a `CHANGEME*` placeholder, generates one with
  `gen_password` and persists it via `secrets_set` — the same
  lazy-generate-on-first-run behavior already used for Zitadel's own
  database password. It's worth adding a
  `db_password: "CHANGEME-generated-on-first-start"` line under
  `apps.<name>:` in `environments/_template/secrets.example.yaml` anyway, purely
  so the key is discoverable/documented — but it does **not** need to go in
  `bin/quarantine`'s `REQUIRED_SECRET_KEYS` array, and `quarantine init`
  never sees or generates it.

  That's only half of it, though: nothing above gets the password INTO
  your app's own compose environment as a usable `${VAR}` — unlike
  `needs_oidc`, there is no generic `DATABASE_PASSWORD_<APP>` injection in
  `bin/quarantine` (confirmed by reading `generate_env_file`: it has an
  OIDC block, but no equivalent one for `needs_db`). The way n8n
  (`apps/third-party/n8n/compose.yaml`, `catalog.yaml`'s `n8n` entry — the
  first `needs_db: true` catalog app) solves this without touching
  `bin/quarantine`: add a `generated_secrets` entry whose `key` is the
  exact same `db_password` postgres.sh already writes, e.g.
  `{key: db_password, env: DATABASE_PASSWORD_<APP>, generator: alnum32}`.
  `generate_env_file`'s existing `generated_secrets` loop then reads that
  same secrets.sops.yaml value back out and exports it — reusing whichever
  of postgres.sh or that loop happened to generate it first, since both
  call the same generator and reconcile_apps re-runs generate_env_file
  after every provisioner has run. Use an app-namespaced `env` name
  (`DATABASE_PASSWORD_<APP>`, not your app's own literal
  `DB_POSTGRESDB_PASSWORD`-style var) — `generated_secrets` values land in
  one flat per-environment `.env`, so a bare, non-namespaced name risks
  colliding with a future app's own generated secret.
- **The app's OIDC client id/secret (`needs_oidc: true`)** — nothing to
  wire, full stop. `provisioners/zitadel.sh` persists
  `.apps["<name>"].oidc_client_id` / `.oidc_client_secret` into
  `secrets.sops.yaml` the first time it provisions the app (Zitadel only
  returns the client secret once, at creation), and `generate_secrets`/
  `generate_env_file` in `bin/quarantine` both derive their per-app OIDC
  handling from `catalog.yaml`'s own `needs_oidc` entries — the same way
  `<APP>_VERSION` is already derived from the manifest, not a hardcoded
  list. `OIDC_CLIENT_ID_<APP>`/`OIDC_CLIENT_SECRET_<APP>` land in the
  generated `.env` automatically the moment this catalog entry sets
  `needs_oidc: true`; nothing in `bin/quarantine` needs touching. Adding
  matching `CHANGEME-captured-from-zitadel-at-provision-time` placeholder
  lines to `secrets.example.yaml` under `apps.<name>:` (mirroring the
  uptime-kuma entry) is good practice for a shared app, but optional — these are **not** `REQUIRED_SECRET_KEYS` members, and the key
  gets created either way. See `docs/adding-oidc-to-your-app.md` for the
  Traefik/oauth2-proxy side of onboarding a `needs_oidc` app (the
  `catalog.yaml` redirect URIs above are only half of it).
- **Any other secret the app needs that has nothing to do with Postgres or
  Zitadel** — no change to `bin/quarantine` is needed. Which file it goes
  in depends on who makes the value:
  - **A value the platform can generate** (an admin password, a session
    secret, an encryption key): add a `generated_secrets` entry to the
    app's catalog entry, e.g.
    `{key: session_secret, env: SESSION_SECRET_<APP>, generator: alnum32}`.
    `quarantine start` generates it once, keeps it in `secrets.sops.yaml`
    under `apps.<name>:`, and writes it to `.env` as `env`. The field is
    described at the top of `catalog.yaml`.
  - **A value a person supplies** (a third-party API key, an SMTP
    password): put it in `environments/<env>/apps/<name>.sops.env`, an
    encrypted `KEY=value` file, and load it in the app's compose fragment
    with `env_file` (`required: false`). Only that app's containers see it.
    See [Secrets you supply for one app](site/guides/secrets.md#secrets-you-supply-for-one-app).

If the app needs none of the above (no DB, no OIDC, no bespoke secret), skip
this step entirely — that's exactly Uptime Kuma's `needs_db: false` case,
minus the OIDC half it does need.

### 3.4. Add the app to the compose include graph

Only for an environment that has its own `environments/<env>/compose.yaml`
(the fork layout, where `quarantine init` copies one from the template).
An environment without one (every environment in the pinned layout) needs
nothing here: `quarantine start` writes `compose.generated.yaml` with every
app in the manifest.

An environment's `compose.yaml` `include:` section is a plain list of
paths, gated at runtime by Compose profiles, not by which paths are
listed — so a missing include line means the app's services never exist
in the assembled config at all, regardless of `manifest.yaml`. Add:

```yaml
  - path: ../../apps/<kind>/<name>/compose.yaml
```

**Where to add it.** A third-party (shared) app goes in
`environments/_template/compose.yaml` **and** in each existing
`environments/<env>/compose.yaml` that should run it: the template is
copied into `environments/<env>/` only once, at `quarantine init` time, and
nothing re-syncs it afterward. A first-party app goes only in the
environments that run it — the template lists no organization apps.
`quarantine app add` refuses an app whose include line is missing from
that environment's `compose.yaml`, so add the line first.

## 4. Test it

```
quarantine app add <name>          # [--version <v>] optional
quarantine start
quarantine status
```

- `quarantine app add` validates `<name>` against `catalog.yaml` and
  `catalog.org.yaml`, checks that `environments/<env>/compose.yaml` includes
  the app's compose file when the environment has that file (it stops with
  an error naming the line to add if not), and adds it to `environments/<env>/manifest.yaml`. It — like `app remove` — never
  commits or pushes; it prints a reminder that you're responsible for `git
  add`/`commit`/`push`ing the manifest yourself.
- `quarantine start` is an idempotent reconcile: it brings up core infra
  (unconditionally), runs `provisioners/postgres.sh`/`provisioners/zitadel.sh`
  for this app if its `needs_db`/`needs_oidc` flags are set, then starts it
  via `--profile <name> up -d`.
- `quarantine status` runs `docker compose ps` across every profile,
  including this one — confirm the new service shows up and is healthy.

For logs, the scaffolded `container_name: quarantine-<name>` convention
means a plain

```
docker logs -f quarantine-<name>
```

works without needing to reconstruct the full `docker compose
--env-file ... -f <the environment's compose file>` invocation `qcompose()`
uses internally. If the app needed `needs_oidc`/`needs_db` provisioning and
something looks wrong, re-run `quarantine start` with `QUARANTINE_DEBUG=1`
first — `provisioners/postgres.sh` in particular withholds its own SQL
output (which can include a plaintext password) unless that's set.

## 5. Immich and Stirling PDF

`catalog.yaml` shipped Immich and Stirling PDF early on as illustrative
examples of what a real third-party app entry looks like, then removed
them — deliberately, not as an oversight — until the platform itself is
running and proven on real infrastructure.

If and when either gets re-added, this is exactly the walkthrough for doing
it: `scripts/new-app.sh <name> third-party`, then sections 3 and 4 above.
Neither is a committed item on any roadmap here — just an example of the
kind of app this process is meant for.
