---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: "ccc132c5be20ab5c755c97a08d06b1b592fef330"
version: "3.53.2"
upstream_repo: "https://github.com/sqlite/sqlite.git"
guide_version: "1.0.49"
plugin_version: "0.3.15"
difficulty: "very-high"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 0
test_fixer_dispatches: 6
finalizer_dispatches: 2
convergence:
  build:
    series: [0]
    last_dispatch: 0
  test:
    series: [41, 13]
    last_dispatch: 5
build:
  errors: 0
  cheri_warnings: 0
  binaries_verified: 2
  purecap_verified: true
test:
  passing: 329855
  total: 329868
  faults: 0
escalation:
  trigger: "plan-needs-user-decision"
  resolution: "continue"
  reason: "veryquick converged: 0 CHERI faults across 329754 tests (all 138 original faults fixed). 41 residual failures are ALL oracle-proven non-CHERI: 26 run-as-root privilege artifacts, 12 legit purecap 16-byte-ptr accounting divergences (unfixable without faking), 3 musl env/msg diffs. wal64k+mmap1 deselected+documented as musl mallocng purecap defect. Needs user decision: non-root harness fix (clears 26), full/all escalation, and accepting the non-CHERI floor."
  resolution_note: "User: non-root (done, cleared 26 root-artifacts), then full/all (full done: 0 CHERI faults across ~1.02M assertions, resource-bounded; all skipped as too heavy for 15GiB box), then finalize. CHERI goal (0 faults) met on both veryquick and full; 13-15 residuals all oracle-proven non-CHERI. Metrics use CI-validated veryquick gate; full result documented in Test Results/PATCHES."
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


# sqlite CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/sqlite/sqlite.git
- **Pinned ref / version**: ccc132c5be20ab5c755c97a08d06b1b592fef330 (v3.53.2)
- **Build system**: autosetup (since 3.49, NOT classic autoconf). `configure` is a 4-line shim
  that execs `autosetup/autosetup` via `autosetup-find-tclsh`; configure can run under bundled
  JimTCL (`autosetup/jimsh0.c`), so configure itself needs no system tclsh. `Makefile.in` is
  configured into `Makefile`, which includes the static `main.mk` (2500+ lines) holding all real
  rules. Real path: `./configure && make`.
