# Panel stage 3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Turn catalog apps on and off and change their version from the panel, through git, without the panel being able to write there.

**Architecture:** The panel's GitHub App (`actions: write`) starts `change.yml` in the organization's repository. That calls `change-component.yml` in the core: the server allows it, a GitHub machine commits one manifest entry, the server deploys, a GitHub machine commits new secrets. Everything those jobs do is in `lib/change.sh` (`quarantine change …`) so it can be tested without GitHub.

**Tech Stack:** bash + yq + sops (core), GitHub Actions, Next.js + pg + zod + jose (panel).

**Spec:** `docs/superpowers/specs/2026-12-30-panel-stage-3-components-design.md`

## Global Constraints

- Levels: `view` < `people` < `manage`; changing a component needs `manage`.
- App name `^[a-z][a-z0-9-]*$`; version `^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$`; a request lives 15 minutes.
- Locked: always-on components, `runner`, `panel`, `panel-agent`, the organization's own apps, `garage` while an app in the manifest has `needs_bucket`.
- Workflow inputs reach a shell only through `env:`. The write token exists only in `ubuntu-latest` jobs.
- New workflows must keep working with a server whose core has no `quarantine change` yet (the deploy that brings it).
- No private names in public repositories; short comments for newcomers; no Claude co-author line. Prod is not touched.

## Review Focus

- A deploy that fails after generating secrets, when git already had newer secrets: the running apps' secrets must survive.
- The secrets file changed in git by a person while a deploy generated others: nobody's change is lost.
- Two changes, or a change and a merge, at the same moment.
- The panel or the browser goes away in the middle of a change.
- GitHub answers 404, 403 or nothing; the App was uninstalled or its key revoked.

## Task 1: secrets survive a deploy, and saved ones don't block it

**Files:** `bin/quarantine` (`cmd_deploy`, `_deploy_restore_org`), test `tests/test_deploy.sh`.

- [ ] Tests: the local secrets file equals a version in `HEAD..ref` → deploy goes on, file clean; it equals none and the range changes it → stops, nothing changed; the range does not touch it → deploy goes on and keeps it; check fails after it was settled → HEAD is the old one and the file still has the server's content; start adds a secret and fails → same, with the added one.
- [ ] Implement `_deploy_settle_secrets <ref>` and keep the copy in `_deploy_restore_org`. Commit.

## Task 2: who may start a deploy

**Files:** `bin/quarantine` (`cmd_deploy`), test `tests/test_deploy.sh`.

- [ ] Tests, with `GITHUB_ACTIONS=true` and `GITHUB_TRIGGERING_ACTOR='x[bot]'`: on a server with a panel folder, `view` and `people` refuse and `manage` deploys; a ref not on origin/main is refused at `manage`; a person is not affected; no panel folder: not affected. A ref older than HEAD in Actions says so and succeeds; by hand it still fails.
- [ ] Implement `_deploy_may_start`. Commit.

## Task 3: `quarantine change`

**Files:** create `lib/change.sh`, `tests/test_change.sh`; `bin/quarantine` (dispatch, usage), `docs/site/cli/`.

**Produces:**
- `quarantine change allow <on|off|version> <app> [--version v] --asked-at <epoch>` on the server
- `quarantine change write --org <dir> --env <env> <on|off|version> <app> [--version v]` edits the manifest; `version` without `--version` goes back to the default; prints the commit subject on stdout
- `quarantine change unsaved <out-dir>` on the server: copies `secrets.sops.yaml` there when it differs from HEAD; prints `true` or `false`
- `quarantine change save --org <dir> --env <env> <file>` checks the file and puts it in place
- `change_lock <app>` → `` | `always` | `platform` | `own` | `bucket`, also for the status

- [ ] Tests for each rule in the spec's "Rules" 1 to 6. Implement. Commit.

## Task 4: workflows

**Files:** create `.github/workflows/change-component.yml`, `.github/workflows/save-secrets.yml`; `deploy-platform.yml` (input `saves-secrets`, output `unsaved`, artifact), `deploy.yml.example`; tests `tests/test_reusable_workflows.sh`.

- [ ] Tests: write permission only in `ubuntu-latest` jobs; no `${{ inputs` inside `run:`; actions pinned. Implement. Commit.

## Task 5: what the page needs from the server

**Files:** `lib/status.sh`, `lib/panel.sh`, `catalog.yaml` (`start_note`), `lib/catalog.sh`/checks; tests `test_status_json.sh`, `test_panel_*.sh`.

**Produces:** per component `default_version`, `lock`, `start_note`; read `deploy.pending` → `{"base": sha, "head": sha, "commits": [{"sha","title"}], "more": bool}` (first parents, newest 50); operations list `component.change` when the core knows `quarantine change`.

- [ ] Tests, implement, commit.

## Task 6: panel, GitHub connection

**Files:** create `lib/github.ts`, `lib/vault.ts`, `app/github/route` files, `migrations/003_*.sql`, `components/GitHub.tsx`, `scripts/fake-github.mjs`; `app/servers/page.tsx`; core `catalog.yaml` + panel compose: `PANEL_ENCRYPTION_KEY`.

- [ ] Tests: manifest asks for `actions: write` and `metadata: read` only; state works once, for its admin, for an hour; key encrypted at rest; one repository or refuse; uninstalled app says "reconnect". Implement. Commit.

## Task 7: panel, changes

**Files:** create `lib/components.ts`, `app/api/components/…`; `lib/history.ts`, `lib/start.ts`; tests.

**Produces:** `requestComponent(...)`, `componentChange(id)` → `{state, steps[], reason, canRetry, undo}`; one change per server; a restart continues it.

- [ ] Tests, implement, commit.

## Task 8: panel, the page

**Files:** `components/Details.tsx`, new `components/Component*.tsx`, `History.tsx`, `why.tsx`, `globals.css`; vitest + Playwright.

- [ ] Off, turning on, running, failed, undo, locked, prod list, not connected, not allowed. Craft review. Commit.

## Task 9: docs, one fresh review of both branches, releases, dev

- [ ] Guide and README, review, fix pass, panel 0.4.0, core 1.31.0, platform-quarantine PR with `change.yml`, deploy dev, checks from "Done when" that need no owner. Prod stays.
