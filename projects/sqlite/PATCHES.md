# SQLite 3.53.2 -- CHERI Purecap Patch Documentation

Human-readable record of every change in `cherilinux.patch`, keyed to anti-pattern IDs from the
[CHERI Porting Guide](../../guide/src/ap-table.md).

**Project**: sqlite 3.53.2
**Total files changed**: 14 (13 under `src/` + `ext/misc/spellfix.c`)
**Lines added/removed**: +272 / -26
**Patch file**: `cherilinux.patch`

The 3 baseline files (`src/mem1.c`, `src/sqliteInt.h`, `src/vdbeInt.h`) carry the compile-time
alignment/type-width fixes documented first below; the remaining 11 files are the Phase 5 runtime
test-harness CHERI fixes documented under "Test-harness CHERI fixes". The purecap Tcl 8.6 subtree
fixes (TCL_ALIGN, initTosPtr) are NOT in this patch — they live inline in `build.sh`.

## Core CHERI problems

SQLite's internal memory allocators and VDBE engine assume 8-byte alignment throughout. On CHERI
purecap, pointers are 128-bit capabilities requiring 16-byte natural alignment. Three interrelated
issues surface at runtime:

1. **Alignment macros (`ROUND8`, `ROUNDDOWN8`, `EIGHT_BYTE_ALIGNMENT`)** round to 8 bytes. When
   SQLite sub-allocates structs containing pointers from its own memory pools, 8-byte alignment
   misplaces capabilities, causing CHERITAG faults or silent tag stripping.

2. **The `uptr` typedef** defaults to `u64` (8 bytes) when `HAVE_STDINT_H` is not defined.  On
   CHERI, `u64` cannot hold a 16-byte capability, truncating pointer values.

3. **The default memory allocator (`mem1.c`)** prepends an 8-byte `sqlite3_int64` header to
   every allocation and advances the pointer by `sizeof(sqlite3_int64)`. This destroys
   16-byte alignment from the underlying `malloc()`, causing all sub-allocated pointers to land
   at misaligned addresses.

4. **The `SZ_VDBECURSOR` macro** computes the allocation size for `VdbeCursor` objects. The
   original expression applies `ROUND8` only to the `offsetof` component, but the total
   (including the `u64` array) may not be a multiple of 16, causing `BtCursor` objects placed
   immediately after the `VdbeCursor` to be misaligned.

---

## `src/sqliteInt.h` -- `uptr` typedef

**What:** Added an `#elif defined(__CHERI_PURE_CAPABILITY__)` branch that typedefs `uptr` as
`uintptr_t` (16 bytes on purecap), matching the existing `HAVE_STDINT_H` branch.

**Why:** **AP01** -- the fallback `typedef u64 uptr` is only 8 bytes, which cannot hold a CHERI
capability. Any pointer stored in or derived through a `uptr` value would be truncated, destroying
the capability tag. Using `uintptr_t` preserves the full 16-byte capability including tag, bounds,
and permissions.

```c
// before (fallback path when HAVE_STDINT_H is not defined)
#else
  typedef u64 uptr;
#endif

// after
#elif defined(__CHERI_PURE_CAPABILITY__)
  typedef uintptr_t uptr;
#elif SQLITE_PTRSIZE==4
  typedef u32 uptr;
#else
  typedef u64 uptr;
#endif
```

---

## `src/sqliteInt.h` -- `ROUND8` / `ROUNDDOWN8` / `ROUND8P` alignment macros

**What:** Under `__CHERI_PURE_CAPABILITY__`, `ROUND8(x)` rounds up to the nearest 16 bytes
(`(((x)+15)&~15)`), `ROUNDDOWN8(x)` rounds down to 16, and `ROUND8P(x)` also rounds to 16.
The non-purecap definitions are preserved in an `#else` branch.

**Why:** **AP12** -- SQLite uses `ROUND8` pervasively to align sub-allocations within its memory
pools (lookaside, VDBE operand space, btree cell space, pager scratch). At 8-byte granularity,
pointer-bearing structs land at addresses that are not 16-byte aligned, which on CHERI either
strips the capability tag silently (if the hardware allows misaligned capability loads) or faults
with CHERITAG (si_code 0xa). Rounding to 16 ensures every sub-allocated struct is
capability-aligned.

```c
// before
#define ROUND8(x)     (((x)+7)&~7)
#define ROUNDDOWN8(x) ((x)&~7)

// after (under __CHERI_PURE_CAPABILITY__)
#define ROUND8(x)     (((x)+15)&~15)
#define ROUNDDOWN8(x)  ((x)&~15)
```

