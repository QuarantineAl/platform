# `quarantine core update` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A laptop command that merges a core release tag into an organization's repo on a new branch and prints the release's "Do this by hand" notes.

**Architecture:** `lib/coreupdate.sh` holds small functions plus `cmd_core`. `bin/quarantine` dispatches `core` right after `require_bash4`, before `require_cmd docker …`, sourcing only `lib/common.sh` and `lib/coreupdate.sh`'s needs. Tests drive it against local bare repos.

**Tech Stack:** bash ≥ 4.4, git. No yq/docker/sops/flock.

**Spec:** `docs/superpowers/specs/2026-11-30-core-update-design.md`

## Global Constraints

- Command: `quarantine core update [vX.Y.Z|X.Y.Z]`; branch name `upgrade/core-vX.Y.Z`.
- Release tags are exactly `^v[0-9]+\.[0-9]+\.[0-9]+$`, listed from `upstream` with `git ls-remote --tags --refs`.
- Every refusal changes nothing in the repo and says what to do instead.
- Comments short and readable by a newcomer. No Co-Authored-By trailers in commits.
- New version 1.3.0 (VERSION, CHANGELOG, start guide per `docs/releasing.md`).

## Review Focus

- Version compare must be numeric: `1.10.0` > `1.9.0` (test in Task 1).
- A local tag with the chosen name that points elsewhere than upstream's: refuse rather than merge the wrong commit (compare with the `ls-remote` sha; test in Task 2).
- Run from a subfolder of the repo works (test in Task 2).
- The org repo has untracked files only: allowed (test in Task 2).
- CHANGELOG entry without a "Do this by hand" heading prints "(no notes)" rather than nothing (test in Task 1).

---

### Task 1: Helpers and early dispatch

**Files:**
- Create: `lib/coreupdate.sh`
- Modify: `bin/quarantine` (source + dispatch before `require_cmd`; `core` in `_QUARANTINE_CORE_COMMANDS`, `main` case, `usage`)
- Test: `tests/test_core_update.sh`

**Interfaces (Produces):**
- `cu_version_gt <a> <b>` → exit 0 when X.Y.Z `a` > `b` (no `v`).
- `cu_newest_tag` → reads tag names on stdin, prints the highest release tag (`vX.Y.Z`), ignores others.
- `cu_by_hand_notes <changelog-file> <from> <to>` → prints, oldest first, `== X.Y.Z ==` then the body of `### Do this by hand` for every `## X.Y.Z` with from < X.Y.Z ≤ to.

- [ ] Test: `cu_version_gt 1.10.0 1.9.0` true, `1.2.0 1.2.0` false; `cu_newest_tag` on `v1.2.0 v1.10.0 v1.3.0-rc1 org-1 v1.9.9` → `v1.10.0`; notes from a fixture changelog (1.0.0..1.3.0, 1.2.0 lacking the heading → `(no notes)`) for from=1.0.0 to=1.3.0 list 1.1.0, 1.2.0, 1.3.0 in that order.
- [ ] Run `bash tests/test_core_update.sh` → fails (no lib).
- [ ] Implement; tests source `lib/common.sh` and `lib/coreupdate.sh` directly.
- [ ] Run → passes. Commit.

### Task 2: `cmd_core update` flow

**Files:** Modify `lib/coreupdate.sh`; Test `tests/test_core_update.sh`.

Fixture: `upstream.git` (bare) with tags v1.0.0, v1.1.0, v1.2.0 — each with `VERSION`, `CHANGELOG.md`, `.github/workflows/deploy.yml.example` (header line, blank line, body; body changes in v1.2.0), a `core.txt` file. `origin.git` (bare) seeded from v1.0.0 plus `deploy.yml`. Org clone has `upstream` remote. Run the real `bin/quarantine` with `PATH` = a temp dir of symlinks to only the tools used (bash, git, coreutils/sed/awk/grep/sort/…) — no docker/sops/flock/yq.

- [ ] Tests (each from a fresh clone):
  - no arg → on `upgrade/core-v1.2.0`, `VERSION`=1.2.0, HEAD is a merge (2 parents, first is old main), a second commit copied `deploy.yml`; output has notes for 1.1.0 and 1.2.0 and `git push -u origin HEAD`.
  - `v1.1.0` and `1.1.0` → branch `upgrade/core-v1.1.0`; no deploy.yml commit when unchanged.
  - refusals (exit ≠ 0, still on `main`, HEAD unchanged, no new branch): `v1.0.0` (not newer), `v9.9.9` (missing; output lists `v1.2.0`), dirty tracked file, on another branch, local main behind origin, no `upstream` remote (output has `git remote add upstream`), existing `upgrade/core-v1.2.0` branch, repo `quarantine.yaml` with `core:` key, local tag `v1.2.0` pointing at a different commit.
  - untracked file only → succeeds; run from `environments/` subfolder → succeeds.
  - conflict: org main edits `core.txt` line changed in v1.1.0 → exit ≠ 0, output names `core.txt` and "If git reports a conflict", back on `main`, no merge in progress, branch deleted.
- [ ] Run → fails. Implement `cmd_core` / `cu_update`. Run → passes. `bash tests/run.sh` all ok. Commit.

### Task 3: Docs and release

**Files:** Create `docs/site/cli/core.md`; modify `docs/site/cli/index.md` (laptop caution mentions the exception), `docs/site/guides/organizations/upgrade.md` (command first, manual steps as fallback incl. the first time to 1.3.0), `CHANGELOG.md` (## 1.3.0), `VERSION`, `docs/site/guides/organizations/start.md` (tag).

- [ ] Write; `bash tests/run.sh` (test_docs, test_version) all ok. Commit.
