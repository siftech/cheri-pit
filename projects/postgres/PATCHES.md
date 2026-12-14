# postgres — CHERI Linux (Morello) Port Patches

**Project**: postgres (PostgreSQL 18, REL_18_4 — FULL pg_regress suite + client smoke)
**Total files changed**: 121
**Lines added/removed**: +4073 / -1412
**Patch file**: `cherilinux.patch`

## Summary

This port takes the PostgreSQL **backend/server** to CHERI purecap far enough to run the
**complete upstream regression suite**: all **231 tests** of `src/test/regress/parallel_schedule`,
in schedule order, against a REAL multiuser postmaster, with **ZERO CHERI faults** — no 0xa
CHERITAG, no 0xc CHERIBNDERR, no 0xd CHERIPERM, in any backend or auxiliary process, across the
whole session. Measured **229 ok / 2 not ok / 231** from a full `make distclean` rebuild plus a
FRESH `initdb`. Nothing is skipped, no test's scope is reduced, and **no expected-output (`.out`)
file is modified anywhere in this patch**.

The two residual failures are documented Known Limitations with stated mechanisms (see the section
at the end); `test.sh` asserts them as an explicit **named XFAIL set**, so a third test failing —
*or* one of the two starting to pass — fails the gate rather than being quietly absorbed.

This SUPERSEDES two earlier milestones reached at the **same** pinned ref (no upstream version
change): the boot milestone (initdb + `postgres --single`) and the multiuser milestone (33 stages
over a 19-test core-datatype subset). Both are now the floor, not the goal. It also SUPERSEDES the
client-only port: the same `make && make install` builds libpq + psql + all `src/bin` client tools,
and `test.sh` keeps the former client smoke gate (10 stages) after the server stages, so no
coverage is lost. `build.sh` purecap-verifies **25** installed artifacts.

The port arrived here in three pushes. The boot milestone established the mechanism; the multiuser
push added **8 frontier fixes** that opened the postmaster fork model, the AIO worker path, the
parallel-query DSM/DSA IPC, expanded-datum re-derivation and a TOAST pointer-arithmetic overshoot;
the full-suite push then closed the remaining tail via **10 root-cause fixes**, taking the goal
metric `(231 − passing) + faults` from **73 → 11 → 9 → 2**. The frontier was **tractable
throughout** — each fix drove a measured fault count strictly toward 0, so this was never the AP58
unbounded-tail ceiling.

**The single most valuable finding of this port is in the last push and is not a fault at all:**
`MAXALIGN` serves two unrelated jobs, and CHERI splits them. See "The full-pg_regress push" below —
that section is the one to read if you are porting another storage engine.

The dominant, systemic problem is **AP40 (capability stores into the shared-memory segment)**.
PostgreSQL's shared memory is a single `MAP_SHARED|MAP_ANONYMOUS` mmap. On Morello the kernel
returns that mapping **without the `StoreCap` permission**, because capability tag bits cannot be
coherently shared across `MAP_SHARED`. `projects/postgres/AP58-REPROBE.md` records the
exhaustive re-probe (SysV shmat, file-backed `MAP_SHARED` regular + tmpfs, `PROT_CAP_INVOKE`/
`PROT_MAX`, tagged-addr `prctl`, capability laundering) — **all fail to grant `StoreCap` on
cross-process-shareable memory**. AP58 is the hardware ceiling that motivates everything else:
because you cannot store a tagged capability into shmem, **every pointer-typed field that lives
in the shared segment must instead store an integer byte-offset from a segment base and re-derive
a real capability at access time** from the storing process's own full-permission mapping.

Beyond AP40, the port fixes the alignment/size assumptions that break once `sizeof(void*)==16`
and `MAXALIGN==16`: **AP42/AP12** (allocator and `MemoryChunk` 16-byte header), **AP49**
(underaligned `Datum` memcpy), **AP39** (by-value type width vs a 16-byte `Datum`), and
**AP02/AP50** (the `TYPEALIGN`/`MAXALIGN` macros doing capability-typed integer arithmetic).
Two patterns that do not yet have guide ids surfaced here and are proposed for Phase 8:
a **BUFFERDESC padding macro gated on `SIZEOF_VOID_P == 8`**, and the **runtime AIO
handle/iovec re-derivation** path.

## Design Decisions

- **Offset-from-base substrate, not per-site hacks.** Two new headers provide the reusable
  mechanism: `src/include/lib/sh_ptr.h` (a `sh_ptr` = `Size` byte-offset for plain `struct T *`
  shmem fields, `NULL` encoded as offset 0) and `src/include/lib/sh_ilist.h` (a shmem-relative
  variant of `ilist.h`'s intrusive `dlist`/`dclist`). Both encode `addr - ShmemBase + 1` and
  re-derive `base + off - 1` against the process-local full-permission shared-segment base.
- **The two alignment axes are SEPARATE, and this is the port's central design decision.**
  `MAXIMUM_ALIGNOF` = 16 (allocator / C-struct / shared-memory alignment — genuinely must hold a
  16-byte capability) is derived from `sizeof(void *)` in `configure.ac`. `TUPLE_ALIGNOF` = 8
  (heap/index tuple and page **layout** alignment — never holds a capability) is a new, distinct
  macro. **`ac_cv_alignof_double` is 8, its true purecap ABI value, and must NOT be inflated to 16
  to "force MAXALIGN"** — `ALIGNOF_DOUBLE` doubles as the storage alignment of every
  `TYPALIGN_DOUBLE` attribute, so inflating it desynchronises catalog tuple layout from the C
  structs `GETSTRUCT()` casts to. That single build-config line was the dominant root cause of ~55
  of the 71 baseline failures. Full reasoning below.
- **On-disk format is purecap-native and NOT interchangeable with a non-CHERI cluster.** A data
  directory must be created fresh with this build's `initdb`. (Page *items* remain 16-aligned, and
  `MAXIMUM_ALIGNOF` is 16, so the format still differs from upstream's even though tuple layout now
  matches byte-for-byte.)
- **All optional features disabled** (`--without-icu/readline/zlib/perl/python/tcl/llvm`), so the
  port has **no external purecap dependencies** and the Dockerfile runs no `infra/deps` scripts.
- **No `#ifdef` around whole functions and no warning suppression.** CHERI-specific code is gated
  narrowly on `__CHERI_PURE_CAPABILITY__` only where the ABI genuinely differs (e.g. the
  `TYPEALIGN`/`MAXALIGN` macros, `ExprEvalStep` size assert), matching upstream intent on all ABIs.

## Changed Files

Files are grouped by the anti-pattern they primarily address. Within a group the change is the
same in kind — convert a shmem-resident pointer/list field to an offset re-derived at access.

The three pushes are presented newest first: the full-pg_regress push, then the multiuser
frontiers, then the boot-milestone groups.

---

# The full-pg_regress push (10 root-cause fixes, goal metric 73 → 11 → 9 → 2)

This push was attacked **by fault class and root cause**, never test-by-test. Its most important
output is not a list of files, it is a *method* and a *finding*.

## Method: build a non-CHERI reference from the same pinned ref

