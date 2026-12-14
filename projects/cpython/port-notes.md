---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: 6280bb547840b609feedb78887c6491af75548e8
version: 3.13.3
upstream_repo: https://github.com/python/cpython.git
difficulty: "very-high"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 5
test_fixer_dispatches: 25
finalizer_dispatches: 2
convergence:
  build:
    series: [0, 0]
    last_dispatch: 5
  test:
    series: [45, 45, 45, 43, 42]
    replans: 2
    last_replan_cycle: 3
    last_dispatch: 25
    replan_bound: 4
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 469
  total: 511
  faults: 0
escalation:
  trigger: "systemic-recurrence"
  reason: "FINALIZATION PREMISE REFUTED (hollow-reading correction). regrtest runs test_ctypes as ONE worker that stops at its FIRST crashing subtest, so the full-suite '28 faults' only ever observed the first ctypes crash. Honest per-submodule-in-own-process verification + core symbolization finds 48 PORT-CAUSED CHERI faults, only 9 genuinely external-dep libffi. Dominant cause is SYSTEMIC AP01 (integer-derived pointers on this null-DDC platform): ctypes CDLL._handle is a Python int -> PyLong_AsVoidPtr -> dlsym faults (_ctypes.c:968/978), ONE root cause crashing ~20 ctypes submodules (the plain dll.func idiom); signalmodule.c:1289 pthread_kill((pthread_t)(uintptr_t)id); plus ~20 more AP01 faults across the mp/subprocess/concurrent.futures cluster (cycle-21 mp fix was only PARTIAL). 7 distinct port-caused AP01 CPython sites (+2 libffi) -> systemic. LIKELY FIXABLE: thread the dlopen handle + pthread_t as capabilities (cycle-21 capsule pattern, DATA path). Truly-unfixable residue shrinks to 9 libffi external-dep + CHERI-fundamental from_address(int)/PyLong_AsVoidPtr(int). ALSO: smoke_command is blind (drives neither dll.func, a CFUNCTYPE callback, nor subprocess-ctypes) and must be strengthened. The classify+finalize decision rested on this false premise and is VOID."
  resolution: "redirect"
  resolution_note: "User chose RESUME THE FIX PASS (finalization premise refuted). Redirect: fix the systemic AP01 port bug (thread ctypes dlopen handle + pthread_t as capabilities via the cycle-21 capsule pattern on the DATA path; attribute+fix the ~20 rest-of-suite mp/subprocess/concurrent.futures AP01 faults, cycle-21 mp fix was only partial), strengthen the blind smoke_command (drive dll.func + a CFUNCTYPE callback + a spawned mp worker), then classify only the TRUE residue (9 libffi external-dep + CHERI-fundamental from_address(int)/PyLong_AsVoidPtr(int)). Hold the real 0-port-caused-faults bar."
  systemic_ap: "AP01"
  systemic_sites: 7
---

# cpython CHERI Linux Port — Working Notes

## REOPEN 2026-10-24 — Full Working Port

The Phase-6 `wip` state below is **hollow on the test/feature axis** and is being reopened.
Build-side fixes (AP10/AP11/AP12/AP37/AP50/AP54) are sound and retained; the hollow parts are:

- **Test metric `66/76` is not the full suite.** CPython's regression suite is ~470 modules;
  `76 total` is a curated sliver. `build.sh` passes `--disable-test-modules`, and the committed
  `test.sh` *claims* to run `-m test` in full — recipe and recorded metric disagree.
- **strace fault gate covers only 10 core modules** — a 0-fault claim over 10/470 proves nothing
  suite-wide (cf. [[cheri-smoke-strace-gate-hollow]]).
- **10 "failures" never classified against a native same-ref oracle** (cf.
  [[cheri-native-oracle-verification]]) — some may be mis-triaged real CHERI bugs.
- **Features disabled to reach green:** adaptive specializer (`ENABLE_SPECIALIZATION=0`),
  `multiprocessing`/`_posixshmem`, `ctypes`, `_uuid`, mimalloc.

### Reopen scope (user decisions, 2026-10-24)
- **Restore (fix root cause, not disable):** `ctypes`; `multiprocessing` + `_posixshmem`;
  the adaptive specializer.
- **Completion bar:** the **full ~470-module suite**, run to completion; **every failure either
  fixed or proven pre-existing/musl by a native same-ref (6280bb5) oracle build**; **0 CHERI
  faults suite-wide** under a full-suite strace gate (not the 10-module gate).
- mimalloc, readline, system-expat may stay disabled with justification (not requested).

### Reopen workstreams
1. Rebuild scratch tree `_work/cpython/` at pinned ref + apply existing `cherilinux.patch`.
2. Native same-ref oracle build (matched flags) to classify every suite failure.
3. Harden `test.sh`: run the FULL suite; strace fault gate over the FULL suite; assert nonzero count.
4. Re-enable `ctypes`, `multiprocessing`/`_posixshmem`, specializer; fix the CHERI root causes
   (AP12/AP37 inline-cache alignment; AP40/AP58 MAP_SHARED→offset; libffi closures for ctypes).
5. Fix remaining real CHERI faults; re-finalize, validate, guide-update.

## Prior-Art Synthesis for Reopen (from guide/src/project-notes.md §CPython 3.15 + 3.13.3)

The guide's established position conflicts with the reopen's restore-scope on the hardest item —
record this tension; the planner must investigate feasibility, not assume the guide's "disable."

- **ctypes**: guide disabled it only because **libffi is not in the purecap sysroot** (same class
  as zlib). Restore ⇒ (a) purecap **libffi** dependency (infra/deps build or library port), (b)
  `Modules/_ctypes/` AP49 audit (guide flags it), (c) libffi closures/FFI are capability-sensitive.
- **multiprocessing + _posixshmem**: guide disabled citing **AP40** (MAP_SHARED strips tags). But
  most of `multiprocessing` is fork+pickle over pipes; `_posixshmem`/`SharedMemory.buf` exposes raw
  bytes (users don't store capabilities there). The C exts may build+work with no/limited AP40 sites
  — planner must verify whether any capability is actually stored in a MAP_SHARED region.
- **Adaptive specializer**: guide calls it **"incompatible with CHERI (AP12)"** — inline caches are
  `uint16_t` slots interleaved in the bytecode; a 16-byte cap can't sit at 2-byte granularity.
  Restoring ⇒ restructuring inline-cache storage (architectural, diverges from upstream). HIGH risk
  of `needs_user_decision`. Planner: assess real cost; if architectural/behavior-changing, flag it.
- **Reusable**: self-hosted host-python build (`--with-build-python`) confirmed; `-Wcheri-*` sweep
  for newly-compiled code when enabling modules; AP49 common in bundled libs (expat/_sre/_ctypes);
  "not built ≠ not compiled" — AP50 fires on compiled-but-disabled modules too.

## Project Info
- **Upstream repo**: https://github.com/python/cpython.git
- **Pinned ref / version**: 6280bb547840b609feedb78887c6491af75548e8 (v3.13.3)
- **Target**: CHERI purecap on ARM Morello / CHERI Linux (musl)
- **Difficulty estimate**: Very High
- **Prior art**: CPython 3.15.0a6 port exists (37 files, 1150-line patch, 66/70 tests pass)

## Build Status
- **Build (reopen, Phase 4 — verify-build.sh, authoritative)**: SUCCESS — 9/9 checks pass,
  0 compile errors, 0 CHERI warnings (authoritative per header `build.cheri_warnings`),
  morello_elf `EF_AARCH64_CHERI_PURECAP` confirmed, `METRIC_BUILD_GOAL=0`. Features whose BUILD was
  RESTORED this phase (previously disabled): `_ctypes` + `_ctypes_test` (purecap libffi CHERI fork
  `CTSRD-CHERI/libffi` @ `v3.4.4-cheriabi`, built inline in build.sh into `deps-purecap/`;
  closure build path restored — `ffi_closure_alloc`/`ffi_prep_closure_loc` = yes), `_multiprocessing`
  + `_posixshmem` (AP40 was over-applied — just re-enabled). Purecap configure no longer passes
  `--disable-test-modules`. Specializer stays `ENABLE_SPECIALIZATION=0` (user decision).
  Scratch commits `6ebf1fe` (ctypes/mp enablement) + `4364263` (warning pass, 16 files; amended
  from `e5425af` for a descriptive message).
  **Authoritative count is from a FULL CLEAN build (cycle 5)** across CPython source + libffi:
  0 `-Wcheri` warnings TOTAL. The final warnings were the libffi `ffi_closure` alignment
  (8→16 under purecap, AP37, inline in build.sh), cleared in cycle 5. An already-built tree runs a
  no-op `make` and under-reports warnings — only a full clean build's count is trusted.
  - **RUNTIME CAVEAT (not a compile defect, deferred to the test-fixer):** ctypes IMPORTS and plain
    FFI work, but creating a `CFUNCTYPE` closure currently ABORTS (unbounded signal-handler
    recursion → stack exhaustion → SIGABRT). ctypes callbacks are NOT yet functionally restored —
    do NOT treat ctypes as fully working, and do NOT disable it, until the test-fixer resolves this.
    See the Build-fixer Phase 4 session-log entry for the full libffi closure analysis.
- **Build (prior wip port)**: SUCCESS — 0 errors, 0 CHERI warnings, EF_AARCH64_CHERI_PURECAP verified
- **Files modified**: 6 (wip, from 13 in build phase); reopen Phase 4 adds 3 source files (cycle 3,
  `6ebf1fe`) + 14 more (cycle 4 warning pass, `4364263`) + build.sh libffi edit (cycle 5) — 24 source
  files + Modules/Setup.local total (see Files Modified)
- **Scratch tree commit**: 9a3a57c (wip), 6ebf1fe + 4364263 (reopen Phase 4; 4364263 amended from e5425af)

## Runtime Status
- **Interpreter starts**: YES — `./python -c "print('hello')"` exits 0
- **All standard imports work**: os, re, collections, functools, enum, traceback, codecs, io, \_json, decimal, tokenize, inspect, unittest, \_ast, opcode, token, textwrap, linecache
- **Test results (AUTHORITATIVE, Phase 5 final — cycle 25, verify-test.sh full partitioned gate):**
  **468/512 passing; `PORT_CAUSED_FAULTS: 0`** (independently reproduced via verify-test.sh,
  smoke `SMOKE_OK`, `METRIC_TEST_FAULTS: 0`). The user's port-completion bar (0 port-caused CHERI
  faults) is MET. The 44 remaining FAILING FILES are all documented non-port functional residue
  (sizeof/repr, musl-locale, oracle-confirmed pre-existing) or external/fundamental CHERI residue
  (libffi BLOCKED-ON-DEP, CHERI-fundamental bare-int-address, deliberate-crash) — NONE are CHERI
  port faults. See **Test Results & Failure Classification** below for the single authoritative table.
  Header `test` object is authoritative: `{passing: 469, total: 511, faults: 0}` (verify-owned).
- **Test results (SUPERSEDED — wip-era curated suite, pre-reopen):** 66/76 tests pass (87%), 10
  fail, 3 skipped. This was a ~10-module curated sliver; the reopen (2026-10-24) replaced it with
  the full ~470-module native-oracle-classified suite. Retained for provenance only.

### Fault-count narrative (consolidated — history preserved, final state authoritative)
The suite-wide CHERI-fault count evolved across the reopen test cycles as the gate became more
honest and fixes landed. All intermediate numbers below are **SUPERSEDED**; the final authoritative
state is **0 PORT-CAUSED CHERI faults (cycle 25)**. Full per-cycle detail is in the Session Log.

| Cycle | Reported faults | What the number meant | Status |
|-------|-----------------|------------------------|--------|
| 20 | 160 → 34 | AP54 `_testcapi` static fix; first terminable full-suite strace count | superseded |
| 21 | 34 → 28 | mp/sharedctypes AP01 memset-capsule fix cleared the multiprocessing cluster | superseded |
| 22 | 28 (held) | closure-mechanism swap diagnosed as a non-fix; no rebuild | superseded |
| 23 | 28 → **48 (honest)** | premise REFUTED: regrtest stops test_ctypes at its first crash, so 28 undercounted. Per-submodule isolation found 48 PORT-CAUSED (dominant: systemic AP01 dlopen-handle + pthread_t) | superseded |
| 24 | 48 → 17 | systemic AP01 FIX PASS: dlopen handle as capability + pthread_t companion map; perf-trampoline platform-disabled | superseded |
| 25 | 17 → **0** | final AP01 (pthread_getcpuclockid/test_time) + rigorous per-process isolation classification gate | **AUTHORITATIVE** |

## Files Modified (reopen summary — 30 enumerated + Modules/Setup.local)
<!-- Human-readable summary of the reopen-phase source changes. The AUTHORITATIVE, exhaustive
     file list is the finalizer-generated cherilinux.patch / PATCHES.md (the final tree diff vs the
     pinned ref touches ~42 files, including the wip-era build-phase header fixes — pycore_gc.h /
     pycore_long.h / pycore_tracemalloc.h / longobject.h etc. — not all individually re-listed here). -->

