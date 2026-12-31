# Panel stage 4 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** From the panel: switch SigNoz and the VPN, change declared settings, replace secrets, and manage machine users.

**Architecture:** Everything that changes a file goes the way stage 3 made: the panel starts `change.yml`, the server allows it, a job commits it, the server deploys. That workflow gets two inputs, `data` (JSON) and `change_id`, and two jobs, `prepare` and `stop`. Roles of machine users are changed at once through the agent, as for people.

**Tech Stack:** bash + yq + sops + age (core), GitHub Actions, Next.js + pg + zod + `age-encryption` 0.4.0 (panel).

**Spec:** `docs/superpowers/specs/2026-12-31-panel-stage-4-settings-design.md`

## Global Constraints

- Every change here needs the level `manage`. Prod needs `prod` typed, after the list of what comes along.
- Everything is checked on the server and again in the job that writes, never only in the panel.
- Workflow inputs reach a shell only through `env:`. No secret in a log, an input, the panel's database or the history, except encrypted for the server.
- A panel of this stage works with an older server (it shows what stage 3 showed), and an older panel with a newer server.
- Text values: at most 500 characters, no `$`, quotes, backslash, backtick, `#`, control characters, or spaces at the ends.
- One release of core and panel for each part, on dev. Prod is not touched.
- No private names in public repositories; short comments for newcomers; no Claude co-author line.

## Review Focus

- A setting that breaks Postgres, which the panel itself needs: the server goes back, and the page still tells how it ended.
- `Try again` and `Undo` after a failed setting or secret, and what the next unrelated deploy does with it.
- A secrets file that changed in git between `prepare` and `write`.
- A value that is fine as text and special to compose, dotenv, sops or yq: `${X}`, `a=b`, ` #`, `true`, `007`, a line break in a key file.
- A machine user that exists in Zitadel, but whose password is in no file.

## What a change looks like

| action | app | data | jobs |
|---|---|---|---|
| `on`, `off` | also `signoz`, `vpn` | | allow, write, deploy, stop (off, those two) |
| `set` | any with settings | `{"values": {"KEY": "text", "KEY2": null}}`; null: the default | allow, write, deploy |
| `secret` | one of the apps | `{"key": "KEY", "sealed": "<base64 of an age file>"}` | allow, prepare, write, deploy |
| `secret-undo` | the same app | `{"key": "KEY", "change": "<id>"}` | allow, write, deploy |
| `machine-add` | the app that uses it, or `zitadel` | `{"name", "app", "role"}` | allow, prepare, write, deploy |

- Sealed inside `secret`: `{"app","key","environment","at","value"}`, `at` in seconds.
- Every commit ends with `Change-Id: <change_id>`. The server's report lists the ids it has in `changes` (last 30 days), so the page knows whether a failed change arrived later after all.
- A component's setting: `{key, manifest, title, help, type, default, min, max, options, restarts}`. In the files, `env:` names a line of `settings.env`; `manifest:` (platform only) a key of `manifest.yaml`.

## Part 1: SigNoz and the VPN

### Task 1: core, the switches

**Files:** `lib/change.sh`, `lib/status.sh`, `bin/quarantine` (`cmd_change`, `cmd_component`, `cmd_start`), `.github/workflows/change-component.yml`; tests `test_change.sh`, `test_status_json.sh`, `test_component.sh` (new), `test_reusable_workflows.sh`, `test_wait_app.sh`.

**Produces:** `quarantine component stop signoz|vpn`; `change allow|write … [--data JSON] [--change-id UUID]`; lock `install` (the VPN was never installed here); report field `changes: [id]`; `component_services <env> <name>` for `start` to wait on.

- [ ] Tests: `on|off signoz` sets `observability`, keeps comments, takes no version; `runner` stays locked; `on vpn` is refused while `$VPN_DIR/server.key` is missing, `off` is not; the commit has its `Change-Id`; a bad id or `data` for `on` is refused; status shows `install` and the ids.
- [ ] Tests: `component stop` refuses while the manifest says true, and for anything else; it names only SigNoz's services; it keeps volumes; the VPN goes through `vpn down`, from the runner on the host.
- [ ] Tests: job `stop` runs only for `off` of these two and after a deploy that worked; `data` and `change_id` go through `env`; the jobs are `allow prepare write deploy stop save`.
- [ ] Implement. Commit.

### Task 2: panel, the switches

**Files:** `migrations/004_more_changes.sql` (`action` also the new ones, `data jsonb`, `before jsonb`), `lib/components.ts`, `lib/confirm.ts`, `lib/report.ts`, `lib/view.ts`, `components/ComponentChange.tsx`, `components/why.tsx`, fakes, tests, e2e.

- [ ] Tests: SigNoz on shows free memory, and warns below 2 GB; off warns about logs and alerts; the VPN off needs `vpn` typed; not installed shows `quarantine vpn install`; an older server shows what it showed; step "Stopping it"; a failed stop says it still runs, with `Try again`; a change found in `changes` is not "only in git".
- [ ] Implement. Commit. Release panel 0.5.0, then the core, then the organization's pin with `change.yml`'s two new inputs. Dev.

## Part 2: settings

### Task 3: core, declared settings

