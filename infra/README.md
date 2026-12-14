# infra/

Build infrastructure for cheri-pit ports. Two images and a set of reusable dependency scripts.

```
infra/
├── base/Dockerfile      # cheri-linux — the lean purecap build base
├── dev/Dockerfile       # cheri-pit-dev — base + Node + agent CLI + mdBook
└── deps/                # reusable purecap dependency providers
    ├── build-dep.sh     # GENERIC: build+install any previously-ported library from its baked recipe
    ├── build-pcre2.sh   # tarball providers (download upstream release, build, install)
    ├── build-expat.sh
    ├── build-libyaml.sh
    └── build-re2c.sh
```

## `cheri-linux` (base)

The Morello SDK toolchain + musl purecap sysroot + core C/C++ build tools. **No** project
dependencies, **no** language runtimes, **no** agent tooling. Every `projects/<name>/Dockerfile`
builds `FROM cheri-linux`. The `deps/` scripts are baked in at `/opt/cheri-deps/`, and the recipe
of every **library** port (see below) is baked at `/opt/cheri-deps/recipes/<name>/`.

```sh
# Build context is the REPO ROOT (so the base can bake infra/deps/ AND library recipes from
# projects/); a root .dockerignore keeps it lean:
docker build --network=host -t cheri-linux:latest -f infra/base/Dockerfile .
# or: docker compose build cheri-linux
```

### Build host architecture (amd64 and arm64)

The base builds on both **arm64** (Morello) and **amd64** (x86-64) hosts. BuildKit is required
(it sets `TARGETARCH`); the command above uses it by default, and a non-BuildKit build fails
loudly rather than guessing the host arch. The pinned Morello SDK digest is a multi-arch manifest
list, so the daemon pulls the matching SDK automatically, and the default 1.9 toolchain installs
the host-matching Arm clang 15 release — **arm64**: `morello/linux-aarch64-release-1.9`
(`b549f16…`); **amd64**: `morello/linux-release-1.9` (`c1a5a1b…`). Both releases are built from the
same clang 15 source commit (`1515185…`), so the two images carry the same compiler. Resolve the
current branch heads with:

```sh
git ls-remote https://git.morello-project.org/morello/llvm-project-releases.git \
  refs/heads/morello/linux-aarch64-release-1.9 refs/heads/morello/linux-release-1.9
```

The x86 release is an Android-flavoured clang whose built-in defaults differ from the arm64
release's, and several build steps (musl's `configure`, the runtimes/libc++ CMake builds, and any
port that does not pass explicit flags) rely on those defaults — so on **amd64** the build patches
the x86 clang to behave like the arm64 one. Three amd64-only grafts/shims (all skipped on arm64,
where the release already behaves this way; see `infra/base/Dockerfile` steps 1b/1c):

- **Purecap runtime** — graft the `aarch64-unknown-linux-musl_purecap` per-triple runtime dir
  (`clang_rt.crtbegin/crtend.o`, `libclang_rt.builtins.a`) from the arm64 release. The x86 release
  ships that per-triple runtime only for x86/Android targets, so without it clang cannot resolve the
  purecap crt/builtins and every purecap link fails.
- **Resource headers** — replace the x86 clang's resource-dir `include/` with the arm64 release's.
  The x86 headers are Android-patched (a different `<stdatomic.h>`, extra `omp.h` etc.), which would
  change the object code of any port using C11 atomics.
