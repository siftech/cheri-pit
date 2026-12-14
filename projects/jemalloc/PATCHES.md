# jemalloc — CHERI Linux (Morello) Port Patches

**Project**: jemalloc
**Total files changed**: 24
**Lines added/removed**: +409 / -60
**Patch file**: `cherilinux.patch`

Human-readable record of every change in `cherilinux.patch`, keyed to anti-pattern IDs from the
[CHERI Porting Guide](../../guide/src/ap-table.md). Pinned upstream ref
`7a34f18502e7b222724097cdcd499b437d189acc` (jemalloc 5.4.0).

## Summary

jemalloc is a general-purpose allocator; porting it to CHERI purecap required solving three
classes of problem:

1. **Pointer-storage-width used as a proxy for the word/address width (AP59, the dominant
   pattern).** On Morello purecap a pointer is a 16-byte capability (`LG_SIZEOF_PTR == 4`), but
   `size_t` is still 8 bytes and the virtual address is 48-bit. jemalloc, its size-class math,
   its bit-utility and PRNG helpers, and several tests all assumed `sizeof(void*)` equals the
   machine word (8 bytes). Left unfixed this aborts `configure`, fires `#error` guards, selects
   128-bit shift widths (undefined behavior), and zeroes loop strides (non-terminating tests).
   The fix everywhere is to route the `LG_SIZEOF_PTR == 4` case to the 8-byte-word / 64-bit
   branch, keyed on the **config macro** (not `__CHERI_PURE_CAPABILITY__`, which is undefined
   during the Makefile's target-less `-MM` dependency pass).

2. **Integer round-trips that strip capability tags/provenance (AP01/AP15/AP50/AP81).** The
   compact rtree leaf, the red-black tree color-bit packing, the extent-summary encode, the
   mallctl out-copy, and the background-thread index argument all packed a pointer into, or
   rebuilt a pointer from, a bare integer. Each is re-expressed to operate on the 64-bit
   **address** while preserving the live capability, or to carry a real capability end to end.

3. **Spatial safety — faithful bounds narrowing (AP56, a feature, not a bug fix).** Per the user
   decision this port ships a *faithful* purecap allocator: returned allocations are narrowed to
   their usable size with `__builtin_cheri_bounds_set`, so an out-of-bounds access past the
   allocation faults (CHERIBNDERR). This exposed one latent one-past-the-NUL read in a test
   tokenizer (AP17) and required `xallocx` in-place growth to be declined under purecap.

OS-glue issues specific to CHERI-Linux + musl (TLS layout AP54, extent retain AP62, no-brk DSS)
were also corrected. **No CHERI warnings are suppressed, no test is disabled, skipped, or
weakened, and no assertion is changed to match broken output.** 146/146 real tests pass with
0 CHERI faults and faithful narrowing active.

## Design Decisions

- **Key purecap branches on `LG_SIZEOF_PTR == 4`, not `__CHERI_PURE_CAPABILITY__`.** The
  autoconf-generated `LG_SIZEOF_PTR` is target-independent, so it is correct during the
  per-object `-MM` dependency-generation pass (which runs clang *without* the Morello/purecap
  flags, leaving the CHERI predefine undefined). Runtime-behavior guards that genuinely need the
  compiler predefine (bounds narrowing, rb.h accessors) do use `__CHERI_PURE_CAPABILITY__`.
- **Force the non-compact rtree leaf and non-compact rb-tree layout under purecap.** Both compact
  layouts pack metadata bits into the free high/low bits of a pointer word and rebuild the
  pointer from the masked integer — tag-stripping. The non-compact `#else` layouts already store
  a real capability, so the fix is to gate the compact layout off.
- **Narrow to the *usable* (size-class) size, at the public mint points only.** `free`, `realloc`,
  and `malloc_usable_size` resolve by rtree **address** (unchanged by narrowing), so a narrowed
  capability frees and reallocs correctly (AP56-safe). Internal allocations (`is_internal`) keep
  extent-wide bounds.
- **TSD backend / retain / DSS re-selected for musl+PCuABI** (see configure.ac and build.sh),
  each proven against a standalone reproducer, each a first-class upstream mode (not a hack).

## Changed Files

### `configure.ac`

**Change type**: configure pointer-size fix; musl/PCuABI OS-glue selection.

**What**: (1) Add a 16-byte `sizeof(void *)` case → `LG_SIZEOF_PTR=4`, and an aarch64 Morello
`LG_VADDR=48` case, so configure accepts a purecap pointer instead of aborting. (2) Under purecap
(`ac_cv_sizeof_void_p == 16`) force `force_tls=0`. (3) In the `*-*-linux-musl*` host branch enable
`default_retain` for `LG_SIZEOF_PTR == 4` as well as `== 3`.

**Why**: **AP11/AP59** — `AC_CHECK_SIZEOF([void *])` handled only 8/4-byte pointers and
`AC_MSG_ERROR`ed on 16, so configure died before any compile. **AP54** — musl/Morello runtime TLS
offsets a 16-byte-aligned `__thread tsd_t` by one capability width (16 B) versus where `&tlsvar`
resolves (TCB-gap ABI disagreement, proven with a ~20-line standalone reproducer); the first
malloc then dereferences a bogus arena → CHERITAG. Forcing `force_tls=0` selects jemalloc's
pthread-based generic TSD backend (`tsd_generic.h`), an upstream mode for TLS-less platforms.
**AP62** — with retain off, jemalloc munmaps freed/coalesced extents; a munmap that spans or
sub-divides a PCuABI reservation fails (`ERESERVATION`/EINVAL) → extent corruption → CHERIBNDERR.
Retain keeps reservations whole and purges via `madvise(MADV_DONTNEED)`.

### `include/jemalloc/internal/sc.h`

**Change type**: pointer-size `#error` guard fix.

**What**: Route `LG_SIZEOF_PTR == 4` to the 64-bit `SC_LARGE_MAXCLASS` branch
(`0x7000000000000000ULL`, as for `== 3`).

**Why**: **AP11/AP59** — the size-class header `#error`ed on any pointer size other than 3/2.
`size_t` is 8 bytes on purecap, so the 64-bit maximum-size-class math is correct.

### `src/sc.c`

**Change type**: size-class construction width fix.

**What**: In `sc_data_init`, pass `3` (not `LG_SIZEOF_PTR`) as `lg_ptr_size` to `size_classes`
under `LG_SIZEOF_PTR == 4`.

**Why**: **AP59** — `size_classes` derives `ptr_bits = (1 << lg_ptr_size) * 8`, the width of the
largest representable allocation (the `size_t` width, 64 bits). Passing 4 would make `ptr_bits`
128 and drive the size-class construction loop toward 2**126 — non-terminating at init. Passing 3
yields `ptr_bits == 64`, matching `sc.h`'s `SC_PTR_BITS`.

### `include/jemalloc/internal/bit_util.h`

**Change type**: pointer-size `#error` guard fix.

**What**: Route `LG_SIZEOF_PTR == 4` `ffs_zu`/`fls_zu` to the `unsigned long` implementation.

**Why**: **AP11/AP59** — the size_t ffs/fls selector `#error`ed on unsupported pointer sizes;
`size_t` is 8 bytes (== `unsigned long`) on purecap.

### `include/jemalloc/internal/prng.h`

**Change type**: pointer-size `#error` guard fix; 128-bit-shift UB fix (library bug).

**What**: (1) Route `LG_SIZEOF_PTR == 4` `prng_state_next_zu` to the 64-bit PRNG. (2) In
`prng_lg_range_zu` use `sizeof(size_t) << 3` (64) as the state width instead of
`ZU(1) << (3 + LG_SIZEOF_PTR)` (128 under purecap).

**Why**: **AP11/AP59** — the size_t PRNG `#error`ed on unsupported pointer sizes (state is 8
bytes). The `prng_lg_range_zu` shift `*state >> (128 - lg_range)` shifted a 64-bit `size_t` by
≥ 64 for every `lg_range ≤ 64` — undefined behavior producing non-deterministic output. This is a
genuine **library** bug surfaced by purecap, not a test artifact.

### `include/jemalloc/internal/atomic.h`

**Change type**: 64-bit-atomics capability gate.

**What**: Add `LG_SIZEOF_PTR == 4` to the `JEMALLOC_ATOMIC_U64` enable condition.

**Why**: **AP59** — Morello/aarch64 has native 64-bit atomics; the 16-byte pointer-storage width
is not the atomic-integer width. The old guard would have disabled 64-bit atomics under purecap.

### `include/jemalloc/internal/rtree.h`

**Change type**: pointer bit-packing / int→ptr round-trip fix.

**What**: Guard the `RTREE_LEAF_COMPACT` enable gate with
`&& !defined(__CHERI_PURE_CAPABILITY__)` to force the non-compact leaf layout (a real
`atomic_p_t le_edata` plus a separate `atomic_u_t le_metadata`); and compute `rtree_leafkey` /
`rtree_subkey` masks on the 64-bit **address**.

**Why**: **AP15/AP01** — the compact leaf packs `edata_t*` + metadata into one 64-bit word and
rebuilds the pointer via `(edata_t*)(bits & mask)`, producing an untagged capability → CHERITAG
on every free/lookup. **AP50** — the radix-key mask is address-only (never rebuilt to a pointer),
so it must operate on the address, not the whole capability.

### `include/jemalloc/internal/rb.h`

**Change type**: red-black-tree color-bit packing fix.

**What**: Add a `#if defined(__CHERI_PURE_CAPABILITY__)` variant of the `RB_COMPACT` accessors
(`rbtn_right_get/set`, `rbtn_red_get`, `rbtn_color_set`, `rbtn_red/black_set`, `rbt_node_new`)
that packs/unpacks the red/black bit into the low **address** bit via
`__builtin_cheri_address_get`/`__builtin_cheri_address_set`, preserving the right-child
capability's tag/bounds/provenance. The non-CHERI `#else` path is byte-for-byte unchanged.

**Why**: **AP50/AP15** — `rbn_right_red` stores a real capability to the right child with the
color bit in its low address bit; the upstream `(uintptr_t)ptr & mask | ...` both warned
`-Wcheri-provenance` at every `rb_gen` instantiation (≈ 243 sites across `prof_data.c`) and
tag-stripped at runtime → CHERITAG on node deref.

### `include/jemalloc/internal/edata.h`

**Change type**: extent-summary encode fix (allocator correctness bug).

**What**: In `edata_cmp_summary_encode`, cast the `uintptr_t` address to `(uint64_t)` before
`((__int128)sn << 64) | addr`.

**Why**: **AP50** — the capability-typed `addr` operand dominated the OR in capability
arithmetic and **dropped** the `sn << 64` high bits (probe: `hi64` = 0 vs 5), so every extent-fit
summary compared equal on `sn` and the allocator selected the wrong (non-oldest) extent. A real
core allocator bug, not just a `test/unit/eset` failure.

### `include/jemalloc/internal/jemalloc_internal_inlines_c.h`

**Change type**: faithful bounds narrowing (spatial safety); `xallocx` monotonicity handling;
alignment-test address fix.

**What**: (1) Add `cheri_narrow_usable(ptr, usize)` (`__builtin_cheri_bounds_set`) and apply it at
the four public mint points — `iallocztm_explicit_slab`, `ipallocztm_explicit_slab`,
`iralloct_explicit_slab`'s realloc return, and `imalloc_fastpath` (×2) — guarded `!is_internal`,
narrowing to the usable size-class size. (2) In `ixalloc` under `__CHERI_PURE_CAPABILITY__`,
decline in-place **growth** (`size > oldsize` → report `oldsize`) and clamp `extra` to
`oldsize - size`; shrink/same-size are unchanged. (3) Perform the ralloc/xalloc alignment tests on
the 64-bit address.

**Why**: **AP56** (feature) — returned allocations otherwise inherit the whole extent's huge
bounds; narrowing delivers real spatial safety (an OOB write at `offset == malloc_usable_size`
faults CHERIBNDERR). `free`/`realloc`/`malloc_usable_size` resolve by rtree address, so a narrowed
capability is still valid for them. The `ixalloc` decline is **inherent to CHERI**: capabilities
are monotonic and `xallocx` returns a `size_t`, so it can never hand back a *wider* capability for
an in-place grow — callers fall back to `rallocx`, which returns a fresh, re-narrowed capability.
**AP50** — the alignment test is address arithmetic, not a pointer rebuild.

### `src/ctl.c`

**Change type**: underaligned capability store fix.

**What**: Route `ctl_read`'s out-copy through a non-inlined `ctl_memcpy_to_user` helper (purecap
only), so the libc `memcpy` call is emitted instead of an inlined capability-sized store.