**Files:** create `lib/settings.sh`, `tests/test_settings.sh`; `components.yaml`, `lib/change.sh`, `lib/panel.sh`, `lib/envfile.sh` (`settings_unset`), `lib/assemble.sh` (`check`), `catalog.yaml` (field reference).

**Produces:** `settings_of <app>` → JSON list as above, the platform's defaults from `defaults.env`; `setting_fits <setting JSON> <value>` (dies with the reason); read `settings.get {app}` → `{"settings": [… + "value": text|null], "secrets": [{key,title,help,set}], "recipient": "age1…", "problem": ""}`.

- [ ] Tests, each type: number and its limits; size (`512MB`, `1g`, below min); choice; switch; text and every forbidden character; `null`. Not declared, two apps with one name, a name the platform sets, a default that doesn't fit: refused.
- [ ] Tests, write: several at once in one commit; back to the default removes the line; comments stay; `traefik_logs` goes to the manifest; nothing to change; the deploy waits for the component.
- [ ] Declare: Postgres (`POSTGRES_MAX_CONNECTIONS` 50 to 1000, `POSTGRES_APP_CONNECTION_LIMIT` 5 to 200, `POSTGRES_MEM_LIMIT` from 512MB, `POSTGRES_SHARED_BUFFERS` from 128MB, `POSTGRES_APP_STATEMENT_TIMEOUT` choice), Traefik (`TRAEFIK_MEM_LIMIT` from 128MB, `TRAEFIK_LOG_LEVEL`), Zitadel (`ZITADEL_MEM_LIMIT` from 512MB, `ZITADEL_LOGIN_MEM_LIMIT` from 512MB), panel (`PANEL_ORG_TITLE`, `PANEL_ORG_LOGO_URL`), SigNoz (`traefik_logs`).
- [ ] Implement. Commit.

### Task 4: panel, the form

**Files:** create `lib/settings.ts` (the same checks, for words next to the field), `components/Settings.tsx`, `app/api/settings/route.ts`; `lib/messages.ts`, `lib/components.ts`, `History.tsx`.

- [ ] Tests: only changed fields are sent; the default; an error next to its field, no request; `restarts` says who is interrupted; undo sends the old values; history has old and new; prod's list; a value outside its options is still shown.
- [ ] Implement. Craft review. Commit, release, dev.

## Part 3: secrets

### Task 5: core, `prepare` and sealed values

**Files:** create `lib/sealed.sh`, `tests/test_sealed.sh`; `lib/change.sh` (`change_prepare`, `_change_env_file_new`), `lib/appenv.sh` (sets one line with `sops set`), the workflow's job `prepare`.

- [ ] Tests, allow: opens it; refuses another app, key, environment, older than 15 minutes, the same one again, an undeclared key, an app whose compose file doesn't load its file (names the lines). Never prints the value.
- [ ] Tests, write: exactly that line, `sops_mac`, `sops_lastmodified` and `sops_version` may differ; a plain value, another recipient, another line, a file changed in git since: refused. A first secret makes the file, for the same people as `secrets.sops.yaml`.
- [ ] Tests, undo: the file from before comes back, or goes; refused when it changed since.
- [ ] Implement. Commit.

### Task 6: panel, sealing in the browser

**Files:** create `lib/seal.ts`, `components/Secrets.tsx`; `components/Settings.tsx`, `lib/components.ts`.

- [ ] Tests: `age -d` opens what `seal()` makes, line breaks and emoji too; the request, the database and the log never hold the value; the field is empty after saving; "last changed"; the advice to cancel the old key.
- [ ] Implement. Commit, release, dev.

## Part 4: machine users

### Task 7: core

**Files:** create `lib/machines.sh`; `provisioners/zitadel.sh` (modes `machine-people`, `machine-drop`, `machine-role`), `lib/panel.sh`, `lib/change.sh`; tests `test_zitadel_machines.sh`, `test_change.sh`, `test_panel_changes.sh`.

**Produces:** read `machine.list` → `{"machines": [{user_id,name,locked,saved,roles:[{app,role}]}], "users": [app]}` (`users`: apps that load their own file); changes `machine.grant|revoke {user_id,name,app,role}`, `machine.remove {user_id,name}`.

- [ ] Tests: the platform's own and any with rights in Zitadel are locked; `panel:admin` refused; level `people` is not enough; a name that exists is refused, with "remove it first"; `prepare` works on a copy of main and leaves the server's files alone; `write` takes only that machine's lines.
- [ ] Implement. Commit.

### Task 8: panel, the tab Programs

**Files:** create `lib/machines.ts`, `components/Programs.tsx`, `components/AddProgram.tsx`, `app/programs/`; `Bar.tsx`, `History.tsx`, `lib/operations.ts`.

- [ ] Tests: list, add with its steps, roles, remove with typed name, locked ones, the command `quarantine machine show`, an older server.
- [ ] Implement. Craft review. Commit, release, dev.

## Task 9: review, docs, trying it

- [ ] One fresh review of all four parts, one fix pass.
- [ ] Guide, CLI pages, READMEs, changelogs, the organization's operations page, docs site.
- [ ] The spec's "Done when" on dev. Secrets with Kujtime's `ANTHROPIC_API_KEY`, which is optional and not set there. Dev is put back as it was.