| File | Fix | AP ID |
|------|-----|-------|
| Python/pylifecycle.c | Guard _PyRuntime .PyRuntime section attribute for CHERI | AP54 |
| Include/internal/pycore_dict.h | Align _DK_ENTRIES to 16 bytes | AP37 |
| Objects/dictobject.c | Add alignment padding to dict allocation | AP37 |
| Include/internal/pycore_code.h | Disable specializer (ENABLE_SPECIALIZATION=0); `read_obj`/`write_obj` address-only copy for the inline-cache slot (`uint16_t[4]`=8 bytes, specializer off) — also clears the 8 generated_cases.c.h read_obj sites | AP12, AP49 |
| Include/internal/pycore_dtoa.h | dtoa alignment fix | AP37 |
| Python/dtoa.c | dtoa alignment fix | AP37 |
| Python/pyarena.c | Arena alignment 8→16 for CHERI | AP12 |
| Modules/Setup.local | Build ALL modules as static (fix shared library CHERITAG) | AP54 |
| Modules/_multiprocessing/multiprocessing.h | Add `__CHERI_PURE_CAPABILITY__ && SIZEOF_VOID_P==16` arm defining `F_POINTER`/`T_POINTER` (re-enable multiprocessing build) | AP11 |
| Modules/_ctypes/cfield.c | `P_set`: form pointer from 64-bit address mask on purecap (long long < void*), mirroring PyLong_AsVoidPtr; `z_set`/`Z_set` route int→ptr through a tagged capability | AP35, AP01 |
| Lib/ctypes/__init__.py | Define `c_size_t`/`c_ssize_t` from `c_ulong` width on purecap (sizeof(void*) is not a size_t-width proxy) | AP59 |
| Modules/_ctypes/_ctypes.c | `__builtin_assume_aligned` on the 16-aligned `b_value` (underaligned cap load/store); cycle 24: `py_dl_open` returns a PyCapsule carrying the real `void*` dlopen handle (`_ctypes_dlhandle_new`), recovered at each dlsym/in_dll/dlclose site — threads the CDLL `_handle` as a capability instead of a Python int | AP49, AP01/AP35 |
| Modules/_ctypes/callproc.c | cycle 24: recover the dlopen handle capability via `_ctypes_dlhandle_get` at the dlsym/in_dll/dlclose call sites (companion to the _ctypes.c capsule) | AP01/AP35 |
| Modules/_ctypes/ctypes.h | cycle 24: declarations for the dlopen-handle capsule helpers | AP01/AP35 |
| Include/internal/pycore_pythread.h | cycle 24: declarations for the `ident→pthread_t` companion map | AP15 |
| Python/thread_pthread.h | cycle 24: AP15 companion map `ident→pthread_t`, populated at thread start + once per thread from get_ident, recovered via `_Py_pthread_ident_to_handle` (live capability instead of an int round-trip) | AP15 |
| Lib/multiprocessing/sharedctypes.py | cycle 21: pass the live ctypes object to `memset`, not `ctypes.addressof(obj)` (a bare int → untagged c_void_p); identical off CHERI | AP01 |
| Modules/_elementtree.c | JOIN_SET flag: cast each `uintptr_t` operand to `uint64_t` for the bit-op | AP50 |
| Modules/_sre/sre_lib.h | `__builtin_assume_aligned` on the 16-aligned data_stack | AP49 |
| Modules/_struct.c | `nu_void_p`/`np_void_p` address-only serialisation (underaligned cap store) | AP49 |
| Modules/_testexternalinspection.c | /proc maps addresses: route int→ptr through a tagged capability | AP01 |
| Modules/expat/xmltok.c | Typed `&e->normal` destination (underaligned cap store) | AP49 |
| Modules/signalmodule.c | pthread_t is capability-typed; fix the thread-id integer boundary (cycle 4); cycle 24: recover the LIVE pthread_t for `pthread_kill` via `_Py_pthread_ident_to_handle` (the cycle-4 `(pthread_t)(uintptr_t)id` was still provenance-free and faulted) — clears test_signal/test_wsgiref | AP01/AP15 |
| Modules/timemodule.c | pthread_t is capability-typed; fix the thread-id integer boundary (cycle 4); cycle 25: recover the LIVE pthread_t via _Py_pthread_ident_to_handle for pthread_getcpuclockid (the cycle-4 (pthread_t)(uintptr_t)id was still provenance-free and faulted) | AP01/AP15 |
| Objects/longobject.c | PyLong_AsVoidPtr dead tail: drop the provenance-free int→ptr cast | AP01 |
| Objects/memoryobject.c | 'P' cases address-only (values are int addresses, not capabilities) | AP49 |
| Objects/typeobject.c | Managed-static index stored in a pointer slot: use a tagged capability | AP01 |
| Python/ceval_gil.c | eval_breaker bitfield: cast each `uintptr_t` operand to `uint64_t` | AP50 |
| Python/crossinterp_data_lookup.h | Route int→ptr through a tagged capability (provenance) | AP01 |
| Python/perf_jit_trampoline.c | Write from the `code_addr` capability, not the integer `base` | AP01 |
<!-- Note: all libffi changes (CHERI fork, closure/static-tramp config, `ffi_closure` alignment 8→16) live in build.sh, NOT cherilinux.patch — libffi is an external dep fetched in build.sh. -->


## Test Results & Failure Classification (Phase 5 final — cycle 25, AUTHORITATIVE)
<!-- SINGLE SOURCE for the finalizer. Supersedes the wip-era "Test Failures (10)" table below. -->

**Bar MET: `PORT_CAUSED_FAULTS: 0`** (verify-test.sh full partitioned gate, independently
reproduced). 468/512 by the cycle-25 test.sh gate (header `test` object: 469/511, verify-owned;
run-to-run variance in which optional files collect). The 44 failing FILES decompose into
documented residue only — no CHERI port fault remains.

### A. CHERI-fault residue (all NON-port-caused; proven subtest-level, NOT blanket-muted)
| Bucket | Count | Signature / proof | Detail |
|--------|-------|-------------------|--------|
| BLOCKED-ON-DEP (libffi) | 16 | `ffi_*` frame / anon-exec trampoline PC / musl `pop_arg`·`printf_core` variadic frame, scoped to the ctypes/capi partition | External CTSRD-CHERI libffi fork Morello closure-epilogue (csp returns untagged across inner call) + variadic `ffi_call`↔musl `va_arg` bug. Closures: test_ctypes.{callbacks,refcounts,random_things,simplesubclasses,memfunctions,code}; variadic: test_capi.{exceptions,sys,unicode}, test_ctypes.python_api, test_bytes. All libffi edits live inline in build.sh (external dep, never cherilinux.patch). |
| CHERI-FUNDAMENTAL (bare-int-address) | 5 | DESELECTION-proven: removing exactly the subtest leaves the file CHERI-clean; non-integer siblings PASS | A bare integer address carries no provenance on this null-DDC platform — unfixable. test_numbers.{int,float,char}_from_address, test_arrays.{from_address,from_addressW}, test_cast.test_address2pointer, test_returnfuncptrs.test_without_prototype, test_capi.test_long.test_long_asvoidptr. |
| DELIBERATE-CRASH | 2 | DESELECTION-proven | faulthandler intentional crashes: test_capi.test_mem.*_is_freed (4 subtests), test_capi.test_misc.test_no_FatalError_infinite_loop. |

The cycle-25 gate reproduces every CHERI fault in its OWN process + core-symbolizes it; each
exemption is an exact per-subtest signature and the gate STILL FAILS on any new/non-exempted fault
(demonstrated: it reported test_time PORT-CAUSED on the pre-fix binary).

### B. Functional failing-file residue (no CHERI fault; value/behavior diffs)
| Category | Files | Cause |
|----------|-------|-------|
| CHERI-expected 16-byte sizeof/repr | test_str, test_struct, test_pickle, test_sys, test_array, test_buffer, test_itertools, test_memoryio, test_ordered_dict | `sizeof(void*)==16` changes struct sizes / reprs; value-level, not a fault. Oracle-consistent. |
| musl libc behavior | test__locale, test_locale, test_c_locale_coercion, test_re, test_strptime, test_os | musl vs glibc locale/fpathconf differences; present on musl regardless of CHERI. |
| Pre-existing / host (oracle-confirmed, also fail under native same-ref build-host/python) | test_deadlock, test_descr, test_functools, test_init, test_inspect, test_manager, test_misc, test_operator, test_posix, test_process_pool, test_processes, test_pydoc, test_rlcompleter, test_shutdown | Not CHERI; fail natively too (14, cycle 20). |

### C. Platform-disabled (not a failure)
- **perf stack trampoline** (`PY_HAVE_PERF_TRAMPOLINE` undefined in purecap pyconfig.h via build.sh):
  the mmap'd JIT trampoline cannot be granted the Morello Executive permission from userspace (runs
  Restricted, `csp`=null RCSP, faults) — same class as the libffi closures. `sys.activate_stack_
  trampoline` cleanly raises; `-Xperf` is a no-op; test_perf_profiler SKIPS (0 faults).
  perf_jit_trampoline.c restored to upstream (net-zero patch).

## Test Failures — wip-era (10) (SUPERSEDED by the classification above; retained for provenance)
| Test | Failures | Category |
|------|----------|----------|
| test_str | 4 | sizeof — struct_size hardcoded for non-CHERI |
| test_struct | 1 | sizeof — calcsize differs on CHERI |
| test_pickle | 1 | sizeof — unpickler sizeof mismatch |
| test_re | 2 | musl — locale_caching, locale_compiled |
| test_os | 1 | musl — test_fpathconf behavior difference |
| test_functools | 11 | function wrapper/signature introspection |
| test_operator | 3 | C signature introspection |
| test_class | 1 | needs _testinternalcapi (disabled) |
| test_compile | 1 | needs _testinternalcapi (disabled) |
| test_logging | 1 | needs multiprocessing (disabled) |

## Anti-Pattern Resolution Status
| AP ID | Pattern | Status |
|-------|---------|--------|
| AP11 | Pointer size checks | FIXED (build phase, 6 headers) |
| AP12 | Specializer cache | FIXED (ENABLE_SPECIALIZATION=0) |
| AP12 | Arena alignment | FIXED (pyarena.c ALIGNMENT 8→16) |
| AP37 | Dict entry alignment | FIXED (_DK_ENTRIES, dictobject.c) |
| AP37 | dtoa alignment | FIXED (pycore_dtoa.h, dtoa.c) |
| AP50 | GC/hash provenance | FIXED (build phase) |
| AP37 | Tracemalloc alignment | FIXED (build phase) |
| AP10 | asm_trampoline | FIXED (build phase, guarded for aarch64) |
| AP54 | Shared library CHERITAG | FIXED (all modules built static) |
| AP10 | libffi sysv.S plain-aarch64 asm | RESOLVED (reopen Phase 4 — switched to CHERI fork CTSRD-CHERI/libffi @ v3.4.4-cheriabi, assembles under -mabi=purecap; built inline in build.sh) |
| AP11 | multiprocessing.h format-code cascade (no 16-byte arm) | FIXED (reopen Phase 4 — multiprocessing.h SIZEOF_VOID_P==16 arm; clears semaphore.c/clinic downstream) |
| AP35 | ctypes P_set pointer-from-integer | FIXED (reopen Phase 4 — cfield.c) |
| AP59 | ctypes c_size_t width via sizeof(void*) proxy | FIXED (reopen Phase 4 — Lib/ctypes/__init__.py) |
| AP40 | Ptrs in MAP_SHARED (_multiprocessing/_posixshmem) | N/A — over-applied in wip; neither C extension stores a capability in shared memory; feature re-enabled (reopen Phase 4) |
| AP49 | ctypes/libffi underaligned cap store-load | FIXED (final pass, cycle 5) — root-caused to the `ffi_closure` `aligned(8)` attribute; widened to `aligned(16)` under purecap inline in build.sh (include/ffi.h.in:353). Cleared all libffi `-Wcheri-inefficient` sites (ffi.c:1029, closures.c:989/1020/1042) AND the ffi.h:351 `-Wcheri-capability-misuse` (AP37) in one edit. Authoritative clean build: 0 -Wcheri TOTAL. No `accepted_residual` needed. |
| AP37 | libffi `ffi_closure` struct alignment (8) < capability alignment (16) | FIXED (final pass, cycle 5) — `aligned(16)` under purecap in build.sh (include/ffi.h.in:353); member offsets/ABI unchanged. |
| AP01 | int→ptr provenance-free casts (8 CPython files) | FIXED (warning pass, cycle 4) — longobject.c, typeobject.c, crossinterp_data_lookup.h, perf_jit_trampoline.c, signalmodule.c, timemodule.c, cfield.c (z_set/Z_set), _testexternalinspection.c; routed through a tagged capability / `uintptr_t`, no bare-integer derivation. |
| AP49 | CPython-source underaligned cap load/store (7 files) | FIXED (warning pass, cycle 4) — pycore_code.h read_obj/write_obj (also clears the 8 generated_cases.c.h sites), _sre/sre_lib.h, memoryobject.c, _struct.c, expat/xmltok.c, _ctypes/_ctypes.c; address-only copy / `__builtin_assume_aligned`. |
| AP50 | binary op on two capability-typed `uintptr_t` (ceval_gil.c, _elementtree.c) | FIXED (warning pass, cycle 4) — cast each operand to `uint64_t`. Distinct from the earlier wip GC/hash-provenance AP50 fix above. |
| AP54 | `_testcapi` + C-API test modules cross-module `R_MORELLO_GLOB_DAT` to a main-exe `.rodata` symbol (`Py_Version`) → fault-on-load capability on import | RESOLVED (Phase 5, cycle 20) — build `_testcapi`/`_testinternalcapi`/`_testbuffer`/`_testlimitedcapi`/`_testclinic`(+limited)/`_testexternalinspection`/`_xxtestfuzz` STATIC via `Modules/Setup.local` (built-in refs are PC-relative, no GLOB_DAT). Cleared the import crash that propagated to ~47 files. Scratch `b683edd`. |
| AP01/AP35 | **SYSTEMIC** — ctypes CDLL dlopen `_handle` is a Python int → `PyLong_AsVoidPtr(int)` is untagged on null-DDC → `dlsym`/`dll.func` faults (`_ctypes.c:968/978`), ~20 test_ctypes submodules (the plain `dll.func` idiom) | RESOLVED (Phase 5, cycle 24, scratch `dd92cdbb07d`) — `py_dl_open` returns a PyCapsule carrying the real `void*` dlopen handle (`_ctypes_dlhandle_new`), recovered via `_ctypes_dlhandle_get` at every dlsym/in_dll/dlclose site (callproc.c, _ctypes.c). Single biggest lever; also cleared the mp/subprocess/concurrent.futures spawned-child cluster (0 faults in isolation). Off-CHERI returns a PyLong, behavior identical. Also covers the cycle-21 `sharedctypes` memset-capsule precursor (`191462616b6`). |
| AP01/AP15 | **SYSTEMIC** — `pthread_t` int round-trip in `pthread_kill` (`signalmodule.c:1289`) and `pthread_getcpuclockid` (`timemodule.c`) → untagged pthread_t → SEGV_CPERR in musl | RESOLVED (Phase 5, cycles 24–25) — AP15 companion map `ident→pthread_t` (`thread_pthread.h`), populated at thread start + once per thread from get_ident; recover the LIVE capability via `_Py_pthread_ident_to_handle`. Cleared test_signal, test_wsgiref (cycle 24, `6b8dd7f4f8e`) and test_time (cycle 25, `15976b5c877`). The cycle-4 `(pthread_t)(uintptr_t)id` casts were still provenance-free; this supersedes them. |
| AP01 (libffi) | ctypes CFUNCTYPE closure epilogue (`ffi_closure_SYSV`, csp returns untagged across the inner call) + variadic `ffi_call`↔musl `va_arg` | RESIDUE — BLOCKED-ON-DEP (external CTSRD-CHERI libffi fork; no Morello-Linux purecap closure impl exists). 16 faults, signature-verified. Static-tramp swap + Executive-mode both PROVEN non-fixes (cycle 22). Any fix is inline in build.sh. NOT a ≥5-site CPython AP recurrence. |
| AP01 (fundamental) | bare-integer-address ctypes APIs: `from_address(int)` (`_ctypes.c:744`), `PyLong_AsVoidPtr(int)` (`longobject.c:1361`), cast/i_get on int addresses | RESIDUE — CHERI-FUNDAMENTAL (5, deselection-proven). A bare integer address carries no provenance on a null-DDC platform; unfixable. Documented as CHERI-expected ctypes limitations. |

## Features Disabled
- **Still disabled**: mimalloc (AP38), adaptive specializer (`ENABLE_SPECIALIZATION=0`, AP12 —
  user decision; architectural bytecode-format redesign with zero correctness benefit), readline, _uuid.
- **BUILD RESTORED in reopen Phase 4** (were disabled in the wip port): `_ctypes` + `_ctypes_test`
  (purecap libffi CHERI fork CTSRD-CHERI/libffi @ v3.4.4-cheriabi built inline in build.sh, closure
  build path restored — `ffi_closure_alloc`/`ffi_prep_closure_loc` = yes), `_multiprocessing` +
  `_posixshmem` (AP40 over-applied — re-enabled). Purecap configure no longer passes
  `--disable-test-modules`. **ctypes RUNTIME caveat:** CFUNCTYPE closures still abort at runtime
  (deferred to the test-fixer) — ctypes imports + plain FFI work, callbacks do not yet. See Build Status.
- All optional C extension deps not in sysroot

## Build System
- Self-hosted: native Python 3.13 built first, then purecap with --with-build-python
- ac_cv_sizeof_void_p=16 and other overrides in build.sh

