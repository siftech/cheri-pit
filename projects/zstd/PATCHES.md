# zstd — CHERI Linux (Morello) Port Patches

**Project**: zstd v1.5.7 (Facebook/Meta Zstandard compression)
**Total files changed**: 15
**Lines added/removed**: +576 / -259
**Patch file**: `cherilinux.patch`
**Baseline**: f8745da6ff1ad1e7bab384bd1f9d742439278e99

Human-readable record of every change in `cherilinux.patch`, keyed to anti-pattern IDs from the
[CHERI Porting Guide](../../guide/src/ap-table.md). One section per file (or per logical fix).

## Summary

zstd tracks sliding-window positions as `U32` indices relative to `base`/`dictBase` pointers.
Upstream realizes these as **virtual base pointers**: when input arrives in a new allocation it
computes `base = ip - distanceFromBase`, so that an old index resolves to old data and a new index
to new data through the same `base + index` arithmetic. On CHERI purecap (Morello) a pointer is a
128-bit capability with monotonic bounds, so a virtual base that points *before* the start of its
real allocation becomes unrepresentable once the offset exceeds roughly half the buffer length;
the hardware silently clears the capability tag, and the external dictionary / refPrefix segment is
then dropped or faults on dereference.

Three classes of CHERI defect were addressed:

- **AP21 (compress side) — architectural baseAdj transformation.** The compressor's window and all
  five match finders were converted from virtual base pointers to **in-bounds `base`/`dictBase`
  capabilities plus separate integer index adjustments** (`baseAdj`/`dictBaseAdj`). This makes
  full-buffer `refPrefix`/LDM matching correct under purecap for any prefix size, with no behavior
  divergence from upstream — and removes the need for the earlier behavior-changing window cap.
- **AP21 (decompress / legacy side).** The decompressor and the v04–v07 legacy decoders keep the
  original, narrower fix: rebuild the virtual start with `__builtin_cheri_address_set()` on a live
  capability. These paths are independent of the compress window and were untouched by the baseAdj
  rework.
- **AP03 + AP12 (workspace allocator).** The custom cwksp allocator aligned pointers through
  integer casts (provenance loss) and assumed 8-byte pointer alignment; large `--max` workspaces
  also tripped a musl large-`free()` fault. Fixed with `__builtin_align_up`, 16-byte object
  rounding, and mmap/munmap backing for workspaces >= 4 GiB.

## Design Decisions

- **In-bounds base + integer index-adjust (baseAdj), not address_set, on the compress side.**
  `__builtin_cheri_address_set(ip, ip_addr - distance)` only works while the resulting address
  stays within the capability's representable range (~`len/2` below base). For `refPrefix`/LDM the
  prefix can be the *entire* source (e.g. the fuzzer `src == dict` 100 MB case), so address_set is
  architecturally insufficient. Instead `base`/`dictBase` are kept pointing at their real segment
  buffers and the virtual-base offset is carried as `U32 baseAdj`/`dictBaseAdj`. Two helpers do the
  translation: `ZSTD_wIdx(ptr, base, adj) = (U32)(ptr - base) + adj` and
  `ZSTD_wPtr(base, idx, adj) = base + (ptrdiff_t)(S32)((U32)idx - (U32)adj)`. On non-CHERI the
  adjustment is defined as `0`, so both collapse to exactly the original `base + idx` /
  `(U32)(ip - base)` — zero effect off-Morello.
- **No window cap.** `ZSTD_CURRENT_MAX` stays at the full upstream value (3500 MB / 2000 MB). An
  earlier approach lowered it to 896 MB on CHERI; that capped the usable compression window and
  silently broke large `--ultra --long` round-trips. That change is **not** in this patch and was
  deliberately not reintroduced — the baseAdj transformation makes the full window correct instead.
- **Overflow correction adjusts indices, not pointers.** `ZSTD_window_correctOverflow` previously
  did `base += correction; dictBase += correction`, which moves (and on a small/separate dictBase
  can untag) the capability. It now does `baseAdj -= correction; dictBaseAdj -= correction`,
  leaving the in-bounds capabilities untouched. The former `resetToSrc` fallback (which discarded
  the entire extDict when re-derivation failed) and the src-provenance `dictBase` re-derivation bug
  were deleted — they are impossible with in-bounds base/dictBase.