Before triaging anything, a **pristine non-CHERI PostgreSQL was built from the same pinned ref**
(`git worktree` at `f5cc81719e6`, native `gcc 10 aarch64-linux-gnu`, glibc, `MAXIMUM_ALIGNOF=8`)
and run through the **identical** per-test harness in the **same container**: **231 ok / 0 not ok.**

That one measurement settled three things that had previously only been asserted:

1. **The harness is sound.** One `pg_regress --use-existing` invocation per test in
   `parallel_schedule` order against one persistent cluster reproduces upstream's expected output
   for all 231 tests — zero harness-artifact failures, measured rather than argued. (This mattered:
   a plain `make installcheck` scored **64/231** on the port purely from a **crash cascade** — one
   faulting backend makes the postmaster reset the cluster and every concurrent/subsequent test then
   fails on connection — while the true rate was **160/231**.)
2. **Zero environmental contribution.** Nothing about the container, its locales, or the
   `--without-icu/zlib/readline/perl/python/tcl/llvm` configure set costs a single test. (Honest
   caveat: the reference is glibc and the port is musl; but every failure below has a measured
   alignment/Datum-width cause and none has a libc signature.)
3. **Upstream genuinely depends on the plan shapes and the un-`ORDER BY`'d row orders** the port was
   getting wrong. They are deterministic on this machine, so "row order is unspecified" was **not**
   an acceptable answer for `opr_sanity` / `merge` — those were real, port-visible behaviour changes.

The reference build is also the only ground truth for **page counts**, and that is what cracked the
case. **Recommendation for any future storage-engine port: build the reference first.** It converts
"probably environmental" arguments into measurements.

## Root cause 1 — `ac_cv_alignof_double=16` was a silent wrong-answer bug (55 of 71 failures)

This port's own *prior* recipe forced `MAXIMUM_ALIGNOF=16` by setting `ac_cv_alignof_double=16` at
configure time. That is wrong, and it was the single dominant root cause of the baseline failures.

`ALIGNOF_DOUBLE` is not only "the alignment of `double`": it is what `DOUBLEALIGN()` — hence **every
`TYPALIGN_DOUBLE` tuple attribute** — uses. Claiming 16 while the purecap C ABI aligns
`double`/`int64` to 8 desynchronises the tuple layout of every catalog with an `int64`/`float8`
column from the C struct that `GETSTRUCT()` casts the tuple to. Upstream documents exactly this
hazard, verbatim, at `configure.ac:2011`:

> We require 'double' to have the strictest alignment among the basic types, because otherwise the
> C ABI might impose 8-byte alignment on some of the other C types that correspond to
> TYPALIGN_DOUBLE SQL types. That could cause a mismatch between the tuple layout and the C struct
> layout of a catalog tuple.