---

## `src/sqliteInt.h` -- `EIGHT_BYTE_ALIGNMENT` macro

**What:** Added an `#elif defined(__CHERI_PURE_CAPABILITY__)` branch that checks 16-byte alignment
(`&15`) instead of 8-byte (`&7`).

**Why:** **AP12** -- this macro is used in `assert()` statements throughout SQLite to verify that
pointers returned from sub-allocators meet alignment requirements. Without the 16-byte check,
assertions would pass for 8-byte-but-not-16-byte-aligned pointers, hiding alignment bugs that
cause silent capability corruption at runtime.

```c
// before
#define EIGHT_BYTE_ALIGNMENT(X)   ((((uptr)(X) - (uptr)0)&7)==0)

// after (under __CHERI_PURE_CAPABILITY__)
#define EIGHT_BYTE_ALIGNMENT(X)   ((((uptr)(X) - (uptr)0)&15)==0)
```

---

## `src/mem1.c` -- allocator header sizing

**What:** Introduced `SQLITE_MEM_HDR_SZ` (16 under purecap, 8 otherwise). All `nByte+8` and
`p++`/`p--` pointer arithmetic in `sqlite3MemMalloc`, `sqlite3MemFree`, `sqlite3MemSize`, and
`sqlite3MemRealloc` now uses `SQLITE_MEM_HDR_SZ` and explicit byte-offset arithmetic
(`(char*)p + SQLITE_MEM_HDR_SZ`) instead of `sqlite3_int64*` pointer increment.

**Why:** **AP36** -- the original code prepends an 8-byte header (storing the allocation size)
and advances the pointer by one `sqlite3_int64` element. On CHERI purecap, `malloc()` returns
16-byte-aligned pointers, but advancing by 8 bytes yields a pointer at offset 8 -- not 16-byte
aligned. Any capability stored in the returned allocation would be misaligned. Using a 16-byte
header preserves the alignment from `malloc()`. The explicit `(char*)` arithmetic avoids
dependence on `sizeof(sqlite3_int64)` for the offset calculation.

```c
// before
p = SQLITE_MALLOC( nByte+8 );
if( p ){ p[0] = nByte; p++; }

// after
p = SQLITE_MALLOC( nByte+SQLITE_MEM_HDR_SZ );
if( p ){ p[0] = nByte; p = (sqlite3_int64*)((char*)p + SQLITE_MEM_HDR_SZ); }
```

---

## `src/vdbeInt.h` -- `SZ_VDBECURSOR` macro

**What:** Wrapped the entire `SZ_VDBECURSOR` expression in an outer `ROUND8()` call so the
total allocation size (not just the `offsetof` component) is rounded to the alignment boundary.

**Why:** **AP37** -- `SZ_VDBECURSOR(N)` computes the byte size for a `VdbeCursor` allocation.
`BtCursor` objects are placed immediately after the `VdbeCursor` in the same memory block.
The original expression rounds only `offsetof(VdbeCursor,aType)` up to 8, then adds
`(N+1)*sizeof(u64)`. On purecap, the total may not be a multiple of 16, causing the subsequent
`BtCursor` (which contains pointers) to be placed at a misaligned address. The outer `ROUND8()`
ensures the full `VdbeCursor` allocation is 16-byte-aligned, so `BtCursor` starts at a
capability-safe boundary.

```c
// before
#define SZ_VDBECURSOR(N) \
    (ROUND8(offsetof(VdbeCursor,aType)) + ((N)+1)*sizeof(u64))

// after
#define SZ_VDBECURSOR(N) \
    ROUND8(ROUND8(offsetof(VdbeCursor,aType)) + ((N)+1)*sizeof(u64))
```

---

_3 baseline files changed. All fixes address root-cause alignment, type-width, or allocator-header
issues; no warnings suppressed, no tests weakened._

---

## Test-harness CHERI fixes (Phase 5 runtime)

The real test target is `testfixture` (links libtcl + ~50 `src/test*.c`). Running the upstream
TCL/C suite under a whole-suite strace CHERI-fault gate surfaced runtime faults the clean compile
did not. All fixes are guarded with `#ifdef __CHERI_PURE_CAPABILITY__`; none suppress a warning or
weaken a test. Verified on the production -O2 build.

### AP59 — `src/printf.c` etPOINTER `%p` width
`flag_long` is false on purecap (sizeof(char*)==16 != 8), so a `%p` capability arg was consumed as
a 4-byte `unsigned int` (wrong address + vararg desync). Added a purecap etPOINTER branch fetching
the pointer with `va_arg(ap, void*)`.

