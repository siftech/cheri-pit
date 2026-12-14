# cheri-pit

**cheri-pit** is an agent plugin that ports C/C++ projects to **CHERI purecap**
on **ARM Morello / CHERI Linux**. It drives a supervisor + sub-agent workflow that
explores a project, fixes compile-time and runtime capability-safety issues, validates
the result, and emits a reproducible port recipe.

This repository is three things in one:

1. **The plugin** (`plugins/cheri-pit/`) — the `/cheri-pit` skill, its sub-agents,
   hooks, and rules. It runs from a clone of this repository (see
   [Use the plugin](#use-the-plugin)).
2. **The CHERI Porting Guide** (`guide/`) — a versioned, citable knowledge base of
   CHERI purecap anti-patterns and their fixes, published as an mdBook.
3. **A ports collection** (`infra/` + `projects/`) — an oss-fuzz / cheribsd-ports-style
   layout where each `projects/<name>/` is a self-contained, `docker build`-reproducible
   CHERI port recipe built on a shared `cheri-linux` base image.

> **Hardware note.** CHERI purecap binaries execute only on Morello hardware (or a
> Morello model). The `/cheri-pit` plugin must be run inside the provided `dev` container,
> which supplies the Morello toolchain, purecap sysroot, and debugging tools. The
> toolchain cross-compiles on any host, but *running* tests requires a Morello machine.
> See [Infrastructure](#infrastructure).

## Repository layout

```
.plugin/marketplace.json          # this repo is its own plugin marketplace
.agent/                           # project agent settings + auto-loaded rules
plugins/cheri-pit/                # the cheri-pit plugin (skill, agents, hooks, rules)
guide/                            # the CHERI Porting Guide (mdBook)
infra/base/                       # cheri-linux base image (toolchain + sysroot)
infra/dev/                        # dev image (base + agent CLI + plugin)
infra/deps/                       # reusable purecap dependency build scripts
projects/<name>/                  # one reproducible CHERI port per directory
projects/EXAMPLE/                 # documented template for a new port entry
```

## Quick start

### Prerequisites

Clone this repository; everything below runs from inside the clone:

```bash
git clone https://github.com/siftech/cheri-pit.git
cd cheri-pit
```

The `/cheri-pit` plugin requires the CHERI Morello toolchain and purecap sysroot. These
are provided by the `dev` container. Build and launch it first:

```bash
docker compose build cheri-linux   # base image: toolchain + sysroot
docker compose build dev           # dev image: base + Node.js + agent CLI
docker compose run dev             # interactive shell at /workspace
```

Inside the container, start the agent CLI:

```bash
claude
```

All subsequent steps happen inside this session.

### Use the plugin

There is no install step. Because the agent runs from the repository root, the plugin
is enabled automatically (the repo's project settings in `.agent/settings.json` reference
its own marketplace), so `/cheri-pit` is available as soon as you trust the project when
prompted.

The repo tracks its agent config under neutral names (`.agent/`, `.plugin/`). The `dev`
container's entrypoint runs `scripts/link-runtime-dirs.sh`, which links them under the
directory names the agent runtime reads and installs a `post-checkout` git hook so new
worktrees get the same links. Outside the container, run `bash scripts/link-runtime-dirs.sh`
once after cloning.

The plugin is coupled to this repository by design: its agents read the porting guide,
validate against the JSON schemas in `projects/schema/`, and build through the shared
scripts in `scripts/`. Installed on its own, outside a clone, it has none of those, so
there is no standalone install.

### Run a port

```
/cheri-pit <target> [--cross-compile] [--resume] [hint text...]
```

| Argument | Meaning |
|----------|---------|
| `<target>` | A git URL or local path to the C/C++ project to port |
| `--cross-compile` | Build & verify the purecap binary but skip running tests (non-Morello host) |
| `--resume` | Continue a port from a previous session |
| `hint text` | Optional natural-language guidance (e.g. "disable TLS and shared modules") |

The source is cloned at a pinned ref into a gitignored scratch dir (`_work/`); the agents
edit it in place. On success, the deliverables are extracted into `projects/<name>/` —
the scratch source is never committed.

### Reproduce a port

Every committed port is a standalone Docker build on the local `cheri-linux` base image:

```
scripts/build-port.sh <name>
```

This builds the base image if it is not already present, then builds the port — clone the
pinned upstream ref, apply `cherilinux.patch`, build purecap, verify the
`EF_AARCH64_CHERI_PURECAP` ELF flag — and runs the port's `test.sh` in the result.
Running the tests requires Morello hardware; pass `--no-test` to build only, or
`--rebuild-base` to rebuild the base first. The base image is built locally from
`infra/base`; it is not published to a registry.

### Keep your own ports

A finished port is committed to the clone you ran it in. At the end of a port, cheri-pit
creates a branch `cheri-pit/<name>`, commits the recipe (`projects/<name>/`) and its
porting-guide updates as two commits, bumps `guide/VERSION`, and tags the commits
`ports-vX.Y.Z` and `guide-vX.Y.Z`. It never pushes.

This repository does not accept external contributions, so those commits stay in your
copy. To keep them, work in your own fork and push there:

```bash
git remote rename origin upstream             # SIFT's repository, for updates
git remote add origin <your-fork-url>
git push origin cheri-pit/<name>              # the port branch
git push origin ports-vX.Y.Z guide-vX.Y.Z     # its tags, if you want them
```

When you take updates from SIFT's repository, expect overlap with your own work:

- SIFT's ports use the same `ports-v` / `guide-v` numbering as yours, so the same tag name
  can mean different commits. Fetch with `git fetch upstream --no-tags` to keep your tags
  intact.
- Merging `upstream/main` will usually conflict in `guide/VERSION`, and in the guide if both
  sides added anti-patterns: new `APNN` ids are allocated from the next free number on each
  side. Keep SIFT's numbering, renumber your additions after it, and update the
  `anti_patterns:` entries in your `project.yaml` files that cite them.
  `python3 scripts/ci/check_ap_table.py` and `python3 scripts/ci/validate_projects.py`
  catch anything missed.

## The CHERI Porting Guide

The guide in `guide/` documents CHERI purecap anti-patterns drawn from the CHERI
literature and every anti-pattern the project has encountered (`APNN` identifiers,
append-only and stable for citation), with detection,
signal codes, and root-cause fixes. Build it locally:

```
cd guide && mdbook serve   # http://localhost:3000
```

The published version is at the project's GitHub Pages site. Query it from the command
line (used by the agents) with `kb-query.sh --pattern AP17` / `--keyword alignment` /
`--project <name>`.

## Infrastructure

- **`infra/base`** — `cheri-linux`: the Morello SDK toolchain + musl purecap sysroot +
  core build tools. Built locally (`docker compose build cheri-linux`); every port builds
  `FROM` it.
- **`infra/dev`** — the development image: `cheri-linux` + Node.js + the agent CLI + this
  plugin, for *performing* ports. `docker compose run dev`.
- **`infra/deps`** — reusable scripts that build common purecap dependencies (PCRE2,
  expat, libyaml, re2c). Per-project Dockerfiles run only the ones they need, so each
  port image stays self-contained.

## Versions

The tool, the guide, and the ports are tagged separately. See
[docs/versioning.md](docs/versioning.md) for what each tag stream means and how to find
the state of the repository that produced a given port.

## Maintenance

cheri-pit is developed and maintained by [SIFT](https://sift.net). This repository is
published for use; it is not set up to accept external contributions.

## Citation

If you find this repo helpful, please cite our paper as follows:

```bibtex
@inproceedings{Benkler_2026,
  title     = {Agentic Software Porting: Lessons from the CHERI-PIT},
  author    = {Benkler, Noam and Johnston, Steven and Lide, David and Randal, Allison and
               Valovage, Mark and Thomsen, Dan and Li, Jason and Watson, Robert and
               Musliner, David},
  booktitle = {Proceedings of the 2nd International Workshop on AI for Software Modernization},
  series    = {AISM '26},
  publisher = {ACM},
  year      = {2026},
  month     = oct,
  pages     = {69--72},
  doi       = {10.1145/3843775.3844551},
  url       = {https://dl.acm.org/doi/10.1145/3843775.3844551}
}
```

## License

This repository is licensed under the [MIT License](LICENSE). **Per-project port patches
under `projects/*/cherilinux.patch` are derivative works of their upstream projects and
are governed by those projects' licenses** — see [NOTICE](NOTICE) and each
`project.yaml`'s `license:` field.

## Acknowledgment

This material is based upon work supported by DARPA and NIWC PAC under Contract
No. N66001-25-C-4001.

Disclaimer: Any opinions, findings and conclusions or recommendations expressed in
this material are those of the author(s) and do not necessarily reflect the views of
DARPA and NIWC PAC.

**DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.**
