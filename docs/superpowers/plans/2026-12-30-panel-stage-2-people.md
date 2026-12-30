# Panel stage 2 (people) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add, invite and remove people and change their roles from the panel, on dev.

**Architecture:** The page asks the panel; the panel keeps the operation in memory until that server's agent fetches it over a request it holds open; the agent hands it to `quarantine panel api`, which checks the rules, calls `provisioners/zitadel.sh` and answers. The panel's database keeps only the history.

**Tech Stack:** Bash 5, yq, curl in Docker, systemd (core). Node 26, Next.js 16, React 19, Postgres, zod, jose, vitest, Playwright (panel). No new packages.

**Spec:** [`../specs/2026-12-30-panel-stage-2-people-design.md`](../specs/2026-12-30-panel-stage-2-people-design.md), and the rules in [`../specs/2026-12-30-panel-design.md`](../specs/2026-12-30-panel-design.md).

## Global Constraints

- Two repositories: `QuarantineAl/platform` (Part A) and `QuarantineAl/panel` (Part B). Both are public: examples use `qualisoft.example`, never a real organization, person or address.
- Access levels: `view` (default), `people`, `manage`. `people` allows the changes of this plan; `manage` allows them too. Reading works at every level.
- The server itself refuses: giving or taking `panel:admin`; removing or re-inviting a Zitadel admin; removing someone who has `panel:admin`.
- No invite code, password or token in a browser, a database, a log or the journal.
- The list of people is never stored. The history keeps the email of the person changed, for 12 months.
- An app's customers can be seen and given roles, not removed.
- One change at a time per server. A finished id is remembered for 24 hours.
- The status keeps arriving every 10 seconds while a change runs.
- An older core or an older panel on the other side must keep working as in stage 1.
- Short comments for a newcomer. No co-author lines in commits. The rules of `QuarantineAl/engineering-standards` apply.
- Nothing here touches prod. That is a later step with the owner's OK.

## Answers to the design's open questions

Checked on 2026-12-30 against Zitadel 4.23.2, the version the platform runs.

1. **Everyone's roles:** one request, `POST /zitadel.authorization.v2.AuthorizationService/ListAuthorizations`, covers all organizations and takes the filter `{"inUserIds":{"ids":[…]}}`. Zitadel admins: `POST /zitadel.internal_permission.v2.InternalPermissionService/ListAdministrators` with `{"inUserIdsFilter":{"ids":[…]}}`. `POST /v2/users` pages with `offset` and `limit`, and takes `orQuery`, `notQuery` and `organizationIdQuery`.
2. **Confirming a role at that moment:** `GET https://auth.<domain>/oidc/v1/userinfo` with the person's access token. Zitadel's source reads roles from its database on each call and answers only for active accounts. Not yet seen with a real login: Task 12 checks it.
3. **Sending the email again:** `POST /v2/users/{id}/invite_code` with `{"sendCode":{}}` works until the person has a password, then Zitadel refuses (`AlreadyInitialised`). The `/resend` address, which `user invite` uses today, also refuses when there was no invite before, or when the last code was shown instead of emailed.
4. **The open request:** 25 seconds. Traefik's limit is 60 and Cloudflare's 100.

Speed: Zitadel answers in under 0.1 s; starting the curl container is what takes time. Three requests in one container took 1.4 s. So reads put their requests in one container where they can.

## The messages

Both repositories follow these exactly.

**Request to the server** (one JSON line):

```json
{"op":"person.grant","id":"<uuid>","expires_at":1798650000,"actor":"alice@qualisoft.example","args":{}}
```

`id`, `expires_at` (Unix seconds) and `actor` are required for changes, and ignored for reads.

| `op` | `args` | `result` |
|---|---|---|
| `people.list` | `group`: `team` or `apps`; `search` (up to 100 characters); `offset`; `limit` (1 to 50) | `{total, people: [Person]}` |
| `people.apps` | | `{apps: [{app, title, open, note, roles: [{key, title}]}]}` |
| `signup.get` | | `{open, switchable}` |
| `person.add` | `email`, `given_name`, `family_name`, `roles: [{app, role}]` (up to 10) | `{user_id, email_sent, roles_failed: [{app, role}]}` |
| `person.invite` | `user_id`, `email` | `{}` |
| `person.grant`, `person.revoke` | `user_id`, `email`, `app`, `role` | `{}` |
| `person.remove` | `user_id`, `email` | `{}` |
| `signup.set` | `open` | `{open, switchable}` |

