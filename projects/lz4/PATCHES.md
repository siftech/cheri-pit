# lz4 — CHERI Linux (Morello) Port Patches

**Project**: lz4
**Total files changed**: 3
**Lines added/removed**: +76 / -23
**Patch file**: `cherilinux.patch`

## Summary

lz4 compiles cleanly for CHERI purecap out of the box (its `uptrval` typedef is
`uintptr_t`, so it is capability-aware) — every fix in this port addresses a **runtime**
CHERI fault, not a compile warning. The core problem is the classic LZ4 *virtual-base*
idiom: the compressor and the HC matcher store 32-bit table indices and reconstruct match
pointers by subtracting a base offset from an allocation pointer, e.g.
`base = source - startIndex` or `matchPtr = prefixStart - dictLimit + idx`. On a flat
address machine those intermediate pointers are just addresses; on CHERI purecap the
intermediate `source - startIndex` / `prefixStart - dictLimit` lands **before** the start
of the allocation, which clears the capability tag. The later `base + matchIndex` deref
then faults with **CHERITAG (SIGPROT, si_code=0xa)**. This is anti-pattern **AP21**
(virtual/out-of-bounds base pointer) compounded by **AP22** (left-associative pointer
arithmetic whose intermediate result is out of bounds).

The fix in both library files keeps the real allocation pointer in-bounds as the
capability base and carries the virtual-base offset as a separate integer, re-deriving each
match pointer as `base + (idx - adj)` so the arithmetic never leaves the allocation's
bounds. The test-suite change (`tests/fuzzer.c`) is a pointer-size assumption fix (**AP11**)
that prevented a 32-bit-only overflow test from mis-firing on CHERI's 16-byte pointers.

## Design Decisions

- **All library fixes are guarded by `#ifdef __CHERI_PURE_CAPABILITY__`.** On non-CHERI
  targets the original expressions are compiled verbatim, so the produced code is
  algebraically identical and the emitted bytes are unchanged. The CHERI branch only
  reassociates the arithmetic — the computed address is the same, only the capability
  provenance/bounds are preserved.
- **lib/lz4.c uses explicit `baseAdj`/`dictBaseAdj` integers** rather than a macro, because
  the two bases have different in-bounds anchors (`base = source`, `dictBase = dictEnd`) and
  different offset sources (`startIndex`, `dictCtx->currentOffset`).
- **lib/lz4hc.c uses a single `LZ4HC_VBASE(prefixStart, dictLimit, idx)` macro** because the
  same `prefixStart - dictLimit + idx` shape recurs at six sites; one guarded macro keeps the
  reassociation uniform and auditable. This is the key gap the prior lz4 port missed — it
  fixed `lib/lz4.c` only and left `lib/lz4hc.c`'s copies uncovered.
- **Benign/non-faulting sites were left unchanged** (root-cause rule: fix faults, not
  cosmetics). The AP03 alignment casts (`(size_t)ptr & mask` in xxhash.c / lz4.c) extract an
  address only for a boolean test and never derive a pointer; the AP01 `(uptrval)` overflow
  arithmetic (lz4.c) is integer wrap detection that never dereferences. The build is
  CHERI-clean (0 `-Wcheri-*`) and these produced 0 faults under strace, so touching them would
  add churn without fixing anything.

## Changed Files

### `lib/lz4.c`

**Change type**: AP21/AP22 — virtual-base pointer derivation fix (compressor).

**What**: In `LZ4_compress_generic_validated`, the two virtual bases are kept in-bounds and
paired with an integer adjustment: `base = source` with `baseAdj = startIndex` (was
`base = source - startIndex`), and `dictBase = dictionary + dictSize` (== dictEnd) with
`dictBaseAdj = dictCtx->currentOffset | startIndex` (was
`dictionary + dictSize - currentOffset/startIndex`). The three index-computation sites now
add the adjustment back (`current = (U32)(ip - base) + baseAdj`, likewise for the two `idx`
sites), and all nine match-pointer re-derivations become
`match = base + (ptrdiff_t)(int)(matchIndex - baseAdj)` (and the dictBase equivalent). Guarded
by `#ifdef __CHERI_PURE_CAPABILITY__`; the `#else` branch keeps the upstream expressions with
`baseAdj = dictBaseAdj = 0`.

