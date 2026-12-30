# Panel stage 1 (live map) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One page per organization that shows every platform component on every joined server with its real state. It changes nothing.

**Architecture:** `quarantine status --json` gathers the facts on the host. A systemd socket serves them through `quarantine panel api`. The `panel-agent` container posts them to the `panel` container every 10 seconds. The panel stores the last report in Postgres, works out states, and serves the page.

**Tech Stack:** Core: bash, yq, systemd, Docker Compose, the `tests/` harness. Panel: Node 26, Next.js 16 (standalone), React 19, `@quarantineal/ui` + `design-tokens`, `pg`, `zod`, `jose`, vitest, `@electric-sql/pglite` for database tests, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-30-panel-design.md` (read it first).

## Global Constraints

- Nothing in this stage changes a server's components, users, git or secrets.
- Names: catalog apps `panel` and `panel-agent`, role `panel:admin`, host `panel.<domain>`, containers `quarantine-panel`, `quarantine-panel-agent`, `quarantine-oauth2-proxy-panel`.
- State dir `${QUARANTINE_PANEL_DIR:-/opt/quarantine/panel}` (`PANEL_DIR` in `lib/common.sh`): 0750, `root:quarantine-panel`; files 0640. Not in git, not in backups.
- Group `quarantine-panel`, fixed GID `64710`. Socket `/run/quarantine-panel/api.sock`, 0660, that group.
- Access level is `view` unless the server's `access` file says `manage`. Set only by the CLI on that server.
- Join codes last 15 minutes and work once. Codes and tokens are stored only as SHA-256 hashes.
- Agent posts every 10 s; the page refreshes every 5 s; "not reachable" after 30 s of silence.
- No environment variables or secrets in any report. Text from an agent is rendered as text, never as HTML.
- Pinned layout only. An environment named `prod` accepts only the panel on its own server.
- Core tests run with Homebrew bash on macOS (`PATH=/opt/homebrew/bin:$PATH`); `bash tests/run.sh` stays green, apart from `test_app_deploy.sh`, which already fails on macOS (CI decides). Every new script goes in the shellcheck list in `.github/workflows/lint-and-validate.yml`.
- Panel code follows `QuarantineAl/engineering-standards` (`.ai/`), light and dark, WCAG AA contrast, keyboard usable, "reduce motion" respected.
- Ask the owner before: creating the GitHub repository, pushing, merging, releasing, touching a server.

## Decisions this plan adds to the design

- **No held-open request, operation ids or duplicate protection yet.** The only operation, `status`, is started by the agent itself. They come with stage 2, which first needs them.
- **The panel's own agent uses the shared `edge` network** (`http://quarantine-panel:8080`), not a private one: `panel-agent` is the same catalog entry on servers that have no panel. This is safe because the panel checks a token on every request, as `notify-admin` does.
- **`category`** decides a node's column: `entry`, `apps`, `tools` or `shared`. Default: `apps` for the organization's apps, `tools` for shared ones.
- **PR previews and other compose projects** are not on the map; only the environment's own project is.

## Review Focus

1. **Server clock wrong by minutes:** "not reachable" and "since" use only the panel's clock. Test in Task 7.
2. **A newer or older core sends a report the panel cannot read:** that server says its status cannot be read; the others keep working. Test in Task 7.
3. **Docker or the socket is down while the agent runs:** the server is never shown as healthy from an old report. Tests in Tasks 5 and 7.
4. **An app with a hostile or very long name or summary** neither breaks the layout nor runs code. Test in Task 8.
5. **Login ends while the page is open:** the page says so and offers sign-in, instead of freezing on old data. Test in Task 8.

## Files

Core (`QuarantineAl/platform`): `components.yaml` (built-in components), `lib/status.sh` (gathers the report), `lib/panel.sh` (install, join, leave, access, api), `infra/panel/systemd/*`, `apps/third-party/panel/compose.yaml`, `apps/third-party/panel-agent/compose.yaml`, tests, docs.

