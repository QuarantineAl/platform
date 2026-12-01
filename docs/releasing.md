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

Below, the new version is `1.1.0`. Change it to yours.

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
awk -v v="## 1.1.0" '$0 == v {on = 1; next} /^## / {on = 0} on' CHANGELOG.md > release-notes.md
gh release create v1.1.0 --title v1.1.0 --notes-file release-notes.md
rm release-notes.md
```

Open the release page and check that the notes show every heading of the entry.