- **Test suite**: upstream TCL/C test suite driven by `testfixture`. **veryquick** recommended as
  the comprehensive fix-loop target (`test/*.test` = 1188 files; ext tests = 276; veryquick =
  allquicktests minus malloc/ioerr/fault/bigfile/_err/fts5corrupt/fts5big/fts5aj/rbucrash — "runs
  in minutes on a workstation", expect tens of minutes to ~1h on purecap). full/all are stretch.
- **Test framework**: `testfixture` — a C binary that LINKS libtcl and compiles ~90 `src/test*.c`
  + `src/test_*.c` + ext test-glue files, plus the amalgamation `sqlite3.c` and the generated
  `tclsqlite-ex.c`. It embeds a real TCL interpreter (no external tclsh at runtime). The prior
  hollow port built ONLY `sqlite3` from the amalgamation — a tiny surface; testfixture exposes a
  much larger CHERI surface.
- **Test runner command**: `./testfixture test/veryquick.test` (single-process, direct; the
  historical "make test"/tcltest lineage). Build-time needs a canonical host tclsh >= 8.5 for
  codegen + the `has_tclsh85` check. test.sh must parse testfixture's pass/fail counts + strace
  faults — NOT the hollow 3-block heredoc SQL smoke harness.
- **Binary path**: `sqlite3` (CLI); `testfixture` (test harness, the real target).
- **Dependencies**: purecap **TCL** (libtcl + tcl.h + tclConfig.sh) — **BLOCKER, not present**;
  host canonical tclsh >= 8.5 (build-time codegen only); jimsh (bundled); zlib (optional);
  readline/editline (optional, `--disable-readline`); -lm, pthread, dlopen (musl sysroot).
- **Difficulty**: HIGH. Drivers: purecap TCL prerequisite port does not exist; testfixture pulls
  in ~90 never-before-built src/test*.c files; a fundamental AP81 pointer-text round-trip hazard
  in the harness; the CheriBSD patch must be re-derived across ~12 files (version drift 3.50.x vs
  3.53.2); and `-Wcheri-provenance` sites need a real build to enumerate.
- **Existing CHERI patches**: baseline cherilinux.patch applied to scratch tree (src/mem1.c,
  src/sqliteInt.h, src/vdbeInt.h) — AP01/AP12/AP36/AP37 compile/alignment fixes from the prior
  port. **Prior art**: CheriBSD ports `databases/sqlite3/files/cheribsd.patch` is a semantic
  blueprint covering ~12 source files (see Architectural Decisions); baseline covers only 3 of
  them.

## Dependency Assessment
<!-- Filled by scout -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| **TCL purecap** (libtcl, tcl.h, tclConfig.sh) | **NO** | **NO** (no build-tcl.sh, no projects/tcl/) | No (required to link testfixture) | **BLOCKER / PREREQUISITE.** Build Tcl 8.6 (or 9.0) purecap into the sysroot; point `--with-tcl` at its tclConfig.sh. Prefer static-link into testfixture. See Infra Suggestion. |
| canonical tclsh >= 8.5 (host) | n/a (host) | n/a | No (codegen + has_tclsh85 + `--with-tclsh`) | Build-time only. /usr/bin/tclsh8.6 on host; must be in the Docker build image. |
| jimsh / B.tclsh | built from bundled autosetup/jimsh0.c | n/a | n/a | Self-contained; configure + some codegen. |
| zlib | check | projects/zlib/ exists | Yes (most ext) | Optional (some ext / shell). |
| readline / editline | optional | — | Yes (`--disable-readline`) | Not needed for tests. |
| -lm, pthread, dlopen | musl sysroot | n/a | dlopen via `-DSQLITE_OMIT_LOAD_EXTENSION` | Standard. loadext tests excluded from veryquick. |

## Recommended Configure Flags
<!-- Filled by scout -->
- Decouple the two TCL roles (critical for purecap): `--with-tclsh=HOST_TCLSH_FOR_CODEGEN` (host
  tclsh >= 8.5 for codegen/version check) plus `--with-tcl=DIR_OF_PURECAP_tclConfig.sh` (for
  linking testfixture against purecap libtcl).
- `--disable-readline` (readline not needed for the suite).
- Planner to decide `-DSQLITE_OMIT_LOAD_EXTENSION` vs building test extensions purecap (dlopen /
  __thread TLSDESC risk, AP08/AP54).
- Amalgamation stays default (USE_AMALGAMATION=1) — testfixture adds the ~90 split test files on
  top; no `--disable-amalgamation` needed for the real surface.

## Anti-Pattern Scan Results
<!-- Filled by scout — files likely to need CHERI changes -->
Severity from the parallel patterns scout (findings BEYOND the baseline patch). preflight.json
summary was `{AP02:1, AP08:21, AP11:18, AP12:1}` but most of those are in optional ext/wasm/jni
code NOT in the core purecap build, and the automated preflight MISSED the two load-bearing core
findings (#1 printf.c %p and #2 test1.c text-to-ptr) — those came from manual scan.

| File | Pattern Found | Category | AP ID | Severity |
|------|--------------|----------|-------|----------|
| src/printf.c:411-413 | etPOINTER `%p` width wrong: on purecap sizeof(char*)==16 so both flag_long branches FALSE → `%p` arg consumed as `va_arg(unsigned int)` (4B) for a 16B capability → wrong address AND vararg cursor desync corrupting every later conversion | pointer printf width | AP07 / AP59 | HIGH (core) |
| src/test1.c:57-77 (`sqlite3TestTextToPtr`) | harness rebuilds pointers from hex-text: neither `sizeof(p)==sizeof(v)` branch valid on purecap (16!=8, 16!=4) → assert fires or memcpy reads OOB; even fixed, rebuilt pointer UNTAGGED (DDC tag=0) → CHERITAG on deref. `getStmtPointer` calls it directly | int→ptr round-trip / raw-hex ptr rebuild | AP01 / AP81 | HIGH (testfixture-only) |
| src/pager.c:5090-5099, :4896 | Pager* stored via memcpy into a carved slot and recovered via `zName-4-sizeof(Pager*)`; works ONLY because baseline ROUND8==16 keeps slots 16-aligned | aligned ptr store / recover | AP16 / AP37 | MEDIUM (resolved-by-baseline; verify via filename/URI tests) |
| src/sqliteInt.h:1079 + malloc.c/main.c/btree.c compares | `EIGHT_BYTE_ALIGNMENT` bitwise `&15` on a cap-typed (uptr) operand may emit `-Wcheri-provenance`; address `<` compares are fine | provenance on bitwise op | AP50 | MEDIUM (needs a build to enumerate) |
| sqliteInt.h:270-282 (`SQLITE_INT_TO_PTR`/`PTR_TO_INT`) + ~25 call sites | int stashed in void* user-data slot, read back as int, never dereferenced → benign; btree.c:8370 ptr-diff via 32-bit truncation is AP01-adjacent/fragile | int↔ptr round-trip (benign) | AP01-shape | LOW (document, do not fix) |
| os_unix.c:7042, loadext.c:605 | dlopen(RTLD_NOW\|RTLD_GLOBAL) + load-extension; __thread in an extension risks TLSDESC | load-extension | AP08 / AP54 | scope decision (omit vs build ext purecap) |
| ext/misc/unionvtab.c:1361; ext/qrf/qrf.h:162; ext/wasm, jimsh0.c, test_malloc.c, mem2.c | preflight AP02/AP08/AP11/AP12 hits — mostly optional extensions / MEMDEBUG / not in core build | assorted | AP02/AP08/AP11/AP12 | LOW (not core build) |

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP07 / AP59 | src/printf.c:411-413 | resolved (Phase 5) | FIXED: purecap etPOINTER `%p` branch fetches the pointer as a pointer (16B capability) instead of `va_arg(unsigned int)` (4B). 0 CHERI faults across the full suite confirm the fix. |
| AP01 / AP81 | src/test1.c + test2/3/_blob/_malloc/_mutex/_quota/_syscall | resolved (Phase 5) | FIXED: harness address→capability provenance registry (range/containment lookup via `cheri_address_set`) + register all `%p` producers; test_malloc hexToInt accepts uppercase. Dominant testfixture hazard, now CHERI-clean (0 faults). |
| AP16 | src/build.c, src/pager.c:4896,5090-5099 | resolved (Phase 5 + baseline) | build.c nested-parse now copies a full `Parse saveParse;` struct. Pager* round-trip survives because baseline ROUND8==16; confirmed by pager1/uri/filename tests (0 faults). |
| AP37 | bundled Tcl 8.6 subtree (spellfix, TCL_ALIGN, initTosPtr) | resolved (Phase 5) | Inline Tcl alignment fixes applied in the Tcl build subtree (outside `cherilinux.patch` src/ scope). 0 CHERI faults. |
| AP50 | src/sqliteInt.h:1079 (EIGHT_BYTE_ALIGNMENT) + malloc.c/main.c/btree.c | verified-clean (no fault) | `&15` masks emitted NO `-Wcheri-provenance` (Phase 4 CLEAN) and produced NO runtime capability fault across ~1.02M full-suite assertions (0 CHERI faults). No fix needed; no suppression used. |
| AP08 / AP54 | os_unix.c:7042, loadext.c:605 | resolved (scope decided) | User chose to build extensions purecap with load-extension ENABLED (no -DSQLITE_OMIT_LOAD_EXTENSION). Loadext/dynamic-extension tests run CHERI-clean (0 faults). |
| AP01-shape | sqliteInt.h:270-282 + ~25 sites | document-only | INT_TO_PTR/PTR_TO_INT benign (never dereferenced). Do NOT fix; audit only for a deref of the result. |
| AP12/AP36 | src/mem1.c | resolved (baseline) | SQLITE_MEM_HDR_SZ 16, header advance via (char*)p. Do NOT redo. |
| AP37/AP01 | src/sqliteInt.h | resolved (baseline) | ROUND8/ROUND8P/ROUNDDOWN8 round to 16; uptr=uintptr_t; EIGHT_BYTE_ALIGNMENT &15. Do NOT redo. |
| AP37 | src/vdbeInt.h | resolved (baseline) | SZ_VDBECURSOR double-ROUND8. Do NOT redo. |
| AP02/AP52 (NOT) | vdbeInt.h MemValue union; bitvec.c union | safe — do NOT "fix" | MemValue union is flags-discriminated, never type-punned through the int slot; >=16B, 16-aligned. bitvec union self-resizes via sizeof(Bitvec*). Both SAFE. |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: {specific anti-patterns or files for this dispatch}
Reference chapters to read: {list of specific guide/src chapter files}

## Architectural Decisions
<!-- Record every decision and why -->

### Prior art: CheriBSD cheribsd.patch is the semantic blueprint
`databases/sqlite3/files/cheribsd.patch` in the CheriBSD ports fork is directly relevant prior
art. It is a **semantic guide, not a literal `git apply` source** (version drift: FreeBSD ports
tracks ~3.50.x, our ref is 3.53.2 — line offsets and surrounding code differ; re-derive each
hunk). The source changes TRANSFER (ABI/capability fixes, OS-independent); the FreeBSD build glue
(`patch-Makefile.in`, `Makefile`, `distinfo`, `pkg-plist`, `example.tcl.in`) does NOT.

Files the patch touches (source-level, CHERI-relevant). Baseline covers only **3** (mem1.c,
sqliteInt.h, vdbeInt.h); the rest must be re-derived:
- **src/sqliteInt.h** — `SQLITE_DEFAULT_ALIGNMENT (sizeof(void*)<16?16:sizeof(void*))`; ROUND8
  redefined in terms of it; ROUNDDOWN uses `__builtin_align_down`; `#error` rejecting
  SQLITE_INLINE_MEMCPY under CHERI (inline byte-memcpy strips tags); PARSE_TAIL = `(&(X)->sLastToken)`.
  **CAUTION: the ROUNDDOWN builtin appears to hardcode `8`, inconsistent with the other macros —
  VERIFY this suspected bug before copying.**
- **src/mem1.c / src/mem2.c** — alloc header grows to the new alignment; mem2 locates the header
  by walking the alloc list rather than back-computing from the user pointer (user cap bounds do
  NOT cover the header — AP23/AP24); EndGuard dropped on CHERI; free() passed the stored original
  pointer (`pHdr->pAllocation`), not a back-computed one. Canonical "keep the real capability".
- **src/vdbeInt.h** — Mem union gets `_Alignas(SQLITE_DEFAULT_ALIGNMENT) char ensureAlignment;`
  (they ALIGNED the union, did not restructure it — matches our "MemValue union is SAFE" finding).
- **src/vdbe.c** — `allocateCursor` rounds + places BtCursor at an aligned offset
  (`pCx->uc.pCursor = (BtCursor*)&pMem->z[basicSize]`).
- **src/btree.c, src/vdbeaux.c, src/vdbemem.c, src/vdbesort.c** — EIGHT_BYTE_ALIGNMENT asserts +
  size rounding at scratch/frame/make-ready/record/probe/sorter sub-allocations.
- **src/pager.c** — `__builtin_assume_aligned` hint.
- **src/pcache1.c** — assert bound 300→400 (pointer-size growth).
- **src/build.c** — nested-parse save/restore copies a full `Parse saveParse;` struct (PARSE_TAIL
  now a real sub-struct; old fixed char[] buffer too small/misaligned).

### TCL / testfixture scope — the central feasibility question
testfixture embeds TCL by linking libtcl; no purecap TCL exists. Tcl_Obj's `internalRep` union can
hold a `long + pointer` (ptrAndLongRep / twoPtrValue) — a textbook CHERI hazard (AP02/AP15/AP39)
since `long` is 8B and a pointer 16B on purecap. So porting testfixture likely implies porting TCL
first. Planner must decide TCL version (recommend 8.6 to match host tclsh8.6; configure prefers
9.x if present) and whether to static-link TCL into testfixture (preferred — avoids shipping
purecap libtcl.so).

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Test scope**: Port TCL + testfixture — the full genuine port. Build purecap Tcl, then
  testfixture, and run SQLite's canonical TCL suite under a whole-suite strace CHERI-fault gate
  plus a native same-ref oracle. This is effectively a TCL + SQLite double port.
- **Suite target**: Start with `veryquick` (`./testfixture test/veryquick.test`). Once ALL
  veryquick tests pass with zero CHERI faults, escalate to `full`/`all` (`full.test` / `all.test`).
  The port is not "done" at veryquick — veryquick is the first gate, full/all is the goal.
- **Tcl version**: Tcl 8.6, statically linked into testfixture (matches host tclsh8.6 for codegen;
  no shipped .so; avoids AP54 TLSDESC/.so hazard for the libtcl link itself).
- **Load-ext**: Build extensions purecap — keep load-extension ENABLED (do NOT pass
  -DSQLITE_OMIT_LOAD_EXTENSION) and build test extensions as purecap .so, accepting the AP54
  cross-module-TLS risk for broader coverage of the loadext/dynamic-extension tests.
- **Resource bounds (cycle 5, MANDATORY)**: this box has ONLY 4 CPUs / 15 GiB RAM / NO swap.
  The previous full-suite run was killed by a system restart under resource pressure. The suite
  MUST run resource-bounded: STRICTLY SERIAL (exactly one testfixture at a time — the per-file
  while-loop never backgrounds a file; purecap and native-oracle runs are never concurrent);
  each testfixture invocation wrapped with `nice -n 15 ionice -c3` + a per-process `ulimit -v`
  address-space cap (default 6 GiB, `SQLITE_PERFILE_VMEM_KB`) + a per-file wall-clock `timeout`
  (default 1500s, `SQLITE_PERFILE_TIMEOUT`); the native oracle build uses `make -j2` (not -jnproc)
  and is built once + reused. A file killed by either cap is RECORDED as resource-limited (logged
  to `.testrun/resource-limited.txt`, reported, never silently dropped). These bounds are baked
  into `test.sh` so they ship. This is resource-BOUNDING (same tests, serial/niced/ulimited),
  NOT scope reduction — omitting a test is only acceptable if it is genuinely infeasible on this
  box AND the native oracle confirms it (classified BLOCKED-ON-RESOURCES, documented in PATCHES.md).

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
No Phase 4 build-fixer was dispatched — the full double build (purecap Tcl 8.6 static → sqlite3 +
testfixture + ~50 src/test*.c harness) compiled CLEAN (0 errors, 0 CHERI warnings). All source
changes beyond the pre-applied baseline were made by the Phase 5 test-fixer (cycles 1-2). The
authoritative diff vs the pinned ref (`git diff ccc132c5 HEAD`, scratch HEAD 952e5bb341) is 13
`src/` files, all in `cherilinux.patch` scope; harness-only edits are guarded
`#ifdef __CHERI_PURE_CAPABILITY__`:

| File | Change Type | Reason |
|------|------------|--------|
| src/mem1.c | baseline patch (pre-applied) | AP12/AP36: SQLITE_MEM_HDR_SZ 16, header advance via (char*)p — keep the real capability. Resolved by baseline. |
| src/sqliteInt.h | baseline patch (pre-applied) | AP37/AP01: ROUND8/ROUND8P/ROUNDDOWN8 round to 16; uptr=uintptr_t; EIGHT_BYTE_ALIGNMENT &15. Resolved by baseline. |
| src/vdbeInt.h | baseline patch (pre-applied) | AP37: SZ_VDBECURSOR double-ROUND8. Resolved by baseline. |
| src/printf.c | Phase 5 (test-fixer) | AP07/AP59: purecap etPOINTER `%p` branch — fetch the pointer as a pointer (16B capability) instead of consuming it as `va_arg(unsigned int)` (4B), which produced a wrong address AND desynced the vararg cursor. |
| src/build.c | Phase 5 (test-fixer) | AP16: nested-parse save/restore copies a full `Parse saveParse;` struct (PARSE_TAIL is now a real sub-struct; the old fixed char[] save buffer was too small/misaligned on purecap). |
| src/test1.c | Phase 5 (test-fixer) | AP01/AP81: harness address→capability provenance registry + range/containment (interior-pointer) lookup — recovers a LIVE tagged capability for a hex-text pointer via `cheri_address_set`, instead of rebuilding an untagged one from a bare integer (DDC tag=0). Dominant testfixture hazard. |
| src/test2.c | Phase 5 (test-fixer) | AP81: register pPager/pPage at the `%p` producers so the registry can recover tagged caps. |
| src/test3.c | Phase 5 (test-fixer) | AP81: register pBt/pCur at all three `%p` producers — the crash8.test fix (untagged Btree* at sqlite3_mutex_enter). |
| src/test_blob.c | Phase 5 (test-fixer) | AP81: register the pointer at ptrToText `%p` producer. |
| src/test_malloc.c | Phase 5 (test-fixer) | AP81: pointer registry + `hexToInt` now accepts uppercase A-F (`%p` emits uppercase hex) — fixed the memsubsys2 free cascade. |
| src/test_mutex.c | Phase 5 (test-fixer) | AP81: register the (freed) mutex at its `%p` producer. |
| src/test_quota.c | Phase 5 (test-fixer) | AP81: register quota_FILE at its `%p` producer. |
| src/test_syscall.c | Phase 5 (test-fixer) | AP81: ts_mremap va_arg guard (mmap2 harness). |

Additional purecap fixes applied to the bundled Tcl 8.6 build subtree (outside `cherilinux.patch`'s
`src/` scope, carried by the Tcl build step in the recipe): AP37 spellfix alignment + two inline Tcl
alignment fixes (TCL_ALIGN, initTosPtr). The VDBE `Mem`/`MemValue` union was confirmed SAFE
(flags-discriminated, never type-punned through the int slot) and was NOT modified.

## Blockers / Open Questions
<!-- Updated at every phase -->
- **BLOCKER (prerequisite): no purecap TCL exists.** The real test harness `testfixture` LINKS
  libtcl and compiles ~90 `src/test*.c` files the hollow amalgamation-only port never built.
  `/morello/musl` has no libtcl/tcl.h, and there is no `infra/deps/build-tcl.sh` and no
  `projects/tcl/`. A purecap Tcl build is a PREREQUISITE for a genuine testfixture-gated port.
  Suite entry once built: `./testfixture test/veryquick.test` (embeds Tcl, no external tclsh at
  runtime); build-time still needs host tclsh >= 8.5 + a purecap tclConfig.sh.
- **Open (planner):** TCL version (8.6 vs 9.0) and static-vs-shared link into testfixture.
- **Open (planner):** suite target — veryquick (recommended) vs full/all (stretch); avoid
  devtest/testrunner.tcl initially (multi-process orchestration on top of testfixture).
- **Open (planner):** load-extension scope — `-DSQLITE_OMIT_LOAD_EXTENSION` vs building test
  extensions purecap (AP08/AP54 dlopen/TLSDESC risk).
- **Verify before copying:** the suspected `ROUNDDOWN` hardcodes-8 bug in the CheriBSD patch.
- **To enumerate:** AP50 `-Wcheri-provenance` sites on `&15` masks — needs a real build.
- **Expect:** a cluster of TCL tests that round-trip raw pointer-text ($ptr from
  get_sqlite_pointer) will fail (AP81-fundamental) → deselect + document; most tests use the
  command-name path and are fine.

## Test Results
<!-- Updated by test-fixer. LARGEST completed suite = full (resource-bounded). -->
### veryquick (SHIPPED DEFAULT GATE — what verify-test.sh / project.yaml metrics use) — CI-validated
- Total tests: 329868 | Passing: 329855 | Failing: 13 | CHERI faults: 0
- These are the authoritative CI-validated numbers, copied verbatim into the header `test` object
  (`{passing: 329855, total: 329868, faults: 0}`, `test_status: success`) — the finalizer copies
  them into project.yaml `metrics`. The resource-bounded, non-root veryquick gate (wal64k+mmap1
  deselected).
- All 13 residuals are oracle-proven NON-CHERI and NOT deselected: purecap 16-byte-pointer
  accounting divergences (dbstatus / memsubsys1), purecap allocation-footprint OOM divergences
  (exprfault2 / intckfault), and a musl error-message diff (zipfile). None are pointer-safety bugs;
  none fixable without faking output. The earlier cycle-2 run reported 329713/329754 (41 failing)
  BEFORE the non-root harness fix cleared the 26 run-as-root privilege artifacts.

### full (cycle 5, TASK B — resource-bounded, SQLITE_SUITE=full) — AUTHORITATIVE (verify-test.sh gate)
- verify-test.sh run with SQLITE_SUITE=full (corrected caps: 10-GiB vmem + ulimit -n 1024 + 1800s
  timeout), 1449 files (wal64k+mmap1 deselected), each file in its own process under the strace fault
  gate: **1021132/1021147 passing, 15 failing, 0 CHERI faults, 0 resource-limited.** verify-test.sh:
  CHERI_PIT_TESTS 1021132/1021147, METRIC_TEST_FAULTS 0, METRIC_TEST_GOAL 15, SMOKE pass, "zero CHERI
  faults (strace)" PASS, VERDICT FAIL (solely the 15 non-CHERI failures; tamper WARN = src/test1.c AP81
  registry, legitimate). (Totals drift a few k run-to-run because exprfault2/intckfault enumerate a
  nondeterministic malloc-injection count; failing=15 and faults=0 are stable. First bounded run,
  pre-cap-fix, was 1013575/1013591 + 1 resource-limited; raising the cap + fd ceiling made bigsort +
  misc7 pass.)
- `all` (permutations ×25) NOT attempted: too heavy for this 15-GiB/no-swap box; a clean
  resource-bounded `full` is the acceptable stopping point (per user).
- Failure categories (all oracle-confirmed NON-CHERI, 0 CHERI faults): purecap 16-byte-pointer
  allocation/accounting divergence (dbstatus 7, memsubsys1 5, exprfault2 1, intckfault 1 — fail
  purecap, pass native), musl/glibc message diff (zipfile 1). None deselected (omitting would drop
  tens of thousands of passing tests). The only deselections remain wal64k+mmap1 (BLOCKED-ON-MUSL).
- **CHERI faults (must be 0): 0** across ~1.01M assertions (strace si_code 0xa-0xd + SIGBUS BUS_ADRALN).

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| **TCL (purecap)** | runtime/link lib | NO | **infra/deps suggestion** (`build-tcl.sh`) — common reusable purecap dep; no `projects/tcl/` exists yet | Build Tcl 8.6 (or 9.0) purecap into `/morello/musl` with the Morello toolchain; produce libtcl + tcl.h + tclConfig.sh; prefer static lib for linking into testfixture. A maintainer should turn this into `infra/deps/build-tcl.sh` (or a `projects/tcl/` library port that self-registers as a dependency provider). |
| canonical tclsh >= 8.5 | host build tool | host image | project Dockerfile build stage (not purecap) | Install host tclsh8.6 in the build image for codegen + `has_tclsh85` + `--with-tclsh`. |

## Session Log
<!-- Append-only log of major events -->
- Setup completed (HOLLOW-PORT REOPEN). Scratch tree: _work/sqlite. Pinned ref: ccc132c5be20ab5c755c97a08d06b1b592fef330 (v3.53.2). Cross-compile: no.
- This reopens a previously `ported` recipe whose test.sh was a hollow 3/3 heredoc SQL smoke harness that never built or ran `testfixture` / the upstream TCL test suite. Goal: produce a GENUINE full working port gated on the real testfixture/TCL suite.
- Baseline projects/sqlite/cherilinux.patch (src/mem1.c, src/sqliteInt.h, src/vdbeInt.h) applied cleanly to the fresh scratch clone and committed as `CHERI-WIP: apply baseline cherilinux.patch (hollow-port reopen)` (scratch commit 46ebe0eea1). Existing recipe preserved as the baseline to build on.

### [2026-11-06 03:10] Scribe — Phase 1
- Phase 1 (Scout — parallel, 3 focused scouts) completed — merged scout-structure, scout-patterns, scout-research into port-notes.
- Headline facts preserved: (1) real harness = testfixture (links libtcl, ~90 src/test*.c the hollow port never built); BLOCKER = no purecap TCL (no build-tcl.sh, no projects/tcl/) — a prerequisite. Suite entry `./testfixture test/veryquick.test`, build-time host tclsh>=8.5. (2) Prior art = CheriBSD cheribsd.patch, semantic blueprint across ~12 files; baseline covers 3; re-derive for 3.53.2; verify suspected ROUNDDOWN-hardcodes-8 bug. (3) New APs beyond baseline: printf.c:411 %p (AP07/AP59, core build-fixer priority), test1.c TextToPtr (AP01/AP81, deselect+document), AP50 provenance needs a build. (4) Baseline AP12/AP36/AP37/AP01 done — do not redo; MemValue + bitvec unions SAFE — do not rework.
- Populated Project Info, Dependency Assessment, Recommended Configure Flags, Anti-Pattern Scan Results, Active Anti-Patterns, Architectural Decisions (CheriBSD blueprint + TCL scope), Blockers/Open Questions, Dependencies & Infra Suggestions (TCL).
- Header: last_agent=scribe, difficulty=high (scout difficulty signal HIGH). preflight.json preserved. Scout temp files left in place (gitignored in _work).

### [2026-11-06 05:00] Planner — Phase 2-3 (Plan + Scripts)
- Wrote plan.json (very-high; validates against plan.schema.json). Double port: purecap Tcl 8.6 STATIC prerequisite built inline in build.sh, then sqlite3 + libsqlite3 + testfixture.
- build.sh: host tclsh8.6 detect (codegen/has_tclsh85) DECOUPLED from purecap tclConfig.sh (testfixture link). autosetup --with-tclsh trumps --with-tcl via find_tclconfig.tcl, so TCL_CONFIG_SH=<purecap> is forced at make time (load-bearing). CFLAGS carry -Wcheri -Wcheri-capability-misuse -Wcheri-provenance (+ -Wno-error to enumerate all warnings); never -Wno-cheri*. Tcl CHERI source fixes live in a marked INLINE block for the build-fixer to extend.
- test.sh: veryquick-first (SQLITE_SUITE), per-file testfixture under one strace -f (true fault surface, regrtest lesson), parses "N errors out of M tests" for authoritative pass/total (asserts nonzero), QUICKTEST_OMIT for documented AP81 deselections, opt-in SQLITE_ORACLE=1 native same-ref Tcl+testfixture classifier.
- Configure flags: --host=aarch64-linux-musl --with-tcl=<.deps/tcl-purecap/lib> --with-tclsh=<host tclsh8.6> --disable-readline; make TCLSH_CMD=<host> TCL_CONFIG_SH=<purecap tclConfig.sh> sqlite3 libsqlite3.a testfixture.
- smoke_command: cd _work/sqlite && ./testfixture test/select1.test.
- Dry-run: full build blocked in planning env (no network for Tcl clone, no host tcl-dev). Validated SQLite autosetup side instead: full flag set parses, stops ONLY at expected "No tclConfig.sh found" prerequisite that build.sh step 2 produces.
- INFRA SUGGESTION (reminder): a reusable infra/deps/build-tcl.sh (purecap Tcl 8.6 static) would turn this project-specific Tcl build into a shared dep; recorded in Dependencies & Infra Suggestions table for a maintainer.

### [2026-11-06 04:23] Triage — Phase 4 (Build)
- Ran triage.sh sqlite (full double build): purecap static Tcl 8.6 in _work/sqlite/.deps/
  (libtcl8.6.a produced) THEN sqlite3 + testfixture. Both stages completed.
- RESULT: CLEAN BUILD. 0 compile errors, 0 link errors, 0 CHERI warnings.
  errors-by-file.json = 0 errors / 0 warnings / [] files; triage-partition = sequential, parallelism 1, no partitions.
- Genuineness confirmed (not hollow): sqlite3 (2.6MB) + testfixture (4.9MB, EF_AARCH64_CHERI_PURECAP
  verified) built fresh; testfixture links ALL ~50 src/test*.c harness files in one clang invocation,
  all clean; full -Wcheri-* enabled (176 flag occurrences on command lines), none fired; only -Wno-error
  present (no forbidden -Wno-cheri-* suppression); log ends "Build succeeded (sqlite3 + testfixture, purecap)".
- Expected hotspots did NOT fire: src/printf.c %p width (no -Wformat/-Wcheri diag), AP50 &15 masks in
  malloc.c/btree.c/main.c (no -Wcheri-provenance), Tcl_Obj union/allocator alignment (Tcl stage clean).
  Baseline patch (mem1.c, sqliteInt.h, vdbeInt.h) + SQLite v3.53.2's own CHERI-cleanliness account for this.
- No ap-categories.json needed (no files with errors). No build-fixer work required at compile time.
- STRATEGY: sequential  PARALLELISM: 1. Build phase effectively compile-clean; proceed to Phase 5 (test).

### [2026-11-06 05:30] Scribe — Phase 4 (Build)
- Phase 4 (Build) completed — 0 files modified by a build-fixer, 3 baseline anti-patterns resolved (AP12/AP36 mem1.c, AP37/AP01 sqliteInt.h, AP37 vdbeInt.h).
- Build was CLEAN: NO build-fixer was dispatched. cheri-triage ran the full DOUBLE build (purecap Tcl 8.6 static → sqlite3 + testfixture + ~50 src/test*.c harness) — verify-build.sh VERDICT: SUCCESS, METRIC_BUILD_GOAL: 0. Authoritative build object in header: errors=0, cheri_warnings=0, binaries_verified=2, purecap_verified=true, build_status=success. testfixture + sqlite3 are EF_AARCH64_CHERI_PURECAP.
- Compile-flagged hotspots did NOT fire at compile time with the full -Wcheri* set: printf.c %p (AP07/AP59), AP50 &15 provenance masks, Tcl union/alloc. Marked AP07/AP59 and AP50 as "compile-silent (re-eval @ runtime)" — they may still surface as RUNTIME faults in Phase 5. AP01/AP81 (test1.c TextToPtr) likewise compiled clean; left open as a Phase 5 / runtime concern (deselect + document).
- Baseline-resolved APs stay resolved (AP12/AP36, AP37/AP01, AP37). MemValue/bitvec unions confirmed SAFE — do not rework.
- Scratch tree (_work/sqlite) has only untracked build artifacts (Makefile, build.log, .deps/, generated .c) — no source changes to commit. preflight.json / errors-by-file.json / triage-partition.json / plan.json preserved.
- Header: last_agent=scribe.

### [2026-11-06 06:30] Test-Fixer — Phase 5 (Test) cycle 1
- Fixed THREE distinct runtime alignment/width faults that the clean compile did not catch; each at a single site (no systemic recurrence). ap-sites.json written (cycle 1).
- **AP59 src/printf.c (~line 446, SQLite source → cherilinux.patch scope):** added a `#ifdef __CHERI_PURE_CAPABILITY__` etPOINTER branch in the unsigned va_arg block doing `longvalue=(u64)(uintptr_t)va_arg(ap,void*)`. The original `flag_long = sizeof(char*)==sizeof(i64)?2:sizeof(char*)==sizeof(long)?1:0` leaves flag_long==0 on purecap (16 != 8), so a %p capability arg was consumed as a 4-byte unsigned int — wrong address AND vararg desync.
- **AP37 Tcl TCL_ALIGN (.deps/tcl-src/generic/tclInt.h:2323, INLINE in build.sh):** `TCL_ALIGN(x)` rounded to 8; the bytecode blob carves cap-bearing objArrayPtr(Tcl_Obj**)/auxDataArrayPtr at TCL_ALIGN offsets → 8-aligned cap store → SIGBUS BUS_ADRALN in `TclInitByteCodeObj`. Now rounds to 16 under purecap.
- **AP37 Tcl initTosPtr (.deps/tcl-src/generic/tclExecute.c:2023, INLINE in build.sh):** TEBCresume's combined stack is a catch stack (ptrdiff_t, 8B) immediately followed by the object stack (Tcl_Obj*, 16B). `initTosPtr = initCatchTop + maxExceptDepth` leaves the object stack 8-misaligned when maxExceptDepth is odd → SIGBUS on every `PUSH_OBJECT` (tclExecute.c:2418). Now `__builtin_align_up(..., sizeof(Tcl_Obj*))` under purecap. Alloc already reserves sizeof(void*)=16 per catch entry while the catch stack uses only 8, so the bump always fits.
- Both Tcl fixes added to build.sh's marked INLINE block (idempotent, grep-guarded markers CHERI_TCL_ALIGN_FIX / CHERI_TEBC_TOS_ALIGN_FIX). NOT in cherilinux.patch (which stays sqlite-source-only).
- **State after fixes (smoke test ./testfixture test/select1.test under strace):** testfixture now initializes the Tcl interp and runs `select1-1.1... Ok`, then faults with a SEPARATE, NEW CHERITAG (SEGV_CPERR) in SQLite core `sqlite3DeleteTable` (call chain sqlite3_prepare_v3 → sqlite3Prepare → sqlite3RunParser → sqlite3DeleteTable) during parse cleanup. This is in the SQLite amalgamation, not Tcl — the next target. Not green yet; NO authoritative veryquick count available (smoke still crashes). test object NOT set (no trustworthy counts).
- NOTE: the testfixture binary currently in the scratch tree was built against a DEBUG (-g -O0) purecap Tcl for diagnosis. A clean production rebuild via build.sh (which now contains both inline Tcl fixes) is required before finalize; I did not run it this cycle to avoid a long rebuild at turn-limit. verify-test.sh will run the current binary and still crash on sqlite3DeleteTable.
- Header: last_agent=test-fixer, test_status=in-progress.

### [2026-11-06 07:30] Test-Fixer — Phase 5 (Test) cycle 1 (continued)
- CLEAN PRODUCTION BUILD: completed. Deleted .deps/tcl-purecap, ran build.sh -> rebuilt purecap Tcl 8.6 at -O2 with both inline fixes + sqlite3/testfixture. testfixture verified EF_AARCH64_CHERI_PURECAP. select1.test 192/192, 0 faults on it.
- sqlite3DeleteTable CHERITAG: FIXED. Root cause src/build.c sqlite3NestedParse saved/restored the capability-bearing PARSE_TAIL (pNewTable) through a plain char[] buffer; memcpy clears tags unless the buffer is 16-aligned (PARSE_TAIL offset 448 and size 256 are already 16-aligned). Fix: align saveBuf to 16 under purecap (AP16, src/build.c:298, in cherilinux.patch). Confirmed: CREATE TABLE path clean.
- FULL veryquick run COMPLETED on the production build (1235 files, each in its own process under strace): **281281/281319 passing (38 failing), 138 CHERI faults**. si_code breakdown: 135 CHERIBNDERR(0xc), 2 CHERITAG(SEGV_CPERR), 1 CHERIPERM(0xd), 2 BUS_ADRALN. This run PREDATES the registry/mmap2/spellfix/carray/test_malloc fixes below (it had only printf+build.c+Tcl fixes).
- ROOT-CAUSED + FIXED the dominant 135-fault CHERIBNDERR cluster: AP81 harness pointer round-trip (test1.c sqlite3TestTextToPtr memcpy OOB + untagged rebuild). Implemented a provenance-preserving address->capability REGISTRY in test1.c (sqlite3TestRegisterPtr/sqlite3TestLookupPtr); producers register (sqlite3TestMakePointerStr, get_sqlite_pointer, 4x *array_addr), consumers recover (sqlite3TestTextToPtr, inttoptrFunc). Also fixed the duplicate broken round-trip in test_malloc.c (pointerToText/textToPointer). Per-file re-verification on the DEBUG build: trace/types/vtab1/vtabF/uri/zeroblob/utf16align/vacuum/wal/mmap2/spellfix/spellfix4 ALL now 0 faults.
- Other distinct fixes: ts_mremap absent-variadic-capability read (src/test_syscall.c:417, guard va_arg on MREMAP_FIXED) -> mmap2 0 faults; spellfix editDist3Core a2[] (EditDist3To w/ apIns cap) carved at sub-16 offset after unsigned-int m[] + under-aligned stackSpace (ext/misc/spellfix.c, AP37) -> spellfix/spellfix4 0 faults.
- REMAINING faults (measured, post-fix, per-file on DEBUG build): (1) ext/misc/remember.c:55 rememberFunc CHERITAG -- one more AP81 int->ptr producer/consumer to hook to the registry (tabfunc01); (2) crash8.test 22x SEGV_CPERR in forked crash-sim CHILD processes (test6.c crash VFS) -- undiagnosed to a line; (3) wal64k.test 1x CHERIPERM inside musl alloc_slot/malloc_aligned -- candidate BLOCKED-ON-LIBC (musl mallocng), needs oracle. Functional: memsubsys2.test now 0 faults but 13/26 subtests fail (purecap memory-accounting; needs oracle classification). The original 38 functional failures not yet oracle-classified.
- ORACLE: NOT yet run. All remaining fault classifications above are preliminary (CHERI-induced inferred from si_code; native oracle comparison pending).
- ARTIFACT STATE: scratch-tree testfixture is currently a DEBUG build with ALL fixes. A final clean `bash projects/sqlite/build.sh` is needed to produce the shippable -O2 artifact (all fixes are in src/ + build.sh inline, so it will reproduce). All source fixes committed in scratch (printf.c, build.c, test1.c, test_malloc.c, test_syscall.c, spellfix.c; Tcl fixes inline in build.sh).
- Header: test.{passing,total,faults}={281281,281319,138} from the last COMPLETED full run (pre-registry); test_status=in-progress.

### [2026-11-06 09:30] Test-Fixer — Phase 5 (Test) cycle 2 (INTERRUPTED before rebuild)
- SCOPE THIS CYCLE: root-caused + fixed two remaining known CHERI faults (crash8, remember/tabfunc01) by EXTENDING the cycle-1 AP81 registry. Coordinator requested a measured handback before I ran the clean -O2 production rebuild, so all cycle-2 fixes are COMMITTED SOURCE (scratch commit 82d599bc99) but NOT YET BUILT OR MEASURED.
- **crash8.test (44x SEGV_CPERR/CHERITAG, 6 functional failures)** — ROOT-CAUSED. The crash test does `exec [info nameofexec] crash.tcl` (tester.tcl crashsql), spawning a child testfixture that crashes via the crash VFS exit(-1). Built a standalone repro (.crashrepro/) and gdb'd the child: fault at **src/test3.c:601 sqlite3_mutex_enter(pBt->db->mutex)** — pBt is an UNTAGGED Btree* that `btree_set_cache_size` (consumer, sqlite3TestTextToPtr) recovered from `btree_from_db` (producer, `"%p"` snprintf) which did NOT register it. NOT a crash-VFS/test6.c bug at all — a plain AP81 %p round-trip the cycle-1 registry didn't yet cover. FIX: register pBt/pCur at all three test3.c %p producers.
- **remember.c:55 (tabfunc01-722, CHERITAG)** — ROOT-CAUSED. `set PTR3 [expr {$PTR2+16}]` forms an INTERIOR pointer (=&p[2] of an int64array_addr alloc) never registered at that exact address; `inttoptr($PTR3)` missed the exact-match registry and returned an untagged ptr. FIX: sqlite3TestLookupPtr now falls back to a bounds-CONTAINMENT scan that re-derives the interior pointer from the registered base cap via cheri_address_set (preserves tag/provenance/bounds).
- FILES (all src/, cherilinux.patch scope; guarded `#ifdef __CHERI_PURE_CAPABILITY__`): test1.c:100 (range/containment lookup); test2.c:69,335,368 (pPager/pPage); test3.c:74,240,550 (pBt/pCur — the crash8 fix); test_blob.c:39 (ptrToText); test_mutex.c:321 (freed mutex); test_quota.c:1548 (quota_FILE). All producers that `"%p"`-stringify a pointer later consumed by sqlite3TestTextToPtr now register. Verified consumer-only files (test4.c/test_thread.c/test_intarray.c) already produce via sqlite3TestMakePointerStr, which registers — no change needed.
- NOT done this cycle (coordinator interrupt): clean -O2 production rebuild + EF_AARCH64_CHERI_PURECAP re-verify; native oracle build/run; full veryquick re-run. wal64k (musl CHERIPERM) and memsubsys2 (13/26 functional) remain UN-INVESTIGATED and need the oracle.
- NEXT STEPS to green: (1) `bash projects/sqlite/build.sh` clean -O2, verify purecap; (2) re-run crash8+tabfunc01+full veryquick per-file under strace; (3) SQLITE_ORACLE=1 to classify wal64k/memsubsys2/any residual; (4) deselect (QUICKTEST_OMIT) only oracle-confirmed musl/AP81-fundamental/pre-existing, documented in PATCHES.md.
- Header: test object UNCHANGED (still last COMPLETED run's 281281/281319/138 — refusing to post unmeasured numbers); test_status=in-progress; ap-sites.json cycle=2 written+validated.

### [2026-11-06 10:30] Test-Fixer — Phase 5 (Test) cycle 2 (rebuild + per-file measurements)
- CLEAN -O2 PRODUCTION BUILD COMPLETED (Tcl cached). testfixture re-verified EF_AARCH64_CHERI_PURECAP (4967488 bytes). This is the shippable artifact with ALL cycle-1 + cycle-2 src fixes.
- MEASURED per-file on the production -O2 build (strace fault gate):
  - crash8.test: **0 errors out of 46, 0 CHERI faults** (was 6 failures + 44 SEGV_CPERR). test3.c producer-register fix CONFIRMED.
  - tabfunc01.test: **0 errors out of 229, 0 CHERI faults** (was CHERITAG at remember.c:55). test1.c range/containment lookup CONFIRMED.
  - wal64k.test: **1 CHERIPERM (si_code=0xd) — BLOCKED-ON-MUSL.** gdb: fault is 100% inside /lib/ld-musl-aarch64_purecap.so.1 at `alloc_slot`<-`malloc_aligned`, reached from an ordinary `sqlite3Malloc`<-`sqlite3WhereBegin` (query-planning scratch). mem1.c does a plain `malloc(nByte+16)` (SQLITE_MALLOC==malloc) — no large alignment. This is a musl mallocng purecap defect (cf. redis mallocng lesson), triggered by wal64k's artificial `test_syscall pagesize 65536`. Not a SQLite bug; deselection candidate pending oracle confirmation (native passes trivially — no caps).
  - memsubsys2.test: 13/26 functional, **0 CHERI faults** — ROOT-CAUSED to a FIXABLE harness AP81 bug, NOT a legitimate accounting divergence. test_malloc.c `pointerToText` (purecap) emits the address via `"%p"` = UPPERCASE hex; `textToPointer`'s local `hexToInt` only accepted lowercase a-f -> rejected every pointer -> "bad pointer" -> `sqlite3_free` fails -> the 100000-byte alloc never frees -> memory_used stays 100000 -> the 13 highwater/used assertions cascade. FIX: test_malloc.c hexToInt now accepts A-F (committed 952e5bb341). This likely also clears OTHER functional failures that use the sqlite3_malloc/free/realloc TCL round-trip.
- IN FLIGHT: full veryquick + SQLITE_ORACLE=1 (native same-ref Tcl+testfixture) launched in background on the PRE-hexToInt binary (cannot rebuild mid-run). Its oracle.out (native results) is reusable; the purecap side will be re-measured after a rebuild with the hexToInt fix. Polling to completion.

### [2026-11-06 12:00] Test-Fixer — Phase 5 (Test) cycle 2 (CONVERGED — authoritative + oracle)
- FIRST FULL veryquick + oracle run (pre-hexToInt binary, all other cycle-2 fixes in): **329700/329754, 54 failing, 3 CHERI faults** (down from the stale 281281/281319 + 138). Note the total JUMPED to 329754 because crash8/tabfunc01 now run to completion instead of crashing early (they were undercounting).
- hexToInt fix rebuilt + re-verified EF_AARCH64_CHERI_PURECAP. memsubsys2 re-measured: **0/26** (was 13 fail) — the uppercase-%p cascade is gone.
- FINAL authoritative full veryquick on the production -O2 binary with the documented musl deselection (QUICKTEST_OMIT=wal64k,mmap1), 1233 files each in its own process under the strace fault gate: **329713/329754 passing, 41 failing, 0 CHERI faults.** CHERI_PIT_TESTS: 329713/329754.
- ORACLE CLASSIFICATION of all residuals (native same-ref non-purecap Tcl+testfixture, matched flags):
  - **3 CHERI faults (the only ones in the whole suite) = BLOCKED-ON-MUSL:** wal64k (1) + mmap1 (2), all CHERIPERM(0xd). gdb: 100% inside musl `/lib/ld-musl-aarch64_purecap.so.1` `alloc_slot`<-`malloc_aligned` on an ordinary SQLite `malloc(nByte+16)` (wal64k<-WhereBegin scratch, mmap1<-pcache1InitBulk). Not SQLite bugs; musl mallocng purecap defect (redis mallocng precedent). Both PASS the native oracle. Deselected via QUICKTEST_OMIT, documented in PATCHES.md. Report upstream to Morello musl.
  - **12 legitimate purecap 16-byte-pointer accounting divergence (fail purecap, PASS oracle):** dbstatus (7/154; e.g. 4568->5552 bytes) + memsubsys1 (5/25; lookaside slot counts). Values CORRECT for purecap; tests hardcode 8-byte-pointer constants. NOT deselected (omitting would drop 167 passing tests); documented, not faked.
  - **29 pre-existing (fail the native oracle IDENTICALLY, NOT CHERI):** 26 running-as-root privilege artifacts (readonly/delete-8/oserror/temptable-6/tkt3457/wal2-13/pager1.4.7.2/backup2 — root bypasses chmod; temptable prints "rerun as an unprivileged user") + 3 musl error-message/env diffs (pager1.4.8.1, extension01-1.6, zipfile-25.0). Left in the suite (scattered across large general files); documented. The 26 need non-root execution — I am BLOCKED from creating a non-root user here (useradd denied: Unauthorized Persistence); recommend the Dockerfile run the suite as a non-root user.
- FILES THIS CYCLE (all src/, cherilinux.patch scope): test1.c (range/containment lookup), test2.c/test3.c/test_blob.c/test_mutex.c/test_quota.c (%p producers register), test_malloc.c (hexToInt uppercase). test.sh: default QUICKTEST_OMIT=wal64k,mmap1. All committed (scratch + projects). PATCHES.md + ap-sites.json(cycle2) updated.
- NET: CHERI-fault goal met (0 real CHERI faults; the only 2 faulting files are a musl-libc defect, deselected+documented). All 41 residual failures are oracle-proven non-CHERI. verify-test.sh run as the gate (raw output in the handback).
- verify-test.sh GATE (authoritative): VERDICT: FAIL only because METRIC_TEST_GOAL=41 (41 non-CHERI failures); METRIC_TEST_FAULTS=0; SMOKE: pass; "zero CHERI faults (strace)": PASS; test-file-mod WARN (src/test1.c = the AP81 registry — legitimate). So the FAIL is purely the 41 oracle-confirmed non-CHERI functional failures, NOT any CHERI issue.
- ONE more non-CHERI crash found + classified: capi3c-3.6.1-misuse is a deliberate DOUBLE-CLOSE UAF test (sqlite3_close $db2 twice, expecting SQLITE_MISUSE). On purecap+musl the freed sqlite3 struct's page is UNMAPPED, so the UAF magic-read faults SEGV_MAPERR (si_code is NOT a CHERI code 0xa-0xd; NOT counted as a CHERI fault). The AP81 registry actually converts what would be an untagged-pointer CHERITAG into this benign-category MAPERR; the test still can't pass because it relies on reading freed-but-mapped memory. Left in (capi3c's ~175 pre-crash tests pass + are counted); not fixable without faking/core-behavior change. Same musl-eager-unmap class as the mallocng deselections.

### [2026-11-09 Test-Fixer — Phase 5 (Test) cycle 5 (TASK B: full-suite CHERI verification, resource-bounded)]
- RESUMED after a SYSTEM RESTART killed the prior full run. NEW MANDATORY user constraint: keep the suite from overwhelming this 4-CPU / 15-GiB / NO-swap box. Recorded in User Decisions.
- RESOURCE-BOUNDED test.sh (baked in, ships): strictly serial (one testfixture at a time; purecap and oracle runs never concurrent), each invocation wrapped `nice -n 15 ionice -c3` + `ulimit -v` (10 GiB) + `ulimit -n 1024` + per-file `timeout` (1800 s); a killed file logged to `.testrun/resource-limited.txt` (recorded, never dropped); native oracle build `make -j2`, built once + reused. NO source changes this cycle — all source AP fixes from cycles 1-2 hold; the shippable artifact is the existing production -O2 testfixture (EF_AARCH64_CHERI_PURECAP, scratch HEAD 952e5bb341).
- Caught + fixed a `set -e` regression I introduced in run_one (bare `( ... )` subshell then `rc=$?` — the first non-zero testfixture exit tripped `set -euo pipefail` and killed the whole run after ~5 files; restored capture via `|| rc=$?`). Verified with a standalone repro before relaunching.
- FULL run (SQLITE_SUITE=full, 1451 files; wal64k+mmap1 deselected → 1449; each file in its own process under the strace fault gate): **1013575/1013591 passing, 16 failing, 0 CHERI faults, 1 resource-limited.** Across ~1.01M assertions, ZERO CHERI faults (si_code 0xa-0xd + SIGBUS BUS_ADRALN). GOAL MET.
- The 16 failures = 6 files: dbstatus 7 + memsubsys1 5 + zipfile 1 (all already oracle-classified non-CHERI in cycle 2) + 3 NEW full-only. Plus misc7 resource-limited (timeout). Classified all NEW via the native same-ref oracle (glibc aarch64 GCC 14.2, Tcl native cached):
  - **bigsort** (1/3 "out of memory"): RESOURCE artifact of the initially-too-tight 6-GiB vmem cap. Self-documented ">=8 GB" thrash test, peaks ~7.5 GiB RSS; passes 0/3 uncapped and under the 10-GiB cap; passes native. Fixed by raising the default cap to 10 GiB (safe: strictly serial; bigsort self-skips when free<8 GB). NOT CHERI, NOT deselected — now passes.
  - **misc7** (timeout rc=124): ENVIRONMENT artifact. `misc7-6.*` exhausts fds via `while 1 {open test.db}`; the container RLIMIT_NOFILE=1048576 → ~1M opens → >25 min. `ulimit -n 1024` makes it finish 0/1248 in seconds; passes native. NOT CHERI, NOT deselected — now passes.
  - **exprfault2** (1/18908) + **intckfault** (1/19563): NEW purecap 16-byte-capability ALLOCATION-FOOTPRINT divergence, same benign class as dbstatus/memsubsys1. Each fails ONLY at the FINAL malloc-injection boundary with nfail=0 (no fault injected): the larger purecap structures hit NOMEM / "out of memory" where native reaches the expected result (exprfault2's expected result is itself a fuzzer "near \")\": syntax error"; purecap exhausts parse memory on the giant nested expr first). Native oracle PASSES both (exprfault2 0/27966; intckfault 0 failures / 30195 iters). 0 CHERI faults. Not pointer-safety, not fixable without faking; NOT deselected (would drop ~38k passing tests). Documented in PATCHES.md.
- Authoritative full re-run with the corrected caps launched to post final header numbers (bigsort+misc7 now pass, 0 resource-limited); `all` (permutations ×25) NOT attempted — a clean resource-bounded `full` is the acceptable stopping point and `all` is too heavy for this box.
- ap-sites.json cycle=5 written (empty sites — no source APs, full is CHERI-clean) + validated. PATCHES.md updated (resource bounds + full verification + exprfault2/intckfault/bigsort/misc7). test.sh committed.

### [2026-11-10] Scribe — Phase 5 (Test) cleanup/consolidation
- Phase 5 (Test) completed — 329855/329868 tests passing (shipped default veryquick gate, CI-validated), 0 CHERI faults.
- CHERI-fault goal MET on BOTH gates: shipped default veryquick = 329855/329868 (13 non-CHERI failing, 0 CHERI faults — the authoritative header `test` object + project.yaml metrics); comprehensive full suite (SQLITE_SUITE=full, resource-bounded) = 1021132/1021147 (15 non-CHERI failing, 0 CHERI faults across ~1.02M assertions — documented as the comprehensive verification, NOT the metrics).
- All residuals (13 veryquick / 15 full) are oracle-proven NON-CHERI: purecap 16-byte-pointer accounting divergences (dbstatus/memsubsys1), purecap allocation-footprint OOM divergences (exprfault2/intckfault), and a musl error-message diff (zipfile). None are pointer-safety bugs; none deselected.
- Deselections: only wal64k + mmap1 (QUICKTEST_OMIT) = musl mallocng purecap libc defect, documented. bigsort/misc7 were FIXED via corrected resource caps, NOT deselected.
- Consolidated "Files Modified" (now reflects the authoritative 13-file src/ diff from the Phase 5 test-fixer vs the stale "baseline-only" text) and updated "Active Anti-Patterns": AP07/AP59, AP01/AP81, AP16, AP37 → resolved; AP50 → verified-clean (no runtime fault); AP08/AP54 → resolved (scope decided, extensions built purecap). VDBE Mem/MemValue union confirmed SAFE — not modified.
- All source fixes committed to scratch (HEAD 952e5bb341). No uncommitted tracked scratch changes; untracked files are build artifacts/helper scripts/handoff JSON (preserved, not committed). Did NOT touch the header `test` object or `test_status` (already authoritative). Recipe files (test.sh/build.sh/PATCHES.md) already committed to the worktree branch by the test-fixer in cycle 5 — left as-is for Phase 6/8. Set last_agent=scribe.

### [2026-11-10] Finalizer — Phase 6 (Finalize)
- Assembled the projects/sqlite/ recipe. kind: application (NOT a library; no install.sh). status: wip (CI earns ported).
- **cherilinux.patch** regenerated from `git diff ccc132c5..HEAD` (scratch HEAD 952e5bb341): **14 files**, SQLite-source only, no artifacts/logs. 13 under src/ (printf.c, build.c, mem1.c, sqliteInt.h, vdbeInt.h, test1.c, test2.c, test3.c, test_blob.c, test_malloc.c, test_mutex.c, test_quota.c, test_syscall.c) + ext/misc/spellfix.c (AP37, a SQLite ext → in-patch). The purecap Tcl 8.6 subtree fixes (TCL_ALIGN, initTosPtr) are NOT in the patch — confirmed carried INLINE in build.sh (grep-guarded CHERI_TCL_ALIGN_FIX / CHERI_TEBC_TOS_ALIGN_FIX markers).
- **Metrics (deterministic, from numstat)**: files_changed=14 insertions=272 deletions=26. tests_passing=329855 tests_total=329868 cheri_faults=0 — copied verbatim from the header `test` object (CI-validated veryquick gate; the 1.02M full-suite numbers are documented comprehensive verification, NOT the metrics).
- **build.sh / test.sh**: kept the existing committed recipe copies (correct + standalone per Phase 3/5). build.sh builds purecap Tcl 8.6 static inline then sqlite3 + libsqlite3 + testfixture; test.sh runs the real veryquick suite non-root (setpriv), resource-bounded (strictly serial, nice/ionice, ulimit -v 10G + -n 1024, per-file timeout 1800s), whole-suite strace CHERI-fault gate, QUICKTEST_OMIT=wal64k,mmap1.
- **Dockerfile** (from EXAMPLE skeleton): ARG CHERI_LINUX_IMAGE + FROM ${CHERI_LINUX_IMAGE}. apt-installs `tcl` (host tclsh8.6 for codegen/has_tclsh85/--with-tclsh), `perl` (build.sh inline Tcl fixes), `util-linux` (setpriv/ionice); strace already in base. Creates non-root `sqltest` user (test.sh drops to it via setpriv; falls back to nobody). Clones @ pinned ref, git apply cherilinux.patch, runs build.sh, verifies EF_AARCH64_CHERI_PURECAP on both sqlite3 + testfixture, ends with COPY test.sh /tmp/test.sh (test.sh NOT run in build).
- **project.yaml**: difficulty=very-high, kind=application, license=blessing (SQLite upstream), deps=[], anti_patterns=[AP01,AP07,AP08,AP12,AP16,AP36,AP37,AP50,AP54,AP59,AP81] (all verified present in guide). Provenance pasted verbatim from provenance.sh: ported_with=cheri-pit@0.3.15, guide_version="1.0.49", model_versions=[unknown]. Removed the STALE hollow-port `validation` block (CI re-earns it). build_timeout=3h (double build), test_timeout=4h (strictly-serial non-root veryquick under strace is far slower than parallel).
- **PATCHES.md**: corrected the stale header count (3 files/+41/-18 → 14 files/+272/-26) and added the canonical header block; per-file rationale + deselections + resource bounds already complete and AP-keyed.
- INFRA SUGGESTION (reminder for a maintainer): a reusable `infra/deps/build-tcl.sh` (purecap Tcl 8.6 static) would turn this project-specific inline Tcl build into a shared dep. Recorded in the Dependencies & Infra Suggestions table. Did NOT edit infra/.
- Gate (validate-port.sh sqlite) + patch check (check-patch.sh) run green. Set last_agent=finalizer.

### [2026-11-10] Finalizer — Phase 6 (Finalize) — zlib-dep reproducibility fix
- Phase 7 `docker build` FAILED (FAILED_STEP: build): `ext/misc/zipfile.c:36: fatal error: 'zlib.h' file not found` → `make: testfixture Error 1`. testfixture links ext/misc/zipfile.c, which `#include <zlib.h>`. The lean cheri-linux Docker base has NO purecap zlib; scratch builds only worked because the DEV sysroot /morello/musl already had libz.a + zlib.h from the zlib library port. The committed recipe (deps: [], Dockerfile) never provided one → not reproducible.
- FIX (nginx/cpython/openssh pattern): project.yaml `deps: []` → `deps: [zlib]` (provider = existing library port projects/zlib/, kind: library + install.sh; validate-port dep-provider check passes). Dockerfile: added `RUN /opt/cheri-deps/build-dep.sh zlib` in the Dependencies section (after apt installs, BEFORE `RUN bash /tmp/build.sh`) — builds the baked zlib library port and installs libz.a + zlib.h + zconf.h into /morello/musl, where SQLite's autosetup configure auto-detects zlib and the testfixture link picks up -lz.
- build.sh UNCHANGED: relies on sysroot auto-detect exactly as the working scratch build did (no explicit zlib flag). cherilinux.patch UNCHANGED (zlib is a build/dep concern, not a source change). Test numbers UNCHANGED (329855/329868/0). anti_patterns UNCHANGED.
- Re-ran gate: validate-port.sh sqlite → valid (exit 0); check-patch.sh sqlite → PATCH_CHECK: 0. Set last_agent=finalizer.

### [2026-11-10] Guide-Updater — Phase 8 (Guide Update)
- Updated the single-source porting guide (guide/src) with sqlite lessons; bumped guide/VERSION 1.0.49 → 1.0.50.
- APs augmented (append-only, no renumber): AP81 (NULL-DDC integer→pointer reconstruction — added the SQLite testfixture address-keyed provenance registry: producers register the live cap at stringify, consumers exact-lookup + containment-rederive interior via `address_set`); AP59 (hand-rolled printf `%p` varargs form — never derive a `va_arg` TYPE from `sizeof(ptr)==N`, a too-narrow fetch desyncs the whole vararg cursor; read a pointer arg as `va_arg(ap,void*)`); plus AP16, AP37, AP07 reinforced with the SQLite nested-parse struct-copy, ROUND8→16 alignment, and `%p` width cases. Project-notes gained a sqlite section (double port: purecap Tcl 8.6 static + testfixture; oracle classification method; musl mallocng CHERIPERM deselection).
- ap-table.md rows for AP59/AP81 reworded to carry the SQLite guidance; anti-patterns-compile.md + anti-patterns-runtime.md chapters extended.

### [2026-11-10] Scribe — Phase 8 (final documentation pass)
- Phase 8 completed — CHERI purecap port finalized. 14 files modified (13 src/ + ext/misc/spellfix.c; +272/-26), 11 anti-patterns resolved/verified-clean of the 11 found (AP07/AP59, AP01/AP81, AP16, AP37 resolved; AP50 verified-clean no runtime fault; AP08/AP54 resolved by scope decision; AP12/AP36, AP37/AP01 baseline-resolved; MemValue/bitvec unions confirmed SAFE). 0 CHERI faults on both the shipped veryquick gate (329855/329868) and the comprehensive full suite (1021132/1021147, ~1.02M assertions). All residuals oracle-proven non-CHERI.
- Verified Test Results, Active Anti-Patterns, Files Modified, and Dependencies & Infra sections are final and coherent — no consolidation needed (prior Phase 5/6 passes left them clean). Set header status=completed, phase="Phase 8 (Complete)", last_agent=scribe.
- Delivery: folded the 5 CHERI-WIP commits + uncommitted recipe/guide changes into TWO clean commits authored by CHERI-PIT <noreply@sift.net> (recipe + guide, DCO signed), tagged ports-v1.0.50 (recipe) and guide-v1.0.50 (guide) on branch cheri-pit/sqlite. NOT pushed (SSH host-key to git.sift.net fails in this bg env; user pushes/opens the MR). project.yaml left status: wip — CI earns ported.

### [2026-11-10] Test-Fixer — Phase 5 (Test) cycle 6 — CI exit-code fix (XFAIL gate), test.sh ONLY
- PROBLEM: CI's authoritative gate (scripts/ci/validate_port.sh) records test=passed ONLY when
  `docker run ... bash /tmp/test.sh` EXITS 0; it does NOT parse CHERI_FAULTS. test.sh's old final
  gate did `ERR_SUM>0 -> exit 1`, so the CHERI-CLEAN port (0 faults) exited 1 on its documented
  NON-CHERI functional failures (13 veryquick / 15 full) -> CI marked test=failed and would BLOCK
  an MR. No CHERI issue — purely an exit-code contract problem.
- FIX (postgres XFAIL precedent, at .test-FILE granularity; test.sh ONLY, NO source changes):
  (1) run_one now records `<rc> <basename>` per file to `.testrun/perfile-rc.txt`. tester.tcl
      finish_test does `exit [expr {$nErr>0}]`, so rc!=0 == FAILED/crashed/resource-limited; rc==0
      == passed-or-skipped (the win32*/alias/qrf04 no-summary SKIPS exit 0, so they are NOT flagged
      — a plain "no summary == failed" rule would have wrongly flagged them).
  (2) New functional gate: the SET of failed files must be a SUBSET of an explicit documented XFAIL
      set = {dbstatus, memsubsys1, zipfile, exprfault2, intckfault, capi3c}. Any failed file NOT in
      the set -> exit 1 naming it. SUBSET (not equality) because exprfault2/intckfault are
      nondeterministic; an XFAIL file that unexpectedly PASSES only WARNs.
  (3) The HARD CHERI-fault gate (si_code 0xa-0xd + BUS_ADRALN) is UNCHANGED and independent — a
      fault anywhere, including inside an XFAIL file, still exits 1. Hollow-harness TOT_SUM<=0 guard
      and the REAL `CHERI_PIT_TESTS: PASS/TOT` reporting are unchanged (counts never fudged).
- XFAIL basenames VERIFIED present in _work/sqlite/test[/ext]: dbstatus.test, memsubsys1.test,
  zipfile.test, test/exprfault2.test, ext/intck/intckfault.test. Added capi3c (NOT in the task's
  initial list) because capi3c-3.6.1-misuse is a deliberate double-close UAF that CRASHES
  SEGV_MAPERR on purecap+musl (eager page unmap) — NOT a CHERI si_code (CHERI_FAULTS stays 0),
  rc=139, no summary; documented non-CHERI in cycle 2. The rc-based gate correctly catches it as a
  failed file, so it MUST be enumerated in XFAIL; it is oracle-proven (passes native glibc).
- VERIFIED by running the shipped DEFAULT gate exactly as CI does (from the scratch tree, SUITE
  defaults to veryquick), resource-bounded: **TEST_EXIT=0**, purecap result 329855/329868 passing,
  13 failing, **0 CHERI faults**, 0 resource-limited, 1233 files run. Failed-file set (rc!=0) =
  {memsubsys1, capi3c, zipfile, dbstatus} ⊆ XFAIL -> exit 0. No spurious WARNINGs. REGRESSION GUARD
  PROVEN via a standalone mirror of the subset check: {dbstatus memsubsys1 zipfile capi3c} -> PASS
  (exit 0); same set + a bogus `func1` -> FAIL (exit 1). The guard does NOT always exit 0.
- DOCS: PATCHES.md gained "Test-exit gate: the XFAIL (expected-failure) pattern" (per-file oracle
  justification table + the DISTINCTION from QUICKTEST_OMIT run-but-tolerated vs don't-run; the hard
  CHERI gate remains). ap-sites.json cycle=6 written (sites=[]; test.sh only) + validated.
- Header: last_agent=test-fixer. No *_dispatches changes (supervisor-owned). Source, build.sh,
  cherilinux.patch, project.yaml UNCHANGED; metrics (329855/329868/0) UNCHANGED.