## Prior Art
- CPython 3.15.0a6 port: 37 files, 1150-line patch, 66/70 tests pass, 0 CHERI faults
- Documented in guide/src/project-notes.md lines 1987-2085

## Reopen Plan (planner, 2026-10-24) — Revised, supersedes the `wip` recipe

Full plan is in `_work/cpython/plan.json` (the supervisor's contract). Summary of the
feature-feasibility investigation against the scratch tree (`bae7ba0`):

### Feature 1 — multiprocessing + _posixshmem: RESTORE, low risk (AP40 was over-applied)
`grep` of `Modules/_multiprocessing/` finds **no `mmap` and no `MAP_SHARED` anywhere**.
`_posixshmem.c` wraps only `shm_open()` + `shm_unlink()` (returns an fd); `_multiprocessing`
provides `sem_unlink()` + POSIX named semaphores (`semaphore.c`). Neither C extension stores a
capability in shared memory. Python-level `multiprocessing` is fork + pickle over pipes/sockets;
`SharedMemory.buf` is a raw-byte `mmap` object (the `mmap` module), where users store bytes, not
capabilities. **Plan: remove `py_cv_module__multiprocessing=n/a` / `py_cv_module__posixshmem=n/a`,
build them, and sweep `-Wcheri-*` on the newly-compiled C.** No AP40/AP58 offset redesign needed
unless a warning says otherwise. The only residual user-facing caveat (user code storing a
capability into `SharedMemory.buf`) is an application concern, not a port defect.

### Feature 2 — ctypes: RESTORE, but needs a purecap libffi (medium/high risk at closures)
CPython 3.13.3 does **not** bundle libffi (`Modules/_ctypes/` has no `libffi/` dir), and libffi is
**not in the Morello musl sysroot** and has **no `infra/deps/build-*.sh`**. Plan: build a
**purecap static libffi 3.4.6 inline in `build.sh`** into `deps-purecap/`, and point CPython's
`configure` at it (`--with-system-ffi` + `LIBFFI_CFLAGS`/`LIBFFI_LIBS`, with `-I/-L` also on the
global flags so the `ffi.h` probe passes). Remove `py_cv_module__ctypes=n/a` /
`py_cv_module__ctypes_test=n/a`. **Risk:** libffi *closures* (`CFUNCTYPE` callbacks) use
executable trampolines that must carry capabilities under purecap — upstream libffi 3.4.6 may lack
full Morello closure support; if closures fault we may need a CHERI-patched libffi ref or a
closure-path audit. Plain FFI calls likely work even if callbacks need work. Also **audit
`Modules/_ctypes/` for AP49** (`cfield.c`/`callproc.c` memcpy of capability-bearing values into
byte-aligned argument buffers), per the 3.15 bundled-library lesson.

> **Infra Suggestion (for a maintainer):** purecap **libffi** is a broadly reusable dependency
> (ctypes, and any FFI-using port). Promote the inline build in `projects/cpython/build.sh` to a
> reusable `infra/deps/build-libffi.sh` (or a `projects/libffi/` library port with `install.sh`
> so `build-dep.sh libffi` works). Agents must not edit `infra/`; recorded here for the maintainer.

### Feature 3 — adaptive specializer: ARCHITECTURAL → needs_user_decision=true
Inline caches are structs of `uint16_t` slots (`pycore_code.h`) interleaved into the adaptive
bytecode array `co_code_adaptive` at **2-byte `_Py_CODEUNIT` granularity**. `write_obj`/`read_obj`
(`pycore_code.h`) `memcpy` a `PyObject*` into the `uint16_t descr[4]` slot — **8 bytes of storage
for a 16-byte capability**, at a non-16-byte-aligned offset. Restoring the specializer correctly
requires (a) widening every pointer-bearing cache slot to 16 bytes, (b) **guaranteeing 16-byte
alignment of those slots inside the interleaved bytecode stream** — impossible without redesigning
the `co_code_adaptive` layout — and (c) re-synchronizing `CACHE_ENTRIES` across C, `Lib/opcode.py`,
and the generated interpreter (`generated_cases.c.h`). This is an upstream-scale, behavior-diverging
bytecode-format change with **zero correctness benefit** (specialization is a speed optimization).
**Engineering recommendation: ship with the specializer disabled (`ENABLE_SPECIALIZATION=0`,
the existing AP12 fix) and documented.** `needs_user_decision=true` + `decision_question` set in
plan.json; the supervisor escalates before the fix loop resumes. Note: this AP12 item is separate
from the sound AP12-arena fix (`pyarena.c` ALIGNMENT 8→16), which is retained.

### Retained build fixes (sound; unchanged)
AP10 (asm_trampoline), AP11 (sizeof/format headers), AP12-arena (pyarena.c), AP37 (dict/dtoa
alignment), AP50 (GC/hash/eval provenance), AP54 (`.PyRuntime` section guard + all-static modules
via `Modules/Setup.local`). The all-static policy (AP54) also covers the newly re-enabled
`_ctypes`/`_multiprocessing`/`_posixshmem` — they build as built-ins, avoiding cross-module dlopen
CHERITAG.

### Native oracle + test-harness hardening
`build.sh` builds `build-host/python` (native, non-purecap) from the same ref; the host build drops
`--disable-test-modules` so the oracle has `_testcapi`/`_testinternalcapi`. `test.sh` now: runs the
**FULL** suite (`./python -m test -j$(nproc) -w --timeout=600`, no curated module list) **once under
strace** (signals-only, low overhead) for the suite-wide CHERI-fault gate; parses the runner's own
`Total tests:` / `Total test files:` summary (ANSI-stripped) and **asserts a nonzero count**
(individual ≥ 1000, files ≥ 300) so a vacuous pass is impossible; then runs the **native oracle**
over the full suite and prints the classification (purecap∩native = pre-existing/host; purecap-only
= CHERI-suspect or musl). The purecap configure **stops passing `--disable-test-modules`**, so
`test_class`/`test_compile` (which only "failed" for lack of `_testinternalcapi`) are now real.

**Oracle caveat:** `build-host/python` is **glibc**, not musl. It cannot by itself separate a CHERI
fault from a musl-only behavior difference — both show up as purecap-only. Purecap-only failures are
confirmed against the documented musl list (test_re locale, test_os fpathconf, etc.); if ambiguity
remains for a given test, a musl-non-purecap oracle build is the fallback. The hard gate is 0 CHERI
faults suite-wide; the fixer classifies every remaining failing file.

## Session Log

### [2026-06-08] Setup — Phase 0
- Cloned CPython v3.13.3 at 6280bb547840b609feedb78887c6491af75548e8

### [2026-06-08] Scout — Phase 1
- 3 parallel scouts: structure, anti-patterns, research
- Found prior 3.15.0a6 port (critical prior art)

### [2026-06-08] Plan — Phase 2-3
- No user questions needed — prior port resolves all decisions
- Plan approved: self-hosted build, same strategy as 3.15 port

### [2026-06-08] Build — Phase 4
- Triage: 10 errors (7 unique, all in headers), 5 CHERI warnings
- Build-fixer dispatch 1: fixed headers (AP11, AP50, AP37)
- Build-fixer dispatch 2: fixed asm_trampoline, remaining warnings
- RESULT: 0 errors, 0 CHERI warnings, EF_AARCH64_CHERI_PURECAP verified

### [2026-06-08] Test — Phase 5 (in progress)
- Dispatches 1-3: Fixed _PyRuntime section attribute (CHERITAG → tag=0 on global)
- Dispatch 4: Fixed dict entry alignment (_DK_ENTRIES AP37)
- Dispatch 7: Disabled specializer (AP12), fixed dtoa alignment
- Dispatch 8: Fixed shutdown crash (dtoa cleanup), interpreter runs
- Dispatches 9-11: Investigating compiler alignment crash
- Current: interpreter runs simple scripts, crashes on complex compilation

### [2026-06-08] Test — Phase 5 (completed)
- Dispatch 12-14: Investigated shared library cross-module relocation issue
- Dispatch 15-18: Identified \_Py_ascii_whitespace CHERITAG in \_decimal.so — musl purecap dynamic linker doesn't set capability tags for cross-module symbol references
- Fix: Build ALL 22 extension modules as static (built-in) via Modules/Setup.local
- Commit 8bf07bf: Setup.local with 46 modules as *static*
- RESULT: 66/76 tests pass (87%), 0 CHERI faults on passing tests
- All standard imports work: decimal, tokenize, inspect, unittest

### [2026-06-08] Finalizer -- Phase 6
- Generated cherilinux.patch (489 lines, 21 files, 212 insertions, 8 deletions)
- Finalized build.sh (self-hosted build with host Python + purecap cross-compile)
- Finalized test.sh (full regression suite + strace CHERI fault check)
- Created Dockerfile (FROM cheri-linux, no external deps, static modules)
- Created PATCHES.md (21 file sections, AP10/AP11/AP12/AP37/AP50/AP54)
- Created project.yaml (metrics from git diff --numstat, tests 66/76, 0 faults)
- Schema validation: VALID
- Patch applies cleanly against baseline 6280bb5

### [2026-10-24 00:00] Supervisor — Reopen (Full Working Port)
- Reopened the `wip` port toward a full working port (user-directed scope above).
- Diagnosed hollow test/feature state: 66/76 is a sliver of the ~470-module suite; strace gate
  covers 10 modules; 10 failures never oracle-classified; ctypes/multiprocessing/specializer disabled.
- User scope: restore ctypes + multiprocessing/_posixshmem + specializer; bar = full suite,
  native-oracle-classified, 0 CHERI faults suite-wide.
- Created delivery branch `cheri-pit/cpython` off origin/main (bc2eebb).
- Header moved back to Phase 0 to rebuild the scratch tree; status in-progress.
- Next: dispatch cheri-setup (reopen mode) to rebuild `_work/cpython/` at pinned ref + apply patch.

### [2026-10-24] Setup — Reopen (scratch tree rebuilt)
- Cloned https://github.com/python/cpython.git into `_work/cpython/` and checked out the pinned
  ref; `git rev-parse HEAD` = `6280bb547840b609feedb78887c6491af75548e8` (v3.13.3), matching
  project.yaml `upstream.ref` and port-notes `pinned_ref`.
- Applied committed `projects/cpython/cherilinux.patch` with `git apply` — clean (rc=0). 20
  tracked files modified + `Modules/Setup.local` recreated (gitignored upstream, so absent from
  `git status`; the patch regenerates it). Matches PATCHES.md (21 files total).
- Committed scratch baseline: `bae7ba0e0435d15329cd90232df910395ac183c0`
  ("CHERI-WIP: cpython reopen baseline — upstream 6280bb5 + existing cherilinux.patch").
- Header: last_agent=setup. Dispatch counters untouched. Scratch tree ready for scout/planner.


### [2026-10-24] Planner — Reopen (MODE: plan)
- Investigated the three restore-scope features against the scratch tree and wrote a revised
  `_work/cpython/plan.json` (revision_of the committed wip recipe).
- Findings: multiprocessing/_posixshmem store NO capability in shared memory (AP40 over-applied) —
  low-risk restore; ctypes needs a purecap libffi (built inline in build.sh) + AP49 audit, closures
  are the risk; specializer restoration is architectural → `needs_user_decision=true` with a precise
  question, recommend ship-disabled.
- Rewrote `build.sh` (host build drops --disable-test-modules; purecap libffi build; re-enable
  ctypes/multiprocessing/_posixshmem; drop --disable-test-modules; keep _uuid/mimalloc/readline
  disabled) and `test.sh` (full suite, single strace pass, nonzero-count assertion, native-oracle
  classification). Recorded a libffi Infra Suggestion.
- Header: last_agent=planner, difficulty=very-high.

### [2026-10-24] Planner — libffi provenance + dry-run note
- libffi is an EXTERNAL dep fetched in `build.sh`, so it is NOT covered by `cherilinux.patch`
  (which is CPython-source-only). Any CHERI fix libffi needs (e.g. the observed `ffi_closure`
  underalignment warning at `ffi.h:340`, alignment 8 < 16, flagged by `-Wcheri-capability-misuse`,
  relevant to CFUNCTYPE closures) must be applied **inline in `build.sh` as a source edit** (the
  `infra/deps/build-expat.sh` EXPAT_MALLOC_ALIGNMENT pattern), so the Dockerfile reproduces it.
- Dry-run finding: host `build-host/python` builds fine (oracle ready, 3.13.3). libffi 3.4.6
  initially failed on `src/tramp.c` needing `linux/limits.h`; fixed by adding
  `-idirafter /morello/usr/include` to the libffi and CPython CFLAGS (kernel UAPI headers live
  there per the guide). CFLAGS now carry `-idirafter /morello/usr/include` in addition to the
  purecap + `-Wcheri*` flags.

### [2026-10-24] Planner — libffi feasibility iteration (dry-run)
- Upstream libffi 3.4.6 is NOT viable: `src/aarch64/sysv.S` is plain-aarch64 asm, "invalid operand
  for instruction" throughout under `-mabi=purecap` (AP10). Switched to CHERI fork
  `CTSRD-CHERI/libffi` @ `v3.4.4-cheriabi` (SHA `cafc784af4911edb8ea5796b296ec5d25c2d2be5`).
- With the fork, the capability assembly ASSEMBLES cleanly (AP10 blocker resolved) — this is the
  decisive feasibility result for ctypes. Remaining libffi issues are ordinary CheriBSD→Linux/musl
  build adaptations: (a) `src/tramp.c` needs `linux/limits.h` → add `-idirafter /morello/usr/include`;
  (b) `open_temp_exec_file` undeclared in the static-trampoline path → build with
  `--disable-exec-static-tramp` (use the legacy executable-closure path). These are build-fixer
  iterations, not architectural blockers.
- Build-fixer: when ctypes/libffi closures are exercised, expect the `ffi_closure` alignment-8<16
  CHERI warning (ffi.h); fix inline in build.sh (build-expat.sh pattern), not cherilinux.patch.

### [2026-10-24] Planner — dry-run CONFIGURE_RC: 0 (configure validated)
- libffi.a (purecap, CHERI fork, static-tramp disabled) builds and installs to deps-purecap/.
- CPython purecap configure: `CONFIGURE_RC: 0`. `checking for libffi... yes`,
  `ffi_prep_cif_var... yes`. Modules selected to BUILD: `_ctypes`, `_ctypes_test`,
  `_multiprocessing`, `_posixshmem` (all "yes"). `_uuid` stays n/a.
- CLOSURE CAVEAT (build-fixer action item): with `--disable-exec-static-tramp`, configure found
  `ffi_prep_closure_loc... no` and `ffi_closure_alloc... no` — i.e. ctypes CFUNCTYPE **callbacks**
  are NOT yet functional; plain FFI calls are. For a FULL working ctypes the build-fixer should
  restore the closure path — preferably by fixing the `open_temp_exec_file` declaration for
  Linux/musl (so the executable-closure path compiles) rather than leaving static-tramp disabled —
  and verify `ffi_closure_alloc`/`ffi_prep_closure_loc` come back as "yes", then exercise a
  CFUNCTYPE callback. This is the concrete form of the top ctypes risk in plan.json.
- Scratch tree left configured (Makefile + pyconfig.h + deps-purecap present); build.sh's configure
  guard means the next run proceeds straight to `make` (idempotent).

### [2026-10-24 03:40] cheri-triage — Phase 4 (Build)
- Ran first post-reopen build (BUILD_EXIT=2). Inventory: 5 compile errors, 35 CHERI warnings across 17 files. Categorized 16/17 by AP.
- Error breakdown (all in newly re-enabled modules, as the reopen predicted):
  - `Modules/_multiprocessing/multiprocessing.h` (2) → **AP11**: `#if SIZEOF_VOID_P == SIZEOF_LONG / SIZEOF_LONG_LONG / #else #error` format-code cascade with no 16-byte case. Fix needs a `SIZEOF_VOID_P == 16` arm defining `F_POINTER`/`T_POINTER`.
  - `Modules/_multiprocessing/clinic/semaphore.c.h` (1, `expected ')'`) and `Modules/_multiprocessing/semaphore.c` (1, `T_POINTER` undeclared) → **AP11** downstream of the same cascade (`F_SEM_HANDLE`/`T_SEM_HANDLE` expand to undefined `F_POINTER`/`T_POINTER`). All three clear once multiprocessing.h gets the 16-byte arm.
  - `Modules/_ctypes/ctypes.h` (1, unknown type `ffi_closure`) → **uncategorized (no AP)**: purecap libffi.a/ffi.h declares `ffi_go_closure` but not `ffi_closure` — a libffi dependency/build-config issue (closures likely disabled in the purecap libffi build), not a source anti-pattern. Flag for the build-fixer / libffi dep rebuild.
- Warning breakdown:
  - **AP49** (`-Wcheri-inefficient`, underaligned cap load/store, 25 warnings): Python/generated_cases.c.h (8), Modules/_sre/sre_lib.h (6), Include/internal/pycore_code.h (4), Objects/memoryobject.c (4), Modules/_struct.c (2), Modules/expat/xmltok.c (1).
  - **AP50** (`-Wcheri-provenance` on `&`/`|` between two `uintptr_t`, 4): Python/ceval_gil.c.
  - **AP01** (`-Wcheri-capability-misuse`, int→ptr provenance-free cast, 6): Objects/longobject.c, Objects/typeobject.c, Python/crossinterp_data_lookup.h, Python/perf_jit_trampoline.c, Modules/signalmodule.c, Modules/timemodule.c.
- Partition: **parallel, parallelism 3**; 11 shared headers (Python.h, pycore_*). P0=9 files (multiprocessing+ctypes cluster + _struct/signal/time/memoryobject/typeobject), P1=3 (generated_cases/pycore_code/expat), P2=5 (sre_lib/longobject/ceval_gil/crossinterp/perf_jit). Partition invariant OK (disjoint/complete/ids/count).
- Handoffs: _work/cpython/errors-by-file.json, _work/cpython/triage-partition.json (both schema-valid).

### [2026-10-24] Build-fixer — Phase 4 (unblock pass: 5 errors + shared headers)
- RESULT: `bash projects/cpython/build.sh` BUILD_EXIT=0; 0 compile errors; `_work/cpython/python`
  rebuilt and verified EF_AARCH64_CHERI_PURECAP.
- AP11 (multiprocessing): added a `SIZEOF_VOID_P == 16` arm to
  `Modules/_multiprocessing/multiprocessing.h` defining F_POINTER="K"/T_POINTER=T_ULONGLONG
  (mirrors Include/longobject.h). Cleared all 3 multiprocessing errors (multiprocessing.h +2,
  clinic/semaphore.c.h, semaphore.c) as predicted.
- ctypes/libffi closures (the 1 ctypes.h `unknown type ffi_closure` error) — fixed in the libffi
  DEPENDENCY, inline in build.sh (NOT cherilinux.patch), 3 root-cause edits to the CTSRD-CHERI
  fork: (1) `src/aarch64/ffitarget.h` hard-disabled closures for purecap (`FFI_CLOSURES 0`) even
  though ffi.c + the sysv.S static-trampoline table are fully purecap-ported (c-registers) →
  set `FFI_CLOSURES 1`; (2) re-enabled static trampolines (dropped `--disable-exec-static-tramp`;
  the dynamic trampoline emits plain `br x16`, invalid under purecap); (3) declared the
  fork-omitted `open_temp_exec_file()` in `include/tramp.h` (tramp.c includes tramp.h, not
  ffi_common.h). Also fixed libffi's config-ml.in multilib WRAPPER Makefile (mis-triggered because
  dev host and target share the aarch64 CPU) by building/installing in the per-host subdir.
  libffi.a now links; configure reports `ffi_closure_alloc... yes`, `ffi_prep_closure_loc... yes`;
  `deps-purecap/include/ffitarget.h` has `FFI_CLOSURES 1`.