### AP16 — `src/build.c` `sqlite3NestedParse` save buffer
The capability-bearing `PARSE_TAIL` is saved/restored through a `char[]` buffer; memcpy clears tags
unless the buffer is 16-aligned. Aligned the save buffer to 16 under purecap.

### AP01 — `src/test_syscall.c` `ts_mremap`
`va_arg` read a 5th (capability) argument even when `MREMAP_FIXED` was absent. Guarded the `va_arg`
on the flag (fixes `mmap2.test`).

### AP37 — `ext/misc/spellfix.c` `editDist3Core`
`a2[]` (holding cap-bearing `apIns`) was carved at a sub-16 offset after an `int m[]` on an
under-aligned `stackSpace`. 16-aligned the carve (fixes `spellfix*.test`).

### AP81 — provenance registry (the dominant harness hazard)
On the null-DDC Morello/musl target a pointer cannot be rebuilt from a bare integer address. The
harness round-trips object pointers through `"%p"` text. A per-process registry
(`sqlite3TestRegisterPtr` / `sqlite3TestLookupPtr`, `src/test1.c`) maps each live pointer's address
to its full capability: producers register at stringify time, consumers recover the tagged
capability at parse time. Producers hooked: `src/test1.c` (`sqlite3TestMakePointerStr`,
`get_sqlite_pointer`, the 4 `*array_addr` fns), `src/test2.c` (Pager*/DbPage*), `src/test3.c`
(Btree*/BtCursor* — `btree_from_db` etc.; this was the `crash8.test` crash: a child `testfixture`
recovered an untagged `pBt` in `btree_set_cache_size`), `src/test_blob.c`, `src/test_mutex.c`,
`src/test_quota.c`, `src/test_malloc.c`. Two refinements this cycle:
- **Interior pointers**: `sqlite3TestLookupPtr` now falls back to a bounds-**containment** scan and
  re-derives the interior pointer via `cheri_address_set` from the registered base capability
  (preserves tag/provenance/bounds). Fixes `tabfunc01-722`, which forms `[expr {$PTR2+16}]`
  (`&p[2]` of an `int64array_addr` allocation).
- **Uppercase hex**: `src/test_malloc.c` `hexToInt` now accepts `A-F`. `pointerToText` emits the
  address via `"%p"` (SQLite renders uppercase); the lowercase-only parser rejected every pointer,
  so `sqlite3_free` failed and the un-freed allocation corrupted the memory-accounting counters
  (the `memsubsys2.test` cascade: 13 failures → 0).

Measured on the production -O2 build: `crash8` 0/46, `tabfunc01` 0/229, `memsubsys2` 0/26, all 0
CHERI faults.

---

## Test-exit gate: the XFAIL (expected-failure) pattern

CI's authoritative gate (`scripts/ci/validate_port.sh`) records `test=passed` **only when
`docker run ... bash /tmp/test.sh` EXITS 0** — it does *not* parse `CHERI_FAULTS`. The port is
CHERI-clean (0 faults), but the purecap suite has a small set of **oracle-proven NON-CHERI**
failures (fail purecap+musl, PASS the native same-ref oracle). A bare `ERR_SUM>0 -> exit 1` would
therefore make a fully CHERI-clean port block CI forever. `test.sh` adopts the **XFAIL** pattern
(postgres precedent): it tolerates *only* an explicit, documented set of expected-failure FILES and
nothing else.

**How a FILE is judged failed.** `tester.tcl`'s `finish_test` ends every file with
`exit [expr {$nErr>0}]`, so the per-file exit code is authoritative: `rc==0` = passed (or skipped
cleanly — e.g. the Windows-only `win32*` files, and `alias`/`qrf04`, exit 0 with no summary);
`rc==1` = test failures; `rc==128+signo` (e.g. 139) = crash; `rc==124/137` = timeout/vmem
(resource-limited). `test.sh` records `<rc> <basename>` per file and treats `rc != 0` as
failed/crashed/resource-limited.

**The gate** (all three independent):
1. **CHERI fault gate (HARD, unchanged):** any `si_code` 0xa–0xd or `BUS_ADRALN` anywhere in the
   whole-suite strace → `exit 1`. This runs first and is never relaxed; a CHERI fault inside an
   XFAIL file still fails.