- **Link + target defaults** — a clang config file (`/morello/llvm/morello-x86.cfg`) loaded via
  `--config` from shims installed over `clang.real`/`clang++.real` (which `clang`/`clang++`, the
  Android Go `compiler_wrapper`, exec). It sets the arm64 release's defaults: `-fuse-ld=lld`,
  `--rtlib=compiler-rt`, `-stdlib=libc++`, and default target `aarch64-unknown-linux-gnu`
  (x86 defaults to `/usr/bin/ld` + libgcc + libstdc++ + x86_64). `--config` options are exempt from
  `-Werror=unused-command-line-argument`, so they do not break compile-only steps, and an explicit
  `--target`/`--sysroot`/`-rtlib`/`-stdlib` on the command line still wins — so the guide's purecap
  flags and the CMake toolchain files are unaffected. Without this, musl's `configure` link probes
  (which use the compiler's *default* target) decide `--local-caprelocs=elf=no` and `LIBCC=libgcc`
  on x86, producing a libc.so that SIGSEGVs (`SEGV_CPERR`) on Morello. The config's default
  `--sysroot` points at the GNU Morello aarch64 glibc only so the default-target `__GLIBC__` probe
  (which has no explicit sysroot) finds `<stdlib.h>` — the arm64 host gets this from `/usr`.

With these, the x86 clang's driver link lines and musl's `config.mak` match the arm64 release
(only the resource-dir path, `lib64` vs `lib`, and the `.comment` version string differ), and the
x86-built libc.a/libc.so/libc++.so are byte-identical to the arm64-built ones apart from
`.comment`. The x86 release also bundles an `lldb` linked against bullseye's `libpython3.9` (absent
on trixie); like the GNU Morello `gdb`'s `libncurses`, it is a known, allow-listed host tool that
cannot start — see the `ldd` audit. The `MORELLO_TOOLCHAIN=1.8` fallback is NOT given these
defaults (out of scope); it uses the SDK's own clang-14 and may mislink on amd64.

A purecap binary built on **either** host is AArch64 CHERI purecap and still **runs only on
Morello** (or a Morello model) — building on x86 cross-compiles; it does not let purecap code run
on x86. The build-time `ldd` audit selects host tools by the image's own glibc loader (derived in
the build, not hard-coded per arch) and fails if it selects zero tools or finds an off-arch tool,
so it cannot pass vacuously on either architecture.

## `cheri-pit-dev` (dev)

`cheri-linux` + Node.js + the agent CLI + mdBook — what you run to *perform* ports. The plugin is
not baked in; mount the repo, and the entrypoint (`dev/entrypoint.sh` →
`scripts/link-runtime-dirs.sh`) exposes `.agent/settings.json` so it auto-enables the plugin.
See `compose.yml`.

## `deps/` providers

A provider builds one purecap dependency and installs it into the sysroot (default prefix
`/morello/musl`). Two kinds:

- **Tarball providers** `build-<name>.sh` (pcre2, expat, libyaml, re2c) — download an upstream
  release and build it. Maintainer-authored, one script per dep.
- **The generic `build-dep.sh <name>`** — builds a **previously-ported library** from its baked
  recipe at `/opt/cheri-deps/recipes/<name>/` (clone@ref → apply patch → run the port's `build.sh`
  → run its `install.sh`). One script serves every library.

Use either from a project Dockerfile (`RUN /opt/cheri-deps/build-pcre2.sh` /
`RUN /opt/cheri-deps/build-dep.sh zlib`) or interactively in the dev image.

### How a port becomes a reusable dependency (self-registration)

A port is a **library** iff it ships `projects/<name>/install.sh` (⇔ `kind: library`). That marker
is all it takes: the base's recipe stage bakes every such port's recipe into
`/opt/cheri-deps/recipes/`, so after the next base rebuild any port can `deps: [<name>]` and
`RUN /opt/cheri-deps/build-dep.sh <name>`. **No `infra/` edit is needed for a new library** — this
is the one case where new capability arrives purely through agent-authored `projects/<name>/`
files. Applications (no `install.sh`) are never baked, keeping the base lean.

Adding a new **tarball** provider still means dropping a `build-<name>.sh` here and rebuilding
`cheri-linux`. **Agents never edit `infra/`** — for a tarball dep they record an "Infra Suggestion"
in port-notes for a maintainer; for a library dep they simply ship the port's `install.sh`.