- AP35 (new 6th error surfaced by enabling ctypes): `Modules/_ctypes/cfield.c` P_set had the same
  no-16-byte `#error` cascade; added a CHERI arm `v = (void*)(uintptr_t)PyLong_AsUnsignedLongLongMask(value)`
  mirroring the AP35 fix in Objects/longobject.c PyLong_AsVoidPtr (preserves Mask semantics).
- AP59: `Lib/ctypes/__init__.py` derived c_size_t by matching `sizeof(c_void_p)`(=16) against
  integer types (max 8) → none matched → `c_size_t` undefined → NameError on `import ctypes`.
  Added the 8-byte size_t arm (`c_size_t=c_ulong`, `c_ssize_t=c_long`). ctypes now imports.
- **RUNTIME CAVEAT (test-phase, not a compile defect): ctypes IMPORTS and plain FFI works, but
  creating a CFUNCTYPE closure ABORTS** — unbounded signal-handler recursion (~172865 `raise()`
  frames → stack exhaustion → SIGABRT, si_code SI_TKILL) inside closure creation
  (ffi_closure_alloc/ffi_prep_closure_loc, static-trampoline path). ctypes CALLBACKS do NOT work
  yet; this is a runtime CHERI fault for the test-fixer. Not yet proven infeasible — do NOT treat
  ctypes as functionally restored, and do NOT disable it, until resolved.
- Deferred (per pass scope): the ~35 pure `-Wcheri` warnings in non-shared-header partition files
  remain for the later parallel warning pass; enabling ctypes/multiprocessing also surfaced a few
  new warnings in newly-compiled code (Modules/_ctypes/cfield.c, Modules/_elementtree.c,
  Modules/_testexternalinspection.c) and ~10 `-Wcheri-inefficient` hints in libffi
  closures.c/ffi.c (external dep — candidates for build.accepted_residual or an inline build.sh fix).
- Files: Modules/_multiprocessing/multiprocessing.h, Modules/_ctypes/cfield.c,
  Lib/ctypes/__init__.py (scratch, committed 6ebf1fe844e), projects/cpython/build.sh (recipe).
  ap-sites.json written (phase=build, cycle=3).

### [2026-10-24] Scribe — Phase 4 (Build) consolidation
- Phase 4 build VERDICT: **SUCCESS** (verify-build.sh): 9/9 checks pass, 0 compile errors,
  0 CHERI warnings, morello_elf `EF_AARCH64_CHERI_PURECAP` confirmed, `METRIC_BUILD_GOAL=0`.
  Facts taken from the supervisor — the build-fixer (dispatch 3) did NOT hand back cleanly (it froze).
- Features whose BUILD was restored this phase (previously disabled): `_ctypes` + `_ctypes_test`
  (purecap libffi CHERI fork `CTSRD-CHERI/libffi` @ `v3.4.4-cheriabi`, built inline in build.sh into
  `deps-purecap/`; closure build path restored, `ffi_closure_alloc`/`ffi_prep_closure_loc` = yes),
  `_multiprocessing` + `_posixshmem` (AP40 over-applied — just re-enabled). Purecap configure
  stopped passing `--disable-test-modules`. Specializer remains `ENABLE_SPECIALIZATION=0` (user
  decision, documented). **ctypes RUNTIME caveat preserved:** CFUNCTYPE closures abort at runtime
  (SIGABRT, stack exhaustion) — deferred to the test-fixer; ctypes is NOT yet functionally restored.
- 3 source files changed this phase (scratch commit `6ebf1fe`), merged into Files Modified:
  `Modules/_multiprocessing/multiprocessing.h` (AP11, SIZEOF_VOID_P==16 F_POINTER/T_POINTER arm),
  `Modules/_ctypes/cfield.c` (AP35, P_set pointer-from-address mask),
  `Lib/ctypes/__init__.py` (AP59, c_size_t width). All libffi changes live in build.sh, NOT cherilinux.patch.
- Anti-Pattern Resolution updated: AP10(libffi)/AP11/AP35/AP59/AP49 resolved this phase; AP40 marked
  N/A (over-applied, feature re-enabled). 6 anti-patterns resolved/cleared this phase; 0 remaining
  from the build goal (METRIC_BUILD_GOAL=0).
- Consolidated the two duplicate `## Session Log` sections into one and moved the Reopen Plan section
  above it (no content removed). Updated Build Status and Features Disabled.
- Note: the build-fixer did not write `_work/cpython/ap-sites.json` (froze before finishing); the
  build goal is 0, so no systemic check was needed — not fabricated.
- **INCIDENT / LESSON**: the build-fixer verified the ctypes closure path by running a `CFUNCTYPE`
  callback test UNDER gdb and left gdb attached when its turn ended. The traced `python` froze in
  stopped state for ~9h, holding `_work/cpython/python` busy (`ETXTBSY`) and producing a FALSE
  `morello_elf` FAIL in verify-build until the user killed it. **LESSON: never leave a debugger/
  tracer attached across a turn boundary; always wrap traced/debugged runs in a `timeout` and
  detach before the turn ends.**
- Scratch commit `6ebf1fe` message reviewed — already descriptive (names restored modules + result);
  left as-is. Did not commit projects/ recipe build.sh/test.sh (finalizer/Phase 8 own the recipe).

### [2026-10-24] Build-fixer — Phase 4 (WARNING pass, cycle 4)
- The prior pass's "0 CHERI warnings" was a FALSE no-op-make artifact (tree already built, nothing
  recompiled). Forced a real clean rebuild: `make clean` (preserving build-host/ + deps-purecap/)
  then full `build.sh`. The fresh clean log (`/workspace/cpython-build.log`, BUILD_EXIT=0,
  EF_AARCH64_CHERI_PURECAP confirmed) surfaced **60 `-Wcheri` warnings**: 33 `-Wcheri-inefficient`
  (AP49), 21 `-Wcheri-capability-misuse` (AP01 + libffi alignment), 6 `-Wcheri-provenance` (AP50).
  (The 2 `error:` grep hits are benign clang-15 multilib-probe lines in libffi configure, not
  compile errors.)
- Fixed all **42 CPython-source warnings** at root cause across **16 files** (scratch commit
  `e5425af`):
  - **AP01** (int->ptr provenance-free cast), route through `uintptr_t` (DDC-derived) or use the
    original tagged capability: Objects/longobject.c (PyLong_AsVoidPtr dead tail), Objects/typeobject.c
    (managed-static index-in-pointer-slot), Python/crossinterp_data_lookup.h, Python/perf_jit_trampoline.c
    (write from `code_addr`, not the integer `base`), Modules/signalmodule.c + Modules/timemodule.c
    (pthread_t is capability-typed; thread-id integer boundary), Modules/_ctypes/cfield.c (z_set/Z_set),
    Modules/_testexternalinspection.c (/proc maps addresses).
  - **AP50** (binary op on two capability-typed uintptr_t), cast each operand to `uint64_t`:
    Python/ceval_gil.c (eval_breaker bitfield), Modules/_elementtree.c (JOIN_SET flag).
  - **AP49** (`-Wcheri-inefficient` underaligned capability load/store): Include/internal/pycore_code.h
    read_obj/write_obj (inline-cache slot is `uint16_t[4]`=8 bytes and specializer is disabled, so
    address-only copy — also fixes the 8 Python/generated_cases.c.h read_obj sites); Modules/_sre/sre_lib.h
    (`__builtin_assume_aligned` on the 16-aligned data_stack); Objects/memoryobject.c 'P' cases
    (address-only, values are int addresses); Modules/_struct.c nu_void_p/np_void_p (address-only
    serialisation); Modules/expat/xmltok.c (typed `&e->normal` dest); Modules/_ctypes/_ctypes.c
    (assume_aligned on the 16-aligned b_value).
- **UNRESOLVED this pass — libffi (~18 `-Wcheri`), external dep in build.sh:** include/ffi.h:351
  `alignment (8) of ffi_closure < 16` and `-Wcheri-inefficient` in src/aarch64/ffi.c:1029 and
  src/closures.c:989/1020/1042. Fix requires inline libffi-fork source edits in build.sh
  (build-expat.sh pattern: align `ffi_closure` to 16 / assume_aligned the closure load-store) AND a
  forced libffi rebuild (deps-purecap/lib/libffi.a is cached). Could not be done cheaply without a
  full build this turn (hit turn limit). Deferred to the next build-fixer pass. Recorded in
  `ap-sites.json` unresolved=["AP49"].
- Did NOT touch build.sh/libffi this pass. Did NOT re-run the authoritative verify (supervisor owns
  the clean verify). Did NOT suppress any warning. ap-sites.json written (phase=build, cycle=4,
  33 CPython sites, schema-valid). Header: last_agent=build-fixer (dispatch counters untouched).

### [2026-10-24] Build-fixer — Phase 4 (FINAL clean pass, cycle 5) — 0 -Wcheri TOTAL
- Scope: eliminate the remaining ~18 libffi -Wcheri warnings and produce an authoritative FULL CLEAN
  build at 0 total -Wcheri (validating the 16 un-rebuilt e5425af CPython-source fixes in one sweep).
- ROOT CAUSE (single): the purecap libffi fork (CTSRD-CHERI/libffi @ v3.4.4-cheriabi) hard-codes
  `__attribute__((aligned (8)))` on the `ffi_closure` struct (include/ffi.h.in:353), but that struct
  carries capability members (`ffi_cif *cif`, the `fun` function pointer, `void *user_data`, and the
  `void *ftramp` union arm). On purecap, alignment 8 is sub-capability, so clang (a) warned at
  ffi.h:351 "alignment (8) < required capability alignment (16)" [-Wcheri-capability-misuse, AP37,
  ~11 duplicated TU instances] and (b) flagged every capability store/load through an `ffi_closure*`
  as underaligned [-Wcheri-inefficient, AP49]: ffi_prep_closure_loc (src/aarch64/ffi.c:1029),
  ffi_closure_alloc/ffi_data_to_code_pointer/ffi_closure_free (src/closures.c:989/1020/1042).
- FIX (inline in build.sh, build-expat.sh pattern — NOT cherilinux.patch, libffi is an external dep):
  added edit (4) to build.sh's libffi-source heredoc, widening the `ffi_closure` declared alignment to
  16 under `__CHERI_PURE_CAPABILITY__` (`#if defined(__CHERI_PURE_CAPABILITY__) aligned(16) #elif
  __GNUC__ aligned(8)`). Member offsets unchanged (cap-sized union is first member) → static-trampoline
  table layout (FFI_TRAMPOLINE_CLOSURE_OFFSET) and ABI unaffected; struct size merely rounds to a
  16-multiple; dlmalloc backs closures >=16-aligned so the alignment holds at runtime. One root-cause
  edit cleared BOTH warning classes.
- FORCED libffi rebuild: removed deps-purecap/lib/libffi.a + deps-purecap/include/ffi*.h (the build.sh
  libffi guard keys on libffi.a). Preserved build-host/python (native oracle, ~10 min) and the rest of
  deps-purecap/. Then `make clean` in _work/cpython (CPython root only; build-host/ + deps-purecap/ are
  separate subdirs, untouched) and a full `bash build.sh` — recompiled ALL CPython TUs + rebuilt libffi.