`Person` = `{user_id, email, email_verified, name, state, team, zitadel_admin, shared_email, roles: [{app, role}]}`. `team` is true in the platform's own Zitadel organization.

**Reply:** `{"ok":true,"result":{…}}` or `{"ok":false,"code":"…","error":"…"}`. Codes besides stage 1's `bad_request`, `unknown_op`, `internal`:

| Code | Meaning | What the page says |
|---|---|---|
| `not_allowed` | the server is at `view` | This server doesn't allow changes from the panel. On the server: `quarantine panel access people` |
| `expired` | arrived after `expires_at` | The server got this too late, so it did nothing. Try again. |
| `busy` | another change is running | Another change is running on this server. Try again in a moment. |
| `unconfirmed` | the same id began and never finished | We can't tell whether this worked. Check the person below. |
| `changed` | id and email don't match, or the person is gone | This account changed in the meantime. Reload and look again. |
| `exists` | adding an email that has an account | This email already has an account here. |
| `shared_email` | two accounts have the email | Two accounts have this email, so the panel can't tell them apart. Sort it out in the Zitadel Console. |
| `zitadel_admin` | rule 3 | Zitadel admins can't be changed here. Use the Zitadel Console. |
| `panel_admin` | rules 2 and 4 | Panel admins are managed on the server, with `quarantine user`. |
| `customer` | removing an app's customer | This account belongs to an app, and is removed there. |
| `has_password` | inviting someone who has a password | They already set a password. They can use "forgot password" on the login page. |
| `email_failed` | Zitadel has no mail server, or refused | No email went out. On the server: `quarantine user invite <email>` |
| `unknown_role` | no such app or role | That role doesn't exist on this server any more. |
| `no_answer` | the panel's own: a read got no reply in time | The server didn't answer. Try again. |
| `not_switchable` | the organization has its own login policy | Sign-up is set in the Zitadel Console for this organization. |

**Between agent and panel**, both with the agent's token:

- `GET /agent/v1/next` waits up to 25 s, then `200` with a request as above, or `204`.
- `POST /agent/v1/result` `{"id":"…","reply":{…}}` → `204`, or `404` when that id is not this server's. Up to 1 MB.

## Review Focus

- **The panel or agent restarts in the middle of a change.** The page must say "can't tell" and the history must not say it failed. Tests in Tasks 3, 6 and 7.
- **The same person open in two tabs, one of them old.** The second change must not hit another account or undo a role given in between. Tests in Tasks 2 and 9.
- **Names with quotes, accents, `<`, or a newline.** They must arrive unchanged in Zitadel or be refused, and never break the JSON or the log line. Tests in Tasks 1, 2 and 3.
- **A mail server that is configured but refuses.** The person exists, no email went out, and nobody sees a code. Tests in Tasks 2 and 9.
- **More people than one page, and a search with no result.** Tests in Tasks 1 and 9.

---

## Part A: the platform (`QuarantineAl/platform`)

### Task 1: Read people, roles and sign-up

**Files:** Modify `provisioners/zitadel.sh`, `catalog.yaml` (header: `access_note`). Create `tests/test_zitadel_people.sh`.

**Interfaces** (modes of `provisioners/zitadel.sh <mode> <org_root> <env> <secrets> …`)
- `people-list <team|apps> <offset> <limit>`, the search text on stdin → the `people.list` result.
- `people-apps` → the `people.apps` result.
- `signup-status --json` → `{"open":bool,"switchable":bool}`. The text output stays as it is.
- `zitadel_calls`: reads lines `METHOD<TAB>PATH<TAB>BODY` and runs them in **one** curl container, printing one JSON answer per line; fails if any request fails. The token goes in on stdin, as in `zitadel_call`.

