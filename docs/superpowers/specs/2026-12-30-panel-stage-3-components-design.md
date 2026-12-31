# Panel stage 3: components

Date: 2026-12-30. Status: being built, on the owner's word.
Part of [the panel's design](2026-12-30-panel-design.md); its rules apply here
too. It changes that design in [how a change gets into
git](#how-the-change-gets-into-git): the panel never writes there, and
generated secrets are saved by a workflow instead of the panel.

## Why

Turning on an app today takes a branch, a pull request, a merge and a deploy.
Then someone copies the secrets the server generated, opens a second pull
request, and puts the server's copy back. Until that is done, every later
deploy refuses to run. Our own repository has about 30 such "commit the
generated secrets" changes since October 2026.

After this stage it is one button, and the secrets save themselves. They do
so for every deploy that runs on GitHub, also one nobody started from the
page.

## What you can do

For the server chosen at the top:

- Turn an app from the catalog on or off.
- Change an app's version, or go back to the platform's default.
- Follow the change step by step, and see why it failed.
- Try again, or undo it.
- On prod: see everything a deploy would bring, before it starts.
- See all of it in the history.

```text
┌ Uptime Kuma ──────────────────── ✕ ┐   ┌ Uptime Kuma ──────────────────── ✕ ┐
│ ○ Off                              │   │ ◌ Turning on                       │
│ Checks that your sites are up.     │   │                                    │
│                                    │   │ ✓ dev agrees                       │
│ Uses       Zitadel                 │   │ ✓ Saved in git                     │
│ Address    status.dev.qualisoft…   │   │ ◌ Deploying               1 min    │
│ Version    2.4.0, the default      │   │ ○ Saving new secrets               │
│                                    │   │                                    │
│ Memory on dev: 61% used            │   │ See it on GitHub ↗                 │
│                                    │   │                                    │
│ [ Turn on ]                        │   │                                    │
└────────────────────────────────────┘   └────────────────────────────────────┘
```

When it runs, the page offers the next step: "Nobody has a role in it yet.
Choose who may open it", which leads to People.

## Not in this stage

- Settings and secrets of an app. An app that can't start without one says
  so and stays off (stage 4).
- SigNoz, the VPN and machine users (stage 4).
- New platform releases. They change a workflow file, and stay a laptop
  command. The page says when one is available.
- Adding an app that is not in the catalog.
- Deleting an app's data. Turning off keeps it, and the page says so.
- Your own apps. Each app's own deploy adds it and sets its version, so one
  turned off here would come back by itself. The page shows them and says so.

## How the change gets into git

The first design let the panel write to the repository and open pull
requests. That is too much. Whoever can write there decides what runs as
root on the servers, and GitHub's free plan can't protect the main branch of
a private repository. One stolen key of the panel would be worth every
server, whatever `quarantine panel access` says.

So the panel gets no right to write, only to start workflows:

```text
 page ─ panel ── "turn on uptime-kuma on dev" ──► GitHub: change.yml

   1  on dev               does this server allow it? is it possible?
   2  on GitHub's machine  change one entry in the manifest, check it,
                           commit it to main
   3  on dev               quarantine deploy, as today
   4  on GitHub's machine  commit the secrets the deploy generated, if any
```

| Way | For | Against |
|---|---|---|
| The panel writes to git itself (first design) | a pull request for each change | its key could change anything on every server |
| A server writes to git | needs no GitHub machine | see below: dev could get at prod |
| **A workflow writes, the panel only starts it** (chosen) | the panel can ask only for what the workflow offers; secrets are saved for every deploy | no pull request; uses a few of GitHub's minutes |

**Why GitHub's own machines for steps 2 and 4.** They hold a token that can
write to the repository. Every server has a key that lets it register
runners, under any name. A broken-into dev could call itself prod, receive
the job, and with it the token. A job for `ubuntu-latest` goes to GitHub's
own machines. People report that this holds since 2025 even when a server
takes that name, but GitHub does not document it.
A change uses one or two of the 2,000 free minutes a month. When they run
out, changes from the page wait for the next month or for a paid plan;
the CLI keeps working.

**Or on our own servers (owner's decision, 31 December).** GitHub's machines
were blocked by billing, so the workflows got `writes-on-server`, and our
repository uses it. It is off by default. The cost is the one described above:
whoever breaks into dev could write to the repository.

**No pull request.** The workflow runs `quarantine check` on the change
before it commits, and changes only that one entry. A person would have
nothing to review: they just pressed the button. The commit names the change,
such as `Turn on uptime-kuma on dev`. It names no person, because git keeps
that forever; the panel's history has it for 12 months.

## Rules

Checked on the server, in step 1. The panel checks them too, to explain them.

1. The server's level is `manage`. It is set only there, with
   `quarantine panel access manage`. Every server starts at `view`.
2. The app is in the platform's catalog, and the version is a plain tag whose
   image exists.
3. These can't be turned off here: Traefik, Postgres, Zitadel, the runner
   (deploys go through it), Garage while an app needs a bucket, the panel and
   its agents, and your own apps.
4. A request older than 15 minutes is dropped. Otherwise a runner that was
   off for a day would come back and carry out yesterday's click.
5. One change at a time per server.

And after that:

6. Step 2 writes only `environments/<env>/manifest.yaml`. Step 4 writes only
   `environments/<env>/secrets.sops.yaml`, and only when every value is
   encrypted, the keys it is encrypted for are the same, nothing that git
   has is missing, and no value that git has changes: a server only adds.
   What comes from the server is read as data,
   never run.
7. Prod needs `prod` typed. The page first lists everything merged since
   prod's last deploy, because a deploy brings all of it. If main moved after
   the list was shown, the change stops and the list is shown again.
8. `quarantine deploy` itself refuses a deploy that an app started on GitHub,
   and not a person, unless the server is at `manage` and the commit is on
   main. Otherwise the panel's key could deploy a server that is at `view`, or
   an unmerged branch. It looks at who started this run, also when an old run
   is repeated. An app that merges a pull request deploys like anyone who does.

What a stolen panel key could still do: turn apps on and off on servers at
`manage`, deploy what is already merged there, stop, repeat or delete workflow
runs, and read their logs. The typed `prod` is the page's, so it would not
stop a thief. It could not change files or read secrets.

## Turning on and off

- **Before turning on**, the page shows what the app uses, its address and
  the memory in use. Some apps need something from you at once: Portainer
  lets the first visitor choose its admin password. A new optional catalog
  field, `start_note`, says that before you press the button.
- **Turning off** lists what depends on the app, and needs its name typed
  when others use it or on prod. People can't open it any more; data, login
  setup and secrets stay. Turning it on again finds them, and starts with the
  platform's default version.
- **A new version** can change the app's data for good. The page warns that
  going back to an older one may not work, and that a backup comes first.
- **Turning on is not tested by us.** "Running" means its containers are
  healthy, as on the map.

## When something goes wrong

| What | What the page shows |
|---|---|
| The server says no | why, and that nothing was changed |
| No runner picks it up | "Waiting for dev's runner", with Cancel. After 15 minutes it is dropped |
| The check fails | what it said. Nothing was saved |
| The deploy fails | the last lines of its log, and **Undo** and **Try again**. `quarantine deploy` already puts the server back to how it was, but git still has the change, so the next deploy would fail too |
| Saving secrets fails | the app runs, but the server can't deploy again before this is done. **Try again** repeats only this step |
| Someone else merges meanwhile | the change goes on top of theirs. One deploy may carry both |
| The panel restarts | nothing: the work is on GitHub, and the panel picks it up again |
| GitHub is down | the map and people work; changes wait |

Undo is another change, with the same steps.

## Secrets after every deploy

The deploy workflow hands over the server's secrets file when it differs from
git, also after a failed deploy: the server may have generated secrets before
it failed. A second workflow, `save-secrets.yml`, commits it. When nothing
was generated, it does not run.

The server is not touched for that. Its copy stays as it is, and the next
deploy sees that git has the same content and moves on. So the server's
commit always means "this is deployed". When git has something different, the
deploy stops and says so, as today.

A failed deploy puts the server back to the commit before. The secrets file is
kept through that: an app that already runs must never get new passwords.

A push made by a workflow starts no other workflow, so this can't go round in
circles.

## Connecting GitHub

Once per organization, by an owner of its GitHub organization:

1. **On a laptop:** add the new `change.yml` to your platform repository, and
   a job to `deploy.yml` that saves secrets. The guide has both to copy.
2. **In the panel:** press "Connect GitHub". GitHub shows what will be
   created: an app that belongs to you, with **Actions: write** and nothing
   else that can write. Install it on the platform repository only.
3. **On each server you want to change from the page:**
   `quarantine panel access manage`.

The app's key is stored encrypted in the panel's database, and never shown.
Without the connection everything from stages 1 and 2 works, and components
keep showing the CLI command.

A repository whose main branch is protected must allow GitHub Actions to push
to it. The page says so when a push is refused.

## What gets built

| Where | What |
|---|---|
| core | two reusable workflows, `change-component.yml` and `save-secrets.yml`; `quarantine change`, the commands they run; the new rules in `quarantine deploy`; what a deploy would bring, for the page; default versions and locks in the status; `start_note`; docs |
| panel | the GitHub connection, the buttons and steps on a component, the prod list, history of components |
| agent | nothing new: it already carries operations |

Order: first saving secrets after every deploy, which helps without the panel
too and can be released alone. Then the workflow and the server's check, then
the page. Dev first; prod with the owner's OK.

## Done when

- on dev, an app that generates secrets is turned on from the page, opens
  with a login, is turned off and on again with its data still there, and
  nobody touched git or SSH;
- the deploy after that runs without a manual step;
- a version is changed and put back;
- a change that breaks the deploy is shown with its reason, and undone from
  the page;
- a server at `view` or `people` refuses, also when the workflow is started
  directly on GitHub with the panel's key;
- the panel's key can't write a file to the repository;
- restarting the panel in the middle of a change loses nothing;
- no secret is in a log, in the panel's database or in the browser.

## To find out while planning

- Whether a failed deploy still hands its result to the job that saves secrets.
  Yes, tried on 30 December.
- Whether GitHub's machines run for our repository. No, on 30 December they
  were still blocked by a payment or a spending limit. The owner clears that.

## Calls made while writing (the owner can overrule any)

- The panel can't write to the repository, and there is no pull request. This
  replaces the approved first design.
- Turning apps on and off needs `manage`, not `people`.
- The panel can't turn off itself or its agents.
- The admin role `panel:admin` covers this too; there is no second role.
- A failed change is not undone by itself. Someone decides.
- Your own apps are left out.
- A second waiting deploy replaces the first, as today. The newer one brings
  both.
