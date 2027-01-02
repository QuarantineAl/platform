---
title: quarantine app
description: Add, remove, stop, start and restart apps, manage OIDC redirect URIs and project roles.
sidebar:
  order: 2
---

`quarantine app` has three parts:

- `add`, `remove`, `stop` and `start` edit this environment's `manifest.yaml`
  (desired state).
- `restart` restarts an app's containers and changes no file.
- `add-redirect`, `remove-redirect`, `list-redirects`, `add-role`,
  `list-roles` act on the app's Zitadel application and the app's own
  Zitadel project (named after the app unless its catalog entry sets
  `zitadel_project`). These only accept apps whose catalog entry has
  `needs_oidc: true`.

Run on the VM. Every command acts on the VM's own environment.

| Command | Mutates | Takes env lock |
|---|---|---|
| `app add <name> [--version V]` | `manifest.yaml` | yes |
| `app remove <name>` | `manifest.yaml` | yes |
| `app stop <name>`, `app start <name>` | `manifest.yaml` | yes |
| `app restart <name>` | nothing: restarts the containers | no, but refuses while something else has it |
| `app deploy <name> --ref <sha>` | `manifest.yaml`, then starts the app at that build ([app deploy](app-deploy.md)) | only for the manifest edit |
| `app add-redirect <name> <uri>` | Zitadel application | no (own per-application lock) |
| `app remove-redirect <name> <uri>` | Zitadel application | no |
| `app list-redirects <name> [--json]` | nothing | no |
| `app add-role <name> <role> [--display-name D] [--group G]` | Zitadel project | no |
| `app list-roles <name> [--json]` | nothing | no |

## app add

```text
quarantine app add <name> [--version V]
```

Adds a catalog app to `environments/<env>/manifest.yaml`, or updates its
`version` if it is already there. It does **not** start anything: run
`quarantine start` afterwards, and commit the manifest. In an environment
that still has its own `environments/<env>/compose.yaml`, a new app must
already be listed under `include:` there (`- path: ../../<compose_path>`);
otherwise it stops with an error. An environment without one needs nothing
more: the compose file `start` generates includes every app in the
manifest.

| Argument | Meaning |
|---|---|
| `<name>` | Catalog name (`^[a-z][a-z0-9-]*$`); must exist in `catalog.yaml` or `catalog.org.yaml` |
| `--version V` | Image tag exported as `<APP>_VERSION` (`[A-Za-z0-9._-]+`), e.g. `dev`, `prod`, a commit SHA. Omit to use the compose fragment's default. |

```bash title="Pin billing on prod to an exact build (rollback), on the prod server"
quarantine app add billing --version <commit-sha>
quarantine start
```