Panel (`QuarantineAl/panel`, new):

```text
agent/main.ts          the loop (ROLE=agent), plain TypeScript run by node
agent/socket.ts        one request to the host socket
lib/report.ts          zod schema of a report
lib/state.ts           report → node states (pure)
lib/servers.ts         join, report, list, revoke (database)
lib/identity.ts        login token → admin or not
lib/db.ts, migrations/ pool and numbered SQL files
app/                   map, /servers, /api/state, /agent/v1/*, /healthz
components/            Map, Node, Lines, SidePanel, TableView, ServerSwitch
start.mjs              picks panel or agent from ROLE
```

---

## Part A: the look

### Task 1: Clickable mock-up (ends with the owner's approval)

**Files:** Create `docs/superpowers/specs/2026-12-30-panel-mockup.html` in the core worktree. One file, no build, no network requests.

Throwaway: the real page is written fresh from what is approved here. Load `ui-skills:craft-taste` and `ui-skills:craft-motion` before starting.

- [x] **Step 1: Build the page** with the colors, type and radius values of `toolkit/packages/design-tokens/src/tokens.ts`, light and dark, and invented data for "QualiSoft": prod with 14 components on and Uptime Kuma unhealthy, dev with 18 on, including one "starting" and one "not started".
- [x] **Step 2: Make these work:** prod/dev switch; pointing at or selecting a node draws its lines; side panel opens from the node and closes with Escape; map/table switch; a small "demo" control that sets a node to each of the six states and a server to "not reachable".
- [x] **Step 3: Motion:** state change, side panel, server switch. Only `transform` and `opacity`, under 300 ms, none with `prefers-reduced-motion`. Healthy nodes stay still.
- [x] **Step 4: Check** at 1440, 1024 and 390 px wide, light and dark, with 5 and with 30 components. No horizontal page scroll, no cut-off text.
- [x] **Step 5: Show the owner and stop.** Change it until the owner approves. Record what was decided about the look in the design document under "Look and motion". Part C's page tasks do not start before this; Part B can.

---

## Part B: the core

### Task 2: `quarantine status --json`

**Files:** Create `components.yaml`, `lib/status.sh`, `tests/test_status_json.sh`. Modify `bin/quarantine` (`cmd_status`, usage), `catalog.yaml`, `scripts/new-app.sh` (writes `title`), `docs/adding-an-app.md`.

**Interfaces — produces** `status_json` in `lib/status.sh`, one line on stdout:

```json
{"schema":1,"environment":"dev","domain":"dev.example.test","core_version":"1.27.0",
 "org_commit":"<40 hex>","org_title":"","access":"view","operations":["status"],
 "host":{"memory_total":0,"memory_available":0,"disk_total":0,"disk_available":0},
 "components":[{"name":"uptime-kuma","title":"Uptime Kuma","summary":"…","category":"tools",
   "wanted":true,"always_on":false,"version":"","url":"https://status.dev.example.test",
   "needs":["zitadel"],"services":["uptime-kuma","oauth2-proxy-uptime-kuma"],"interface_up":null,
   "containers":[{"service":"uptime-kuma","state":"running","health":"healthy",
     "exit_code":0,"restart":"unless-stopped","started_at":"…","finished_at":"…"}]}]}
```

- Sizes are bytes; disk is the filesystem of Docker's data root. `health` is `""` without a health check. `interface_up` is a boolean for the VPN only.
- `components.yaml` holds, in this order: `traefik` (entry), `postgres`, `zitadel`, `signoz`, `vpn`, `runner` (all shared). Fields: `name`, `title`, `summary`, `category`, `compose_paths` (list; SigNoz has the otel-collector's and signoz's), `wanted` (`always` or the manifest key `observability`, `vpn`, `runner`). Redis is left out: nothing starts it.
- Containers are matched by `com.docker.compose.project=quarantine-<env>` and by service name, against the services listed in the component's own compose files (read with `yq`). Do not run `docker compose config`: this runs every 10 seconds. One `docker ps -aq` and one `docker inspect` in total. Skip one-off containers (`com.docker.compose.oneoff=True`).
- `needs`: `needs_db` → `postgres`, `needs_oidc` → `zitadel`, `needs_bucket` → `garage`. `url` only when the catalog entry has a subdomain.
- `title` falls back to the name with hyphens as spaces and a capital first letter; `summary` to `""` (never to `notes`, which is long).