**There is no fault and no error** — just wrong data. It was diagnosed from
`CREATE TABLE t(id serial)` reporting `MINVALUE (1) must be less than MAXVALUE (0)`, then proven
field-by-field: `Form_pg_sequence.seqmax` at C offset 24 read the tuple's *padding* (→ 0) and
`seqmin` at 32 read `seqincrement` (→ 1). The predicted shift matched
`pg_sequence_parameters('sequence_test4')` output exactly. Downstream it killed nearly all
`CREATE SEQUENCE`/`SERIAL`/`IDENTITY` (43 tests), `avg(int2)`/`avg(int4)` (8 tests, "expected
2-element int8 array"), and the `'d'`-bound range types.

The fix (`configure` + `configure.ac`) derives `MAXIMUM_ALIGNOF` from `sizeof(void *)` and leaves
`ALIGNOF_DOUBLE` at its true value of 8. **`build.sh` now passes `ac_cv_alignof_double=8`.**

## Root cause 2 — MAXALIGN serves two unrelated jobs, and CHERI splits them

Fixing root cause 1 deliberately broke the equality upstream *requires* (`ALIGNOF_DOUBLE ==
MAXIMUM_ALIGNOF`) — for the right reason — and fixed the `att_align_nominal` side of it. It did not
fix the **other** side. PostgreSQL uses `MAXALIGN` for two jobs that are equal on every non-CHERI
platform and are **not** equal on purecap:

* **allocator / C-struct / shared-memory alignment** — genuinely 16, must hold a capability;
* **tuple and page LAYOUT alignment** — need only cover the widest **stored datum**, i.e. 8.
  Nothing in a heap or index tuple's attribute data area is ever a capability.

So every layout site still spelled `MAXALIGN` was silently **over-aligning by 8 bytes**:

| site | purecap before | correct | consequence |
|---|---|---|---|
| `t_hoff = MAXALIGN(offsetof(HeapTupleHeaderData, t_bits))` | 32 | 24 | every heap tuple +8 bytes |
| `IndexInfoFindDataOffset() = MAXALIGN(sizeof(IndexTupleData))` | 16 | 8 | every index tuple +8 bytes |
| `GISTMaxIndexKeySize` → tsvector `siglen` max | 2016 | 2024 | `tsearch` |
| `MaxHeapTupleSize` / `TOAST_MAX_CHUNK_SIZE` | shrunk | 8160 / 1996 | `insert` |

**This failure mode is why the finding is worth reading: there is no `si_code`, no compiler warning,
and no wrong answer.** The only symptoms are on-disk bloat and — downstream of the resulting page
counts — different query plans and shrunken size limits. It is invisible to every gate a port
normally trusts.

### The page-count evidence, and the control that pins it to the header

Same `regression` database in both builds after the same 231 tests:

| relation | reference (MAXALIGN 8) | purecap BEFORE | purecap AFTER |
|---|---|---|---|
| `tenk1` (heap) | **345** | 371 (+7.5 %) | **345** |
| `tenk1_thous_tenthous` (btree, unique keys) | **30** | 52 (**+73 %**) | **30** |
| `pg_cast` (heap) | **2** | 3 (+50 %) | **2** |
| `tenk1_hundred` (btree, 100 distinct → **deduplicated**) | 11 | 11 | 11 |

The arithmetic checks out exactly: `tenk1` has 244 bytes of attribute data, so
`MAXALIGN16(32+244) = 288` vs `MAXALIGN16(24+244) = 272` → 27 vs 29 tuples/page → 371 vs 345 pages.
`tenk1_thous_tenthous` index tuples are `16+8 = 24` vs `8+8 = 16` bytes → +50 % → 52 vs 30.

`tenk1_hundred` is the **control**: it is unaffected because btree **deduplication** amortises the
per-tuple header away. A relation whose page count grows while a *deduplicated* index on the same
table does not is the diagnostic signature — it pins the cost to the per-tuple **header**, not the
keys.

**And the final column is the proof the fix is real rather than cosmetic: the purecap page counts
now match the reference build EXACTLY, on every relation measured.** A fix that merely flipped tests
green would not have reproduced upstream's numbers.

### Causation was proven, not inferred

The plan-shape failures could plausibly have been "the planner wobbled". They were not. Taking the
**reference** build (which emits the *expected* plan) and bloating `tenk1` to 371 pages and its index
to 58 using `fillfactor` + `VACUUM FULL`/`REINDEX` — changing nothing else, no CHERI involved — made
it emit the port's "wrong" `create_index` plan **byte-for-byte, including the identical cost
`249.40..249.41`**. The `BitmapAnd` is dropped because the extra `tenthous < 2` bitmap index scan
gets dearer than the heap-page saving once the index is 58 pages. The port's planner was behaving
*correctly* for the relation sizes it was given; the sizes were wrong. (The reference cluster was
restored to defaults afterwards so it remains valid ground truth.)

### The fix

`src/include/c.h` gains `TUPLE_ALIGNOF` / `TUPALIGN()` — **textually `MAXALIGN` on every non-CHERI
platform, so there is zero change elsewhere** — applied to tuple/page layout *and* to every number
*derived* from tuple layout.

#### `src/include/c.h` (+45), `src/include/access/tupdesc.h` (+45)
**Change type**: new layout-alignment macro + per-descriptor data alignment.
**What**: `TUPLE_ALIGNOF` (= `ALIGNOF_DOUBLE` on purecap, `MAXIMUM_ALIGNOF` otherwise) and
`TUPALIGN()`; `TupleDescDataAlignby(tupdesc)` = the max over the descriptor's `attalignby`.
**Why**: separates layout alignment from allocator alignment (AP59 family). The per-descriptor
variant is what keeps `TYPALIGN_CAP` correct — see "Deliberately NOT changed" below.

#### `src/backend/access/common/heaptuple.c` (+8/-4), `src/backend/access/heap/heaptoast.c` (+4/-2), `src/backend/utils/adt/expandedrecord.c` (+2/-1)
**Change type**: layout-alignment substitution.
**What**: `t_hoff` computation (4 sites in `heaptuple.c`, 2 in `heaptoast.c`, 1 in
`expandedrecord.c`) uses the descriptor's data alignment rather than a blanket `MAXALIGN`.
**Why**: `t_hoff` is pure on-disk layout; 32 vs 24 bytes cost 8 bytes on every heap tuple.

#### `src/include/access/itup.h` (+13/-3), `src/include/access/htup_details.h` (+3/-3), `src/include/access/gist.h` (+2/-2), `src/include/access/heaptoast.h` (+3/-3)
**Change type**: layout-derived size constants.
**What**: `IndexInfoFindDataOffset`, `MaxHeapTupleSize`, `MinHeapTupleSize`, `MaxHeapTuplesPerPage`,
`MaxIndexTuplesPerPage`, `GISTMaxIndexTupleSize`/`GISTMaxIndexKeySize`, `MaximumBytesPerTuple` /
`TOAST_MAX_CHUNK_SIZE` on `TUPALIGN`.
**Why**: each was 8 bytes off upstream. Probe-verified against the real purecap build: `t_hoff` 24,
index data offset 8, `MaxHeapTupleSize` 8160, `GISTMaxIndexKeySize` 2024, `TOAST_MAX_CHUNK_SIZE`
1996, `MaxHeapTuplesPerPage` 291 — all now **equal to upstream**. This overturned an earlier "not
fixable" classification: `insert` and `tsearch` were never unfixable, their constants had simply
shrunk from the same conflation.

#### `src/backend/optimizer/util/plancat.c`, `optimizer/path/costsize.c` (+2/-2), `optimizer/plan/subselect.c` (+2/-2), `optimizer/util/pathnode.c` (+2/-2), `executor/nodeHash.c` (+2/-2), `executor/nodeAgg.c`, `access/heap/heapam_handler.c`, `access/nbtree/nbtsplitloc.c`, `access/hash/hashpage.c`, `access/gist/gistbuild.c` (1 line each)
**Change type**: layout-derived planner/executor estimates.
**What**: `HEAP_OVERHEAD_BYTES_PER_TUPLE`, `estimate_rel_size` density, `relation_byte_size` /
whole-row width, hashed-subplan and hash-entry sizing, and the per-tuple overhead constants in the
index AMs, all keyed off `TUPALIGN`.
**Why**: the *derived* numbers matter as much as the layout. `estimate_rel_size`'s density is
`usable_page / (data_width + HEAP_OVERHEAD_BYTES_PER_TUPLE)`, and the overhead was 36 instead of 28
→ ~10 % fewer estimated rows for **every statistics-less table**, which is what flipped `join` and
`insert_conflict` (both pure `EXPLAIN` diffs on 0-page relations — no data rows were ever wrong).

#### `src/backend/catalog/index.c` (+20)
**Change type**: reject an unrepresentable index column.
**What**: `index_create()` explicitly rejects a pointer-sized by-value column.
**Why**: index tuples are the one place a per-descriptor alignment decision is impossible — readers
have only `t_info` — so relying on "no operator class exists for those types" would be an unstated
assumption. Rejecting outright is a loud, checkable invariant.

#### `src/include/access/nbtree.h` (+7/-7, then +25/-7) — the coherence boundary
**Change type**: deliberately KEEP `BTMaxItemSize`/`BTMaxItemSizeNoHeapTid` on `MAXALIGN`.
**What**: these two limits were moved to `TUPALIGN` (giving upstream's 2704/2712) and then
**restored to `MAXALIGN`** (2688/2704), with the reasoning recorded at the macro.
**Why**: **a bug was introduced here and caught by measurement, and the caveat generalises.**
`BTMaxItemSize` is not a free parameter — it encodes "three items of this size fit on one page" —
and page **item placement** is still `MAXALIGN`'d (`PageAddItemExtended` does `MAXALIGN(size)`).
Tracing the real 2690-char case:

```
leaf index tuple  = 8 + 4 + 2690 = 2702  -> page item MAXALIGN(2702) = 2704 <= 2704  ACCEPTED
pivot high key    = MAXALIGN(2702) + MAXALIGN(sizeof(ItemPointerData)) = 2704 + 16 = 2720 > 2712  REJECTED
3 * 2720 + MAXALIGN(24+12) + MAXALIGN(16) = 8224 > BLCKSZ 8192
```

With 16-byte page items three 2712-byte pivots genuinely do not fit, so `BTMaxItemSize = 2704` was
not merely optimistic, it was **incoherent**: an `INSERT` was accepted whose page split / `REINDEX`
must then fail. That is a shipped functional bug — strictly worse than rejecting the value up front.
Restored, coherence re-checked: an accepted leaf ≤ 2688 yields a pivot ≤ `MAXALIGN(2688)+16 = 2704`
= `BTMaxItemSizeNoHeapTid`, and `3×2704 + 48 + 16 = 8176 ≤ 8192`. `GISTMaxIndexKeySize` was checked
for the same hazard and does **not** have it (`4 × 2032 + 24 + 16 = 8168 ≤ 8192`), so it stays on
`TUPALIGN` and `tsearch` passes.
**Generalised caveat: an accept-threshold that encodes "N items fit on a page" must use the
alignment page items ACTUALLY get, not the new layout alignment — otherwise you trade a rejected
INSERT for an unbuildable index.**

## The remaining full-suite fixes

### `src/include/c.h` (+30/-1), `src/include/utils/array.h` (+15) — `int2vector`/`oidvector` padding (AP59, 0xc)
**Change type**: struct padding to `MAXALIGN(24)` + `StaticAssertDecl`s pinning the contract.
**What**: pad `int2vector`/`oidvector` so `values[]` lands at `ARR_OVERHEAD_NONULLS(1) ==
MAXALIGN(24) == 32`, not at `offsetof` 24.
**Why**: 0xc CHERIBNDERR. The constructors wrote elements at +24 while **every generic array
consumer** (`unnest`, subscripting, `= ANY`, `deconstruct_array`) reads at +32, so `fetch_att`
(`tupmacs.h:64`, from `array_iter_next`) ran off the end. The C-struct users (`->indkey.values[i]`,
`buildoidvector`) were mutually consistent, which is exactly why indexes worked at all and the bug
hid: `unnest('11 22 33'::int2vector)` returned `0,0,0`. Not configurable away — `MAXALIGN` must stay
16 on purecap.

### `src/include/varatt.h` (+23), `src/backend/access/common/detoast.c` (+115/-8), `src/include/access/detoast.h` (+15), `src/backend/replication/logical/reorderbuffer.c`, `src/test/regress/regress.c` — indirect TOAST pointer (AP12/AP16, 0xa)
**Change type**: keep the capability in an ALIGNED backend-local registry; store a handle inline.
**What**: `varatt_indirect.pointer` no longer holds the capability inline. The pointer is registered
in an aligned backend-local table and the datum carries the handle; `detoast_attr` re-derives.
**Why**: 0xa CHERITAG. The capability was `memcpy`'d to `VARDATA_EXTERNAL(p) == p + 2` — an
**unaligned** address — and a capability stored unaligned **loses its tag at store time**, so
`detoast_attr` (`detoast.c:118` ← `:147`) dereferenced an untagged capability. AP12 (alignment) at
the store, AP16 (re-derive from an aligned source) as the fix shape. `regress.c` is the test-support
module's matching one-line update — **not** an expected-output change.

### `src/include/utils/sortsupport.h` (+31), `src/include/port/pg_bswap.h` (+9/-3), `src/backend/utils/adt/network.c` (+16/-7 then +11/-3), `mac.c` (+14/-6), `uuid.c` (+9/-3), `varlena.c` (+2/-2) — abbreviated sort keys (AP50)
**Change type**: size abbreviated keys by their 64-bit payload, not `SIZEOF_DATUM`.
**What**: four distinct sites stop treating `SIZEOF_DATUM` (16 on purecap) as the abbreviated-key
width, and the `inet` key is masked/or'd on the 64-bit **value** field rather than on the capability.
**Why**: AP50. Three concrete defects, all real bugs and not merely warnings:
(1) `mac.c` took the `#else` branch and `memcpy`'d **16 bytes out of a 6-byte `macaddr`** — a
10-byte out-of-bounds READ; (2) `network_abbrev_convert` used `1 << (SIZEOF_DATUM*BITS_PER_BYTE-1)`
= a **127-bit shift**, which is 0, so the IPv6 family bit was never set and every IPv6 address
sorted below every IPv4 address; (3) `Datum` is `unsigned __intcap`, so bitwise ops on it are
capability-typed (`-Wcheri-provenance`).

### `src/include/catalog/pg_type.h` (+3), `src/include/access/tupmacs.h` (+38/-4), `src/backend/access/common/tupdesc.c` (+10), `src/backend/catalog/pg_type.c` (+17), `src/bin/initdb/initdb.c` (+10/-1), `src/include/access/detoast.h` (+2) — `TYPALIGN_CAP` (AP04/AP39)
**Change type**: new alignment class for pointer-sized by-value types.
**What**: new `TYPALIGN_CAP 'p'` plus a whole-capability `case sizeof(Datum)` in
`fetch_att`/`store_att_byval`.
**Why**: `internal` and `pg_ddl_command` are declared `typlen => SIZEOF_POINTER`, which is **16** on
purecap, with `typbyval = true` — and `tupmacs.h` rejected `attlen` 16 outright
(`ERROR: unsupported byval length: 16`, hit by `event_trigger`). A 16-byte by-value attribute must
also be 16-aligned, hence the new class rather than reusing `'d'` (which is 8 now that root cause 1
is fixed). **Verified deliberately with a standalone purecap probe rather than inferred from a green
suite**: a 16-byte-aligned capability store round-trips with `tag=1`; an 8-byte-aligned one raises
**SIGBUS** — Morello alignment-faults `str c` rather than silently clearing the tag, which is a
correction to the predicted failure mode and *better* than predicted (loud, not silent).

### `src/include/replication/worker_internal.h` (+12/-2), `src/backend/replication/logical/launcher.c` (+20/-17), `tablesync.c` — `LogicalRepWorker.proc` (AP40, 0xd)
**Change type**: `PGPROC *proc` → `sh_ptr`.
**Why**: 0xd CHERIPERM at `logicalrep_worker_attach` (`launcher.c:743`, `= MyProc`) — a capability
stored into the `StoreCap`-less shared segment. A **newly exposed** frontier rather than a
regression: `subscription` only got as far as launching a logical replication worker once the fixes
above landed. **This was the LAST CHERI fault of the entire port**, closed with the port's existing
offset-from-base substrate.

## Deliberately NOT changed (these non-changes are as informative as the changes)

* **`TYPALIGN_CAP` is KEPT, fully working — not removed.** A by-value type wider than
  `TUPLE_ALIGNOF` still gets 16-byte alignment. Tuple forming therefore does **not** use
  `TUPALIGN()` blindly: it uses `TupleDescDataAlignby(tupdesc)`, the max over the descriptor's
  `attalignby`, so a cap-bearing tuple still gets `t_hoff = 32` and the capability still lands
  16-aligned. **This is why no proof-of-a-negative about where `internal`/`pg_ddl_command`
  materialise is needed** — the code stays correct wherever they do. Index tuples are the one place
  a per-descriptor decision is impossible (readers have only `t_info`), so `index_create()` rejects
  such a column outright.
* **`MINIMAL_TUPLE_OFFSET` stays on `MAXIMUM_ALIGNOF`.** On purecap it evaluates to **0**, which
  makes the heap↔minimal conversion offset a multiple of *any* attribute alignment. Setting it to 8
  would make a 16-byte-aligned attribute unsatisfiable in both forms simultaneously (`hoff` and
  `hoff + 8` cannot both be multiples of 16).
* **`PageAddItemExtended`'s `MAXALIGN(size)` stays.** Page items remain capability-aligned —
  conservative, and unnecessary to change: for every relation the suite measures the item rounding
  is identical either way (`tenk1` 268 → 272, `pg_cast` 46 → 48, index tuple 16 → 16). Relations
  whose tuple size is ≡ 8 mod 16 still pay 8 bytes/tuple. This is the remaining lever for exact
  page-count parity everywhere, and the riskiest one — see Known Limitation 2.
* **`nodeHash.c`'s `MAXALIGN(HJTUPLE_OVERHEAD + t_len)` chunk offsets stay.** Those are real
  *allocation* offsets and `HashJoinTupleData` holds a pointer, so 16 is correct there.

## Also worth recording: a debugging-tooling correction

Frames quoted by earlier dispatches of this port were resolved with a core-PC converter that
computed an ELF **file offset** and labelled it a virtual address. The exec `LOAD` segment on this
binary has `Offset 0x48e6e0` vs `VirtAddr 0x49e6e0` — a **0x10000 delta** — so the tool symbolized
to *plausible but wrong* functions (`array_cat` instead of `fetch_att`; `brin_bloom_get_ndistinct`
instead of `detoast_attr`), which is precisely why the error survived so long. The correct
conversion is **`vaddr = PC − load_bias`**, where `load_bias` is the address of the first binary
`NT_FILE` mapping with `fofs == 0`. Print `load_bias` explicitly, label any file offset "NOT a
vaddr", and cross-check a resolved frame against an independent signal (a checkpoint bisection or a
second fault at the same site) before acting on it.

---

## New multiuser-frontier fixes (the middle push, on top of the boot-milestone patch)

Eight additional fixes were needed to go from single-user boot to a live multiuser postmaster +
concurrent clients + the core-datatype pg_regress subset. Each was pinned to one crashing frame
by strace/core analysis, and each drove the measured CHERI-fault count of a full multiuser
measurement cycle strictly toward 0.

### `src/backend/utils/misc/ps_status.c`  (+17) — process-title argv clobber  (NEW anti-pattern)

**Change type**: purecap strategy-chain branch (select `PS_USE_NONE`).
**What**: under `__CHERI_PURE_CAPABILITY__`, add a branch to the per-OS ps-display strategy chain
that selects the upstream-supported `PS_USE_NONE` mode (no in-place argv clobber).
**Why**: 0xc CHERIBNDERR. `save_ps_display_args()` sets `ps_buffer = argv[0]` and
`ps_buffer_size = end_of_area - argv[0]`, treating argv+environ as one flat region. On CHERI/musl
`argv[0]` is a capability **bounded to its own string**; `init_ps_display`/`set_ps_display` then
`snprintf` a longer title through that per-string-bounded capability → traps in every forked
child's ps-title write (103 faults, one per aux/backend process). Bounds are monotonic — you
cannot widen `argv[0]` to span the whole block — and the ps title is cosmetic, so `PS_USE_NONE`
(a fully-supported upstream mode) is the CHERI-correct choice. This is a **new anti-pattern**
candidate — "flat argv/environ clobber for the process title", distinct from AP40 (shmem store,
0xd) and AP58; it is a process-local argv-bounds (0xc) issue. Its APNN is assigned by the Phase-8
guide-updater (NOT invented here, and intentionally NOT listed in project.yaml's anti_patterns
until then).

### `src/backend/storage/aio/method_worker.c`  (+36/-9) — AIO worker slot latch  (AP40)

**Change type**: offset-from-base re-derivation of a shmem-resident `Latch*`.
**What**: store the owner's `ProcNumber` (integer index) in the shmem AIO worker slot instead of
`workers[].latch = MyLatch` (a `Latch*` capability); re-derive `&GetPGProcByNumber(procno)->procLatch`
from the process-local ProcArray base at use time via a new `pgaio_worker_slot_latch()`.
**Why**: 0xd CHERIPERM — a `Latch*` capability stored into the `StoreCap`-less shared segment.
Same AP40 mechanism as the boot-milestone shmem conversions, at a distinct AIO-worker site.

### `src/include/storage/aio.h`  (+19) — default io_method=sync on purecap  (AP58/AP60)

**Change type**: `__CHERI_PURE_CAPABILITY__`-gated default for `DEFAULT_IO_METHOD`.
**What**: default `io_method = sync` under purecap (no runtime GUC needed).
**Why**: 0xa CHERITAG. In the `worker`/`io_uring` AIO methods a **different** process performs the
read/write using the submitter's iovec, whose `iov_base` is a data-buffer **capability**; a
capability cannot cross the process boundary through `StoreCap`-less shmem (the AP58/AP60 ceiling),
so the worker faults CHERITAG in `pg_preadv`. The `sync` method performs each I/O in the requesting
backend — identical DB semantics, only the scheduling differs. This is functional parity (like
disabling JIT under purecap), **not** a scope reduction: `pgaio_iovecs` is process-local by
construction and valid only when the filling backend also consumes it (true for `sync`).

### `src/backend/utils/adt/expandeddatum.c`  (+42/-4) — DatumGetEOHP re-derivation  (AP49)

**Change type**: re-derive the expanded-object header from the tagged datum.
**What**: `DatumGetEOHP` re-derives the `ExpandedObjectHeader *` from the tagged stub datum rather
than reconstructing it via `offsetof` arithmetic that performs an unaligned capability store.
**Why**: 0xa CHERITAG — an unaligned capability store strips the tag; re-deriving from the tagged
source preserves provenance (AP49, underaligned/round-tripped Datum capability).

### `src/backend/utils/cache/typcache.c`  (+41/-1) — SharedRecordTableKey DSA copy  (AP40/AP46)

**Change type**: record-table-specific dshash key copy that stores a scalar, never a capability.
**What**: add `shared_record_table_copy` so `dshash_find_or_insert`'s key copy stores the union as
a scalar `(dsa_pointer)(ptraddr_t)` plus the `shared` flag, instead of the generic `dshash_memcpy`
bulk-copying the LOCAL `TupleDesc` **capability** form into the DSA. The caller overwrites the key
to its true `shared` form under the same partition lock, so the transient copy is never
dereferenced.
**Why**: 0xd CHERIPERM — the `SharedRecordTableKey` union's local form is a tagged `TupleDesc`
capability, and bulk-copying it into DSA (`MAP_SHARED`) faults. AP40 (capability into shared
memory) via AP46 (capability copied into a DSA/dshash key). First surfaced by the parallel
aggregate in the `numeric` regress test.

### `src/backend/access/transam/parallel.c`  (+23/-7) — parallel-DSM leader PGPROC + SSI handle  (AP40)

**Change type**: drop a shmem `PGPROC*` field; re-derive via `ProcNumber`; store the SSI handle as `sh_ptr`.
**What**: remove `FixedParallelState.parallel_leader_pgproc = MyProc` (workers re-derive the leader
PGPROC via `GetPGProcByNumber(parallel_leader_proc_number)`, which was already stored); change
`serializable_xact_handle` from `void*` to `sh_ptr` (stored via `sh_ptr_store`, read via `SH_PTR`).
**Why**: 0xd CHERIPERM — `FixedParallelState` lives in the parallel DSM; both a `PGPROC*` and a
`void*` serializable handle were tagged capabilities stored into `MAP_SHARED`. AP40, at the
parallel-query DSM setup site.

### `src/backend/storage/ipc/shm_mq.c`  (+37/-27) — shm_mq sender/receiver PGPROC  (AP40)

**Change type**: convert `mq_sender`/`mq_receiver` from `PGPROC*` to `sh_ptr`.
**What**: change the `shm_mq` tuple-queue's `PGPROC *mq_receiver`/`mq_sender` (which live in the
DSM) to `sh_ptr` (PGPROCs live in the main shared segment): every store → `sh_ptr_store`, every
read → `SH_PTR(PGPROC, …)`, NULL init/test → `sh_ptr_store(…, NULL)`/`sh_ptr_is_null`, and
`shm_mq_wait_internal`'s `PGPROC **ptr` → `sh_ptr *ptr`. Reuses the port's existing `sh_ptr.h`
substrate.
**Why**: 0xd CHERIPERM — a `PGPROC*` capability stored into the DSM tuple queue. AP40, the third
distinct site in the parallel-query IPC call chain (the finite cluster closed after this fix).