Decisions:
- An app is matched by the project id in the secrets, `.apps["<app>"].zitadel_project_id`. Roles in a project of no app are left out.
- `people-apps` lists the manifest's apps with `needs_oidc: true`; roles come from `ListProjectRoles`, so roles made with `app add-role` are there. `open` is `zitadel_role_check: false`; `note` is `access_note` or empty.
- `team`: `details.resourceOwner` equals the platform's own organization. Group `apps` is `notQuery` of that.
- Search matches the email **or** the display name, ignoring case. Order: email.
- `shared_email`: Zitadel knows more than one human with the address, also outside this page. Ask with one `orQuery` for the page's addresses.
- `open` in sign-up is what really applies to the platform's organization; `switchable` is `policy.isDefault`.

- [ ] **Step 1: Write failing tests** with a fake `zitadel_call`/`zitadel_calls`, as `tests/test_zitadel_user_email.sh` does:
  - 60 people, limit 25, offset 50 → 10 people and `total` 60.
  - A person with two apps, one of them in its own organization → both roles, with app names.
  - An `IAM_OWNER` and an `ORG_OWNER` → `zitadel_admin: true`; everyone else false.
  - Two accounts with one address, only one on this page → `shared_email: true`.
  - Names `O'Brien "Bo" <b>`, `Zoë` → unchanged in the output, which parses as JSON.
  - The search `a"},{"x` reaches Zitadel as text (assert the request body parses and holds it whole).
  - Nobody found → `{"total":0,"people":[]}`.
  - Zitadel fails on any request → exit code not 0 and nothing on stdout.
  - An organization with its own policy, own `allowRegister: true`, default false → `{"open":true,"switchable":false}`.
- [ ] **Step 2: Run** `bash tests/test_zitadel_people.sh`. Expected: fail, unknown mode.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it and `test_zitadel_user_email.sh`, `test_zitadel_signup_roles.sh`, `test_catalog.sh`. Expected: pass.
- [ ] **Step 5: Commit** `feat: read people and their roles for the panel`.

### Task 2: Change people, with the panel's rules

**Files:** Modify `provisioners/zitadel.sh`. Create `tests/test_zitadel_people_rules.sh`.

**Interfaces**
- `person-add`, `person-invite`, `person-grant`, `person-revoke`, `person-remove`: `args` as JSON on stdin.
- Exit 0 with the `result` on stdout; exit 3 with `{"code":"…"}` when a rule refuses, before anything was changed; any other exit code is a failure, with the reason on stderr.
- `send_invite <user_id>`: returns 0 when Zitadel took the email, 4 when the person has a password, 1 otherwise. Never asks for a code.

Decisions:
- These are modes of their own. The CLI's `user` modes stay as they are for people at a terminal; both use the same helpers, so move the grant code into `set_role <user_id> <project> <add|take> <role>`.
- Each looks the person up by email, refuses `shared_email`, then `changed` if the id differs.
- `panel_admin` means a role `panel:admin` in the project of the app `panel` on this server.
- `person-add` checks everything first (address, names, every role, none of them `panel:admin`), then creates, invites, and gives the roles. A role that fails lands in `roles_failed`; the person stays.
- The issue in `user invite` is fixed on the way: it uses `POST /v2/users/{id}/invite_code` with `sendCode` instead of `/resend`.

- [ ] **Step 1: Write failing tests**, asserting the code **and** that no changing request was sent:
  - remove or invite an `IAM_OWNER` or an `ORG_OWNER` → `zitadel_admin`.
  - remove someone with `panel:admin` → `panel_admin`; grant, revoke, or add with `panel:admin` → `panel_admin`.
  - remove someone outside the platform's organization → `customer`; granting them a role works.
  - the email now belongs to another id, or to nobody → `changed`; two accounts → `shared_email`.
  - add an existing address → `exists`; an unknown app or role → `unknown_role`, and nobody is created.
  - the admin lookup itself fails → a failure, and nothing is removed.

  And these outcomes:
  - give a role to someone who has two others → the request holds all three.
  - take the last role → the grant is deleted.
  - giving a role they have, taking one they don't → exit 0, no request.
  - no mail server, or Zitadel refuses the send → `email_sent: false`; stdout and stderr contain neither `code` nor the fake code `ABC123`, and no request has `returnCode`.
  - the second of two roles fails → `roles_failed` names it, exit 0.
  - `user invite` for someone whose last code was shown → sends `sendCode` to `/invite_code`.