**Why**: **AP49** — `-Wcheri-inefficient`: the inlined constant-size store assumed the mallctl
output buffer was capability-aligned, but the API makes no such guarantee. The out-of-line
`memcpy` is tag-preserving when aligned (the 9 genuine `const char *` ctls the caller
dereferences) and byte-safe when not; `__builtin_assume_aligned` was rejected as unsafe (it would
turn a legitimately misaligned read into SIGBUS).

### `src/background_thread.c`

**Change type**: forged-pointer → real-capability fix.

**What**: Thread `&background_thread_info[ind]` (a real capability) through the pthread entry
argument and recover the index by pointer difference, instead of forging `(void *)ind`.

**Why**: **AP81** — an `int`-through-`void*` forged pointer is untagged on the null-DDC
Morello-Linux platform. The pointer-difference form is correct on every platform (no `#ifdef`).

### `test/include/test/jemalloc_test.h.in`

**Change type**: test infrastructure — add a word-width macro.

**What**: Define `TEST_LG_SIZEOF_WORD` (== 3 under purecap, else `LG_SIZEOF_PTR`) — the `size_t`
(word) width, distinct from the pointer-storage width.

**Why**: **AP59** — several tests used `LG_SIZEOF_PTR` as a proxy for the 8-byte word. This macro
lets those tests express the *word* width explicitly and preserves their native iteration exactly.
This is test-infrastructure support, not a weakening: the native value (`LG_SIZEOF_PTR == 3`) is
identical to `TEST_LG_SIZEOF_WORD == 3`.