### `src/backend/access/heap/heaptoast.c`  (+17/-1) — TOAST slice-dest pointer overshoot  (AP22/AP41)

**Change type**: parenthesize the destination byte-offset so it folds before the pointer advances.
**What**: change the `memcpy` dest in `heap_fetch_toast_slice` from
`VARDATA(result) + curchunk*TOAST_MAX_CHUNK_SIZE - sliceoffset + chcpystrt` to
`VARDATA(result) + (curchunk*TOAST_MAX_CHUNK_SIZE - sliceoffset + chcpystrt)`.
**Why**: 0xa CHERITAG. C left-associates the arithmetic, first forming
`result + curchunk*CHUNK` (~+98 KB), which overshoots `result`'s 8192-byte **representable range**
and **irreversibly clears the tag** (representability is stricter than bounds — the tag never comes
back even though `- sliceoffset` returns the address in-range). Parenthesizing folds the net offset
(always in `[0, result_len)`) first, so the pointer is only ever advanced to a valid final address.
Canonical AP22 fix (`ptr + (A - B)`, not `ptr + A - B`) / AP41 (intermediate out-of-representable
range). This is the ONE distinct TOAST site — surfaced by `SELECT substr(f1, 99995)` in `strings`.

### AP40 — shmem-relative offset substrate (new files)

