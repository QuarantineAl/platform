# An app in its own Zitadel organization — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a catalog app live in its own Zitadel organization, so its login
page shows that organization's branding and its sign-ups land there. First
user: Wishora on QualitechAl prod (thewishora.com → auth.qualitech.al).

**Architecture:** A new optional catalog field `zitadel_org: <name>`. The
provisioner finds or creates that organization and does everything for the
app (project, application, roles, sign-up Action) inside it. It persists the
org id like the project id, and `quarantine start` hands it to the app as
`ZITADEL_ORG_ID_<APP>`. The app adds the scope `urn:zitadel:iam:org:id:<id>`
to its login request; Zitadel's login then brands with that org's settings
and registers new people into it.

**Tech Stack:** bash + yq + curl (core provisioner), Zitadel v4.16.1 APIs,
NestJS (Wishora backend).

**Spec:** this plan; the user's decision (2026-12-09): "Own Wishora org".

## Global Constraints

- Apps without `zitadel_org` must behave exactly as today (same org, same calls).
- Management v1 calls act on the caller's org unless the header
  `x-zitadel-orgid: <id>` is sent; project/application v2 calls take ids.
- The provisioner PAT is IAM_OWNER, so it may create orgs and act in any org.
- thewishora.com uses the v1 login (`/ui/login`); Actions v1 run there.
- No real Wishora users exist yet (migration session, 2026-12-09), so the move
  may replace the client id and secret.
- Core releases only through `scripts/release.sh`; org repos take them with
  `quarantine core update` pin PRs. No commits on hosts.
- No Co-Authored-By trailer on commits.

## Review Focus

- An app already provisioned in the default org (Wishora today) and then given
  `zitadel_org`: start must move it (new Application in the new org, redirects
  carried over, old Application deleted), not die on "persisted client_id but
  no Application".
- Two starts in a row: the second finds the org by name and creates nothing.
- An org name with a quote or slash must be refused, not spliced into JSON.
- `ZITADEL_ORG_ID_<APP>` is in `.env` for every OIDC app (default-org apps get
  the default org's id), and the `.env` key list test still matches.
- The sign-up Action must be created in the app's org flow, not the default
  org's (the header must reach the flow and action calls).

---

### Task 1: Core — `zitadel_org` in the provisioner

**Files:**
- Modify: `provisioners/zitadel.sh` (catalog read near `PROJECT_NAME`,
  `zitadel_call`, org resolution after `/auth/v1/users/me`, legacy-move lookup,
  persist `zitadel_org_id` next to `zitadel_project_id`)
- Modify: `catalog.yaml` header comment (document `zitadel_org`)
- Test: `tests/test_zitadel_app_org.sh` (new, same fake-`zitadel_call` style
  as `tests/test_zitadel_refresh_grant.sh`)

**Interfaces:**
- Produces: `ensure_app_org_id <org_name>` → prints the org id; finds it with
  `POST /v2/organizations/_search` (nameQuery, EQUALS) and creates it with
  `POST /v2/organizations` `{"name":…}` when missing; dies on an invalid name
  (allowed: `^[A-Za-z0-9 ._-]+$`).
- Produces: global `ZITADEL_ORG_HEADER` (empty = no header); `zitadel_call`
  adds `-H "x-zitadel-orgid: $ZITADEL_ORG_HEADER"` when set.
- Produces: secrets key `.apps["<app>"].zitadel_org_id` (always written for
  ensure mode, default org id when no `zitadel_org`).

- [ ] Step 1: tests — found by name → no create; missing → one create, id
  returned; invalid name → DIE; `zitadel_call` sends the header only when
  `ZITADEL_ORG_HEADER` is set.
- [ ] Step 2: run `tests/run.sh test_zitadel_app_org.sh` → FAIL.
- [ ] Step 3: implement. When the app has `zitadel_org`: `org_id` = that org,
  `ZITADEL_ORG_HEADER=$org_id`, and the legacy-move lookup also checks the
  project of the same name in the caller's own org, so the existing move
  code carries Wishora over.
- [ ] Step 4: tests pass; full `tests/run.sh` passes.
- [ ] Step 5: commit.

### Task 2: Core — `ZITADEL_ORG_ID_<APP>` in `.env`, docs, release

**Files:** `lib/envfile.sh` (`platform_env_keys`), `bin/quarantine` (next to
`ZITADEL_PROJECT_ID_`), `tests/test_envfile.sh` fixture + expected file,
`docs/site/guides/apps/add-oidc.md`, `docs/site/api/zitadel.md`,
`docs/site/guides/secrets.md`, `CHANGELOG.md`.

- [ ] Step 1: update `test_envfile.sh` (fixture `zitadel_org_id: zo`, expected
  `ZITADEL_ORG_ID_DEMO_APP=zo`) → FAIL; implement → PASS; full suite passes.
- [ ] Step 2: PR, CI green, merge; cut the release with `scripts/release.sh`
  (check tags first).

### Task 3: QualitechAl/platform — take the release, move Wishora

- [ ] `quarantine core update` pin PR to the new release.
- [ ] Catalog PR: `zitadel_org: Wishora` on wishora; compose passes
  `ZITADEL_ORG_ID_WISHORA`.
- [ ] Deploy; on the host, start moves Wishora; bring the dirty
  `secrets.sops.yaml` back by PR + `git reset --keep`.

### Task 4: Wishora — send the org scope

**Files:** `backend/src/config.ts` (optional `ZITADEL_ORG_ID_WISHORA` →
`oidc.orgId?: string`), `backend/src/auth/oidc.service.ts` (append
`urn:zitadel:iam:org:id:<orgId>` to `scope` when set), its unit test.

- [ ] Test: authorize URL scope contains the org scope when `orgId` is set and
  is unchanged when not; implement; PR; release to prod.

### Task 5: Branding, cleanup, end-to-end check

- [ ] Console → Wishora org → Branding: light bg `#FAF1E8`, primary
  `#59111F`, warning `#B3261E`, font `#1B2736`; dark bg `#1B2736`, primary
  `#D39E45`, font `#FAF1E8`; logo + icon PNGs from Wishora's brand SVGs.
- [ ] Delete the old `wishora` project and `signupRoles_wishora` Action in
  the Qualitech org.
- [ ] Check: thewishora.com login shows Wishora branding; a test sign-up
  lands in the Wishora org with `wishora:user`; delete the test user.