Replace `<commit-sha>` with the full commit SHA of the build you want (the
image tag your app's build pushed).

```text
[quarantine] 'billing' already in manifest — updated version to <commit-sha>
```

For a new entry the output is:

```text
[quarantine] added 'n8n' to environments/dev/manifest.yaml — run 'quarantine start' to apply
[quarantine] remember to git add/commit/push environments/dev/manifest.yaml
```

| Error | Fix |
|---|---|
| `'foo' is not in catalog.yaml or catalog.org.yaml — see docs/adding-an-app.md` | Add the app to the catalog first: [Add an app](../guides/apps/add-an-app.md) |
| `environments/dev/compose.yaml does not include apps/first-party/billing/compose.yaml — add '- path: ../../apps/first-party/billing/compose.yaml' under include: first, then run this again` | Add that line to the environment's `compose.yaml`, commit it, and run the command again |
| `invalid --version '...'` | Only letters, digits, `.`, `_`, `-` |

:::caution
CI deploys run `app add <app> --version <env>` on every deploy, so a pinned
SHA in the manifest is overwritten by the next deploy of that app. Commit a
manual pin, or the next platform deploy's `git merge` can conflict with it.
:::

## app remove

```text
quarantine app remove <name>
```

Deletes the app from the manifest. The next `quarantine start` **stops** its
containers (volumes and its Zitadel application are kept).

```bash title="On the VM"
quarantine app remove searxng
quarantine start
```

```text
[quarantine] removed 'searxng' from environments/dev/manifest.yaml — run 'quarantine start' to stop it
[quarantine] remember to git add/commit/push environments/dev/manifest.yaml
```

If the app is not in the manifest: `'searxng' is not in the manifest — nothing to do`.

## app stop / app start

```text
quarantine app stop <name>
quarantine app start <name>
```

Turns an app off, and on again, without taking it out of the manifest. Use it
for your own apps: the next deploy of an app that you *removed* adds it again.
From platform 1.42.0.

```bash title="On the VM"
quarantine app stop billing
quarantine start
```

`stop` writes one line into the app's entry, and `start` takes it away:

```yaml title="environments/dev/manifest.yaml"
apps:
  - name: billing
    version: dev
    stopped: true
```

Like `add`, both only edit the file: commit it, then run `quarantine start` or
deploy. While an app is stopped:

- its data, secrets, roles and login stay;
- its deploys still build the new version, but don't start it, and say so;
- `app start` then runs the newest build.

## app restart

```text
quarantine app restart <name>
```

Restarts the app's containers at once, with the version and settings they
have. Nothing in git changes. From platform 1.42.0.

| Error | Fix |
|---|---|
| `'postgres' is not an app here, or it is part of the platform` | Postgres, Zitadel, Traefik, the runner, the panel, SigNoz and the VPN can't be restarted this way |
| `'billing' is off` | Turn it on first: `quarantine app start` |
| `a deploy or another quarantine command is running; try again when it is done` | Wait for it |
| `'billing' has no containers here; run 'quarantine start'` | Run that |

A restart reads no new settings. After a change in `settings.env` or in a
secret, run `quarantine start`.

## app add-redirect / app remove-redirect

```text
quarantine app add-redirect <name> <redirect_uri>
quarantine app remove-redirect <name> <redirect_uri>
```

Adds or removes one redirect URI (and its derived post-logout URI, the same
URL without `/oauth2/callback`) on the app's **existing** Zitadel application.
Used by CI for PR sandboxes; you rarely need it by hand. It never creates an application: `quarantine start` must have
provisioned the app first.

Zitadel can only replace an application's whole redirect list, so this is a
read-modify-write serialized with a per-application `flock`
(`.quarantine-locks/zitadel-app-<id>.lock`, 30 s wait). Adding a URI that is
already present, or removing one that is gone, is a no-op.

```bash title="Register a callback by hand (dev server)"
quarantine app add-redirect billing https://pr-153-billing.dev.qualisoft.example/oauth2/callback
```

```text
[quarantine] add-redirect: waiting for lock on Zitadel application 'billing' (<app-id>)
[quarantine] add-redirect: 'https://pr-153-billing.dev.qualisoft.example/oauth2/callback' on 'billing' (<app-id>) already matches the desired state -- nothing to do
```

| Error | Fix |
|---|---|
| `'searxng' is not a needs_oidc:true catalog app — see docs/adding-oidc-to-your-app.md` | Only OIDC apps have an application |
| `no Zitadel application named 'billing' found in project 'billing'` | Add the app to the manifest and run `quarantine start` |
| `timed out waiting for the lock on Zitadel application` | Another add/remove is stuck; check running `quarantine` processes |

## app list-redirects

```text
quarantine app list-redirects <name> [--json]
```

Read-only. Lists every redirect URI on the app's application.

```bash title="dev server"
quarantine app list-redirects billing
```

```text title="Example output on dev, with three PR sandboxes open"
[quarantine] using existing Zitadel project 'billing' (<project-id>)
[quarantine] redirect URIs on 'billing' (<app-id>):
https://billing.dev.qualisoft.example/oauth2/callback
https://pr-153-billing.dev.qualisoft.example/oauth2/callback
https://pr-154-billing.dev.qualisoft.example/oauth2/callback
https://pr-155-billing.dev.qualisoft.example/oauth2/callback
```

```bash title="JSON, dev server"
quarantine app list-redirects billing --json
```

```json
{
  "app": "billing",
  "applicationId": "<app-id>",
  "redirectUris": [
    "https://billing.dev.qualisoft.example/oauth2/callback"
  ],
  "postLogoutRedirectUris": [
    "https://billing.dev.qualisoft.example"
  ]
}
```

## app add-role

```text
quarantine app add-role <name> <role> [--display-name D] [--group G]
```

Creates a role on the app's own Zitadel project. Prefer adding it to the
app's `zitadel_roles` in its catalog entry, which `quarantine start` creates.
Keys keep the app prefix (`billing:admin`) because apps match on the key.
Role keys may
contain letters, digits, `.`, `_`, `:` and `-`. The display name defaults to
the key.

```bash title="Create a billing admin role (once per environment)"
quarantine app add-role billing billing:admin --display-name "Billing admin"
```

```text
[quarantine] added role 'billing:admin' to project 'billing' (<project-id>)
```

If it exists: `role 'billing:admin' already exists on project 'billing' (...) — nothing to do`.

## app list-roles

```text
quarantine app list-roles <name> [--json]
```

Read-only. Lists every role on the app's project.

```text title="Example output"
[quarantine] using existing Zitadel project 'billing' (<project-id>)
[quarantine] roles on project 'billing' (<project-id>):
billing:access
billing:admin
```

```json title="quarantine app list-roles billing --json"
{
  "app": "billing",
  "projectId": "<project-id>",
  "roles": [
    { "key": "billing:access", "displayName": "billing:access", "group": "" },
    { "key": "billing:admin", "displayName": "Billing admin", "group": "" }
  ]
}
```

To give a role to someone, see [Grant a role](../guides/users/grant-a-role.md).
