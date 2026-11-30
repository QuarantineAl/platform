# `quarantine core update`: take a core release with one command

Date: 2026-11-30. Status: approved.

## Why

An organization takes a core release by hand, following
[Take a platform update](../../site/guides/organizations/upgrade.md). That
means about ten commands, plus remembering to read every release's "Do this
by hand" note. The command below does the mechanical part and prints the
notes. A person still reads the notes, runs the tests and opens the pull
request.

## Goals

- `quarantine core update` takes the newest core release.
  `quarantine core update v1.3.0` (or `1.3.0`) takes that one.
- It runs on a laptop, in the organization's repo. It needs git and bash
  4.4, not docker, sops, age or flock.
- It stops after the local merge and prints what to do next.
- Later, under the pinned-core layout, the same command bumps
  `core.version` and `core.commit` instead of merging.

## Non-goals

- Pushing, opening the pull request or running the tests. The person reads
  the "Do this by hand" notes first, then does these.
- Resolving merge conflicts.
- Running on a server. `quarantine upgrade` is the server command and is
  unchanged.
- The pinned-core bump itself. It is built with the pinned layout (step 4
  of the pinned-core design); until then the command refuses that layout.

## Anti-goals

- Leaving the repo half-merged or on a branch the person did not ask for
  after a refusal or a conflict.
- Taking a tag that is not a core release (an organization's own tags, a
  pre-release).

## Approaches

1. **A new `lib/coreupdate.sh`, dispatched from `bin/quarantine` before the
   server checks.** Picked: one entry point, the logic in small testable
   functions, and the pinned-core switch is one function.
2. Inline in `bin/quarantine`: follows the other commands, but adds about
   150 lines to a 1,900-line file and the early dispatch is awkward.
3. A separate `bin/quarantine-core-update` script: clean, but a second entry
   point people have to discover.

## Behaviour

In order. Every refusal says what to do instead, and changes nothing.

1. Work in the git repo that holds the current directory.
2. Layout: if the repo's own `quarantine.yaml` has a `core:` key, refuse
   ("pinned layout not supported by this version yet"). Otherwise merge.
3. Refuse unless on `main` with no changes to tracked files.
4. Fetch `origin main`; refuse unless `main` equals `origin/main`.
5. Refuse if there is no `upstream` remote, and print the `git remote add`
   line from the guide.
6. List release tags on `upstream` (`git ls-remote`, `vX.Y.Z` only), then
   fetch them.
7. Current version: the `VERSION` file. Target: the argument, or the
   highest release tag. Refuse a target that does not exist (show the
   newest few) or is not newer than the current version.
8. Refuse if the tag is already in `main`'s history (a revert of it was
   merged; the guide says to revert the revert), or if the branch
   `upgrade/core-vX.Y.Z` already exists.
9. `git switch -c upgrade/core-vX.Y.Z` and `git merge --no-ff --no-edit` the
   tag. On a conflict: list the conflicting files, `git merge --abort`,
   switch back to `main`, delete the branch, and point at "If git reports a
   conflict" in the guide.
10. Copy `.github/workflows/deploy.yml.example` (below its header) to
    `deploy.yml`, and commit only if that changed something.
11. Print the "Do this by hand" part of every release after the current
    version up to the target, oldest first, from `CHANGELOG.md` at the tag.
12. Print the next steps: read the notes, `bash tests/run.sh`,
    `git push -u origin HEAD`, `gh pr create --fill`, merge with a merge
    commit.

## Constraints

- The first time, an organization takes the release that adds this command
  by hand: its repo runs the CLI from its own copy of the core.
- Commits use the person's own git identity and add no trailers.

## Left to the builder

- Test setup: a local bare repo as `upstream` and another as `origin`; a
  test runs the command with a `PATH` that has no docker, sops or flock.
- How the help text and the CLI docs page are worded.
