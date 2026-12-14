# cfs — CHERI Linux (Morello) Port Patches

**Project**: cfs (NASA core Flight System)
**Upstream**: https://github.com/nasa/cFS.git
**Pinned ref**: `97dbe0ed2c73b6b2e8c19ac0c236a2b48a487993` (v7.0.1-34-g97dbe0e, "Bootes")
**Total files changed**: 34
**Lines added/removed**: +601 / -580
**Patch file**: `cherilinux.patch` (sectioned; applied by `apply-patch.sh`)

## Summary

cFS is a git **superproject**: the framework (`cfe`, `osal`, `psp`) and the apps
(`apps/cf`, `apps/cs`, `apps/sbn`, ...) are submodules. Because a plain top-level `git diff`
records only gitlink SHA bumps, `cherilinux.patch` is a **sectioned** patch — one
`# === SECTION: <name> ===` block per component (top-level, the new toolchain file, and each
changed submodule). `apply-patch.sh` extracts each section, rewrites the paths, and applies it
inside the matching directory. The patch is generated against, and verified to re-apply cleanly
to, a **fresh recursive checkout at the pinned ref**.

This is a **NATIVE working port**: the purecap binaries run on the Morello host and pass the full
native gate — T1 (155 coverage-* ctest, real module code), T2 (35 OSAL functional tests over real
mqueue-replacement/dlopen/threads/semaphores), and T3 (boot `core-cpu1` + the cFE functional
suite). **2235/2235 tests pass with 0 CHERI faults.**

The core CHERI problems addressed:

- **Pointer/integer width (AP01, AP20)** — `unsigned long`/`uint64_t` cannot hold a 128-bit
  capability. Stack-base holders, ID-return couriers, memory-address config types, and unit-test
  return-value stores were widened to capability-carrying types (`cpuaddr`/`uintptr_t`/`intptr_t`)
  or given proper `(void *)` provenance.
- **Kernel-IPC pointer transit (AP05, AP20)** — the OSAL POSIX queue backend used `mq_send`/
  `mq_receive`, which strip capability tags. SB ships a raw `CFE_SB_BufferD_t*` through the queue,
  so the tag stripping would corrupt the buffer capability. The backend was **replaced with an
  in-process ring buffer** (mutex + one condvar); cFS tasks are threads in one process, so the
  bytes never transit a tag-stripping kernel path.
- **Memory-pool alignment (AP12, AP36, AP37)** — pool payloads that hold capabilities must be
  16-byte aligned. The real allocator was floored to `sizeof(void *)` at the layer whose payloads
  carry caps, and the UT-stub pools' inline descriptor was resized so its 24-byte purecap record
  no longer overlaps the payload.
- **Purecap thread-stack sizing (AP14)** — a 4 KB worker stack overran its CSP bounds inside musl
  `printf_core` (CHERIBNDERR). Purecap stacks are scaled 2x and floored at 64 KB.
- **Reading sealed `.text` as data (AP75, NEW)** — the boot-time CRC over the CFE core image read
  `&_init` (a sealed code-sentry capability) as data → CHERISEAL. A LOAD-permitted DATA capability
  over `[_init,_fini)` is now derived from PCC.
- **Caller storage sized for 8-byte pointers (AP76, NEW)** — a cfE test's backing array element
  was 8 bytes; `CFE_TBL_GetAddresses` writes a 16-byte capability → CHERIBNDERR. The element type
  was widened to `void*`.
- **SysV/`MAP_SHARED` regions (AP40, AP58)** — the PSP CDS/reset/user-reserved SysV shared-memory
  regions store offsets/bytes, not capabilities; a full T3 boot exercised them with 0 CHERI faults,
  so **no source change** was required (cleared by runtime evidence).

## Design Decisions

- **In-process ring-buffer queue (AP05)** — chosen over an offset-courier scheme because cFS tasks
  are threads in a single process, so the full `CFE_SB_BufferD_t*` capability (tag+bounds+perms)
  can be preserved with a tag-preserving `memcpy` into `sizeof(void *)`-aligned slots. Exact OSAL
  semantics preserved: `OS_QUEUE_FULL` (non-blocking put), `OS_QUEUE_EMPTY` (`OS_CHECK`), `OS_PEND`
  (block on condvar), `OS_QUEUE_TIMEOUT` (`pthread_cond_timedwait`, CLOCK_REALTIME deadline computed
  once to match `OS_Posix_CompAbsDelayTime`). This also removes the `/dev/mqueue` kernel dependency
  at test time.
