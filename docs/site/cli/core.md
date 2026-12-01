---
title: core update
description: quarantine core update, the one laptop command. It takes a platform release into your organization's repository.
sidebar:
  order: 9
---

`quarantine core update` takes a platform release into your organization's
repository. Unlike every other command, you run it **on your laptop**, in
your checkout of that repository, not on a server. It needs only `git` and
Bash 4.4 or newer (on macOS: `brew install bash`).

It does the git part of [Take a platform update](../guides/organizations/upgrade.md)
for you and stops before anything leaves your laptop. Pushing and opening
the pull request stay with you, after you have read what the release asks
you to do by hand.

It works in both layouts. In the
[pinned layout](../guides/organizations/pinned.md) it changes the pin (see
[In a pinned repository](#in-a-pinned-repository)); in the fork layout,
where your repository is a copy of the platform, it merges the release.

The examples use the company QualiSoft and its repository
`QualiSoft/platform`.

```bash title="Laptop, in qualisoft-platform"
bin/quarantine core update            # the newest release
bin/quarantine core update v1.8.0     # one release (1.8.0 works too)
```

## In a pinned repository

Your repository has no copy of the platform, so run the command from a
clone of the release you pin, 1.10.0 or newer (the
[check](../guides/organizations/pinned.md#check-your-repository) uses the
same clone):

```bash title="Laptop, in qualisoft-platform"
../platform-core/bin/quarantine core update
```

1. Checks that you are on `main`, with nothing uncommitted, and that
   `main` is the same as `origin`'s `main`.
2. Looks up the releases at `core.source` in `quarantine.yaml` (the public
   platform when it is not set) and refuses one that is not newer than
   `core.version`.
3. Makes the branch `upgrade/core-v1.11.0` with one commit. It sets
   `core.version` and `core.commit` in `quarantine.yaml` to the release and
   its commit, and moves every `uses:` line in `.github/workflows` that
   calls the platform's workflows to the same release. A line that pins a
   commit gets the new commit with `# v1.11.0` after it; a line that names
   a tag gets the new tag. A `git clone --branch` of the platform there
   (for the check in CI) gets the new tag too. It changes only files git
   tracks, and keeps the comments in `quarantine.yaml`.
4. Lists any workflow line that still names another release and that it
   could not change (an owner written in other letter case, say), for you
   to change by hand.
5. Prints the "Do this by hand" part of every release from your version to
   the new one, oldest first, and what to do next.

Your own workflows that call the platform from another repository (an app
repository's `deploy-app.yml`) are not in this one; change those by hand.

## In a fork

1. Checks that you are on `main`, with nothing uncommitted, and that the
   repository has the `upstream` remote (the public platform).
2. Checks that `main` is the same as `origin`'s `main`, then looks up the
   releases on `upstream`: tags like `v1.3.0`. Your own tags and
   pre-releases are never taken.
3. Reads your current version from `VERSION` and refuses a release that is
   not newer.
4. Makes the branch `upgrade/core-v1.8.0` and merges the release into it with
   a merge commit.
5. Copies `.github/workflows/deploy.yml.example` to `deploy.yml` again, in
   its own commit, if the release changed it.
6. Prints the "Do this by hand" part of every release from your version to
   the new one, oldest first, and what to do next.

When it refuses, or a merge or commit fails, it leaves your branches and
files as they were (it may have fetched from GitHub) and says how to fix it.
That holds for Ctrl-C during the merge too.

## Next steps

The command prints these too:

```bash title="Laptop, in qualisoft-platform"
bash tests/run.sh
git push -u origin HEAD
gh pr create --fill
```

Merge the pull request with **Create a merge commit**, not squash or rebase.
That deploys dev. Deploy prod by hand once dev looks right; see
[Take a platform update](../guides/organizations/upgrade.md#take-a-release).

## Errors

| Error | Fix |
|---|---|
| `you are on ...; run this on main` | `git checkout main` |
| `main has changes that are not committed` | Commit or stash them (`git status`) |
| `a merge is in progress` | Finish it, or `git merge --abort` |
| `main is behind origin's main` | `git pull --ff-only` |
| `main has commits that are not on origin` | Move them to a branch (`git branch my-changes && git reset --hard origin/main`) and put that through a pull request |
| `main and origin's main have both moved on` | Put your commits through a pull request, then `git pull --ff-only` |
| `no 'upstream' remote` | `git remote add upstream https://github.com/QuarantineAl/platform.git` |
| `upstream has no release v...` | Check the version on the [releases page](https://github.com/QuarantineAl/platform/releases) |
| `... is not newer` | You already have it |
| `branch upgrade/core-v... already exists` | Switch to it, or delete it with `git branch -D` and run again |
| `interrupted. Nothing was changed` | You pressed Ctrl-C; the merge was undone and you are back on `main`. Run again when ready |
| `your local tag v... is not upstream's` | `git tag -d v...` and run again |
| `... is already in main's history ... it was reverted` | Revert the revert instead; see [Go back](../guides/organizations/upgrade.md#go-back) |
| `... changes the same lines as your repo in: ...` | The merge was undone. See [If git reports a conflict](../guides/organizations/upgrade.md#if-git-reports-a-conflict) |
| `core.version in quarantine.yaml is ...` | Pinned layout: `core.version` must be a version like `1.9.0` |
| `could not change core.version and core.commit` | Pinned layout: put both keys right under `core:`, as in [quarantine.yaml](../guides/organizations/pinned.md#quarantineyaml) |

## Before your repository has it

In a fork, your repository runs the CLI from its own copy of the platform,
so this command arrives with release 1.6.0. Take 1.6.0 itself with the steps in
[Take a platform update](../guides/organizations/upgrade.md#take-a-release);
use the command from then on.