- [x] **Step 1: Write failing tests** with a fake `docker` that prints a fixture for `ps` and `inspect`:
  - `test_wanted_and_real`: an app in the manifest and running → `wanted` true with its container; an app only in the catalog → `wanted` false, `containers` `[]`.
  - `test_stopped_containers_are_listed`: an exited container appears with `exit_code` 1.
  - `test_signoz_is_one_component`: with `observability: true`, `signoz` holds containers of both compose files, including the finished migrator with `exit_code` 0 and `restart` `on-failure`.
  - `test_no_env_leaks`: the inspect fixture has `Config.Env: ["SECRET_X=hunter2"]`; the output does not contain `hunter2` or `SECRET_X`.
  - `test_docker_down`: `docker ps` fails → non-zero exit, nothing on stdout.
  - `test_every_component_file_exists`: each `compose_paths` entry exists, and every path in `infra/components.txt` except redis is covered.
  - `test_plain_status_unchanged`: without `--json`, `docker compose … ps` is called as before.
- [x] **Step 2: Run** `bash tests/test_status_json.sh`. Expected: fails, `status_json` is missing.
- [x] **Step 3: Implement.** Pass values to `yq` through the environment, as `_vpn_api_error` does. Read `access` from `${PANEL_DIR}/access`, `org_title` from `PANEL_ORG_TITLE` in `settings.env`.
- [x] **Step 4: Add `title`, `summary` and `category`** to the ten entries in `catalog.yaml`. Summaries: one plain sentence, at most 90 characters. `garage` is `shared`.
- [x] **Step 5: Run** the file and `bash tests/run.sh`. Expected: pass.
- [x] **Step 6: Commit** `feat(status): machine-readable status`.

### Task 3: `quarantine panel install`, `access` and `api`

**Files:** Create `lib/panel.sh`, `infra/panel/systemd/quarantine-panel-api.socket`, `infra/panel/systemd/quarantine-panel-api@.service`, `tests/test_panel_api.sh`, `tests/test_panel_install.sh`. Modify `lib/common.sh` (`PANEL_DIR`, `PANEL_GID=64710`), `bin/quarantine` (`cmd_panel`, usage, `_QUARANTINE_CORE_COMMANDS`).

**Interfaces**
- Consumes: `status_json` (Task 2).
- Produces: `panel_install`, `panel_access [view|manage]` (no argument prints it), `panel_api`. Request `{"op":"status"}` → `{"ok":true,"status":{…}}`. Failure → `{"ok":false,"code":"bad_request|unknown_op|internal","error":"…"}`.

Copy the shape of `vpn_install`, `vpn_api` and the two VPN units: one line in (at most 65536 bytes), one line out, everything else to stderr. `RuntimeMaxSec=20`. In a container, refuse all of them, as `vpn install|api` do.

- [x] **Step 1: Write failing tests.** API: status answers one JSON line; `not json`, an empty line, two objects, a 70000-byte line and `{"op":"nope"}` each give `ok:false` with the right code; a failing `status_json` gives `internal` and no partial output. Install: a second run changes nothing; a group with another GID dies with the `groupmod` hint; folder and file modes. Access: default `view`; `manage` is stored; `admin` is refused.
- [x] **Step 2: Run** both files. Expected: fail, unknown command `panel`.
- [x] **Step 3: Implement.**
- [x] **Step 4: Run** both files and `bash tests/run.sh`. Expected: pass.
- [x] **Step 5: Commit** `feat(panel): local status API and access level`.

### Task 4: `quarantine panel join`, `leave` and `list`

