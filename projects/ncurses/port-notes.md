---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: "87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938"
version: "6.4-20230311"
upstream_repo: "https://github.com/mirror/ncurses.git"
guide_version: "1.0.55"
plugin_version: "0.3.15"
difficulty: "medium"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 1
test_fixer_dispatches: 1
finalizer_dispatches: 1
convergence:
  build:
    series: [0]
    last_dispatch: 1
  test:
    series: [0]
    last_dispatch: 1
---
<!--
  This YAML header is the machine-read state bus. It is validated against
  projects/schema/port-notes.schema.json at write time (hook), at finalize, and in CI.
  Enums are hyphenated: status {not-started,in-progress,blocked,completed,failed};
  build_status/test_status {not-started,in-progress,success,failed[,skipped]}.
  `pinned_ref` is the fully-resolved 40-char SHA and MUST equal project.yaml upstream.ref.
  `version` is the human tag/branch (provenance only). `guide_version` is guide/VERSION at
  setup, copied to project.yaml. Prose below is for humans; agents and
  the supervisor read structured state from this header and from the *.json handoff files,
  never by parsing the prose.
-->

<!--
  Structured build/test results (authoritative, from verify-*.sh — not agent self-report) are
  added to the header by the supervisor as the port progresses, e.g.:
    build: { errors: 0, cheri_warnings: 0, binaries_verified: 1, purecap_verified: true }
    test:  { passing: 44, total: 44, faults: 0 }
  The finalizer copies test.{passing,total,faults} straight into project.yaml metrics.
-->


# ncurses CHERI Linux Port — Working Notes

> **REOPEN (2026-11-17).** This is a reopen of a previously "completed" ncurses port that was
> found to be **hollow**. The prior recipe shipped a **libraries-only build** (`libncursesw.a`,
> `libformw.a`, `libmenuw.a`, `libpanelw.a`) with `--without-progs --without-tests`, and its
> "67/67 passing" came from a **self-authored 67-`TEST()` C program** rather than any real
> ncurses program or upstream test. Its fault gate used a **hex-only strace regex** that is
> **blind to symbolic `SEGV_CPERR`** (the same hollow-gate defect found across curds/libxml2/
> cpython reopens). We are re-porting ncurses for a **genuine full working port** that builds the
> real ncurses programs (progs/ — `tic`, `infocmp`, `tput`, `tset`, `clear`, `tabs`, …) and the
> test/ demo programs, and drives them under a **proper SEGV_CPERR-aware fault gate**.
>
> Goal (developer hint): aim for a full working port. The prior recipe under `projects/ncurses/`
> (Dockerfile, build.sh, test.sh, cherilinux.patch, PATCHES.md, project.yaml) is retained and will
> be rebuilt in later phases. The full prior port-notes content is preserved verbatim at the
> bottom of this file under **"ARCHIVED — Prior (hollow) port-notes"**; nothing was deleted.

## Project Info
- **Upstream repo**: https://github.com/mirror/ncurses.git
- **Pinned ref / version**: 87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938 (ncurses 6.4, patch 20230311)
- **Build system**: GNU autoconf + make. A pre-generated `configure` (836 KB) ships; source is
  `configure.in` + `aclocal.m4` + `m/`. Per-dir `Makefile.in` driven by awk templates and per-dir
  `modules` files. Build-time generators (`make_hash`/`make_keys`) run on the build HOST (native
  Morello build) — no cross-tool issue. Top-level dirs: `include/ ncurses/ progs/ test/ form/
  menu/ panel/ c++/ man/ misc/ Ada95/`.
