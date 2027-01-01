---
title: Use the platform for your organization
description: Set the platform up for your own organization, from an empty GitHub repository to a running dev and prod with your first app.
sidebar:
  order: 1
---

This guide follows one made-up company, QualiSoft, from nothing to a
running platform. Replace its names with yours as you go:

| | In this guide |
|---|---|
| Organization, and its GitHub organization | `QualiSoft` |
| Your platform repository | `QualiSoft/platform` |
| Domains | `dev.qualisoft.example` (dev), `qualisoft.example` (prod) |
| Admin email | `admin@qualisoft.example` |
| First app | `billing` |

Every step says where it runs: your laptop, the dev server or the prod
server.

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

If your repository is an older copy of the platform (the fork layout), see
[If your repository is a copy of the platform](#if-your-repository-is-a-copy-of-the-platform)
at the end of this page.

## What you need

- **A GitHub organization** (`QualiSoft`), and an account that can create
  repositories in it. The commands below use the
  [GitHub CLI](https://cli.github.com/), `gh`, on your laptop.
- **One Debian or Ubuntu server per environment**, x86_64 or arm64, with
  root access and ports 80 and 443 free. For sizes, see
  [VM sizing](../environments/vm-sizing.md).
- **A domain whose DNS is on Cloudflare** (`qualisoft.example`). The
  servers get their certificates by proving to Let's Encrypt, through
  Cloudflare, that you own the domain.
- **A Cloudflare API token** for that domain with the permissions
  Zone → DNS → Edit and Zone → Zone → Read, limited to that one zone
  (Cloudflare dashboard → My Profile → API Tokens).
- **An admin email** (`admin@qualisoft.example`). It is used for Let's
  Encrypt and becomes the first Zitadel administrator.
- **GitHub Actions allowed to use the platform's workflows.** Your deploy
  workflow calls a reusable workflow from the public
  `QuarantineAl/platform` repository. If your organization allows only its
  own actions and workflows, allow that repository too (organization
  **Settings → Actions → General → Policies**), or the deploy fails at once.
- On your laptop: `git`, `gh`, and for adding apps later, Bash 4.4 or newer
  and [yq](https://github.com/mikefarah/yq) v4.

## 1. Create your repository

Your repository starts with three files: `quarantine.yaml`, which pins a
platform release, and `.sops.yaml` and `.gitignore`, taken from that
release. A **release** is a git tag on the public platform repository, such
as the one in the commands below. The newest release is on the
[releases page](https://github.com/QuarantineAl/platform/releases).

On your laptop, first get a copy of the release. You use it to start your
files now, and later for its scripts (step 8):

```bash title="Laptop"
gh repo create QualiSoft/platform --private
git clone --branch v1.40.0 https://github.com/QuarantineAl/platform.git platform-core
```

Leave `platform-core` as it is and never commit it into your repository.
(Step 8 runs a script in it and moves what the script wrote straight into
your repository, so the copy stays unchanged.) When you move to a newer
release, clone that release instead.

Then make your repository next to it, in a folder `qualisoft-platform`:

```bash title="Laptop"
mkdir qualisoft-platform
cd qualisoft-platform
git init -b main
git remote add origin git@github.com:QualiSoft/platform.git
cp ../platform-core/.sops.yaml ../platform-core/.gitignore .
cat > quarantine.yaml <<EOF
core:
  version: $(cat ../platform-core/VERSION)
  commit: $(git -C ../platform-core rev-parse HEAD)
schema: 1
disable: []
EOF
cat quarantine.yaml
```

The last line shows the pin: the release's version, and the commit its tag
points at (40 hex characters). A server refuses a release whose tag does
not point at that commit, so a tag that is moved later never reaches your
servers. [Pin a platform release](pinned.md#quarantineyaml) explains each
key.

Commit and push:

```bash title="Laptop, in qualisoft-platform"
git add quarantine.yaml .sops.yaml .gitignore
git commit -m "Pin the platform release"
git push -u origin main
```

Keep the repository private: it will describe your servers and hold your
encrypted secrets.

## 2. Install on the dev server

The dev server reads your private repository with a **deploy key**: an SSH
key that can read this one repository and nothing else.

On the dev server, become root first. If `sudo` asks for your password,
type it before you go on:

```bash title="Dev server"
sudo -i
```

Then, as root, make sure `curl` and `ssh-keygen` are installed and create
the key:

```bash title="Dev server, as root"
apt-get update && apt-get install -y curl openssh-client
install -d -m 700 /opt/quarantine/keys
ssh-keygen -t ed25519 -N '' -C 'dev server' -f /opt/quarantine/keys/repo_deploy_key
cat /opt/quarantine/keys/repo_deploy_key.pub
```

The last line prints the public half of the key, one line starting with
`ssh-ed25519`.

A new organization on GitHub doesn't allow deploy keys. Allow them first: in
the organization, **Settings → Member privileges → Deploy keys → Enabled**, then
**Save**.

Add the key to your repository: on GitHub, **QualiSoft/platform →
Settings → Deploy keys → Add deploy key**, title `dev server`, paste the
line, and leave **Allow write access** off.

Then install, still as root on the dev server:

```bash title="Dev server, as root"
curl -fsSL https://raw.githubusercontent.com/QuarantineAl/platform/v1.40.0/install.sh \
  | QUARANTINE_DEPLOY_KEY=/opt/quarantine/keys/repo_deploy_key \
    bash -s -- --org git@github.com:QualiSoft/platform.git
```

It installs Docker, git, age, sops and yq, and clones your repository to
`/opt/quarantine/org` with the deploy key. Then it fetches the release your
`quarantine.yaml` pins to `/opt/quarantine/core/<version>`, points
`/opt/quarantine/core/current` at it, and puts `quarantine` on the path. It
ends with this line, with the release you pinned in place of `<version>`:

```text
[install] installed core <version> for /opt/quarantine/org. Next: quarantine init
```

If it stops early, the message says why. The ones you may meet:

- `... must look like git@github.com:<org>/<repo>.git`: use the SSH address,
  as above.
- `... must be mode 600 and owned by root`: the key was created by another
  user; run the `chmod` and `chown` it prints.
- `no quarantine.yaml in ...`: the push in step 1 did not reach `main`.

Stay root for every `quarantine` command from here on.

## 3. Create the environment

Point DNS at the server first. In Cloudflare, add two `A` records to the
server's public IP address, both set to **DNS only** (grey cloud):
`dev.qualisoft.example` and `*.dev.qualisoft.example`.

Then, on the dev server:

```bash title="Dev server, as root"
quarantine init --env dev --domain dev.qualisoft.example --email admin@qualisoft.example
```

It asks two questions:

```text
No age key found for 'dev'. [g]enerate new or [r]estore from backup? [g]:
Cloudflare API token (Zone / DNS / Edit and Zone / Zone / Read, scoped to this domain):
```

Press Enter at the first to make a new key. At the second, paste the
Cloudflare token; nothing shows while you paste. It ends with:

```text
[quarantine] init complete for environment 'dev'. Next: quarantine start
```

`init` created `environments/dev/` from the platform's template, generated
the platform's passwords and keys, and stored them encrypted in
`environments/dev/secrets.sops.yaml`. A warning that DNS is not configured
yet is harmless if you just added the records.

The environment has no `compose.yaml`: `quarantine start` writes the
compose file itself, from `environments/dev/manifest.yaml`, each time it
runs ([how the file is put together](overrides.md#how-the-compose-file-is-put-together)).

The encryption uses an **age key**, made by `init` at
`/opt/quarantine/keys/age-dev.txt`. It is the only key that can decrypt this
environment's secrets, and there is no way to recover it. **Back it up off
the server now**, before anything else. On your laptop, where `<user>` is
your login on the dev server and `<dev-server>` its address:

```bash title="Laptop"
(umask 077 && ssh <user>@<dev-server> sudo cat /opt/quarantine/keys/age-dev.txt > age-dev.txt)
```

`umask 077` makes the copy readable only by you. This and the other
`ssh … sudo` commands in this guide need `sudo` to work without asking for a
password, which is the default for the first user on most cloud images. If
yours asks, they stop with `sudo: a terminal is required`; use a login that
has password-less `sudo` on the server instead.

Store the file in your password manager or another access-controlled,
offline place, then delete the copy on your laptop. Never commit it.

## 4. Connect GitHub

The runner is a GitHub Actions runner on the dev server. Your deploy
workflow and your apps' workflows run their jobs on it. It needs a GitHub
token that can register self-hosted runners for your organization: a
fine-grained token with resource owner `QualiSoft` and the organization
permission **Self-hosted runners: Read and write**, or a classic token with
the `admin:org` scope. Fine-grained tokens expire, and in some
organizations an organization admin must approve them before they work.
When the token expires the runners can no longer register. Note its end
date; before then, run this command again with a new token, then
`quarantine start`, and commit the changed secrets file as in step 6.

```bash title="Dev server, as root"
quarantine runner configure --org QualiSoft
```

It asks for a runner group for app jobs and one for platform deploys
(press Enter for GitHub's built-in `Default` group, which is fine to start
with), then for the token, which does not show as you paste it. It writes
`environments/dev/settings.env`, stores the token in the encrypted secrets,
and switches the runner on with `runner: true` in
`environments/dev/manifest.yaml`.

Optional, and only before the first start: give Zitadel's organization your
name instead of the default `quarantine`.

```bash title="Dev server, as root"
echo 'ZITADEL_ORG_NAME=QualiSoft' >> /opt/quarantine/org/environments/dev/settings.env
```

## 5. Start

```bash title="Dev server, as root"
quarantine start
```

The first run takes a few minutes, most of it Zitadel preparing its
database. It is done when it prints:

```text
[quarantine] quarantine start complete for environment 'dev'
```

`quarantine status` lists the containers: `quarantine-traefik`,
`quarantine-postgres`, `quarantine-zitadel-api`, `quarantine-zitadel-login`
and two runners. Then open:

- `https://auth.dev.qualisoft.example/ui/console`: the Zitadel Console, with
  a valid certificate. Sign in with `admin` or `admin@qualisoft.example`
  (`admin` is the first admin's user name unless you set
  `ZITADEL_ADMIN_USERNAME` in `settings.env` before the first start). The password
  is in the secrets; read it on the dev server with the command below.
- `https://auth.dev.qualisoft.example/.well-known/openid-configuration`: a
  page of JSON, which means sign-in works for apps.
- `https://github.com/organizations/QualiSoft/settings/actions/runners`:
  two runners, online, labelled `quarantine-dev`.

```bash title="Dev server, as root: the Zitadel admin password"
cd /opt/quarantine/org
SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt \
  sops -d --extract '["core"]["zitadel"]["admin_password"]' environments/dev/secrets.sops.yaml
```

## 6. Commit what was generated

The server wrote new files into its checkout of your repository. They must
reach `main`, or they exist only on that server. The server cannot push (its
deploy key is read-only), so you copy them to your laptop and open a pull
request.

See what changed, on the dev server:

```bash title="Dev server, as root"
git -C /opt/quarantine/org status --short --untracked-files=all
```

```text
 M .sops.yaml
?? environments/dev/.gitignore
?? environments/dev/manifest.yaml
?? environments/dev/secrets.sops.yaml
?? environments/dev/settings.env
```

`.sops.yaml` now names dev's public key. The secrets file is encrypted;
`settings.env` and the rest are plain and hold no secrets. The server also
wrote `environments/dev/.env`, which holds the decrypted secrets, and
`environments/dev/compose.generated.yaml`: git ignores both, so they are not
in the list. `.env` must never leave the server.

Copy **every** file in that list, not only the ones you expect. `quarantine
start` adds to `secrets.sops.yaml` (a database password, a sign-in client,
storage keys) and does not always say so. On your laptop, the commands below
ask the server for the same list, show it, copy those files with their
folders into your checkout, and open a pull request:

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
git switch -c dev-environment
files=$(ssh <user>@<dev-server> sudo git -C /opt/quarantine/org status --porcelain --untracked-files=all | cut -c4-)
echo "$files"
bad=$(printf '%s\n' "$files" | grep -v '^[A-Za-z0-9._/-]*$')
if [ -n "$bad" ]; then
  echo "STOPPED. Not a plain file name, copy it by hand: $bad"
else
  ssh <user>@<dev-server> sudo tar -C /opt/quarantine/org -cf - $files | tar -xf -
  git add $files
  git commit -m "Add the dev environment"
  git push -u origin HEAD
  gh pr create --fill
fi
```

These commands expect plain file names: letters, digits, dot, dash,
underscore and slash. That is all the platform writes. If a name has a
space or another character, they print `STOPPED` and copy nothing; copy that
file by hand.

Check that the list `echo` printed matches the one above. On the pull
request, the diff should only add what the server wrote. Merge the pull
request.

Then bring the server's checkout to `main`. Run this on the dev server, as
root, and only after the pull request is merged. It first checks that every
file the server changed is now on `main`, byte for byte. Only if they all
are does it replace the server's copies with main's and move the checkout to
`main`:

```bash title="Dev server, as root"
cd /opt/quarantine/org
git fetch origin
changed=$(git status --porcelain --untracked-files=all | cut -c4-)
ok=yes
on_main=""
for f in $changed; do
  if git cat-file -e "origin/main:$f" 2>/dev/null; then
    on_main="$on_main $f"
    if [ ! -e "$f" ]; then
      echo "DELETED ON SERVER: $f"; ok=no
    else
      git show "origin/main:$f" | cmp -s - "$f" || { echo "NOT ON MAIN: $f"; ok=no; }
    fi
  elif [ -e "$f" ]; then
    echo "NOT ON MAIN: $f"; ok=no
  fi
done
if [ "$ok" = yes ]; then
  [ -z "$on_main" ] || git checkout origin/main -- $on_main
  git merge --ff-only origin/main
  git status --short
else
  echo "STOPPED. Nothing was changed. Deal with the files above first."
fi
```

When all is well, it ends with git's summary of the merge and then nothing
more: the checkout is clean and on `main`.

If it prints `NOT ON MAIN: <file>` and `STOPPED`, it changed nothing. The
server wrote that file after you copied it (for example, `quarantine start`
ran again and generated a password), or the file was left out. Run the
laptop commands again with a new branch name, merge that pull request too,
then run this block again. Never delete a file it names, and never
`git checkout` it: it may be the only copy of a secret.

If it prints `DELETED ON SERVER: <file>`, a file that is on `main` was
deleted on the server. (The laptop `tar` also complains it cannot find that
file; the other files still copy.) Choose one:

- The delete was a mistake: on the server, run
  `git checkout origin/main -- <file>`, then this block again.
- The file should go: on your laptop, `git rm <file>`, open a pull request
  and merge it, then run this block again.

The same applies whenever the server changes or adds files later
(`quarantine app add`, a generated secret, a new app's secrets file): copy,
pull request, merge, then this block on the server.
[Secrets](../secrets.md#committing-generated-secrets) has the same steps.

### Deploy on every merge

Now add the deploy workflow, so that every merge to `main` updates the dev
server by itself. It calls the platform's reusable `deploy-platform.yml`
workflow. On your laptop, create `.github/workflows/deploy.yml` in your
repository with this content:

```yaml title=".github/workflows/deploy.yml"
name: Deploy platform

on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs:
      environment:
        description: Which server to deploy
        type: choice
        options: [dev, prod]
        default: dev

permissions:
  contents: read

jobs:
  # A merge deploys dev, or prod when there is no dev. No server yet: nothing.
  where:
    runs-on: ubuntu-latest
    timeout-minutes: 5
    outputs:
      environment: ${{ steps.pick.outputs.environment }}
    steps:
      - id: pick
        env:
          GH_TOKEN: ${{ github.token }}
          ASKED: ${{ inputs.environment }}
        run: |
          files="$(gh api "repos/$GITHUB_REPOSITORY/git/trees/$GITHUB_SHA?recursive=1" --jq '.tree[].path')"
          environment="$ASKED"
          for name in dev prod; do
            if [[ -z "$environment" ]] && grep -qx "environments/$name/manifest.yaml" <<< "$files"; then
              environment="$name"
            fi
          done
          echo "environment=$environment" >> "$GITHUB_OUTPUT"

  deploy:
    needs: where
    if: needs.where.outputs.environment != ''
    uses: QuarantineAl/platform/.github/workflows/deploy-platform.yml@v1.40.0
    with:
      environment: ${{ needs.where.outputs.environment }}
      ref: ${{ github.sha }}
      saves-secrets: true

  # Commits the passwords the server made for a new app, encrypted.
  secrets:
    needs: [where, deploy]
    if: ${{ !cancelled() && needs.deploy.outputs.unsaved == 'true' }}
    permissions:
      contents: write
    uses: QuarantineAl/platform/.github/workflows/save-secrets.yml@v1.40.0
    with:
      environment: ${{ needs.where.outputs.environment }}
```

Use the same release in the `uses:` line as `core.version` in
`quarantine.yaml`. Then commit it and open a pull request:

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
git switch -c deploy-workflow
git add .github/workflows/deploy.yml
git commit -m "Deploy the platform on every merge"
git push -u origin HEAD
gh pr create --fill
```

Merge it. In your repository's **Actions** tab, the **Deploy platform** run
for that merge goes green: the runner on the dev server ran
[`quarantine deploy`](../../cli/deploy.md), which brought
`/opt/quarantine/org` to `main`, checked it against the pinned release and
ran `quarantine start`. Prod is never deployed by a merge; you start it by
hand (step 9).

From now on, a merge while the dev server has files nobody committed makes
that run fail with
`/opt/quarantine/org has uncommitted changes under environments/; refusing to deploy.`
It refuses so that it cannot lose them. Commit them as above, run the server
block above, then re-run the failed run (open it in the **Actions** tab, then
**Re-run jobs**).

## 7. Set up email in Zitadel

A new environment cannot send email, so Zitadel cannot send invitations or
verification codes. [Set your mail server](../../cli/smtp.md#set-the-mail-server)
in the environment's files. Or add it in the Zitadel Console (**Default
Settings → SMTP Provider**), signed in as the admin from step 5; then it is
only on this server. Until you do, and for accounts made before, see
[Verify a user's email](../users/verify-email.md).

## 8. Add your first app

An app is a compose file plus a catalog entry that tells the platform what
the app needs (a database, sign-in, a subdomain). Your own apps go in
`catalog.org.yaml` and `apps/first-party/<app>/`.

The platform's scaffold script writes both. It is part of the release, so
run it from your copy of the release (`platform-core`, step 1), then move
what it wrote into your repository. On your laptop:

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
git switch -c add-billing
../platform-core/scripts/new-app.sh billing first-party --image ghcr.io/qualisoft/billing
mkdir -p apps/first-party
mv ../platform-core/apps/first-party/billing apps/first-party/
mv ../platform-core/catalog.org.yaml .
```

You now have `apps/first-party/billing/compose.yaml` and a `billing` entry
in `catalog.org.yaml`. (The second `mv` works for your first app only. For
later apps, see [Add an app](../apps/add-an-app.md#in-the-pinned-layout).)
Fill in the `CHANGEME` markers in both: the health check, and what the app
needs (`needs_db`, `needs_oidc`, the `notes` line). The image line ends in
`${BILLING_VERSION:-CHANGEME}`; leave that as it is, because
`quarantine app add --version` sets the version later. Set the port in the
`loadbalancer.server.port` label (the scaffold puts `8080`) to the one your
app listens on.
[Add an app](../apps/add-an-app.md) explains each field.

`billing` sends email and takes payments, so it needs an SMTP password and
an API key that you set yourself. Those go in the app's own encrypted file,
`environments/<env>/apps/billing.sops.env`. `quarantine start` decrypts it
to `billing.env` in the same folder (git ignores that file, and it never
leaves the server), and that is the file the compose file loads. Add this
under the `billing` service in `apps/first-party/billing/compose.yaml`:

```yaml title="apps/first-party/billing/compose.yaml"
    env_file:
      - path: ../../../environments/${QUARANTINE_ENV}/apps/billing.env
        required: false
```

If `billing` gets PR previews, they load the same file. To keep them away
from the real payment key, write the path as
`apps/billing${QUARANTINE_PREVIEW:+-preview}.env`
([Keep secrets out of PR previews](../secrets.md#keep-secrets-out-of-pr-previews)).

Commit, push and open a pull request:

```bash title="Laptop, in qualisoft-platform"
git add catalog.org.yaml apps/first-party/billing
git commit -m "Add billing"
git push -u origin HEAD
gh pr create --fill
```

If the image is private, the server also needs a token to pull it. Set it
before you go on; see [Secrets](../secrets.md#change-a-value) (`core.ghcr`).

Merge the pull request; the deploy workflow brings the files to the dev
server. Then, on the dev server, write billing's secrets and switch it on:

```bash title="Dev server, as root"
cd /opt/quarantine/org
mkdir -p environments/dev/apps
SOPS_AGE_KEY_FILE=/opt/quarantine/keys/age-dev.txt sops --config .sops.yaml \
  --input-type dotenv --output-type dotenv environments/dev/apps/billing.sops.env
quarantine app add billing --version 1.0.0
quarantine start
```

`sops` opens an editor: write one `KEY=value` per line (for example
`SMTP_PASSWORD=...`), save and close, and it stores the file encrypted.
`app add` puts `billing` at version `1.0.0` (the image tag) in
`environments/dev/manifest.yaml`, and `start` runs it at
`https://billing.dev.qualisoft.example`. There is nothing else to switch
on: the compose file `start` writes includes every app in the manifest.

Last, commit what changed on the server, exactly as in step 6: the laptop
commands (with a new branch name), the pull request, then the server block.
The list will hold at least `environments/dev/manifest.yaml` and
`environments/dev/apps/billing.sops.env`, and often
`environments/dev/secrets.sops.yaml`; copy everything it lists.

When that pull request merges, its **Deploy platform** run fails with
`refusing to deploy`, because the server still has its own uncommitted
copies. That is expected. Run the server block from step 6, then re-run the
failed run (**Actions** tab, open the run, **Re-run jobs**).

From now on, new versions of billing usually come from billing's own
repository; see [Deploys](../apps/deploy.md).

## 9. Do it again for prod

Prod is a second server with its own everything. Repeat steps 2 to 7 on it,
with these differences:

- Its own deploy key, created on the prod server and added to the
  repository with the title `prod server`.
- DNS records `qualisoft.example` and `*.qualisoft.example`.
- `quarantine init --env prod --domain qualisoft.example --email admin@qualisoft.example`.
  This makes a second age key, `/opt/quarantine/keys/age-prod.txt`. Back it
  up as well; dev's key cannot read prod's secrets.
- Commit what the prod server generated exactly as in step 6, with
  `<prod-server>` in place of `<dev-server>`. The list holds
  `environments/prod/` and `.sops.yaml`, which now names both keys.
- Skip the deploy workflow; it is already there. To deploy prod after a
  merge, run it by hand:

```bash title="Laptop"
gh workflow run deploy.yml -R QualiSoft/platform -f environment=prod
```

To run billing on prod too:

1. Deploy prod by hand with the `gh workflow run` command above, and wait
   for the run to go green. A merge does not reach prod, and the prod
   server needs billing's files before `app add` can find it.
2. On the prod server, repeat the last part of step 8 with `prod` in place
   of `dev` (`age-prod.txt`, `environments/prod/`), and commit what changed
   the same way, with `<prod-server>` in the laptop commands.

## 10. Next

- [Pin a platform release](pinned.md#upgrade): how to move to a newer
  platform release, and how to go back.
- [What is yours and what is the platform's](what-goes-where.md): which
  files you may change, where settings and secrets go, and how to add your
  own `quarantine` commands.

## If your repository is a copy of the platform

Before platform 1.8.0, an organization's repository was a copy of a
platform release with its own files added, and servers had one checkout at
`/opt/quarantine/repo` (the **fork layout**). That still works until
platform 2.0.0. Set up a new organization as above; this section is for a
repository you already have.

In the fork layout, this guide differs in these places:

- Your repository holds the platform's files too (`bin/`, `lib/`,
  `infra/`, `scripts/`, …) and has no `core:` pin in `quarantine.yaml`.
- `install.sh` runs without `--org`. Pass your repository's SSH address as
  `QUARANTINE_REPO_URL=git@github.com:QualiSoft/platform.git`, next to
  `QUARANTINE_DEPLOY_KEY`. It clones your repository to
  `/opt/quarantine/repo`, so use that path wherever this guide says
  `/opt/quarantine/org`.
- `quarantine init` also writes `environments/<env>/compose.yaml`. While
  that file exists, `quarantine start` uses it instead of writing one, and
  each app must be listed under its `include:` before `quarantine app add`
  accepts it ([Add an app](../apps/add-an-app.md)). `quarantine runner
  configure` also switches the runner on in that file, so the list in
  step 6 also holds `environments/<env>/compose.yaml`.
- `scripts/new-app.sh` is in your repository: run it there.
- `.github/workflows/deploy.yml` is a copy of the platform's
  `deploy.yml.example`, and runs `quarantine upgrade` on the server. When
  the server has files nobody committed, it fails with
  `Host checkout has uncommitted changes under environments/ — refusing to deploy.`
- You take a new release by merging it; see
  [Take a platform update](upgrade.md).

To move a server to the pinned layout, see
[`quarantine migrate-to-pinned`](../../cli/migrate-to-pinned.md).