2. **Functional-failure gate (new):** the SET of failed files must be a **SUBSET** of the XFAIL
   set. Any failed file NOT in the set → `exit 1`, naming it (a real/unexpected regression). SUBSET
   (not equality) because `exprfault2`/`intckfault` are nondeterministic; an XFAIL file that
   unexpectedly PASSES only **WARNs**.
3. **Hollow-harness guard (unchanged):** `TOT_SUM <= 0` → `exit 1`. `CHERI_PIT_TESTS: PASS/TOT`
   keeps reporting the REAL counts from testfixture's own summaries — the XFAIL gate never fudges
   them.

**XFAIL FILE set** (`XFAIL_FILES` in `test.sh`, basenames with `.test` stripped) — each
oracle-proven NON-CHERI:

| File | Suite | Why it fails purecap but PASSES native (non-CHERI) |
|------|-------|----------------------------------------------------|
| `dbstatus` | veryquick+full | purecap 16-byte-pointer **memory-accounting** divergence (e.g. 4568→5552 bytes); test hardcodes 8-byte-pointer constants. |
| `memsubsys1` | veryquick+full | purecap 16-byte-pointer **lookaside-slot accounting** divergence. |
| `zipfile` | veryquick+full | musl-vs-glibc **error-message** text diff (e.g. "error in fread()" vs "cannot open file"). |
| `exprfault2` | full | purecap **allocation-footprint OOM** divergence at the final malloc-injection boundary (`nfail=0`); **nondeterministic** — may pass some runs. |
| `intckfault` | full | same purecap allocation-footprint OOM divergence; **nondeterministic**. |
| `capi3c` | veryquick+full | `capi3c-3.6.1-misuse` is a deliberate **double-close use-after-free**; on purecap+musl the freed page is EAGERLY UNMAPPED so the read faults `SEGV_MAPERR` — **not** a CHERI si_code (not 0xa–0xd), so `CHERI_FAULTS` stays 0. The ~25 pre-crash subtests pass; the file then crashes with no summary (rc=139). PASSES native (glibc lazy-unmap). Not fixable without faking / changing core `close()` behavior. |

**XFAIL is DISTINCT from the `QUICKTEST_OMIT` deselections below.** XFAIL files are **run** like
every other file; their failure is merely *tolerated and documented*. `QUICKTEST_OMIT=wal64k,mmap1`
files are **not run at all** (a don't-run deselection, for a musl allocator CHERI fault we cannot
fix from SQLite source). Both are enumerated and justified; neither hides a CHERI fault — the hard
CHERI gate is independent of both.

> Adding to `XFAIL_FILES` requires an entry in the table above WITH its oracle justification. Never
> add blindly: a failure that is not oracle-proven non-CHERI is a bug to fix, not to tolerate.

---

## Deselections (`test.sh` `QUICKTEST_OMIT=wal64k,mmap1`)

Both are **BLOCKED-ON-MUSL**, oracle-confirmed (both pass the native same-ref non-purecap oracle),
documented here per policy. Neither is a SQLite bug and neither is editable from SQLite source.

| File | Fault | Evidence |
|------|-------|----------|
| `wal64k.test` | 1× CHERIPERM (si_code 0xd) | gdb: `alloc_slot` ← `malloc_aligned` **inside** `/lib/ld-musl-aarch64_purecap.so.1`, reached from an ordinary `sqlite3Malloc(nByte+16)` ← `sqlite3WhereBegin`. `SQLITE_MALLOC == malloc` (plain, no large alignment). Triggered by the test's artificial `test_syscall pagesize 65536`. |
| `mmap1.test` | 2× CHERIPERM (si_code 0xd) | gdb: identical musl `alloc_slot`/`malloc_aligned` fault, reached from a plain malloc in `pcache1InitBulk`. |

This is a musl **mallocng** purecap allocator defect (same family as the redis "mallocng churn"
precedent). It should be reported upstream to the Morello musl port. The two files are small,
specialized edge-case suites; omitting them is proportionate (unlike the scattered pre-existing
failures below, which are left in the suite).

## Resource bounds (test.sh — 4-CPU / 15-GiB / no-swap hardware)

The `full`/`all` suites add malloc/ioerr/fault/bigfile/crash/speed tests that allocate
aggressively or run away; on a swapless box a single runaway could OOM the whole machine. `test.sh`
runs the suite **resource-bounded** — this is resource *bounding* (the same tests, run
serially/niced/capped), NOT scope reduction:

- **Strictly serial**: exactly one `testfixture` at a time (the per-file loop never backgrounds a
  file; the purecap run and the native oracle run are never concurrent).