- **Allocator-layer alignment floor (AP12/AP36/AP37)** — the 16-byte payload floor lives in
  `CFE_ES_PoolCreateEx_WithAlignment` (the only caller whose payloads hold caps) and the mempool
  clamp, **not** in the generic-pool primitive — so `TestGenericPool`'s packed-layout assertions
  still hold without touching the test.
- **PCC-derived text capability (AP75)** — a DATA cap over `[_init,_fini)` is built from PCC
  (`program_counter_get` + `address_set` + `bounds_set`) with a tag-check fallback to the existing
  PSP-unavailable path (checksum `0xFFFF`). `ddc_get`/`global_data_get` do **not** cover `.text`.
  Guarded under `__CHERI_PURE_CAPABILITY__`.
- **Two-stage CMake build** — stage 1 uses the host compiler for code-generation tools
  (elf2cfetbl, ...); stage 2 uses `sample_defs/toolchain-morello-purecap.cmake`.
- **OSAL permissive mode** — `OSAL_CONFIG_DEBUG_PERMISSIVE_MODE` is enabled so OSAL initializes on
  the unprivileged container host (SCHED_FIFO is not permitted there). **Environmental, not a CHERI
  fix** — it lets the native gate actually run; it does not weaken any test.

## Changed Files

### `sample_defs/toolchain-morello-purecap.cmake`

**Change type**: new file — CHERI purecap CMake toolchain.

**What**: Sets all mandatory purecap flags (`--target=aarch64-linux-musl_purecap`,
`-march=morello`, `-mabi=purecap`, `--sysroot=/morello/musl`, `-rtlib=compiler-rt`,
`-fuse-ld=lld`), turns on the CHERI warnings (`-Wcheri -Wcheri-capability-misuse
-Wcheri-provenance`), and maps to the `pc-linux` PSP + `posix` OSAL.

**Why**: A valid purecap binary requires every mandatory flag; omitting any one silently produces
a non-purecap object. Warnings are enabled (never suppressed) because each flags a real capability
bug.

### `sample_defs/targets.cmake`

**Change type**: build config.

**What**: Single-CPU Morello purecap target; `cpu1_SYSTEM = "morello-purecap"` (selects the
toolchain file) and the full app list.

**Why**: Drives the two-stage arch build to compile for purecap.

### `sample_defs/cpu1/install_custom.cmake`

**Change type**: build config.

**What**: Reduced the table-build `TARGET_PROPERTY` generator expressions to targets available at
table-build time (ci_lab, to_lab, sample_app).

**Why**: Avoids CMake configure errors from referencing app targets not yet defined when tables
are compiled. Not CHERI-specific.

### `sample_defs/default_osconfig.cmake`

**Change type**: environmental (NOT CHERI).

**What**: Enabled `OSAL_CONFIG_DEBUG_PERMISSIVE_MODE`.

**Why**: OSAL requests SCHED_FIFO, which the unprivileged container host does not permit; permissive
mode lets OSAL initialize so the native T2/T3 tiers can run. Does not alter any assertion.

### `sample_defs/tables/sch_lab_table.c`, `sample_defs/tables/to_lab_sub.c`

**Change type**: table-build simplification.

**What**: Reduced to core cFE + lab-app scheduler entries / telemetry subscriptions; removed
includes for app-specific MID headers unavailable at table-compile time.

**Why**: Those headers reference definitions not present during the table build. Not CHERI-specific.

### `osal/src/os/posix/inc/os-impl-queues.h`

**Change type**: AP05/AP20 — data-structure change.

**What**: The per-queue record was changed from a POSIX `mqd_t id` to an in-process ring buffer:
pthread mutex + one condvar + a `sizeof(void *)`-rounded slot stride over 16-byte-aligned malloc'd
storage, plus head/tail/count bookkeeping.

**Why**: A message-queue that ships a `CFE_SB_BufferD_t*` must preserve the pointer's capability
(tag+bounds+perms). A kernel mqueue strips the tag; an in-process ring buffer copied with
tag-preserving `memcpy` into capability-aligned slots does not.

### `osal/src/os/posix/src/os-impl-queues.c`

**Change type**: AP05/AP20 — backend replacement.

