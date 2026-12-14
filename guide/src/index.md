# The CHERI Purecap Porting Guide

A field guide to porting C/C++ software to **CHERI purecap on ARM Morello / CHERI Linux**:
the toolchain, the capability model, and a catalogue of every anti-pattern this project has
encountered — each with how to detect it, the fault it produces, and the root-cause fix.

It is written to be useful to both human porters and the `cheri-pit` agents that consume it
(via `kb-query.sh`). Anti-patterns carry stable `APNN` identifiers that are **append-only** —
safe to cite from code comments, commit messages, and `project.yaml` files.

> Guide version {{#include ../VERSION}}
> — see [Versions and tags](https://github.com/siftech/cheri-pit/blob/main/docs/versioning.md)
> for what guide versions mean.

## How this guide is organised

| Chapter | Content |
|---------|---------|
| [Anti-Pattern Quick Reference](ap-table.md) | One-line lookup for all anti-patterns (detect / signal / fix / guard) |
| [Compile-Time Anti-Patterns](anti-patterns-compile.md) | Patterns caught by the compiler (pointer-integer casts, alignment, type-punning, …) |
| [Runtime Anti-Patterns](anti-patterns-runtime.md) | Patterns that compile clean but fault at runtime (tags, bounds, permissions, MAP_SHARED) |
| [Subobject-Safe Bounds](anti-patterns-subobject.md) | Patterns surfaced by `-cheri-bounds=subobject-safe` |
| [Debugging CHERI Faults](debugging.md) | The strace / GDB / intrinsics workflow for diagnosing faults |
| [Project Notes & Prior Art](project-notes.md) | musl differences, per-project lessons, and a difficulty comparison |

## Environment and Toolchain

### Compiler and Flags

```
CC      = /morello/llvm/bin/clang
TARGET  = aarch64-linux-musl_purecap
CFLAGS  = -march=morello -mabi=purecap --sysroot=/morello/musl \
           -rtlib=compiler-rt --target=aarch64-linux-musl_purecap
LDFLAGS = -fuse-ld=lld -march=morello -mabi=purecap \
           --sysroot=/morello/musl -rtlib=compiler-rt \
           --target=aarch64-linux-musl_purecap
CHERI_WARN = -Wcheri -Wcheri-capability-misuse -Wcheri-provenance
```

- **Subobject-safe bounds** (`-Xclang -cheri-bounds=subobject-safe`) tightens capability bounds to struct members. Enable for thorough ports.
- **Linking**: both static (`-static`) and dynamic work. `dlopen()`/`dlsym()` work with dynamic builds. Static produces self-contained binaries; dynamic requires `/lib/ld-musl-aarch64_purecap.so.1`.
- **Dynamic C++ binaries need `-Wl,-rpath,/morello/musl/lib`.** The purecap `libc++.so.1` exists only in
  the sysroot (`/morello/musl/lib`), and the musl loader does not search that directory by default.
  Without the RUNPATH the binary links cleanly and then fails at startup with `Error loading shared
  library libc++.so.1: No such file or directory`, followed by a series of `Error relocating ./prog:
  _ZNSt3__1...: symbol not found` lines. That looks like a symbol or ABI bug, but the cause is the
  search path. Embed the rpath in the link flags rather than setting `LD_LIBRARY_PATH` in test.sh,
  because harness/smoke commands do not inherit it. Pure-C dynamic binaries do not need it
  (`libc.so` is the loader itself). Confirmed by a probe and in PX4-Autopilot v1.17.0. For CMake,
  put it in the toolchain file's `CMAKE_EXE/SHARED_LINKER_FLAGS_INIT`; `*_INIT` values only seed a
  **fresh** cache, so delete the build directory after changing them.
- **`-lunwind`** may be needed for static purecap builds with pthreads.
- **C++ exceptions have a toolchain defect on BOTH 1.8 and 1.9**: throwing a standard-library
  exception crashes when libc++abi/libunwind are linked **shared**, and also when the binary is
  linked **fully static**. The working configuration is static libc++abi + libunwind with a
  **dynamic** libc++ — link the unwinder and C++ ABI statically but keep libc++ dynamic:
  `-Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic`. `toolchain-probe.sh` exercises this (its `throw-shared`
  and `throw-static` cases fault; `throw-mixed`, the recipe above, passes).
- **musl libc** — no `execinfo.h`/`backtrace()`. Default thread stack 128KB.
- **Clang 15.0.0** (Morello LLVM 1.9 fork, `llvm-project` `1515185`). Use
  `-Wno-unknown-warning-option` for GCC-specific flags. Clang 15 is stricter than the old Clang 14
  about `-Wstrict-prototypes` (old-style empty-parameter declarators now error under `-Werror`); a
  project that sets `-Werror -Wstrict-prototypes` itself may need `-Wno-strict-prototypes` applied
  *after* its own flag — see `projects/cfs/PATCHES.md` for how cfs handles it.
- **Base image (`cheri-linux`)**: Debian 13 (trixie) userland — host GCC 14, Python 3.13, CMake 3.31,
  autoconf 2.72, automake 1.17, libtool 2.5.4. The Morello toolchain is **LLVM 1.9 by default**:
  Clang 15.0.0 (release `b549f16`, source `1515185`) + musl `morello-release-1.9.0` (`64ae92a`),
  built against kernel headers `morello-release-1.8.0` (`c8ec886`). To build on the previous
  toolchain, pass `--build-arg MORELLO_TOOLCHAIN=1.8` (Clang 14.0.0 `ae1b1aad` + musl 1.8.1, the
  pinned SDK's `/morello` as-is). System `pip install` works (`PIP_BREAK_SYSTEM_PACKAGES=1`), but
  prefer Debian `python3-*` packages via apt, or a venv, in new ports. Port builds and tests run with
  host networking.

### Build System Tips

- **Make**: override `CC`, `LDFLAGS` on command line. For `CFLAGS`, check whether the Makefile defines its own (with `-Werror`, `-Wall`, etc.): if so, prefer `EXTRA_CFLAGS=` to inject purecap flags additively rather than overriding `CFLAGS=` (which loses the project's own settings). Also set `AFLAGS` for `.S` files. Seen in dtc.
- **CMake**: use toolchain file (via `-DCMAKE_TOOLCHAIN_FILE`) with `CMAKE_C/CXX_COMPILER_WORKS TRUE` (or `..._FORCED TRUE`) to skip the try-compile probe. **C++ projects**: when using `CMAKE_CXX_COMPILER_WORKS TRUE`, CMake also skips implicit C++ runtime library detection, causing undefined `__cxa_*` / `operator new` / `__gxx_personality_v0` link errors. Add `-lc++ -lc++abi -lunwind` to `CMAKE_EXE_LINKER_FLAGS` (and `CMAKE_SHARED_LINKER_FLAGS` for shared builds) in the toolchain file. Seen in PX4-Autopilot v1.16.2. For a **dynamic** C++ link, use the exception-safe split from Compiler and Flags together with the rpath above: `-Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic` (PX4-Autopilot v1.17.0, which also adds `-rdynamic -ldl` so its `dyn` command can dlopen modules).
- **Pin pkg-config to the purecap sysroot, or a CMake `find_package` drags host libs into the link.** CMake's `FindOpenSSL` (and any `find_package` with a pkg-config fallback) reads the HOST `.pc` file when pkg-config is unconstrained, and splices its `Libs.private` into the purecap link. curl 8.20.0's build failed with `ld.lld: error: unable to find library -lzstd` — the host `openssl.pc` `Libs.private` (`-L/usr/lib/aarch64-linux-gnu -lz -lzstd -ldl -pthread`) leaked a nonexistent purecap `-lzstd`, even though `-DCURL_ZSTD=OFF` was already correct. Confine pkg-config to the purecap sysroot so it finds no host `.pc` and the find falls back to `OPENSSL_ROOT_DIR`/`ZLIB_ROOT`: `PKG_CONFIG_LIBDIR=/morello/musl/lib/pkgconfig:/morello/musl/share/pkgconfig PKG_CONFIG_SYSROOT_DIR=/morello/musl PKG_CONFIG_DIR=`. Generalizes to any CMake find that consults host pkg-config (OpenSSL, zlib, libxml2, …).
- **A host-include leak ahead of `--sysroot` can poison a `configure` works-probe and silently drop a whole language binding.** Some autoconf projects run a compile-test (e.g. `checking if $CXX works`) that force-prepends their own `-I${includedir}` *before* `--sysroot=/morello/musl`. If `${includedir}` resolves to a HOST path, the probe's `<stdlib.h>`/`<stdio.h>` binds to host glibc (which needs the absent `bits/libc-header-start.h`), the hello-world fails, and `configure` concludes the compiler cannot compile — then **silently** disables the feature (sets `CXX=""`, `cf_with_cxx=no`, etc.). The real build later invokes an **empty** compile command (`/bin/sh: -DHAVE_CONFIG_H: not found`, Error 127) — a failure that looks nothing like its cause. ncurses 6.4 hits this exactly: under the default `--prefix=NONE` its include-dir probe sets `includedir=/usr/include`, so `-I/usr/include` lands ahead of the sysroot and the whole C++ binding is dropped. Fix: give `configure` a **non-NONE prefix inside the sysroot** — `--prefix=/morello/musl` — which makes `includedir=${prefix}/include` (the purecap sysroot's own consistent headers) and skips the host-include probe. `--includedir=` alone does NOT help when the probe is gated on `prefix==NONE`. The build need not `make install`, so `--prefix` only affects compiled-in default paths a test.sh/Dockerfile already overrides. Generalizes to any configure works-probe that injects an include dir ahead of `--sysroot`; same family as the pkg-config host-`.pc` leak above.
- **Audit for hardcoded linker selection that overrides lld.** The **last `-fuse-ld` wins** — a CMake superbuild that unconditionally probes for GNU `gold` (`-fuse-ld=gold`) will override the toolchain's `-fuse-ld=lld`. gold cannot process Morello capability relocations (`ld.gold: error: Invalid/unrecognized reloc reloc 57347`, R_MORELLO_*). Guard the gold probe for the CHERI config (e.g. marker in the toolchain file + `if(... NOT MARKER)`). Seen in PX4-Autopilot. **First check whether the probe is a cache option you can turn off from the command line.** PX4's probe is `CMAKE_DEPENDENT_OPTION(USE_LD_GOLD ...)`, and at v1.17.0 `-DUSE_LD_GOLD=OFF` alone keeps lld, so the source guard hunk the earlier PX4 ports carried is unnecessary.
- **Large CMake superbuilds**: prefer a new pruned build config (PX4: a new `.px4board` board disabling DDS/sim) over editing the default; init only the submodules the target needs (recursive only where required, e.g. PX4 mavlink → nested pymavlink) — never `--init --recursive` over a multi-GB tree.
- **Libtool shared-library builds**: libtool's flag whitelist does not recognise `--target=*` (nor, before libtool 2.5, `-rtlib=*`), so it strips them from shared-library link commands. Without these flags the linker picks the wrong (non-purecap) builtins library. After `./configure` generates the `libtool` script, patch the passthrough pattern, anchored on `--sysroot=*|` (present once in the passthrough list of libtool 2.4.6 and 2.5.4, i.e. whenever the project's `libtool` is generated from the system `ltmain.sh`), and verify it applied. A project that bundles its own older `ltmain.sh` (e.g. PHP's libtool 1.5) has a different list; the check then stops the build, and you inspect that project's `libtool` rather than skip the check. `sed -i` exits 0 even when nothing matches: an earlier version of this line matched libtool 2.4.6's exact text and silently did nothing under libtool 2.5.4, failing the link with `cannot link object files with different EF_AARCH64_CHERI_PURECAP`:
  ```bash
  sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' libtool
  grep -q -- '--target=\*' libtool || { echo "ERROR: libtool pass-through patch did not apply" >&2; exit 1; }
  ```
  Same family as the `-all-static` fix for libtool stripping `-static` (PHP, httpd, APR). For static-only builds, use `LDFLAGS="... -static -all-static"`.
- **Kernel UAPI headers (`<linux/*.h>`, `<asm/*.h>`, `<asm-generic/*.h>`) are not in the musl sysroot, but they are in the base image at `/morello/usr/include`** (for example `linux/spi/spidev.h`, `linux/i2c-dev.h`, `asm-generic/termbits.h`). Add `-idirafter /morello/usr/include` to the C/C++ flags. It is searched *after* the sysroot, so musl's own headers still take precedence. This replaces pasted fallback definitions. One gap remains: musl's `<sys/ioctl.h>` does not include `asm/ioctls.h`, so `TCGETS2`/`TCSETS2` still need a small `#if !defined(TCGETS2)` fallback. Confirmed in PX4-Autopilot v1.17.0, where it removed the `gps.cpp` spidev and `sbus.cpp` termios2 hunks of earlier ports. The same `-idirafter` also unblocks **`configure` feature probes** that compile-test kernel UAPI headers: OpenSSH 9.9p1's `--with-sandbox=seccomp_filter` probe needs `<linux/seccomp.h>` and `<linux/prctl.h>` (`PR_SET_NO_NEW_PRIVS`), which are absent from the sysroot — without `-idirafter /morello/usr/include` the probe fails with *"seccomp_filter sandbox requires PR_SET_NO_NEW_PRIVS"* and forces a sandbox downgrade; with it the seccomp sandbox builds and runs clean under purecap. Likewise in OpenSSL 3.6.2 (maximal scope) the one flag unblocks **both KTLS and AF_ALG** at once — `/morello/usr/include/linux/` supplies `{version,tls,socket,if_alg,aio_abi,mman}.h` — replacing the earlier port's `no-ktls no-afalgeng` disables with zero source changes. (Config caveat, OpenSSL-specific: dropping `no-ktls` is not enough because `ktls` is `[default]`-off on linux-aarch64; you must also pass `enable-ktls` explicitly — verify with `configdata.pm --dump`.)
- **Autoconf**: pre-set cache variables:
  ```bash
  ac_cv_sizeof_void_p=16  ac_cv_sizeof_long=8  ac_cv_sizeof_size_t=8
  ac_cv_header_execinfo_h=no
  ```
- **Cross-compiling silently disables *runtime-feature* probes, not just `sizeof` checks.** Autoconf skips any probe that must *run* a test binary when `cross_compiling=yes`, leaving the corresponding feature `#undef`'d — and unlike a `sizeof` mismatch this fails **at runtime**, not at build time. PHP's `php_cv_have_stack_limit` probe is skipped under cross-compile, so `ZEND_CHECK_STACK_LIMIT` is undefined and deep-recursion tests crash as a raw stack overflow (SEGV, no `si_code`) instead of raising PHP's graceful `Maximum call stack size` error — easy to misread as a CHERI stack-bounds fault. Fix: pre-set the run-test cache vars just like the `sizeof` ones — `php_cv_have_stack_limit=yes ac_cv_c_stack_direction=-1` (stack grows *down* on aarch64). Generalize: audit `configure` for `AC_RUN_IFELSE`/`AC_TRY_RUN` probes and pre-seed each with the correct value for the purecap target, since the cross build cannot execute them.
- **A purecap `#error`/`#if` guard must key on a CONFIG macro, not `__CHERI_PURE_CAPABILITY__`, when the Makefile has a `-MM` dependency pass.** Many autotools Makefiles generate per-object header dependencies with a `clang -MM` (or `-MM -MG`) pass that runs **without** the purecap target flags (`--target=... -march=morello -mabi=purecap`), so `__CHERI_PURE_CAPABILITY__` is **undefined** during that pass. A `#error`/`#if defined(__CHERI_PURE_CAPABILITY__)` guard you add to a header then fires spuriously (or takes the wrong branch) during `-MM` and fails the build *before* any real compile. Key such guards on a **config-generated, target-independent** macro instead — e.g. `#if LG_SIZEOF_PTR == 4` (set by `configure` for the 16-byte pointer), which is defined identically in both the `-MM` pass and the real compile. Seen in jemalloc 5.4.0: the `sc.h`/`bit_util.h`/`prng.h` pointer-size `#error` guards had to move from the CHERI predefine to `LG_SIZEOF_PTR==4`. See AP59.
- **Parse the test runner's OWN summary block, not per-test progress lines.** A `test.sh` fault-gate that also asserts a nonzero test count (correctly — a 0-fault gate over 0 tests is meaningless; see the Ruby in-image lesson above) must count from the runner's authoritative summary, not by grepping progress output. PHP's `run-tests.php` prints progress mid-line and ANSI-colorized — `TEST n/m [path]<ANSI>PASS<ANSI> ...` — so a `^`-anchored `PASS`/`FAIL` grep matches **zero** lines on a fully-green run and trips the nonzero-count guard (false `exit 1`). Fix: strip ANSI (`sed -r 's/\x1b\[[0-9;]*m//g'`) and read the first integer of the `Number of tests :` / `Tests passed :` / `Tests failed :` summary lines. This is the `run-tests.php` analogue of the Ruby "assert a nonzero test count in-image" lesson — verify the parser on a small dir (`tests/basic/`) so a false-zero can't hide behind a green suite.
- **Extension modules / plugins via dlopen**: musl purecap's dynamic linker does not correctly tag cross-module symbol references. Shared libraries loaded via `dlopen` that access globals from the main binary get CHERITAG faults (AP54). **Default to building all extension modules as static/built-in** for projects with plugin architectures (CPython `Modules/Setup.local`, PHP `--enable-*=static`, Apache `--enable-*=static`). This is the single highest-impact fix for interpreter-based projects.
- **Static-linked extensions change the *test* load path, not just the build.** Choosing `--with-static-linked-ext` to dodge AP54 (Ruby) splits each extension into a built-in `.so` plus a companion `.rb` under `$EXTOUT/.ext/common` (e.g. `monitor.so` + `.ext/common/monitor.rb` defining `MonitorMixin`). The default source/`lib` load path no longer suffices — a test that transitively `require`s such a companion (Ruby: `logger` → `MonitorMixin`) fails with `uninitialized constant`/`LoadError` and crashes the worker. When the CHERI-driven config makes extensions static, the test runner's `RUBYLIB`/`-I` must add `$EXTOUT/.ext/common` (mirror what the build's own `RUNRUBY` uses). This is the test-harness consequence of the AP54 static-extension fix — track it alongside that decision.
- **Prove `test.sh` runs the suite to completion *inside the shipped Docker image*, not just the scratch tree.** A recipe's `test.sh` that passes in the build tree can silently run **zero** tests in the image if it hard-codes scratch-tree paths. Ruby's committed harness had three such defects, all producing a vacuously-green run: (1) `RUBYLIB` omitted the **build root** where `rbconfig.rb` lives → `require 'rbconfig'` LoadError → 0 tests ran; (2) it omitted `$EXTOUT/.ext/common` (the static-linked-ext companion path above) → first `require` of a split extension crashed a worker; (3) subprocess-spawning tests resolved the test-runner's interpreter to the *install* path (`RbConfig.ruby` = `/usr/local/bin/ruby`, nonexistent in the tree/image) → `ENOENT` aborted a `-j` worker. Fixes: derive a CWD-independent build root (a dir holding the built binary + its config), add the static-ext companion dir to the load path, and point the runner at the built interpreter (Ruby: `RUBY=<build>/ruby`, which also degrades disabled-extension requires to *counted* errors instead of aborts). **Assert a NONZERO test count before trusting a 0-fault gate** — a strace CHERI-fault gate over 0 tests is meaningless. Validate in-image via `docker run --rm <image> bash /path/to/test.sh`, not only in `_work/`.
- **Self-hosted / bootstrap-from-self builds**: projects that require their own output as a build tool (CPython needs a host Python for Argument Clinic, cmake building cmake, flex building flex) must build a *native* (non-purecap) host binary first, then cross-compile the purecap target with `--with-build-python` or equivalent. Adds ~10-15 min wall-clock but requires no external Docker dependencies.
- **JIT engines**: runtime code generation (JIT) is fundamentally incompatible with CHERI purecap -- generated machine code cannot carry capability metadata. Disable JIT and use the interpreter path. Affects: PCRE2 (`PCRE2_DISABLE_JIT`), JavaScriptCore, LuaJIT, Ruby YJIT/ZJIT. The interpreter path always works correctly.
- **`-femulated-tls` for shared library builds**: when building shared libraries (`.so`) under musl purecap, add `-femulated-tls` to compiler flags. This avoids TLSDESC crashes (AP54) by using a call-based TLS model instead of the broken native TLSDESC resolution in musl purecap. Essential for C++ frameworks that use `thread_local` pervasively (Qt, Boost). See AP54 for alternatives (disable TLS, static extensions).
- **`-latomic` for 128-bit pointer atomics**: `std::atomic<T*>` on CHERI requires 128-bit atomic operations that may need `libatomic`. CMake atomic detection logic must test pointer-sized atomics separately from 64-bit atomics (AP11). **But probe first — don't force it.** The Morello toolchain *inlines* 128-bit (capability-width) pointer atomics, so a project that force-links `-latomic` (a nonexistent lib) fails the link. Prove whether out-of-line atomic symbols actually remain (`llvm-nm` at `-O0/-O1/-O2`); if none do, probe-gate the `-latomic` link instead of force-linking it (qtbase `cmake/FindWrapAtomic.cmake`, AP11).
- **Pervasive Morello LLVM `-O2` miscompile → build the WHOLE project at `-O1`**: a large C++ framework can hit the Morello LLVM 1.9 `-O2` codegen defect (AP77) across dozens of unrelated TUs, so per-function `optnone` never converges. Symptoms are a mix of silent wrong values and `-O2`-only CHERIBNDERR faults; the same tree passes natively and at purecap `-O1`/`-O0`. When isolation does not terminate, force the whole project to `-O1`. For Qt/CMake, Qt substitutes its own `-O2`/`-O3` tuned flags unless you opt out: `-DQT_USE_DEFAULT_CMAKE_OPTIMIZATION_FLAGS=ON -DCMAKE_C_FLAGS_RELWITHDEBINFO="-O1 -g" -DCMAKE_CXX_FLAGS_RELWITHDEBINFO="-O1 -g"` (Qt Base v6.11.1: 69 corelib tests fail at `-O2`). Document the pin loudly in `build.sh` and report the defect upstream. See AP77 (isolated vs pervasive decision rule) and the debugging chapter's `-O2` isolation procedure.
- **A GLOBAL `-rdynamic` / `--export-dynamic` defeats `-Wl,--gc-sections`.** When a
  project needs its final executables to export dynamic symbols so `dlopen`'d modules
  resolve against them (ArduPilot per-vehicle binaries; PX4's `dyn`), apply `-rdynamic`
  **only to those executables**, never to the whole link or to unit-test binaries.
  `--export-dynamic` forces every symbol live, which defeats dead-stripping: it retains
  otherwise-dead per-vehicle constructors whose `var_info`/registration tables are
  *undefined* in a gtest-test link, so the test link fails with `undefined symbol:
  ...::var_info`. Proven by isolation on ArduPilot: tests link clean without `-rdynamic`
  and fail with it (arducopter dynsyms 14305 vs test_math 386). Scope module-symbol
  export to the executables that actually dlopen modules.
- **`waf tests` only BUILDS the test programs; `waf check` BUILDS *and RUNS* them (the
  hollow-test trap).** On ArduPilot the `waf_unit_test` 'test' feature attaches only when
  `bld.cmd == 'check'` (`Tools/ardupilotwaf/ardupilotwaf.py`), so `./waf tests` compiles
  every `build/<board>/tests/*` executable but never executes a single test case. A
  `test.sh` that runs `./waf tests` (and swallows it with `|| echo WARNING`) ships a
  vacuously-green gate — exactly the hollow defect that reopened this port. Build with
  `./waf tests`, then **run each `build/<board>/tests/*` binary yourself** under the
  strace fault gate; never trust the build target to be a run.
- **`verify-build.sh` parses whatever `build.log` exists — an INCREMENTAL build MASKS
  warnings.** A warm/incremental rebuild only recompiles changed TUs, so its log shows
  **0** CHERI warnings even when a clean build surfaces them; declaring
  `accepted_residual` from an incremental log under-counts and the Phase-7 clean Docker
  build then disagrees. Always read the warning count (and set any `accepted_residual`)
  from a **clean full build** (`./waf distclean` / `rm -rf build` first). On ArduPilot a
  clean build surfaced 13 pre-existing benign CHERI warnings that Stage A's incremental
  build had reported as 0 — and the prior hollow port recorded `cheri_warnings=0` for the
  same reason.
- **ArduPilot SITL networking re-enables WITHOUT building lwip.**
  `AP_NETWORKING_NEED_LWIP == (BACKEND_CHIBIOS || BACKEND_PPP)` is **false** for the SITL
  board: its active backend is `AP_NETWORKING_BACKEND_SITL` (host BSD sockets), which uses
  no lwip. To re-enable networking on a SITL/morello board, drop the forced
  `-DAP_NETWORKING_ENABLED=0`, set `-DAP_NETWORKING_ENABLED=1` explicitly (the
  `AP_Networking_Config.h` header hard-forces 0 under clang-on-linux), and give the board
  only the in-tree `libraries/AP_Networking/config` include path (for `lwipopts.h`) — add
  **no** lwip sources and **no** `modules/lwip` submodule. (lwip itself does compile under
  clang purecap; its "won't build with clang" reputation is a narrow `-Wimplicit-fallthrough`
  in the vendored PPP `fsm.c`, which is dead code for SITL.)
- Assembly `.S` files must use purecap flags or linker rejects them.
- Verify binaries: `/morello/bin/morello_elf <binary>` — must show `EF_AARCH64_CHERI_PURECAP`.

### Useful Tools

| Tool | Purpose |
|------|---------|
| `/morello/gdb/bin/gdb` | Morello GDB — backtraces, capability inspection |
| `strace -f` | Trace signals, get `si_code` for CHERI fault type |
| `/morello/llvm/bin/llvm-addr2line` | Resolve crash addresses to source:line |
| `/morello/llvm/bin/llvm-symbolizer` | Resolve to function + source:line |
| `/morello/bin/morello_elf` | Verify purecap ELF flags |

## CHERI Fundamentals

### What Is a Capability?

Every pointer is a 128-bit capability: address + bounds + permissions + tag bit.

The **tag bit** (out-of-band, 1 per 16-byte slot) is destroyed by:
- Kernel data paths (mqueues, pipes, sockets)
- Type-punning through integers (unions)
- Storing to memory without store-cap permission (MAP_SHARED)
- Non-tag-preserving copy (byte-by-byte, unaligned)

### Type Sizes

| Type | Size | Notes |
|------|------|-------|
| `void *` | 16 bytes | 128-bit capability |
| `void (*)(void)` | 16 bytes | Function pointers are capabilities |
| `uintptr_t` | 16 bytes | `unsigned __intcap` — NOT `unsigned long` |
| `ptraddr_t` | 8 bytes | Raw 64-bit address (use for arithmetic) |
| `size_t` | 8 bytes | Same as non-CHERI |
| `long` | 8 bytes | Same as non-CHERI |

### Signal Codes (si_code in SIGSEGV)

| Code | Name | Meaning |
|------|------|---------|
| `0xa` | CHERITAG | Dereferenced pointer with cleared tag |
| `0xb` | CHERISEAL | Used sealed capability incorrectly |
| `0xc` | CHERIBNDERR | Access outside capability bounds |
| `0xd` | CHERIPERM | Capability lacks required permission |

### Preprocessor Detection

| Macro | When | Use For |
|-------|------|---------|
| `__CHERI_PURE_CAPABILITY__` | Purecap ABI only | Most port-level guards |
| `__CHERI__` | Any CHERI mode | Alignment constants, broad compat |

### Compiler Warning Flags

```
-Wcheri                      # General CHERI warnings
-Wcheri-capability-misuse    # Pointer-integer cast issues, provenance loss
-Wcheri-provenance           # Provenance-related warnings
-Wno-error                   # Don't stop on first warning (see all at once)
```

### Capability Intrinsics

```c
#include <cheriintrin.h>   // or use __builtin_ variants

int    __builtin_cheri_tag_get(void *cap);       // 1 if valid, 0 if cleared
size_t __builtin_cheri_length_get(void *cap);     // bounds length
size_t __builtin_cheri_base_get(void *cap);       // base address
void * __builtin_cheri_address_set(void *cap, size_t addr);  // set addr, keep bounds
void * __builtin_cheri_bounds_set(void *cap, size_t len);    // narrow bounds
```

## How to Port a New Project

### Check Existing Work First

1. **CheriBSD ports tree**: [github.com/CTSRD-CHERI/cheribsd-ports](https://github.com/CTSRD-CHERI/cheribsd-ports) — ~10K CheriABI packages
2. **CheriBSD package list**: [ctsrd-cheri.github.io/cheribsd-getting-started/packages](https://ctsrd-cheri.github.io/cheribsd-getting-started/packages/index.html)
3. CheriBSD targets FreeBSD + CHERI-RISC-V/Morello. Our ports target **CHERI Linux + Morello** with musl. CHERI-specific fixes transfer; build system changes differ.

### Porting Sequence (checklist)

The order every new port follows. Each step links to the section with the detail.

1. **Check existing work** (above) and the project notes for this project or its build system.
2. **Write `build.sh`** from `templates/build.sh.tmpl`: purecap `CC`/`CFLAGS`/`LDFLAGS`
   (*Compiler and Flags*), then configure.
3. **Autotools building shared libraries:** immediately after configure, apply the libtool
   pass-through patch *and its check* (*Build System Tips → Libtool shared-library builds*). Re-apply
   after anything that regenerates `libtool`.
4. **Build and fix compile errors** (*The Iterative Loop*; debugging.md Step 1). Fix CHERI warnings,
   never suppress them.
5. **Verify the binary is purecap** (`/morello/bin/morello_elf ... | grep EF_AARCH64_CHERI_PURECAP`).
6. **Write `test.sh`** from `templates/test.sh.tmpl`: runs from the source root with no arguments,
   runs the upstream suite, the strace CHERI-fault gate, and reports pass/total. If the suite needs
   more than CI's 1 h default (or the build more than 2 h), declare `test_timeout:` / `build_timeout:`
   in the port's `project.yaml` (a `timeout(1)` duration like `2h`; see `projects/EXAMPLE/`).
7. **Run the tests on Morello and fix faults** (debugging.md Steps 2–4). Tests that fail with *no*
   fault: build a native baseline with matched flags; if only purecap `-O2` fails, follow
   *Isolate a failure that appears only under purecap at `-O2`*. Network-dependent tests: see
   *Test suites that contact external hosts*.
8. **Write the `Dockerfile`** from `projects/EXAMPLE/Dockerfile`: `ARG CHERI_LINUX_IMAGE` base, deps,
   clone at the pinned ref, apply `cherilinux.patch`, run `build.sh`, purecap check,
   `COPY test.sh /tmp/test.sh`. Do not run `test.sh` in the Dockerfile.
9. **Validate exactly as CI does:** `docker build --network=host -t <tag> projects/<name>/`, then
   `docker run --rm --network=host <tag> bash /tmp/test.sh`. A port is `ported` only after CI's
   validate-port records it as built and tested.

### The Iterative Loop

1. **Compile** — fix Clang/musl incompatibilities, `-Wno-error` to see all warnings
2. **Link** — fix static linking, missing symbols, ELF flag mismatches on `.S` files
3. **Start without crashing** — fix CHERI violations one by one via `strace -f`
4. **Run stably** — fix all remaining tag/bounds/permission faults
5. **Pass tests** — run the project's own test suite

### First Things to Grep For

```sh
grep -rn "union.*void\s*\*" src/           # Union type-punning (AP02)
grep -rn "(void\s*\*)\s*(uint64_t" src/    # Integer-to-pointer casts (AP01)
grep -rn "dlopen\|dlsym" src/              # Dynamic loading (AP08)
grep -rn "#define.*ALIGN.*8\b" src/        # Alignment constants (AP12)
grep -rn "mq_send\|mq_receive" src/        # Kernel IPC (AP05)
grep -rn "container_of" src/               # container_of (AP18)
grep -rn 'sizeof(void\s*\*)' src/          # Pointer size assumptions (AP11)
```
