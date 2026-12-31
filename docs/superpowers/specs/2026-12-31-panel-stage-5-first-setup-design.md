# Panel stage 5: setting up a new organization

Date: 2026-12-31. Status: approved by the owner on 2026-12-31.
Part of [the panel's design](2026-12-30-panel-design.md). The rules of
[stage 3](2026-12-30-panel-stage-3-components-design.md) and
[stage 4](2026-12-31-panel-stage-4-settings-design.md) apply here too.

## Why

A new organization follows [a guide with ten steps](../../site/guides/organizations/start.md).
It moves between a laptop, a server, GitHub, Cloudflare and Zitadel, and copies
the server's own files back to GitHub by hand. Only someone who knows git, SSH
and SOPS gets through.

One step fails before the platform even starts. The guide uses a deploy key,
and GitHub doesn't allow those in new organizations unless an owner turns them
on.

After this stage: one command on an empty server, then a web page.

## What you do

You need a server, a domain on Cloudflare and a GitHub organization, as today.

```text
 On the server, in the terminal           On the panel, signed in

 1  paste one command                     4  connect GitHub
 2  answer: domain, email, token          5  set up email
 3  save the recovery key                 6  set up backups
    → a link and a first password         7  turn on the first apps
                                          8  add a second server, now or later
```

## The main choice: where the first questions are asked

A web page needs DNS, a certificate and a sign-in. On an empty server none of
them exist.

| Way | For | Against |
|---|---|---|
| A setup page on the server's address, with a one-time code | everything on one page, as the first design imagined | the browser warns about the certificate, and the Cloudflare token goes over that connection. A second page, used once, that must be safe on the open internet |
| A setup page on our own site | looks best | your tokens pass through us. The owner decided against hosting centrally |
| **The terminal asks three questions, the panel does the rest** (recommended) | nothing new is open to the internet. You are in the terminal anyway, to paste the command | the first minutes are plain text |

The recommended way removes what made this stage hard: no page has to work
before the certificate does.

## In the terminal

```text
$ curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh | sudo bash -s -- --setup

 ✓ Ubuntu 24.04, 8 GB memory, 150 GB disk, ports 80 and 443 free

 Domain:            qualisoft.example
 Your email:        alice@qualisoft.example
 Cloudflare token:  ········        ✓ works for qualisoft.example

 These names will point to this server, 203.0.113.10:
   qualisoft.example      new
   *.qualisoft.example    new
 Add them? [Y/n]

 Your recovery key. Without it, nobody can open this server's passwords:
   AGE-SECRET-KEY-1…
 Save it in your password manager, then type its last 6 characters:

 ✓ Certificate   ✓ Database   ✓ Sign-in   ✓ Panel

 Open https://panel.qualisoft.example
 Name: admin   First password: ········
```

- **It checks before it changes anything:** the system, memory, disk, both
  ports, and that the token works for this domain.
- **It adds the DNS records itself.** The token can already do that. It never
  changes a record that exists: it shows it, and asks you to change it or to
  choose another name, such as `dev.qualisoft.example`.
- **It goes on only when the recovery key is saved.** The key is never sent to
  the panel.
- You must change the first password when you sign in. The account gets
  `panel:admin`.
- **Run it again after a problem** and it goes on where it stopped. It keeps
  the answers and never makes a second key.
- `quarantine init` stays, for scripts and for rebuilding a server.

At this point the platform runs, without GitHub. Its files are in a local git
folder on the server.

## On the panel

The home page shows a list until everything on it is done or set aside:

```text
┌ Finish setting up QualiSoft ─────────────────────────────┐
│ ✓ Server             qualisoft.example                   │
│ ● GitHub             keeps your setup safe   [ Connect ] │
│ ○ Email              for invitations         [ Set up ]  │
│ ○ Backups                                    [ Set up ]  │
│ ○ First apps                                 [ Choose ]  │
│ ○ Second server      dev beside prod         [ Add ]     │
└──────────────────────────────────────────────────────────┘
```

GitHub comes first, because every later change is saved there. Until then, the
server holds the only copy of its settings, and the page says so.

### GitHub

| | You press | What happens |
|---|---|---|
| 1 | **Create the repository** | GitHub's own form opens, filled in: your organization, `platform`, private, from our template. The template has the version pin and both workflows |
| 2 | **Connect this server** | GitHub creates an app that belongs to you. The server uses it to read this repository and to register its runner |
| 3 | **Connect the panel** | the app from stage 3, as today |

Then the server's files go to GitHub through a workflow, as new passwords do
today. From here on a merge deploys.

The server's own app replaces two things from the guide:

- the deploy key, which new organizations can't use;
- the runner's personal token, which belongs to one person and expires.

| | Server's app | Panel's app (stage 3) |
|---|---|---|
| May | read the platform repository, register runners | start, stop and read workflow runs |
| May not | write files | write files, read secrets |
| Its key is | on the server, encrypted, never in the panel | in the panel's database, encrypted |

Each server has its own app. To cut a server off, delete its app.

GitHub hands over an app's key against a code that works once. The panel
passes the code to the server, and the server fetches the key itself.

### Email, backups, apps

- **Email:** address, name and password of your mail server. The browser
  encrypts the password, as in stage 4. The server sets it in Zitadel and
  sends you a test message. It is saved with the other secrets, so a rebuilt
  server has email again; today it is typed into Zitadel and saved nowhere.
- **Backups:** the address and password of your backup storage. The page
  shows the last backup once there is one. No storage yet: set it aside, and
  the map keeps a reminder.
- **First apps:** the switches from stage 3, with the memory each one needs.
- The first server's access level is `manage`, since you are setting it up from
  the page. The page says what that means and has the command to lower it.

### A second server

The page asks for its name (`dev`) and address, then shows one command with a
code that works once, for an hour. On the new server, the terminal asks for the
Cloudflare token, shows that server's own recovery key, and joins the panel.
You then connect its own GitHub app.

Each server keeps its own key, passwords and accounts, as today. One server
can't open the other's secrets.

## Not in this stage

- **Buying a server or a domain**, or moving a domain to Cloudflare.
- **Other DNS providers.** Certificates depend on Cloudflare today.
- **Your own first app.** It needs a compose file. The list links to the guide.
- **Rebuilding a lost server.** `quarantine init` with the saved key does that.
- **Changing the platform's own tokens later** (Cloudflare). It stays on the
  command line, for the reason given in stage 4.
- Moving organizations that already run. They keep their deploy key and token.

## Order of work

Four parts, one release each, tried before the next one starts.

| | Part | After it |
|---|---|---|
| 1 | The terminal: `install.sh --setup` | an empty server becomes a running panel |
| 2 | GitHub: template repository, the server's app, first save | the setup is in git, and merges deploy |
| 3 | The list: email, backups, first apps | the organization can invite people |
| 4 | A second server | dev and prod on one page |

Part 1 is useful alone: a server runs without anyone reading the guide.
Until part 2 is out, GitHub is still connected by hand.

## How we try it

On an empty virtual machine, with a name such as `setup.dev.quarantine.al` and
an empty GitHub organization, never on our dev or prod. Setup is run from the
start each time, and also stopped in the middle at every step and run again.

For the last test, someone who has never used the platform does it alone while
we watch. **The goal: done in 30 minutes, without opening the long guide.**

**Needed from the owner:** the virtual machine, a Cloudflare token for a test
name, and an empty GitHub organization.

## What could go wrong

| | What we do |
|---|---|
| A server at home: its ports aren't reachable from outside | the terminal says that it can't check this from inside, and which two ports to open if the link doesn't work |
| Let's Encrypt allows few certificates for the same name in a week | tests use its test service, and the real one only at the end |
| The recovery key stays in the terminal's history on screen | the terminal clears its screen after you confirm, and says that some terminals keep a longer history |
| Someone runs `--setup` on a server that is in use | it stops, and changes nothing |
| The template falls behind the newest release | releasing the core updates it; a test compares the two |
| The first admin loses the password before email works | part 1 adds a command on the server that sets a new one |

## Checked on 31 December, in public documentation

- GitHub's form for a new repository can be filled in by a link: owner, name,
  private, template.
- New GitHub organizations don't allow deploy keys by default.
- A GitHub app can register an organization's runners, and read a private
  repository over HTTPS. Its tokens last an hour.
- Our runner image can sign in with a GitHub app instead of a token.
- Zitadel has an API to set up email and to switch it on.

None of this has been tried yet. Part 2 starts by trying the template, the
app and the runner together.

## Decisions that are mine, not yet the owner's

- The first questions are asked in the terminal, not on a page.
- One GitHub app for each server, not one for all.
- GitHub is connected after the panel runs, not before.
- The first server starts with `manage`.
- Email and backups can be set aside. The recovery key can't.