#### `src/include/lib/sh_ptr.h`  (new, +107)
**Change type**: new CHERI purecap infrastructure header.
**What**: `sh_ptr` type (a `Size` offset) with encode/decode helpers for ordinary `struct T *`
fields that live in the main shared-memory segment.
**Why**: AP40/AP58 — a tagged capability cannot be stored into the `StoreCap`-less shared mmap;
store `addr - base + 1` and re-derive `base + off - 1` from the process-local segment base.

#### `src/include/lib/sh_ilist.h`  (new, +602)
**Change type**: new CHERI purecap infrastructure header.
**What**: shmem-relative `dlist`/`dclist` mirroring `ilist.h`, whose link fields store offsets
instead of node capabilities (including the self-referential empty-list head).
**Why**: AP40 — `dlist_init` writes `head->head.next = &head->head`, a self-referential capability
store into shmem that faults CHERIPERM (0xd) even in a single un-forked backend.

#### `src/include/lib/sort_template.h`  (+46)
**Change type**: sort-helper adaptation for the offset-based list/pointer substrate.
**What/Why**: keep comparator/element handling correct when elements carry offsets rather than
raw pointers (AP40 support).

### AP40 — shmem subsystem conversions (the dominant, scattered tail)

Each of these converts one or more pointer/list fields that reside in the shared segment to
the offset-from-base substrate above (or an inline index + re-derivation). All were CHERIPERM
(si_code 0xd) capability-store faults reached one frontier at a time during initdb/single-user
boot.