**Files:** Modify `lib/panel.sh`, `bin/quarantine`. Create `tests/test_panel_join.sh`.

**Interfaces**
- Produces: `${PANEL_DIR}/panels.json`, `[{"id":"<server id>","panel":"https://panel.example.test","url":"<where the agent posts>","token":"…"}]`, written to a temp file and moved. The agent reads it (Task 5).
- Consumes (Task 7): `POST <base>/agent/v1/join` with `{"code","environment","domain"}` → 200 `{"id","token"}`; 403 for a wrong, used or expired code.

Rules:
- `join <https URL>` asks for the code on the terminal, or reads it with `--code-stdin`. Never as an argument.
- The panel is **local** when the URL's host is `panel.${DOMAIN}` and `quarantine-panel` runs here. Then the code goes to `http://<container IP>:8080` and `url` is `http://quarantine-panel:8080`. Otherwise both are the given URL, which must be `https`.
- Environment `prod` and not local → die: `prod can only join the panel on its own server`.
- Joining the same panel again replaces its entry. `leave <URL>` removes it. `list` prints panel URLs, never tokens.
- Both take a lock on `${PANEL_DIR}/.lock` for 5 seconds.

- [x] **Step 1: Write failing tests** with a fake `curl` that records its input: local join stores the internal URL; remote join on `dev` stores the https URL; remote join on `prod` dies and `curl` is not called; `http://` remote is refused; 403 gives `the code is wrong, used or expired` and leaves the file unchanged; joining twice keeps one entry; two different panels keep two; the code and token appear in neither the arguments of `curl` nor the output; file mode 0640.
- [x] **Step 2: Run** it. Expected: fail.
- [x] **Step 3: Implement.** Send the body to `curl` on stdin (`--data-binary @-`), `--max-time 10`, no redirects.
- [x] **Step 4: Run** it and `bash tests/run.sh`. Expected: pass.
- [x] **Step 5: Commit** `feat(panel): join and leave a panel`.

---

## Part C: the panel (`QuarantineAl/panel`)

### Task 5: Repository, image and agent

**Files:** Create the project from `vpn-ui`'s setup (`package.json`, `next.config.ts`, `tsconfig.json`, `vitest.config.ts`, `Dockerfile`, `.npmrc`, both workflows), plus `start.mjs`, `agent/main.ts`, `agent/tick.ts`, `agent/socket.ts`, `app/healthz/route.ts`, `scripts/fake-host.mjs`, `tests/agent.test.ts`, `README.md`, `CHANGELOG.md`, `LICENSE` (Apache-2.0). Not `.ai/`: the standards are in a private repository and this one is public, so follow them without copying them. Not `.npmrc` or the toolkit yet: they come with the pages (Task 8).

**Interfaces — produces**
- `requestHost(op: 'status', opts: { socketPath: string; timeoutMs: number }): Promise<unknown>`
- `createTick(deps: { readPanels(): Promise<Panel[]>; requestHost(): Promise<unknown>; fetch; log }): () => Promise<void>` (it remembers which problems it logged), with `type Panel = { id: string; panel: string; url: string; token: string }`
- Agent → panel: `POST <url>/agent/v1/status`, `Authorization: Bearer <token>`. The body is the host's `status` object, or `{"schema":1,"error":"status_unavailable"}`.
- `scripts/fake-host.mjs`: a socket that answers with a chosen fixture, for local work and tests.

Agent settings: `PANEL_API_SOCKET` (default `/run/quarantine-panel/api.sock`), `PANELS_FILE` (default `/config/panels.json`). Host timeout 15 s, post timeout 5 s. It reads the file again on every tick, so joining needs no restart. A tick never overlaps the one before.

