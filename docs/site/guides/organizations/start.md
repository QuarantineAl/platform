---
title: Use the platform for your organization
description: Set the platform up for your own organization, with one command on an empty server and then a web page.
sidebar:
  order: 1
---

You run one command on an empty server and answer three questions. Then a web
page, [the panel](../panel.md), helps you with the rest.

:::caution[New, and not complete yet]
This way is tested, but nobody has set up a real organization with it yet, and
step 2 isn't open: the repository that yours is made from is not public. Until
this note is gone, use [Set up by hand](by-hand.md) for servers you need.
:::

The examples use a made-up company, QualiSoft, with the domain
`qualisoft.example`.

## What you get

The platform runs your organization's apps on servers you own, one server
per environment (`dev`, `prod`). Each server gets HTTPS certificates, a
sign-in service ([Zitadel](https://zitadel.com/)), a shared Postgres
database and a GitHub Actions runner, all run with Docker Compose and
operated with one command, `quarantine`. Everything that describes your
setup lives in a private repository of your own. That repository names the
platform release it runs on, and you move to a newer release when you
choose.

```text
QualiSoft/platform (private, your repository)
├── quarantine.yaml                     which platform release to run
├── catalog.org.yaml                    your apps
├── apps/first-party/billing/           your app's compose file
├── .sops.yaml                          your two age public keys
├── .gitignore
├── .github/workflows/deploy.yml        deploys every merge
└── environments/
    ├── dev/
    │   ├── manifest.yaml               which apps are on
    │   ├── settings.env                ORG_NAME=QualiSoft, …
    │   ├── secrets.sops.yaml           platform secrets, encrypted
    │   └── apps/billing.sops.env       billing's own SMTP and API keys
    └── prod/ …
```

The platform itself (the `quarantine` command and the shared services) is
not in your repository. Each server fetches the release that
`quarantine.yaml` names. This is the **pinned layout**;
[Pin a platform release](pinned.md) explains it in more detail, and
[What is yours and what is the platform's](what-goes-where.md) explains each
of your files.

## What you need

- **An empty Ubuntu or Debian server** with 4 GB of memory, 30 GB of free disk,
  and ports 80 and 443 open to the internet. You sign in to it as root, or as
  someone who may use `sudo`.
- **A domain on Cloudflare**, and a **Cloudflare API token** for it. On
  Cloudflare: **My Profile → API Tokens → Create Token**, with the permissions
  Zone → DNS → Edit and Zone → Zone → Read, for that one zone.
- **An organization on GitHub**, of which you are an owner.
  [Create one](https://github.com/organizations/plan); it is free.
- **A password manager**, for one key that nobody can make again.

If your GitHub organization allows only its own actions and workflows, allow
the repository `QuarantineAl/platform` too, under **Settings → Actions →
General → Policies**. Your deploys use its workflows.

## 1. Set up the first server

```bash title="On the server"
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/main/install.sh | sudo bash -s -- --setup
```

It checks the server, asks for your domain, your email and the token, adds the
DNS records and shows your **recovery key**. Save that key in your password
manager: it is the only thing that opens this server's passwords.

Then it starts everything and prints the panel's address, the name `admin` and
a first password. If it stops, run `sudo quarantine setup`, and it goes on where
it was. [`quarantine setup`](../../cli/setup.md) has the details.

## 2. Finish on the panel

Sign in. The first page lists what is left, in a good order:

| | |
|---|---|
| **GitHub** | your settings get a home there, and every merge deploys. [What happens](../../cli/setup.md#connect-github) |
| **Email** | so that people get their invitations |
| **Backups** | every night, to a storage of yours. See [Backups](../backups.md) |
| **First apps** | ready-made ones, such as a password vault |
| **Second server** | a dev server, to try changes before everyone gets them |

Everything but GitHub can wait: press **Later**, and take it up again when you
want.

## 3. Add a dev server

On the panel's **Servers** page, type the new server's address, such as
`dev.qualisoft.example`. The page shows the command for it and a code.
[Add a dev server](../../cli/setup.md#add-a-dev-server) explains what happens.

From then on a merge deploys dev. You start prod's deploy yourself, on GitHub
under **Actions → Deploy platform → Run workflow**, with `prod`.

## 4. Next

- [Add your first app](by-hand.md#8-add-your-first-app): your own, with its
  compose file.
- [Invite people](../panel.md): on the panel's **People** page.
- [Pin a platform release](pinned.md#upgrade): how to move to a newer release.
- [What is yours and what is the platform's](what-goes-where.md): which files
  you may change.
