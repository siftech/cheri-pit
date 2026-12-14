# projects/

The ports collection. Each `projects/<name>/` is a self-contained, reproducible CHERI purecap
port of one upstream C/C++ project — a *recipe + patch*, never the upstream source itself.

## Anatomy of a port entry

```
projects/<name>/
├── project.yaml        # metadata + deterministically-generated metrics (see schema/)
├── Dockerfile          # FROM ${CHERI_LINUX_IMAGE}; deps; clone@pinned-ref; apply patch; build; verify ELF
├── cherilinux.patch    # the CHERI port patch (git diff against the pinned upstream ref)
├── build.sh            # configure + build (invoked by the Dockerfile; usable standalone)
├── test.sh             # test runner (run on Morello hardware)
├── install.sh          # library ports only: installs the port for ports that depend on it
├── PATCHES.md          # human-readable per-file rationale, keyed to APNN anti-pattern IDs
└── port-notes.md       # provenance: decisions, anti-patterns hit, results, session log
```

| File | Purpose |
|------|---------|
| `project.yaml` | Metadata + deterministically-generated metrics. `schema/project.schema.json` is the contract it must satisfy (CI-enforced); `EXAMPLE/project.yaml` is annotated |
| `Dockerfile` | `ARG CHERI_LINUX_IMAGE` + `FROM ${CHERI_LINUX_IMAGE}`; runs the `infra/deps` scripts it needs; clones upstream at the pinned ref; applies the patch; builds; ends with `COPY test.sh /tmp/test.sh` |
| `cherilinux.patch` | The CHERI port patch (a git diff against the pinned upstream ref) |
| `build.sh` | Configure + build commands (invoked by the Dockerfile; usable standalone) |
| `test.sh` | Test runner. Not run during the build — run afterwards in the built image |
| `install.sh` | Present iff `kind: library`: lets other ports list this one in `deps:` |
| `PATCHES.md` | Human-readable, per-file rationale keyed to `APNN` anti-pattern IDs |
| `port-notes.md` | Working notes / provenance for the port |

`EXAMPLE/` is an annotated skeleton — copy it to start a new port by hand.

## Status

`status: wip` is a complete recipe that has not yet been validated. `status: ported` is earned
only by the CI validation job, which builds the committed recipe, runs its tests on Morello
hardware, and records a `validation` block. A recipe edited after validation no longer matches
its recorded `recipe_hash` and fails the corpus check.

## Reproducing a port

```sh
scripts/build-port.sh <name>
```

This builds the `cheri-linux` base image if it is not already present, then builds the port —
clone the pinned upstream ref, apply `cherilinux.patch`, build purecap, verify the
`EF_AARCH64_CHERI_PURECAP` ELF flag — and runs `test.sh` in the result. Running the tests
requires Morello hardware; pass `--no-test` to build only. `--rebuild-base` forces a fresh base.

## Adding a port

The easy way — let the plugin generate the whole entry:

```
/cheri-pit https://github.com/owner/project.git
```

By hand: copy `EXAMPLE/`, fill in `project.yaml` (pin the upstream `ref`!), write the `Dockerfile`
(run any `/opt/cheri-deps/build-*.sh` you need), produce `cherilinux.patch`, and document changes
in `PATCHES.md`.

## Rules

- **No upstream source is committed** — only the recipe and the patch. Pin the upstream `ref`
  (a commit SHA) in `project.yaml` so the patch always applies.
- **Never suppress CHERI warnings** (`-Wno-cheri-*`) or weaken tests. Fixes must address the root
  cause. See `plugins/cheri-pit/rules/cheri-prohibited-fixes.md`.
- Every `APNN` referenced in `project.yaml`'s `anti_patterns:` must exist in the
  [guide](../guide/) (CI cross-checks this).
- The upstream project's license goes in `project.yaml`'s `license:` field — the patch is a
  derivative work governed by that license, not by this repository's MIT license.
