# Panel stage 5 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** One command on an empty server, then a web page, and a new organization runs the platform.

**Architecture:** `install.sh --setup` installs a core release and hands over to `quarantine setup`, which asks, writes a local git folder from `templates/org/`, starts the platform with the panel, and joins it. The rest are operations of the panel's server API. Work that takes longer than that API's 90 seconds runs as a background job, and the page reads its state.

**Tech Stack:** bash + yq + sops + age + openssl (core), GitHub Actions and GitHub apps, Next.js + pg + zod (panel).

**Spec:** `docs/superpowers/specs/2026-12-31-panel-stage-5-first-setup-design.md`

## Global Constraints

- Nothing new listens on the internet. No page before the certificate.
- The recovery key is never sent to the panel, written to a log, or kept outside `keys/`.
- The Cloudflare token, a GitHub app's key and passwords are never an argument of a process, a log line, or in the panel's database or history.
- Setup never changes a DNS record that exists, and never touches a server that has a `quarantine.yaml` from anything but an unfinished setup.
- The new operations need the level `manage`, and the GitHub ones work only while the server isn't connected to git yet.
- Servers that already run keep their deploy key and token; nothing changes for them. An older panel works with a newer server and the other way round.
- One release of core and panel for each part. Prod is not touched. Trying it happens on a virtual machine of its own, never on dev or prod.
- No private names in public repositories; short comments for newcomers; no Claude co-author line.

## Review Focus

- Setup stopped at any moment (Ctrl-C, lost connection, reboot) and run again: same key, same answers, no second app or record.
- `curl … | bash`: standard input is the script, so every question must read from the terminal. Without a terminal it says so and stops.
- A domain that already has records, a wildcard behind Cloudflare's proxy, or a token for another domain.
- The person closes the browser between creating the GitHub app and installing it, installs it on all repositories, or presses Connect twice.
- The first save, when the repository is not empty or not from the template.

## What travels

Reads and changes of the server's API, all new:

| Operation | Arguments | Answer |
|---|---|---|
| `setup.get` | | `{fresh, git, app, repository, email, backup: {state, last, public_key}, job, recipient}` |
| `github.create` | `{organization, code}` | `{slug}` |
| `github.connect` | `{}` | `{job}` |
| `backup.set` | `{sealed}` | `{job}` |
| `smtp.test` | `{email}` | `{}`; the panel sends the address of the admin who asked |