- **Six now-inert address_set tag-loss recovery blocks removed.** With baseAdj the compress-side
  base/dictBase can never lose their tag, so the old recovery code in `zstd_compress.c` (×4) and
  `zstdmt_compress.c` (×2) is dead and was deleted.
- **Dependencies disabled, xxHash embedded.** `HAVE_LZ4=0`, `HAVE_ZLIB=0`, `HAVE_LZMA=0`; the
  embedded xxHash copy is used. The port is self-contained (`deps: []`).

## Changed Files

### `lib/compress/zstd_compress_internal.h`

**Change type**: AP21 — baseAdj window transformation (core).

**What**: Added `U32 baseAdj`/`dictBaseAdj` fields to `ZSTD_window_t` (CHERI only) and the helpers
`ZSTD_wIdx`/`ZSTD_wPtr` plus `ZSTD_W_*ADJ` accessor macros. Rewrote every window helper
(`ZSTD_window_clear`, `_isEmpty`, `_canOverflowCorrect`, `_needOverflowCorrection`,
`_correctOverflow`, `_enforceMaxDist`, `ZSTD_checkDictValidity`, `ZSTD_window_update`) to compute
indices and pointers through the helpers. In `ZSTD_window_update` the new segment keeps `base = ip`
(in-bounds) with `baseAdj = distanceFromBase`, and `dictBase` inherits the old in-bounds base and
adjustment. In `ZSTD_window_correctOverflow`, `baseAdj`/`dictBaseAdj -= correction` instead of
moving the pointers.

**Why**: **AP21** — a virtual base `ip - distanceFromBase` is unrepresentable on CHERI once the
offset exceeds ~half the buffer, silently clearing the tag and dropping extDict/refPrefix matches.
Keeping base/dictBase in-bounds with an integer index-adjust preserves provenance for any prefix
size. `ZSTD_wPtr` uses modular-U32 subtraction re-interpreted as `S32` so a wrapped adjustment
still yields the true small signed offset.

### `lib/compress/zstd_compress.c`

**Change type**: AP21 — baseAdj in the base-relative index computations; dead-code removal.

**What**: Converted `ZSTD_buildSeqStore`, `ZSTD_loadDictionaryContent`, the CDict-attach path
(`ZSTD_resetCCtx_byAttachingCDict`), and `reduceTable`/table-reduction to compute indices via
`ZSTD_wIdx` and pointers via `ZSTD_wPtr`/the window adjustments. Deleted four now-inert
`__builtin_cheri_address_set` tag-loss recovery blocks (dictionary-load main/LDM windows and the
CCtx-reuse resets) that can no longer fire under baseAdj.

**Why**: **AP21** — these sites translate between the window's index space and real pointers; they
must honor the in-bounds base/dictBase + adjustment invariant. The old recovery code assumed the
base could lose its tag, which is now impossible, so it was removed rather than left dead.

### `lib/compress/zstd_fast.c`

**Change type**: AP21 — baseAdj match-finder conversion (fast strategy).

**What**: Replaced every `base + index` / `(U32)(ip - base)` and the extDict `dictBase + index`
expressions in the fast match finder with `ZSTD_wPtr`/`ZSTD_wIdx` carrying the window's
`baseAdj`/`dictBaseAdj`.

**Why**: **AP21** — the match finder dereferences `base[matchIndex]` for candidates spanning both
the current segment and the extDict; with a virtual (untagged) base these dereferences fault or
miss. In-bounds base + adjustment makes them correct.

### `lib/compress/zstd_double_fast.c`

**Change type**: AP21 — baseAdj match-finder conversion (double-fast strategy).

**What**: Same mechanical conversion as `zstd_fast.c`, applied to the double-fast match finder's
regular and extDict candidate derivations.

**Why**: **AP21** — identical virtual-base dereference hazard in the double-hash match finder.