- **Per-process guards** wrapping every `testfixture` invocation: `nice -n 15 ionice -c3`, a
  virtual-address-space cap `ulimit -v` (default 10 GiB, `SQLITE_PERFILE_VMEM_KB`), a file-descriptor
  cap `ulimit -n 1024`, and a per-file wall-clock `timeout` (default 1800 s, `SQLITE_PERFILE_TIMEOUT`).
- **Recorded, never dropped**: a file killed by the timeout or the vmem cap is logged to
  `.testrun/resource-limited.txt`, reported in the summary, and surfaced via the gate exit.
- The native oracle build uses `make -j2` (not `-j$(nproc)`) and is built once and reused.

Two `full`-only failures were **resource/environment artifacts of the bounding, not CHERI**, and are
fixed by tuning the caps (both then pass purecap AND native — they are NOT deselected):

| File | Symptom | Root cause & resolution |
|------|---------|-------------------------|
| `bigsort.test` | `Error: out of memory` (1/3) under an initial 6-GiB `ulimit -v` | Self-documented *"causes thrashing... make sure the host has at least 8 GB available"* big-memory stress test; peaks ~7.5 GiB RSS. The 6-GiB cap starved it. The 10-GiB default cap accommodates it (still well below the 15-GiB OOM threshold, safe because the run is strictly serial; and bigsort self-skips when `free` total < 8 GB, so the cap can never itself OOM a smaller host). Then 0/3, 0 CHERI faults; native passes. |
| `misc7.test` | per-file `timeout` (>25 min, rc=124) | `misc7-6.*` deliberately exhausts file descriptors via `while 1 {open test.db}`; the container's `RLIMIT_NOFILE` is 1,048,576, so the loop opened ~1M fds. `ulimit -n 1024` (the traditional ceiling the test was written against) makes the exhaustion tests terminate as designed. Then 0/1248 in seconds, 0 CHERI faults; native passes. |

## `full`-suite verification (cycle 5) — ZERO CHERI faults

Ran `SQLITE_SUITE=full` (1451 files; the 2 documented musl files deselected → 1449) under the
per-file strace CHERI-fault gate, resource-bounded as above. Result: **0 CHERI faults** across
~1.01M test assertions. The residual functional failures are all oracle-confirmed non-CHERI; the two
NEW ones (beyond the veryquick residuals) are added below.

### NOT deselected — documented residual failures (oracle-confirmed non-CHERI)
- **NEW `full`-only purecap allocation-footprint divergence** (fail purecap, PASS native oracle),
  same family as the dbstatus/memsubsys1 accounting divergences: `exprfault2` (1/18908) and
  `intckfault` (1/19563). Both are OOM/fault-injection tests that fail ONLY at the FINAL
  malloc-injection boundary with `nfail=0` (no fault actually injected): the larger 16-byte-capability
  structures make the operation consume more memory, so purecap hits NOMEM / "out of memory" where
  native reaches the expected result (`exprfault2` is a fuzzer-generated deliberately-malformed query
  expecting `near ")": syntax error`; on purecap the enormous nested expression tree exhausts parse
  memory first). Native passes both (exprfault2 0/27966; intckfault 0 failures over 30195 iterations).
  Not CHERI pointer-safety bugs (0 faults), not fixable without faking; left in (omitting would drop
  ~38k passing tests). Document, do not edit.

- **Legitimate purecap 16-byte-pointer accounting divergence** (fail purecap, PASS native oracle):
  `dbstatus` (7/154, e.g. dbstatus-4.0.1 expects 4568 bytes, gets 5552 — bigger structures) and
  `memsubsys1` (5/25, lookaside slot sizes/counts). The values are CORRECT for purecap; the tests
  hardcode 8-byte-pointer constants. Not fixable without faking; left in (omitting would drop 167
  passing tests). Document, do not edit.
- **Running-as-root privilege artifacts** (~26: `readonly`, `delete-8.*`, `oserror`, `temptable-6.*`,
  `tkt3457`, `wal2-13.*`, `pager1.4.7.2`, `backup2-6`). These expect "readonly database" /
  "unable to open" errors that root bypasses; they fail the native oracle **identically**
  (`temptable` even prints "rerun this test as an unprivileged user"). Require non-root execution;
  scattered across large general files, so left in and documented.
- **musl error-message / env differences** (3: `pager1.4.8.1`, `extension01-1.6`, `zipfile-25.0`,
  e.g. musl "error in fread()" vs "cannot open file"). Fail the native oracle too; not CHERI.