- `git`: `local`, `app` (created, not installed), `connected`, `saved` (main has this server's files). `email`: true or false. `backup.state`: `off`, `waiting` (storage not reachable yet), `on`.
- `job`: `null` or `{name, state, step, error}`; `state` is `running`, `done` or `failed`; `error` at most 500 characters.
- `fresh`: made with `--setup`. Only then does the page show the list.
- Email, first apps and a second server's GitHub wait for the row GitHub, since they go through git. Backups don't.

Through git, as in stage 4, so a rebuilt server has it again:

| action | app | data | jobs |
|---|---|---|---|
| `first-save` | `panel` | | allow, prepare, write, deploy |
| `email` | `zitadel` | `{host, port, user, from, name, sealed}` | allow, prepare, write, deploy |

Sealed as in stage 4, with app `platform` and key `smtp.password` or `backup.repository`.

## Part 1: the terminal

### Task 1: the organization's first files

**Files:** create `templates/org/` (`quarantine.yaml`, `.sops.yaml`, `.gitignore`, `README.md`, `.github/workflows/deploy.yml`, `.github/workflows/change.yml`), `lib/orgtemplate.sh`, `tests/test_orgtemplate.sh`; `docs/site/guides/organizations/start.md`, `scripts/check-core-tree.sh`.

**Produces:** `org_template_write <dir> <version> <commit>` (fills in both; dies when `<dir>` is not empty).

- [ ] Tests: the result passes `quarantine check`; both workflows name `<version>`; they are the ones in the guides, word for word; the core's export check accepts the folder.
- [ ] Implement. Commit.

### Task 2: questions, checks and DNS

**Files:** create `lib/setup.sh`, `lib/cloudflare.sh`, `tests/test_setup.sh`, `tests/test_cloudflare.sh`.

**Produces:**
- `setup_check_host` (Debian or Ubuntu, x86_64 or arm64, root, 4 GB memory, 40 GB free, ports 80 and 443): one line for each, and all problems at once. It also says that it can't see from inside whether 80 and 443 are open to the internet, and to open them if the link doesn't work.
- `cf_zone <domain>` → zone id, the longest zone that fits; token from fd 3, never an argument.
- `cf_plan <zone> <domain> <ip>` → lines `new|same|other <name> <now>` for the domain and `*.<domain>` (behind Cloudflare's proxy counts as `other`); `cf_apply` creates the `new` ones, DNS only.
- `setup_ask <VAR> <question> [check]` reads `/dev/tty`, asks again after a wrong answer. With an `other` record the person can change it and check again, or give another name.
- Answers in `/opt/quarantine/setup.json` (0600): `{step, domain, email, env, version}`; `env` is `prod` unless `--env` says otherwise. No token, no key: stopped before the step `files`, it asks for the token again; later it reads it from the secrets.

- [ ] Tests, DNS, against a fake API: a new zone; a record that is the same; another A, AAAA or CNAME on either name (nothing is created, the record is shown); the token for another zone; a token without the right to edit; no answer. The token is in no `ps` line and no output.
- [ ] Tests, host: each problem alone, several together, 0 changes made.
- [ ] Implement. Commit.

### Task 3: `quarantine setup`

**Files:** `lib/setup.sh`, `bin/quarantine` (`cmd_setup`, `cmd_init` split so setup can call it), `install.sh` (`--setup [--version X.Y.Z] [--env NAME]`; without a version the newest `v*` tag, from `git ls-remote`), `infra/identity/zitadel/compose.yaml` (`ZITADEL_ADMIN_PASSWORD_CHANGE_REQUIRED`, default `false`), `docs/site/cli/setup.md`; tests `test_setup.sh`, `test_install_pinned.sh`.

**Consumes:** Tasks 1 and 2, `panel_install`, `panel_access`, `panel_join`, `quarantine user grant`, and `join-code` from Task 4.

**Produces:** the steps `check ask dns key files start panel join done`, each one written to `setup.json` when it is done.

- [ ] Tests: a whole run with fakes ends with the link, `admin` and the password; `panel` and `panel-agent` are in the manifest; the level is `manage`; the admin has `panel:admin`.
- [ ] Tests, key: it goes on only with the right last 6 characters; the key is on the terminal only, not in the output of a log; after a restart in this step the same key is shown; after it, the screen is cleared and a line says that some terminals keep a longer history.
- [ ] Tests: stopped after each step and run again; a second run after `done` says so and changes nothing; an existing `quarantine.yaml` without `setup.json` stops it; no terminal stops it, and with the script piped into bash the questions still work; no `origin` in the organization's folder and `start` still works.
- [ ] `quarantine user password admin`: sets a new first password, for someone who lost it. Tests.
- [ ] Implement. Commit.

### Task 4: panel, its first day

**Files:** create `scripts/join-code.ts` (in the image, prints one code), `app/api/setup/route.ts`, `lib/setup.ts`, `components/SetupList.tsx`; `lib/messages.ts`, `lib/panel.sh` (`setup.get`), tests, e2e.

- [ ] Tests: `join-code` makes a code that works once, with "setup" as its maker in the history; the list shows for a `fresh` server only; it says that the server holds the only copy of its settings; rows that this release can't do yet link to the guide; it explains `manage` and shows the command that lowers it; a server without `setup.get` shows no list and no error.
- [ ] Implement. Commit. Release panel 0.9.0, then core 1.38.0.
- [ ] Fix today's guide in the same release: new GitHub organizations must allow deploy keys first, and where.
- [ ] On the virtual machine: from nothing to a signed-in panel, timed; again, stopped at three different steps.

## Part 2: GitHub

### Task 5: try the three unknowns first

**On the test organization, by hand, before any code:** a repository from a private template link; an app with `contents: read` and `organization_self_hosted_runners: write` reading that repository over HTTPS; the runner image we pin registering with `APP_ID`, `APP_PRIVATE_KEY_FILE` and `APP_LOGIN`, and taking a job.

- [ ] Write what happened into the spec's last section. If one of them fails, stop and change the design with the owner.

### Task 6: core, the server's own app

**Files:** create `lib/githubapp.sh`, `tests/test_githubapp.sh`; `lib/panel.sh`, `infra/ci/github-runner/compose.yaml`, `bin/quarantine` (`generate_env_file`, `cmd_github`), `environments/_template/secrets.example.yaml` (`core.github_app.id|private_key`).

**Produces:**
- `github_app_create <organization>` (code from fd 3): exchanges it, refuses another owner, stores id and key encrypted, writes `keys/github-app.pem` (0600). Prints `{"slug"}`.
- `github_app_token` → a token for one hour, limited to `contents: read`.
- `quarantine github credential get`: git's credential helper, for `https://github.com` only. The organization's checkout uses it through `/opt/quarantine/core/current/bin/quarantine`, so it works in the runner too.
- `github_connect`, as a job: finds the installation; refuses more rights than asked, all repositories, or none; reads the repository; sets `origin`; puts the checkout on its `main` and keeps this server's files; writes `ORG_NAME`; `runner: true`; starts the two runners only.
- `job_start <name> <command…>` with `systemd-run`, one at a time, state in `$PANEL_DIR/job.json`; a job that died shows as `failed`.

- [ ] Tests, app: wrong owner, a used code, GitHub down; the code and the key are in no log; `create` twice replaces the unfinished one; refused once `git` is `connected`.
- [ ] Tests, connect: not installed yet; all repositories; a repository without `quarantine.yaml`, with another release pinned, or with files for this server already; pressed twice at once (one job), and run again after it failed halfway.
- [ ] Tests, runner: with an app `ACCESS_TOKEN` is empty; without one, today's compose output is unchanged.
- [ ] Implement. Commit.

### Task 7: core, the first save

**Files:** `lib/change.sh` (`first-save`), `bin/quarantine` (`_deploy_settle_new`), `.github/workflows/change-component.yml`; tests `test_change.sh`, `test_deploy.sh`, `test_reusable_workflows.sh`.

- [ ] Tests, write: takes only `.sops.yaml` and `environments/<env>/{.gitignore,manifest.yaml,settings.env,secrets.sops.yaml}`; every secret is encrypted, for the key that `.sops.yaml` names; in `.sops.yaml` only this server's rule differs; refused when `environments/<env>/` is on main; refused when a plain file holds something like a key or a token.
- [ ] Tests, deploy: untracked files that equal main's don't stop it; one that differs does, and stays as it is.
- [ ] Implement. Commit.

### Task 8: panel, connecting

**Files:** `lib/github.ts` (one flow for both apps), `migrations/005_setup.sql` (`github_states.purpose`, `github_states.server_id`), `app/github/server/created/route.ts`, `app/github/server/installed/route.ts`, `components/GitHub.tsx`, `components/SetupList.tsx`, fakes, e2e.

- [ ] Tests: the link to GitHub's form is filled in; the code goes to the server and is not kept; three steps, each shown as done from what the server and GitHub say, not from a click; back after closing the browser; every refusal of Task 6 has its sentence and what to do; the job's steps; then `first-save` starts by itself.
- [ ] Implement. Craft review. Commit.

### Task 9: the template repository

**Files:** `scripts/release.sh` (`publish` updates it), `tests/test_release.sh`, `docs/releasing.md`.

- [ ] **Ask the owner first:** this makes a new public repository, `QuarantineAl/platform-starter`.
- [ ] Tests: `publish` pushes `templates/org/` with the new version and commit; a failure there doesn't undo the release, and says how to repeat it.
- [ ] Implement. Release panel 0.10.0, then core 1.39.0. On the virtual machine: connect, first save, a merge deploys, a change from the page.

## Part 3: the list

### Task 10: core, email

**Files:** create `lib/smtp.sh`, `tests/test_smtp.sh`; `provisioners/zitadel.sh` (modes `smtp-get`, `smtp-set`, `smtp-test`), `lib/change.sh` (`email`), `_template/secrets.example.yaml` (`core.smtp.password`).

**Produces:** `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_FROM`, `SMTP_NAME` in `settings.env`; `start` sets and switches it on in Zitadel when they are there and differ; `quarantine smtp test <email>`.

- [ ] Tests: set, changed, unchanged (no call that writes); wrong password: the deploy fails with the mail server's words; a mail server set by hand in Zitadel is left alone when `SMTP_HOST` is empty; `smtp.test` needs `manage` and says what the mail server answered.
- [ ] Implement. Commit.

### Task 11: core, backups

**Files:** `lib/panel.sh`, `provisioners/backup.sh`, tests `test_backup.sh`, `test_panel_changes.sh`.

- [ ] Tests: `rest:` and `sftp:` addresses, never a local path from the page; the address with its password is in no log or reply; `sftp` answers with the server's public key and `waiting`; asked again when the storage lets it in, `on`; the first backup starts at once; a new backup password reaches git through the next deploy's `save` job.
- [ ] Implement. Commit.

### Task 12: panel, the list works

**Files:** `components/SetupList.tsx`, create `components/Email.tsx`, `components/Backups.tsx`; `app/api/setup/route.ts`, `migrations/006_setup_steps.sql` (`step`, `server_id`, `set_aside_by`, `at`).

- [ ] Tests: the mail password and the backup address are sealed in the browser; after the email's deploy the test message goes out by itself, with a button to repeat it; the time of the last backup.
- [ ] Tests: email, backups and the second server can be set aside and taken up again, GitHub can't; first apps reuse stage 3's switches, with the memory that each needs and what is free; the list goes away when everything is done or set aside; a server without backups keeps a mark on the map.
- [ ] Implement. Craft review. Commit. Release panel 0.11.0, then core 1.40.0. Virtual machine: a real test message, a real backup and a drill.

## Part 4: a second server

### Task 13: core and panel

**Files:** `install.sh`, `lib/setup.sh` (`--join <panel>`; the code is asked for in the terminal), `lib/servers.ts`, `components/Servers.tsx`, `components/SetupList.tsx`, tests, e2e.

- [ ] Tests, page: asks for name and address; refuses a name that is taken; the command has the first server's version, and the code is shown beside it, not in it; an hour, once.
- [ ] Tests, server: no panel of its own; its own key and accounts; joins at the end; a wrong or old code asks for a new one and keeps everything else; then Task 8's three steps with an app of its own, into the same repository.
- [ ] Tests: `first-save` for the second server leaves the first one's files and its rule in `.sops.yaml` alone.
- [ ] Implement. Commit. Release panel 0.12.0, then core 1.41.0. Two virtual machines.

## Task 14: review, docs, the last test

- [ ] One fresh review of all four parts, one fix pass.
- [ ] The guide starts with the short way; today's ten steps move to a page "By hand". CLI pages, READMEs, changelogs, website, docs site.
- [ ] Someone who has never used the platform does it alone, timed. Goal: 30 minutes, without the long guide. What stopped them gets fixed.
- [ ] Tidy up: the test records, apps, repositories and machines, each named to the owner before it is deleted.

## Needed from the owner

| When | What |
|---|---|
| Before Task 4's last step | an empty Ubuntu 24.04 machine (4 GB, 40 GB), reachable on ports 80 and 443; a Cloudflare token for a test name |
| Before Task 5 | an empty GitHub organization, and pressing the buttons there |
| Task 9 | a yes to the public repository `platform-starter` |
| Part 4 | a second machine |
| Task 14 | someone for the last test |

## Rulings made while planning

- **Tests use a new name each time** (`s1.setup…`, `s2.setup…`) and real certificates. The spec's test service would need its own trust between agent and panel, and Let's Encrypt's limit counts the same name.
- **The backup address goes straight to the server, not through git**, because that is where it lives today. A rebuilt server needs it anyway before it has anything else.
- **The app's key is in the encrypted secrets, and also in a file on the server that only root can read.** The runner needs it as a file. The recovery key and today's runner token lie on the server in the same way.
- **4 GB of memory and 40 GB of disk as the least** is my guess; part 1's trial on such a machine shows whether it holds.
- **The join code is typed, not part of the command**, so that it isn't in the shell's history.
- **The list shows only on servers made with `--setup`.** Dev and prod stay as they are.
- **The guide's missing step about deploy keys is fixed in part 1's release**, because the guide is wrong today.

## Real trials, all at the end

Parts 2 and 3 were built against pretended servers. None of this has happened
for real yet. It needs a server of its own, never dev or prod.

**Needed from the owner:** an empty Ubuntu 24.04 server (4 GB, 40 GB, ports 80
and 443) with SSH access; a Cloudflare token for a test name; an empty GitHub
organization; a mail account; a backup storage; a yes to the public repository
`QuarantineAl/platform-starter`; a second server for part 4.

- [ ] `quarantine setup` from the one-line install to the first sign-in, with a real certificate. Is 4 GB enough?
- [ ] Stop it half way and run it again. Run it on a server in use: it must refuse.
- [ ] Create both GitHub apps from the page, with the buttons on GitHub. Close the browser half way and go on.
- [ ] Make the organization's repository from the starter. The first save opens a change, merges it and deploys, on the server's own runner.
- [ ] Email: a wrong password is refused and nothing is saved; the right one sends the test message, and an invitation arrives.
- [ ] Backups: a REST storage and an SFTP one that has to let the server in first. Then `quarantine backup drill`.
- [ ] Turn on a first app from the list. Is the memory it names about right?
- [ ] Set steps aside and take them up again. The reminder on the map goes away after the first backup.
- [ ] The second server (part 4) joins with the release that the repository pins.
- [ ] Rebuild the first server from its repository and its recovery key: apps and email are back.
  Give it the storage's address again, then restore the data.