- `src/backend/utils/hash/dynahash.c` (+125/-31) — dynahash `HASHHDR`/segment/bucket pointer
  chains (the shared hash tables underpinning most of the structures below).
- `src/backend/access/transam/slru.c` (+133/-124), `src/include/access/slru.h` (+43/-10) —
  SLRU shared control (`SlruShared` buffer/lock arrays).
- `src/backend/access/transam/clog.c`, `commit_ts.c`, `multixact.c`, `subtrans.c`, `varsup.c` —
  SLRU clients: their shmem control pointers routed through the converted SLRU accessors.
- `src/backend/storage/lmgr/lock.c` (+146/-128), `src/include/storage/lock.h` (+22/-8) —
  lock manager: `LOCK`/`PROCLOCK` hash and the shmem `dlist` link fields.
- `src/backend/storage/lmgr/deadlock.c` (+64/-48) — deadlock detector walks the converted
  lock/proc lists via re-derived pointers.
- `src/backend/storage/lmgr/predicate.c` (+250/-234), `src/include/storage/predicate_internals.h`
  — SSI: `PredXact`/`SERIALIZABLEXACT` and its many shmem pointer fields.
- `src/backend/storage/lmgr/proc.c` (+125/-111), `src/include/storage/proc.h` (+74/-25) —
  `PROC_HDR`/`PGPROC` free-lists and `proc->sem` (see semaphore group below).
- `src/backend/storage/lmgr/lwlock.c` (+21/-19), `src/include/storage/lwlock.h` — LWLock
  tranche/shared pointers.