- [x] **Step 1: Write failing tests:** one status goes to two panels; one panel failing does not stop the other; a dead socket posts `status_unavailable`; a missing or empty panels file makes no request and does not crash; a 401 is logged once, not on every tick; no log line contains a token.
- [x] **Step 2: Run** `npm test`. Expected: fail.
- [x] **Step 3: Implement** the agent and `start.mjs` (`ROLE` is `panel` or `agent`; anything else exits 1 with a message).
- [x] **Step 4: Run** `npm test`, `npm run build`, `docker build`, then the image with `ROLE=agent` against `fake-host.mjs`. Expected: pass, and the agent stays under 96 MB.
- [x] **Step 5: Commit** `feat: agent that reports a server's status`.

### Task 6: Working out the state of a node

**Files:** Create `lib/report.ts`, `lib/state.ts`, `tests/report.test.ts`, `tests/state.test.ts`.

**Interfaces — produces**
- `reportSchema` and its type `Report`: the zod type of Task 2's JSON. Text fields at most 500 characters, 200 components, 50 containers each; unknown fields are dropped; `url` must be `https:`.
- `type NodeState = 'running' | 'starting' | 'attention' | 'not-started' | 'unexpected' | 'off'`
- `componentState(c: Report['components'][number], now: Date): NodeState`
- `summarize(report: Report, now: Date): { running: number; attention: number }`, where `attention` counts `attention` and `not-started`
- Labels: Running, Starting, Needs attention, Not started, Running but not in the configuration, Off.

- [x] **Step 1: Write failing tests**, one per line:
  - the example JSON of Task 2 parses; `schema: 2`, a `javascript:` url and 201 components do not;
  - wanted, all running, healthy or without a check → `running`; one with health `starting` → `starting`;
  - one `unhealthy`, `restarting`, `paused` or `dead` → `attention`, even if another is starting;
  - exited 0 with `restart` `no` or `on-failure` → ignored; exited 1 → `attention`; exited 0 with `unless-stopped` → `attention`;
  - **only** finished containers and nothing running → `attention`;
  - wanted with some containers, but a name in `services` has none → `attention`, naming it;
  - wanted without containers → `not-started`; not wanted with one running → `unexpected`; not wanted with none, or only stopped ones → `off`;
  - `runner` with no running container: finished 60 s ago → `running`; 121 s ago → `attention`;
  - `vpn`: gateway running and `interface_up` false → `attention`; not wanted but the interface up → `unexpected`.
- [x] **Step 2: Run.** Expected: fail.
- [x] **Step 3: Implement.** `now` for the runner rule is the panel's receive time; allow for clocks by treating a `finished_at` in the future as just now.
- [x] **Step 4: Run.** Expected: pass.
- [x] **Step 5: Commit** `feat: work out component states`.

### Task 7: Database, joining and reports

**Files:** Create `migrations/001_init.sql`, `lib/db.ts`, `lib/servers.ts`, `instrumentation.ts` (runs migrations at start under a Postgres advisory lock), `app/agent/v1/join/route.ts`, `app/agent/v1/status/route.ts`, `tests/servers.test.ts`, `tests/agentRoutes.test.ts`.

**Interfaces**
- Tables: `servers(id uuid, environment, domain, token_hash, joined_at, last_seen_at, last_report jsonb, problem, revoked_at)`, unique on `(environment, domain)`; `join_codes(code_hash, created_by, created_at, expires_at, used_at)`; `component_states(server_id, component, state, since)`; `audit_log(id, at, actor, action, server_id, detail jsonb)`.
- `createJoinCode(db, actor: string, now: Date): Promise<string>`, format `XXXX-XXXX-XXXX-XXXX`, no `0 O 1 I`.
- `joinServer(db, { code, environment, domain }, now): Promise<{ id: string; token: string } | null>`
- `recordReport(db, token: string, body: unknown, now): Promise<'ok' | 'unauthorized' | 'unreadable'>`
- `revokeServer(db, id: string, actor: string, now): Promise<void>`
- `listServers(db, now): Promise<ServerView[]>`; `ServerView = { id, environment, domain, reachable: boolean, lastSeenAt, problem: null | 'unreadable' | 'unavailable', report: Report | null, since: Record<string, Date | null> }`