### `test/integration/aligned_alloc.c`, `mallocx.c`, `smallocx.c`, `sdallocx.c`

**Change type**: loop-stride and OOM-constant width fix.

**What**: Compute the size-sweep stride with `TEST_LG_SIZEOF_WORD` and select the 64-bit OOM
constants with `#if TEST_LG_SIZEOF_WORD == 3`, instead of `LG_SIZEOF_PTR`.

**Why**: **AP59** — the stride `(alignment >> (LG_SIZEOF_PTR - 1)) - 1` underflows to 0 under
purecap for `alignment == 8` → a **non-terminating** size loop; and the OOM-constant selector
wrongly took the 32-bit branch (2 GB succeeds on a 64-bit-VA machine instead of OOMing). Using the
word width reproduces the exact native iteration — no scope reduction, no fewer iterations.

### `test/integration/posix_memalign.c`

**Change type**: loop-stride/OOM width fix (AP59) and minimum-alignment fix (AP12).

**What**: Use `TEST_LG_SIZEOF_WORD` for the stride/OOM constants, and start the alignment sweep at
`sizeof(void *)` instead of the literal `8`.

**Why**: **AP59** (as above) plus **AP12** — on purecap `sizeof(void *) == 16`, so an alignment of
8 is below the minimum and `posix_memalign` correctly returns EINVAL; the sweep must start at the
real pointer size. `sizeof(void *) == 8` on native, so the iteration is identical there.