- [ ] **Step 2: Run** `bash tests/test_zitadel_people_rules.sh`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it, `test_zitadel_user_email.sh` and `test_machine.sh`. Expected: pass.
- [ ] **Step 5: Commit** `feat: change people under the panel's rules`.

### Task 3: The operations in `quarantine panel api`

**Files:** Modify `lib/panel.sh`, `bin/quarantine` (usage, `access` help), `lib/status.sh` (`operations`), `infra/panel/systemd/quarantine-panel-api.socket` (`MaxConnections=16`), `quarantine-panel-api@.service` (`RuntimeMaxSec=90`). Tests: extend `tests/test_panel_api.sh`, `tests/test_panel_install.sh`, `tests/test_status_json.sh`; create `tests/test_panel_changes.sh`.

**Interfaces**
- Consumes: the modes of Tasks 1 and 2, `signup-status --json`, `signup-set`.
- Produces: the operations, codes and level above. `quarantine status --json` lists in `operations` every operation this core knows, whatever the level.

Decisions:
- A change is handled in this order: shape and sizes; known operation; the lock (`busy` after 5 s); the level, read under the lock; a known id; `expires_at`; then it runs.
- Known ids are files in `/opt/quarantine/panel/ops/` (`0700`, root). `<id>` is written before the change starts and gets the reply when it ends. Same id with a reply → that reply. Same id without one → `unconfirmed`. Same id with another request (compare a hash) → `bad_request`. Files older than 24 hours go when a new one is written. The file holds the reply and the hash, not the arguments.
- One line to the journal per change, refusals included: operation, person's email, app and role, result, and `asked by <actor>, as the panel says`. Control characters are cut.
- `panel access` prints and accepts `people`. A level file it doesn't know counts as `view`.
- `signup.set` reads `switchable` first and answers `not_switchable` when it is false; otherwise it uses the existing `signup-set`.
- The secrets are opened once per operation, as `_zitadel` does.

- [ ] **Step 1: Write failing tests** with a fake provisioner that records its calls:
  - level `view`: each of the six changing operations → `not_allowed`, provisioner not called; each read works.
  - level `people` and `manage`: a change works. An unknown word in the file → `not_allowed`.
  - the same id twice → one provisioner call, two equal replies.
  - an id with a start and no reply → `unconfirmed`, no call.
  - the same id with other arguments → `bad_request`.
  - `expires_at` one second ago → `expired`; missing or text → `bad_request`.
  - a refusal from the provisioner → its code reaches the reply; exit 1 → `internal`, and the reason is on stderr only.
  - `signup.set` where the organization has its own policy → `not_switchable`, nothing sent.
  - an actor of `a\nroot: fake line` → one journal line.
  - an email, name, role or app over its limit or of the wrong type → `bad_request`.
  - a file 25 hours old is gone after the next change; one of 23 hours stays.
- [ ] **Step 2: Run** `bash tests/test_panel_changes.sh; bash tests/test_panel_api.sh`. Expected: the new ones fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** all `test_panel_*` and `test_status_json.sh`. Expected: pass.
- [ ] **Step 5: Commit** `feat: let the panel manage people, when the server allows it`.

### Task 4: Login token, docs and release of the core

**Files:** Modify `apps/third-party/panel/compose.yaml`, `tests/test_panel_compose.sh`, `docs/site/guides/panel.md`, `docs/site/cli/panel.md`, `docs/site/cli/user.md` (invite), `docs/site/guides/organizations/what-goes-where.md` (`access_note`), `CHANGELOG.md`.

- `oauth2-proxy-panel` gets `OAUTH2_PROXY_PASS_ACCESS_TOKEN: "true"`, which sends `X-Forwarded-Access-Token` to the panel. An older panel ignores it.
- The two image defaults stay until Task 11 published the new panel.
- The guide says in plain words what `people` allows, and that whoever takes over the panel could give accounts almost any role on that server.
- "Do this by hand" in the changelog: run `quarantine panel install` again on each server (its systemd units changed), and `quarantine panel access people` where changes are wanted.