- [x] **Step 1: Write failing tests** on pglite:
  - a code works once; not after 15 minutes; two joins at the same moment give one server;
  - joining the same environment and domain again keeps the server's id and ends the old token;
  - neither the code nor the token is in any table in plain text;
  - a revoked token gets `unauthorized`;
  - 31 seconds without a report → `reachable` false, whatever `started_at` in the report says;
  - `schema: 2` or a broken body from one server → `unreadable`, while another server's report still lands: `last_seen_at` moves, `problem` is set, the old report stays but is not presented as current;
  - `status_unavailable` → `problem` `unavailable`;
  - `since` is set when a state changes between two reports less than 60 s apart, and is `null` after a longer gap or on the first report;
  - create, join and revoke each write one `audit_log` row.
  - Routes: no token → 401; a body over 256 KB → 413; `unreadable` → 422; ok → 204; join with a bad code → 403.
- [x] **Step 2: Run.** Expected: fail.
- [x] **Step 3: Implement.** The join uses one `UPDATE … WHERE used_at IS NULL AND expires_at > now RETURNING`, in the same transaction as the server row. `recordReport` uses `componentState` (Task 6) to notice changes.
- [x] **Step 4: Run.** Expected: pass.
- [x] **Step 5: Commit** `feat: join servers and store their reports`.

### Task 8: Sign-in and the pages

Needs Task 1's approval.

**Files:** Create `lib/identity.ts`, `proxy.ts`, `app/layout.tsx`, `app/page.tsx`, `app/servers/page.tsx`, `app/servers/actions.ts`, `app/api/state/route.ts`, the `components/`, `tests/identity.test.ts`, `tests/pages.test.tsx`, `e2e/map.spec.ts`.

**Interfaces**
- Consumes: Tasks 6 and 7.
- `verifyAdmin(authorization: string | null): Promise<{ id: string; email: string | null } | 'no-login' | 'no-role'>`. Port `notify`'s `service/src/auth/admin-tokens.ts` and `roles.ts` with the role `panel:admin`, keeping its checks (RS256, issuer, audience, `azp`, expiry). Settings: `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_PROJECT_ID`.
- `GET /api/state` → `{ servers: [{ environment, domain, reachable, lastSeenAt, problem, summary, host, components: [{ …, state, since }] }] }`, 401 without a login, `no-store`.

Every page, action and route except `/healthz` and `/agent/v1/*` calls `verifyAdmin` itself; `proxy.ts` is not the only guard.

- [x] **Step 1: Write failing tests.** Identity: wrong issuer, audience, `azp`, algorithm, expired, no role, right role. Pages: no role → "You don't have access" and no data; an unreachable server shows "Not reachable since …" with greyed nodes; `problem` shows "This server's status can't be read"; no servers → how to join one; a component whose title is 400 characters or `<img src=x onerror=alert(1)>` shows as cut-off text; the join code is shown once, with the exact command `quarantine panel join https://panel.<domain>`.
- [x] **Step 2: Run.** Expected: fail.
- [x] **Step 3: Build the pages** to match the approved mock-up. The page asks `/api/state` every 5 s while visible, and once on becoming visible. Three failures in a row show "Connection lost, showing the state from …"; a 401 shows "Your session ended" with a sign-in link. The side panel lists version, address, needs, containers, and the CLI command for on, off and version.
- [x] **Step 4: Headers:** a content security policy with only the panel's own origin (plus the logo's, when `PANEL_ORG_LOGO_URL` is set), no framing, `no-store`.
- [x] **Step 5: Write the browser test** with `fake-host.mjs`, a real agent and a local token issuer: both servers appear; making a container unhealthy shows within 20 s; stopping an agent shows "not reachable" within 40 s; everything works by keyboard; no motion with "reduce motion"; axe finds nothing serious in light or dark.
- [x] **Step 6: Run** `npm test`, the browser test and `npm run build`. Expected: pass.
- [x] **Step 7: Review the look** with `ui-skills:craft-review` against the mock-up, and fix what it finds.
- [x] **Step 8: Commit** `feat: the live map`.