### `lib/compress/zstd_lazy.c`

**Change type**: AP21 — baseAdj match-finder + row-hash helper conversion (lazy/btlazy strategies).

**What**: Converted the lazy, btlazy2 and row-hash match finders to the helpers, and threaded a
`baseAdj` parameter through the row-hash helper so it can translate indices to in-bounds pointers.

**Why**: **AP21** — the lazy strategies and the row-based match finder perform the same
`base[index]` / `dictBase[index]` candidate loads that break with a virtual base on CHERI.

### `lib/compress/zstd_opt.c`

**Change type**: AP21 — baseAdj match-finder conversion (optimal parser).

**What**: Converted the optimal-parser match finder (including the `dictMatchState` path, via a
`dmsBaseAdj`) to the helpers, and recast the `ZSTD_initStats_ultra` backward window rewind
(`base -= srcSize`) as `baseAdj += srcSize`.

**Why**: **AP21** — the optimal parser both dereferences candidates through base/dictBase and
rewinds the window base before a statistics pass; the rewind must not move the capability, so it is
expressed as an index adjustment.

### `lib/compress/zstd_ldm.c`

**Change type**: AP21 — baseAdj match-finder conversion (long-distance matcher).

**What**: Converted the LDM match finder's base/dictBase index-to-pointer computations to the
window helpers.

**Why**: **AP21** — LDM matches reach far back across segment boundaries (the headline
`refPrefix + ldm` failure), exactly where the virtual base became unrepresentable.

### `lib/compress/zstdmt_compress.c`

**Change type**: AP21 — baseAdj in multi-threaded base-relative index computation; dead-code
removal.

**What**: Converted the serial-state LDM window index computation to the helpers and deleted two
now-inert `__builtin_cheri_address_set` tag-loss recovery blocks (`ZSTDMT_serialState_reset` and
`_genSequences`).

**Why**: **AP21** — in multi-threaded mode the shared LDM window is updated per job chunk; the same
in-bounds-base invariant applies, and the old tag-recovery code can no longer fire.

### `lib/compress/zstd_cwksp.h`

**Change type**: AP03 + AP12 — allocator provenance, 16-byte object alignment, large-allocation
free.

**What (AP03)**: In `ZSTD_cwksp_reserve_object_aligned`, replaced the integer-cast alignment
`((size_t)start + surplus) & ~mask` with `__builtin_align_up(start, alignment)` (CHERI only).

**What (AP12, original)**: In `ZSTD_cwksp_reserve_object`, round `bytes` up to `ZSTD_ALIGNOF(void*)`
(16 on CHERI) before the alignment assertion.

**What (AP12, reopen — large cwksp)**: Added `ZSTD_cwksp_mmap_alloc`/`_free` and a 4 GiB
`ZSTD_CWKSP_MMAP_THRESHOLD`. `ZSTD_cwksp_create` backs default-allocator workspaces >= the
threshold with `mmap()`; `ZSTD_cwksp_free` `munmap()`s them (size captured from
`workspaceEnd - workspace` before the struct is zeroed; gated on `isStatic == dynamic` and
`customFree == NULL`). Custom-allocator and `< 4 GiB` paths are unchanged.

**Why**: **AP03** — casting a pointer to `size_t` for alignment destroys the capability tag;
`__builtin_align_up` preserves provenance. **AP12 (original)** — a 128-bit capability needs 16-byte
alignment, so 8-byte-aligned object slots cause misaligned capability loads/stores and assertion
failures. **AP12 (reopen)** — musl-purecap mallocng cannot `free()` a single allocation >= 4 GiB
(it faults with `SEGV_CPERR` in `get_meta`); `zstd --max` requests a ~8.6 GiB cwksp (ldmHashLog=30
table), so its free trapped. mmap/munmap handles multi-GiB regions correctly with no change to
compression output, fixing the `--max` fault.

### `lib/decompress/zstd_decompress.c`

**Change type**: AP21 — virtual-start rebuild (decompressor window).