**Why**: `base = source - startIndex` positions the base pointer before the `source`
allocation. On CHERI purecap that intermediate pointer has its tag cleared, and the later
`base + matchIndex` deref faults with CHERITAG (si_code=0xa) — confirmed by an strace fuzzer
crash. Anchoring the capability at the real allocation (`source` / `dictEnd`) and reassociating
so only an in-range integer offset is added keeps every derived pointer inside its allocation's
bounds while computing the identical address.

### `lib/lz4hc.c`

**Change type**: AP21/AP22 — virtual-base pointer derivation fix (HC / LZ4MID matchers), the
gap the prior port left uncovered.

**What**: Added a guarded `LZ4HC_VBASE(prefixStart, dictLimit, idx)` helper macro that expands
to `prefixStart + (ptrdiff_t)(int)((U32)idx - (U32)dictLimit)` on CHERI and to the original
`prefixStart - dictLimit + idx` otherwise. Applied it at the six `prefixStart - dictLimit + idx`
match/end-pointer sites (upstream lines 376, 434, 452, 905, 1075, 2188 — covering
`LZ4HC_searchExtDict`, both `LZ4MID_searchExtDict` hash paths, `LZ4HC_InsertAndGetWiderMatch`'s
`dictEnd` and ext-dict match, and `LZ4_slideInputBufferHC`'s `bufferStart`). Separately, one
LZ4MID long-match site the scout's line scan missed (upstream ~597) — `prefixPtr + pos8 -
prefixIdx` — was parenthesized to `prefixPtr + (pos8 - prefixIdx)` to match its sibling line.

**Why**: These are the same virtual-base idiom as lib/lz4.c but in the high-compression and
LZ4MID matchers, reached only when the HC + external-dictionary code paths run — which is why
the prior lz4 port (lz4.c only) passed a weaker suite yet left real faults latent. Each
`prefixStart - dictLimit` (and the left-associative `prefixPtr + pos8`) forms an out-of-bounds
intermediate that clears the tag; the subsequent `LZ4_read32` / `LZ4_count` deref then faults
with CHERITAG. Reassociating so the in-bounds `prefixStart`/`prefixPtr` capability is the base
and only an integer offset is added preserves bounds and provenance.

### `tests/fuzzer.c`

**Change type**: AP11 — pointer-size assumption fix (test-only).

**What**: In `FUZ_AddressOverflow`, the guard that skips the 32-bit-only address-overflow test
was changed from `if (sizeof(void*)==8)` to `if (sizeof(void*)>=8)`.

**Why**: `sizeof(void*)==8` encodes "64-bit address space, so this 32-bit overflow scenario is
impossible — skip." On CHERI purecap `sizeof(void*)==16` (a 128-bit capability), so the original
`==8` gate was false and the 32-bit-only test body ran on a 64-bit address space, reading far
past a small buffer and taking a CHERI fault. `>=8` faithfully captures the author's intent
("pointer is wider than 32-bit → overflow impossible → skip") on every non-32-bit target,
including CHERI. This is a test-source guard only; it changes no library coverage.

## Disabled Features

None. The library (static + shared), the multithreaded CLI, and the full in-tree test suite are
all built and exercised. No feature was disabled to achieve the port.

## Known Limitations

- Benign AP03 alignment casts (`lib/xxhash.c:404/867`, `lib/lz4.c:294`) and AP01 `(uptrval)`
  overflow arithmetic (`lib/lz4.c:2099-2349`) are left unchanged: they extract/compare addresses
  only, never deriving or dereferencing a pointer, and produced 0 faults under strace with a
  CHERI-clean build. Recorded for provenance in port-notes; not a defect.
- The CLI is built multithreaded (`-DLZ4IO_MULTITHREAD` + `-pthread`, `programs/threadpool.c`);
  worker threads were fault-checked under `strace -f` (test-lz4c, 0 faults) but remain a runtime
  surface worth watching if upstream changes the threadpool.