---

## Part D: ship it

### Task 9: Catalog entries and docs in the core

Needs the panel image `0.1.0` published (owner's OK to create the public repository and to release).

**Files:** Create the two compose files, `tests/test_panel_compose.sh`, `docs/site/guides/panel.md`, `docs/site/cli/panel.md`. Modify `catalog.yaml`, `defaults.env` (`PANEL_ORG_TITLE=`, `PANEL_ORG_LOGO_URL=`), `docs/site/index.md`, `docs/site/cli/index.md`, `README.md`, `CHANGELOG.md`.

- `panel`: `needs_db`, `needs_oidc`, `zitadel_roles: ["panel:admin"]`, `generated_secrets` `db_password` (`DATABASE_PASSWORD_PANEL`, alnum32) and `cookie_secret` (`PANEL_COOKIE_SECRET`, alnum32), `db_connection_limit: 8` with a pool of 5. Login proxy as in `notify`'s file: `PASS_AUTHORIZATION_HEADER`, project-roles scope, 12 h. Two routers on the host: `PathPrefix(/agent/)` straight to the panel, priority 50; everything else through the login proxy, priority 10.
- `panel-agent`: `ROLE=agent`, network `edge`, `group_add: ["64710"]`, `/run/quarantine-panel` and `/opt/quarantine/panel` (read-only, at `/config`), no Traefik labels.
- Both: `read_only`, `cap_drop: [ALL]`, `no-new-privileges`, limits 256 MB and 96 MB.

- [x] **Step 1: Write failing tests** on the rendered compose: no `ports:`, no `docker.sock`, `/config` is read-only, the two routers and priorities, the agent has no labels.
- [x] **Step 2: Run.** Expected: fail. **Step 3: Implement. Step 4: Run** all tests. Expected: pass.
- [x] **Step 5: Write the docs:** turn it on, join a server, move a panel, what `view` and `manage` mean, what to do when a server is not reachable, and committing the generated secrets.
- [x] **Step 6: Commit** and open the pull request (with the owner's OK). Release with `scripts/release.sh` as the next free minor version; check the tags right before, since parallel sessions take numbers. "Do this by hand": `quarantine panel install`, then `join`, once per server that wants it.

### Task 10: Dev first, then prod (each step with the owner's OK)

- [x] **Step 1: Dev:** take the core release in `platform-quarantine`; as root on dev, `quarantine panel install`; add `panel` and `panel-agent` to the manifest through a pull request; commit the generated secrets; grant the owner `panel:admin`; join dev to its own panel.
- [x] **Step 2: Check on dev** the design's "Stage 1 is done when" list that one server can show: matches `docker ps -a`; SigNoz is running; stopping `quarantine-searxng` shows within 20 s (start it again); stopping the agent shows "not reachable"; a user without the role is refused; memory is under 400 MB (`docker stats`).
- [ ] **Step 3: Leave it on dev for a day** and look at Postgres size and the logs.
- [x] **Step 4: Prod:** the same, then join dev to prod's panel as a second panel. Both servers appear on one page.
- [x] **Step 5: Check the prod rule:** `quarantine panel join https://panel.<dev domain>` on prod is refused.
- [ ] **Step 6: Record** the result in the design document, and start the short design for stage 2.

**Steps 1 and 2, done on 2026-12-30** with core 1.27.0 and panel 0.1.0: a stopped container showed within a second or two and was back as running after 19 seconds, a stopped agent counted as not reachable after 30 seconds, and the panel and its agent use about 80 MB together. Without a login every page sends you to sign in. A signed-in person without the role was tried in the panel's own tests, not on the server.

**Steps 4 and 5, the same day**, without the day's wait of step 3: the owner asked for prod right away. Found on the way: other apps' login cookies on the same domain can pass Node's 16 KB limit; fixed in panel 0.2.1.