### `test/unit/junk.c`

**Change type**: size/align sweep width fix.

**What**: Gate the larger 64-bit size/align sweeps on `#if TEST_LG_SIZEOF_WORD == 3`.

**Why**: **AP59** — those 64-bit sweeps were wrongly excluded under purecap by the
`LG_SIZEOF_PTR`-keyed guard. (The `posix_memalign` alignment check at junk.c:56 is deliberately
left on the real `LG_SIZEOF_PTR` — it is a genuine 16-byte alignment requirement.)

### `test/unit/atomic.c`

**Change type**: 64-bit-atomic test guard fix.

**What**: Guard `test_atomic_u64` on `!(TEST_LG_SIZEOF_WORD == 3 || LG_SIZEOF_INT == 3)` instead
of `LG_SIZEOF_PTR`.

**Why**: **AP59** — the test was wrongly `test_skip`ped under purecap even though Morello has
64-bit atomics. Keying on the word width runs the test (matching the atomic.h fix).

### `test/unit/bit_util.c`

**Change type**: bit-sweep width fix.

**What**: Change the sweep bound `8 * (1 << LG_SIZEOF_PTR)` to `8 * (1 << TEST_LG_SIZEOF_WORD)`.

**Why**: **AP59/AP68** — the `size_t`-bit sweep used the pointer-storage width (128), shifting
`(size_t)1` past bit 63 and generating `> 2**63` inputs that overflowed the `lg_floor` range
check. The word width bounds the sweep to the real 64-bit `size_t` domain.

