---
title: Take a platform update
description: Merge a new platform release into your own repository, deploy it to dev and prod, check the running version, and go back if you need to.
sidebar:
  order: 2
---

This page is for the **fork layout**: your repository is a copy of a
platform release plus your own files, and servers have one checkout at
`/opt/quarantine/repo`. If your repository instead pins a release in
`quarantine.yaml` (the pinned layout), an update is a one-line change; see
[Pin a platform release](pinned.md#upgrade).

The examples use the company QualiSoft and its repository
`QualiSoft/platform`, moving from platform `v1.7.0` to `v1.8.0`.

## How updates reach you

The platform is released as git tags on
[QuarantineAl/platform](https://github.com/QuarantineAl/platform), such as
`v1.8.0`. Each release has a note on the
[releases page](https://github.com/QuarantineAl/platform/releases) that says
what changed and what, if anything, you must do by hand.

Nothing reaches your repository or your servers on its own. You take a
release by merging its tag into your repository's `main`, when you choose.
From there your deploy workflow brings it to dev, and you deploy prod by
hand.

## Before the first time

Your repository needs the public platform as a remote called `upstream`. On
your laptop, in your repository:

```bash title="Laptop, in qualisoft-platform"
git remote -v
```

You should see:

```text
origin    git@github.com:QualiSoft/platform.git (fetch)
origin    git@github.com:QualiSoft/platform.git (push)
upstream  https://github.com/QuarantineAl/platform.git (fetch)
upstream  https://github.com/QuarantineAl/platform.git (push)
```

If there is no `upstream` line, add it:

```bash title="Laptop, in qualisoft-platform"
git remote add upstream https://github.com/QuarantineAl/platform.git
```

## Take a release

First read the release note, all of it, and in particular its "Do this by
hand" part. Some releases ask for a step the merge cannot do, such as a
line to add to your environments' `compose.yaml` (which you own, so a
release never changes it).

Then, on your laptop:

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
bin/quarantine core update v1.8.0
```

[`core update`](../../cli/core.md) makes the branch `upgrade/core-v1.8.0`,
merges the release into it, copies the example deploy workflow again in case
the release changed it, and prints the "Do this by hand" part of every
release it brings in. Leave out the version to take the newest release. If
it reports a conflict, see [below](#if-git-reports-a-conflict).

Do the steps it printed, run the tests, then push and open the pull request:

```bash title="Laptop, in qualisoft-platform"
bash tests/run.sh
git push -u origin HEAD
gh pr create --fill
```

### Without the command

`core update` arrives with release 1.6.0, so take 1.6.0 itself, or any
release before it, by hand:

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
git fetch upstream --tags
git switch -c upgrade/core-v1.6.0
git merge --no-edit v1.6.0
```

The merge should finish without questions. If git reports a conflict, see
[below](#if-git-reports-a-conflict).

Then copy the example deploy workflow again, the same way as the first
time, in case the release changed it. The commit line only commits when the
copy changed something. Then push and open the pull request:

```bash title="Laptop, in qualisoft-platform"
sed '1,/^$/d' .github/workflows/deploy.yml.example > .github/workflows/deploy.yml
git add .github/workflows/deploy.yml
git diff --cached --quiet || git commit -m "Copy the deploy workflow from v1.6.0"
git push -u origin HEAD
gh pr create --fill
```

Your repository's checks fail if `deploy.yml` does not match the example.

### Merge and deploy

Merge the pull request **with a merge commit** (GitHub's "Create a merge
commit"), not "Squash and merge" or "Rebase and merge". A merge commit
records that the release is in your history. Squashing or rebasing loses
that, so the next update would try to merge the same changes again and
conflict.

The merge to `main` deploys dev by itself: in your repository's
**Actions** tab, wait for the **Deploy platform** run to go green. Check
dev (the version, below, and your apps), then deploy prod:

```bash title="Laptop"
gh workflow run deploy.yml -R QualiSoft/platform -f environment=prod
```

## Check which version runs

On a server, as root:

```bash title="Dev or prod server, as root"
quarantine version
```

```text
platform 1.8.0
a1b2c3d
```

The first line is the platform release in the server's checkout. The second
is the commit the checkout is on; it ends in `-dirty` if the checkout has
changes nobody committed.

## Go back

To undo a release, revert the pull request's merge commit, again through a
pull request. Find the merge commit on `main`:

```bash title="Laptop, in qualisoft-platform"
git switch main && git pull
git log --first-parent --merges --oneline -5
```

Take the hash of the line `Merge pull request #… from QualiSoft/upgrade/core-v1.8.0`,
then:

```bash title="Laptop, in qualisoft-platform"
git switch -c revert-core-v1.8.0
git revert -m 1 --no-edit <merge-commit>
git push -u origin HEAD
gh pr create --fill
```

Merging it deploys dev with the old platform code; deploy prod by hand as
above.

A revert puts the files back. It does not undo what the release already did
on the servers. If a release note says a release changes data, for example
upgrading Zitadel or Postgres to a version that migrates its database, going
back is not safe; the note says so, and what to do instead.

To take the same release again later, revert your revert first. Merging the
tag again does nothing, because git sees it as already merged.

## If git reports a conflict

A conflict during `git merge` means a platform file was changed in your
repository, and the release changes the same lines. `core update` undoes the
merge for you and lists the files; go on with the second step below. If you
merged by hand, stop the merge first:

```bash title="Laptop, in qualisoft-platform"
git merge --abort
```

Then list the platform files you changed since the release you are on. The
first line finds that release, the newest tag in your history, and the
second line prints it (`v1.7.0` here). The diff leaves out the paths that
are yours:

```bash title="Laptop, in qualisoft-platform"
old=$(git describe --tags --abbrev=0)
echo "$old"
git diff --stat "$old" HEAD -- . \
  ':(exclude)environments/' ':(exclude)catalog.org.yaml' ':(exclude)apps/first-party/' \
  ':(exclude)extensions/' ':(exclude).sops.yaml' ':(exclude).github/workflows/deploy.yml'
```

Every file it lists is a change to the platform. For each one, move the
change to a file you own (see
[What is yours and what is the platform's](what-goes-where.md)) and put the
platform file back as it was. In the same terminal, so that `$old` is
still set:

```bash title="Laptop, in qualisoft-platform"
git switch -c restore-platform-files
git checkout "$old" -- <file>
```

Commit, open a pull request, merge it, and take the release again. If the
change cannot live in a file of yours, propose it to the platform instead
(an issue or pull request on QuarantineAl/platform).

## Skipping versions

You can go straight from `v1.7.0` to `v1.9.0`: merge `v1.9.0` and nothing in
between. Read every release note in between first, and do every "Do this by
hand" step they list, in order. `core update` prints all of those steps,
oldest first.
