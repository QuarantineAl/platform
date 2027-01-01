# Releasing the platform core

For maintainers of `QuarantineAl/platform`. Organizations take a release as
described in
[Take a platform update](site/guides/organizations/upgrade.md).

## Version numbers

Versions follow [semantic versioning](https://semver.org/), `X.Y.Z`. Raise
`X` when an organization's existing setup stops working until they do
something themselves, and write that step under "Do this by hand". Raise
`Y` for something new that needs nothing from them, and `Z` for fixes only.

## Steps

`scripts/release.sh` does the steps below and checks each one. It runs on
the bash macOS ships with and needs `git`, plus `gh` to publish. Below, the
new version is `1.1.0`. Change it to yours.

**1. Prepare the release pull request.** In a checkout of the core, on an
up-to-date `main`:

```bash
scripts/release.sh prepare 1.1.0
```

It makes the branch `release/v1.1.0`, writes `VERSION`, moves the release
tags in `docs/site` to `v1.1.0`, adds an empty entry to the top of
`CHANGELOG.md`, and lists the pull requests merged since the last release.
Write the entry from that list (see [The changelog entry](#the-changelog-entry)),
replacing every `TODO(release)` line. Then:

```bash
bash tests/run.sh
git commit -am "Release 1.1.0"
git push -u origin release/v1.1.0
```

Open the pull request and merge it once CI passes.

**2. Publish.** Back on `main`:

```bash
git switch main && git pull --ff-only
scripts/release.sh publish 1.1.0
```

It refuses unless `VERSION` is `1.1.0`, the changelog entry has every
heading and no `TODO(release)` left, and `lint-and-validate` passed on that
commit. Then it tags the commit `v1.1.0`, pushes the tag, publishes the
GitHub release with the entry as its notes, and prints the commit that
organizations pin. Open the release page and check the notes.

It refuses before pushing anything when the account `gh` uses cannot push
to the repository (`gh auth switch`). If creating the release fails after
the tag is pushed, fix the cause and run the same command again: it sees
the tag on `origin` at `main`'s commit and creates only the release.

It then updates the starter repository, `QuarantineAl/platform-starter`: the
files of `templates/org/`, pinned to the new release. New organizations create
their own repository from it, so it must be public and marked as a template on
GitHub. If this step fails, the release stands; repeat it with
`scripts/release.sh starter 1.1.0`. While that repository doesn't exist, the
script says so and goes on.

## What the script does

These are the details behind each step, if you need to do one by hand.

**1. Bump `VERSION` and write the changelog entry**, in one pull request to
`main`. On your laptop, in a checkout of the core:

```bash
git switch main && git pull --ff-only
git switch -c release/v1.1.0
printf '1.1.0\n' > VERSION
```

`VERSION` holds one line, `X.Y.Z`, with no `v`. `quarantine version` prints
it as `platform 1.1.0`, and `tests/test_version.sh` fails on any other
shape. Servers read this file, not git tags: they run shallow clones of an
organization's repository, which has no tags of its own.

A release may change the pinned `sops`, `yq` and `age` versions in
`lib/versions.sh`. On a pinned server, `quarantine deploy` runs the new
release's `scripts/install-deps.sh` before its `check`, so the server has
them before anything runs with the new release.

Put the new tag in the docs, so that a new organization starts from this
release. Pages name a release in three ways: a clone (`git clone --branch`),
a raw file address (`.../platform/v1.1.0/install.sh`) and a reusable
workflow (`...yml@v1.1.0`). `tests/test_version.sh` fails if any of them
under `docs/site/` is behind `VERSION`, and if the start guide's clone and
install lines are not exactly the new tag. The sed changes them all, and
nothing else (not `CHANGELOG.md`):

```bash
grep -rlE --include='*.md' '(--branch |platform/|\.yml@)v[0-9]+\.[0-9]+\.[0-9]+' docs/site \
  | xargs sed -i.bak -E 's#(--branch |platform/|\.yml@)v[0-9]+\.[0-9]+\.[0-9]+#\1v1.1.0#g'
find docs/site -name '*.md.bak' -delete
```

### The changelog entry

Add the entry at the top of [CHANGELOG.md](../CHANGELOG.md), under the
introduction. The headings, in this order: Added, Changed, Removed, Fixed,
Do this by hand. Leave out Added or Removed when there is nothing for
them; write "Nothing." under any of the other three that has nothing:

```markdown
## 1.1.0

### Added

- What is new, in words an operator understands.

### Changed

- What is different.

### Fixed

Nothing.

### Do this by hand

Nothing.
```

"Do this by hand" is what an organization must do after merging the
release: a command to run, a file to edit in their own repository, a
database change to expect. Readers act on this part, so make every step a
real command.

Run `bash tests/run.sh`, commit, push and open the pull request. Merge it
once CI passes.

**2. Tag the merge commit on `main`:**

```bash
git switch main && git pull --ff-only
git tag -a v1.1.0 -m "v1.1.0"
git push origin v1.1.0
```

**3. Publish the release** with the changelog entry as its notes:

```bash
scripts/release.sh notes 1.1.0 > release-notes.md
gh release create v1.1.0 --verify-tag --title v1.1.0 --notes-file release-notes.md
rm release-notes.md
```

Open the release page and check that the notes show every heading of the entry.