- [ ] **Step 1: Test** that the compose file sets it, then change it. Expected: fail, then pass.
- [ ] **Step 2: Write the docs.** Run `bash tests/test_docs.sh`. Expected: pass.
- [ ] **Step 3: Run everything:** `bash tests/run.sh` and shellcheck, as CI does. Expected: pass.
- [ ] **Step 4: Open the pull request.** After it is merged, release with `scripts/release.sh`. Check the existing tags first: other work releases too.

---

## Part B: the panel (`QuarantineAl/panel`)

Can start once "The messages" above are agreed; it is tested against a fake server.

### Task 5: Confirm the admin before a change

**Files:** Modify `lib/identity.ts`, `tests/identity.test.ts`, `scripts/fake-login.mjs` (a userinfo address).

**Interfaces**
- `confirmAdmin(authorization: string | null, accessToken: string | null): Promise<Admin | Refusal>`: `verifyAdmin`, then `GET ${OIDC_ISSUER}/oidc/v1/userinfo` with the access token: 5 s, no redirects, nothing cached.

- [ ] **Step 1: Write failing tests:** role still there → the admin; role gone → `no-role`; 401 → `no-login`; another person's `sub` → `no-login`; a timeout, a 500, a redirect or text that is not JSON → `unavailable`; no access token → `no-login`; the token never appears in a logged line.
- [ ] **Step 2: Run** `npx vitest run tests/identity.test.ts`. Expected: fail.
- [ ] **Step 3: Implement.** Reuse `hasRole`.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat: ask Zitadel for the role before a change`.

### Task 6: Operations and history

**Files:** Create `migrations/002_history.sql`, `lib/operations.ts`, `lib/history.ts`, `lib/messages.ts` (zod types of "The messages"), `app/agent/v1/next/route.ts`, `app/agent/v1/result/route.ts`, `tests/operations.test.ts`, `tests/history.test.ts`. Modify `lib/report.ts` (`operations: string[]`, default `['status']`; `access` gains `people`), `lib/start.ts`, `tests/agentRoutes.test.ts`.

**Interfaces**
- `ask(serverId: string, op: ReadOp, args): Promise<Reply>`: at most 20 s, then `{ok:false, code:'no_answer'}`.
- `startChange(db, server, op: ChangeOp, args, admin: Admin): Promise<string>`: writes the history row, queues, returns the id.
- `changeState(db, id): Promise<{ state: 'waiting' | 'done' | 'refused' | 'unconfirmed'; code?: string; result?: object } | null>`
- `takeNext(serverId, signal): Promise<Request | null>`, `finish(db, serverId, id, reply): Promise<boolean>`
- `listHistory(db, { serverId?, before?, limit }): Promise<Entry[]>`

Decisions:
- The queue lives in memory, on `globalThis`, because Next loads routes and start code separately. One panel runs, so this is enough, and the list of people never reaches the database.
- An operation given to an agent that asks for the next one without having answered is given again. The server's memory of ids makes that safe.
- `expires_at` is 60 s after the change was asked. No reply 100 s after that → `unconfirmed`. A late reply still corrects it.
- `audit_log` gains `operation_id uuid unique`, `actor_email`, `target`, `result`, `finished_at`. `detail` holds the app and role, never names. At start, open rows become `unconfirmed`. Rows older than 12 months are deleted at start and once a day.
- A reply that doesn't fit its schema counts as `unconfirmed` for a change and `no_answer` for a read.

- [ ] **Step 1: Write failing tests:**
  - an agent waiting gets an operation at once; without one it gets 204 after 25 s (fake timers).
  - an agent never gets another server's operation, and can't answer one (404).
  - taken, connection lost, asked again → the same id again.
  - two changes for one server → the second is given only after the first is answered; one for another server doesn't wait.
  - a restart with an open row → `unconfirmed`; the late reply → `done`.
  - a `people.list` result with the name `Findme` → no row in any table contains it.
  - an admin email changes later → old entries keep the old one.
  - a row of 366 days is deleted, one of 364 stays.
  - a wrong token → 401 on both routes; a body over 1 MB → 413.
- [ ] **Step 2: Run** `npx vitest run`. Expected: the new ones fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat: send operations to servers and keep a history`.

### Task 7: The agent fetches operations

