---
description: File ownership and workspace layout conventions for CHERI porting projects
globs: "**/*"
---

# Workspace Layout Rules

cheri-pit uses a **ports-style** layout: upstream source is ephemeral, and a completed port is
a self-contained recipe under `projects/{target}/`. No upstream source is ever committed.

## Scratch working tree (`_work/{target}/`)

- Phase 0 (setup) clones the upstream project at a **pinned ref** into `_work/{target}/`.
- This directory is **gitignored** — fixers edit it in place during the port, but it is never
  committed. It is the throwaway build/edit tree, not a deliverable.

## Port deliverables (`projects/{target}/`)

The finalizer writes the committed recipe here. The directory IS the deliverable bundle:

- `project.yaml` — metadata + deterministically-generated metrics (never hand-author metrics)
- `Dockerfile` — `ARG CHERI_LINUX_IMAGE` + `FROM ${CHERI_LINUX_IMAGE}` (as in
  `projects/EXAMPLE/Dockerfile`, so validation chooses the base); runs the `infra/deps` scripts it
  needs; clones upstream at the pinned ref; applies `cherilinux.patch`; builds; ends with
  `COPY test.sh /tmp/test.sh`
- `cherilinux.patch` — unified diff of all source changes vs the pinned ref
- `build.sh`, `test.sh` — build and test commands, usable standalone. The Dockerfile runs
  `build.sh`; `test.sh` is NOT run during the build — validation runs it afterwards with
  `docker run --rm --network=host <image> bash /tmp/test.sh`
- `PATCHES.md` — human-readable per-file rationale, keyed to `APNN` anti-pattern IDs
- `port-notes.md` — shared state bus / provenance (never delete)
- `*.log` — build/test output (gitignored)

The old per-target `prepare/patch/revert/clean` scripts and `port-deliverables.zip` are gone:
the Dockerfile + `git apply` + the `projects/{target}/` directory replace them.

## Porting guide (`guide/src/`)

- **Single source** of truth — mdBook chapters. There is no separate monolith to keep in sync.
- Only modified by `cheri-guide-updater` (Phase 8).
- Anti-pattern IDs (`APNN`) are **append-only**; new patterns get the next free number with a
  row in `guide/src/ap-table.md` and a `## APNN:` section in the owning chapter.

## Infrastructure (`infra/`)

- `infra/base` (`cheri-linux`), `infra/dev`, and `infra/deps` are **NEVER edited by agents.**
- Project-specific dependencies go in that project's own `projects/{target}/Dockerfile`.
- A new *common* purecap dependency worth reusing is recorded as an "Infra Suggestion" in
  port-notes for a maintainer to turn into an `infra/deps/build-<name>.sh` script.

## Git conventions

- During an active port, agents commit scratch-tree changes with a `CHERI-WIP:` prefix.
- Phase 8 deliverables are committed on a new branch `cheri-pit/{target}` created by the
  supervisor before dispatching the guide-updater and scribe.
- The `projects/{target}/` recipe and `guide/` updates are **separate commits**, both with
  `--author="CHERI-PIT <noreply@sift.net>"` and DCO `Signed-off-by` (`-s`).
- Each commit is tagged: `ports-v{version}` for the project recipe, `guide-v{version}` for
  the guide update. The version is read from `guide/VERSION`.