- **Test suite**: No automated assertion/unit suite. `progs/` holds the REAL programs (tic,
  infocmp, clear, tabs, tput, tset/reset, toe + install-time tic symlinks infotocap/captoinfo);
  `test/` holds 88 demo `.c` programs (85 built), mostly INTERACTIVE full-screen curses demos
  needing a PTY, with a non-interactive subset (test_tparm, test_arrays, test_sgr, demo_termcap,
  demo_terminfo, list_keys, test_vidputs, dots*) that is setupterm/terminfo-only. The reopen
  harness drives the real programs + non-interactive demos under a fault gate (see "Recommended
  Harness Surface"). `test/` builds only with `--with-tests`.
- **Test framework**: None upstream (no pass/fail harness, no run_*.sh). Deterministic
  self-verification via tic/infocmp round-trips, tput capability queries, infotocap/captoinfo
  conversions, and the non-interactive test/ drivers — all under a SEGV_CPERR-aware strace gate.
- **Test runner command**: custom harness (`test.sh`) — see "Recommended Harness Surface".
- **Binary path**: multiple — libraries `lib/libncursesw.a` (+ form/menu/panel w) and real
  programs under `progs/` (tic, infocmp, tput, toe, tabs, clear, tset) + built `test/` demos.
  `progs/tic` is both a build artifact AND the test fixture (compiles `misc/terminfo.src`).
- **Dependencies**: Self-contained. No infra/deps provider required. Only runtime input is the
  terminfo DB, generated in-Dockerfile from in-tree `misc/terminfo.src` with our own purecap tic
  (self-hosting). GPM/dlsym/Ada/C++ all disabled.
- **Difficulty**: low. Source is nearly CHERI-clean; the real work is the test-harness design
  (headless runnable subset) + one build-blocker fix. Prior art (Linaro Morello recipe) confirms
  feasibility.
- **Existing CHERI patches**: Prior `cherilinux.patch` already fixes AP01/AP07 in
  `ncurses/trace/lib_trace.c` (2 sites) and `ncurses/curses.priv.h` TR_MUTEX macro
  (pthread_self() `%lx`/`(long)` → `%p`/`(void*)(uintptr_t)`). tparm arg width handled via build
  config (`--with-tparm-arg=intptr_t` + `--with-abi-version=6`), not a source patch. Re-verify
  both still apply at the pinned ref.

## Dependency Assessment
<!-- Filled by scout -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| terminfo DB | Build-time `misc/terminfo.src` ships in-tree; NOT in /morello/musl sysroot; cheri-linux base presence UNVERIFIED | No | N/A (runtime) | Compile our OWN DB in the Dockerfile with the just-built purecap tic (`tic -x -o <dir> misc/terminfo.src`); set `TERMINFO`/`TERM`. Do NOT rely on a system DB. |
| TERM resolution | runtime env | — | — | Pin `TERM=xterm` (or vt100) + `TERMINFO=<ourDB>` in test.sh for determinism, independent of base image. |
| GPM (libgpm) | No | No | Yes (`--without-gpm`) | Disable — removes a dlopen path (AP08); libgpm not in musl sysroot anyway. |
| dlsym/dlopen | musl purecap has it; only used for GPM | No | Yes (`--without-dlsym`) | Disable. |
| Ada compiler | N/A | No | Yes (`--without-ada`) | Disable. |
| C++ compiler / binding | Morello clang++ exists | No | Yes (`--without-cxx-binding`) | Disable (unless C++ binding in scope — decide with planner). |
| math/other | self-contained | — | — | None. |

**No infra/deps provider required** — ncurses is self-contained. Only runtime input is the
terminfo DB, generated from in-tree source with our own tic (self-hosting). NOTE for planner: tic
is both a build artifact AND a test fixture; it must run correctly on purecap before any other
terminfo program can be tested.

## Recommended Configure Flags
<!-- Filled by scout -->
Full-port base (reopen must build real programs + tests):
```
--with-progs --with-tests --enable-widec --with-abi-version=6 --with-tparm-arg=intptr_t
--without-gpm --without-dlsym --without-ada --without-cxx-binding
```
- **`--with-progs` / `--with-tests`** — REQUIRED for the reopen. The prior hollow port used
  `--without-progs --without-tests` (libraries only). Do NOT carry that over.
- **`--with-abi-version=6`** + **`--with-tparm-arg=intptr_t`** — CRITICAL CHERI knob: sets
  `TPARM_ARG=intptr_t` (`__intcap`, 16 bytes, capability-capable) instead of `long` (8 bytes), so
  the hand-rolled tparm variadic cursor stays pointer-wide. A `long` fallback truncates any
  pointer passed through tparm (AP15/AP39). Verify generated `curses.h`/`nc_tparm.h` resolve to
  intptr_t, not the long fallback.
- **`--enable-widec`** — produces `*w` libraries (full port). Note: the Linaro recipe did NOT
  test widec — scan cchar_t handling.
- **`--without-gpm --without-dlsym`** — compile out the GPM dlopen path (AP08). **`--without-ada
  --without-cxx-binding`** — skip Ada + C++ libncurses++.
- **Optional `--enable-ext-putwin`** — makes putwin/getwin screen dumps use the ABI-independent
  TEXT format instead of the binary WINDOW layout, which on purecap holds 16-byte capability
  pointers + 16-byte alignment (binary dumps are not portable across CHERI/non-CHERI). Enabling
  it de-risks any putwin/getwin round-trip test. Prior port enabled it.
- Shared vs static: static (`--without-shared --with-normal`) is simplest (progs link
  statically); the Linaro precedent used `--with-shared`. Decide with planner.
- Also-proven Linaro Morello extras (optional): `--without-debug --enable-termcap --enable-echo
  --enable-warnings --disable-stripping --disable-rpath-hack --enable-overwrite --disable-big-core`.

## Recommended Harness Surface
<!-- Non-interactive real-program harness; drive under a SEGV_CPERR-aware strace fault gate -->
Run with `TERM=xterm TERMINFO=<ourDB>` under a strace gate that matches the **symbolic**
`SEGV_CPERR` (not just hex `si_code=0x[acd]` — the prior hollow gate's hex-only regex was blind to
symbolic SEGV_CPERR, the same defect found across curl/libxml2/cpython reopens).

1. **tic (build artifact AND fixture)** — `tic -x -o $DB misc/terminfo.src` (full source → real
   parser/writer, large input); `tic -c -x misc/terminfo.src` (check-only). Must run correctly
   before any other terminfo program can be tested.
2. **infocmp round-trip** — `infocmp -A $DB xterm`, `infocmp -1 vt100`; round-trip
   `infocmp xterm >a; tic a; infocmp xterm >b; diff a b`.
3. **tput / toe / tabs / clear / infotocap / captoinfo (headless)** — `tput -T xterm
   cols/longname/sgr0|od -c/clear|od -c`; `toe -a -A $DB`; `tabs -V`, `tabs -T xterm -d`;
   `clear -T xterm | od -c`; `infotocap -1 xterm`, `captoinfo vt100`.
4. **test/test_tparm (KEY tparm runtime gate)** — directly drives `tparm`/`tiparm`, the
   TPARM_ARG/intptr_t capability path; the ideal headless CHERI runtime gate for the varargs path.
5. **demo_terminfo / demo_termcap / list_keys / test_sgr / test_vidputs** — setupterm-only, no
   TTY, output to a pipe.
6. **`-V` load-smoke** across all `progs/` + built `test/` binaries (every demo threads
   `OPTS_COMMON "hV"` through getopt → accepts `-V`/`-h` without opening a screen).
7. **(optional) putwin/getwin text-format round-trip** — requires `--enable-ext-putwin`
   (ABI-independent text dump).
8. **(optional stretch) PTY-driven interactive demos** — test/ncurses, worm, gdc under a
   pseudo-terminal with scripted keys + fixed LINES/COLUMNS, then quit.

(SIFT hollow-suite lesson: don't let an interactive-skip become a zero-test gate — items 1-6 are
all non-interactive and exercise real libncurses[w]/terminfo paths, so 0 CHERI faults is
meaningful, unlike the prior synthetic 67-TEST program.)

## Anti-Pattern Scan Results
<!-- Filled by scout — files likely to need CHERI changes -->
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| ncurses/trace/lib_trace.c:269,271 | `pthread_self()` cast to `(long)` printed via `%#lx`/`%08lX` | print pointer-width via %lx | AP01/AP07 |
| ncurses/curses.priv.h:609 (TR_MUTEX) | same pthread_self() `%lx` cast | print pointer-width via %lx | AP01/AP07 |
| include/nc_tparm.h / lib_tparm.c | tparm variadic slot width (TPARM_ARG) | pointer-width varargs | AP01/AP59 |
| ncurses/base/lib_mouse.c, lib_set_term.c | dlopen/dlsym of libgpm.so (`#ifdef HAVE_LIBDL`) | dlopen path | AP08 |
| test/ncurses.c:6435,6479 | `set_field_userptr((void*)len)` then `(size_t)(char*)field_userptr()` — int→ptr→int round-trip | int↔ptr round-trip | AP01/AP81 |
| progs/toe.c:298 | `(intptr_t)value == (intptr_t)(-1)` pointer-vs-sentinel compare | ptr-vs-integer compare | AP01 |

### Checked and SAFE (no action)
- `ncurses/term.priv.h:70` STACK_FRAME `union { int num; char *str; }` is properly discriminated by
  `num_type` (not AP02 type-punning).
- `form/form.h:183-196` unions are function-pointers only (same width) — safe.
- `_nc_fmt_funcptr` / `TR_FUNC_LEN` (curses.priv.h:1644) is self-sizing (68 on purecap ≥ 35 needed)
  — no hardcoded-8 overflow (AP59/AP76 N/A).
- No `SIZEOF_VOID_P`/`sizeof(void*)==8` assumptions; configure never probes `void*` size (AP11 N/A).
- No `__thread`/TLS in any library source (AP54/AP84 N/A, also moot under static libs).
- No inline asm, no pointer bit-tagging (`ptr|0x..`) (AP15 N/A), no ptr-in-`long`/`uint64_t` structs.
- All other `%ld`/`%lx` in progs/test format genuine counts / `mmask_t` / attr values, not pointers;
  `test/picsmap.c`/`testscanw.c` variadic reads match caller pointer types.

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01/AP07 | ncurses/trace/lib_trace.c, ncurses/curses.priv.h | verified-clean (build cycle 1) | pthread_self() `%lx`/`(long)` → `%p`/`(void*)(uintptr_t)`; already in cherilinux.patch. tinfo built with 0 `-Wcheri`/`-Wformat` — the prior trace fix did NOT resurface at the pinned ref. |
| AP01/AP59 | include/nc_tparm.h, ncurses/tinfo/lib_tparm.c | verified-clean (build cycle 1) | tparm variadic width neutralized by `--with-tparm-arg=intptr_t` + `--with-abi-version=6`; no source patch. Generated headers resolved `intptr_t` (not the long fallback) and lib_tparm.c:743-744 `(long)` range compare drew no `-Wcheri` diagnostic. |
| AP08 | ncurses/base/lib_mouse.c, lib_set_term.c | disabled-via-config | GPM dlopen compiled out by `--without-gpm --without-dlsym`; no new surface. |
| AP01/AP81 | test/ncurses.c:6435,6479 (edit_secure/make_field) | resolved (build cycle 1) | int→ptr→int userptr round-trip (was 2× `-Wcheri-capability-misuse`, the zero-warning build-gate blocker) routed through `uintptr_t`: `len=(size_t)(uintptr_t)field_userptr(me)`, `set_field_userptr(me,(void*)(uintptr_t)len)`. Both warnings cleared; opaque counter runtime-safe (value never dereferenced). Matches the Linaro Morello recipe fix. |
| AP07 | ncurses/tinfo/comp_parse.c:228 (_nc_read_entry_source) | resolved (build cycle 1) | DEBUG trace printed the function-pointer hook via `%#"PRIxPTR` (`"lx"`) on a 16-byte `__intcap` (from `--with-tparm-arg=intptr_t`) → `-Wformat`. Fixed to `hook=%p` + `(void*)hook` (no widen-truncate). |
| AP01 | progs/toe.c:298 (string_sum) | verified-safe (no warning) | `(intptr_t)value == (intptr_t)(-1)` compares a `const char*` to the terminfo `(char*)-1` "cancelled string" sentinel. Build cycle 1 emitted NO `-Wcheri` here; `==` compares addresses, correct on purecap. If a future build warns: `(void*)value == (void*)(-1)` or compare `ptraddr_t`. |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: {specific anti-patterns or files for this dispatch}
Reference chapters to read: {list of specific guide/src chapter files}

## Architectural Decisions
<!-- Record every decision and why -->
- **Reopen for a full working port.** The prior port built libraries only and tested a synthetic
  67-`TEST()` program. This reopen must build the real ncurses programs (progs/) and the test/
  demos and gate them with a symbolic-`SEGV_CPERR`-aware strace fault check. Scope/features to be
  (re)confirmed by scout + planner; do not assume the prior `--without-progs --without-tests`
  configuration carries over.

### Existing CHERI work / prior art (from research scout)
- **No dedicated CheriBSD/Morello purecap fork of ncurses found.** CheriBSD ships ncurses as a
  base-system library (contrib/ncurses); any CheriABI fixes live in the base tree, not a
  standalone port. No specific CheriABI ncurses diff retrievable within search budget.
- **Linaro Morello Linux Yocto recipe `ncurses-morello` (the one directly-transferable
  precedent).** Pawel Zalewski, 2024-05-10, linux-morello-distros list; builds ncurses 6.4
  (GitHub mirror, pinned SRCREV) as a SHARED purecap library for Morello LINUX (same ABI family as
  our target) — **confirms feasibility**. Its single SOURCE patch
  (`0001-test-ncurses-silence-capability-misuse.patch`) casts the `set_field_userptr()` payload
  through `uintptr_t` at the SAME two `test/ncurses.c` sites (make_field + edit_secure) we found
  as the build blocker (AP01/AP81). Caveat: that recipe disabled widec + C++ binding, so widec
  (cchar_t handling) is beyond its proven ground. It only silenced a warning in a test program —
  we verify the stored value is an opaque tag (it is) and prefer honest uintptr_t storage, never
  blanket `-Wno-cheri-*` suppression (prohibited-fixes rule).
- **tparm/intptr_t design (upstream, highly CHERI-relevant):** X/Open historically equates
  `long`==`char*` for tparm variadic params; modern ncurses abi-6 defines `NCURSES_TPARM_ARG ->
  intptr_t` so the slot is pointer-wide. On purecap intptr_t is a 16-byte capability vs long's 8 —
  the intptr_t path is exactly what keeps a real pointer argument surviving. A long fallback
  truncates (AP15/AP39). Keep abi-6 + `--with-tparm-arg=intptr_t`; verify generated headers.
- **putwin/getwin + `--enable-ext-putwin`:** legacy binary screen-dump format depends on
  sizeof(WINDOW)/field offsets, which differ on purecap (16-byte capability pointers + alignment);
  the ext-putwin TEXT format is ABI-independent and makes dump round-trips reproducible under
  purecap. Recommend enabling.
- **terminfo binary format** is an on-disk integer format (ABI-portable by construction); risk is
  the in-memory TERMTYPE char* arrays tic builds, not the file format. No known tic/infocmp CHERI
  defect — "scan carefully," not "known-broken."

### Build findings (Phase 4, build cycle 1, 2026-11-17)
- **Empty `@CXX@` was a `--prefix` defect, NOT a CXX-propagation failure.** configure DID detect
  `ac_cv_prog_CXX='/morello/llvm/bin/clang++'`, but ncurses's "checking if $CXX works" probe
  force-prepends `-I${includedir}` before compiling a hello-world. Under the default NONE
  `--prefix`, ncurses's include-dir probe set `includedir=/usr/include` (HOST), so `-I/usr/include`
  landed ahead of `--sysroot=/morello/musl`; `<stdlib.h>` then resolved to host glibc (needs the
  absent `bits/libc-header-start.h`), the probe failed → `cf_with_cxx=no; CXX=""` → empty `@CXX@`
  in c++/Makefile → `/bin/sh: -DHAVE_CONFIG_H: not found` (Error 127). **Fix: build.sh adds
  `--prefix=/morello/musl`** — a non-NONE prefix skips the host-include probe, so
  `includedir=/morello/musl/include` (the purecap sysroot's own consistent headers) and clang++ is
  retained. `--includedir` alone would NOT work. The build never runs `make install`, so `--prefix`
  only affects compiled-in default paths that test.sh/Dockerfile already override.
- **The reopen's new surface is CHERI-clean at build time.** Once the C++ binding
  (cursesf/m/w/p, cursesapp) and the widec `cchar_t` paths actually compiled, they produced ZERO
  new `-Wcheri`/`-Wformat` diagnostics — the whole point of the reopen (the prior port built
  neither). Only 3 source sites needed fixing (AP01×2 test/ncurses.c, AP07×1 comp_parse.c); the
  ap-sites.json handoff (phase=build, cycle=1) records them as not systemic.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 (2026-11-17 reopen) -->
- **Linkage**: Shared (.so) — build shared libncurses[w]/libformw/libmenuw/libpanelw (+ C++ lib). Matches Linaro Morello ncurses-morello precedent; exercises the musl purecap dynamic linker. Use `--with-shared` (and `--with-cxx-shared` for the C++ binding). NOT the prior hollow `--without-shared --with-normal`.
- **Char model**: Wide-char only (`--enable-widec` → libncursesw). Do NOT also build narrow 8-bit libs.
- **C++ binding**: INCLUDE it (`--with-cxx-binding`, build libncurses++w). This OVERRIDES the recommended default — it exercises the c++/ bindings under purecap and REQUIRES the purecap C++ toolchain recipe: static libc++abi + libunwind, dynamic libc++ with `-Wl,-rpath,/morello/musl/lib`, the exception-safe split `-Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic`, and `-femulated-tls` for the shared C++ build (guide index.md, AP54). Plan must account for this added build/runtime risk and include the C++ binding in the harness surface where runnable.
- **Harness breadth**: Headless real programs + non-interactive demos + `-V` load-smoke across every built binary, under a SYMBOLIC-SEGV_CPERR-aware strace gate (NOT the prior hex-only `si_code=0x[acd]` regex). No scripted-PTY interactive demos.
- **ext-putwin**: ENABLED (`--enable-ext-putwin`) — ABI-independent text format for putwin/getwin round-trips (supervisor-applied default, prior port also enabled it).

## Plan Summary (reopen — Phase 2/3, planner 2026-11-17)
<!-- Relocated here by scribe (Phase 4) from the EOF appendix the planner wrote. -->
Handoff contract: `_work/ncurses/plan.json` (schema-valid). difficulty bumped low -> **medium**
(user's shared + C++ + widec + full-harness decisions add the AP54 TLS/exception runtime risk
and the widec cchar_t surface beyond the scout's library-only "low"; this sets the fix-loop
goal-stall window K).

**Every User Decision, and how the plan implements it:**
- *Linkage: SHARED (+C++ shared).* `--with-shared --with-cxx-shared --without-normal`; libs land
  in `lib/*.so*`. Replaces the prior hollow `--without-shared --with-normal`.
- *Char model: WIDE-CHAR ONLY.* `--enable-widec` -> libncursesw; no narrow libs.
- *C++ binding: INCLUDE IT.* `--with-cxx-binding` builds libncurses++w.so + c++/demo. Purecap C++
  toolchain wired in: `CXX=clang++`, `-femulated-tls` in CXXFLAGS (AP54 TLSDESC avoidance), and
  the exception-safe runtime split in `CXXLIBS`
  (`-Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic`) — threaded onto
  every C++ link line incl. the `${CC}`-driven mk_shared_lib.sh shared-lib link (verified in the
  generated c++/Makefile).
- *Harness: headless real programs + non-interactive demos + -V load-smoke, SYMBOLIC-SEGV_CPERR
  gate, no scripted PTY.* Implemented in test.sh exactly.
- *ext-putwin: ENABLED.* `--enable-ext-putwin` (confirmed `NCURSES_EXT_PUTWIN 1`).

**Build approach.** autoconf+make, native (no cross). Dry-run of the configure portion SUCCEEDED
(the only nonzero RC was a deliberately-stubbed `make` failing the binary check). Verified
post-configure: `NCURSES_TPARM_ARG intptr_t` in generated `include/curses.head` (NOT the inert
`long` fallback in nc_tparm.h) — the critical CHERI tparm knob; `USE_WIDEC_SUPPORT 1`;
`NCURSES_EXT_PUTWIN 1`; shared + c++ model rules; CXXLIBS captured. **No `libtool` script is
generated** (LIB_LINK=`${CC}`, mk_shared_lib.sh) because `--with-libtool` is NOT passed -> the
guide's libtool pass-through patch is **N/A**; build.sh keeps it as a guarded no-op.
`-D_XOPEN_SOURCE=600` restores the wcwidth prototype under musl. Autoconf sysroot cache overrides
pre-seeded (`ac_cv_sizeof_void_p=16` etc., `ac_cv_header_execinfo_h=no`).
Full flag set: see plan.json `configure_flags` / build.sh.

**Anticipated CHERI issues (for the fixers).**
- AP01/AP81 BUILD BLOCKER — test/ncurses.c:6435,6479 (make_field/edit_secure)
  `set_field_userptr((void*)len)` int->ptr->int round-trip: fix via genuine integer state
  (honest uintptr_t storage), NOT `-Wno-cheri` (Linaro Morello recipe fixes the same two sites).
- AP01 LOW — progs/toe.c:298 sentinel compare may warn; if so compare `(void*)` / `ptraddr_t`.
- AP01/AP07 trace — lib_trace.c + curses.priv.h TR_MUTEX already in prior cherilinux.patch;
  re-verify it applies at the pinned ref.
- AP08 GPM dlopen — compiled out by `--without-gpm --without-dlsym`.
- AP54 (C++/TLS/.so) — mitigated by `-femulated-tls` + static-abi/dynamic-libc++ split; highest
  runtime risk, exercised by the c++/demo dynamic-load smoke.

**Test strategy (test.sh — source root, no args).** Builds its OWN terminfo DB with the
just-built purecap `tic` from `misc/terminfo.src`; pins TERM/TERMINFO/LD_LIBRARY_PATH. One
`strace -f` wraps the whole harness. Checks: tic compile + `-c`; infocmp -A/-1 + round-trip diff;
tput cols/longname/sgr0; toe; tabs; clear; test_tparm (intptr_t tparm gate); demo_terminfo/
demo_termcap/list_keys/test_sgr/test_vidputs; `-V` load-smoke across EVERY built progs/ + test/
binary; c++/demo dynamic-load smoke. Fault gate matches BOTH `si_code=0x[abcd]` AND symbolic
`SEGV_CPERR`/`SIGPROT`/`BUS_ADRALN`; harness asserts a NONZERO test count before trusting the
0-fault result. Per-cycle `smoke_command` = purecap tic over the full terminfo source
(self-contained, self-hosting, exits on its own).

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| projects/ncurses/build.sh | Modified | Build-system CXX fix: added `--prefix=/morello/musl`. With the default NONE prefix, ncurses's "checking if $CXX works" test probed for a host ncurses header and set `includedir=/usr/include`, force-prepending `-I/usr/include` so `<stdlib.h>` resolved to the host glibc header (needs absent `bits/libc-header-start.h`); the hello-world failed → `cf_with_cxx=no; CXX=""` → `@CXX@` substituted empty into c++/Makefile → Error 127. A non-NONE prefix skips the probe so `includedir=/morello/musl/include` (purecap sysroot) and clang++ is retained. |
| test/ncurses.c (6435, 6479) | Modified | AP01: edit_secure stores a per-field editing counter in the FIELD void* userptr slot; the bare `(void*)len` / `(size_t)(char*)field_userptr()` int↔ptr round-trip drew `-Wcheri-capability-misuse`. Route through `uintptr_t` (capability-capable pointer-width int): `len=(size_t)(uintptr_t)field_userptr(me)`, `set_field_userptr(me,(void*)(uintptr_t)len)`. Runtime-safe opaque counter. |
| ncurses/tinfo/comp_parse.c (228) | Modified | AP07: `_nc_read_entry_source` DEBUG trace printed a function pointer via `%#"PRIxPTR` with `(intptr_t)hook`; under `--with-tparm-arg=intptr_t` the arg is a 16-byte `__intcap` while musl's `PRIxPTR` is `"lx"` (8-byte) → `-Wformat`. Fixed to `hook=%p` with `(void*)hook` (no widen-truncate). |
| projects/ncurses/test.sh | Modified (Phase 5, test-fixer) | HARNESS fixes (no source/CHERI change): (1) `export SRCROOT`/`export DB` — the strace'd child harness is a fresh `bash` under `set -u`, so the previously-unexported SRCROOT/DB aborted it immediately ("SRCROOT: unbound variable", 0 tests ran). (2) `toe -a -A $DB` → `toe '$DB'` + `toe -a`: toe has no `-A` flag (that is a tic/infocmp flag); it takes a directory positionally. (3) c++/demo smoke now feeds `printf 'Q\r'` on stdin — the demo is an interactive NCursesApplication menu that completes the whole purecap dynamic-load + C++ runtime + emulated-TLS path (renders a full UI) then blocks on getch; the Quit-item name-match keystroke gives a deterministic clean exit (NOT a scripted PTY). |

## Blockers / Open Questions
<!-- Updated at every phase -->
- Reopen reason: prior port was hollow (libraries-only build + self-authored 67-TEST C program +
  hex-only strace gate blind to symbolic SEGV_CPERR). Must be replaced by a real full working port.
- **Main reopen risk is the test-harness design, not the source** — ncurses source is nearly
  CHERI-clean. Most `test/*.c` are INTERACTIVE curses demos (need a PTY/terminal) and are poor
  automated gates; the genuine gate must drive the headless subset (tic/infocmp/tput/toe +
  test_tparm/demo_terminfo/demo_termcap/list_keys/test_sgr/test_vidputs) non-interactively. Don't
  let an interactive-skip become a zero-test gate.
- **Single build-blocker to fix for a clean compile:** test/ncurses.c:6435,6479 (2×
  `-Wcheri-capability-misuse`). See Active Anti-Patterns (AP01/AP81).
- **Open (for planner):** shared vs static lib model; C++ binding scope (prior + Linaro both
  disabled it); whether to enable `--enable-ext-putwin` for text-format dump round-trips.

## Test Results
<!-- Updated by test-fixer (Phase 5, cycle 1, 2026-11-17) — authoritative from verify-test.sh -->
- Total tests: 117
- Passing: 117
- Failing: 0
- Failure categories: none at final. The two initial FAILs (toe `-A` nonexistent flag; c++/demo
  interactive hang) were both HARNESS bugs, not CHERI/functional faults — see Files Modified.
- CHERI faults (must be 0): 0 (strace -f followed 284 distinct PIDs; zero
  si_code=0x[abcd] / SEGV_CPERR / SIGPROT / BUS_ADRALN signatures)
- verify-test.sh: VERDICT SUCCESS, METRIC_TEST_GOAL 0, SMOKE pass, 0 faults. Harness is
  non-hollow: nonzero-count assertion (117), symbolic+hex fault gate, drives the REAL programs
  (tic/infocmp/tput/toe/tabs/clear) + non-interactive demos + test_tparm (intptr_t varargs gate)
  + -V load-smoke over every built binary + c++/demo dynamic-load (libc++/emulated-TLS AP54 path).

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| None | - | - | - | - |

No external deps. project.yaml `deps: []`; the Dockerfile adds no `infra/deps` scripts. The only runtime input is a self-hosted terminfo DB compiled by our own purecap `tic`. No new common purecap dependency worth promoting to `infra/deps`.

## Session Log
<!-- Append-only log of major events -->
- REOPEN setup completed (2026-11-17). Scratch tree: _work/ncurses (cloned from
  https://github.com/mirror/ncurses.git, checked out at pinned ref
  87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938 = ncurses 6.4 patch 20230311, working tree clean,
  its own git repo for CHERI-WIP commits). Cross-compile: no. Reason for reopen: prior
  "completed" port was hollow (libraries-only build + self-authored 67-TEST C program +
  hex-only strace gate blind to symbolic SEGV_CPERR). Header reset to Phase 0; prior port-notes
  archived verbatim below (never deleted). Prior recipe files under projects/ncurses/ retained
  for rebuild in later phases.

### [2026-11-17 00:00] Scribe — Phase 1
- Phase 1 (Scout — parallel) completed — merged 3 focused scout temp files (structure, patterns,
  research) into the live port-notes sections.
- Project Info filled: autoconf+make build, no upstream unit suite (progs/ real programs +
  test/ 88 demos), self-contained deps, difficulty low, prior AP01/AP07 trace patch + intptr_t
  tparm config carried over (re-verify at pinned ref).
- Dependency Assessment: no infra/deps provider; only runtime input is a self-hosted terminfo DB
  compiled by our own purecap tic; GPM/dlsym/Ada/C++ disabled.
- Recommended Configure Flags: full-port base `--with-progs --with-tests --enable-widec
  --with-abi-version=6 --with-tparm-arg=intptr_t --without-gpm --without-dlsym --without-ada
  --without-cxx-binding` (+ optional `--enable-ext-putwin`). Reopen MUST NOT carry over the prior
  `--without-progs --without-tests`.
- Anti-Pattern inventory: 1 HIGH build blocker (AP01/AP81 test/ncurses.c:6435,6479 int↔ptr
  round-trip, runtime-safe, fix via real integer state — NOT suppression), 1 LOW possible-warning
  (AP01 progs/toe.c:298 sentinel compare); AP01/AP07 trace = patched-prior, AP01/AP59 tparm =
  handled-via-config, AP08 GPM = disabled-via-config. "Checked and SAFE" list records the many
  scanned-clean patterns (AP02/AP11/AP15/AP54/AP59/AP76 N/A or safe-by-design).
- Added "Recommended Harness Surface" section: tic fixture → infocmp round-trip →
  tput/toe/tabs/clear/infotocap/captoinfo headless → test/test_tparm (key tparm gate) →
  demo_terminfo/demo_termcap/list_keys/test_sgr/test_vidputs → `-V` load-smoke → optional
  putwin/getwin + PTY demos; all under a SEGV_CPERR-aware strace gate (symbolic, not hex-only).
- Recorded prior art under Architectural Decisions: Linaro Morello `ncurses-morello` recipe
  (shared purecap, same test/ncurses.c userptr fix) confirms feasibility.
- Deleted the 3 scout temp files; content now lives in port-notes. REOPEN note + ARCHIVED prior
  port-notes preserved verbatim.

### [2026-11-17] Planner — Phase 2/3
- Read scout findings + User Decisions; produced schema-valid `_work/ncurses/plan.json`.
- Wrote `projects/ncurses/build.sh` (shared + widec + progs/tests + C++ binding, purecap C/C++
  toolchain, -femulated-tls, exception-safe CXXLIBS, ext-putwin, intptr_t tparm, GPM/dlsym/Ada
  disabled) and `projects/ncurses/test.sh` (headless real-program + demo harness, -V load-smoke,
  c++/demo dynamic-load smoke, symbolic-SEGV_CPERR strace gate, nonzero-count assertion).
- Dry-ran the configure portion: SUCCESS. Confirmed NCURSES_TPARM_ARG=intptr_t (not long),
  widec, ext-putwin, shared+c++ model, CXXLIBS threaded, NO libtool script (patch N/A).
- Set header: phase=Phase 3 (Scripts), status=in-progress, difficulty=medium, last_agent=planner.

### [2026-11-17 15:55] cheri-triage — Phase 4
- First purecap build via build.sh FAILED (make Error 2), but NOT from a CHERI source error.
- PRIMARY BLOCKER (build-system, not an AP): c++/Makefile has `CXX = ` (empty) despite configure
  receiving `CXX=/morello/llvm/bin/clang++` and detecting `ac_cv_prog_CXX='/morello/llvm/bin/clang++'`.
  The C++ binding compiles invoke an empty command → `/bin/sh: -DHAVE_CONFIG_H: not found` (Error 127)
  on cursesf/cursesm/cursesw/cursespad.cc. Must be fixed in the build (CXX propagation to c++/Makefile)
  before ANY C++ binding CHERI surface is visible. Leave ap_categories EMPTY (no registry id).
- CHERI/format diagnostics seen before the stop (ncurses/ lib built fully):
  - test/ncurses.c:6479 `-Wcheri-capability-misuse` (int->ptr cast) = AP01 (categorized). Only 6479
    emitted; the expected 6435 site did NOT warn in this build. AP81 is runtime-only, not in a log.
  - ncurses/tinfo/comp_parse.c:228 `-Wformat` on `(intptr_t)` (=__intcap) via _tracef DEBUG macro = AP07.
    NOT captured by the inventory (triage.sh counts -Wcheri only, not -Wformat); reported in prose.
    Rooted in `--with-tparm-arg=intptr_t`.
- Prior-patch trace warnings (lib_trace.c / curses.priv.h pthread_self %lx->%p) did NOT resurface —
  tinfo built clean, so build.sh re-applies that fix or pristine source is clean there.
- Totals: 0 compile errors, 1 CHERI warning (+1 uncaptured -Wformat AP07). Strategy: SEQUENTIAL,
  parallelism 1. Rationale: single-threaded dependency chain — fix CXX build-system blocker first,
  rebuild, then re-triage the newly-revealed c++/ binding (new surface the prior port never built).

### [2026-11-17 16:05] Build-Fixer — Phase 4 (cycle 1)
- ROOT-CAUSED the empty @CXX@ defect from config.log, NOT a bare propagation failure: configure
  DID detect `ac_cv_prog_CXX='/morello/llvm/bin/clang++'`, but ncurses's "checking if $CXX works"
  test (configure ~3512) force-prepends `-I${includedir}` and compiles a hello-world. With the
  default NONE `--prefix`, ncurses's include-dir probe (configure ~1698) found the HOST system's
  `/usr/include/curses.h` and set `includedir=/usr/include`, so `-I/usr/include` was injected ahead
  of `--sysroot=/morello/musl`; `<stdlib.h>` then resolved to the host glibc header needing the
  absent `bits/libc-header-start.h` → hello-world failed → `cf_with_cxx=no; CXX=""` → `@CXX@` -> ""
  in c++/Makefile → empty compile command → `/bin/sh: -DHAVE_CONFIG_H: not found` (Error 127).
- FIX (build.sh, build-system only — no configure/source edit): added `--prefix=/morello/musl`.
  A non-NONE prefix skips the host-include probe entirely, so `includedir=${prefix}/include=
  /morello/musl/include` (purecap sysroot's own consistent headers); the C++ works-test now
  compiles and CXX is retained. Verified c++/Makefile now has `CXX = /morello/llvm/bin/clang++`.
- AP01 (test/ncurses.c 6435, 6479): userptr int↔ptr round-trip → `uintptr_t` (type-honest).
- AP07 (comp_parse.c 228): function-pointer hook now printed `%p` + `(void*)hook` (no truncation).
- Rebuilt from a clean `make distclean` (forced reconfigure). RESULT: EXIT 0, 0 compile errors,
  0 warnings of ANY kind (0 `-Wcheri*`, 0 `-Wformat`). Built the FULL surface: shared libs
  libncursesw/formw/menuw/panelw + the C++ binding libncurses++w.so.6.4 (the new reopen surface);
  all 7 progs (tic/infocmp/tput/toe/tabs/clear/tset); 89 test/ demo binaries; c++/demo.
  morello_elf confirms EF_AARCH64_CHERI_PURECAP on progs/tic, libncursesw.so, libncurses++w.so,
  c++/demo. verify-build.sh: VERDICT SUCCESS, METRIC_BUILD_GOAL 0, deletion ratio 1.0 (5/5).
- NO new `-Wcheri` warnings surfaced in the c++/ binding (cursesf/m/w/p, cursesapp) or the widec
  paths — the point of the reopen — so none required fixing. ap-sites.json written (phase=build,
  cycle=1, 3 sites, unresolved=[]).

### [2026-11-17] Scribe — Phase 4 (Build)
- Phase 4 (Build) completed — VERDICT SUCCESS, METRIC_BUILD_GOAL 0, zero CHERI/format warnings.
  Full reopen surface built & purecap-verified (EF_AARCH64_CHERI_PURECAP): shared
  libncursesw/formw/menuw/panelw.so.6.4, C++ binding libncurses++w.so.6.4 + c++/demo, all 7 progs,
  89 test/ demos.
- Consolidated port-notes: updated Active Anti-Patterns (AP01/AP81 + AP07 comp_parse → resolved;
  AP01/AP07 trace + AP01/AP59 tparm → verified-clean at build; AP01 toe.c → verified-safe, no
  warning; added the AP07 comp_parse row that was only in prose). Recorded the `--prefix` root
  cause and the "reopen surface is CHERI-clean" finding under Architectural Decisions → Build
  findings. Relocated the planner's EOF-appended Plan Summary above Files Modified and moved the
  Planner/triage/Build-Fixer session entries into this Session Log (archive block now trails).
- Files modified this phase: 3 (build.sh `--prefix` build-system fix; test/ncurses.c AP01;
  comp_parse.c AP07). Anti-patterns resolved: 2 source APs (AP01/AP81, AP07) + GPM disabled;
  trace/tparm verified-clean. Committed the planner's unstaged test.sh and this consolidation as
  CHERI-WIP.

### [2026-11-17] Test-Fixer — Phase 5 (Test, cycle 1)
- Ran the full headless harness from the source root. First run: inner harness aborted with
  "SRCROOT: unbound variable" (0 tests) — the strace'd child `bash "$HARNESS"` under `set -u` did
  not inherit SRCROOT/DB (they were set but not exported). Fixed by exporting both in test.sh.
- Second run: 114/116, 0 CHERI faults. The 2 FAILs were pure HARNESS bugs, not CHERI/functional
  faults: (a) `toe -a -A $DB` — toe has no `-A` flag (tic/infocmp flag); it takes a directory
  positionally → changed to `toe '$DB'` + `toe -a`; (b) `c++/demo </dev/null` rc=124 timeout — the
  demo is an interactive NCursesApplication menu that completes the ENTIRE purecap dynamic-load +
  libc++ + emulated-TLS + static-init path (AP54 risk) and renders a full UI, then blocks on getch.
  Confirmed the load path works; gave it a deterministic clean exit via `printf 'Q\r'` (Quit-item
  name-match keystroke) on stdin — not a scripted PTY.
- Final: 117/117 pass, 0 CHERI faults. verify-test.sh VERDICT SUCCESS, METRIC_TEST_GOAL 0, SMOKE
  pass. strace -f followed 284 distinct PIDs with zero si_code=0x[abcd]/SEGV_CPERR/SIGPROT/
  BUS_ADRALN signatures, so the 0-fault result over a nonzero (117) count is meaningful.
- NO source changes this phase (source was already CHERI-clean from the build phase); only
  test.sh harness refinements. ap-sites.json written (phase=test, cycle=1, sites=[], not systemic).
  The test/ncurses.c modification flagged by verify-test.sh is the build-fixer's AP01 fix, not a
  test-assertion change.

### [2026-11-17] Scribe — Phase 5 (Test)
- Phase 5 (Test) completed — 117/117 tests passing, 0 CHERI faults (verify-test.sh VERDICT
  SUCCESS, METRIC_TEST_GOAL 0; strace -f followed 284 distinct PIDs; symbolic+hex fault gate
  `si_code=0x[abcd] | SEGV_CPERR | BUS_ADRALN | SIGPROT`, NOT the prior hollow hex-only regex).
- Consolidation pass: Test Results already current (117/117, 0 faults); Files Modified has no
  duplicates (build.sh, test/ncurses.c AP01, comp_parse.c AP07, test.sh harness — 4 distinct
  entries); Active Anti-Patterns needed no status change (no runtime source APs — ap-sites.json
  phase=test cycle=1 sites=[], source was CHERI-clean from the build phase).
- Harness-design lessons recorded for the guide-updater (Phase 8): (1) symbolic-SEGV_CPERR fault
  gate over a nonzero-count assertion (117) is what makes a 0-fault result meaningful and
  distinguishes this from the prior hollow hex-only `si_code=0x[acd]` gate; (2) three HARNESS-only
  bugs fixed in test.sh with NO assertion change / NO scope reduction — strace'd child under
  `set -u` needs SRCROOT/DB exported (else 0 tests, looks hollow), `toe` has no `-A` flag (takes a
  terminfo dir positionally), and the c++/demo is an interactive NCursesApplication that renders
  the full UI then blocks on getch (deterministic clean exit via a `printf 'Q\r'` Quit-item
  keystroke, not a scripted PTY). The c++/demo is the AP54 reopen-surface gate
  (libncurses++w.so + libc++ + emulated-TLS + static initializers at runtime) and loads clean.
- The verify-test WARN "test files modified: test/ncurses.c" is the build-fixer's legitimate AP01
  userptr `uintptr_t` fix (already in Files Modified), not test tampering.
- Set header last_agent=scribe; re-validated against port-notes.schema.json. REOPEN note +
  ARCHIVED prior hollow port-notes preserved verbatim. Did not touch dispatch counters or phase.

### [2026-11-17] Finalizer — Phase 6 (Finalize)
- Assembled the `projects/ncurses/` recipe, REPLACING the prior hollow libraries-only recipe.
  All 7 deliverables present and non-empty. Gate: `validate-port.sh ncurses` → valid (exit 0);
  `check-patch.sh` → PATCH_CHECK 0 (patch applies cleanly at pinned ref 87c2c84c; the WARNING
  lists only generated build/terminfo/harness artifacts, correctly excluded — benign).
- `cherilinux.patch` REGENERATED: 2 source files, +5/-5 — ncurses/tinfo/comp_parse.c (AP07 hook
  `%p`) + test/ncurses.c (AP01/AP81 userptr `uintptr_t`). The build-system `--prefix` fix and the
  test harness live in build.sh/test.sh, NOT the patch (not source changes).
- Dockerfile: `FROM cheri-linux`, no `infra/deps`; clones mirror/ncurses at the pinned ref,
  `git apply` the patch, runs build.sh, verifies `progs/tic` (a real linked binary, not a static
  .o) for EF_AARCH64_CHERI_PURECAP, ends with `COPY test.sh`.
- project.yaml: status wip, kind application (no in-repo consumer; the port itself is the
  deliverable, no install.sh), difficulty medium, deps [], anti_patterns [AP01, AP07, AP81].
  Deterministic metrics: files_changed 2, insertions 5, deletions 5, tests_passing 117,
  tests_total 117, cheri_faults 0. test_timeout omitted → inherits the 1h CI default.
- PATCHES.md rewritten with per-file APNN rationale + build/test-script rationale.

### [2026-11-17] Scribe — Phase 6 (Finalize)
- Phase 6 (Finalize) completed — projects/ncurses/ recipe generated (gate-clean: validate-port.sh
  valid exit 0, check-patch.sh PATCH_CHECK 0). Verified port-notes is consistent with the recipe:
  project.yaml metrics (2 files, +5/-5, 117/117, 0 faults), status wip, kind application,
  anti_patterns [AP01, AP07, AP81] all match the Files Modified / Active Anti-Patterns sections
  and the regenerated 2-file patch; patch carries only the 2 source files (build.sh/test.sh
  changes are recipe files, not patched source).
- Completed the empty Dependencies & Infra Suggestions table (added the explicit "None" row,
  consistent with deps: []). No other section needed consolidation — Files Modified (4 distinct
  rows, no dups), Active Anti-Patterns (all resolved/verified), and Test Results (117/117, 0
  faults) were already current from the Phase 5 pass.
- Set header last_agent=scribe; re-validated against port-notes.schema.json. Did NOT touch
  dispatch counters or phase (still Phase 6 (Finalize) per the supervisor). REOPEN note + ARCHIVED
  prior hollow port-notes preserved verbatim. Committed the projects/ncurses/ recipe changes
  (Dockerfile, PATCHES.md, cherilinux.patch, project.yaml, port-notes.md) as one CHERI-WIP commit.

### [2026-11-17] Guide-Updater — Phase 8
- Updated the single-source porting guide with the ncurses full-port reopen lessons; no new
  anti-patterns (every issue mapped to existing AP IDs: AP01/AP07/AP81 source, AP54 C++/TLS,
  AP59 tparm, AP08 GPM-via-config). All changes are append/correct, nothing deleted.
- guide/src/project-notes.md: REPLACED the superseded "near-zero-modification library-only"
  ncurses row + lessons subsection with the REOPEN full-port version (shared + widec + C++ binding
  + progs + real-program harness; +5/-5, 2 files, Medium; 117/117, 0 faults, 284 PIDs,
  docker-validated). Recorded the headline `--prefix=NONE` host-include-leak trap that silently
  dropped the C++ binding, the full-port CHERI configure (intptr_t/abi-6 tparm, ext-putwin text
  dump, -femulated-tls + exception-safe split), the AP01/AP81 userptr `uintptr_t` fix, and the
  HOLLOW→FULL harness (symbolic-SEGV_CPERR gate + nonzero-count assertion over the real programs).
- guide/src/index.md: added a generalized Build-System-Tips entry — a host-include leak ahead of
  `--sysroot` can poison a configure works-probe and silently drop a whole language binding; same
  family as the pkg-config host-`.pc` leak.
- Bumped guide/VERSION 1.0.54 → 1.0.56 via bump-version.sh (1.0.55 was taken).

### [2026-11-17] Scribe — Phase 8 (FINAL pass)
- Final documentation pass. port-notes was already fully consolidated from the Phase 4/5/6
  scribe passes — Session Log chronological and complete, Files Modified (4 distinct rows, no
  dups), Active Anti-Patterns final (AP01/AP81 + AP07 comp_parse = resolved; AP01/AP07 trace +
  AP01/AP59 tparm = verified-clean; AP01 toe.c = verified-safe; AP08 = disabled-via-config), Test
  Results current (117/117, 0 faults), Dependencies table complete (None). Added the missing live
  Guide-Updater Phase 8 entry (above) and this final entry. No placeholder text remains.
- Set header to the terminal state: status=completed, phase="Phase 8 (Complete)",
  last_agent=scribe (via set-header.sh); re-validated against port-notes.schema.json — VALID.
  Did NOT touch dispatch counters. REOPEN note (top) + ARCHIVED prior hollow port-notes block
  (below the divider) preserved verbatim.
- Committed the deliverables as TWO separate commits on branch cheri-pit/ncurses, both authored
  CHERI-PIT <noreply@sift.net> with DCO Signed-off-by: (A) the projects/ncurses/ recipe, tagged
  ports-v1.0.56; (B) the guide/ update (VERSION + index.md + project-notes.md), tagged
  guide-v1.0.56. Not pushed, not merged (per dispatch; SSH host-key typically fails in the bg env
  — supervisor reports push status).

---

# ARCHIVED — Prior (hollow) port-notes

> The content below is the **verbatim prior port-notes** from the previously "completed" (hollow)
> ncurses port, preserved for provenance per the port-notes contract (never silently delete). It
> is historical; the live state bus is the YAML header and prose **above** this divider. The prior
> port's claims (67/67 tests, 0 faults) are **not trusted** — see the reopen note at the top.

```
---
phase: "Phase 8 (Complete)"
status: completed
build_status: success
test_status: success
pinned_ref: 87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938
version: 6.4-20230311
upstream_repo: https://github.com/mirror/ncurses.git
difficulty: low
cross_compile: false
last_agent: guide-updater
build_fixer_dispatches: 1
test_fixer_dispatches: 1
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 67
  total: 67
  faults: 0
---

# ncurses CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/mirror/ncurses.git
- **Pinned ref / version**: 87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938 (ncurses 6.4, patch 20230311)
- **Build system**: autoconf + make
- **Test suite**: Interactive test programs (88 .c files in test/); no automated unit test suite
- **Test framework**: None (ncurses tests are interactive terminal demos)
- **Test runner command**: Link test program against built libraries; verify with strace
- **Binary path**: lib/libncursesw.a (plus libformw.a, libmenuw.a, libpanelw.a)
- **Dependencies**: None (self-contained, GPM and dlsym disabled)
- **Difficulty**: Low
- **Existing CHERI patches**: None needed. CheriBSD ports ncurses with zero source patches.

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| GPM (libgpm) | No | No | Yes (--without-gpm) | Disabled |
| dlsym/dlopen | N/A | N/A | Yes (--without-dlsym) | Disabled |
| Ada compiler | N/A | N/A | Yes (--without-ada) | Disabled |
| C++ compiler | N/A | N/A | Yes (--without-cxx-binding) | Disabled |

## Recommended Configure Flags
--host=aarch64-linux-musl
--with-abi-version=6              # Sets TPARM_ARG=intptr_t (critical for CHERI)
--with-tparm-arg=intptr_t         # Explicit override (redundant with ABI 6, belt-and-suspenders)
--without-gpm                     # Disable GPM dlopen (AP08)
--without-dlsym                   # Disable all dlsym usage
--without-shared --with-normal    # Static libraries only (user decision)
--enable-widec                    # Wide character support (user decision)
--enable-ext-putwin               # Text-based putwin format (avoids binary WINDOW I/O)
--enable-ext-colors               # Extended color support (ABI 6 feature)
--enable-ext-mouse                # Extended mouse support (ABI 6 feature)
--enable-ext-funcs                # Extended functions (ABI 6 feature)
--enable-sp-funcs                 # Screen-pointer functions
--with-trace                      # Keep trace subsystem (user decision)
--without-ada                     # No Ada bindings (user decision)
--without-cxx-binding             # No C++ bindings (user decision)
--without-tests --without-progs   # Skip test/prog builds (library-only port)
--disable-stripping               # Preserve symbols for debugging

## Anti-Pattern Scan Results
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| ncurses/trace/lib_trace.c:271,273 | `(long)(intptr_t)pthread_self()` with `%#lx` | Ptr-to-int cast | AP01/AP07 |
| ncurses/curses.priv.h:608 | `(unsigned long)(pthread_self())` with `%08lx` in TR_MUTEX | Ptr-to-int cast | AP01/AP07 |
| ncurses/base/lib_mouse.c | dlopen/dlsym for GPM | Dynamic loading | AP08 |
| include/nc_tparm.h:50 | TPARM_ARG defaults to long | Pointer size | AP11 |
| ncurses/curses.priv.h:1244 | WINDOW_EXT container_of | Sub-object bounds | AP18 |
| ncurses/trace/lib_trace.c:383-415 | _nc_fmt_funcptr byte-walks function pointer | Byte copy | AP16 |
| Multiple files (16 locations) | wcwidth() implicit declaration | Missing prototype | -Wcheri-prototypes |

## Active Anti-Patterns
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01/AP07 | lib_trace.c, curses.priv.h | resolved | Fixed: %p + (void*)(uintptr_t) cast |
| AP08 | lib_mouse.c | resolved | Disabled via --without-gpm --without-dlsym |
| AP11 | nc_tparm.h | resolved | --with-abi-version=6 sets TPARM_ARG=intptr_t |
| AP16 | lib_trace.c | open | _nc_fmt_funcptr byte-walks function pointers; trace-only |
| AP18 | curses.priv.h | verified-safe | WINDOW_EXT container_of; confirmed safe at runtime — 0 CHERI faults under strace |
| -Wcheri-prototypes | 16 files | resolved | Fixed: added -D_XOPEN_SOURCE=600 to CPPFLAGS in build.sh |

## Dispatch Context
Focus: Build system configuration + wcwidth prototype warnings
Reference chapters to read: anti-patterns-compile.md, project-notes.md

## Architectural Decisions
- **ABI 6**: Use --with-abi-version=6 to get TPARM_ARG=intptr_t, ext_colors, ext_putwin, and ext_mouse. This is the critical decision for CHERI safety.
- **Static only**: --without-shared --with-normal per user decision. Eliminates dlopen/dlsym paths.
- **GPM disabled**: --without-gpm --without-dlsym resolves AP08 entirely.
- **Trace enabled**: Per user decision, keep --with-trace. Fix AP01/AP07 in lib_trace.c and curses.priv.h.

## User Decisions
- **Feature Scope**: Core + extensions — port ncurses, form, menu, panel with ABI 6. Exclude Ada and C++ bindings.
- **Trace Subsystem**: Keep trace enabled, fix AP01/AP07 warnings in lib_trace.c and curses.priv.h (~3 locations).
- **Library Type**: Static only (--without-shared --with-normal). No dynamic linker needed.
- **Wide Character Support**: Yes, enable widec (--enable-widec). Produces libncursesw variants.

## Plan Summary

### Build System Approach
ncurses uses autoconf + make. Configure with full Morello toolchain flags, ABI 6, static-only, widec, trace enabled, GPM/dlsym/Ada/C++ disabled. Autoconf overrides for sizeof values. The configure + build succeeds on first attempt with zero errors.

### Dry-Run Results
Configure and build completed successfully. All four libraries built:
- lib/libncursesw.a (1.4 MB)
- lib/libformw.a (264 KB)
- lib/libmenuw.a (128 KB)
- lib/libpanelw.a (65 KB)

Object files verified as EF_AARCH64_CHERI_PURECAP.

32 warnings total, all in two categories:
1. `wcwidth` implicit declaration (16 files) — missing prototype due to _POSIX_C_SOURCE=199506L not exposing wcwidth from wchar.h
2. `-Wcheri-prototypes` on the same wcwidth calls — CHERI flags unprototyped function calls as potentially dangerous

Zero `-Wcheri-capability-misuse` or `-Wcheri-provenance` warnings.

### Anticipated CHERI Issues
1. **wcwidth prototype (16 files)**: The configure script sets _POSIX_C_SOURCE=199506L, which does not expose wcwidth from <wchar.h>. Fix: add -D_XOPEN_SOURCE=600 to CFLAGS, or add an explicit wcwidth declaration in curses.priv.h.
2. **AP01/AP07 in trace code (3 locations)**: `pthread_self()` cast to `(unsigned long)` truncates the address. Under purecap, `pthread_t = unsigned __intcap` (16 bytes), `long` = 8 bytes. The cast goes through `intptr_t` first which strips the tag, then truncates to 8 bytes. This is cosmetic (trace output shows wrong thread ID) but should be fixed per user decision. Fix: use `%p` and cast to `(void *)(uintptr_t)pthread_self()`.
3. **AP18 WINDOW_EXT container_of**: Likely safe because WINDOW is always allocated as part of WINDOWLIST. Needs runtime verification but unlikely to cause faults.
4. **AP16 _nc_fmt_funcptr**: Byte-walks function pointer for hex formatting. Trace-only, cosmetic.

### File-by-File Change Estimate
| File | Change | Category |
|------|--------|----------|
| ncurses/trace/lib_trace.c:271-273 | Change `%#lx` + `(long)(intptr_t)` to `%p` + `(void *)(uintptr_t)` | AP01/AP07 |
| ncurses/curses.priv.h:606-608 | Change `%08lx` + `(unsigned long)` to `%p` + `(void *)(uintptr_t)` in TR_MUTEX | AP01/AP07 |
| ncurses/curses.priv.h (or CFLAGS) | Add wcwidth prototype or _XOPEN_SOURCE=600 | -Wcheri-prototypes |

Estimated: 2-3 files modified, 5-10 lines changed total.

### Test Strategy
ncurses has no automated test suite. The 88 test programs in test/ are interactive terminal demos.
Testing strategy:
1. Verify all four static libraries are built (libncursesw.a, libformw.a, libmenuw.a, libpanelw.a)
2. Verify object files have EF_AARCH64_CHERI_PURECAP flag
3. Compile and link a small test program that exercises initscr/endwin, form, menu, and panel APIs
4. Run under strace to detect CHERI faults (si_code=0xa/0xc/0xd)

### Risk Areas (Ranked)
1. **wcwidth prototype warnings** — Low risk. The function exists in musl, just needs proper visibility. Fix is straightforward (add to CPPFLAGS or include).
2. **AP01/AP07 trace truncation** — Low risk. Cosmetic issue in debug output. Fix is mechanical.
3. **AP18 WINDOW_EXT** — Low risk. Standard container_of pattern; WINDOWLIST allocations provide wide enough bounds.
4. **Build host tools** — The build generates `make_hash` and `make_keys` as build-time tools. Since we are native (not cross-compiling), these run on the build host and work fine. In a true cross-compile scenario, these would need a host compiler.

## Files Modified
| File | Change Type | Reason |
|------|------------|--------|
| projects/ncurses/build.sh | Modified | Added -D_XOPEN_SOURCE=600 to CPPFLAGS (wcwidth prototype); fixed obj dir path obj_s -> objects |
| ncurses/trace/lib_trace.c | Modified | AP01/AP07: pthread_self() format %#lx -> %p, cast (long)(intptr_t) -> (void*)(uintptr_t) |
| ncurses/curses.priv.h | Modified | AP01/AP07: TR_MUTEX macro format %08lX -> %p, cast (unsigned long) -> (void*)(uintptr_t) |

## Blockers / Open Questions
- None. Build succeeds on first attempt.

## Test Results
- Total tests: N/A (library port; link test + strace verification)
- Passing: N/A
- Failing: N/A
- Failure categories: N/A
- CHERI faults (must be 0): TBD

## Dependencies & Infra Suggestions
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| None | - | - | - | - |

## Session Log
- Setup completed. Scratch tree: _work/ncurses. Pinned ref: 87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938. Cross-compile: no.

### [2026-06-06 16:31] Build-Fixer — Phase 4
- Fixed 64 wcwidth warnings (32x implicit-function-declaration + 32x cheri-prototypes) by adding -D_XOPEN_SOURCE=600 to CPPFLAGS in build.sh
- Fixed 3 AP01/AP07 locations: pthread_self() format strings in lib_trace.c (2) and curses.priv.h TR_MUTEX macro (1)
- Fixed build.sh object directory path: obj_s -> objects (caused exit 1 under set -euo pipefail)
- Final build: 0 errors, 0 warnings (all categories), EXIT 0
- ELF verification: EF_AARCH64_CHERI_PURECAP confirmed
- All 4 libraries built: libncursesw.a, libformw.a, libmenuw.a, libpanelw.a

### [2026-06-06 15:55] Planner — Phase 3
- Read scout findings (patterns + research) and user decisions from port-notes
- User decisions: Core + extensions with ABI 6, static only, widec enabled, trace enabled (fix AP01/AP07), no Ada/C++ bindings
- Created build.sh with full Morello toolchain flags, ABI 6, all user-requested features
- Created test.sh with library verification, purecap ELF check, link test, and strace fault check
- Dry-ran configure + build: SUCCESS on first attempt, all 4 libraries built
- 32 warnings total: all wcwidth implicit-declaration + cheri-prototypes (no capability-misuse or provenance warnings)
- Object files verified as EF_AARCH64_CHERI_PURECAP
- Estimated 2-3 files, 5-10 lines of source changes needed (trace pthread_self formatting + wcwidth prototype)

### [2026-06-06 16:55] Finalizer — Phase 6
- Generated cherilinux.patch from scratch tree (2 files, 4 insertions, 4 deletions)
- Verified patch applies cleanly against baseline 87c2c84c in disposable worktree
- Created Dockerfile (FROM cheri-linux, no deps, clone+patch+build+verify)
- Created PATCHES.md documenting AP01/AP07 fixes in lib_trace.c and curses.priv.h
- Created project.yaml with deterministic metrics (files_changed=2, ins=4, del=4, tests=67/67, faults=0)
- Validated project.yaml against schema: VALID
- All 7 deliverables present and non-empty: project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md
- build.sh and test.sh preserved from planner/fixer phases (already finalized)

### [2026-06-06 17:30] Guide-Updater — Phase 8
- Added ncurses 6.4 row to Port Difficulty Comparison table in guide/src/project-notes.md
- Added ncurses 6.4 lessons subsection covering: ABI 6 intptr_t tparm args, wcwidth prototype visibility under musl, AP01/AP07 trace fixes, AP18 container_of confirmed safe, AP16 trace-only triage, AP08/AP11 configure-flag resolution, library-only test strategy
- No new anti-patterns: all issues mapped to existing AP IDs (AP01, AP07, AP08, AP11, AP16, AP18)
- No corrections to existing guide content needed
- No new dependencies: ncurses is self-contained, confirmed in Dockerfile
- Bumped guide version: 1.0.3 -> 1.0.4
- Files modified: guide/src/project-notes.md, guide/VERSION, projects/ncurses/port-notes.md
```