**Files:** Create `agent/work.ts`. Modify `agent/main.ts`, `agent/socket.ts`, `tests/agent.test.ts`, `scripts/fake-host.mjs`, `scripts/fake-panel.mjs`, `scripts/smoke.sh`.

**Interfaces**
- `requestHost(request: object, { socketPath, timeoutMs }): Promise<object>` returns the whole reply. The status code moves to `tick.ts`.
- `createWork({ readPanels, requestHost, fetch, log }): (signal) => Promise<never>`: one loop per joined panel, beside the status loop.

Decisions:
- `GET next` times out after 35 s; the host gets 95 s.
- After a network error or a 5xx: wait 5 s. After 401 or 404 (an older panel): 60 s, logged once.
- A result that can't be delivered is tried 5 times, 2 s apart, then dropped; the panel then asks again with the same id.
- When the host doesn't answer, the reply is `{ok:false, code:'unconfirmed'}` for a change and `internal` for a read.
- The agent passes messages on. It logs the operation's name and id, never `args` or the reply.

- [ ] **Step 1: Write failing tests:** a change of 30 s → status still sent every 10 s; the panel answers 404 → no second request for 60 s and status goes on; the result fails twice then arrives → sent once more, the host called once; a panel left in `panels.json` → its loop ends within 10 s; no name or email in any log line.
- [ ] **Step 2: Run** `npx vitest run tests/agent.test.ts`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** it, then `docker build -t panel:dev . && scripts/smoke.sh panel:dev`, with a new check that an operation goes round and the agent stays under 96 MB. Expected: pass.
- [ ] **Step 5: Commit** `feat: the agent carries operations`.

### Task 8: The panel's own rules, and its addresses

**Files:** Create `lib/people.ts`, `app/api/people/route.ts`, `app/api/changes/[id]/route.ts`, `app/people/actions.ts`, `tests/people.test.ts`.

**Interfaces**
- `GET /api/people?server=&group=&search=&offset=` → `{ people, total, apps, signup, access }`, `no-store`; `GET /api/changes/<id>` → `changeState`.
- Server action `change(serverId, op, args, typed?: string): Promise<{ id: string } | { refused: Code | 'no-login' | 'no-role' | 'unavailable' | 'typed' }>`

Decisions:
- `change` calls `confirmAdmin` first, then checks `args`, then what was typed: the person's email for `person.remove`; `prod` for `signup.set` with `open: true` on an environment named `prod`. Ignoring case and spaces around it.
- An operation missing from the server's `operations` is refused before it is sent. An unreachable server too.
- A read needs `verifyAdmin` only.
- Next checks the origin of server actions; the test makes sure that stays on.

- [ ] **Step 1: Write failing tests:** no role any more → nothing queued, and the refusal is in the history; Zitadel unreachable → `unavailable`, nothing queued; the wrong email typed → `typed`; opening sign-up on `dev` needs no typing, on `prod` it does, closing never; a server that doesn't know `person.add` → nothing queued; an address `x@y` or a name with a newline → refused; both routes without a login → 401, without the role → 403.
- [ ] **Step 2: Run.** Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat: people, behind the panel's rules`.

### Task 9: The pages

**Files:** Create `app/people/page.tsx`, `app/history/page.tsx`, `components/People.tsx`, `components/Person.tsx`, `components/AddPerson.tsx`, `components/Confirm.tsx`, `components/History.tsx`, `components/useChange.ts`. Modify `components/Bar.tsx` (Map, People, History), `components/Panel.tsx`, `components/labels.ts` (the texts of the code table), `app/globals.css`, `tests/pages.test.tsx`.

Decisions:
- The chosen server is in the address, `?server=<environment>`, so it stays when moving between pages. The page's title names it: "People on prod".
- A person opens in the side panel, like a component on the map. Each role is a checkbox that is busy until the server answered, then shows what the server says after reading the person again. It never shows the new state early.
- `useChange` asks for the state every second. While one change runs, the other controls of that server wait.
- After adding: "Added, and the email is on its way to …", or "Added, but no email went out" with the command.
- Removing says: this can't be undone; it applies to this server only; what they made in apps stays; and the notes of apps with their own access list.
- `email not confirmed yet` shows with "Send the email again".
- Motion as in the rest of the panel: a new row rises, a removed one folds, a check settles. None with "reduce motion".

