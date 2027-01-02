# Changelog

What changed in each release of the platform core. Read the "Do this by
hand" part of every release between your version and the one you take; see
[Take a platform update](docs/site/guides/organizations/upgrade.md).
Maintainers: [docs/releasing.md](docs/releasing.md).

## 1.42.0

### Added

- Turn your own apps off and on, on the panel or with `quarantine app stop` and
  `app start`. The app stays in the manifest with `stopped: true`. Its deploys
  still build the new version, but don't start it. See
  [app stop](docs/site/cli/app.md#app-stop--app-start).
- Restart an app as it is, on the panel or with `quarantine app restart`.

### Changed

- To turn something off on prod from the panel, type its name instead of `prod`.
- The `panel` and `panel-agent` apps run 0.13.0 unless your manifest names
  another version.

### Fixed

Nothing.

### Do this by hand

- To turn apps off and on from the panel, take the new release in your
  `change.yml` too.

## 1.41.2

### Changed

- The `panel` and `panel-agent` apps run 0.12.2 unless your manifest names
  another version. It fixes eight small things in the list of a new server.

### Fixed

- The file `quarantine.yaml` of a new organization links to the guide that
  everyone can open.

### Do this by hand

Nothing.

## 1.41.1

What one review of the whole first setup found.

### Changed

- The guide for a new organization starts with the short way, `quarantine
  setup`. The ten steps are now on their own page:
  [Set up by hand](docs/site/guides/organizations/by-hand.md).
- A new server can be connected to GitHub only within a week after its setup, or
  after `quarantine panel access manage`. Before, someone who took over the
  panel could have connected it to an organization of theirs at any time.
- The `panel` and `panel-agent` apps run 0.12.1 unless your manifest names
  another version.

### Fixed

- Security: a panel at the level `manage` could replace the mail server, and so
  get the codes for forgotten passwords of every account. Now it can only set
  the first one, on a server made with `quarantine setup`.
- The first save on GitHub can be tried again when its deploy never began.
- `quarantine setup` waits while a new server is still updating itself, adds the
  DNS records when you choose another domain later, takes a corrected
  `--domain`, and always says why it stopped.
- It no longer gets stuck after it was killed while it made the recovery key,
  or on a test record that stayed on Cloudflare.
- New passwords are no longer an argument of `yq`, which `ps` shows.

### Do this by hand

Nothing.

## 1.41.0

### Added

- Add a dev server beside prod from the panel. Its Servers page shows one
  command for an empty server and a code; `install.sh --setup` takes the new
  options `--join <panel>` and `--domain <name>` for it. See
  [Add a dev server](docs/site/cli/setup.md#add-a-dev-server).

### Changed

- `quarantine panel join` ends with exit code 4 when the panel refuses the
  code, so that a script can ask for another one.
- The `panel` and `panel-agent` apps run 0.12.0 unless your manifest names
  another version.

### Fixed

Nothing.

### Do this by hand

Nothing.

## 1.40.0

### Added

- Your mail server is now part of the platform's files: five `ZITADEL_SMTP_…`
  settings and one secret. A rebuilt server has email again. The panel sets it
  on a new server, and tries it with a real message first. See
  [quarantine smtp](docs/site/cli/smtp.md).
- `quarantine smtp test <email>` sends a test message.
- The panel sets up backups on a new server and starts the first one. See
  [Email and backups](docs/site/cli/setup.md#email-and-backups).
- `quarantine backup init --stdin` reads the address from standard input.
- The catalog says about how much memory each app uses, and the panel shows it
  before you turn one on.

### Changed

- New environments get their backup password with their other secrets, so it is
  in git from the first day.
- `quarantine backup` no longer prints the password in a storage's address.
- The `panel` and `panel-agent` apps run 0.11.0 unless your manifest names
  another version.

### Fixed

- The panel no longer takes a mail server that is switched off in Zitadel for a
  working one.

### Do this by hand

Nothing. A mail server that you added in the Zitadel Console stays as it is.

## 1.39.0

### Added

- A new server can be connected to GitHub from the panel, without a deploy key
  or a personal token: it gets an app of its own, which can only read the
  platform repository and register the server's runners. Then the server's own
  files are saved there. It is not open yet: see
  [Connect GitHub](docs/site/cli/setup.md#connect-github).
- `quarantine change allow|prepare|write first-save panel`, which the panel's
  workflow runs for that.

### Changed

- `install.sh --setup` writes the output of Docker's installer to
  `/opt/quarantine/setup.log` instead of the terminal.
- The `panel` and `panel-agent` apps run 0.10.0 unless your manifest names
  another version.

### Fixed

Nothing.

### Do this by hand

Nothing.

## 1.38.0

### Added

- `install.sh --setup` turns an empty server into a running platform with a
  web panel. It asks for your domain, email and Cloudflare token, adds the DNS
  records when you say yes, shows your recovery key and prints a link. When it
  stops, it goes on from there. See [quarantine setup](docs/site/cli/setup.md).
- The panel shows what is left to do on such a server.
- `quarantine user password <email|admin>` sets a new first password, which
  the person changes when they sign in.
- `quarantine init --cf-token-stdin` reads the Cloudflare token from standard
  input.

### Changed

- The `panel` and `panel-agent` apps run 0.9.0 unless your manifest names
  another version.

### Fixed

- The guide for a new organization says where to allow deploy keys. GitHub
  switches them off in new organizations.

### Do this by hand

Nothing. Servers that already run stay as they are.

## 1.37.0

### Added

- Programs on the panel: a page for machine users. Add one, change its roles,
  remove it. Its password goes straight into the secrets of the app that uses
  it, and no page shows it. It needs the level `manage`. See
  [The panel](docs/site/guides/panel.md#programs).
- `quarantine change allow|prepare|write machine-add`, which the panel's
  workflow runs.

### Changed

- The `panel` and `panel-agent` apps run 0.8.1 unless your manifest names
  another version.
- A setting of type `number` takes only whole numbers.

### Fixed

- Undo was refused when the old value was written by hand as `2g` or `info`.
- A server on an older release than the repository refused every change from
  the panel.

### Do this by hand

Nothing.

## 1.36.0

### Added

- Secrets on the panel: an app can list them in the catalog with
  `type: secret`, and people can give them a new value. The browser encrypts it
  for the server (#135). See
  [Let people change settings](docs/site/guides/apps/settings.md#secrets).
- `quarantine change secret` and `secret-undo`, and `quarantine change
  prepare`, which puts the new value into the app's file (#135).

### Changed

- The `panel` and `panel-agent` apps run 0.7.0 unless your manifest names
  another version (#135).

### Fixed

- Security, in 1.35.0 only: with the key of the panel's GitHub App, a request
  could name a setting `*` and so remove every app from the manifest. Update if
  you run 1.35.0.

### Do this by hand

Nothing.

## 1.35.0

### Added

- Settings: a component or an app can list in the catalog what people may
  change on the panel. Postgres, Traefik, Zitadel, SigNoz and the panel do
  (#134). For your own apps, see
  [Let people change settings](docs/site/guides/apps/settings.md).
- `quarantine change set` and the panel's operation `settings.get` (#134).

### Changed

- `quarantine check` refuses a wrong `settings:` entry (#134).
- The memory limits in `defaults.env` are written `256MB` and `1GB`, not
  `256m` and `1g`. They are the same sizes, and both forms work (#134).
- The `panel` and `panel-agent` apps run 0.6.0 unless your manifest names
  another version (#134).

### Fixed

Nothing.

### Do this by hand

Nothing.

## 1.34.0

### Added

- The panel can turn SigNoz and the VPN on and off (#133).
- `quarantine component stop signoz|vpn` stops one of them after the manifest
  says `false`. `quarantine start` still never does (#133).

### Changed

- `quarantine status --json` lists the panel's changes this server has, and
  says when the VPN was never installed (#133).
- The `panel` and `panel-agent` apps run 0.5.0 unless your manifest names
  another version (#133).

### Fixed

Nothing.

### Do this by hand

- If the panel changes components: in your `change.yml`, add the input `data`
  (`{ type: string, default: "" }`), and pass `data` and `change_id` on under
  `with:`. The guide [The panel](docs/site/guides/panel.md#change-components)
  has the whole file.

## 1.33.1

### Added

Nothing.

### Changed

- The `panel` and `panel-agent` apps run 0.4.1 unless your manifest names
  another version (#131).

### Fixed

- After a failed deploy the panel showed clean-up steps. Now it shows the
  error that made it fail (#131).

### Do this by hand

Nothing.

## 1.33.0

### Added

- `wait-for-app` for `deploy-platform.yml`: the deploy fails, and the server
  goes back to what it ran before, when that app does not stay up. Deploys
  after a merge don't use it (#130).

### Changed

Nothing.

### Fixed

- A change from the panel counted as done when the app crashed again and
  again after it. Now it fails, and the page offers **Undo** (#130).

### Do this by hand

- If you use `change.yml`, move its `uses:` line to this release.

## 1.32.0

### Added

- `writes-on-server: true` for `change-component.yml` and `save-secrets.yml`:
  the jobs that write to your repository then run on your own servers and use
  no GitHub minutes. It is off by default, because it lets a server hold a
  token that can write there. See
  [Write to git from your own servers](docs/site/guides/panel.md#write-to-git-from-your-own-servers)
  (#129).

### Changed

Nothing.

### Fixed

- Changing an app from the panel and saving generated secrets failed when
  `quarantine.yaml` has no `core.source`, which is the usual case (#129).

### Do this by hand

- If you use `change.yml` or the `secrets` job, move their `uses:` lines to
  this release. With 1.31.0 they can't work.

## 1.31.0

### Added

- The panel can turn apps of the catalog on and off, and change their version.
  Each change goes through your own git repository. See
  [Change components](docs/site/guides/panel.md#change-components) (#127).
- Passwords that a deploy generates are saved in git by themselves,
  encrypted. Nobody has to copy them off the server any more. It needs one
  more job in your `deploy.yml` (#127).
- [`quarantine change`](docs/site/cli/change.md), the commands behind both
  (#127).
- `start_note` in a catalog entry: what someone must know before they turn
  the app on. The panel shows it (#127).

### Changed

- `quarantine deploy` refuses a run that an app started on GitHub, and not a
  person, unless the server is at the level `manage` and the commit is on
  `main`. Merges by an app, such as Renovate, deploy as before (#127).
- A deploy no longer stops when git already has exactly the secrets that the
  server generated (#127).
- The `panel` and `panel-agent` apps run 0.4.0 unless your manifest names
  another version (#127).

### Fixed

Nothing.

### Do this by hand

- In `deploy.yml`, add `saves-secrets: true` and the `secrets` job from
  [Deploy on every merge](docs/site/guides/organizations/start.md#deploy-on-every-merge).
  Without them everything works as before. That job runs on GitHub's own
  machines; for a private repository it uses your free minutes.
- With the panel, the first deploy generates one new secret,
  `PANEL_ENCRYPTION_KEY`. The `secrets` job commits it. Without that job,
  commit it as described in
  [Secrets](docs/site/guides/secrets.md).
- If your `manifest.yaml` sets a `version` for `panel` or `panel-agent`,
  change it to `0.4.0` or remove that line.
- To change apps from the panel, follow
  [Change components](docs/site/guides/panel.md#change-components).

## 1.30.0

### Added

- notify has a dashboard: what is broken, how much was sent, failed and
  read, with filters by customer, app, channel and type. On its new Activity
  page you send events that failed again or discard them, and look up what
  became of one person's notifications. See
  [Notifications](docs/site/guides/apps/notifications.md#the-dashboard-and-activity)
  (#123).
- Uptime Kuma can tell you when notify itself has a problem. See
  [how to add the check](docs/site/guides/apps/notifications.md#get-told-when-notify-has-a-problem)
  (#123).

### Changed

- notify is pinned at 0.8.0 (from 0.7.0). It keeps its data (#123).

### Fixed

Nothing.

### Do this by hand

- If your `manifest.yaml` sets a `version` for `notify`, change it to `0.8.0`
  or remove that line.
- After the update, open *Activity* in notify and press *Discard* on events
  that failed earlier. Under 0.7.0 a deleted account or withdrawn news didn't
  reach them, so press *Retry* only if you know that neither happened.
- Then add the check in Uptime Kuma. It stays red while a failed event is
  left.

## 1.29.0

### Added

- The panel can show people and their roles, and manage them where the
  server allows it: add, invite, remove, change roles, switch sign-up. Allow
  it with `quarantine panel access people`; every server starts at `view`.
  See [The panel](docs/site/guides/panel.md#what-the-panel-may-do-on-a-server).
- `access_note` in a catalog entry: a sentence the panel shows next to an
  app's roles, when a role alone is not enough.

### Changed

- The `panel` and `panel-agent` apps run 0.3.0 unless your manifest names
  another version. Older ones keep working, without people.

### Fixed

- `quarantine user invite` can email someone again after an invite code was
  shown on the screen, and someone who never got an invite. Before, Zitadel
  refused both.

### Do this by hand

Only on servers that have the panel's agent: run `quarantine panel install`
again, as root. It updates two systemd files. Your joined panels stay.

## 1.28.0

### Added

- The people of a customer can look after their own part of notify's admin
  page. They see only their own organization. The new role `notify:member`
  lets them past the login, and you add them to the customer on the page.
  See [Notifications](docs/site/guides/apps/notifications.md) (#114).
- A customer can be removed from notify's page, with everything it has
  there (#114).

### Changed

- notify is pinned at 0.7.0 (from 0.6.0). It keeps its data: customers,
  apps, accounts and what people chose stay as they are (#114).

### Fixed

- `quarantine user` commands that take an email address stop when two people
  have it, and show the user id and organization of each. Before,
  `quarantine user grant` took the first one, so the wrong person could get
  access (#114).

### Do this by hand

Nothing, unless your `manifest.yaml` sets a `version` for `notify`: then
change it to `0.7.0` or remove that line. If you still run notify 0.5.0, do
the steps of 1.26.0 first.

## 1.27.0

### Added

- The panel: a web page at `panel.<domain>` that shows every server of the
  organization as a live map. New apps `panel` and `panel-agent`, both off
  until you add them. It only looks; nothing can be changed from it. See
  [The panel](docs/site/guides/panel.md) (#116).
- `quarantine panel install`, `join`, `leave`, `list` and `access`: this
  server's side of it. See [quarantine panel](docs/site/cli/panel.md).
- `quarantine status --json`: every component of the environment, what the
  configuration wants, and what Docker has (#116).
- Settings `PANEL_ORG_TITLE` and `PANEL_ORG_LOGO_URL`.
- Optional catalog fields `title`, `summary` and `category` for your own
  apps in `catalog.org.yaml`: how the panel shows them.

### Changed

Nothing.

### Removed

Nothing.

### Fixed

Nothing.

### Do this by hand

Nothing, unless you want the panel: then follow
[Turn it on](docs/site/guides/panel.md#turn-it-on).

## 1.26.0

### Added

- One notify can serve several customers. A customer is an organization with
  its own apps, its own mail server and its own Expo account. They are added
  on notify's admin page. See
  [Notifications](docs/site/guides/apps/notifications.md) (#112).

### Changed

- notify is pinned at 0.6.0 (from 0.5.0). It can't take over the database of
  an older version and refuses to start on it (#112).
- Changing the key of notify's page stops the page and the worker first, so
  that no push is lost (#112).

### Removed

- The variables `NOTIFY_PUBLISHERS`, `NOTIFY_EXPO_ACCESS_TOKEN` and
  `NOTIFY_SMTP_*`, and the file `notify.sops.env`. Apps, mail accounts and
  Expo tokens are entered on the admin page only (#112).

### Fixed

Nothing.

### Do this by hand

Only if you run notify:

- Before each server's deploy, empty notify's database, and set notify up
  again afterwards. **Everything notify had is lost**, such as the bell's
  entries and what people chose. Follow
  [Move from 0.5.0](docs/site/guides/apps/notifications.md#move-from-050)
  step by step, and have the mail password and the Expo token at hand.
- Don't take this release while the nightly backup runs (02:30 to 02:45, or
  later while it still runs).
- In the same pull request as this upgrade: remove `NOTIFY_PUBLISHERS` from
  `environments/<env>/settings.env`, delete
  `environments/<env>/apps/notify.sops.env`, and if your `manifest.yaml` sets
  a `version` for `notify`, change it to `0.6.0`.

## 1.25.0

### Added

- notify has an admin page at `https://notify.<domain>`, behind a login. It
  says whether the bell, push and email work, and takes the mail account and
  the Expo token, so they no longer have to be in `notify.sops.env`. What is
  saved on the page wins over the variables. See
  [Open the admin page](docs/site/guides/apps/notifications.md#open-the-admin-page)
  (#110).

### Changed

- notify is pinned at 0.5.0 (from 0.4.0). It has two more containers,
  `notify-admin` and `oauth2-proxy-notify`, and its database changes at start
  (#110).
- notify may use 38 database connections (from 32) (#110).

### Fixed

Nothing.

### Do this by hand

Only if you run notify:

- Don't take this release while the nightly backup runs (02:30). notify's
  database change waits for the backup. Until then publishing fails after 10
  seconds, and the bell can fail too.
- Check that Postgres has room for 6 more connections, on every server. As
  root: `docker exec quarantine-postgres psql -U postgres -c 'show max_connections' -c 'select count(*) from pg_stat_activity'`.
- If your `manifest.yaml` sets a `version` for `notify`, change it to `0.5.0`
  in the same pull request as this upgrade. `notify-admin` can't start with
  an older one.
- Give the people who may use the page the role:
  `quarantine user grant <email> notify notify:admin`. Ask them to turn on a
  second factor.
- `quarantine start` adds two secrets to `secrets.sops.yaml`. Commit that file
  through a pull request, or the next deploy is refused.

## 1.24.0

### Added

- notify can send people one email a day with what they have not read.
  Nothing is sent until you save a mail account (`NOTIFY_SMTP_HOST` and the
  settings next to it) in `environments/<env>/apps/notify.sops.env`, and an
  app asks for the email. See
  [Send a daily email](docs/site/guides/apps/notifications.md#send-a-daily-email)
  (#108).

### Changed

- notify is pinned at 0.4.0 (from 0.3.0). Its database gets three new
  tables and a few new columns at start (#108).
- `notify-worker` gets notify's public address and the secret that signs
  the unsubscribe links, the same one `notify-api` has (#108).

### Fixed

Nothing.

### Do this by hand

Nothing, unless your `manifest.yaml` sets a `version` for `notify`. Then
change it to `0.4.0` in the same pull request as this upgrade.

## 1.23.0

### Added

- notify can send push notifications to phones, through Expo. Nothing is
  sent until you save an Expo access token as `NOTIFY_EXPO_ACCESS_TOKEN` in
  `environments/<env>/apps/notify.sops.env`, which only `notify-worker`
  reads. See
  [Send pushes to phones](docs/site/guides/apps/notifications.md#send-pushes-to-phones)
  (#106).

### Changed

- notify is pinned at 0.3.0 (from 0.1.0). Its database gets two new tables
  at start (#106).
- `notify-worker` is on the `edge` network too, so it can reach Expo.
  Nothing is routed to it (#106).

### Fixed

Nothing.

### Do this by hand

Nothing, unless your `manifest.yaml` sets a `version` for `notify`. Then
change it to `0.3.0` in the same pull request as this upgrade, so that both
notify containers move together and pushes can work.

## 1.22.0

### Added

- `deploy-app.yml` and `pr-sandbox-up.yml` have a new input,
  `package_token`, off by default. With `package_token: true`, an app's
  image build can install packages from GitHub Packages: it can read the
  job's GitHub token as the build secret `github_token`, which never lands
  in the image or the job log. See
  [Packages from GitHub Packages](docs/site/cli/app-deploy.md#packages-from-github-packages)
  (#104).

### Changed

Nothing.

### Fixed

Nothing.

### Do this by hand

Nothing.

## 1.21.0

### Added

- notify is in the catalog; nothing changes unless you add it. It gives
  your own apps an inbox per person with a live unread count:
  `quarantine app add notify` runs `notify-api` and `notify-worker`
  (`ghcr.io/quarantineal/notify`, pinned at 0.1.0) on the shared Postgres,
  with an OIDC client for checking publishers' tokens and the role
  `notify:publish`. An app publishes with its own machine user, mapped in
  `NOTIFY_PUBLISHERS` in `settings.env`, and its people read through the
  app's own host with a ForwardAuth label snippet. See
  [Notifications](docs/site/guides/apps/notifications.md) (#102).
- An override file can list the services it adds on purpose,
  `x-new-services: [<service>, ...]`; `quarantine check` no longer warns
  that they look like a typo. See
  [Overrides](docs/site/guides/organizations/overrides.md) (#101).

### Changed

- `renovate.json` is no longer one of the core's files: Renovate never ran
  on the core, and Dependabot watches its images. An organization's own
  `renovate.json` is kept (#100).

### Fixed

Nothing.

### Do this by hand

Nothing. To silence the "typo?" warning for a service your override adds
on purpose, add `x-new-services: [<service>]` at the top of that override.

## 1.20.1

### Changed

- `deploy-app.yml` with `create_release` tags the commit and publishes the
  release from the runner of the server it deployed to, not from GitHub's
  `ubuntu-latest`. An app deploy no longer uses GitHub Actions minutes, so
  a billing problem at GitHub cannot leave a deploy without its release
  (#98).

### Fixed

Nothing.

### Do this by hand

Nothing on the server. In workflows that call `deploy-app.yml`, change the
`uses:` line to `@v1.20.1`, or to its commit, to get the change above.

## 1.20.0

### Added

- `quarantine backup restore-db <database> <snapshot|latest>` puts one
  database back from the nightly backup, next to the one in use, as
  `<database>_restored`; `restore-db <database> --swap` then swaps it in
  and keeps the old one as `<database>_before_<time>`. See
  [One app's database](docs/site/guides/backups.md#one-apps-database) (#96).
- Point-in-time recovery for Postgres with pgBackRest, opt-in:
  `quarantine backup pitr-init <repository>` (S3, SFTP or a path on another
  disk) sends WAL off the server every minute and takes a base backup every
  night; `backup pitr-restore <time|latest>` puts every database back as it
  was at that second; `backup pitr-disable` switches it off. The image is
  built on the server from its own Postgres image plus Alpine's `pgbackrest`.
  See [Point-in-time recovery](docs/site/guides/point-in-time-recovery.md) (#96).
- `quarantine backup drill` restores the latest nightly dumps (and, with
  point-in-time recovery on, the latest base backup and its WAL) in
  throwaway containers and checks every database. It runs monthly;
  `backup status` warns when none has passed in 45 days, and
  `backup.drill_ping_url` is pinged when one passes. See
  [Test a restore](docs/site/guides/backups.md#test-a-restore) (#96).
- The metrics agent reports WAL archiving (`postgresql.archiver.archived`,
  `postgresql.archiver.failed`) and the size of `pg_wal` (#96).

### Changed

- The nightly backup keeps Postgres as one dump per database
  (`staging/postgres/<database>.dump`, `pg_dump -Fc`) plus the roles
  (`globals.sql`) instead of one `pg_dumpall`. PR previews' databases are
  left out. One database that cannot be dumped no longer stops the others;
  the backup still fails. Restoring every database changed: see
  [Postgres](docs/site/guides/backups.md#postgres). Backups taken before
  1.20.0 keep their `dumpall.sql` (#96).
- Postgres runs with `archive_mode=on`. Its `archive_command` does nothing
  until `backup pitr-init` switches point-in-time recovery on, and it has
  two new volumes, for the WAL spool and its socket (#96).
- `backup status` also reports point-in-time recovery (archiving on, WAL
  waiting to be sent, the last base backup) and the last passed drill (#96).

### Fixed

Nothing.

### Do this by hand

1. Postgres restarts once on the first `quarantine start` with this release
   (archive settings and new volumes). Take the update when a restart of a
   few seconds is acceptable.
2. Schedule the monthly drill on each server with a backup: run
   `quarantine backup init <its repository>` again (it keeps the repository
   and the nightly timer, and adds `quarantine-backup-drill`).
3. Take a backup in the new format, then check it restores:
   `quarantine backup run && quarantine backup drill`.
4. Optional, point-in-time recovery: choose an off-host repository and run
   `PITR_S3_KEY=<key id> PITR_S3_KEY_SECRET=<secret> quarantine backup pitr-init s3:<endpoint>/<bucket>/<environment>`
   (or `sftp:<user>@<host>:/<path>`). Commit the changed
   `secrets.sops.yaml` through a PR, then run
   `quarantine backup pitr-backup full` and `quarantine backup drill`.
5. Optional: set `backup.drill_ping_url` in
   `/opt/quarantine/quarantine.yaml` to a push monitor.

## 1.19.0

### Added

- `sandbox_db: own` in a `needs_db` app's catalog entry gives each PR
  preview an empty database of its own, `<app>_pr_<n>`, owned by the app's
  role: `quarantine sandbox up` creates it and sets `DATABASE_NAME_<APP>`
  for that preview only, `sandbox down` drops it. The app's compose file
  passes `${DATABASE_NAME_<APP>:-<app's database>}` on; `sandbox up`
  refuses a compose file that never mentions it, a `sandbox_db` other than
  `own`, and `sandbox_db` without `needs_db: true`. See
  [A database per preview](docs/site/cli/sandbox.md#a-database-per-preview) (#94).
- `quarantine sandbox gc` drops preview databases whose preview is gone,
  for example after a failed `sandbox down`. It keeps those of running
  previews and those `sandbox up` touched in the last hour
  (`QUARANTINE_SANDBOX_GC_MIN_AGE`). See [gc](docs/site/cli/sandbox.md#gc) (#94).

### Changed

- `quarantine start` refuses to give an app a database that is a PR
  preview's (marked by `sandbox up`), for example app `foo-pr-3` and
  preview 3 of app `foo`, which would both be `foo_pr_3` (#94).

### Fixed

Nothing.

### Do this by hand

Nothing. To give an app's previews their own database: add
`sandbox_db: own` to its catalog entry and
`DATABASE_NAME: ${DATABASE_NAME_<APP>:-<app's database>}` to its compose
file. Nothing runs `sandbox gc` for you: run it after a failed
`sandbox down`, or from a cron entry on the server.

## 1.18.0

### Added

- Limits for each app's Postgres role, set again on every
  `quarantine start`: at most 20 connections and 30 s per statement, changed
  for one app with `db_connection_limit` and `db_statement_timeout` in its
  catalog entry, or for all with `POSTGRES_APP_CONNECTION_LIMIT` and
  `POSTGRES_APP_STATEMENT_TIMEOUT`. Zitadel's role may hold
  `POSTGRES_ZITADEL_CONNECTION_LIMIT` (40) connections and has no statement
  timeout; n8n and listmonk keep no statement timeout, and listmonk may hold
  30. `start` warns when the limits add up to more than Postgres accepts. See
  [Database limits](docs/site/guides/apps/add-an-app.md#database-limits) (#91).
- Postgres settings in `defaults.env`, changeable in `settings.env`:
  `POSTGRES_MAX_CONNECTIONS` (100), `POSTGRES_SHARED_BUFFERS` (256MB),
  `POSTGRES_IDLE_IN_TRANSACTION_TIMEOUT` (60s) and
  `POSTGRES_MAX_SLOT_WAL_KEEP_SIZE` (2GB). `pg_stat_statements` is loaded
  (#91).
- `quarantine machine onboard <user> --grant <app> <role> --deliver-to <caller-app>`
  writes `MACHINE_CLIENT_ID_<USER>` and `MACHINE_CLIENT_SECRET_<USER>` into
  the caller's `environments/<env>/apps/<caller-app>.sops.env`, without
  printing the secret, and prints the commit to make. See
  [machine onboard](docs/site/cli/machine.md#deliver-the-credentials-to-an-app) (#92).
- `quarantine sandbox up` sets `QUARANTINE_PREVIEW` for a preview, so an
  app's compose file can load `apps/<app>${QUARANTINE_PREVIEW:+-preview}.env`
  and keep its previews away from its secrets. See
  [Keep secrets out of PR previews](docs/site/guides/secrets.md#keep-secrets-out-of-pr-previews) (#92).
- `rebuild_hint`, an optional input of `pr-sandbox-up.yml`: the first
  sentence under a ready preview, for apps that build previews only on
  request, such as `Comment /preview-web to build again.` (#91).
- A guide to live updates with Server-Sent Events through Traefik, with
  what was measured: Traefik's defaults neither buffer nor cut a stream
  over 10 minutes. See [Live updates (SSE)](docs/site/guides/apps/live-updates.md) (#92).

### Changed

- Only an app's own role (and the metrics agent's read-only role) may
  connect to the app's database: `PUBLIC` no longer has `CONNECT` on it
  (#91).
- The scaling design and the notify design and plan agree, under
  `docs/superpowers/` (#43, #89, #90).

### Fixed

- `catalog.yaml` no longer says the CLI injects `DATABASE_URL_<APP>`; it
  never did (#91).

### Do this by hand

1. Before the deploy, check that no app holds more connections than its
   new limit (20 unless its catalog entry says otherwise). On the server:

   ```bash
   docker exec quarantine-postgres psql -U postgres -c "SELECT usename, count(*) FROM pg_stat_activity WHERE usename IS NOT NULL GROUP BY 1 ORDER BY 2 DESC;"
   ```

   For an app of your own near or over its limit, set
   `db_connection_limit` in its `catalog.org.yaml` entry.
2. Deploy at a quiet time: Postgres restarts once to load its new settings,
   and every app and Zitadel lose the database for a few seconds.
3. If a person or a tool connects to an app's database with a role other
   than that app's own (for example over the VPN), it is now refused. Use
   the app's role, or the admin role.

## 1.17.1

### Changed

- Newer images, all patch or minor releases: Zitadel and its login v4.22.0
  to v4.23.2 (#83), Traefik v3.8.1 to v3.8.3 (#87), Portainer 2.45.5 to
  2.45.6 (#85), and the GitHub runner 2.339.0 to 2.339.1 (#86).
- Zitadel asks people who have a second factor for it before a required
  password change, not after. With Login V2, a link from an email (password
  reset, email check, invite, one-time code) returns to the app only when
  it is opened within an hour in the browser that asked for it; otherwise
  the step still completes and the person lands on the default redirect
  (#83).

### Fixed

- Security fixes in Zitadel 4.23, among them two high-severity account
  takeovers in Login V2 (GHSA-96c5-qgp8-vc5r, GHSA-p245-g2qx-8h8p), an
  organization domain claim that could rename users of every organization
  (GHSA-g7q4-vwjg-vxcq), and a password change without the second factor
  (GHSA-mprv-mpwx-9prc) (#83).
- Two security advisories in Traefik (GHSA-7vpc-68c2-vjw4,
  GHSA-h7j7-gm2j-mq6j) (#87).

### Do this by hand

1. After the deploy, check two settings in the Zitadel Console. Zitadel's
   new, safer defaults apply only to new instances, so an existing one keeps
   its old values:
   - Default settings > Domain settings: turn on "Organization Domain
     verification required (DNS or HTTP challenge)".
   - Default settings > Login Behavior and Security: turn off "Organization
     Registration allowed". This is the form for creating a new
     organization, not the Register form people use to sign up, which
     keeps working.
2. To take runner 2.339.1, run `quarantine start` on the server over SSH.
   A deploy does not recreate the GitHub runners.

## 1.17.0

### Added

- `zitadel_signup_extra_clients`, an optional catalog field: the app's
  other Zitadel clients, such as its phone app, whose sign-ups get the
  same roles as sign-ups from the web app. Each entry names a setting
  (`MYAPP_MOBILE_CLIENT_ID`) that holds the client ID in
  `environments/<env>/settings.env`, because each environment has its own
  Zitadel. An empty setting is skipped, a missing one gives a warning, and
  a value that can't be a client ID stops `quarantine start`. See
  [Sign-ups from a phone app](docs/site/guides/users/self-sign-up.md#sign-ups-from-a-phone-app) (#80).

### Changed

- Newer images, all patch or minor releases: Zitadel and its login v4.21.0
  to v4.22.0 (#70), Traefik v3.8.0 to v3.8.1 (#74), Portainer 2.45.4 to
  2.45.5 (#72), the GitHub runner 2.338.2 to 2.339.0 (#73), and the VPN
  gateway's HAProxy 3.2.28 to 3.2.29, a patch on the 3.2 LTS line (#81).
- An app without `zitadel_signup_extra_clients` keeps its sign-up action
  exactly as it was, so the upgrade does not rewrite it (#80).

### Fixed

- People who signed up from an app's phone app got none of the app's
  sign-up roles, because Zitadel saw a different client (#80).

### Do this by hand

Nothing, unless an app has a phone app (or another client) whose sign-ups
should get roles. Then:

1. Create the client in the Zitadel Console, inside the app's own project,
   and add its client ID to each environment's settings, for example
   `MYAPP_MOBILE_CLIENT_ID=403675568719003656` in
   `environments/<env>/settings.env`.
2. Add `zitadel_signup_extra_clients: ["MYAPP_MOBILE_CLIENT_ID"]` to the
   app's catalog entry.
3. If the app has its own Zitadel organization (`zitadel_org`), make the
   phone app ask for the scope `urn:zitadel:iam:org:id:<id>`.
4. After the deploy, sign up a test account from the phone app, check it
   with `quarantine user show <email>`, then remove it with
   `quarantine user remove <email>`.

The GitHub runners are not recreated by a deploy. To take runner 2.339.0,
run `quarantine start` on the server over SSH.

## 1.16.0

### Added

- `zitadel_signup_role_choices`, an optional catalog field: a short list
  of roles a person picks **one** of when they sign up from that app. The
  app starts the sign-up login with one extra scope,
  `urn:zitadel:iam:org:project:role:<role>`. The app's sign-up action
  grants that role only when it is the only role scope in the request and
  is on the list. Anything else (no choice, several, an admin or unlisted
  role, an edited link) gets `zitadel_signup_roles`. Admin roles (`*:admin`,
  `*:admin_*`, `*:admin-*`) can never be listed. See
  [Self sign-up](docs/site/guides/users/self-sign-up.md#roles-a-new-account-gets)
  and the design in
  `docs/superpowers/specs/2026-12-20-signup-role-choices-design.md`
  (#77, #78).

### Changed

- Nothing. An app without `zitadel_signup_role_choices` keeps its sign-up
  action exactly as it was, so the upgrade does not rewrite it.

### Fixed

Nothing.

### Do this by hand

Nothing, unless an app should offer a choice. Then:

1. Add the roles to the app's `zitadel_roles`, list the choices in
   `zitadel_signup_role_choices` (at least two, no admin roles), and keep a
   default in `zitadel_signup_roles`.
2. Make the app add the one role scope to its sign-up login (`prompt=create`)
   only. An app behind oauth2-proxy can't, because oauth2-proxy sends the
   same scopes every time.
3. After the deploy, sign up a test account with each choice and check it
   with `quarantine user show <email>`, then remove it with
   `quarantine user remove <email>`.

If `quarantine start` stops with "zitadel_signup_role_choices for '<app>'
...", fix the list the message names.

## 1.15.0

### Added

- Listmonk, a shared catalog app for newsletters and campaigns at
  `campaigns.${DOMAIN}`, sent through an SMTP relay such as Amazon SES.
  Native OIDC with one role, `listmonk:access`; its own database. Setup
  steps are in `apps/third-party/listmonk/SETUP.md` (#59).
- `quarantine sandbox down` deletes a preview's files from Garage. For an
  app with `needs_bucket: true`, everything under `pr-<n>-<app>/` in the
  app's bucket goes, with the app's own key, after the containers and the
  redirect. The bucket and the app's own files stay (#67).
- The Garage guide's section 5, "Organize an app's files": one bucket per
  app, one prefix per deployment, files under the record that owns them,
  ids only in keys, private by default (#66).

### Changed

- Zitadel and its login are now v4.21.0 (from v4.16.1). It is built with
  Go 1.26, which is stricter about outbound TLS (SMTP, identity providers,
  Actions targets) and URLs with stray colons (#35).
- ClickHouse is now 25.12.11.4 (from 25.12.5), a patch release (#38).
- The PR sandbox docs describe the preview comment as it works since
  1.10.2: one comment, edited from building to ready or failed, then
  removed (#49).

### Fixed

- A closed pull request's preview left its uploaded files in the app's
  bucket (#67).

### Do this by hand

Nothing. The next deploy upgrades Zitadel, which migrates its database on
start, and recreates the SigNoz containers that use ClickHouse. If sign-in
mail stops after it, check Zitadel's SMTP settings against the Go 1.26
TLS change above.

## 1.14.0

### Added

- Container and Postgres metrics. Where `observability: true`, a small
  second collector (`quarantine-signoz-metrics-agent`) reports every
  container's CPU, memory against its limit, disk and network I/O,
  restarts and uptime, and Postgres's own statistics (connections,
  commits and rollbacks, cache hits, deadlocks, locks, size per database).
  It reads Docker through `quarantine-docker-socket-proxy`, which only
  answers the few read requests it needs, and Postgres as the read-only
  role `quarantine_monitor`. See
  [Container and database metrics](docs/site/architecture.md#container-and-database-metrics) (#64).

### Changed

- The collector (`quarantine-signoz-ingester`) drops data before it runs
  out of memory, and labels data that has no `host.name` or
  `deployment.environment` with the server's domain and environment.
  See [Collector safeguards](docs/site/architecture.md#collector-safeguards) (#64).
- The observability stack is nine containers and about 1.6 GB of RAM (#64).
- The generated `.env` has a new line, `POSTGRES_MONITOR_PASSWORD`, derived
  from the Postgres admin password. Do not set it yourself (#64).
- `zitadel_signup_roles` also gives the roles to people whose account is
  created by their first sign-in with an identity provider (Google, Apple,
  ...), not only to those who use the Register form (#63).

### Fixed

- People who signed up through an identity provider got none of an app's
  sign-up roles, so apps that require one refused them (#63).

### Do this by hand

Nothing. The next deploy creates the `quarantine_monitor` role, starts the
two new containers and adds each app's sign-up action to Zitadel's External
Authentication flow.

## 1.13.0

### Added

- Host metrics. Where `observability: true`, the collector reports the
  server itself every minute: CPU and load, memory, disk I/O, filesystem use
  per mount point (also as a share, for alerts), network and paging. SigNoz
  shows them under Infrastructure, Hosts, with `host.name` set to the
  server's domain. See
  [Host metrics](docs/site/architecture.md#host-metrics) (#61).
- Traefik's logs in SigNoz. A new manifest key, `traefik_logs: true`, sends
  Traefik's own log and its access log (one line per request) to the
  collector, where the manifest also has `observability: true`. The
  collector hides tokens in the path, query strings and the visitor's
  address in those lines. With it on, `docker logs quarantine-traefik` no
  longer shows them: Traefik sends each log to one place. Off by default.
  See [Traefik's logs](docs/site/architecture.md#traefiks-logs) (#60).

### Changed

- The collector (`quarantine-signoz-ingester`) mounts the host's `/`
  read-only at `/hostfs`, for the host metrics. It runs as uid 10001, so
  files only root may read (keys, `quarantine.yaml`, Docker volumes) stay
  closed to it (#61).
- The generated `.env` has a new line, `TRAEFIK_OTLP_LOGS`, written from the
  manifest like `TRAEFIK_TRACING`. Do not set it yourself (#60).

### Fixed

Nothing.

### Do this by hand

Nothing. The next deploy recreates the collector with the host metrics.
To send Traefik's logs to SigNoz, add `traefik_logs: true` to
`environments/<env>/manifest.yaml` next to `observability: true`.

## 1.12.2

### Changed

- VPN: `full` profiles no longer reach the network the server sits on, or
  any other private network (`10.0.0.0/8`, `172.16.0.0/12`,
  `192.168.0.0/16`, `100.64.0.0/10`). Before, only `internet-only`
  profiles were kept out; on a server at home a `full` profile reached the
  whole home network. `full` still gets the internet, the services in
  `VPN_SERVICES` and the organization's websites. See
  [VPN](docs/site/guides/vpn.md).

### Fixed

- Nothing.

### Do this by hand

Nothing. The next deploy (`quarantine start`) loads the new rules. Anyone
who used a `full` profile to reach machines on the server's network loses
that access.

## 1.12.1

### Added

- The VPN web page is ready to use. `vpn-ui` 0.1.1 is published, and its
  image `ghcr.io/quarantineal/vpn-ui` is public, so a server pulls it
  without a GitHub login. It shows the VPN's status and who is connected
  now, makes a profile (shown once, as a QR code, a file and copyable
  text, with setup steps) and revokes one. It follows the browser's light
  or dark setting. Add it with `quarantine app add vpn-ui`. See
  [VPN](docs/site/guides/vpn.md#the-web-page).
- A `vpn` page in the CLI reference, and the VPN on the docs start page
  and in the README.

### Changed

- `quarantine app add vpn-ui` without `--version` installs 0.1.1 (it was
  0.1.0, which was never usable from the catalog because its image was not
  published).

### Fixed

- With `vpn: true` and an environment's own `compose.yaml`, `quarantine
  check` and `start` now refuse while the
  `infra/vpn/vpn-gateway/compose.yaml` line is missing or still commented,
  and name the line. Before, `full` profiles quietly reached none of the
  internal services.

### Do this by hand

Nothing. If `check` now refuses with the gateway message, uncomment that
line in `environments/<env>/compose.yaml`.

## 1.12.0

### Added

- A WireGuard VPN, off unless `vpn: true` is in the manifest. `quarantine
  vpn add <name> --full|--internet-only`, `remove`, `list [--json]`, `up`
  and `down` manage it. A `full` profile reaches the internet, the internal
  services in `VPN_SERVICES` (Postgres and Garage's admin API by default),
  the organization's websites and the network the server sits on; an
  `internet-only` profile reaches the internet and the websites only.
  Nothing on the server itself is reachable over it. Settings: `VPN_PORT`,
  `VPN_SUBNET`, `VPN_DNS`, `VPN_ENDPOINT`, `VPN_SERVICES`,
  `VPN_GATEWAY_SUBNET`, `VPN_GATEWAY_IP`. With `vpn: true`, `quarantine
  backup` also saves `/opt/quarantine/vpn` (the server key and the profile
  list). It needs Docker's default `iptables` firewall backend. See
  [VPN](docs/site/guides/vpn.md).
- `vpn-ui` in the catalog: a web page at `vpn.<domain>` to list, add and
  remove profiles. It needs `vpn: true`. Its image,
  `ghcr.io/quarantineal/vpn-ui`, is not published yet, so don't add the app
  until a vpn-ui release says so.

### Changed

Nothing.

### Fixed

Nothing.

### Do this by hand

Nothing, unless you turn the VPN on (`vpn: true`). Then, once per server,
as root on that server:

```bash
quarantine vpn install
ufw allow 51820/udp   # only if ufw is on; use your VPN_PORT
```

Until `install` has run, `quarantine start` refuses with `vpn: true`. If the
server already has another WireGuard on port 51820, set a different
`VPN_PORT` first. If the environment has its own `compose.yaml`, also
uncomment its `infra/vpn/vpn-gateway/compose.yaml` line.

## 1.11.0

### Added

- `zitadel_org: <Name>` in a catalog entry keeps that app in its own Zitadel
  organization: `quarantine start` creates the organization and puts the
  app's project, application, roles and sign-up action there. Zitadel
  brands the login page per organization and creates people who sign up in
  the organization the login request names, so this is how an app gets its
  own login look and its own users. Every OIDC app now also gets
  `ZITADEL_ORG_ID_<APP>` (the organization its project is in); an app with
  `zitadel_org` sends `urn:zitadel:iam:org:id:<that id>` in its login
  request. See [Add OIDC to an app](docs/site/guides/apps/add-oidc.md).

### Changed

Nothing.

### Fixed

Nothing.

### Do this by hand

Nothing, unless you set `zitadel_org` on an app that is already running.
The next `quarantine start` then moves it: it gets a new client id and
secret (everyone signs in to it again), and its role grants and old sign-up
action stay behind in the platform's organization. Afterwards:

- Grant roles again: `quarantine user grant <email> <app> <role>`.
- In the Console, under the platform's organization, delete the app's old
  project and the action `signupRoles_<app>` (Actions).

## 1.10.2

### Changed

- A pull request's preview comment now shows the preview's state and is
  edited in place as it changes: building (with a link to the logs), then
  ready (a table with the link, the commit and the time) or failed (with a
  link to the logs), and removed once the pull request closes, so it never
  points at a preview that is gone. It is still one comment per pull
  request; existing comments are edited, not duplicated. A caller that
  doesn't grant `pull-requests: write` still gets its preview and its
  teardown, only without the comment.

### Fixed

- For an app with `needs_oidc: true`, the preview comment read
  `Preview: {"changeDate":"..."}https://pr-<n>-<app>...`: Zitadel's reply
  to adding the preview's redirect URI was printed where `quarantine
  sandbox up` prints the preview URL. The reply is now discarded, and
  `pr-sandbox-up.yml` takes only the URL from the command's output.

### Do this by hand

Nothing.

## 1.10.1

### Changed

- Nothing.

### Fixed

- An OIDC app created before the platform gave apps the refresh-token
  grant could not refresh its sessions: Zitadel refused with "grant_type
  refresh_token not allowed", and once the id_token expired (12 hours)
  the app rejected the person until they signed in again. `quarantine
  start` now adds the grant to every existing app that lacks it, and
  leaves the app's other grant types as they are.

### Do this by hand

Nothing. The next deploy adds the grant where it is missing; its log says
"allowed refresh tokens on Zitadel application" for each app it changed.

## 1.10.0

### Added

- `quarantine core update` works in a repository that pins the core
  (`core:` in `quarantine.yaml`). On a new branch it changes
  `core.version` and `core.commit`, moves the platform's `uses:` and
  `git clone --branch` lines in `.github/workflows` to the same release,
  and prints the "Do this by hand" notes of the releases in between. Run
  it from your clone of the platform; see
  [core update](docs/site/cli/core.md#in-a-pinned-repository).
- `scripts/release.sh prepare|publish` for maintainers of the core
  ([docs/releasing.md](docs/releasing.md)).

### Changed

- Newer images, all patch or minor releases: Traefik 3.7.9 to 3.8.0,
  Postgres 17.10 to 17.12, oauth2-proxy 7.15.3 to 7.15.6 (n8n and Uptime
  Kuma), the SigNoz collector 0.144.17 to 0.144.19, Portainer 2.44.0 to
  2.45.4. Each container is recreated by the next deploy.
- Dependabot opens update pull requests for these images, one per image.
  It skips major versions of Postgres and ClickHouse.

### Fixed

Nothing.

### Do this by hand

Nothing.

## 1.9.0

### Added

- `quarantine host setup` keeps a server's disk from filling up. It caps
  each container's log at 3 files of 10 MB (in `/etc/docker/daemon.json`,
  so app deploys and previews are covered too), caps the system journal at
  500 MB, and schedules `quarantine host prune` every night. It switches on
  Docker's live-restore first, so the one Docker restart it needs keeps
  every container running. It checks the new settings with
  `dockerd --validate`, waits for no deploy or image build, and puts the old
  settings back if Docker does not restart. Safe to run again.
- `quarantine host prune` removes unused images built more than 3 days ago
  and build cache older than 3 days. It keeps the images the nightly backup
  runs and never touches volumes.

### Changed

- The backup's restic and SQLite image pins moved from
  `provisioners/backup.sh` to `lib/versions.sh`.
  `QUARANTINE_RESTIC_IMAGE` and `QUARANTINE_SQLITE_IMAGE` still override
  them.

### Fixed

Nothing.

### Do this by hand

- After the release is on a server, run this once on it, as root, at a quiet
  time when no deploy or CI job is running. While Docker restarts, Traefik
  answers 404 for about 10 seconds; the apps keep running.

  ```bash
  quarantine host setup
  ```

  It lists the running containers that do not have the log cap yet. Each
  gets it the next time it is created (a deploy that changes it, or
  `docker compose up -d --force-recreate <service>` at a quiet time).

## 1.8.0

### Added

- The pinned layout. Your repository can hold only your own files and pin
  one platform release in `quarantine.yaml` (`core.version`, `core.commit`,
  optional `core.source`). Servers keep releases under
  `/opt/quarantine/core/<version>`, with `core/current` pointing at the one
  in use, and your repository at `/opt/quarantine/org` (`org:` in the
  server config). See "Pin a platform release" in the organization guides.
  The fork layout (`repo:`) keeps working until 2.0.0.
- `quarantine deploy [--ref <sha>]`. In the pinned layout it fast-forwards
  your repository, fetches the pinned release (refusing a tag that does not
  point at the pinned commit), runs that release's `check` and `start`, and
  only then switches `core/current`. Before the `check`, it runs that
  release's `scripts/install-deps.sh`, so `sops`, `yq` and `age` are at
  the versions it pins. If `start` fails, it puts your repository back and
  starts the previous release, or the same release again when only your
  repository changed. If your repository cannot be put back, it starts
  nothing and says which commits to fix. In the fork layout it is
  `quarantine upgrade` and takes no options.
- `quarantine app deploy <app> --ref <sha>` starts one app at a new build,
  with `--wait`, `--health-url` and `--tenants`.
- `quarantine sandbox up <app> <pr> --ref <sha>` and
  `quarantine sandbox down <app> <pr>` start and remove a pull request's
  preview.
- `quarantine migrate-to-pinned [--ref <sha>]` moves a server from the fork
  layout to the pinned layout once. Running it again is safe.
- `install.sh --org <url>` (or `QUARANTINE_ORG_URL`) sets up a new server
  in the pinned layout.
- Reusable workflows in this repository, for organizations to call:
  `deploy-platform.yml`, `deploy-app.yml`, `pr-sandbox-up.yml` and
  `pr-sandbox-down.yml`. They run the `quarantine` command of the release
  the server runs.

### Changed

- `quarantine upgrade` on a server with `org:` in its config stops with
  `this server uses the pinned layout; use 'quarantine deploy'`, unless it
  runs from your repository's own copy of the platform (the old
  `deploy.yml` on a migrated server).
- `quarantine init` writes `org:` instead of `repo:` when your repository is
  not the folder the CLI is in, and uses `org:` from an existing server
  config (as `install.sh --org` writes it). In that case a new environment
  gets no `compose.yaml`: `quarantine start` generates the compose file.
- The container watchdog's systemd service runs the watchdog of
  `/opt/quarantine/core/current` when there is one, else the one in
  `/opt/quarantine/repo`, and reads your repository's path from the server
  config.

### Fixed

Nothing.

### Do this by hand

Nothing, to keep a server on the fork layout working: `deploy.yml` and
`quarantine upgrade` behave as before.

`quarantine deploy --ref`, `quarantine app deploy`, `quarantine sandbox` and
the reusable workflows need a server on 1.8.0 or newer, because the
workflows call the server's own `quarantine`. Take this release on every
server before an app or your `deploy.yml` uses them.

To move to the pinned layout (optional), for each server, dev first:

1. Delete `environments/<env>/compose.yaml` in your repository, if it is
   still there, and deploy.
2. Add the pin to `quarantine.yaml` in your repository and merge it. The
   commit is the first word of:

   ```bash
   git ls-remote https://github.com/QuarantineAl/platform.git 'refs/tags/v1.8.0^{}'
   ```

   ```yaml
   core:
     version: 1.8.0
     commit: <that commit>
   ```

3. Make sure the server's checkout has the pin: the merge deploys dev
   only. For prod, from your laptop (with your repository after `-R`):

   ```bash
   gh workflow run deploy.yml -R QualiSoft/platform -f environment=prod
   ```

4. On the server, as root:

   ```bash
   quarantine migrate-to-pinned
   readlink /usr/local/bin/quarantine
   ```

   The second line should print
   `/opt/quarantine/core/current/bin/quarantine`.
5. If the server runs the container watchdog timer, link it again. First
   look at the links:

   ```bash
   ls -l /etc/systemd/system/quarantine-container-watchdog.* \
         /etc/systemd/system/timers.target.wants/quarantine-container-watchdog.timer
   ```

   If that lists nothing, skip this step. `systemctl enable` does not
   replace an existing `timers.target.wants` link, so if that link points
   into `/opt/quarantine/repo`, remove it first (the `rm` line below);
   otherwise leave the `rm` line out:

   ```bash
   ln -sfn /opt/quarantine/core/current/infra/ci/github-runner/quarantine-container-watchdog.service /etc/systemd/system/
   ln -sfn /opt/quarantine/core/current/infra/ci/github-runner/quarantine-container-watchdog.timer /etc/systemd/system/
   systemctl daemon-reload
   rm /etc/systemd/system/timers.target.wants/quarantine-container-watchdog.timer
   systemctl enable quarantine-container-watchdog.timer
   systemctl restart quarantine-container-watchdog.timer
   ```

Until you switch `deploy.yml` to `deploy-platform.yml`, a merge still runs
`quarantine upgrade` with your repository's own copy of the platform and
ignores the pin, so do not change the pin before that. Once every server is
moved, switch `deploy.yml`, move your apps to the platform's workflows, and
then remove the platform's files from your repository; the
`quarantine migrate-to-pinned` page lists the steps.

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