**What**: Replaced `mq_open`/`mq_timedsend`/`mq_receive`/`mq_close` with the in-process ring-buffer
implementation, preserving exact OSAL return semantics (FULL / EMPTY / PEND / TIMEOUT / CHECK) and
the single-computed CLOCK_REALTIME deadline for timed waits.

**Why**: cFS tasks are threads in one process, so the queue never needs to cross a process
boundary. Keeping the transfer in-process is the only way the full buffer capability survives
put→get. Runtime-proven end-to-end by T3 SBSendRecv (a `CFE_SB_BufferD_t*` shipped through the
queue and back with 0 CHERI faults).

### `osal/src/os/posix/src/os-impl-tasks.c`

**Change type**: AP14 — stack sizing.

**What**: In the OSAL allocate path (`OS_Posix_InternalTaskCreate_Impl`), purecap thread stacks are
scaled 2x and floored at 64 KB.

**Why**: On purecap the on-stack capability spills and musl `printf_core`'s buffers make frames
larger; a 4 KB worker stack overran its CSP bounds → CHERIBNDERR (0xc). Scaling also resolved the
cycle-1 timer/sem-family teardown SIGSEGVs. Guarded so conventional builds are unaffected.

### `osal/src/os/vxworks/src/os-impl-tasks.c`

**Change type**: AP01 — pointer-to-integer cast (pointer-width fix).

**What**: In `OS_TaskCreate_Impl`, the `userstackbase`/`actualstackbase` locals were retyped
`unsigned long` → `cpuaddr`, AND the two casts that populate `userstackbase` were fixed:
`userstackbase = (unsigned long)task->stack_pointer` and
`userstackbase = (unsigned long)lrec->heap_block` (the allocate path, ~line 245) → `(cpuaddr)`.

**Why**: These hold stack-base addresses derived from pointers; `unsigned long` is 8 bytes and
cannot hold a 128-bit capability address, so `(unsigned long)<pointer>` truncates the capability
and destroys its tag/bounds. `cpuaddr` is `uintptr_t` on purecap. **Note**: the two cast fixes
were a *from-scratch-only* failure. An earlier incremental build had the file already partly
edited, so the prior recipe's patch captured only the declaration change and MISSED the
`(cpuaddr)lrec->heap_block` cast; a clean `docker build` of the recipe then failed to compile at
`osal/src/os/vxworks/src/os-impl-tasks.c:245` (int→pointer cast). The regenerated patch now
captures all three hunks so the recipe builds clean from scratch.

### `osal/src/unit-test-coverage/portable/src/coveragetest-no-condvar.c`, `coveragetest-no-loader.c`, `coveragetest-no-shell.c`

**Change type**: AP01 — pointer provenance in tests.

**What**: Replaced the integer-typed `UT_INDEX_0` macro with `NULL` where a
`const OS_object_token_t *` is expected.

**Why**: Passing an integer where a pointer is expected fabricates an untagged capability on
purecap.

### `osal/src/unit-test-coverage/ut-stubs/src/libc-stdlib-stubs.c`

**Change type**: AP12/AP36 — alignment + descriptor sizing.

**What**: Manual bitmask alignment → `__builtin_align_up((void *)PoolStart, MPOOL_ALIGN)`; and
`MPOOL_ALIGN` bumped to 32 under purecap with a compile-time `sizeof(MPOOL_REC) <= MPOOL_ALIGN`
guard.

**Why**: Bitwise-AND on a `cpuaddr` (a capability) destroys the tag; the builtin preserves
provenance. `struct MPOOL_REC` grows to 24 bytes when `cpuaddr` is 16 bytes, so the inline
per-block header overlapped the payload at the old 16-byte alignment — bumping the alignment
restores separation.

### `osal/ut_assert/inc/utstubs.h`

**Change type**: AP01 — return-type width.

**What**: `UT_IntReturn_t` changed from `ptrdiff_t` to `intptr_t` (capability-carrying under
purecap).

**Why**: Tests configure a pointer return via `UT_SetDefaultReturnValue((UT_IntReturn_t)ptr)`; the
type must round-trip a full capability, not just an address.

### `osal/ut_assert/src/utstubs.c`

**Change type**: AP01 — capability-width store/load.

**What**: Added capability-width INTEGER store/load cases in `UT_StoreRetval`/`UT_LoadRetval`.