- `src/backend/storage/ipc/procarray.c` (+87/-72) — `ProcArrayStruct` pgprocno arrays.
- `src/backend/storage/ipc/sinvaladt.c` (+55/-19) — `SISeg.pgprocnos = &procState[i]`, an
  interior pointer into shmem; converted to an offset (frontier #4).
- `src/backend/storage/ipc/shmem.c` (+60/-10), `src/include/storage/shmem.h`,
  `src/include/storage/pg_shmem.h` — the segment base bookkeeping the substrate re-derives
  against, plus `ShmemAlloc`/`ShmemInitStruct` glue.
- `src/backend/storage/ipc/ipc.c` (+9/-2) — on-exit callback list adjustments.
- `src/backend/utils/activity/backend_status.c` (+96/-41), `src/include/utils/backend_status.h`,
  `src/backend/utils/activity/pgstatfuncs.c` — `BackendStatusArray` pointer fields (frontier #3).
- `src/backend/utils/activity/pgstat.c`, `pgstat_shmem.c`, `src/include/utils/pgstat_internal.h`
  — pgstat shared hash/DSA handle plumbing.
- `src/backend/postmaster/autovacuum.c` (+55/-41) — `AutoVacuumShmem` worker list + `wi_proc`
  (frontier #5).
- `src/backend/access/transam/twophase.c` (+47/-31) — `TwoPhaseState`/`GlobalTransaction` lists.
- `src/backend/access/transam/xlog.c` (+57/-26) — `XLogCtl` shmem pointer fields touched at boot.
- `src/backend/access/common/syncscan.c` (+39/-21) — `SyncScan` shared ring (frontier #5).
- `src/backend/commands/async.c` (+6/-6) — LISTEN/NOTIFY `AsyncQueueControl` pointers.
- `src/backend/replication/{slot.c,syncrep.c,walsender.c,logical/logical.c}`,
  `src/backend/postmaster/{pgarch.c,walsummarizer.c}`,
  `src/include/replication/walsender_private.h` — replication/archiver shmem control structs
  (single-field conversions; not exercised at runtime this milestone but converted for
  consistency so the segment holds no tagged capabilities).
- `src/backend/storage/buffer/freelist.c` (+2/-1) — buffer strategy shmem pointer.

### AP40 — semaphore capability in shmem (`proc->sem`)

- `src/include/storage/pg_sema.h` (+27/-2), `src/backend/port/posix_sema.c` (+35/-9),
  `src/backend/port/sysv_sema.c` (+25/-3)
**What**: store a semaphore **index** in the shmem `PGPROC` and re-derive the `PGSemaphore`
pointer from a process-local array base, instead of storing the sem capability.
**Why**: AP40 — `proc->sem = PGSemaphoreCreate()` stored a capability into shmem (the original
initdb frontier, CHERIPERM 0xd).

### AP40 (runtime) — AIO handle / iovec re-derivation  (proposed new AP for Phase 8)

- `src/backend/storage/aio/aio.c` (+235/-63), `aio_init.c` (+56/-17), `aio_io.c`,
  `aio_callback.c`, `aio_funcs.c`, `method_io_uring.c`, `method_worker.c`,
  `src/include/storage/aio_internal.h`
**What**: (1) `aio_init.c` uses the `sh_ilist.h` dclist for `idle_ios`/`in_flight_ios` in the
shmem-resident `PgAioBackend` (frontier #6). (2) The **runtime** path stores an offset/index for
`pgaio_my_backend->handed_out_io` and re-derives live `PgAioHandle*` and iovec base pointers from
a process-local base at use time (frontier #7 — the last one).
**Why**: beyond the shmem-init list heads, the running AIO path stored live `PgAioHandle*`
capabilities and iovec bases into shmem (CHERIPERM 0xd at `pgaio_io_acquire_nb`). This is a
distinct **runtime** handout site, proposed as a new guide AP.

### AP42 / AP12 — 16-byte allocator alignment & chunk header

- `src/backend/utils/mmgr/aset.c` (+23), `src/include/utils/memutils_memorychunk.h` (+14)
**What**: make the aset allocator and `MemoryChunk` header honour `MAXALIGN==16`; the chunk
header/pointer bookkeeping widens so a returned chunk is 16-byte aligned and can hold a capability.
**Why**: AP42/AP12 — with `MAXIMUM_ALIGNOF=16` a chunk must be capability-aligned; an 8-byte-based
header under-aligns the payload and truncates stored pointers.

### AP49 — underaligned / width-wrong by-value Datum access

- `src/include/access/tupmacs.h` (+73/-6, later +38/-4)
**What**: `fetch_att`/`store_att_byval` key the wide by-value case off `int64`/`SIZEOF_DATUM >= 8`
and use width-correct, alignment-safe access rather than `case sizeof(Datum)` (which is 16 on CHERI).
**Why**: AP49/AP39 — the widest **ordinary** by-value SQL type is still 8 bytes; treating
`sizeof(Datum)` (16) as the by-value width mis-copies attributes and can read an underaligned Datum.
**Later refined by the full-suite push**: a *whole-capability* case was added back deliberately, for
the genuinely 16-byte-wide `internal`/`pg_ddl_command` types under the new `TYPALIGN_CAP 'p'` class —
see "TYPALIGN_CAP" above. The two are complementary: 8-byte scalars are handled by width, and only a
declared 16-byte by-value type takes the capability path.

### AP39 — by-value type width vs a 16-byte Datum

- `src/include/c.h` (+25), `src/include/executor/execExpr.h` (+16/-1)
**What**: `c.h` — accept 8-byte by-value scalars where `Datum` is a 16-byte capability, and fix
`TYPEALIGN`/`MAXALIGN` (see AP02/AP50 note). `execExpr.h` — scale the `ExprEvalStep` size assert
to 128 bytes under purecap (pointers/Datums in the struct widen 8→16).
**Why**: AP39 — a `Datum` is now a 16-byte capability; code that assumed `sizeof(Datum)==8` for
by-value handling or fixed a 64-byte struct budget breaks.

### AP02 / AP50 — capability-typed arithmetic in alignment macros

- `src/include/c.h` (the `TYPEALIGN`/`TYPEALIGN_DOWN`/`MAXALIGN` family)
**What**: under `__CHERI_PURE_CAPABILITY__`, align **addresses** (`ptraddr_t`) rather than casting
a length/pointer to `uintptr_t` and doing bitwise AND on two capability-typed operands; when the
input is a pointer, use `__builtin_align_up`/`__builtin_cheri_*` so the result keeps a valid tag.
**Why**: AP50 (binary op between capability operands, `-Wcheri-provenance`) and AP02 (integer→
pointer cast strips the tag, `-Wcheri-capability-misuse`).

### BUFFERDESC padding gated on `SIZEOF_VOID_P == 8`  (proposed new AP for Phase 8)

- `src/include/storage/buf_internals.h` (+23/-1)
**What**: replace `BUFFERDESC_PAD_TO_SIZE (SIZEOF_VOID_P == 8 ? 64 : 1)` with a width-independent
`sizeof(BufferDesc) <= 64 ? 64 : 128` plus a `StaticAssertDecl` that the pad covers `BufferDesc`.
**Why**: on purecap `SIZEOF_VOID_P == 16`, so the upstream conditional silently chose the
**unpadded** branch (pad == 1), collapsing the `BufferDescPadded` union and destroying the
cache-line stride. The embedded `content_lock` then landed mis-strided and `LWLockAcquire()` spun
forever. This is a **layout/padding** bug (related to AP04's "pointer in an 8-byte field"
assumption) rather than a store fault — proposed as a distinct guide AP.

### Client-side AP01/AP40 touch-ups (build-completeness, not boot-exercised)

- `src/backend/access/gin/gininsert.c` (+17), `src/backend/utils/adt/network.c` (+11),
  `src/backend/utils/adt/numeric.c` (+15/-2), `src/backend/catalog/pg_type.c` (+11/-2),
  `src/backend/commands/{indexcmds.c,vacuum.c}`,
  `src/backend/utils/error/{elog.c,csvlog.c,jsonlog.c}`,
  `src/backend/utils/resowner/resowner.c` (+14/-1),
  `src/bin/pg_combinebackup/{copy_file.c,pg_combinebackup.c}`, `src/bin/pg_upgrade/file.c`,
  `src/test/modules/test_slru/test_slru.c`
**What/Why**: small pointer/width/format fixes required for a clean purecap **build** (AP01/AP03/
AP39-class) — e.g. width-correct casts and format specifiers — not on the boot-milestone runtime
path but needed so `make` completes with 0 errors / 0 CHERI warnings.

## Disabled Features

- **ICU, readline, zlib, perl, python, tcl, llvm** — all disabled at configure time. None are
  available as purecap libraries in the musl sysroot and none are needed for the boot milestone.
  This is why the port has no external purecap dependencies.

## Known Limitations

**Scope**: the FULL upstream pg_regress suite (231 tests, `parallel_schedule`) against a real
multiuser postmaster, **229 ok / 2 not ok, ZERO CHERI faults**, from a `make distclean` rebuild plus
a fresh `initdb`. The CHERI-fault frontier is **exhausted at full-suite scope** — there is no open
runtime frontier at any scope. Both residual failures are stated below with their mechanism, and
`test.sh` asserts them as an exact named XFAIL set: a third test failing is a REGRESSION and fails
the gate, and one of these two *starting to pass* also fails the gate, loudly, so the recipe cannot
silently go stale.

### Known Limitation 1 — `type_sanity` (cannot pass; a platform property, not a port defect)

`src/test/regress/sql/type_sanity.sql` asserts, in SQL:

```sql
-- Look for "pass by value" types that can't be passed by value.
SELECT t1.oid, t1.typname FROM pg_type AS t1
WHERE t1.typbyval AND
    (t1.typlen != 1 OR t1.typalign != 'c') AND
    (t1.typlen != 2 OR t1.typalign != 's') AND
    (t1.typlen != 4 OR t1.typalign != 'i') AND
    (t1.typlen != 8 OR t1.typalign != 'd');
```

The set `{1,2,4,8}` is a **platform assumption baked into a test query**. Upstream's `internal` and
`pg_ddl_command` are declared `typlen => SIZEOF_POINTER`, which is 4 or 8 on every platform upstream
supports and **16** on a purecap ABI, so both rows are returned and the query is unsatisfiable. The
companion hunk (`typalign not in ('c','s','i','d')`) fails for the same underlying reason: a 16-byte
by-value datum needs 16-byte alignment, which is what `TYPALIGN_CAP 'p'` exists for, and `'p'` is not
in the test's closed list either. Upstream's own fix would be to add
`(t1.typlen != 16 OR t1.typalign != 'p')`. **Editing the test is prohibited, and upstream ships no
alternative expected file.**

**The alternative was considered and REJECTED ON MERIT, not for convenience.** `pg_ddl_command` could
be made 8 bytes wide by having its Datum carry an 8-byte handle into an aligned backend-local registry
(the idiom this port already uses for indirect TOAST, `sh_ptr`, and AIO handle handout), and
`internal`'s `typlen` could be declared 8 since a pseudo-type has no storage. That would make the
test pass. It is rejected because it requires **declaring a storage width smaller than the value
actually occupies**: if any path ever stored such a Datum in a tuple, `store_att_byval` would write
8 of the 16 bytes and the capability tag would be lost **silently, with no fault at the store** —
reintroducing exactly the failure class this port has spent its whole life eliminating, in exchange
for one test. `TYPALIGN_CAP` is correct-by-construction today: a 16-byte by-value attribute is placed
16-aligned, and if it ever were not, Morello raises **SIGBUS** — a loud failure. Trading a loud
failure for a silent one to satisfy a hard-coded list is the wrong direction.

*Related latent limitation, recorded for honesty (pre-existing, not introduced here):* a
`pg_ddl_command` Datum is a live capability stored in a tuplestore tuple
(`pg_event_trigger_ddl_commands`). Tuples are byte-copyable objects: if that tuplestore ever spilled
to a temp file or crossed a parallel tuple queue, the tag would not survive. In core this is
unreachable (the tuplestore is tiny and the value is never read back by core code), but an extension
consuming `pg_ddl_command` under memory pressure could hit it. Recorded, not fixed.

### Known Limitation 2 — `vacuum` (needs 8-byte PAGE ITEM alignment; out of scope by user decision)

`vacuum` asserts on the largest indexable btree value. On purecap that is **2688** vs upstream's
**2704**, because page **item placement** is still `MAXALIGN`'d.

**Raising `BTMaxItemSize` to upstream's 2704 was TRIED, and it produced a state strictly worse than
the failure** — the measurement caught it. The two rejected `INSERT`s started succeeding and a new
error appeared later:

```
 VACUUM (INDEX_CLEANUP TRUE, FULL TRUE) no_index_cleanup;
+ERROR:  cannot insert oversized tuple of size 2720 on internal page of index "no_index_cleanup_idx"
```

i.e. an accepted `INSERT` whose mandatory pivot high key (2720 > 2712) cannot be built, and three
such pivots need `8224 > BLCKSZ`. See the `nbtree.h` coherence-boundary entry above for the full
arithmetic. The limits were therefore **deliberately restored** to `MAXALIGN` (2688/2704), with the
reasoning recorded at the macro, and coherence re-verified.

**The single remaining lever** is 8-byte page-item alignment, which cannot be done in `bufpage.c`
alone: every access method's item-size arithmetic must move in the *same* commit, or an AM that
pre-rounds with `MAXALIGN` while `bufpage` rounds with `TUPALIGN` will mis-decide same-page updates
(`PageIndexTupleOverwrite` returns false; BRIN/nbtree raise "failed to replace tuple"). Site counts,
measured with `grep`:

| must move together | sites |
|---|---|
| `storage/page/bufpage.{c,h}` | ~20 |
| `access/nbtree` | ~20 |
| `access/brin` | ~13 |
| `access/gin` (incl. `ginblock.h` intra-page posting lists) | ~13 |
| `access/spgist` (incl. `SGDTSIZE`) | ~11 |
| `access/gist`, `access/hash`, `access/heap` | ~10 |
| **must NOT move** — `transam/{xlogreader,slru,twophase,xlog}`, `rmgrdesc` (WAL/SLRU record alignment) | ~65 |

Classifying ~90 sites correctly while leaving ~65 untouched, where a single misclassification yields
**silent on-disk corruption** rather than a loud failure, is not something to land on the back of an
already-large change. **The user was presented with this option and explicitly declined it**; the
port ships at 229/231. A future dispatch taking it on should do it as its own change with the
non-CHERI reference build as the oracle.

**Cost of leaving it, and it is correctness-neutral**: the largest indexable btree value is 16 bytes
smaller than upstream (2688 vs 2704), and relations whose tuple size is ≡ 8 mod 16 occupy ~8
bytes/tuple more than upstream. No query returns a wrong answer.

### Other limitations

- **AIO uses `io_method=sync` on purecap** (source default in `aio.h`): the `worker`/`io_uring`
  methods share iovec buffer capabilities across process boundaries (the AP58/AP60 ceiling). This
  is functional parity, not a scope reduction — like disabling JIT under purecap.
- **On-disk format is purecap-native** and NOT interchangeable with a non-CHERI cluster; a data
  directory must be created fresh with this build's `initdb`. Note tuple *layout* now matches
  upstream byte-for-byte, but `MAXIMUM_ALIGNOF` is 16 and page items are 16-aligned, so the format
  still differs.
- **The process title is disabled on purecap** (`PS_USE_NONE`, AP65): `argv[0]` is bounded to its own
  string on CHERI/musl, so the flat argv+environ clobber cannot work. Cosmetic only.
- The AP40 conversion is **field-scoped**: the whole shared segment holds no tagged capabilities, but
  fields not reached by the exercised paths (parts of replication/archiver) were converted for
  consistency rather than runtime-exercised. The full suite exercises far more of this than the
  earlier milestones did — including logical replication (`subscription`), which is what exposed the
  port's last CHERI fault.
- 22 benign, pre-existing `-Wcheri-inefficient` diagnostics (AP49 class) remain; they are
  compiler-handled (correct code, just a suggestion) and are NOT warnings that were suppressed.
  The build is **0 errors / 0 CHERI warnings**.

## Reproducing the non-CHERI reference build

Worth keeping: it is the only source of truth for upstream page counts, plan shapes and incidental
row orders, and it is what turned "probably environmental" into measurement.

```bash
git worktree add --detach /tmp/pg-ref f5cc81719e6da4cbdb1f797c48b693e91018153a
cd /tmp/pg-ref && ./configure --without-icu --without-readline --without-zlib \
    --without-perl --without-python --without-tcl --without-llvm --disable-rpath \
    --enable-debug --prefix=/tmp/pgref-install
make -j"$(nproc)" && make install && make -C src/test/regress all
```

Then run it through the SAME per-test harness as the port (`test.sh`'s stage (d) loop, with
`PREFIX=/tmp/pgref-install`). Expected: **231 ok / 0 not ok**.