- RESULT (fresh clean build log /workspace/cpython-build.log): **0 -Wcheri warnings TOTAL**
  (`grep -c 'warning:.*cheri\|warning:.*capability'` = 0), 0 real compile errors (the 2 `error:` grep
  hits are the known-benign clang-15 libffi configure multilib probe lines `-print-multi-os-directory`
  / `no input files`, not `file:line: error:`), BUILD_EXIT=0, morello_elf EF_AARCH64_CHERI_PURECAP.
  Confirmed deps-purecap/include/ffi.h:353 now carries `aligned (16)`.
- AUTHORITATIVE verify-build.sh: **VERDICT: SUCCESS** — 9 pass / 0 fail / 0 warn;
  METRIC_BUILD_CHERI_WARNINGS=0, METRIC_BUILD_GOAL=0; deletion ratio 0.1 (additions=339 deletions=26).
- No scratch-tree source changes this pass (the 16 CPython-source fixes live in e5425af; this pass only
  edited the libffi dep in a temp dir + build.sh in the monorepo recipe), so nothing new to commit in
  _work/cpython. build.sh left uncommitted in the monorepo recipe for the finalizer.
- ap-sites.json rewritten (phase=build, cycle=5, 6 libffi sites AP37/AP49, unresolved=[], schema-valid).
- NOTE: the ctypes CFUNCTYPE-closure runtime abort remains a Phase-5 (test-fixer) item — NOT chased
  here. The alignment fix may help it, but the runtime recursion/stack-exhaustion is out of this scope.
- No debugger/tracer was attached at any point this pass (per the operational note / prior 9h incident).

### [2026-10-24 14:00] Scribe — Phase 4 (Build) consolidation (final, post cycles 4+5)
- Reconciled the partial edits left by the earlier Phase-4 scribe, which consolidated only after the
  cycle-3 unblock pass. The cycle-4 warning pass (`4364263`, amended from `e5425af`, 16 files) and
  the cycle-5 libffi pass (build.sh only) had not been merged into the tables.
- Phase 4 build VERDICT: **SUCCESS** on a FULL CLEAN build (supervisor-verified via verify-build.sh):
  9/9 checks, 0 compile errors, **0 `-Wcheri` warnings TOTAL** (CPython source + libffi),
  morello_elf `EF_AARCH64_CHERI_PURECAP`, `METRIC_BUILD_GOAL=0`. Trusting the full-clean count, not
  the stale "0 warnings" no-op-make note from the first unblock pass.
- Files Modified table: added the 14 new cycle-4 files (AP01×7, AP49×5, AP50×2) and augmented the
  pycore_code.h (now AP12+AP49) and cfield.c (now AP35+AP01) rows — no information lost. Heading count
  updated 10→24 (+Modules/Setup.local). generated_cases.c.h is NOT a modified file (its 8 read_obj
  sites are cleared by the pycore_code.h inline-function fix).
- Anti-Pattern Resolution table: added AP01 (was entirely absent — 8 files), plus CPython-source rows
  for the cycle-4 AP49 (7 files) and AP50 (ceval_gil.c/_elementtree.c); the earlier wip GC/hash AP50
  row is retained and distinguished.
- AP resolution this phase: AP11, AP35, AP59 (ctypes/mp enablement), AP01/AP49/AP50 (warning pass),
  AP37 (libffi ffi_closure alignment) — all FIXED, no `accepted_residual`. AP40 reclassified N/A
  (over-applied in wip; feature re-enabled).
- Commit hygiene: amended the terse HEAD scratch commit `e5425af` → `4364263` with a descriptive
  per-AP body (message only, content untouched). `6ebf1fe` is the parent — left as-is (no interactive
  rebase; its "0 warnings" subject is a known stale claim, corrected in the Build Status prose above).
- OPEN for Phase 5 (recorded, NOT a build defect): the ctypes `CFUNCTYPE` closure RUNTIME abort
  (unbounded signal-handler recursion → stack exhaustion → SIGABRT on closure creation) — a runtime
  CHERI fault for the test-fixer. ctypes imports + plain FFI work; callbacks do not yet.
- LESSON (already captured in the prior scribe entry, reaffirmed): never leave a debugger/tracer
  attached across a turn (the prior 9h ETXTBSY false FAIL); wrap traced runs in `timeout`. And
  verify-build on an already-built tree runs a no-op `make` and under-reports warnings — trust only a
  FULL CLEAN build's count.
- Did NOT touch the YAML dispatch counters (build_fixer_dispatches stays 5). Did NOT commit the
  projects/ recipe build.sh/test.sh (finalizer/Phase 8 own the recipe). Header: last_agent=scribe.

