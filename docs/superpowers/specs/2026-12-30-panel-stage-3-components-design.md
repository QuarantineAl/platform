# Panel stage 3: components

Date: 2026-12-30. Status: waiting for the owner's approval. Nothing is built.
Part of [the panel's design](2026-12-30-panel-design.md); its rules apply here
too. It changes that design in one place: [how the change gets into
git](#how-the-change-gets-into-git).

## Why

Turning on an app today takes a branch, a pull request, a merge and a deploy.
Then someone copies the secrets the server generated, opens a second pull
request, and puts the server's copy back. Until that is done, every later
deploy refuses to run. Our own repository has about 30 such "commit the
generated secrets" changes since October 2026.

After this stage it is one button, and the secrets save themselves. They do
so for every deploy, also one started from a laptop.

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
- The version of your own apps. Their entry says `dev` or `prod`, and their
  own deploys move it. The page shows it and does not change it.

## How the change gets into git

The first design let the panel write to the repository and open pull
requests. That is too much. Whoever can write there decides what runs as
root on the servers, and GitHub's free plan can't protect the main branch of
a private repository. One stolen key of the panel would be worth every
server, whatever `quarantine panel access` says.

So the panel gets no right to write, only to start workflows:

```text
 page ─ panel ── "turn on uptime-kuma on dev" ──► GitHub: change.yml
                                                    │
   1  on dev's runner      does this server allow it? is it possible?
   2  on the panel's own   change one entry in the manifest, check it,
      server's runner      commit it to main
   3  on dev's runner      quarantine deploy, as today
   4  on the panel's own   commit the secrets the deploy generated
      server's runner
   5  on dev's runner      take that commit, so the server is in step
```

| Way | For | Against |
|---|---|---|
| The panel writes to git itself (first design) | a pull request for each change | its key could change anything on every server |
| The server writes to git | no GitHub connection needed | dev would hold a key that changes prod's files too |
| **A workflow writes, the panel only starts it** (chosen) | the panel can ask only for what the workflow offers; secrets are saved for every deploy | no pull request; one more workflow file in each organization's repository |

**No pull request.** The workflow runs `quarantine check` on the change
before it commits, and changes only that one entry. A person would have
nothing to review: they just pressed the button. The commit names the change,
such as `Turn on uptime-kuma on dev (panel change 7f3a)`. It names no person,
because git keeps that forever; the panel's history has it for 12 months.

**The write token** exists only during steps 2 and 4, and only on the server
the panel runs on, which is prod where there is a prod. Dev never gets it,
so dev still can't change prod.

## Rules

Checked on the server, in step 1. The panel checks them too, to explain them.

1. The server's level is `manage`. It is set only there, with
   `quarantine panel access manage`. Every server starts at `view`.
2. The app is in the catalog, and the version is a plain tag whose image
   exists.
3. These can't be turned off here: Traefik, Postgres, Zitadel, the runner
   (deploys go through it), Garage while an app needs a bucket, and the panel
   and its agents.
4. A request older than 15 minutes is dropped. Otherwise a runner that was
   off for a day would come back and carry out yesterday's click.
5. One change at a time per server.

And in the workflows:

6. Step 2 writes only `environments/<env>/manifest.yaml`. Step 4 writes only
   that environment's secrets files and `.sops.yaml`, and only when they are
   encrypted. What comes from the server is read as data, never run.
7. Prod needs `prod` typed. The page first lists everything merged since
   prod's last deploy, because a deploy brings all of it. If main moved after
   the list was shown, the change stops and the list is shown again.
8. The normal deploy workflow also asks for `manage` when an app such as the
   panel started it and not a person. Otherwise the panel could deploy a
   server that is at `view`.

What a stolen panel key could still do: turn apps on and off on servers at
`manage`, deploy what is already merged there, and stop or repeat workflow
runs. It could not change files or read secrets.

## Turning on and off

- **Before turning on**, the page shows what the app uses, its address and
  the memory in use. Some apps need something from you at once: Portainer
  lets the first visitor choose its admin password. A new optional catalog
  field, `start_note`, says that before you press the button.
- **Turning off** lists what depends on the app, and needs its name typed
  when others use it or on prod. People can't open it any more; data, login
  setup and secrets stay. Turning it on again brings it back as it was.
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

Steps 4 and 5 become part of the platform's deploy workflow, so they run after
each deploy, also after a failed one: the server may have generated secrets
before it failed. When nothing was generated, they do nothing.

Step 5 replaces the server's copy only when it is identical to what is now in
git. If it differs, it stops and says so, as today. A push made by a workflow
starts no other workflow, so this can't go round in circles.

## Connecting GitHub

Once per organization, by an owner of its GitHub organization:

1. **On a laptop:** add the new `change.yml` to your platform repository and
   let `deploy.yml` save secrets. The guide has both files to copy.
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
| core | `change.yml` as a reusable workflow; saving secrets in `deploy-platform.yml`; the server's check (step 1) and "take the saved secrets" (step 5) as CLI commands; what a deploy would bring, for the page; default versions and locks in the status; `start_note`; docs |
| panel | the GitHub connection, the buttons and steps on a component, the prod list, history of components |
| agent | nothing new: it already carries operations |

Order: first saving secrets after every deploy, which helps without the panel
too and can be released alone. Then the workflow and the server's check, then
the page. Dev first; prod with the owner's OK.

**For our own repository:** our panel is on prod, so steps 2 and 4 would run
on prod's runner from the start, also while we try this on dev. They only
use git there and touch nothing that runs. That needs the owner's OK too.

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

- An app deployed at an older build (`quarantine app deploy --ref`) moves to
  its newest build at the next deploy of the server. Turning on something else
  on prod would do that too. Can the prod list show it?
- GitHub keeps one waiting run per server and cancels older waiting ones. It
  offers a longer queue; does that fit, or does the panel wait itself?
- Whether `quarantine check` notices an app that needs a setting nobody made.

## Calls made while writing (the owner can overrule any)

- The panel can't write to the repository, and there is no pull request. This
  replaces the approved first design.
- Turning apps on and off needs `manage`, not `people`.
- The panel can't turn off itself or its agents.
- The admin role `panel:admin` covers this too; there is no second role.
- A failed change is not undone by itself. Someone decides.
- Your own apps can be turned on and off, but keep the version their deploys
  give them.