### `test/unit/prng.c`

**Change type**: PRNG range width fix.

**What**: Change `ZU(1) << (3 + LG_SIZEOF_PTR)` to `ZU(1) << (3 + TEST_LG_SIZEOF_WORD)` (8 sites
in `test_prng_lg_range_zu`).

**Why**: **AP59/AP68** — the test drove `prng_lg_range_zu` past its 64-bit domain (paired with the
`prng.h` library fix above).

### `test/unit/pac_decay.c`

**Change type**: minimum-alignment fix.

**What**: Change the `posix_memalign`/`aligned_alloc` alignment from `sizeof(size_t)` to
`sizeof(void *)` (2 sites).

**Why**: **AP12** — on purecap `sizeof(size_t) == 8 < sizeof(void *) == 16`, so the request
returned EINVAL, leaving `p` stale; the subsequent dereference faulted CHERITAG (SEGV_CPERR,
`si_addr=0x60`). This was the single full-suite CHERI fault before the fix. `sizeof(void *) == 8`
on native — identical there.

### `test/unit/stats_print.c`

**Change type**: latent one-past-the-NUL read fix (exposed by narrowing).

**What**: In `parser_tokenize`, synthesize `'\0'` for positions beyond `parser->len` instead of
reading `buf[pos]`.

**Why**: **AP17** — a genuine latent one-past-the-NUL OOB **read** in the test's JSON tokenizer:
`STATE_START` reads the terminating `'\0'`, increments `pos`, and `STATE_EOI` then re-reads
`buf[pos]` one byte past the terminator. Masked on native by extent-wide slab slack, it correctly
faulted CHERIBNDERR once bounds narrowing (AP56) tightened the capability. `buf[parser->len]` is
always the NUL and `STATE_EOI` ignores the char, so the synthesized `'\0'` is semantically
identical — **no** assertion, scope, or expected-value change; every valid index is still read
from the buffer.

## Disabled Features

- **DSS (sbrk-based extent source)** — disabled via `--disable-dss` in `build.sh`. The musl/PCuABI
  `brk` syscall is unsupported at runtime (`sbrk(0) == -38/ENOSYS`, `sbrk(incr) == -1/ENOMEM`);
  `have_dss=0` compiles out the DSS path and makes `test/unit/extent_dss` skip honestly (the same
  posture jemalloc already uses for macOS). mmap is unaffected. Platform limitation, not a
  capability bug (the glibc host oracle passes only because glibc/brk work).
- **Profiling (`--disable-prof`)**, **lazy-lock (`--disable-lazy-lock`)**, **docs
  (`--disable-doc`)**, **initial-exec TLS**, **zone allocator** — disabled in `build.sh` to
  minimize surface; lazy-lock removal also inerts the `dlsym(RTLD_NEXT, ...)` AP08 path, and the
  musl host branch inerts the glibc-malloc-hook `dlsym` site.

## Known Limitations

- **Huge Page Allocator (HPA) disabled under purecap.** `src/hpa.c` `hpa_supported()` returns
  false when `LG_SIZEOF_PTR != 3` — a pointer-storage-width proxy for "64-bit address space"
  (AP59). Under purecap `LG_SIZEOF_PTR == 4`, so HPA is silently off and its 6 `hpa_*` tests plus
  `json_stats` skip honestly (they pass on the glibc oracle). HPA is opt-in / off-by-default, so
  the functional port is unaffected. Enabling it turns on a whole untested allocator subsystem
  (hpdata/psset/hpa_central/hugepage mmap+madvise) that needs its own full-suite validation — a
  future cycle, not this port.
- **`xallocx` in-place growth is unsupported under purecap.** Inherent to CHERI: capabilities are
  monotonic and `xallocx` returns a `size_t`, so it cannot hand back a wider capability. `ixalloc`
  declines the grow and callers fall back to `rallocx` (which returns a fresh, re-narrowed
  capability). Shrink and same-size `xallocx` work normally. The suite's own `xallocx`/`zero`
  tests already tolerate a declined in-place grow (they `rallocx`-fall-back and use `expect_zu_le`),
  so they pass unmodified with narrowing active.
- **Tests run on Morello hardware.** This is a native (non-cross) port; the recorded 146/146 /
  0-fault result is from `verify-test.sh` on the Morello target.