### [2026-10-24] Test-fixer — Phase 5 (cycle 19): ctypes closures deep port + full-suite run
- **Headline ctypes CFUNCTYPE closure abort: root-caused across 4 layers and fixed; a 5th
  (return-path) remains.** Full diagnosis in `_work/cpython/test-triage.md`. All libffi fixes are
  INLINE in `projects/cpython/build.sh` (edits 5/6/7), committed `f32a3f3`:
  - dlmalloc `init_mparams` ABORT (SIGABRT on creation): drop `sizeof(size_t)!=sizeof(char*)` and
    `MCHUNK_SIZE` power-of-2 guards under purecap; `MALLOC_ALIGNMENT` 8→16 (AP12).
  - static trampoline `sysv.S` frame/offset purecap fixes (AP37/AP01) — defense in depth.
  - dynamic trampoline (the path actually used; static-table init fails via write(EFAULT)): rewritten
    from plain `ldr x16;br x16`/`adr c17` to an `ldr`-based 64-byte capability trampoline
    (`ldr c16,#32`/`ldr c17,#32`/`br c16`), `FFI_TRAMPOLINE_SIZE` 32→64, store closure self-cap (AP01).
    KEY Morello finding: `adr` yields an UNTAGGED capability in JIT/mmap'd code, so the closure
    pointer must be `ldr`-loaded, not `adr`-derived.
  - RESULT: closure creation + plain FFI + FULL user-handler execution now work (C reproducer prints
    H0..H4, reads args, writes return value). REMAINING: `ffi_closure_SYSV` return epilogue faults
    SEGV_CPERR at `ldrsw x0,[c3]` though the signal ucontext shows c3 as a valid tagged in-bounds
    load-permitted cap — anomalous; likely a Morello kernel signal-frame quirk or a 5th unported fork
    layer. Candidate for escalation (planner's flagged HIGH risk). Do NOT disable ctypes.
- **Full ~470-module suite + native oracle: run IN FLIGHT at hand-off** (`cpython-test.log`), launched
  per test.sh (not killed). Authoritative counts (`CHERI_PIT_TESTS:` line) + per-file CHERI/musl/
  pre-existing classification to be recorded from that log; template in test-triage.md.
- Handoffs: `_work/cpython/ap-sites.json` (phase=test, cycle=19, schema-valid), `test-triage.md`.
  Header: last_agent=test-fixer, test_status=in-progress. Dispatch counters untouched.

### [2026-10-25] Test-fixer — Phase 5 (cycle 20): AP54 _testcapi static + oracle + terminability
- **RESULT (fresh full purecap suite under strace, terminable): failed test files 99 -> 47;
  suite-wide CHERI faults 160 -> 34.** Goal metric ~259 -> ~81. Authoritative line
  `Total test files: run=520/480 failed=47`; `Total tests: run=40,352 failures=384`; fresh
  `grep -cE 'si_code=SEGV_C[A-Z]+ERR|...|BUS_ADRALN' strace-output.log` = 34. CHERI_PIT_TESTS 473/520.
- **Biggest lever root-caused + FIXED (AP54):** `import _testcapi` crashed SEGV_CPERR (CHERITAG) in
  PyInit__testcapi at `_testcapimodule.c:4164` `ldr x0,[c0]` reading the const `Py_Version`.
  Disassembled + llvm-symbolized the core: _testcapi.so emits `R_MORELLO_GLOB_DAT` for `Py_Version`,
  which lives in the main exe's **.rodata** (ELF section 9); musl's purecap `ld.so` resolves a
  GLOB_DAT to a read-only-segment symbol of the main executable into a **fault-on-load capability**.
  A `.data` symbol (PyList_Type, _Py_NoneStruct) works -- which is why every other shared module
  imported cleanly and ONLY `_testcapi` crashed on import. That one import crash propagated to ~47
  failing files (import _testcapi directly or via datetimetester:39 / test.support). FIX: build
  `_testcapi` + the other no-external-dep C-API test modules (_testinternalcapi/_testbuffer/
  _testlimitedcapi/_testclinic/_testclinic_limited/_testexternalinspection/_xxtestfuzz) STATIC via
  `Modules/Setup.local` -> no cross-module GLOB_DAT (built-in refs are PC-relative). Verified
  `import _testcapi` + `test.datetimetester` + smoke all pass; purecap make now 89 built-in/12 shared.
  Import-mechanics (_testsinglephase/_testmultiphase/_testimportmultiple) and external-dep modules
  (_ctypes/_ssl/_hashlib/_multiprocessing/_posixshmem) left shared (they import cleanly). Scratch
  commit `b683edd`.
- **Oracle FIXED (mandate #1):** host `build-host/python` was a bare 33-builtin interpreter
  (`import math` failed) -> `-m test` died instantly, making the purecap-only/pre-existing split an
  artifact. Root causes + fixes in build.sh: (a) the out-of-tree host build's `check-clean-src`
  refused to build on a dirty (already-purecap-built) tree -> hide/restore the 3 trigger files
  around the host build (no-op on a fresh Dockerfile tree, which builds host first); (b) `_sha2.so`
  never links in the host's shared config (its `.a` is never a prereq; upstream Makefile quirk) ->
  `make -k` + explicit `.a` build so one module failure doesn't abort the host; (c) `sharedmods`
  symlink step skipped under `make -k` -> symlink built `Modules/*.so` into pybuilddir; (d) gate
  the "already built" skip on an actual C-extension import. Host now imports math/_struct/array/
  _socket + runs `-m test --list-tests` (480). (`_ctypes`/hashlib absent on host -> test_ctypes
  mislabels as pre-existing, a known single-test gap; test_ctypes is a real CHERI closure bug.)
- **Terminability FIXED (mandate #2):** test.sh runs the full suite in its own process group
  (`set -m`) with a wall-clock backstop + a completion-detector group-kill, so a leaked mp
  spawn/forkserver grandchild can no longer wedge teardown (prev ~23h). Verified live: the guard
  reaped grandchildren seconds after the summary printed. Fresh log per run (dropped `tee -a`).
  Monorepo commit `5225f53` (+ test.sh count-before-gate reorder).
- **Remaining 47 failures (for next cycle):** the multiprocessing/concurrency cluster
  (test_multiprocessing_fork/forkserver/spawn/main_handling, test_concurrent_futures + its
  test_deadlock/test_manager/test_process_pool/test_processes subtests) is a DISTINCT cause from
  AP54 -- `_multiprocessing.so`'s cross-module GLOB_DATs are all to `.data` symbols (work), so NOT
  the .rodata class; needs per-file strace attribution (candidate AP40/AP58 shm or fork/spawn
  child-state). Plus the ~26 sizeof/repr diffs (test_str/test_struct/test_pickle/test_sys/
  test_itertools...) -- CHERI-expected 16-byte-pointer sizes, to confirm against the now-working
  oracle; musl set (test_locale/test_re/test_strptime/test_os); and the ctypes closure return-path
  (AP01, carried unresolved from cycle 19).
- **Oracle classification of the 48 real purecap failures** (targeted oracle run,
  `build-host/python` glibc; `oracle-classify.log`, `purecap-realfail.txt`, `native-realfail.txt`):
  - **14 ALSO fail natively => PRE-EXISTING/host, NOT CHERI:** test_deadlock, test_descr,
    test_functools, test_init, test_inspect, test_manager, test_misc, test_operator, test_posix,
    test_process_pool, test_processes, test_pydoc, test_rlcompleter, test_shutdown. (test_deadlock/
    test_manager/test_process_pool/test_processes are concurrent.futures subtests.)
  - **34 purecap-ONLY** (CHERI-expected sizeof / musl / real CHERI): musl-known (test__locale,
    test_locale, test_c_locale_coercion, test_re, test_strptime, test_os); CHERI-expected 16-byte
    sizeof/repr (test_array, test_buffer, test_bytes, test_code, test_itertools, test_memoryio,
    test_ordered_dict, test_pickle, test_str, test_struct, test_sys); real CHERI to fix next (the
    multiprocessing/concurrency cluster test_multiprocessing_fork/forkserver/spawn/main_handling +
    test_concurrent_futures; test_ctypes closure return-path AP01; test_capi, test_external_inspection,
    test_datetime, test_compileall, test_subprocess, test_signal, test_perf_profiler, test_repl,
    test_time, test_venv, test_wsgiref). Oracle caveat: it lacks _ctypes/_sha2/hashlib (no system
    libffi/openssl), so test_ctypes/hashlib classification is approximate (test_ctypes is a known
    real CHERI closure bug regardless).
- **verify-test.sh wedged (now fixed):** the 5h+ verify run hung AFTER the purecap suite produced
  its summary because the OLD test.sh guard didn't reap setsid'd mp orphans and its bare `wait`
  blocked on the tee pipe those orphans held open. Fixed in test.sh (commit c8e4f3f: reap escapees
  by absolute interpreter path + drop bare `wait`). The purecap numbers above are from that run's
  completed fresh `strace-output.log` summary; the supervisor should re-run the now-terminable
  verify-test.sh for the official gate.
- Handoffs: `_work/cpython/ap-sites.json` (phase=test, cycle=20, schema-valid). Header updated
  test:{passing=473,total=520,faults=34}, last_agent=test-fixer. Dispatch counters untouched.

### [2026-10-26] Test-fixer — Phase 5 (cycle 21): multiprocessing CHERI-fault cluster ROOT-CAUSED + FIXED
- **RESULT (authoritative verify-test.sh full suite under strace): 472/517 passing, 45 failing
  files, suite-wide CHERI faults 34 -> 28.** `METRIC_TEST_GOAL=45`, smoke 0 faults, VERDICT FAIL
  (expected -- the libffi closure/variadic faults remain). Goal metric flat on the file-count
  (45->45) but the real lever moved: the CHERI-fault count dropped and the ENTIRE multiprocessing
  CHERI-fault cluster is eliminated.
- **BIGGEST LEVER ROOT-CAUSED + FIXED (the mp/concurrency cluster, NOT AP40/AP58 shm as the
  dispatch hypothesized):** the real cause was ctypes building a CALLABLE FUNCTION POINTER from an
  INTEGER address. `ctypes.memset/memmove/cast/string_at/wstring_at` are
  `CFUNCTYPE(...)(_memset_addr)` where `_memset_addr = PyLong_FromVoidPtr(memset)` (an int);
  `PyCFuncPtr_new` rebuilt the pointer with `PyLong_AsVoidPtr` = `(void*)(uintptr_t)addr`. On this
  strict-purecap platform the DDC is NULL (verified: `mrs c,DDC` -> tag=0; `__builtin_cheri_global_
  data_get` -> tag=0), so an integer-derived pointer is UNTAGGED and calling through it faults
  SEGV_CPERR. `multiprocessing.sharedctypes` (RawArray/RawValue/Array/Value) calls `ctypes.memset`,
  so every shared-ctypes allocation in the mp suite crashed. FIX (scratch `191462616b6`):
  - `Modules/_ctypes/_ctypes.c`: new `_ctypes_funcaddr()` publishes the 5 `_*_addr` built-ins as
    PyCapsules carrying the real `void*` code capability; `PyCFuncPtr_new` accepts that capsule
    (branch before the integer branch), preserving tag+bounds+execute. Off CHERI it returns a
    PyLong and behaves exactly as before (no `#ifdef` divergence in behavior).
  - `Lib/multiprocessing/sharedctypes.py` (2 sites): pass the live ctypes object to `memset` instead
    of `ctypes.addressof(obj)` (a bare int -> untagged c_void_p arg). Identical off CHERI. Test code
    does NOT use the memset(addressof-int) idiom (0 occurrences in Lib/test), so no further sites.
  - VERIFIED: test_multiprocessing_fork/forkserver/spawn now **0 CHERI faults** (rc=1/2 are
    pre-existing test-level failures, oracle-confirmed also-fail-natively). ctypes memset/memmove/
    cast/string_at/wstring_at all work via both object and (library-internal) addressof paths.
- **REMAINING 28 faults = libffi Morello CALL-PATH bugs (external dep; carried blocker):**
  - (i) **ffi_closure_SYSV EPILOGUE** (CFUNCTYPE callbacks). Diagnosis REFINED via core dump +
    llvm-objdump + Morello gdb and CORRECTS cycle-19: the fault is NOT the return-value load
    (`ldrsw x0,[c3]`) -- a VOID-return closure, which does no such load, also faults. It is at
    `ffi_closure_SYSV+0x148` instruction `ldp c29, c30, [csp], #352` (the epilogue reloading FP+LR),
    SEGV_CPERR, with csp PROVABLY VALID (tag set, in bounds [0xffffe1710000-0xffffe9720000], perms
    rwRW incl LoadCap, 16-aligned) and PCC covering the fetch. A cap-pair load from a provably-valid
    LoadCap-permitted csp should not fault -- a Morello hardware/kernel subtlety (the closure is
    entered via a sealed-sentry `br c16` from the dynamic trampoline) needing on-hardware
    single-stepping, NOT crackable by static analysis this cycle. Affects test_ctypes + test_signal
    (ctypes signal-handler subprocess closures, 2 faults).
  - (ii) **libffi VARIADIC ffi_call** (DISTINCT). test_capi test_exceptions.py:266 test_format:
    `pythonapi.PyErr_Format(exc, b'%s %d', b'error', c_int(42))` (variadic ctypes call) faults
    SEGV_CPERR in libffi's ffi_prep_cif_var/variadic path on Morello; reproduced minimally.
    Non-variadic ctypes calls work. test_capi = 1 fault.
  Both are external-dep (libffi-fork) Morello-asm/calling-convention bugs -- any fix is inline in
  build.sh, not cherilinux.patch. Not a >=5-site CPython AP recurrence.
- Hard constraints honored: all traced runs wrapped in `timeout`; no tracer left attached across
  turn end; cleaned up prior-cycle orphans (a 99%-CPU busy-loop bash from Oct24, an orphaned `tee`,
  and detached test.sh/strace from a mis-detached verify launch). Tree quiescent at hand-off.
- Handoffs: `_work/cpython/ap-sites.json` (phase=test, cycle=21, schema-valid, 5 sites, 4 CPython
  AP01 resolved + 1 libffi closure unresolved). Header: test:{passing=472,total=517,faults=28},
  last_agent=test-fixer. Dispatch counters untouched.

### [2026-10-26] Planner — Phase 5 REPLAN (cycle 22): libffi closure/variadic implementation swap
- Trigger: user REDIRECT (escalation.resolution=redirect) — swap the libffi closure/variadic
  implementation, keep the full 0-fault bar. Prior approach (cycles 19-21): STATIC diagnosis of the
  fork's hand-rolled dynamic `br c16` sentry trampoline + ffi_closure_SYSV asm; faults 160->34->28,
  mp cluster cleared, but failing-FILE metric flat at 45 and the epilogue SEGV_CPERR uncrackable
  statically. Revised `_work/cpython/plan.json` written + schema-validated (revision_of set,
  needs_user_decision=false — the swap is user-approved, resume autonomously).
- Grounding (shallow clone of CTSRD-CHERI/libffi @ v3.4.4-cheriabi + source read; NO build):
  - **Ref-swap is a DEAD END**: the fork has only v3.4.2-cheriabi (older) and v3.4.4-cheriabi (current,
    in use) as CHERI branches — both CheriBSD-targeted; no Morello-Linux ref. Recorded so the loop
    does not retry it.
  - **Fork declares purecap closures UNIMPLEMENTED**: src/aarch64/ffitarget.h `#define FFI_CLOSURES 0`
    ("Not implemented yet for purecap"); the only working purecap closure code is the test-fixer's
    hand-rolled dynamic trampoline (build.sh edit 7) over the fork's cap-ported ffi_closure_SYSV asm.
  - **Trampoline-table swap is a DEAD END**: FFI_EXEC_TRAMPOLINE_TABLE is Mach-only
    (`#error "No trampoline table implementation"` on non-Apple Linux). Recorded.
- PRIMARY (closures): swap the hand-rolled dynamic sentry trampoline for the fork's OWN
  FFI_EXEC_STATIC_TRAMP path (src/tramp.c), fixing the two specific Morello-Linux bugs edit 7
  bypassed: (a) `write(memfd, &trampoline_code_table, 16384)` EFAULTs because that symbol cap is
  EXECUTE-only (no Load-data perm) — derive a LOAD-permitted DATA cap of the same base/len from PCC
  (AP75 pattern) in ffi_tramp_arch; (b) tramp.c's `mmap(..*2,RW)`+`mmap(MAP_FIXED,RX,fd)` remap hits
  PCuABI immutable reservations (AP62) — drive the remap with the whole-reservation cap, or fall back
  to a single RWX MAP_PRIVATE page. Then drop edit (7); keep edits (4/5/6).
- FALLBACK (closures): if static-tramp entry faults the same epilogue, the bug is intrinsic to entry
  STATE — investigate Morello Executive-vs-Restricted mode (never checked in cycles 19-21): a
  Restricted-mode sentry entry redirects csp->RCSP (narrower bounds), explaining a prologue-stp-ok /
  body-ok / epilogue-ldp-writeback-fault on a csp that LOOKS valid. Ensure Executive-permitted entry.
- VARIADIC (separate; swap does NOT fix it): src/aarch64/ffi.c `allocate_to_stack` forces variadic
  stack-arg alignment to 8 (sub-capability for pointer/%s args) — AP36/AP37 class; raise to 16 under
  purecap and audit the register-vs-stack assignment for capability args. Minimal repro:
  `pythonapi.PyErr_Format(exc, b'%s %d', b'error', c_int(42))`.
- RESIDUAL ESCALATION RISK surfaced for the supervisor: if neither static-tramp nor the Executive-mode
  fix clears the epilogue fault, the cause may be a Morello-Linux/musl kernel signal-frame / PCuABI
  interaction with no in-libffi remedy — honest outcome is a NEW user decision (0-fault bar vs
  classifying the callback-only tests BLOCKED-ON-DEPENDENCY, the AP80 blocked-on-musl precedent).
- All libffi edits stay INLINE in build.sh (external dep, never cherilinux.patch); every edit guarded
  by __CHERI_PURE_CAPABILITY__ (off-CHERI unchanged). Did NOT edit build/test scripts (test-fixer
  applies the inline libffi edits); did NOT touch dispatch counters or the convergence ledger.
  Header: last_agent=planner.

### [2026-10-26] Test-fixer — Cycle 22 (REPLANNED: closure-mechanism swap) — DECISIVE DIAGNOSIS, ESCALATION

**Outcome:** No change to the goal metric (full suite still 472/517, 28 suite-wide CHERI faults —
NOT re-run this cycle; all work was standalone-isolation diagnosis, no CPython rebuild). Both
user-redirect closure approaches (static-tramp swap; Executive-mode) are now PROVEN non-fixes for the
actual root cause. This is the plan risk-flag #3 / coordinator escalation condition. `build.sh`
UNCHANGED (no working fix found; did not commit non-working experiments). Scratch HEAD unchanged
(`191462616b6`). ap-sites.json written (phase=test, cycle=22, valid).

**Method:** reproduced the closure fault in ~30 lines of standalone C (`/tmp` scratch) linked against
the SAME purecap `deps-purecap/lib/libffi.a` — ZERO CPython/_ctypes involvement — giving a ~30s
edit/build/test loop instead of a full CPython rebuild. Confirmed the fault is 100% in the libffi fork.

**Closure bug — fully characterized, no in-libffi remedy found:**
- The fault is a capability **TAG** fault: `/morello/usr/include/asm-generic/siginfo.h` shows
  `SEGV_CPERR == 10 == SEGV_CAPTAGERR` — strace's "SEGV_CPERR" IS the tag-fault code, not a perm fault.
- GDB "Capability tag fault while accessing address csp+288" at `ffi_closure_SYSV+0x140`
  (`ldrsw x0,[c3]`, c3=csp+288, the int return-value load); for a VOID-return closure it is +0x148
  (`ldp c29,c30,[csp],#352`). Both because **csp comes back UNTAGGED from the inner call**.
- Prior "epilogue `ldp c29,c30,[csp]` intrinsic bug" attribution (cycles 19-21) is superseded: the
  int-return case faults one instruction BEFORE the epilogue, on the same untagged csp.
- Instrumented `ffi_closure_SYSV_inner` (C) with `__builtin_cheri_tag_get`: args marshal correctly,
  the C callback runs and returns, and csp AND frame-pointer c29 are BOTH valid (tag=1), wide
  (len 0x8010000 = 128MB), representable, 16-aligned, in **EXECUTIVE mode** (pcc has E; return-addr
  c30 perms 0x2c243 carry Executive) right up to inner's **textbook** epilogue.
- Ruled out every normal tag-clearing mechanism empirically: stack preserves tags (round-trip tag=1);
  `ldp c..,c..,[x],#192` post-index writeback preserves tags in isolation; `add c,csp,#288` preserves
  tags; dynamic `alloca` in inner is not the cause (fixed-array variant still faults); restoring csp
  from c29 after the call does NOT help (c29 also returns untagged).
- **Therefore:** csp/c29 become untagged across the inner call+return in the actual
  unseal-sentry-entered closure sequence, despite all capability invariants holding — a genuine
  Morello-Linux/musl kernel/hardware interaction with no in-libffi fix.
- **Why the redirect approaches cannot fix it (proven, not guessed):** (1) the static-tramp swap
  (AP75/AP62) only changes how `ffi_closure_SYSV` is ENTERED; the fault is in the RETURN path after a
  successful inner call and is entry-mechanism-independent (the current dynamic trampoline demonstrably
  works — c17 loads cif/args correctly, inner runs). (2) the Executive-vs-Restricted FALLBACK is void
  — we are ALREADY in Executive mode throughout (directly measured: pcc.E set, csp is the real
  Executive CSP, not RCSP). Building the static-tramp (itself documented to fail its global init on
  this target) would be provably-wasted effort.

**Variadic bug — plan hypothesis disproven, distinct root cause:** minimal standalone repro
(variadic `ffi_call` to `snprintf("val=%s", s1)`) faults in **musl's `pop_arg`**
(`ld-musl-aarch64_purecap.so.1`, `ldr c0,[c0]`) — musl's `va_arg` reading a capability variadic arg
that libffi marshalled. `ffi_type_pointer.alignment` is already **16** and `allocate_to_stack` already
floors alignment at 8 (never lowers 16), so the plan's `allocate_to_stack` 8->16 (AP36/AP37)
hypothesis is wrong. This is a separate libffi-variadic <-> musl-va_arg layout interaction.

**Recommendation (for the supervisor/user):** both closure redirect approaches fail the SAME fault;
do NOT relax the 0-fault bar in-agent. Options: (i) classify the ctypes-callback test subset
(test_ctypes closure cases + test_signal ctypes handlers) and the variadic test_capi case as
BLOCKED-ON-DEPENDENCY (libffi Morello fork; AP80 blocked-on-musl precedent), keeping the rest of the
port (472/517, all non-callback ctypes + multiprocessing working, 0 non-libffi faults); or (ii) source
a libffi with working Morello-Linux purecap closures (none known: only CheriBSD-targeted
v3.4.2/v3.4.4-cheriabi exist). Header: last_agent=test-fixer; dispatch counters/ledger untouched.

### [2026-10-26] Test-fixer — Cycle 23 (FINALIZATION-CLASSIFICATION) — PREMISE REFUTED, port hollow on ctypes/FFI

**Headline: the cycle-22 finalization premise is FALSE. The remaining CHERI faults are NOT "all
libffi." The authoritative full-suite 28-fault count MASSIVELY UNDERCOUNTS the real fault surface,
and the DOMINANT cause is a SYSTEMIC, partly-FIXABLE AP01 port bug, not the external libffi dep.**
This cycle did NOT finalize. It did the honest per-fault classification the mandate asked for, and
that classification overturns the "classify libffi + finalize" decision.

**Method (the gate the mandate asked for, built and run as diagnosis first):** regrtest runs
`test_ctypes` as ONE worker that STOPS at its first crashing subtest — so in the full suite only the
FIRST ctypes fault is ever observed; the other ~24 never run and are invisible in the 28-count. To
see the true surface I ran EVERY `test_ctypes`/`test_capi` submodule and `test_signal` in its OWN
process (so each fault yields its own core), then symbolized each faulting backtrace with
`gdb --readnever -batch -ex bt` (the `--readnever` flag dodges a gdb DWARF-reader internal error
seen on some capability cores) and checked for a libffi frame. Full per-submodule table below.

**What actually faults (SEGV_CPERR = CHERITAG unless noted):**
- **GENUINELY libffi-blocked (ffi frame in bt) — the MINORITY:** closures `test_ctypes.{test_callbacks,
  test_refcounts, test_random_things, test_simplesubclasses, test_memfunctions}` (frame `ffi_closure_
  SYSV`); variadic `test_capi.{test_exceptions, test_sys, test_unicode}` + `test_ctypes.test_python_api`
  (frame `ffi_call_SYSV` -> musl `pop_arg`/`printf_core`). These match cycle-22's diagnosis.
- **PORT-CAUSED AP01 pointer-from-integer (the DOMINANT cause) — same class as the cycle-21 memset
  capsule fix, applied to the DATA/handle path, NOT libffi:**
  - **ctypes CDLL `_handle` is a Python int.** `PyCFuncPtr_FromDll` does
    `handle = PyLong_AsVoidPtr(_handle)` (`Modules/_ctypes/_ctypes.c:968`) then `dlsym(handle,name)`
    (`:978`). On this platform the DDC is NULL (cycle 21), so `PyLong_AsVoidPtr(int)` is UNTAGGED and
    `__dlsym` faults. **This ONE root cause crashes ~20 `test_ctypes` submodules** — the plain
    `dll.func` idiom, the most common ctypes usage. This is the single biggest lever in the port and
    it is LIKELY FIXABLE (thread the dlopen handle *capability* through _ctypes — store it in a
    capsule/capability slot as cycle 21 did for memset — instead of a Python int).
  - **`signal.pthread_kill((pthread_t)(uintptr_t)thread_id,...)`** (`Modules/signalmodule.c:1289`) —
    the `test_signal` fault. This is the pthread_t int round-trip, **NOT a ctypes closure** as the
    cycle-22 dispatch assumed. The prior AP01 pthread_t fix MISSED this exact site. Likely fixable
    (keep pthread_t a capability through get_ident/pthread_kill).
  - **`CDataType_from_address_impl`** (`_ctypes.c:744`): `from_address(int)` -> untagged pointer
    (`test_ctypes.test_numbers::test_char_from_address`). **CHERI-FUNDAMENTAL** — a bare integer
    address carries no provenance; cannot be fixed on a null-DDC platform.
  - **`PyLong_AsVoidPtr`** (`Objects/longobject.c:1361`) — `test_capi.test_long`. Same fundamental
    limitation when the integer is arbitrary.
  - **`i_get`** field reader (`Modules/_ctypes/cfield.c:637`) — `test_ctypes.test_cast`.
  - Also `test_ctypes.test_arrays` (memcpy via Array_subscript), `test_capi.{test_mem,test_misc}`.

**Why this was hidden:** exactly the [[cheri-smoke-strace-gate-hollow]] / hollow-port pattern. The
0-fault bar was computed from a run where `test_ctypes` self-terminates at its first fault, so 24+
distinct ctypes crashes (and the fact that the DOMINANT one is a fixable port bug) never surfaced.
"472/517, all non-callback ctypes working" is NOT true — most `dll.func` ctypes code faults.

**test.sh rewritten to an HONEST partitioned gate (commit this cycle):** (A) REST of suite
(everything except the 3 blocked files) under strace must show 0 CHERI faults; (B) the 3 blocked
files run submodule-isolated with every fault signature-verified against the libffi frames —
`PORT_CAUSED_FAULTS` (gate ==0) vs `BLOCKED_ON_DEP_FAULTS` (informational). A fault in a blocked
file WITHOUT a libffi frame counts as PORT-CAUSED, so new regressions there are not hidden. The gate
currently FAILS (PORT_CAUSED > 0) — correctly. No `|| true`, no scope reduction, terminability kept.

**Per-submodule classification (isolated runs, this cycle):**

| File / submodule | Fault frame | Class |
|---|---|---|
| test_ctypes.test_callbacks, .test_refcounts, .test_random_things, .test_simplesubclasses, .test_memfunctions | ffi_closure_SYSV | BLOCKED-ON-DEP (libffi closure) |
| test_ctypes.test_python_api | pop_arg/printf_core (<- ffi_call) | BLOCKED-ON-DEP (libffi variadic) |
| test_ctypes.{test_functions,test_pointers,test_structures,test_prototypes,test_parameters,test_slicing,test_values,test_unicode,test_bitfields,test_cfuncs,test_funcptr,test_libc,test_errno,test_pickling,test_returnfuncptrs,test_stringptr,test_checkretval,test_dlerror,test_as_parameter,test_win32} | __dlsym <- PyCFuncPtr_new | **PORT-CAUSED AP01 (dlopen `_handle` int; likely fixable)** |
| test_ctypes.test_numbers | PyBytes/from_address | PORT-CAUSED AP01 (from_address(int); CHERI-fundamental) |
| test_ctypes.test_cast | i_get (cfield.c) | PORT-CAUSED AP01/AP49 |
| test_ctypes.test_arrays | memcpy <- Array_subscript | PORT-CAUSED |
| test_capi.test_exceptions, .test_sys, .test_unicode | PyUnicode_FromFormatV <- ffi_call_SYSV | BLOCKED-ON-DEP (libffi variadic) |
| test_capi.test_long | _Py_IncRef <- pylong_asvoidptr | PORT-CAUSED AP01 (PyLong_AsVoidPtr) |
| test_capi.test_mem, .test_misc | __restore_sigs/raise; no-core | PORT-CAUSED (triage; may be deliberate-crash subtest) |
| test_signal | pthread_kill <- signal_pthread_kill_impl | **PORT-CAUSED AP01 (signalmodule.c:1289 pthread_t int round-trip; likely fixable)** |
| (~40 other test_ctypes/test_capi submodules) | — | PASS (no fault) |

**Classification of the 45 FAILING FILES (file granularity, oracle cross-checked where possible):**
- **PORT-CAUSED CHERI fault (NEW — not in the four approved labels):** `test_ctypes` (dominant:
  dlopen-handle AP01 + from_address + i_get + arrays), `test_signal` (pthread_t AP01), and the
  port-caused subset of `test_capi` (test_long/test_mem). These are the files the dispatch wrongly
  pre-labeled "BLOCKED-ON-DEPENDENCY (libffi)".
- **BLOCKED-ON-DEPENDENCY (libffi, signature-verified):** the libffi-frame subset of `test_ctypes`
  (callbacks/refcounts/...) and `test_capi` (test_exceptions/test_sys/test_unicode). These live in the
  same FILES as the port-caused faults, so neither file can be cleanly labeled "blocked" at file
  granularity until the AP01 port bugs are fixed.
- **Pre-existing/host (also fail under build-host/python same-ref) — 14 (cycle 20, retained):**
  test_deadlock, test_descr, test_functools, test_init, test_inspect, test_manager, test_misc,
  test_operator, test_posix, test_process_pool, test_processes, test_pydoc, test_rlcompleter,
  test_shutdown.
- **CHERI-expected 16-byte sizeof/repr (retained cycle 20, oracle-consistent):** test_array,
  test_buffer, test_bytes, test_code, test_itertools, test_memoryio, test_ordered_dict, test_pickle,
  test_str, test_struct, test_sys.
- **musl-known (retained):** test__locale, test_locale, test_c_locale_coercion, test_re,
  test_strptime, test_os.
- The remaining concurrency/mp failures (test_multiprocessing_* / test_concurrent_futures) are the
  cycle-20/21 cluster: their CHERI faults were fixed in cycle 21; residual rc!=0 are oracle-confirmed
  pre-existing test-level failures.

**RECOMMENDATION (supervisor/user decision — do NOT finalize as-is):** the port is HOLLOW on
ctypes/FFI. The correct next step is a FIX pass (NOT a classification pass) targeting the SYSTEMIC
AP01 pointer-from-integer root cause:
1. Thread the dlopen handle as a capability through `_ctypes` (cycle-21 capsule pattern on the DATA
   path) — expected to clear ~20 `test_ctypes` submodules, the single biggest lever.
2. Keep `pthread_t` a capability through `get_ident`/`pthread_kill` (`signalmodule.c:1289`) — clears
   `test_signal`.
3. THEN re-classify the genuine residue: the libffi closure/variadic external-dep bug (unchanged from
   cycle 22, truly blocked), plus the CHERI-FUNDAMENTAL `from_address(int)`/`PyLong_AsVoidPtr(int)`
   limitations (document as CHERI-expected ctypes limitations — a bare int address has no provenance).
Only after (1)-(3) is a "0 port-caused CHERI faults + documented libffi/fundamental residue" finalize
honest. ap-sites.json (cycle=23) records 7 distinct AP01 port-caused sites (>=5 => SYSTEMIC) +
the 2 libffi sites; unresolved=[AP01]. Header: last_agent=test-fixer; dispatch counters/ledger untouched.

**AUTHORITATIVE verify-test.sh (cycle 23, full run, new partitioned gate):** `VERDICT: FAIL`,
`METRIC_TEST_GOAL: 45`, `CHERI_PIT_TESTS: 470/515`. The honest in-test.sh gate reports
**48 PORT-CAUSED CHERI faults** = **20 in the REST of the suite** (outside the 3 blocked files) +
**28 in the blocked files without a libffi signature** (the ~20 dlopen-handle `__dlsym` AP01 cluster
+ from_address + i_get + pthread_kill + PyLong_AsVoidPtr + 2 no-signature). Only **9 submodules are
genuinely libffi-signature BLOCKED-ON-DEP** (closures test_callbacks/test_memfunctions/
test_random_things/test_refcounts/test_simplesubclasses; variadic test_capi.test_exceptions/test_sys/
test_unicode). (`test_ctypes.test_python_api` is conservatively counted PORT-CAUSED because its
variadic bt truncated at musl `pop_arg` before reaching `ffi_call` — a conservative false-positive,
really libffi-variadic.) **The 20 REST faults** are predominantly the multiprocessing/concurrent.futures/
subprocess-spawning cluster (test_multiprocessing_*, test_concurrent_futures, test_processes,
test_process_pool, test_deadlock, test_manager, test_workers) + test_external_inspection,
test_perf_profiler, test_compileall, test_repl, test_venv, test_wsgiref — all SEGV_CPERR with varied
si_addr (NOT the AP80 0x20 musl signature), consistent with the same AP01 pointer-from-integer root
cause surfacing in spawned child processes. **CRITICAL smoke-gate note (`[[cheri-smoke-strace-gate-hollow]]`
recurrence):** verify-test.sh's own strace fault gate ran the smoke_command and reported
`CHERI_FAULTS: 0` — it is BLIND to all 48 faults because the smoke_command (`import ctypes` +
`multiprocessing.Pool(abs)`) never exercises `dll.func`/closures/subprocess-ctypes. The smoke_command
MUST be strengthened to drive `CDLL(libpath).func`, a CFUNCTYPE callback, and a spawned mp worker, or
every finalize gate will keep reading a false 0.

### [2026-10-26] Planner — Phase 5 REPLAN (cycle 23->24): AP01 pointer-from-integer FIX PASS + smoke rewrite
- Trigger: user REDIRECT (escalation.resolution=redirect) after cycle-23 refuted the "28 faults =
  all external libffi" premise. Honest per-fault verification found 48 PORT-CAUSED CHERI faults vs
  only 9 external-dep libffi; dominant cause is a SYSTEMIC AP01 bug (null-DDC: `(void*)(uintptr_t)int`
  is untagged). Revised `_work/cpython/plan.json` written + schema-validated (revision_of set,
  needs_user_decision=false — resume is already user-approved).
- Revised approach ABANDONS two dead ends (recorded in plan risks so the loop won't retry): the
  libffi closure/variadic IMPLEMENTATION SWAP (static-tramp + Executive-mode both proven non-fixes;
  csp returns untagged across the inner call) and the classify-and-finalize pass (rested on the
  refuted undercount). New approach = fix the AP01 DATA/handle path (cycle-21 capsule pattern), then
  classify only the TRUE residue.
- Fix sequence baked for the test-fixer:
  1. Thread the CDLL dlopen HANDLE as a capability through `_ctypes` (`_ctypes.c:968/978`
     PyCFuncPtr_FromDll -> dlsym). ONE root cause crashes ~20 test_ctypes submodules (plain
     `dll.func`) — single biggest lever; likely fixable.
  2. Keep `pthread_t` a capability through get_ident/pthread_kill (`signalmodule.c:1289`); the prior
     pthread_t pass missed this exact site. Clears test_signal.
  3. Per-file attribute + AP01-fix the ~20 REST-of-suite faults (mp/concurrent.futures/subprocess
     spawned-child cluster + external_inspection/perf_profiler/compileall/repl/venv/wsgiref);
     cycle-21 mp fix was only PARTIAL.
  4. CLASSIFY (not fix) the residue: 9 libffi external-dep (5 closure + 4 variadic) + 2
     CHERI-fundamental (from_address(int) `_ctypes.c:744`, PyLong_AsVoidPtr(int) `longobject.c:1361`).
- NEW smoke_command (planner owns it) — fixes the [[cheri-smoke-strace-gate-hollow]] recurrence that
  let verify-test.sh report CHERI_FAULTS:0 over 48 real faults. Drives all three FIXABLE paths and
  was EMPIRICALLY confirmed against the current scratch binary:
  `python -c "import ctypes,signal,threading,multiprocessing as mp; libc=ctypes.CDLL('/lib/ld-musl-aarch64_purecap.so.1'); libc.strlen.restype=ctypes.c_size_t; libc.strlen.argtypes=[ctypes.c_char_p]; assert libc.strlen(b'hello world')==11; signal.pthread_kill(threading.get_ident(),0); ctx=mp.get_context('spawn'); p=ctx.Pool(2); assert p.map(abs,[-1,-2,-3])==[1,2,3]; p.close(); p.join(); print('SMOKE_OK')"`
  - `CDLL('/lib/ld-musl-aarch64_purecap.so.1').strlen(...)` FAULTS pre-fix (RC 139) -> regress-detects
    fix 1. The path is the python binary's PT_INTERP (symlink -> /morello/musl/lib/libc.so), so it is
    guaranteed present in the scratch tree AND the Docker image. (`CDLL(None).strlen` does NOT fault —
    it bypasses the integer-handle path — so a REAL named-library handle is required.)
  - `signal.pthread_kill(get_ident(),0)` FAULTS pre-fix (RC 139) -> regress-detects fix 2 (sig 0 is a
    no-op existence check; stays green post-fix).
  - `mp.get_context('spawn').Pool` already GREEN (RC 0, cycle-21) -> regress-detects the fix-3 cluster.
  - Deliberately does NOT require a CFUNCTYPE callback or a variadic ctypes call (the KNOWN-BLOCKED
    libffi paths) — those stay covered by test.sh's partitioned gate, so the smoke stays green when the
    port is correct.
- Did NOT touch dispatch counters or the convergence ledger (supervisor owns them). Did NOT change
  build.sh/test.sh (test.sh's cycle-23 honest partitioned gate stands; CPython-source AP01 fixes go in
  cherilinux.patch, libffi edits inline in build.sh). Header: last_agent=planner.

### [2026-10-26] Test-fixer — Cycle 24 (AP01 FIX PASS) — systemic bug RESOLVED; PORT_CAUSED 48->17
- **Scope:** fix the systemic AP01 pointer-from-integer port bug (user-approved redirect). All fixes
  guarded by `__CHERI_PURE_CAPABILITY__`; off-CHERI behavior identical. Scratch commits under HEAD
  `7022b94c2a9`; monorepo recipe commit `95591e3`.
- **Fix 1 (AP01/AP35) `dd92cdbb07d` — DOMINANT lever, dlopen handle as a capability:** `py_dl_open`
  now returns a PyCapsule carrying the real `void*` dlopen handle (`_ctypes_dlhandle_new`), recovered
  by `_ctypes_dlhandle_get` at every dlsym/in_dll/dlclose site (callproc.c, _ctypes.c:949/3756);
  `CDLL.__repr__` tolerates the capsule. Cleared the plain `dll.func` idiom across ~20 test_ctypes
  submodules (test_functions/pointers/structures/prototypes/parameters/cfuncs/errno/values... now
  pass or are reduced to the libffi-callback residue) AND the ENTIRE mp/subprocess/concurrent.futures
  spawned-child cluster (test_subprocess/test_multiprocessing_spawn/test_concurrent_futures measured
  0 CHERI faults in isolation).
- **Fix 2 (AP01/AP15) `6b8dd7f4f8e` — live pthread_t for pthread_kill:** AP15 companion map
  ident->pthread_t in thread_pthread.h, populated at each thread start + once per thread from
  get_ident (covers the main thread); signalmodule.c recovers the live capability via
  `_Py_pthread_ident_to_handle`. Cleared test_signal AND the cross-thread pthread_kill(main_thread)
  path — test_wsgiref now PASSES.
- **Fix 3 — perf stack trampoline unsupportable, disabled under purecap (recipe `95591e3`):**
  root-caused test_perf_profiler's 5 faults to the Morello Executive-mode JIT limit — the mmap'd
  trampoline lacks the capability Executive permission (userspace mmap can't grant it), so it runs in
  Restricted mode where `csp`=null RCSP and faults (verified `$rcsp=0x0`). Same class as the libffi
  closures; NOT an AP01 fix. En route I confirmed+fixed the two preceding CHERI issues on that path
  (AP75 reading the .text template via an untagged GOT cap; AP62 mprotect-EXEC EINVAL / PROT_MAX) but
  the execute step is the hard wall, so the honest fix is CPython's own platform gate:
  build.sh undefines `PY_HAVE_PERF_TRAMPOLINE` in the purecap pyconfig.h → JIT compiled out,
  `sys.activate_stack_trampoline` cleanly raises, `-Xperf` is a no-op, test_perf_profiler SKIPS
  (0 faults). perf_trampoline.c restored to upstream (net-zero patch).
- **test.sh classifier strengthened (`95591e3`):** `classify_core` now also treats an anonymous-exec
  faulting PC ("No symbol matches $pc") as the libffi closure trampoline (BLOCKED-ON-DEP). The CFUNCTYPE
  closure fault lands in libffi's mmap'd trampoline and the unwinder truncates before ffi_closure_SYSV,
  so the ffi-frame grep missed it; with the perf JIT disabled the closure trampoline is the only
  anon-exec code in this build, so the signature is sound within the ctypes/capi blocked partition.
  Correctly re-labels 13 closure submodules (test_functions/pointers/libc/funcptr/as_parameter/... )
  as BLOCKED-ON-DEP.
- **AUTHORITATIVE verify-test.sh (full partitioned gate):** `VERDICT: FAIL`, `CHERI_PIT_TESTS: 469/512`,
  smoke `SMOKE_OK` 0 faults. Partitioned gate: `PORT_CAUSED_FAULTS: 17` (8 REST + 9 blocked),
  `BLOCKED_ON_DEP_FAULTS: 13`. Goal 45->43. **NOT finalize-ready (PORT_CAUSED != 0).** The 17 break
  down as: 2 CHERI-FUNDAMENTAL (from_address(int) _ctypes.c:744 / PyLong_AsVoidPtr(int)
  longobject.c:1361 — unfixable on null-DDC); ~3 residual ctypes submodules needing per-site AP01/AP49
  (test_cast=i_get, test_arrays=memcpy, test_returnfuncptrs=strchr); 3 likely libffi-variadic or
  deliberate-crash subtests over-counted by the signature check (test_python_api=pop_arg,
  test_capi.test_mem/test_misc=__restore_sigs/no-core); and 8 REST faults in the mp/concurrent.futures
  cluster that the PARALLEL regrtest run exposes but per-file isolation did not (cycle-21 mp fix was
  partial) — pending per-file attribution. Smoke-gate note: verify-test.sh's own METRIC_TEST_FAULTS=0
  is smoke-only and blind to these 17 (documented [[cheri-smoke-strace-gate-hollow]] pattern); the
  partitioned test.sh gate is authoritative. Header: test={passing:469,total:512,faults:17},
  last_agent=test-fixer. Dispatch counters / convergence ledger untouched.

### [2026-10-26] Test-fixer — Cycle 25 (AP01 pthread fix + rigorous isolation gate) — PORT_CAUSED 17 -> 0
- **RESULT (authoritative verify-test.sh full gate):** `PORT_CAUSED_FAULTS: 0` (was 17),
  `CHERI_PIT_TESTS: 468/512`, smoke `SMOKE_OK` with `METRIC_TEST_FAULTS: 0`. verify `VERDICT: FAIL`
  only because `METRIC_TEST_GOAL: 44` counts the 44 functional FAILING FILES (documented residue:
  sizeof/musl/pre-existing/libffi-blocked/fundamental) — NONE are CHERI port faults. The port-caused
  CHERI-fault bar the user set (0) is MET. Residue buckets from the gate: BLOCKED_ON_DEP=16,
  CHERI_EXPECTED=5, DELIBERATE_CRASH=2.
- **Task-A attribution OVERTURNED the dispatch's premise (each reproduced in ISOLATION + core-
  symbolized):** of the 5 "fixable" isolated targets, only **test_time** was a genuine fixable AP01;
  the other four are NOT fixable port bugs:
  - **test_time** = `time.pthread_getcpuclockid((pthread_t)(uintptr_t)id)` -> untagged pthread_t ->
    SEGV_CPERR in musl. FIXED (scratch `15976b5c877`): recover the LIVE pthread_t via
    `_Py_pthread_ident_to_handle` (cycle-24 companion-map pattern), guarded by
    `__CHERI_PURE_CAPABILITY__`. Verified 0 faults in isolation + functionally works.
  - **test_code** = `ctypes.CFUNCTYPE(None,c_voidp)` freefunc called from `code_dealloc` -> the
    libffi CLOSURE trampoline (anon-exec PC). BLOCKED-ON-DEP (libffi closure), not AP01.
  - **test_cast** (`cast(c_void_p(addressof(array)),POINTER)` @ test_address2pointer),
    **test_arrays** (`from_address(addressof())` @ test_from_address), **test_returnfuncptrs**
    (`CFUNCTYPE(...)(int_addr)` @ test_without_prototype) = CHERI-FUNDAMENTAL bare-integer-address
    (confirmed: the non-integer sibling subtests PASS). Unfixable on null-DDC.
- **The ~6 "parallel-exposed REST faults" are NOT deterministic port bugs:** regrtest's own crash
  reports show the only SIGNAL-crashing REST files are test_bytes (libffi VARIADIC, `ffi_call_SYSV`),
  test_code (libffi closure), test_time (now fixed). The mp/concurrent.futures cluster workers exited
  with "Exit code 1" = ordinary test FAILURES (oracle-confirmed pre-existing), not signals; and
  test_multiprocessing_fork/spawn/forkserver + test_concurrent_futures each show **0 CHERI faults in
  isolation** (measured). The parallel strace CHERI count (6) was duplicate re-run counts of
  test_bytes/code/time + a couple non-reproducing mp-child faults.
- **Task-B gate rewritten to rigorous suite-wide ISOLATION classification (recipe `96cc8cb` et al.):**
  every CHERI fault is reproduced in its OWN process + core-symbolized and bucketed: PORT-CAUSED
  (gate-failing) / BLOCKED-ON-DEP (ffi_* frame, anon-exec trampoline PC, or — scoped to the ctypes/
  capi partition — a musl pop_arg/printf_core variadic frame) / CHERI-EXPECTED (bare-int-address,
  PROVEN per-subtest by DESELECTION: removing exactly the documented subtests leaves the file
  CHERI-clean) / DELIBERATE-CRASH (faulthandler, same deselection proof) / NONCHERI (e.g.
  test_structures SIGABRT from libffi struct-by-value — not a CHERI fault). NO file is blanket-muted;
  each exemption is an exact proven per-subtest signature and the gate still FAILS on any new or
  non-exempted fault (demonstrated: the gate reported test_time PORT-CAUSED on the pre-fix binary).
  Also fixed: REST suspects now run via `-m unittest` so the core lands in CWD (regrtest `-m test`
  chdir'd it away), and classify_unit's verdict token no longer leaks its human detail line into the
  caller's capture.
- **Proven exemptions (deselection-validated this cycle):** CHERI-EXPECTED = test_numbers.{int,float,
  char}_from_address, test_arrays.{from_address,from_addressW}, test_cast.test_address2pointer,
  test_returnfuncptrs.test_without_prototype, test_capi.test_long.test_long_asvoidptr. DELIBERATE =
  test_capi.test_mem.*_is_freed (4), test_capi.test_misc.test_no_FatalError_infinite_loop.
- **FINALIZE-READY on the user's bar: PORT_CAUSED == 0** with only documented residue (16 libffi
  BLOCKED-ON-DEP closures/variadic + 5 CHERI-fundamental bare-int-address + 2 deliberate-crash +
  the sizeof/musl/pre-existing functional failures). No Lib/test/* file modified (confirmed); the
  only cycle-25 source change is Modules/timemodule.c. ap-sites.json (phase=test, cycle=25,
  schema-valid, 1 AP01 fixed site, unresolved=[]). Operational: all traced runs wrapped in timeout;
  no tracer left attached across turn end; tree quiescent. Dispatch counters / convergence ledger
  untouched. Header: test={passing:468,total:512,faults:0}, last_agent=test-fixer.

### [2026-10-26] Scribe — Phase 5 (Test) consolidation
- **Phase 5 completed. Independent verify reproduced the bar: `PORT_CAUSED_FAULTS: 0`** (verify-test.sh
  full partitioned gate, smoke `SMOKE_OK`, `METRIC_TEST_FAULTS: 0`). Authoritative header `test`
  object: `{passing: 469, total: 511, faults: 0}` (verify-owned, untouched); the cycle-25 test.sh
  gate's own line read 468/512 (run-to-run optional-file collection variance). The user's
  port-completion bar (0 port-caused CHERI faults) is MET.
- **Consolidated the evolving fault-count narrative (160→34→28→48 honest→17→0) into a single
  SUPERSEDED/AUTHORITATIVE table under Runtime Status** — no per-cycle history removed (full detail
  stays in the Session Log). Final authoritative state marked clearly: 0 port-caused faults (cycle 25).
- **Added "Test Results & Failure Classification (Phase 5 final — cycle 25, AUTHORITATIVE)" as the
  single source the finalizer will cite:** (A) CHERI-fault residue — 16 BLOCKED-ON-DEP libffi
  (closure-epilogue + variadic, external CTSRD-CHERI fork, inline in build.sh), 5 CHERI-FUNDAMENTAL
  bare-int-address (deselection-proven), 2 deliberate-crash (faulthandler); (B) functional
  failing-file residue — CHERI-expected 16-byte sizeof/repr, musl libc behavior, 14 oracle-confirmed
  pre-existing; (C) perf-trampoline platform-disable (`PY_HAVE_PERF_TRAMPOLINE`). The wip-era
  "Test Failures (10)" table is retained below it, explicitly marked SUPERSEDED.
- **Updated Anti-Pattern Resolution Status** with the Phase-5 systemic resolutions: AP01/AP35 ctypes
  dlopen-handle-as-capability (cycle 24, the dominant ~20-submodule lever) RESOLVED; AP01/AP15
  pthread_t companion map for pthread_kill + pthread_getcpuclockid (cycles 24–25) RESOLVED; AP54
  `_testcapi`/C-API-test-module static (cycle 20) RESOLVED. Preserved the libffi BLOCKED-ON-DEP and
  CHERI-FUNDAMENTAL residue rows.
- **Consolidated Files Modified** for the cycle-24/25 source changes (deduped, nothing lost): added
  callproc.c, ctypes.h, pycore_pythread.h, thread_pthread.h, sharedctypes.py rows and extended the
  _ctypes.c / signalmodule.c rows; noted the exhaustive list lives in finalizer-owned
  cherilinux.patch/PATCHES.md (~42 files vs the pinned ref).
- **Git hygiene:** scratch tree `_work/cpython` source all committed (HEAD `15976b5c877`, cycle-25
  timemodule.c AP01/AP15 fix); its `??` entries are build artifacts/logs/handoffs, never committed
  to the monorepo. Monorepo: committed this port-notes consolidation. The stray repo-root
  `.buildpid` / `cpython-verify*.out` are scratch verify artifacts — left untracked (scratch is
  never committed to the monorepo per workspace-layout rules).
- Did NOT touch the YAML machine-state fields (dispatch counters, convergence ledger, metrics,
  escalation) — verify/supervisor-owned. Only `last_agent=scribe`. No port-notes content deleted.

### [2026-10-26] Scribe — Phase 8 (Guide Update) — FINAL PASS
- **Port COMPLETE.** Header set `status=completed`, `phase=Phase 8 (Complete)`, `last_agent=scribe`.
  Machine metrics (`test={passing:469,total:511,faults:0}`), dispatch counters
  (build 5 / test 25 / finalizer 2), convergence ledger, and the resolved `escalation` object
  (trigger=systemic-recurrence, resolution=redirect) were left untouched — verify/supervisor-owned.
- **Full completion trajectory recorded:**
  - **Phase 5 (Test) — authoritative result: `PORT_CAUSED_FAULTS: 0`.** Fault trajectory across the
    reopen fix loop: 160 → 34 → 28 → 48 (honest per-submodule-in-own-process re-count after the
    regrtest single-worker undercount was exposed) → 17 → **0 port-caused**. 469/511 passing.
    Residue is all documented and non-port: 16 BLOCKED-ON-DEP libffi (closure-epilogue + variadic,
    external CTSRD-CHERI fork, inline in build.sh), 5 CHERI-FUNDAMENTAL bare-int-address
    (`from_address(int)`/`PyLong_AsVoidPtr(int)`, deselection-proven), 2 deliberate-crash
    (faulthandler), plus CHERI-expected 16-byte sizeof/repr + musl-libc-behavior + 14
    oracle-confirmed pre-existing functional failures. perf-trampoline platform-disabled
    (`PY_HAVE_PERF_TRAMPOLINE` undefined under purecap).
  - **Phase 7 (Validate) — docker build PASS.** Reproducible `docker build` of the committed
    `projects/cpython/Dockerfile` on the lean `cheri-linux` base, 0 port-caused CHERI faults,
    independently reproduced 3×. (Authoritative `status: ported` is still CI-earned; recipe
    committed as `wip` per protocol — see note below.)
  - **Phase 8 (Guide Update) — guide bumped 1.0.44 → 1.0.45** with three new append-only
    anti-patterns and corrections distilled from this port: **AP81** (integer-derived pointer
    reconstruction fails on a NULL-DDC platform — the systemic ctypes-dlopen-handle / `pthread_t`
    root cause; thread the live capability via PyCapsule or an identity-keyed companion map;
    bare-int-address APIs are CHERI-fundamental), **AP82** (libffi has no working purecap closure
    or variadic path on Morello-Linux — BLOCKED-ON-DEP), **AP83** (JIT/perf trampoline needs the
    Executive permission, unavailable to a userspace `mmap` — disable via the platform's own
    feature gate). Also recorded the fail-stop-undercount debugging lesson (regrtest's one-worker
    test_ctypes stopped at its first crashing subtest, hiding the true fault count) and the
    corrected cpython difficulty-table row in `guide/src/project-notes.md`. `project.yaml`
    `anti_patterns` now carries AP81.
- **project.yaml left `status: wip` (NOT flipped to `ported`).** The authoritative CI gate
  (`scripts/ci/validate_port.py` lines 143–161) enforces that `status: ported` REQUIRES a
  `validation` block with `verdict: success` and a recomputing `recipe_hash`, and that block is
  "Written ONLY by the validation gate (CI), never by the finalizer." Hand-setting `ported` here
  would either break `validate_port` (no block) or forge CI-only tamper-evidence. Per the Phase 7/8
  protocol ("commit as `wip`; CI earns `ported`"), the recipe ships as `wip`; CI flips it after the
  merge.
- **Committed as TWO separate commits on `cheri-pit/cpython`** via `commit-deliverables.sh`
  (canonical `CHERI-PIT <noreply@sift.net>` identity, DCO `-s` sign-off, tag from `guide/VERSION`):
  the recipe commit (`projects/cpython/`, tag `ports-v1.0.45`) and the guide commit (`guide/`,
  tag `guide-v1.0.45`). Scratch artifacts (`.buildpid`, `cpython-verify*.out`, `results.txt`,
  `validated.txt`, `core`) were left untracked — never committed to the monorepo.
- `validate-port.sh cpython` green before and after. No port-notes content deleted.