**Why**: Fixed CHERITAG (0xa) NULL-derefs in `coverage-cf-cf_cfdp` (cf_cfdp.c:2072) and
`coverage-pspmod-eeprom_mmap_file` where a configured pointer-return had been truncated.

### `cfe/modules/es/config/default_cfe_es_memaddress.h`

**Change type**: AP01/AP34 — address-type width.

**What**: `CFE_ES_MemAddress_t` changed from `uint64` to `uintptr_t` under purecap (the macros
already cast via `cpuaddr`, so they preserve the cap).

**Why**: An 8-byte field truncates a 16-byte capability. Fixed CHERITAG (0xa) in
`coverage-hk-hk_utils` (hk_utils.c:80) and `coverage-mm-mm_dump` (mm_dump.c:156).

### `cfe/modules/es/fsw/inc/cfe_es_internal_cfg.h`

**Change type**: AP12/AP36/AP37 — alignment config.

**What**: `DEFAULT_CFE_PLATFORM_ES_MEMPOOL_ALIGN_SIZE_MIN` → 16 under purecap.

**Why**: Pool payloads that hold capabilities must be at least 16-byte aligned.

### `cfe/modules/es/fsw/src/cfe_es_generic_pool.c`

**Change type**: AP12 — layering correction.

**What**: The over-broad 16-byte floor was removed from the generic-pool primitive; the capability
floor lives only in the caller whose payloads hold caps.

**Why**: Flooring in the primitive broke `TestGenericPool`'s packed-layout assertions. Moving the
floor to `CFE_ES_PoolCreateEx_WithAlignment` fixes the real consumer path without touching the
test. Runtime-proven by T1 coverage-es-ALL (real GenPool carve).

### `cfe/modules/es/fsw/src/cfe_es_mempool.c`

**Change type**: AP12/AP36 — alignment clamp.

**What**: Clamp the pool `Alignment` floor to `sizeof(void *)` under purecap.

**Why**: Guards against a `sample_defs` override lowering alignment below capability width.

### `cfe/modules/core_api/ut-stubs/src/cfe_es_handlers.c`

**Change type**: AP12 — alignment + provenance in stubs.

**What**: Replaced the null-pointer-deref alignment-mask computation with `offsetof`, changed
`BufAddrStart`/`BufAddrEnd` from `cpuaddr` to `void *`, and used `__builtin_align_up()`.

**Why**: `(cpuaddr)&((struct UT_AlignTest *)0)->Align` fabricates an invalid capability from NULL;
`offsetof` + pointer-based alignment preserve provenance.

### `cfe/modules/tbl/ut-coverage/tbl_UT.c`

**Change type**: AP01 — cast provenance.

**What**: `(CFE_TBL_CallbackFuncPtr_t)((unsigned long)&fn)` → `(CFE_TBL_CallbackFuncPtr_t)(void
*)&fn`.

**Why**: The intermediate `unsigned long` (8 bytes) truncates the 16-byte function-pointer
capability; the `(void *)` intermediate preserves it.

### `cfe/modules/cfe_testcase/src/tbl_content_access_test.c`

**Change type**: AP76 (NEW) — caller storage width.

**What**: In `TestGetReleaseAddresses`, the backing array element type was changed from
`CFE_TEST_TestTable_t` (8 bytes) to `void*` (capability-sized).

**Why**: `CFE_TBL_GetAddresses` writes a table ADDRESS (`void*`, 16 bytes on purecap) via
`*TblPtrs[i]`; an 8-byte element overran → CHERIBNDERR (0xc). The cFE API is correct — only the
harness's storage type assumed `sizeof(void*)==8`. No assertion changed.

### `psp/fsw/pc-linux/src/cfe_psp_memory.c`

**Change type**: AP75 (NEW) — reading sealed `.text` as data.

**What**: `CFE_PSP_GetCFETextSegmentInfo` now derives a LOAD-permitted DATA capability over
`[_init,_fini)` from PCC (`__builtin_cheri_program_counter_get` + `address_set` + `bounds_set`),
with a tag-check fallback to the existing PSP-unavailable path (checksum `0xFFFF`). Guarded under
`__CHERI_PURE_CAPABILITY__`.