**What**: In `ZSTD_decompressContinue`/`ZSTD_refDictContent`, rebuild `dctx->virtualStart` with
`__builtin_cheri_address_set` on the live `dict` capability instead of
`dict - (previousDstEnd - prefixStart)`.

**Why**: **AP21** — the decompressor computes a virtual start by subtracting the prefix length from
the dictionary pointer, which can go before the dictionary allocation and clear the tag. The
decompress window is independent of the compress window and does not need the baseAdj rework.

### `lib/decompress/zstd_decompress_block.c`

**Change type**: AP21 — virtual-start rebuild (block decompression).

**What**: In `ZSTD_checkContinuity`, rebuild the virtual start with `__builtin_cheri_address_set`
on the live `dst` capability.

**Why**: **AP21** — same virtual-base pattern as the decompressor, triggered when decompression
output buffers are non-contiguous.

### `lib/legacy/zstd_v04.c`

**Change type**: AP21 — virtual-base rebuild (legacy v04 decoder).

**What**: `ZSTD_checkContinuity`, `ZSTD_decompress_usingDict`, and
`ZSTD_decompress_insertDictionary` compute `vBase = dst - (previousDstEnd - base)`; rebuilt with
`__builtin_cheri_address_set` on a live capability.

**Why**: **AP21** — the v04 legacy decoder uses the same virtual-base pointer pattern as the main
decompressor (field name `vBase`).

### `lib/legacy/zstd_v05.c`

**Change type**: AP21 — virtual-base rebuild (legacy v05 decoder).

**What**: `ZSTDv05_checkContinuity` and `ZSTDv05_refDictContent` rebuilt with
`__builtin_cheri_address_set`.

**Why**: **AP21** — identical virtual-base pattern in the v05 decoder.

### `lib/legacy/zstd_v06.c`

**Change type**: AP21 — virtual-base rebuild (legacy v06 decoder).

**What**: `ZSTDv06_checkContinuity` and `ZSTDv06_refDictContent` rebuilt with
`__builtin_cheri_address_set`.

**Why**: **AP21** — identical virtual-base pattern in the v06 decoder.

### `lib/legacy/zstd_v07.c`

**Change type**: AP21 — virtual-base rebuild (legacy v07 decoder).

**What**: `ZSTDv07_checkContinuity` and `ZSTDv07_refDictContent` rebuilt with
`__builtin_cheri_address_set`.

**Why**: **AP21** — identical virtual-base pattern in the v07 decoder.

## Disabled Features

- **lz4 legacy format** (`HAVE_LZ4=0`), **zlib** (`HAVE_ZLIB=0`), **lzma** (`HAVE_LZMA=0`) — none
  of these helper libraries are present in the musl purecap sysroot. zstd's own format, dictionary,
  and v04–v07 legacy decoding are unaffected.
- **Shared library** — only the static `libzstd.a` + the `zstd` CLI are built (purecap sysroot
  injects `Scrt1.o` into shared links).
- **x86-64 assembly** (`ZSTD_NO_ASM=1`) — not applicable on aarch64 Morello.
- **backtrace** (`BACKTRACE_ENABLE=0`) — musl has no `execinfo.h`/`backtrace()`.

## Known Limitations

- **`zstd --max` is memory-gated in the test harness, not a CHERI defect.** With the AP12
  mmap/munmap fix the former `--max` `SEGV_CPERR` is resolved and the output is byte-identical to
  the native same-ref oracle. `--max` still needs a multi-GiB (ldmHashLog=30) workspace, so on a
  host with < ~9 GiB free it is OOM-killed identically to the native build (exit 137, 0 CHERI
  faults). `test.sh` runs it on adequately-resourced hosts/CI and records an honest, loud SKIP
  otherwise — never a pass and never silent.
- All source changes are guarded by `#if defined(__CHERI_PURE_CAPABILITY__)` (or reduce to the
  original arithmetic when the adjustment is 0), so the patch has **zero effect on non-CHERI
  builds**. Verified byte-identical to the native same-ref oracle on the normal single-buffer path
  (12/12 regression gate) and on a full-window `--ultra -22 --long=31` 1.2 GB round-trip.