- [ ] **Step 1: Write failing tests:**
  - at `view`: no buttons, and the command to allow changes.
  - Zitadel admin and shared email: no actions, with the reason. `panel:admin`: its box is locked, with the reason. A customer: roles, no remove.
  - an app that is open to everyone, and one with a note, both say so.
  - sign-up in its three forms: on, off, set elsewhere.
  - each code of the table → its text; an unknown code → "Something went wrong on the server. Its log says why."
  - `unconfirmed` → the person is read again.
  - 120 people → 50 and "Show more"; no match → "Nobody matches".
  - not reachable → no list; an older core → "needs platform <version> or newer".
  - the name `<img src=x onerror=alert(1)>` shows as text.
- [ ] **Step 2: Run** `npx vitest run tests/pages.test.tsx`. Expected: fail.
- [ ] **Step 3: Build the pages** from the design's sketch and the existing look (toolkit tokens, light and dark).
- [ ] **Step 4: Run** `npm test && npm run typecheck && npm run build`. Expected: pass.
- [ ] **Step 5: Commit** `feat: people and history`.

### Task 10: In a real browser

**Files:** Create `e2e/people.spec.ts`. Modify `scripts/fake-host.mjs` (people that really change, the rules, a delay), `scripts/demo.mjs`, `README.md`.

- [ ] **Step 1: Write the browser tests** with the real agent and the fake server: add someone with a role, see them, take the role, remove them by typing the email, find all of it in the history; the same change with the agent stopped halfway → "can't tell", then right after it comes back; the admin's role taken away while the page is open → the next change is refused; everything by keyboard; axe finds nothing serious in light, dark and on a phone; no request or page holds the fake invite code.
- [ ] **Step 2: Run** `npm run e2e`. Fix what fails. Expected: pass, the 17 of stage 1 included.
- [ ] **Step 3: Review the look** with `ui-skills:craft-review`, and fix what it finds. Send the owner pictures of People, one person, adding and removing.
- [ ] **Step 4: Commit** `test: people in a browser`.

### Task 11: Release the panel

- [ ] **Step 1:** `CHANGELOG.md` `## 0.3.0`, version `0.3.0`, README (it no longer "only looks"). Pull request, CI, merge, tag `v0.3.0`, check that the image is public.
- [ ] **Step 2:** In the core, raise both image defaults to `0.3.0` with the docs that name them. This goes into the release of Task 4 when the timing allows, otherwise the next one.

---

## Part C: on dev

### Task 12: Try it for real

- [ ] **Step 1:** Take the core release on dev and set `panel` and `panel-agent` to `0.3.0`, through pull requests in the organization's repository. Prod's manifest and version stay as they are.
- [ ] **Step 2:** On dev, as root: `quarantine panel install`. Leave the level at `view`.
- [ ] **Step 3: Check without a login**, on dev, with requests written straight to the socket:
  - at `view`, each changing operation → `not_allowed`.
  - the reads match `quarantine user list --json` in number, and take under 5 seconds.
  - then `quarantine panel access people`, and with a throwaway account that the CLI gave `panel:admin`: removing it → `panel_admin`, taking the role → `panel_admin`. Delete it with the CLI afterwards.
  - re-inviting the Zitadel admin → `zitadel_admin`. Never test **removing** a real admin: if the rule had a mistake, the account would be gone. The tests of Task 2 cover it.
- [ ] **Step 4: The owner tries it** at the panel's address, with an address of their own: add, get the email, sign in, get a role, open the app, lose the role, get removed. Only the owner can sign in, so this can't be checked for them.
- [ ] **Step 5: The role check with a real login:** the owner's `panel:admin` on dev is taken away and given back with the CLI while the page is open; the change in between must be refused.
- [ ] **Step 6: Look at the logs:** the journal has one line per change; no code, password or token in it, in the containers' logs, or in the panel's tables. Memory stays under the limits (256 and 96 MB). The status kept coming every 10 seconds.
- [ ] **Step 7:** Mark the design as built, note what differed, and tell the owner. Prod is their next decision.

## Order

Tasks 1 → 2 → 3 → 4 and 5 → 6 → 7 → 8 → 9 → 10 → 11 can run side by side; 12 needs both.