**Why**: `CODE_START_ADDR = (cpuaddr)&_init` is a sealed code-sentry capability; the CFE-core CRC
(`CFE_ES_CalculateCRC`, faulting at cfe_es_task.c:405) read it as data → CHERISEAL (0xb).
`ddc_get`/`global_data_get` do not span `.text` (global-data yields an untagged cap → CHERITAG).
Runtime-proven: T3 now boots through `CFE_ES_TaskInit` into the functional suite.

### `psp/fsw/pc-linux/src/cfe_psp_exception.c`

**Change type**: musl compatibility.

**What**: Guarded `<execinfo.h>` / `backtrace()` under `#ifdef __GLIBC__`; the `#else` branch uses
the base struct size and prints a diagnostic.

**Why**: musl (the purecap sysroot libc) provides neither.

### `psp/unit-test-coverage/ut-stubs/src/PCS_stdlib_handlers.c`

**Change type**: AP12/AP36 — same alignment/descriptor fix as `libc-stdlib-stubs.c`.

**What**: Bitmask alignment → `__builtin_align_up()`; `MPOOL_ALIGN` → 32 under purecap with the
`sizeof(MPOOL_REC) <= MPOOL_ALIGN` guard.

**Why**: Preserve provenance and stop the inline descriptor overlapping the payload. Fixed
`coverage-vxworks-tasks` ("heap corruption detected") and `coverage-ut-pc-rtems`.

### `psp/unit-test-coverage/ut-stubs/override_inc/rtems/score/todimpl.h`

**Change type**: pre-existing typo fix.

**What**: `OVERRIDE_TOOIMPL_H` → `OVERRIDE_TODIMPL_H`.

**Why**: Header-guard typo unrelated to CHERI; corrected to build the stub.

### `apps/cf/fsw/src/cf_clist.h`

**Change type**: AP01 — `container_of` provenance.

**What**: Removed the `(char *)` cast around `offsetof(type, member)` in `container_of`.

**Why**: `offsetof` returns `size_t`; subtracting it from a `char *` gives a valid derived pointer,
but the extra `(char *)`-of-the-offset introduced a pointer-from-integer conversion CHERI flags.

### `apps/cf/fsw/src/cf_codec.c`

**Change type**: warning fix.

**What**: Marked `CF_Codec_Store_uint64`/`CF_Codec_Load_uint64` `__attribute__((unused))`.

**Why**: Uncalled static inlines trip `-Wunused-function` when CFDP uses 32-bit IDs. No CHERI
semantics involved.

### `apps/cf/unit-test/cf_utils_tests.c`

**Change type**: pre-existing type-mismatch fix.

**What**: `CF_QueueIdx_HIST` → `CF_Direction_RX` in the `CF_WriteHistoryQueueDataToFile` call.

**Why**: The function expects `CF_Direction_t`; stricter purecap type checking exposed the latent
bug.

### `apps/cs/fsw/src/cs_table_processing.c`

**Change type**: warning fix.

**What**: Removed redundant parentheses in `if ((Result == CFE_TBL_INFO_UPDATED))`.

**Why**: Clang `-Wparentheses-equality`. Not CHERI-specific.

### `apps/sbn/CMakeLists.txt`, `apps/sbn/modules/filter/remap/CMakeLists.txt`, `apps/sbn/modules/protocol/udp/CMakeLists.txt`

**Change type**: CMake compatibility.

**What**: `cmake_minimum_required(VERSION 2.6.4)` → `VERSION 3.5`.

**Why**: The cFS top-level requires modern CMake; the 2.6-era minimum triggers CMP0000 policy
noise and is rejected by CMake ≥ 4. Not CHERI-specific.

## Disabled Features

- None. All 17 apps are built. The kernel POSIX mqueue backend is **replaced** (not disabled) by an
  in-process ring buffer with identical OSAL semantics.

## Known Limitations

- **Cross-boundary IPC**: the AP05 ring-buffer queue is correct precisely because cFS tasks are
  threads in one process. A multi-process cFS deployment would need an offset-courier / relptr
  scheme (AP20/AP40) instead — pointers cannot be shipped through a real kernel queue on purecap.
- **AP40/AP58 (SysV shm)**: cleared by T3 runtime evidence (regions store offsets/bytes, not
  capabilities) — no source change. A future change that stored a capability into those regions
  would fault (CHERIPERM); keep them offset-only.
- **OSAL permissive mode** is enabled to run on an unprivileged host; on real Morello flight
  hardware with SCHED_FIFO available it can be turned off. It does not affect any test assertion.
- **AP02** (`OS_VoidPtrValueWrapper_t` union) is CLOSED/benign: an integer id couriered through a
  never-dereferenced `void*` round-trips fine; no fix was required, so it is not listed in
  `project.yaml` `anti_patterns`.

## Build & Packaging (port recipe)

These are changes to the port *recipe* files (not to upstream cFS source in `cherilinux.patch`).

### `Dockerfile` — standard port layout

Rewritten to the `projects/EXAMPLE/Dockerfile` layout so CI can validate it:
`ARG CHERI_LINUX_IMAGE=cheri-linux:latest` + `FROM ${CHERI_LINUX_IMAGE}` (so validation selects the
base, including the opt-in LLVM-1.9 base), the upstream clone pinned via `ARG UPSTREAM_REPO` /
`ARG UPSTREAM_REF` (= `97dbe0ed…`, unchanged), a `/morello/bin/morello_elf … | grep -q
EF_AARCH64_CHERI_PURECAP` check of the built `core-cpu1`, and `COPY test.sh /tmp/test.sh` at the
end with **no test run during the build** (validation runs `docker run --network=host <img> bash
/tmp/test.sh` afterwards). The actual build is unchanged: same recursive-submodule clone, same
sectioned `apply-patch.sh`, same `build.sh`, same `build-morello-purecap` build dir. `test.sh` uses
`/build/cfs` when run with no argument **and its build tree exists** (it still accepts an explicit
`$1`); with no argument and no build tree it now **fails loudly** (exit 2) rather than falling back
to `$PWD`, so it can never silently test the wrong directory. It prints a one-line `SUMMARY:
executed=… failed=… cheri_faults=…` with the total test count and exits 0 only on all-pass with
zero CHERI faults.

### `-Wno-strict-prototypes` on the purecap build (Morello LLVM 1.9 / clang 15)

**Change type**: toolchain compatibility (clang 15). **Where**: `build.sh` appends it, after
`apply-patch.sh` and before configure, to the **end of the top-level
`sample_defs/global_build_options.cmake`** (the active sample_defs: `build.sh` passes
`-DSAMPLE_DEFS="${SRCDIR}/sample_defs"`; `cfe/cmake/sample_defs/*` are only default templates).
*Not* in `cherilinux.patch`, so the patch's CHERI changes are untouched.

**What**: `build.sh` appends, guarded to Clang (so the gcc host stage is untouched):
```cmake
if(CMAKE_C_COMPILER_ID MATCHES "Clang")
  add_compile_options($<$<COMPILE_LANGUAGE:C>:-Wno-strict-prototypes>)
endif()
```

**Why**: clang 15 (LLVM 1.9) makes cFS's own `-Wstrict-prototypes` fire under `-Werror` on an
old-style empty-parameter declarator (`osal/src/unit-tests/osfile-test/ut_osfile_test.c:73`);
clang 14 (LLVM 1.8) does not.

**Why *this* file (C1's bug fixed)**: C1 appended the flag to
`sample_defs/toolchain-morello-purecap.cmake`. But cFS adds `-Wstrict-prototypes` with
`add_compile_options` in `sample_defs/global_build_options.cmake` (observed at `:41` in the built
1.8 image), which the mission build `include()`s **after** the toolchain file is read. CMake
appends compile options in processing order, so the toolchain-file flag landed **before** cFS's and
lost — the failing target's `flags.make` showed `-Wno-strict-prototypes -Wstrict-prototypes
-Werror`. Appending to the **end of `global_build_options.cmake`**, after cFS's own line, makes
ours the later `add_compile_options` → later in `COMPILE_OPTIONS` → the later flag wins. Modelled
and confirmed with a standalone CMake repro (toolchain-file placement reproduces the wrong order;
end-of-included-file placement reproduces the right order).

`-Wno-strict-prototypes` is understood by both clang 14 and 15, so the recipe builds on **both**
LLVM 1.8 and 1.9 bases; the Clang guard keeps it off the Stage-1 gcc host compile. This is a
C-standards compat flag, **not** a CHERI-warning suppression — `build.sh`'s `-Wno-cheri*` integrity
check is unaffected and still bites. The compile-line order is confirmed by the human's build
(`osal_file_UT` `flags.make`), not on this host.
