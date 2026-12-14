# Runtime Anti-Patterns

Patterns that primarily manifest as runtime CHERI faults (SIGSEGV with si_code 0xa/0xc/0xd).
For the compressed lookup table, see [ap-table.md](ap-table.md).
Query a single pattern with: `kb-query.sh --pattern AP05`.

---

## AP05: Kernel Data Paths Destroy Tags

**Signal:** CHERITAG (0xa) — pointer stored via kernel IPC, read back with tag=0
**Detect:** grep for `mq_send`, `mq_receive`, `pipe`, `write(fd, &ptr, ...)`

**Fix options:**
1. **User-space ring buffer** (best for mqueues): Replace kernel mqueues with pthread mutex + condvar ring buffer. Slots must be `_Alignof(void *)` aligned. (See cFS `os-impl-queues.c`.)
2. **Integer offsets** (simpler): Send `ptrdiff_t offset = ptr - base` through kernel IPC, reconstruct `ptr = base + offset` at receiver. Requires shared base pointer.

## AP12: Custom Allocator Alignment

**Signal:** CHERITAG (0xa) — capability stored at 8-byte-aligned address, tag silently cleared
**Detect:** grep for `#define.*ALIGN.*8`, `ALIGNMENT.*=.*8`

**Fix:**
```c
#ifdef __CHERI_PURE_CAPABILITY__
#define MY_ALIGNMENT 16
#else
#define MY_ALIGNMENT 8
#endif
```
Affects: SQLite3 (`SQLITE_DEFAULT_ALIGNMENT`), FreeRTOS (`portBYTE_ALIGNMENT`), Apache APR (`APR_ALIGN_DEFAULT` in `srclib/apr/include/apr_general.h` — single highest-impact one-line fix in the entire httpd/APR stack; without it `./httpd -V` faults at startup with BUS_ADRALN long before any HTTP code runs), zstd (`ZSTD_cwksp_reserve_object` in `lib/compress/zstd_cwksp.h` -- round allocation `bytes` up to `ZSTD_ALIGNOF(void*)` = 16 for capability storage), any custom allocator.

**Composite-expression sub-trap (SQLite `SZ_VDBECURSOR`):** When the
project sub-allocates with a macro shaped like
`ROUND8(offsetof(...)) + (N+1)*sizeof(scalar)`, replacing the inner
`ROUND8` with `ROUNDPTR` alone is **not enough** — the outer sum can
still be 8-byte aligned. Wrap the *entire* composite expression in the
16-byte rounding macro. Failures present as silent misalignment
(SIGBUS / BUS_ADRALN, no CHERI tag fault) on the field placed
immediately after. SQLite 3.53.2 confirmed the same pattern:
`SZ_VDBECURSOR(N)` needed an outer `ROUND8()` wrapping around the
full expression, not just the inner `offsetof` term.

**In-place macro redefinition vs parallel macro.** The SQLite 3.53.0
port added a parallel `ROUNDPTR` macro and replaced only
pointer-bearing call sites (20 files, +114/-59). The 3.53.2 re-port
redefined `ROUND8`/`ROUNDDOWN8` themselves under
`__CHERI_PURE_CAPABILITY__` (3 files, +41/-18). The in-place approach
is smaller when the alignment macro is used pervasively and the
slight padding overhead on scalar-only layouts is acceptable. Choose
the parallel-macro approach only when scalar layouts are
performance-sensitive and the extra diff is justified.

**Static-initializer alignment under Clang 14 (Morello):** for static
data that must land 16-aligned, `_Alignas(16)` placed in declarator
position can fail to parse under Morello Clang 14 (e.g. on
`static const Mem nullMem` in SQLite's `vdbeapi.c`). Prefer the GCC
attribute spelling `__attribute__((aligned(16)))` — accepted in the
same positions, identical effect.

**Struct field ordering variant (Qt `QStringView` / `QLatin1StringView`).**
When a struct places a scalar field (e.g., `qsizetype`, 8 bytes) before
a pointer field (e.g., `const char*`, 16 bytes on CHERI), the pointer
field lands at an 8-byte-aligned offset, causing underaligned capability
stores. The fix is to reorder the struct so the pointer field comes
first. Qt addresses this via compile-time layout selection -- Qt7
defines a pointer-first layout (`{const char*, qsizetype}`) while Qt6
uses size-first (`{qsizetype, const char*}`). On CHERI, select the
Qt7 layout unconditionally:
```cpp
#if QT_VERSION >= QT_VERSION_CHECK(7,0,0) || defined(__CHERI_PURE_CAPABILITY__)
    const storage_type *m_data;
    qsizetype m_size;
#else
    qsizetype m_size;
    const storage_type *m_data;
#endif
```
**General rule:** when a class or struct has a version-selected or
ABI-selected layout where one variant places the pointer first, prefer
that variant on CHERI. Grep for `#if QT_VERSION`, `ABI_VERSION`, or
conditional struct definitions that reorder pointer and scalar fields.
Found in: Qt Base v6.11.1 `src/corelib/text/qstringview.h` (2 sites)
and `src/corelib/text/qlatin1stringview.h` (1 site).

## AP14: Stack Size Underestimation

**Signal:** Stack overflow / SEGV in deep call chains. Often manifests
as an opaque SIGSEGV with **no `si_code=0x[acd]`** in strace — a raw
stack overrun is not a CHERI capability fault.
**Detect:** grep for `PTHREAD_STACK_MIN`, `stack_size`, `stacksize`,
and every `pthread_create(..., NULL, ...)` call that inherits the
default stack.

**Fix:** 2x stack sizes under purecap. Musl default is ~128KB (vs
glibc 8MB). For **crypto / TLS / cryptographic workloads** under
CHERI + musl, recommended default is **512 KB to 1 MiB**.

```c
#ifdef __CHERI_PURE_CAPABILITY__
pthread_attr_t attr;
pthread_attr_init(&attr);
pthread_attr_setstacksize(&attr, 1024 * 1024);  /* 1 MiB */
pthread_create(&tid, &attr, worker, arg);
pthread_attr_destroy(&attr);
#else
pthread_create(&tid, NULL, worker, arg);
#endif
```

Seen in: cFS (64 KB minimum enough for embedded), wolfSSL 5.9.1
`wolfcrypt/src/wc_port.c` (bumped to 1 MiB — fixed
`testsuite/testsuite.test` segfault that had no CHERI fault code).

## AP16: Byte-by-Byte Struct Copy Destroys Tags

**Signal:** CHERITAG (0xa) — copied struct pointer looks correct but has no tag
**Detect:** grep for custom `memcpy`/`fast_copy`/byte-copy loops on structs with pointers

**Fix:** Replace with `memcpy()` (libc version preserves tags when aligned):
```c
struct data copy;
memcpy(&copy, &src, sizeof(src));  // tag-preserving
```
Buffer must be `_Alignas(void *)` (16 bytes) for tag preservation.

**Test-harness serializer + interpreter stack copying `void*` operands at
8-byte offsets (OpenSSL 3.6.2 `test/radix/terp.c`).** The same byte/offset
copy that clears tags appears on the **harness** side, where it is just as
much a real bug — not a test to be edited. OpenSSL's radix test harness has a
small bytecode serializer (`openc_alloc_space` / `SRDR_get_operand`) and a
downward-growing interpreter stack (`TERP_stk_push`/`pop`) that store `void*`
operands at **8-byte-aligned** offsets. On purecap a capability written to an
8-aligned slot loses its tag, so the operand later faults — first in print
(`strlen` over the untagged string) and then in execution
(`OPENSSL_LH_strhash`). The fix is a symmetric alignment on write **and**
read: round capability-sized operands and every stack slot up to 16 bytes so
the store/load keep the tag, guarded by `__CHERI_PURE_CAPABILITY__` with the
non-CHERI path unchanged. (This port also had to fix a latent
`TERP_stk_ensure_capacity` bug that only ever grew the stack once — unrelated
to CHERI but exposed by the re-run.) A harness that `memcpy`s or hand-copies
cap-sized operands at sub-16 offsets is a **tag-preservation fix**, not
assertion tampering — the automated test-tampering warning is a false positive
here; show the reviewer that the change is CHERI-guarded and leaves the
non-CHERI path byte-for-byte identical. `70-test_quic_radix.t` passes after.

**Save/restore of a capability-bearing struct through an under-aligned `char[]` buffer
(SQLite 3.53.2 `src/build.c`).** `sqlite3NestedParse` saves and restores the
capability-bearing `PARSE_TAIL` region of the `Parse` struct into a local `char[]` buffer
across a nested parse. The `memcpy` itself preserves tags only if **both** ends are 16-aligned;
a plain `char buf[N]` local is only 1-aligned, so restoring the saved bytes lands the
capabilities at an 8-ish offset and clears their tags (later CHERITAG on deref). The struct's
field offset and size were already 16-multiples — only the *save buffer* was under-aligned. Fix:
declare the save buffer `_Alignas(16)` (or copy a full `Parse` sub-struct instead of a raw byte
buffer) under `__CHERI_PURE_CAPABILITY__`. Rule: any scratch buffer that holds a copied
pointer-bearing struct must be 16-aligned, not just the structs at either end.

## AP20: Kernel IPC Offset Alternative

**Signal:** CHERITAG (0xa) — pointer sent through kernel IPC
**Fix:** Send offset, reconstruct from base:
```c
// Sender: ptrdiff_t offset = ptr - base; mq_send(mq, &offset, ...)
// Receiver: mq_receive(mq, &offset, ...); char *ptr = base + offset;
```
Simpler than full ring buffer. Requires shared base pointer.

## AP21: Virtual Base Pointer Pattern

**Signal:** CHERITAG (0xa) — `source - startIndex` goes out-of-bounds, clears tag
**Detect:** Common in compression libraries (lz4, zstd). Only manifests in continued mode.

**Fix:** Keep base in-bounds + separate integer adjustment:
```c
#ifdef __CHERI_PURE_CAPABILITY__
const BYTE *base = source;           // stays in-bounds
U32 const baseAdj = startIndex;
#else
const BYTE *base = source - startIndex;
U32 const baseAdj = 0;
#endif
// Index: (U32)(ip - base) + baseAdj
// Pointer: base + (ptrdiff_t)(int)(matchIndex - baseAdj)
```

**Alternative fix (address_set re-derivation):** When the virtual base is
consumed at dozens of downstream sites and the `baseAdj` approach would
require changes throughout, use `__builtin_cheri_address_set` to set the
virtual address while preserving the input capability's metadata:
```c
#ifdef __CHERI_PURE_CAPABILITY__
ptraddr_t ip_addr = __builtin_cheri_address_get(ip);
window->base = (const BYTE *)__builtin_cheri_address_set(
    ip, ip_addr - distanceFromBase);
#else
window->base = ip - distanceFromBase;
#endif
```
This preserves the capability's tag, bounds, and permissions from `ip`.
However, when `distanceFromBase` exceeds the capability's representable
range, the tag is still cleared -- requiring tag-loss recovery (see below).
**Measured limit (zstd v1.5.7 reopen):** Morello's representable range
*below* a capability's base is only ~`length/2` of the allocation (1 MB →
0.5 MB, 100 MB → 32 MB, 2 GB → 1 GB). So `address_set(ip, ip_addr -
distanceFromBase)` loses its tag whenever `distanceFromBase` exceeds about
half the source length — which is exactly what happens for a full-buffer
`refPrefix`/LDM match (prefix == most of, or all of, the source). **For
that case `address_set` is architecturally insufficient and silently
wrong** (see the zstd case study below): prefer the `baseAdj` transformation.

**lz4 1.10.0 case study (confirmed).** `LZ4_compress_generic_validated` in
`lib/lz4.c` has three virtual base pointers: `base` (source context),
`dictBase` (dictionary context), and `lowLimit` (for `withPrefix64k` mode).
All three require the same `baseAdj` / `dictBaseAdj` treatment across 12
sites in two search loops. The function also has `dictBase` computed as
`dictionary + dictSize - startIndex` -- the same subtraction-past-allocation
pattern. The fix is purely mechanical once the AP21 pattern is recognized:
replace every `base + matchIndex` with `base + (ptrdiff_t)(int)(matchIndex - baseAdj)`
and every `(U32)(ip - base)` with `(U32)(ip - base) + baseAdj`.

**Sibling-file coverage (lz4 1.10.0 re-port — highest-value lesson).** A
prior lz4 port fixed the AP21/AP22 virtual-base idiom in `lib/lz4.c` **only**.
`lib/lz4hc.c` (the high-compression codec) carries its OWN copies of the same
`prefixStart - dictLimit + index` virtual-base pattern — at sites 376, 434,
452, 905, 1075, 2188 plus an `LZ4MID` long-match site (~597). Those went
UNCOVERED and only faulted (CHERITAG 0xa) once the fuzzer's HC + dictionary
paths were actually exercised — the prior port's smoke test never reached them.
**Reusable rule: when a virtual-base / pointer-arithmetic anti-pattern appears
in a codec's main implementation file, grep EVERY sibling implementation file
for the same idiom before declaring the port done** (here `lz4.c` AND `lz4hc.c`;
analogously in any codec with per-mode implementation files). One file's fix
does not cover the family. The re-port used a single guarded
`LZ4HC_VBASE(prefixStart, dictLimit, idx)` reassociation macro for the lz4hc.c
sites, algebraically identical on non-CHERI.

**zstd v1.5.7 case study (confirmed, reopen 2026-10-23) -- the canonical
`baseAdj` transformation, and why `address_set` is NOT enough.**
zstd uses the same virtual base pattern as lz4 but across a much larger
surface. The *original* port used `address_set` throughout the compress side
plus six tag-loss recovery paths. **A reopen proved that approach silently
incorrect** and replaced the entire compress-side window with the canonical
`baseAdj` transformation (15 files, +576/-259).

**The silent-correctness bug `address_set` hides.** zstd stores
`window.base = src - dictLimit` (a virtual, out-of-bounds pointer). At the
source transition `dictLimit` is the prefix size, so `base = address_set(src,
src_addr - prefixSize)`. Because the representable range below base is only
~`src_len/2` (measured above), the tag **clears whenever the external prefix
exceeds about half the source.** The old tag-loss `resetToSrc` recovery then
sets `dictLimit = lowLimit = START` and `loadedDictEnd = 0`, which **DISCARDS
the entire external dictionary** — with **zero CHERI faults** (no trap, no
warning). A full-buffer `refPrefix`/LDM compress that should match the whole
prefix instead compresses to ratio ~1.0x (native ~11000x on the same input).
This is a *silent data/behavior divergence*, the most dangerous failure class:
a smoke test that only checks "round-trips OK" passes while compression is
completely broken.

**The robust fix — keep base/dictBase IN-BOUNDS + integer index-adjust.**
Keep `base` and `dictBase` as valid capabilities to their own real buffers,
and carry the virtual-base offset as separate `U32 baseAdj`/`dictBaseAdj`
integers. Two helpers translate between the window's index space and real
pointers:
```c
/* index of a live pointer within the window's virtual index space */
#define ZSTD_wIdx(ptr, base, adj)  ((U32)((ptr) - (base)) + (adj))
/* reconstruct a pointer from a virtual index; modular-U32 then S32
   sign-extend handles both forward offsets AND legitimate before-base
   (prefix) pointers */
#define ZSTD_wPtr(base, idx, adj)  ((base) + (ptrdiff_t)(S32)((U32)(idx) - (U32)(adj)))
```
On non-CHERI the adjustment is defined as `0`, so both collapse to exactly the
original `base + idx` / `(U32)(ip - base)` — zero effect off-Morello.
**Overflow correction then adjusts the ADJUSTMENTS, never the pointers:**
`ZSTD_window_correctOverflow` does `baseAdj -= correction; dictBaseAdj -=
correction` instead of `base += correction` — so the in-bounds capabilities
are never moved and never lose their tag, and the `resetToSrc` extDict-discard
path (and a secondary src-provenance `dictBase` re-derivation bug at
`zstd_compress_internal.h:1237/1277`) are *deleted*, not merely guarded.

**This fix is SYSTEMIC.** ~197 indexing sites across all five match finders
(`zstd_fast.c`, `zstd_double_fast.c`, `zstd_lazy.c` + row-hash,
`zstd_opt.c` + `dictMatchState`, `zstd_ldm.c`), the window helpers, and the
base-relative index computations (`loadDictionaryContent`, CDict attach,
`reduceTable`, `zstdmt_compress.c`) must be converted **consistently** — the
window's `base`/`baseAdj` is SHARED with the normal single-buffer path, so a
half-converted tree is wrong. Verify **zero regression against a native
same-ref oracle** every cycle (zstd's gate: 12/12 byte-identical at levels
1/3/9/19 × 3 inputs, plus a full-window `--ultra -22 --long=31` 1.2 GB
round-trip bit-identical). **`baseAdj` supersedes both the
`address_set`-virtual-base approach and any `ZSTD_CURRENT_MAX` window-cap
shortcut on the compress side.**

**Historical note — the superseded `address_set` + recovery approach.** The
following six sub-patterns and the tag-loss-recovery template describe the
*original* compress-side approach that `baseAdj` replaced. They remain
relevant to the **decompress / legacy (v04–v07) decoders**, which keep the
narrower `address_set` virtual-start rebuild because their prefix is bounded
and they never exceed representable range (a non-matching tail always
remains):

1. **Tag-loss recovery in overflow correction.** When a compression window
   overflows and `ZSTD_window_correctOverflow` resets indices, the base
   pointer may already have a cleared tag. Recovery requires re-deriving
   from a valid source capability (the current input `src`), not from the
   invalidated `window->base`. If the re-derivation distance still exceeds
   representable range, fall back to resetting the window to cover only
   the current input.

2. **LDM (Long Distance Matching) has its own window.** The LDM subsystem
   maintains a separate `ZSTD_window_t` that does NOT go through the same
   overflow correction path as the main window. Tag loss in the LDM window
   requires its own recovery path, including zeroing the LDM hash table
   and bucket offsets to prevent stale entries from referencing addresses
   relative to the now-invalid base.

3. **Dictionary loading creates tag loss.** When loading dictionary content,
   `ZSTD_window_update` is called before filling hash tables. If the
   dictionary allocation differs from the input allocation, the virtual
   base distance exceeds representable range and the tag is cleared.
   Recovery must happen between the window update and the hash table
   fill -- both for the main match-state window and the LDM window
   independently.

4. **CCtx reuse across frames.** When a compression context is reused for
   a new frame, stale window state from the previous frame can carry a
   tag-cleared base. Force index reset on every CCtx reuse to prevent
   virtual base drift across frames.

5. **Multi-threaded compression (zstdmt).** Each MT job updates the shared
   LDM window independently. Tag recovery is needed in both the serial
   state reset path (dictionary loading) and the per-job sequence
   generation path (input chunk processing).

6. **Window base offset consistency.** When recovering a tag-cleared base,
   setting `base = src` directly creates index inconsistency with
   `lowLimit = ZSTD_WINDOW_START_INDEX`. Must set
   `base = __builtin_cheri_address_set(src, src_addr - ZSTD_WINDOW_START_INDEX)`
   to maintain the invariant that `lowLimit` is a valid index into `base`.

**Tag-loss recovery template:**
```c
#ifdef __CHERI_PURE_CAPABILITY__
if (!__builtin_cheri_tag_get(window->base)) {
    /* Tag cleared -- re-derive from valid source capability */
    ptraddr_t src_addr = __builtin_cheri_address_get(src);
    window->base = (const BYTE *)__builtin_cheri_address_set(
        src, src_addr - ZSTD_WINDOW_START_INDEX);
    window->dictBase = window->base;
    window->dictLimit = ZSTD_WINDOW_START_INDEX;
    window->lowLimit  = ZSTD_WINDOW_START_INDEX;
    /* CRITICAL: clean hash/chain tables to prevent stale index lookups */
    ZSTD_cwksp_mark_tables_dirty(ws);
    ZSTD_cwksp_clean_tables(ws);
}
#endif
```

**Table cleaning is required for correctness.** After resetting window
state, hash/chain tables contain stale indices that were valid under the
old base but meaningless under the new base. If not zeroed,
`base[staleIndex]` points to arbitrary memory and crashes. Always pair
window state resets with table zeroing (e.g.,
`ZSTD_cwksp_mark_tables_dirty` + `ZSTD_cwksp_clean_tables`, or
equivalent).

**CORRECTION — do NOT lower `ZSTD_CURRENT_MAX` as a representability
shortcut.** The original port lowered `ZSTD_CURRENT_MAX` to 896 MB under
`__CHERI_PURE_CAPABILITY__` (from ~3 GB) to shrink the maximum virtual-base
offset. **The reopen removed this.** Capping the overflow-correction trigger
*caps the usable compression window*, which silently breaks large
`--ultra --long` (windowLog-31) round-trips — exactly the large-input cases a
hollow smoke test never reaches. `ZSTD_CURRENT_MAX` now stays at the full
upstream value (3500 MB / 2000 MB); the `baseAdj` transformation makes the
full window representable instead, with no behavior divergence from upstream.
A window cap is treating the symptom (an unrepresentable virtual base) by
shrinking the workload; `baseAdj` fixes the cause by never forming a virtual
base at all.

**CheriBSD discrepancy.** CheriBSD ports ships zstd with zero patches,
suggesting trivial difficulty. However, the CHERI Linux port with the
full test suite (including fuzzer with
`-DZSTD_WINDOW_OVERFLOW_CORRECT_FREQUENTLY=1`, dictionary training,
and multi-threaded compression) required 15 files and +576/-259 after the
reopen's `baseAdj` transformation.
The CheriBSD port likely uses FreeBSD's package, which may have
different test coverage or window sizes that do not trigger
representability issues at typical usage patterns. **Zero patches in
CheriBSD does NOT guarantee zero-modification on CHERI Linux with a
full test suite.**

**Decision tree: `baseAdj` vs `address_set` approach (corrected by the zstd
reopen).**
- **Use `baseAdj` (keep base/dictBase in-bounds + integer index-adjust) for
  any compress-side sliding window** — regardless of how many consumer sites
  there are. It is mechanical and systemic, but it is the ONLY approach that
  stays correct when the external prefix can exceed ~half the source
  (full-buffer `refPrefix`/LDM). The large site count (zstd: ~197) is a reason
  to budget a focused, oracle-checked session, NOT a reason to reach for
  `address_set`.
- **Use `address_set` virtual-start rebuild only where the virtual base is
  provably within representable range** — i.e. a *bounded* prefix with a
  guaranteed non-matching tail, as in the zstd/legacy **decompressor** paths.
  Do not use it for a compressor window: when the prefix can be the whole
  buffer, `address_set` clears the tag and the tag-loss recovery silently
  discards the dictionary (see the case study above).

## AP35: PyLong_FromVoidPtr Loses Capability

**Signal:** CHERITAG (0xa) — pointer stored as Python int, reconstructed with tag=0
**Applies to:** Any language runtime converting C pointers to language-level integers

**Fix:** Use `PyCapsule_New`/`PyCapsule_GetPointer` (stores actual C pointer without losing capability).

**CPython 3.13.3 ctypes dlopen-handle instance (the single biggest lever).** ctypes
stores the `dlopen` handle as `CDLL._handle`, a Python `int`, and rebuilds it with
`PyLong_AsVoidPtr` for every `dlsym`/`in_dll`/`dlclose`. On the null-DDC Morello-Linux
target the rebuilt handle is untagged, so the plain `dll.func` idiom faults `dlsym` and
**~20 `test_ctypes` submodules crash from that ONE site.** Fix exactly as above:
`py_dl_open` returns a `PyCapsule` carrying the real `void *` (`_ctypes_dlhandle_new`),
recovered via `_ctypes_dlhandle_get` at each use site; off-CHERI it still returns a
`PyLong`, behavior identical. This is the canonical AP35 fix, and the broader platform
reason it is *mandatory* (rather than one of several options) is **AP81** — on a null-DDC
platform there is no DDC to launder the integer back into a pointer, so the `PyCapsule`
route is the ONLY correct one.

## AP36: Arena/Pool Allocator Alignment Below 16

**Signal:** BUS_ADRALN — structs with pointer fields at 8-byte-aligned arena addresses
**Detect:** grep for `ARENA_ALIGNMENT`, `POOL_ALIGNMENT`, `alignof(max_align_t)`

**Fix:**
```c
#if defined(__CHERI_PURE_CAPABILITY__)
#define ARENA_ALIGNMENT 16
#else
#define ARENA_ALIGNMENT 8
#endif
```

**APR pool case study (httpd 2.5-dev / APR 2.x):**
`APR_ALIGN_DEFAULT` in `srclib/apr/include/apr_general.h` is the
arena-alignment knob for every APR pool sub-allocation in the entire
httpd process. Pristine value is 8; under purecap it must be 16. This
one-line fix is the single most impactful change in the whole
httpd/APR port — without it httpd faults during option parsing
(`./httpd -V`) with BUS_ADRALN, well before any HTTP code runs. Pair
this fix with the matching `apr_uintptr_t` typedef cascade in
`apr.h.in` (AP01/AP11) — the typedef otherwise silently selects the
32-bit branch when `APR_SIZEOF_VOIDP == 16`.

**PostgreSQL `ALLOC_MINBITS` case study.** PostgreSQL's `aset.c`
allocator uses `ALLOC_MINBITS` (default 3 → 8-byte minimum chunk)
to pick the smallest chunk size. Under purecap this rounds capability
allocations down below 16 bytes and silently clears tags on
capability-bearing structs. Bump to `ALLOC_MINBITS = 4` (16-byte
minimum) under `__CHERI_PURE_CAPABILITY__`. Same fix class as
`ARENA_ALIGNMENT 8 → 16`; postgres just spells it as a bit-shift
exponent.

## AP40: Pointers in MAP_SHARED Memory

**Signal:** CHERIPERM (0xd) — pointer stored to MAP_SHARED, tag silently cleared on read-back
**Detect:** grep for `MAP_SHARED`, `shmat`, shared memory structs with pointer fields

**Fix:** Convert pointer fields to integer offsets:
```c
typedef size_t ShmemPtr;
static char *ShmemPtrBase;  // set once at attach
#define ShmemPtrFromPtr(ptr)    ((ShmemPtr)((char*)(ptr) - ShmemPtrBase))
#define ShmemPtrLoad(sp, type)  ((type)__builtin_cheri_address_set( \
        ShmemPtrBase, (ptraddr_t)((char*)ShmemPtrBase + (sp))))
```
Affects: nginx slab allocator, PostgreSQL shared memory (~50 files).

**PostgreSQL REL_18_4 full-server boot milestone (CONFIRMED landmark).**
The first CHERI purecap PostgreSQL *server* to complete `initdb` and
boot `postgres --single` (SELECT 1 → "1"), 0 CHERI faults, on a
CHERI-Linux/musl kernel where MAP_SHARED cannot carry capabilities
(see **AP58**). Achieved via a full **offset-from-base rework of every
shmem pointer field** — ~76 files, 27 commits — spanning dynahash,
SLRU, lockmgr, procarray, PGPROC (`proc->sem`), backend_status, SISeg,
autovacuum, twophase, pgstat, syncscan, and AIO. This is a confirming
landmark instance for both AP40 (the layout fix) and AP58 (the platform
fact that mandates it); the exhaustive mechanism table in the port's
`AP58-REPROBE.md` (SysV / file-backed / PROT_CAP / tagged-addr /
laundering all fail) is the authoritative evidence. **Key lesson: the
"unbounded tail" was actually bounded.** A disciplined *static
inventory* of shmem pointer stores showed only a handful of structs
remained; the apparent non-termination seen in the earlier
whole-subsystem attempt (metric flat at ~25 faults for 11 cycles) was
partly build-artifact noise (see the debugging chapter on cross-TU
instrumentation), not a genuinely infinite per-field tail. Attack the
scattered per-field tail one frontier at a time from a clean tree.

**Parallel-query DSM is a FINITE, tractable cluster — not an unbounded
tail (REL_18_4 multiuser milestone, confirmed).** Extending the boot
milestone to a real multiuser postmaster + parallel query surfaced a
*bounded* set of shmem-pointer stores in the parallel-DSM setup call
chain (`ExecGather → InitializeParallelDSM`), all CHERIPERM (0xd), all
closed with the same offset-from-base / `sh_ptr` discipline:

- **`parallel.c`** — `FixedParallelState` lives in the parallel DSM.
  The leader `PGPROC *parallel_leader_pgproc = MyProc` store faulted;
  drop the pointer field entirely and re-derive the leader via
  `GetPGProcByNumber(parallel_leader_proc_number)` at read sites (the
  ProcNumber was already stored). The `serializable_xact_handle` field
  changed from `void *` to a shmem-relative `sh_ptr` (`sh_ptr_store` /
  `SH_PTR`). Commit `2741e0d5efb`.
- **`shm_mq.c`** — the DSM tuple queue stored `PGPROC *mq_receiver` /
  `mq_sender` (~14 sites). Both became `sh_ptr` (PGPROCs live in the
  main shared segment); every store → `sh_ptr_store`, read →
  `SH_PTR(PGPROC,)`, NULL init/test → `sh_ptr_store(...,NULL)` /
  `sh_ptr_is_null`. Commit `b8764aa994d`.
- **`method_worker.c`** — the AIO worker slot stored `latch = MyLatch`
  (a `Latch *` capability) into shmem. Store the owner's `ProcNumber`
  and re-derive `&GetPGProcByNumber(procno)->procLatch` from the
  process-local ProcArray base at use time. Commit `7f766626c9a`.

**The AP58 "unbounded tail" fear was OVERCOME.** The defining signature
of a bounded cluster (vs the AP58 ceiling) is that after the *last* store
in the call chain is converted, the exercising test goes GREEN — here the
`numeric` parallel-aggregate test's fault series was `1 → 1 → 1 → 0`
(each fix uncovered the next store in the *same* call chain, then done).
The AP58 unbounded tail would instead keep surfacing new sites with no
test ever passing. One test, one call chain, three stores, closed. Attack
a suspected AP58 tail as a finite set of sites closed by offset-from-base
/ `sh_ptr` discipline before accepting it as a true ceiling.

**PostgreSQL ShmemPtr typedef pattern.** The canonical postgres
header lives at `src/include/storage/shmem_ptr.h`; companion
`src/include/storage/shm_dlist.h` provides an integer-offset doubly-
linked list (analogue of nginx's `ngx_shm_queue_t`) used by sync-
replication wait queues and similar. Subsystems converted: PGPROC /
lock / lwlock / predicate, SLRU + WAL, buffer manager, shared
invalidation, dynahash, backend status & stats, replication, AIO.
Function-pointer fields cannot live in MAP_SHARED at all — postgres
disables AIO io_uring and forces `io_method=sync` rather than
threading ShmemPtr through the AIO state machine.

**nginx-style derivative idioms** (used in nginx 1.29.7 across slab,
limit_conn, limit_req, upstream_zone):

1. **Parallel "shm" struct types** — `ngx_shm_rbtree_t`,
   `ngx_shm_rbtree_node_t`, `ngx_shm_queue_t` whose link fields are
   integer offsets (`ngx_shm_addr_t = size_t`). Insert/delete/iterate
   re-derive capabilities via
   `ngx_shm_ptr(base, addr) = __builtin_cheri_address_set(base, addr)`.
   Function pointers can never live in MAP_SHARED — pass callbacks as
   parameters at each call site instead of storing them in the struct.
2. **Tag-based discriminator for dual-context structs** — when a
   single struct must work in MAP_SHARED *and* process-local memory
   (e.g., nginx `ngx_shmtx`), store a `void *shm_base` and use
   `__builtin_cheri_tag_get(shm_base)`: tag=0 means MAP_SHARED
   (re-derive from `(void *)mtx`); tag=1 means process-local (use
   `shm_base` directly). Avoids API churn — the same `_lock()` /
   `_unlock()` calls work in both contexts.

**nginx 1.30.2 comprehensive-module re-open — the offset conversion is
PER-CONSUMER, and a near-identical subsystem is a near-identical port.**
Extending the shm-only nginx port to the full module set surfaced three
more MAP_SHARED consumers that each needed the *same* `ngx_shm_rbtree_*` /
`ngx_shm_queue_*` / `ngx_shm_pset` offset treatment the first pass applied
to limit_conn / the SSL session cache:

- **The OCSP stapling response cache** (`ngx_event_openssl_stapling.c`,
  `ngx_ssl_ocsp_cache_node_t`) — an embedded rbtree + queue in a slab zone,
  never offset-converted → CHERIPERM(0xd) in `ngx_ssl_ocsp_cache_init`. The
  fix is a direct mirror of the SSL session cache in `ngx_event_openssl.c`
  (cache_init + lookup + store through the shm API).
- **Binary `geo`** base (`ngx_http_geo_module.c` / `ngx_stream_geo_module.c`)
  — the create side stored a tagged `data` capability into a `MAP_SHARED`
  file mapping (CHERIPERM; the HTTP side survived only by dead-store
  elision), and the load side re-derived offsets into tag-0 pointers
  (CHERITAG at request time). Fix: clear `data`, store the offset, and
  re-derive `(u_char*)base + (size_t)offset` from the valid mapping cap.
- **The entire `src/stream/` subsystem** is a near-exact copy of the
  already-ported `src/http/` side — upstream-zone peers, limit_conn, log,
  geo, and the balancers. The fix was to **mirror the committed HTTP-side
  helpers** (`ngx_shm_rbtree_*` / `ngx_shm_queue_*` / `ngx_rr_deref` /
  `ngx_shm_pset`, the per-worker resolve-ctx relocation of AP71, the
  explicit `(prev,peer)` walk of AP72, the AP48 `socklen` copies), **not new
  research.** See the nginx project notes for the "twin-subsystem" porting
  method.

**APR RMM (Apache httpd) -- framework-native offset API.** When the
shared-memory framework already provides offset/address conversion
functions, use them directly instead of inventing custom typedefs.
Apache's `apr_rmm_offset_get(rmm, ptr)` returns `apr_rmm_off_t`
(integer offset) and `apr_rmm_addr_get(rmm, offset)` reconstructs
the pointer. In `mod_auth_digest`, replace `client_entry *next` and
`client_entry **table` with `apr_rmm_off_t next_off` /
`apr_rmm_off_t table_off`, and add accessor macros that call the APR
RMM API. Confirmed in httpd 2.4.67: 12/12 tests, 0 CHERI faults.

See AP46 for the related operational gotcha (bulk memcpy of a
ptr-bearing struct into MAP_SHARED) and AP47 (choosing the wrong
derivation base when the data spans pool blocks). See **AP58** for the
architecture-level reason this conversion is *mandatory* (not merely a
cross-process-provenance nicety) on CHERI-Linux/Morello-musl: the kernel
strips LOAD/STORE_CAP from every shared mapping, so a capability
*cannot be stored at all* — the fault fires even in a single process.
See **AP60** for the runtime-path extension: even after every
*shmem-init* pointer field is converted, a subsystem can still store a
live handle/iovec capability into shmem-resident state on the *runtime*
I/O path, faulting only when a real backend does work.

## AP60: Runtime Handle / iovec Capability Stored into Shmem-Resident Per-Backend State

**Signal:** CHERIPERM (0xd) at the store — but *only when a real
backend performs I/O*, not during shared-memory init. A port can pass
the entire `initdb` / `postgres --boot` bootstrap (all the AP40
shmem-init dclist heads and pointer fields converted) and still fault
at the first real backend I/O (e.g. `postgres --single` loading
catalogs).
**Detect:** grep for runtime stores of a live handle pointer or an
iovec-array base into a `ShmemInitStruct`-backed per-process slot
(e.g. `backend_state[MyProcNumber].field = ptr;`). The distinguishing
symptom is *phase*: `--boot` succeeds, the fault appears at first
backend work.

**Anti-pattern (PostgreSQL AIO runtime path).** Beyond the shmem-init
dclist heads covered by AP40 (`dclist_init(&bs->idle_ios)` in
`aio_init.c`), the AIO *runtime* path in `aio.c` stores a live
`PgAioHandle *` and iovec-array base pointers into
`pgaio_backend_state[MyProcNumber]` — which is shmem-resident — during
I/O acquire/submit:
```c
/* WRONG — stores a capability into StoreCap-less shmem at runtime */
pgaio_my_backend->handed_out_io = ioh;   /* CHERIPERM(0xd) on real I/O */
```
This is reached at `postgres --single` catalog load, not during
`--boot`, so it hides behind a green bootstrap.

**Fix:** store the handle *index* into the process-local
`pgaio_ctl->io_handles` base and re-derive the pointer at use time;
keep iovec storage process-local (a shadow array), never in the shared
segment:
```c
/* RIGHT — store an index; re-derive from a process-local base */
pgaio_my_backend->handed_out_io_idx = ioh - pgaio_ctl->io_handles;
/* on use: */
PgAioHandle *ioh = &pgaio_ctl->io_handles[pgaio_my_backend->handed_out_io_idx];
```

**Relationship to AP40.** Mechanically this *is* the AP40 fix
(store an index/offset, re-derive from a process-local full-perm base).
AP60 exists to make the **runtime-vs-init distinction** explicit: a
project can convert every shmem-init pointer field, pass `--boot`
cleanly, and still fault at first real backend I/O because a *runtime*
handout path stores a fresh capability into the same StoreCap-less
segment. When triaging an AP40 port, audit the runtime I/O / handle
handout paths separately from the init paths. Found in PostgreSQL
REL_18_4 `src/backend/storage/aio/aio.c` (`pgaio_io_acquire_nb`
handle-handout + iovec base), fixed in commits
`a2fe8de904b` / `c65dbf92b76`.

**AIO worker-slot latch (multiuser extension, commit `7f766626c9a`).**
The multiuser milestone surfaced one more AP60 site: the AIO worker
registration in `method_worker.c` (`pgaio_worker_register`) stored
`workers[].latch = MyLatch` — a live `Latch *` capability — into the
shmem-resident worker-slot array, faulting CHERIPERM (0xd) when a worker
was registered. Fix per the AP40/AP60 pattern: store the owner's
`ProcNumber` in the slot and re-derive
`&GetPGProcByNumber(procno)->procLatch` from the process-local ProcArray
base at use time (new helper `pgaio_worker_slot_latch()`).

**io_method=sync avoids a distinct cross-process capability path
(commit `9cd9a92baa9`).** Separately from the shmem *store* faults above,
the worker / io_uring AIO methods have a **different process** perform
the read/write using the *submitter's* iovec, whose `iov_base` is a live
data-buffer capability. That capability cannot cross the process boundary
through StoreCap-less shmem — the worker faults **CHERITAG (0xa)** in
`pg_preadv` (`aio_io.c:128`). `pgaio_iovecs` is process-local by
construction and valid only when the filling backend also consumes it —
true for `sync`, not `worker`/`io_uring`. Default `io_method=sync` under
`__CHERI_PURE_CAPABILITY__` (in `src/include/storage/aio.h`
`DEFAULT_IO_METHOD`). This is functional parity, **not** a scope
reduction: `sync` is a fully-supported upstream method that performs each
I/O correctly in the requesting backend — identical DB semantics, only
the *scheduling* differs (analogous to disabling JIT under purecap). See
also **AP58** (the same MAP_SHARED-cannot-carry-capabilities ceiling).
Note: `aio.h` is a header — a clean rebuild of `guc_tables.o` is required
for the default to take effect (stale `.deps` miss it; `postgres -C
io_method` then reports `sync`).

## AP58: MAP_SHARED Mappings Cannot Carry Capabilities At All (Kernel Strips LOAD/STORE_CAP)

**Signal:** CHERIPERM (0xd) on the *first* capability store (or load) into
a `MAP_SHARED` segment — **even in a single process, with no fork and no
second reader**. This is the key discriminator from AP40's usual framing:
the fault is not about a capability being invalid in another address space,
it is that the store instruction itself is denied by the mapping's
permissions.

**Detect:** grep for `MAP_SHARED` mmap sites that store pointers (or
pointer-bearing structs) into the resulting mapping. To confirm at the
hardware level, mmap the segment and decode the backing capability's
permission bits — `LOAD_CAP` and `STORE_CAP` will be absent.

**Root cause (hardware-probed on CHERI-Linux/Morello-musl).** This kernel
strips `LOAD_CAP` + `STORE_CAP` + `STORE_LOCAL_CAP` from the backing
capability of *every* shared mapping, by *every* mechanism available.
Capability tags fundamentally cannot persist in a page shared across
address spaces on this platform. A standalone purecap probe measured the
decoded Morello permission bits:

| Mapping | perms | LOAD_CAP / STORE_CAP | Result |
|---------|-------|----------------------|--------|
| `MAP_PRIVATE\|ANON` | `0x37045` | 1 / 1 | cap store SURVIVES (readback tag=1) |
| `MAP_SHARED\|ANON` | `0x30005` | 0 / 0 | cap store FAULTS `si_code=0xd` |
| `MAP_SHARED\|ANON` + `PROT_MAX(rwx)` | `0x38207` | 0 / 0 | FAULTS |
| `MAP_SHARED_VALIDATE\|ANON` | — | — | `mmap` EINVAL (unsupported on this kernel) |
| `mprotect(rw)` after mapping | unchanged | 0 / 0 | FAULTS |
| `memfd_create` + `MAP_SHARED` | `0x30005` | 0 / 0 | FAULTS |
| `shm_open` (POSIX) + `MAP_SHARED` | `0x30005` | 0 / 0 | FAULTS |

There is **no mmap flag, prot, personality, or shm object** on this kernel
that grants `STORE_CAP` to a shared mapping. And "map `MAP_PRIVATE`, share
via fork" is *also* not a route: `MAP_PRIVATE` has `STORE_CAP`, but a
capability stored by the parent reads back **tag=0** in a forked child
(copy-on-write is per-address-space).

**Consequence — there is no "wholesale" fix.** A common first instinct is
to make the shared segment carry capabilities with a few-line mmap-flag
change so no per-field conversion is needed. On this platform that is
**architecturally impossible** (proven above). The *only* correct mechanism
is the AP40 one: store integer offsets in shared memory and re-derive
`base + offset` on access from a process-local, full-permission base
capability (e.g. PostgreSQL's `ShmemBase` via `relptr.h`), never storing a
capability through the derived (StoreCap-less) pointer.

```c
/* WRONG — stores a capability into the StoreCap-less shared segment */
shmem_struct->next = ptr;              /* CHERIPERM(0xd) at this store */

/* RIGHT — store an offset; re-derive on read from a local full-perm base */
shmem_struct->next_off = (Size)((char *)ptr - ShmemBase) + 1;   /* 0 == NULL */
T *next = (T *)(ShmemBase + shmem_struct->next_off - 1);         /* on access */
```

**Diagnostic tell that offset math is right but the base is wrong:** a
too-narrow base capability flips the fault from CHERIPERM(0xd) to
CHERIBNDERR(0xc). A `0xd → 0xc` change means the offset arithmetic is
correct but the base capability's *bounds* do not span the whole segment.

**Distinct from AP40.** AP40 is the *storage-layout fix* (which fields
become offsets and how to re-derive them). AP58 is the *platform fact* that
motivates it and rules out any capability-carrying shared mapping — and the
reason the AP40 fault appears even single-process. Cite AP58 when a
reviewer asks "why not just make the shared segment hold capabilities?"

A second, distinct manifestation is the *cross-process iovec*: even in
a fully-converted tree, the worker/io_uring AIO methods have a different
process perform I/O using the submitter's data-buffer capability, which
cannot cross the process boundary through StoreCap-less shmem — see
**AP60** for the `io_method=sync` resolution.

Confirmed by: PostgreSQL REL_18_4 **multiuser milestone (achieved)** — a
live `pg_ctl` postmaster reaches "ready to accept connections", serves
concurrent psql sessions and parallel query, and passes the core-datatype
pg_regress subset (incl. TOAST), 0 CHERI faults; superseding the earlier
**full-server boot milestone** (`initdb` completes and `postgres --single`
boots and runs `SELECT 1`, 0 CHERI faults) after a complete
offset-from-base rework of every shmem pointer field (see AP40's REL_18_4
landmark note; ~76 files, 27 commits). The ceiling was re-probed exhaustively in the port's
`AP58-REPROBE.md`: SysV `shmat`, file-backed `MAP_SHARED` (regular fs +
tmpfs), `PROT_CAP_INVOKE` / `PROT_MAX`, `prctl(PR_SET_TAGGED_ADDR_CTRL)`,
and capability laundering **all** fail to grant `STORE_CAP` — every real
shared mapping returns `perms=0x30005` (STORECAP=0) and faults `0xd` on a
capability store, while the forge attempt faults `0xa` (tag cleared by
monotonicity). Earlier standalone probes (`probe.c`, `probe2.c`, both
`EF_AARCH64_CHERI_PURECAP`) plus a GDB core-dump reading of a shmem
capability perm field `0xc0014000` (vs a full data cap's `0xdc104000`)
corroborate. VERDICT: CEILING-CONFIRMED across *all* shared-memory
backings, not just anonymous `MAP_SHARED`.

**Confirmed by: Apache httpd 2.4.67 full/DSO reopen — the scoreboard
`worker_score.tid` field.** The threaded MPMs store each worker's thread id
(`apr_os_thread_t`, i.e. `pthread_t` = a 16-byte capability on purecap) into
the `MAP_SHARED` scoreboard: `include/scoreboard.h` declares the field, and
`server/mpm/event/event.c` + `server/mpm/worker/worker.c` write it at thread
start via `apr_os_thread_current()`. The capability store into the scoreboard
faults CHERIPERM (0xd) on the very first worker — single process, no second
reader — exactly the AP58 discriminator. Because `tid` is **display/logging
only** (mod_status etc.) and is never dereferenced, the fix is simply to store
the address, not the capability: re-type the field to `apr_uint64_t` under
`__CHERI_PURE_CAPABILITY__` and store `(apr_uint64_t)(ptraddr_t)apr_os_thread_current()`.
This also resolves the **AP46** read side (the scoreboard's bulk
`memcpy(worker_score)` no longer copies a tagged field). The fault is **live
only under the worker/event MPMs** — prefork never writes `tid`. Verified 0
CHERI faults across the full Perl Apache::Test suite under both event and
prefork (9459/9459, reproducible in Docker).

## AP44: Constant-Time Branchless Pointer-Select via Integer Mask

**Signal:** CHERITAG (0xa) on dereference of selected pointer
**Detect:** `-Wcheri-capability-misuse`; grep for `(size_t)t[0] & MASK`,
`off_on_addr`, or any constant-time table-of-masks idiom in big-int /
crypto code.

**Anti-pattern (constant-time crypto idiom):**
```c
static const size_t off_on_addr[2] = { (size_t)0 - 1, (size_t)0 };
sp_int *r = (sp_int *)(((size_t)t[0] & off_on_addr[idx ^ 1]) +
                       ((size_t)t[1] & off_on_addr[idx]));
```
Used to pick between two precomputed table entries without branching
(RSA window exponentiation, Montgomery ladders, blinded ECC). The
128-bit capability AND'd with a 64-bit mask drops the upper half and
the tag.

**Fix:** Re-derive a tagged capability via `__builtin_cheri_address_set()`
from a same-provenance source pointer; keep the address computation
itself branchless to preserve constant-time properties.

```c
#ifdef __CHERI_PURE_CAPABILITY__
#define SP_CT_PTR_SEL(t, idx) \
    ((sp_int *)__builtin_cheri_address_set((t)[0], \
        (((size_t)__builtin_cheri_address_get((t)[0])) & off_on_addr[(idx) ^ 1]) + \
        (((size_t)__builtin_cheri_address_get((t)[1])) & off_on_addr[(idx)])))
#else
#define SP_CT_PTR_SEL(t, idx) \
    ((sp_int *)(((size_t)(t)[0] & off_on_addr[(idx) ^ 1]) + \
                ((size_t)(t)[1] & off_on_addr[(idx)])))
#endif
```

Distinct from AP15 (single-pointer low-bit tagging). Source pointers
must share allocation provenance — if not, accept timing leakage on
CHERI and use a branched select inside `#ifdef __CHERI_PURE_CAPABILITY__`.

**Cross-allocation trap (wolfSSL `sakke.c`).** When the two candidate
pointers point into **separate** heap allocations (e.g., independently
`XMALLOC`'d `ecc_point c[0]` and `c[1]`), the
`__builtin_cheri_address_set(c[0], addr_into_c[1])` re-derivation
inherits `c[0]`'s bounds, which do not cover `c[1]`'s address range
— the very first deref is CHERIBNDERR (0xc). **Fix for separate
allocations:** use data-dependent array indexing `c[j^1]` instead of
address-mask re-derivation. The index computation `j^1` is
constant-time (XOR on the secret bit), so the select remains
branchless:
```c
#ifdef __CHERI_PURE_CAPABILITY__
    /* Separate allocations — re-derivation would cross bounds.
     * c[j^1] is a data-dependent load, constant-time on j. */
    mp_copy(c[2]->x, c[j^1]->x);
    mp_copy(c[2]->y, c[j^1]->y);
#else
    mp_copy(c[2]->x,
        (mp_int*)(((wc_ptr_t)c[0]->x & wc_off_on_addr[j]) +
                  ((wc_ptr_t)c[1]->x & wc_off_on_addr[j^1])));
    /* ...etc */
#endif
```
**Decision rule:** if the source pointers share a contiguous
allocation (e.g., `t[]` sub-pointers into one `sp_int` array), use
`__builtin_cheri_address_set` re-derivation. If they point into
separate allocations, use array indexing.

Affects: wolfSSL `sp_int.c` (active, contiguous), wolfSSL `sakke.c`
(active, separate allocations), wolfSSL `tfm.c` (only with
`--enable-fastmath`). Watch for the same idiom in mbedTLS, libsodium,
BoringSSL big-int code.

## AP45: Large THREAD_LS_T Arrays Exceed musl TLS Capability Bounds

**Signal:** CHERITAG (0xa) or CHERIBNDERR (0xc) on access to any
thread-local array element past the first, or on any field of a
large thread-local struct.
**Detect:** grep for `THREAD_LS_T`, `__thread`, `_Thread_local`
definitions where the sum `N * sizeof(element)` exceeds ~1 KB.

**Anti-pattern (big thread-local state):**
```c
/* wolfcrypt/src/ecc.c — fp_cache is ~77 KB total */
static THREAD_LS_T fp_cache_t fp_cache[FP_ENTRIES];

/* wolfcrypt/src/logging.c — wc_errors is several hundred bytes */
static THREAD_LS_T wc_errors_t wc_errors;
```

musl purecap's TLS allocator installs a capability whose bounds may
not span the entire TLS block once a single object crosses ~1 KB.
Indexed access past the first slot (or any field of a large struct)
traps with CHERITAG or CHERIBNDERR even though the object is one
contiguous allocation.

**Fix:** Convert to a thread-local *pointer* lazily allocated on the
heap. The heap allocation carries correct capability bounds spanning
the whole object:

```c
static THREAD_LS_T fp_cache_t *fp_cache_ptr = NULL;

static fp_cache_t *fp_cache_ensure(void) {
    if (fp_cache_ptr == NULL) {
        fp_cache_ptr = (fp_cache_t *)XMALLOC(
            sizeof(fp_cache_t) * FP_ENTRIES, NULL, DYNAMIC_TYPE_TMP_BUFFER);
        if (fp_cache_ptr != NULL)
            XMEMSET(fp_cache_ptr, 0, sizeof(fp_cache_t) * FP_ENTRIES);
    }
    return fp_cache_ptr;
}

void wc_ecc_fp_free_cache(void) {
    if (fp_cache_ptr != NULL) {
        XFREE(fp_cache_ptr, NULL, DYNAMIC_TYPE_TMP_BUFFER);
        fp_cache_ptr = NULL;
    }
}
```

Call `fp_cache_ensure()` in place of `&fp_cache[...]`; free on
thread exit / library cleanup. For read-mostly state (`wc_errors`),
use a zero-init sentinel fallback so read paths don't need to
allocate.

**What to grep for:**
```bash
grep -rnE 'THREAD_LS_T|__thread|_Thread_local' --include='*.c' \
    --include='*.h' | grep -E '\[[0-9]+\]' | head
```
Then for each hit sum `N * sizeof(element)`; anything approaching or
exceeding 1 KB is a candidate.

Distinct from AP14 (pthread stack size, not TLS). Precedent: same
heap-allocation workaround used in the PHP and Apache httpd ports.
Affects: wolfSSL 5.9.1 `wolfcrypt/src/ecc.c` (`fp_cache[FP_ENTRIES]`,
~77 KB) and `wolfcrypt/src/logging.c` (`wc_errors`).

## AP46: Bulk memcpy of Pointer-Bearing Struct into MAP_SHARED

**Signal:** CHERITAG (0xa) on later use of any capability-sized field
of the destination — *not* on the memcpy itself
**Detect:** grep for `memcpy.*sizeof.*struct` where the destination
buffer is slab/shm-allocated and the struct contains pointer or
`uintptr_t` fields

`memcpy()` performs capability-granularity stores when the source and
destination are 16-aligned and the size is a multiple of 16. On
MAP_SHARED memory (which lacks `PERM_STORE_CAP`), every
capability-width store silently clears the tag. Result: a
byte-identical destination whose tagged fields are now invalid
capabilities.

**Anti-pattern (nginx upstream zone module):**
```c
/* Source struct lives in pool memory (full caps),
   destination is in slab (MAP_SHARED). */
ngx_memcpy(slab_dst, pool_src, sizeof(ngx_http_upstream_rr_peer_t));
/* slab_dst->name.data, slab_dst->server.data, etc. all have tag=0 */
```

**Fix:** Copy individual scalar fields, using shm-writer macros for
any pointer-like field. Never bulk-memcpy a struct that contains
capabilities into MAP_SHARED:
```c
slab_dst->socklen = pool_src->socklen;
slab_dst->weight  = pool_src->weight;
ngx_rrpeer_set_sockaddr(slab_dst, pool_src->sockaddr, pool_src->socklen);
ngx_rrpeer_set_name_data(slab_dst, ...);   /* writes integer offset */
slab_dst->name.len = pool_src->name.len;
/* ...etc, one scalar field at a time. */
```

Distinct from AP16 (byte-by-byte struct copy on non-shared memory)
and AP40 (storage layout — what types fields *should* be). AP46 is
the operational rule: even if every field has been re-typed
correctly, a single `memcpy` of a struct that *also contains*
pointer fields into MAP_SHARED is fatal. Found in: nginx 1.29.7
`ngx_http_upstream_zone_module.c`.

**PostgreSQL `SharedRecordTableKey` dshash key (REL_18_4 multiuser,
commit `9bd8960c985`).** A textbook AP46 in a dshash key: the record
typecache key is a
```c
union { TupleDesc local_tupdesc;      /* 16-byte tagged capability */
        dsa_pointer shared_tupdesc; } /* 8-byte offset */
```
plus a `bool`. On `dshash_find_or_insert` the generic `dshash_memcpy`
bulk-copied the *local* form — a tagged `TupleDesc` capability — into the
DSA (which is MAP_SHARED), faulting **CHERIPERM (0xd)**. Fix: a
record-table-specific `shared_record_table_copy` that copies the `shared`
flag and stores the union as a *scalar* `(dsa_pointer)(ptraddr_t)`, never
a capability. (The caller immediately overwrites the entry to the true
`shared` form under the same partition lock, so the transient local copy
is never dereferenced.) Found in `src/backend/utils/cache/typcache.c`.

**Correction — do NOT "fix" pure-scalar-key copies on a false premise.**
A tempting over-correction is to byte-copy *every* dshash/DSA key on the
theory that "a scalar memcpy into MAP_SHARED faults." **It does not.**
MAP_SHARED strips only `Permit_Store_Cap` — it retains `Permit_Store`, so
storing plain integers/scalars into it is fine (this is exactly why the
offset-from-base discipline works at all). Only a copy that carries a
*tagged capability* (like the union's `local_tupdesc` form above) faults.
Byte-copying a genuinely scalar key adds churn with zero benefit and can
mask the real capability-bearing site. Fix only the copies that move a
capability into the shared segment.

## AP47: Cross-Pool-Block Capability Derivation Base

**Signal:** CHERIBNDERR (0xc) on access to an array element when the
address is computed from a *neighbouring* allocation rather than the
array's own allocation
**Detect:** allocators (pools, arenas) that hand out blocks; outer
struct holds an array of inner structs; outer struct and array
reached via separate allocator calls

If you derive a pointer to the array via the outer struct's address
(e.g., `__builtin_cheri_address_set((void*)peers, addr_of_peer)`),
the new capability inherits the outer struct's *bounds*. When the
array lives in a different pool block, that bounds window does not
cover the array's address range — the very first deref is OOB.

**Fix:** Store a full capability to the array as a separate field on
the outer struct, and use *that* as the derivation base:
```c
typedef struct {
    void               *pool_peers_base;   /* full cap to peer array */
    ngx_shm_addr_t      peer_addr;         /* integer offset (shm path) */
    ...
} ngx_http_upstream_rr_peers_t;

#define ngx_rrpeers_peer(peers, i) \
    ((ngx_http_upstream_rr_peer_t *)((char *)(peers)->pool_peers_base \
                                    + (i) * sizeof(ngx_http_upstream_rr_peer_t)))
```

When the data lives in MAP_SHARED, use the slab pool base instead.
The general rule: the derivation base must be a capability whose
*bounds* span the target object. The outer struct's address is a
seductive but wrong choice whenever the array can land in a
different pool block.

Distinct from AP18 (`container_of` subobject bounds) and AP25
(nested member access). Those concern bounds tightening *within* a
known allocation; AP47 concerns choosing the wrong allocation
entirely. Found in: nginx 1.29.7 round-robin upstream
(`pool_peers_base` field added to `ngx_http_upstream_rr_peers_t`).

## AP48: Copy Size Must Match Actual Object, Not Union/Max Size

**Signal:** CHERIBNDERR (0xc) on the `memcpy` itself, when the
source pointer sits near the end of an allocation block and the
copy length exceeds the source's remaining capability bounds
**Detect:** grep for `memcpy.*sizeof.*sockaddr_storage`,
`sizeof(union ...)`, or any pattern that copies the maximum size of
a discriminated union/variant when only the active member is valid

A `sockaddr` pointer commonly points at a small struct (16 bytes for
IPv4, 28 for IPv6) but is typed as `struct sockaddr *`. Code that
does `memcpy(dst, src, sizeof(union sockaddr_t))` (where the union
is sized for the worst case, e.g., 110+ bytes for `sockaddr_un`)
reads past the actual object. On conventional hardware the read is
harmless; under CHERI, if `src` was placed near the end of a pool
block with only ~48 bytes of headroom, the copy traps with
CHERIBNDERR before it completes.

**Fix:** Copy only the bytes that belong to the active variant —
e.g., `socklen` for sockaddrs:
```c
ngx_rrpeer_set_sockaddr(slab_dst, pool_src->sockaddr, pool_src->socklen);
/* internally: ngx_memcpy(dst_sa, src_sa, socklen); */
```

The general rule: when copying a discriminated union or variant
type, copy only the bytes that belong to the active variant, not
`sizeof` of the enclosing maximum. CHERI bounds enforce what was
previously a soft contract. Found in: nginx 1.29.7
`ngx_rrpeer_set_sockaddr`.

## AP51: poll()/ppoll() EFAULT on a Provably-Valid Capability under Concurrent-Signal Syscall Restart

**Signal:** **EFAULT** — an `errno`, **NOT** a CHERI fault. No
`si_code=0xa/0xc/0xd`, no SIGPROT/SIGSEGV. This is a Morello Linux
**kernel syscall-restart artifact**, not a capability defect. The usual
`grep si_code` workflow will not find it — grep the daemon's error output
and strace for `EFAULT` near `ERESTARTNOHAND`.
**Detect:** a blocking `poll()`/`ppoll()` (or any pointer-taking syscall)
intermittently fails with EFAULT in a **multithreaded daemon** while the
pollfd-array capability is genuinely valid; the thread also receives async
signals (SIGCHLD from exiting children, SIGCONT from worker wakeups). The
strace tell is the **`ERESTARTNOHAND → EFAULT → success`** triple on the
*same* pointer argument: the call blocks, a signal interrupts it
(`ERESTARTNOHAND`), the kernel auto-restart returns EFAULT once, and the
very next identical-argument call succeeds. An unchanged buffer proves it
was never bad.

**Root cause:** on the syscall-restart path after an async signal, the
Morello kernel does not faithfully reconstruct the capability argument
saved in the signal frame, so the restarted syscall sees a bad address the
application never produced.

**Evidence required to claim it (vs. masking a real bug):** at the EFAULT
instant the pointer must independently validate as a real capability —
tag set (`__builtin_cheri_tag_get`), in-bounds (base/length cover the
array), `PERMIT_LOAD` present, and a userspace read of the buffer
succeeds. A standalone reproducer (blocking `ppoll` interrupted by a
self-delivered signal in a loop) isolates the kernel behaviour from the
application.

**Fix — capability-VALIDATED retry, never a blind retry:**
```c
if (ret < 0 && errno == EFAULT) {
#ifdef __CHERI_PURE_CAPABILITY__
    void  *p    = (void *)fds;
    size_t need = nfds * sizeof(fds[0]);
    size_t base = __builtin_cheri_base_get(p);
    size_t addr = __builtin_cheri_address_get(p);
    size_t len  = __builtin_cheri_length_get(p);
    if (__builtin_cheri_tag_get(p) &&
        addr >= base && (addr + need) <= (base + len) &&
        (__builtin_cheri_perms_get(p) & __CHERI_CAP_PERMISSION_PERMIT_LOAD__))
        continue;   /* validated kernel artifact — retry like EINTR */
#endif
    /* genuine bad address — propagate */
}
```
Two complementary measures (both correct on any target):
1. **Mask non-essential signals** (SIGCHLD/SIGCONT) on the dedicated
   polling thread — correct signal hygiene anywhere; on Morello it also
   cuts the interrupt/restart rate that triggers the artifact.
2. **Retry only when the capability provably validates**; otherwise
   propagate. The guard is what distinguishes the artifact from a real
   bounds/tag bug — a *blind* EFAULT retry would mask a genuine defect.

**Latent bug found alongside it:** the original **EINTR path fell through
to process stale `revents`** from the previous iteration. A poll that
returns EINTR (or this EFAULT artifact) has not populated `revents`; the
handler must `continue`, not act on the prior iteration's events.

Categorically distinct from the AP12–AP16 CHERITAG family — the capability
is fully valid (tag=1, in-bounds, LOAD perm) yet the syscall reports
EFAULT. Found in: PX4-Autopilot
`platforms/posix/src/px4/common/px4_daemon/server.cpp` (commit `8d8c9fb`);
evidence across 8 strace runs + reproducers `ppoll_restart_probe.c` /
`poll_efault_probe.c`.

## AP52: Capability-Sized Load on Type-Discriminated Union Slot Holding a Sub-Cap-Aligned Inline Value

**Signal:** **SIGBUS / BUS_ADRALN** (signal 7, si_code 1) — a normal
bus alignment error, **NOT** a CHERI `si_code` (no `0xa/0xc/0xd`). Treat
alongside AP36/AP37 as the alignment family that surfaces as bus errors
rather than CHERI faults.
**Detect:** runtime only — `strace -f` shows
`--- SIGBUS {si_signo=SIGBUS, si_code=BUS_ADRALN, si_addr=0x...} ---`;
GDB at the fault shows a capability-sized load (`ldr c0, [...]`) against
an 8-byte-aligned address. The compiler cannot statically prove the slot
is 8-aligned because at the type level the field is declared as
`T**` (capability-aligned) — `-Wcheri-inefficient` does NOT fire. The
underaligned slot exists only because a runtime template/spec table
*reuses* the pointer slot to hold inline primitive values in some
discriminator branches.

**Anti-pattern (OpenSSL ASN.1 template runtime).** ASN.1 templates
describe a single field slot that, depending on `ASN1_ITEM.itype`, holds
either a real `ASN1_VALUE *` (a 16-byte capability, 16-byte-aligned) or
an inline primitive value (`long` / `ZLONG`, 8-byte integer, 8-aligned).
A generic visitor doing `*fld == NULL` on every field crashes when the
slot is a PRIMITIVE inline `long`:

```c
ASN1_VALUE **fld = ... /* points at the inline `long` slot */;
if (*fld == NULL)              /* capability-sized load on 8-aligned slot */
    return 1;                  /* → SIGBUS BUS_ADRALN */
```

**Fix:** discriminate the variant type **before** the cap-sized load —
skip the pointer-typed `*fld == NULL` access **only** for the variants that
actually store an inline value, keeping it for every pointer-typed variant:

```c
const ASN1_ITEM *fit = ASN1_ITEM_ptr(seqtt->item);
/* Skip the capability-sized *fld==NULL load ONLY for inline-value
 * primitives (BOOLEAN, and LONG/ZLONG which prim_print handles). Every
 * other variant — including pointer-typed PRIMITIVEs — must keep the
 * NULL check so an absent OPTIONAL field is not dereferenced. */
if (!asn1_slot_is_inline_value(fit) && *fld == NULL) {
    if (!(seqtt->flags & ASN1_TFLG_OPTIONAL))
        return 0;
    return 1;
}
```

> **REFINEMENT (OpenSSL 3.6.2).** The original fix above gated on
> `fit->itype != ASN1_ITYPE_PRIMITIVE`, i.e. it skipped the NULL check for
> **all** `ASN1_ITYPE_PRIMITIVE` fields. That is too broad:
> `ASN1_ITYPE_PRIMITIVE` covers both inline-value primitives (BOOLEAN,
> LONG/ZLONG — the ones that caused the original BUS_ADRALN) **and**
> pointer-typed primitives (nullable `ASN1_STRING *` etc.). Skipping the
> check for a pointer-typed primitive means an **absent OPTIONAL** one gets
> dereferenced — a CMS/CAdES `no_signing_time` field reached
> `asn1_primitive_print` with `*fld == NULL`, faulting **CHERITAG (0xa) at
> address 0x0**, not a bus error. The correct discriminator is whether the
> slot stores an inline value (BOOLEAN; LONG/ZLONG via `prim_print`), not
> whether it is merely a PRIMITIVE. Skip the cap-load for inline-value
> primitives (which also fixes the original SIGBUS); keep it for pointer-typed
> ones. The non-CHERI path is left exactly as upstream. Surfaced by
> `80-test_cms.t` (`cms -print`), which the scope-reduced earlier port never
> exercised.

**General rule:** any framework that overloads a pointer-typed slot to
hold inline integers in some discriminator branches must inspect the
discriminator before issuing pointer-typed loads — and the discriminator
must distinguish *inline-value* branches from *nullable-pointer* branches,
not just "primitive vs. constructed." Watch for runtime "template" or "spec"
tables walked by a generic visitor.

**Related but distinct:** AP02 (union type-pun) is about reading the
slot as both pointer and integer; AP52 is about reading the slot as a
*capability* in a code path that the discriminator should never allow
to reach.

Found in: OpenSSL 4.1.0-dev `crypto/asn1/tasn_prn.c::asn1_item_print_ctx`
(commit `d84847a`). Closes `04-test_asn1_encode.t`. Refined in the maximal
OpenSSL 3.6.2 port (same file): the version-independent *mechanism* holds,
but the earlier blanket "skip for all primitives" discriminator was wrong —
see the REFINEMENT note above. Tightened to inline-value primitives only;
`80-test_cms.t` `cms -print` no longer crashes.

## AP53: Centralized Page-Derivation Helper for Conservatively-Scanned Heap Pages

**Signal:** CHERIBNDERR (0xc) inside a garbage collector's mark / sweep
/ move / write-barrier / finalizer / verifier path on a heap-page
bitmap or RVALUE deref. The faulting capability has the correct
*address* but *bounds* narrower than the heap page. Strace shows
`si_code=0xc` (sometimes also `0xa` once tags drop). **Each
successive local fix opens a new fault at a different GC entry
point** — the diagnostic signature of a fundamentally wrong derivation
strategy, not a single buggy site.

**Anti-pattern (Ruby 3.5 GC):**
```c
/* Wrong: derive page bounds from the obj's capability, which may
 * already carry narrow string / RVALUE bounds from a deeper
 * subobject derivation. */
struct heap_page *page = GET_PAGE_BODY((void *)obj);
MARK_IN_BITMAP(page->mark_bits, obj);   /* CHERIBNDERR */
```

**Fix:** Introduce a single *centralized helper* that re-derives any
obj's capability against its containing heap page's *full*
capability, sourced from the allocator's page directory (the
authoritative wide-bounds capability stored at page-alloc time, not
the obj's possibly-narrow live capability). Then route *every* GC
entry point through the helper:

```c
#ifdef __CHERI_PURE_CAPABILITY__
static inline struct heap_page *
cheri_obj_to_page(rb_objspace_t *objspace, VALUE obj)
{
    return heap_page_for_ptr(objspace, (uintptr_t)obj);
}

static inline VALUE
cheri_rederive_obj(rb_objspace_t *objspace, VALUE obj)
{
    if (SPECIAL_CONST_P(obj)) return obj;
    struct heap_page *page = cheri_obj_to_page(objspace, obj);
    if (page == NULL || page->body == NULL) return obj;
    size_t addr = __builtin_cheri_address_get((void *)obj);
    return (VALUE)__builtin_cheri_address_set((void *)page->body, addr);
}
#endif

static void
gc_mark(rb_objspace_t *objspace, VALUE obj)
{
#ifdef __CHERI_PURE_CAPABILITY__
    obj = cheri_rederive_obj(objspace, obj);
#endif
    MARK_IN_BITMAP(GET_HEAP_MARK_BITS(obj), obj);
}
```

**Routing checklist.** Every GC entry point that touches page
bitmaps or RVALUE fields needs the re-derive call: `gc_mark`,
`gc_mark_and_pin`, `gc_mark_set`, `gc_mark_children`, `gc_pin`,
`gc_sweep_plane`, `gc_sweep_compact`, `gc_move`,
`invalidate_moved_page`, `rb_gc_impl_mark_maybe`,
`rb_gc_impl_make_zombie`, `rb_gc_writebarrier*`,
`define_finalizer`, `undefine_finalizer`,
`verify_internal_consistency_i`, `gc_verify_heap_page`. Local
patches at each site individually do not converge.

**Load-bearing invariant:** `page->body` (or your allocator's
equivalent) must store the **full-page** capability returned by
`posix_memalign` / `gc_aligned_malloc`, not a narrowed view. Audit
the page-allocator's insertion into `heap_pages.sorted[]` and assert
`__builtin_cheri_length_get(page->body) == HEAP_PAGE_SIZE` in
`GC_ASSERT`.

> **CORRECTION (Ruby v3.4.9 — supersedes the original AP53 page-allocation and
> page-wide-derivation advice).** Two pieces of the original AP53 guidance were
> proved wrong by the full v3.4.9 port and are corrected by later patterns:
>
> 1. **Do NOT hand page-wide capabilities to the mutator.** The original helper
>    re-derived *every* object cap page-wide from `page->body`, so every object in
>    normal VM use carried `HEAP_PAGE_SIZE` bounds — defeating CHERI spatial
>    safety heap-wide (a wrong-size/offset write silently corrupts a neighbor slot
>    instead of trapping; this masked the `test_ast` fstring UAF as silent
>    corruption). The fix is the **slot-bounds discipline (AP61):** mint
>    slot-bounded object caps at the single allocation choke point and confine
>    page-wide derivation to transient, GC-internal access sourced from the page
>    directory. `cheri_rederive_obj` canonicalizes to a *slot*-bounded cap.
> 2. **Do NOT use `posix_memalign` for heap pages.** On Morello/PCuABI a
>    `posix_memalign` page is a sub-allocation of malloc's arena and can NEVER be
>    `mprotect`'d (EINVAL) — which breaks the compacting-GC read barrier. Back
>    heap pages with untrimmed **mmap reservations (AP62)** instead. Slot-bounded
>    forwarding over those reservation pages is what makes a moving/compacting GC
>    correct on CHERI (**AP64**).
>
> The routing-helper architecture below (route every GC entry point through one
> re-derive helper) remains correct; only the page-allocation choice and the
> *width* of the object cap it produces changed. See AP61, AP62, AP64.

**Cost model:** O(log n) binary search per re-derivation where n is
the number of pages. Mitigations: TLS-cache the last-page; in sweep
paths walk all slots of a page after one re-derive at the page
level, then construct slot capabilities from the page-bounded base
via `__builtin_cheri_address_set((void *)base, addr)`.

**Tuning GC to unblock bootstrap.** Large initial heap delays
collections during bootstrap-heavy bytecode generation, reducing
how often unfixed entry points are exercised:
```bash
export RUBY_GC_HEAP_INIT_BYTES=67108864
export RUBY_GC_HEAP_GROWTH_FACTOR=2.0
export RUBY_GC_MALLOC_LIMIT=67108864
# ...etc
```
This is unblocking infrastructure, NOT a fix — it just delays when
the structural problem manifests.

**General rule:** any conservatively-scanned GC where heap pages are
allocator-managed and objects are subobjects of pages benefits from
the same architectural inversion: don't derive page bounds from the
obj; derive obj from the page. The page directory always knows the
correct bounds; the obj's own capability may not.

**Distinct from AP17/AP18:** AP17/AP18 are about per-object bounds
narrowing within a single allocation; AP53 is about *cross-object*
bounds within a GC arena where the object's own bounds may be
correct for its subobject use but wrong for the page-bitmap
arithmetic the GC performs on it.

Found in: Ruby 3.5-dev `gc/default/default.c` (commits `51647ea`,
`ab6d81c`, `49d5662`, `0bf5b8b`, `ab536de`, `c507fe2`) — the
structural fix landed across sessions 5–7 after ~30 dispatches of
per-site fixes failed to converge.
Also found in: Ruby v3.4.9 (commit `5f628e4`) -- same centralized
helper pattern, confirmed across mark/sweep/move/writebarrier/
finalizer/verifier. The v3.4.9 port achieved working full `ruby`
(not just miniruby), validating that the AP53 architectural approach
scales to the full bootstrap including enc.mk generation.

## AP54: Shared Library Symbol Resolution (TLS + Cross-Module Globals) Crashes under musl Purecap

**Signal:** crash (CHERITAG 0xa or SIGSEGV) on any access to a
`__thread` / `_Thread_local` / `THREAD_LS_T` variable, or any
cross-module global symbol reference, when the access originates from
a **shared library** (`.so`) under musl purecap.
Static executables using the same variables may work fine.
**Detect:** grep for `__thread`, `_Thread_local`, `THREAD_LS_T` in
source files compiled into a shared library; also check for `dlopen`-
loaded modules that reference globals from the main binary. The
failure manifests at runtime only when the library is dynamically
loaded -- not during compilation or static linking.

**Root cause:** musl purecap's dynamic linker uses TLSDESC (TLS
Descriptor) for thread-local variables in shared libraries. TLSDESC
is the dynamic TLS access model — it resolves the TLS block address
at runtime via a descriptor function call. On Morello musl purecap,
this TLSDESC resolution path does not correctly produce tagged
capabilities, so the resulting pointer to the TLS variable is invalid
(tag=0). Variables in the main executable use the static TLS model
(initial-exec or local-exec), which works correctly.

**Anti-pattern (wolfSSL with dynamic linking):**
```c
/* wolfcrypt/src/ecc.c — compiled into libwolfssl.so */
static THREAD_LS_T fp_cache_t fp_cache[FP_ENTRIES];

/* wolfcrypt/src/logging.c — compiled into libwolfssl.so */
static THREAD_LS_T wc_errors_t wc_errors;
```
When wolfSSL is built as a shared library (`--enable-shared`), any
access to `fp_cache` or `wc_errors` from a thread crashes because
TLSDESC returns an untagged pointer.

**Fix (configure-time):** Disable thread-local storage at the project
level so the library falls back to mutex-based thread safety:
```bash
./configure --disable-threadlocal   # wolfSSL
```
This is the simplest and most portable fix. The mutex fallback is
correct and only marginally slower for most workloads.

**Fix (source-level, when configure flag is unavailable):** Replace
`__thread` variables with heap-allocated per-thread state accessed
through `pthread_key_t` / `pthread_getspecific()`, or through a
`__thread` *pointer* (small enough to fit in the initial-exec TLS
model) to a heap-allocated block:
```c
#ifdef __CHERI_PURE_CAPABILITY__
/* Use a TLS pointer + heap allocation instead of a TLS array.
 * The pointer itself (16 bytes) uses initial-exec TLS;
 * the array data lives on the heap with correct bounds. */
static __thread fp_cache_t *fp_cache_ptr = NULL;
/* ...lazy init as in AP45... */
#else
static __thread fp_cache_t fp_cache[FP_ENTRIES];
#endif
```

**Distinct from AP45.** AP45 is about large TLS objects exceeding
musl's TLS *capability bounds* within a single executable. AP54 is
about the TLSDESC *resolution mechanism* itself being broken for
shared libraries — even a single `__thread int` in a `.so` can fail.
AP45 manifests in static executables with large TLS objects; AP54
manifests in any dynamically-linked library with any `__thread`
variable.

**Distinct from AP84** (musl's runtime TLS *image* of a 16-byte-aligned
`__thread` aggregate is shifted +16, so a capability field reads its
neighbour's bytes). AP84 is a *layout/image* defect that hits even a small,
statically-linked `__thread` struct — no `.so`, no TLSDESC, no size-bounds
issue — whereas AP54 is the dynamic-linker's resolution path. Both point to
the same remedy family (route cap-bearing thread-local state through a
`pthread_key_t` / `pthread_getspecific` backend rather than `__thread`).

**Prior art gap.** The earlier wolfSSL 5.9.1 static-linking port
(`--enable-static --disable-shared`) did not encounter this because
all `__thread` variables used the initial-exec TLS model in the main
executable. The dynamic-linking port (`--enable-shared`) was the
first to expose the TLSDESC failure path.

**Broader variant: cross-module global symbol references via dlopen.**
AP54 is not limited to `__thread` variables. musl purecap's dynamic
linker also fails to set capability tags for **cross-module symbol
references** when a shared library (`.so`) loaded via `dlopen` accesses
globals defined in the main executable. The symbol resolves to the
correct address, but the capability tag is not set (tag=0), causing
CHERITAG 0xa on the first dereference. This affects any global
variable, function pointer, or type object -- not just TLS variables.

**Anti-pattern (CPython extension modules accessing main binary globals):**
```c
/* Modules/_decimal/_decimal.c -- compiled as _decimal.so */
extern const char _Py_ascii_whitespace[];  /* defined in main python binary */
/* Runtime crash: dlopen resolves the symbol address but tag=0 */
```
When CPython's extension modules are built as shared libraries (the
default), any module that references a global from the main `python`
binary (e.g., `_Py_ascii_whitespace`, `_PyRuntime`, type objects)
crashes at load time or first use. This affected 6+ crash-class test
failures in the CPython 3.13.3 port.

**Fix (build all extensions as static/built-in):** For projects with
a plugin/extension architecture (CPython, PHP, Apache httpd), build
all extensions as static (linked into the main binary) rather than
shared libraries:
```bash
# CPython: Modules/Setup.local -- list every module as *static*
_json _json.c
_decimal _decimal/_decimal.c
# ... all 22+ modules as built-in, not shared
```
This is the single highest-impact fix for interpreter/extension-based
projects under musl purecap. In CPython 3.13.3 it resolved 6+
crash-class test failures in a single commit. The same pattern applies
to any project that uses `dlopen` to load plugin `.so` files that
reference symbols from the main binary.

**Fix (compiler flag: `-femulated-tls`).** An alternative to disabling
TLS or building extensions as static: pass `-femulated-tls` to the
compiler when building shared libraries. This flag forces the compiler
to use an emulated TLS model (implemented via `__emutls_get_address`)
instead of the native TLSDESC model. The emulated model avoids the
broken TLSDESC resolution path in musl purecap. This is the
lowest-friction fix for large C++ frameworks that use `thread_local`
pervasively and cannot easily disable it. Add it to CFLAGS/CXXFLAGS
in the toolchain file or build script:
```cmake
set(CHERI_PURECAP_FLAGS "... -femulated-tls")
```
**Trade-off:** emulated TLS adds a function-call overhead per
thread-local access (~2-5ns) and a heap allocation per thread-local
variable per thread. For most applications this is negligible. For
hot-path TLS (e.g., per-request state in a web server), the
`pthread_key_t` or static-extension approaches may be preferable.

Found in: wolfSSL 5.9.1 `wolfcrypt/src/ecc.c` and
`wolfcrypt/src/logging.c` when built as `libwolfssl.so` with
`--enable-shared`. Fix: `--disable-threadlocal` in configure.
Also found in: CPython 3.13.3 -- all 22 extension modules built via
`Modules/Setup.local` as static to avoid cross-module CHERITAG faults.
Also found in: Qt Base v6.11.1 -- shared library build requires
`-femulated-tls` in the CMake toolchain file to avoid TLSDESC crashes.
Qt uses `thread_local` pervasively in its event loop, property system,
and thread pool; disabling TLS is not an option.

**Corollary: C++ exception / RTTI through a shared library's OWN
`type_info` (Morello libc++abi vtable-bounds defect).** A distinct
shared-library failure mode on Morello purecap concerns C++ exception
handling, not TLS. When `__cxa_throw` reaches a `catch`, libc++abi's
`__dynamic_cast` / `__class_type_info::can_catch` load the RTTI header at
a *negative* offset from the `type_info` vtable pointer
(`ldur c6, [c0, #-32]`). On Morello the vtable capability's base equals
its **address-point**, so the bytes at `[vptr-32]` are **out of bounds** of
that capability — the load faults CHERIBNDERR (0xc).

The known mitigation is to **link libc++abi + libunwind statically into
executables** (keep them dynamic for `.so`s, since a static libc++abi cannot
link into a `-shared` object — its thread-atexit TLS uses `R_AARCH64_TLSLE`
relocs invalid in `-shared`). In the qtbase CMake toolchain file:
```cmake
# executables: static C++ runtime so exe-local type_info resolves
set(CMAKE_EXE_LINKER_FLAGS
    "-Wl,-Bstatic -lc++abi -lunwind -Wl,-Bdynamic ${CMAKE_EXE_LINKER_FLAGS}")
```
**This fix only covers `type_info` that is exe-local.** It does *not* fix the
case where the participating `type_info` lives in a **shared library** (e.g.
`libQt6Core.so`'s own exception types, or a `QTest`-internal exception path):
that `type_info`'s vtable is still traversed through the shared code path, the
RTTI header at `[vptr-32]` is still out of bounds, and the throw/catch still
faults CHERIBNDERR (0xc). There is **no Qt-source fix** — the vtable-bounds
codegen is in LLVM/libc++abi, not the application. It is an IN-SCOPE-BLOCKED
toolchain defect: report the reproducer upstream.

Minimal repro (`_work/qtbase/repro/exc.cpp`): throw and catch a
`std::exception`-derived type — it crashes with a *shared* libc++abi and works
with a *static* one. Found in Qt Base v6.11.1: the static-into-exe mitigation
cleared `tst_qpromise` and `tst_qchronotimer` (all-exe-local `type_info`),
while `tst_qanystringview` and both `tst_qthread` sub-failures (shared-Qt
`type_info`) remained blocked on the toolchain.

**IMPORTANT REFINEMENT — real DSO can be perfectly safe: Apache httpd 2.4.67
full/DSO reopen is a strong counterexample.** The default guidance above ("build
all extensions as static to dodge musl purecap cross-module DSO tagging") is a
mitigation for a *specific* failure mode, not a blanket rule that DSO is unusable
on this platform. httpd was ported as a **full dynamic DSO server**: all ~89
feature modules (the proxy family, ssl, dav, rewrite, cache, socache, deflate,
cgi/cgid, slotmem, watchdog, …) are `dlopen`'d via `LoadModule` and serve HTTP
with **0 CHERI faults under both the event and prefork MPMs** — no static
fallback, no `-femulated-tls`, no source change for DSO at all.

Why httpd's DSO works where CPython/PHP extensions faulted:

| DSO is SAFE when… | DSO FAULTS (AP54's original cases) when… |
|-------------------|------------------------------------------|
| cross-module access goes through a **well-defined module ABI** — httpd's module struct + APR's hook/optional-function registry. A module publishes functions by *registering* them (`ap_hook_*`, `APR_OPTIONAL_FN_*`); callers resolve them at runtime through the registry, not by naming another module's symbol at link time. | a plugin/extension references a **main-binary `__thread` global or cross-module global symbol directly** (`extern const char _Py_ascii_whitespace[]`, `_PyRuntime`, type objects) — the TLSDESC / cross-module symbol resolution is what musl purecap mis-tags. |
| each `.so`'s own `__thread`/global state is self-contained and resolved within that `.so`. | a `.so` reaches *across* the module boundary for another module's TLS or global. |

So the deciding factor is the **mechanism of cross-module access**, not the mere
fact of being a `.so`. Architectures whose plugins talk through a registered
hook/function table (Apache httpd, and by extension other APR-based servers) can
ship real DSO on purecap; interpreters/plugins that touch the main binary's
`__thread` globals or cross-module symbols directly are the ones that need the
static-extension / `pthread_key_t` / `-femulated-tls` remedies above. When
evaluating a new project, check *how* modules reference each other before
assuming static linkage is required.

**Second confirmation — ArduPilot `dlopen` plugins (AP_Module), and the static-vs-dynamic
prerequisite.** ArduPilot's reopen switched the whole build from `-static` to dynamic
specifically to enable `AP_Module`, which `dlopen(path, RTLD_NOW)` + `dlsym`'s runtime
`.so` plugins. Two concrete findings reinforce the httpd refinement:

- **A STATIC musl-purecap binary links `dlopen` but it is a runtime no-op.** `dlopen`
  resolves at link time, but at runtime a `-static` musl binary returns `NULL` with
  *"Dynamic loading not supported"* — static musl has no dynamic loader. Shipping a
  `-static` build that *compiles* a dlopen path which always no-ops is a prohibited
  silent-disable. **`dlopen` REQUIRES dynamic linking** (drop `--static`; the waf
  `STATIC_LINKING` feature, or any `-static` that sets it, re-breaks dlopen).
- **dlopen under musl purecap *dynamic* linking WORKS — AP54 did NOT materialise.** A
  standalone purecap-dynamic loader + trivial `.so` (both `EF_AARCH64_CHERI_PURECAP`,
  interpreter `/lib/ld-musl-aarch64_purecap.so.1`) returned a **valid tagged handle**,
  `dlsym` resolved both a **function and a global**, and the call returned the correct
  capability-aware result. In the full 6-vehicle context AP_Module ran clean (0 faults)
  — ArduPilot's modules talk through a registered function table, matching httpd's safe
  mechanism. This is a second independent datapoint that **real DSO is safe on this
  platform** when cross-module access goes through a registered hook/optional-function
  table rather than raw cross-module globals/`__thread`.

**Third confirmation — a dlopen'd purecap CPython C extension over libpython +
`libxml2.so` (libxml2 2.15.3 reopen).** The libxml2 reopen tested the hardest shape of
AP54 directly: a purecap Python C extension (`libxml2mod`) `dlopen`'d by the ported
purecap CPython 3.13.3, linking the real purecap `libxml2.so.16.1.3` and reaching its
cross-module globals **and its (now pthread-key-backed) per-thread `xmlGlobalState`**. It
built with 0 CHERI warnings, imported, and ran real cross-module capability work — 2000×
`newNode` + name/type/children/properties/parent accessors + serialize — **exit 0, 0 CHERI
faults under `strace -f`.** So a genuine DSO extension bridging two shared libraries works
on this host, even though CPython's own port chose static extensions. (This is the AP54
dimension; the libxml2 Python bindings remain out of scope as a deliverable for an
unrelated NON-CHERI reason — the doxygen-driven `python/generator.py` emits an incomplete
wrapper — not a capability problem.) A third independent datapoint that real DSO is safe
when cross-module state is resolved per-`.so` (or via the pthread-key TLS backend) rather
than by reaching for another module's raw `__thread`/global.

## AP56: `malloc_usable_size` Reads Outside Capability Bounds

**Signal:** CHERIBNDERR (0xc) inside `malloc_usable_size()` -- the
function reads allocator chunk metadata stored immediately *before*
the pointer (the `malloc` header/footer), which falls outside the
capability bounds returned by `malloc`.
**Detect:** grep for `malloc_usable_size`, `HAVE_MALLOC_USABLE_SIZE`,
`_msize` (MSVC equivalent), `malloc_size` (macOS equivalent).

**Root cause:** under CHERI purecap, `malloc` returns a capability
whose bounds cover exactly the requested allocation (or the allocator's
rounded-up size). The chunk metadata that `malloc_usable_size` needs to
inspect (stored in the bytes immediately before the returned pointer)
is outside those bounds. Any attempt to dereference that metadata
triggers CHERIBNDERR. This is not a musl-specific issue -- it affects
any allocator that stores metadata before the pointer and returns a
tightly-bounded capability.

**Anti-pattern (Ruby gc.c and gc/default/default.c):**
```c
#ifdef HAVE_MALLOC_USABLE_SIZE
size_t actual = malloc_usable_size(ptr);
/* CHERIBNDERR: reads chunk header before ptr, outside bounds */
```

**Fix:** disable the feature under CHERI purecap:
```c
#ifdef __CHERI_PURE_CAPABILITY__
# undef HAVE_MALLOC_USABLE_SIZE
#endif
```
Projects typically have a fallback path that tracks allocation sizes
via a hint parameter or a side table. Ensure the fallback path exists
before disabling.

**Distinct from AP17** (one-past-end speculative read). AP17 is about
reading past the *end* of an allocation; AP56 is about reading
*before* the start of an allocation, into allocator-private metadata.
Both produce CHERIBNDERR, but the root cause and detection pattern
are different.

**Distinct from musl lacking the function.** musl does not provide
`malloc_usable_size` at all, so projects targeting musl already have
a `#ifndef HAVE_MALLOC_USABLE_SIZE` fallback. However, on other CHERI
platforms (e.g., CheriBSD with jemalloc), the function may exist but
still fault because jemalloc's metadata is also stored outside the
capability bounds. **Always disable under `__CHERI_PURE_CAPABILITY__`
regardless of whether the function is available.**

Found in: Ruby v3.4.9 `gc.c` and `gc/default/default.c` -- both files
needed `#undef HAVE_MALLOC_USABLE_SIZE` under CHERI. Also likely
affected: any project using `malloc_usable_size` for allocation
tracking (CPython `pymalloc`, Redis `zmalloc`, jemalloc-based
allocators).

**The allocator-author side of AP56 (jemalloc 5.4.0).** When you are the
allocator *minting* narrowed capabilities (faithful spatial safety, see
AP85), narrow each return to the **usable size-class size**, not the
requested size — then your own `malloc_usable_size` keeps reporting that
size-class size and a caller writing up to it stays in-bounds, so you never
have to disable the function. Apply narrowing only at the public mint points
(`!is_internal`): `free`/`realloc` resolve the allocation by **address**
through the radix tree, and narrowing leaves the address unchanged, so a
narrowed pointer frees and reallocs correctly without the super-capability.
This is what keeps a narrowing allocator AP56-safe. jemalloc 5.4.0 narrows at
its four public mint points in `jemalloc_internal_inlines_c.h` and leaves
`malloc_usable_size`/`free` address-resolved. See AP85 (the xallocx
in-place-grow conflict that narrowing then forces) and AP62 (retain).

## AP61: Slot-Bounds Discipline for a Conservative/Moving GC (Page-Wide Object Caps Defeat Spatial Safety)

**This is the key lesson of the Ruby v3.4.9 GC port — the evolution of
AP53.** AP53 got the GC to *run* by re-deriving every object against
its containing heap page's full capability. But that made every object
capability in normal VM use **page-wide**: `page->body`-bounded, i.e.
`HEAP_PAGE_SIZE`. On CHERI that quietly throws away the entire point of
the hardware — a wrong-size or wrong-offset store no longer traps at the
store; it silently corrupts a *neighbor* GC slot.

**Signal:** *none at the offending write.* The corruption is silent and
surfaces far away — a later CHERIBNDERR/CHERITAG inside an unrelated GC
mark, or a masked use-after-free. In Ruby this masked the `test_ast`
fstring UAF (a stale fstring-table entry whose slot was reused by an
embedded `T_ARRAY`, corrupting the array's embed-length) as *silent
memory corruption* instead of a clean trap at the bad store.

**Detect:** audit whether the GC hands the mutator page-wide object
bounds. If objects are derived from `page->body` at allocation, or
`__builtin_cheri_length_get(obj) == HEAP_PAGE_SIZE` for a live object
instead of `slot_size`, every object cap is page-wide.

**Anti-pattern (AP53 as originally written):**
```c
/* Every object handed to the mutator is page->body-wide. A store past
 * the object's slot silently lands in the next slot — no trap. */
static inline VALUE
cheri_rederive_obj(rb_objspace_t *objspace, VALUE obj)
{
    struct heap_page *page = cheri_obj_to_page(objspace, obj);
    size_t addr = __builtin_cheri_address_get((void *)obj);
    return (VALUE)__builtin_cheri_address_set((void *)page->body, addr); /* PAGE-wide */
}
```

**Fix — slot-bounds discipline:**
1. **Mint slot-bounded object caps at the single allocation choke
   point.** In Ruby that is `ractor_cache_allocate_slot`:
   ```c
   #ifdef __CHERI_PURE_CAPABILITY__
   obj = (VALUE)__builtin_cheri_bounds_set((void *)obj,
                                           heaps[heap_idx].slot_size);
   #endif
   ```
   This is the *only* handout to the mutator, so a wrong-size store now
   TRAPS (CHERIBNDERR) at the store instead of corrupting a neighbor.
2. **Source page scope transiently from the page directory, not by
   widening.** CHERI monotonicity forbids widening a slot cap back to
   the page, so page-wide access must come from the address-indexed
   page directory. Redefine `GET_PAGE_BODY` under purecap to look the
   page up (`heap_page_for_ptr`) rather than derive from the object:
   ```c
   #define GET_PAGE_BODY(x) (cheri_page_body(objspace, (uintptr_t)(x)))
   ```
3. **Canonicalize the re-derive helper to a SLOT cap** at write-back
   sites; keep freelist / sweep / `each_obj` page-wide because those are
   GC-internal and legitimately walk whole pages (via `page->start`).

**Load-bearing point:** the page-wide capability still exists — it just
lives in the page directory / `page->body` and is used *transiently* by
GC-internal code, never persisted into a mutator-visible object. This
restores per-object spatial safety heap-wide AND is the prerequisite
for correct moving-GC forwarding (AP64).

Found in: Ruby v3.4.9 `gc/default/default.c` (commit `76612678`),
adopted as a user-approved architectural re-plan after the page-wide
AP53 discipline masked the `test_ast` UAF. Applies to any
conservative/moving GC where objects are subobjects of allocator-managed
pages. See AP53 (the routing architecture it evolves), AP62 (reservation
pages), AP64 (moving GC).

## AP62: PCuABI mmap Reservation Is Immutable — mprotect/munmap Need a Whole-Reservation Capability

**Signal:** `[BUG] Couldn't protect page … errno: Invalid argument`
(EINVAL) when `mprotect`-ing a `posix_memalign` page; or `munmap` /
`mprotect` failing with **ERESERVATION** (errno 192, "Bad memory
reservation") on a trimmed sub-range. Neither is a CHERI `si_code` —
these are kernel errnos from the PCuABI reservation model.

**Root cause:** on Morello/PCuABI Linux a memory *reservation* is
created by `mmap` and is **immutable** once created. `mprotect(2)` and
`munmap(2)` require a capability that spans the WHOLE original
reservation. Two consequences bite a GC heap-page allocator:

1. A `posix_memalign` page is a sub-allocation of malloc's arena, not
   its own reservation → `mprotect` returns **EINVAL** no matter how
   perfect the capability's base/bounds/alignment. (This is why the
   AP53 "use posix_memalign" advice breaks a compacting GC — see AP61.)
2. The common `mmap` + trim pattern (over-allocate `ALIGN+SIZE`,
   `munmap` the head/tail slack to get a 64K-aligned page) leaves the
   page a sub-range of the original reservation → a later `munmap` /
   `mprotect` of the trimmed sub-cap fails with **ERESERVATION**.

**Detect:** grep heap-page / arena allocators for `posix_memalign`
followed by `mprotect`, or for an over-allocate-then-`munmap`-slack
alignment trick, on any path that later `mprotect`s or `munmap`s the
result.

**Fix:** use `mmap` for pages and **do NOT trim**. Keep the whole
`(ALIGN+SIZE)` reservation mapped; store its full-reservation
capability + size on the page struct for `munmap`; hand out a
page-aligned, page-length `__builtin_cheri_bounds_set` sub-cap as the
body (`page->body`) — that sub-cap is derived from the reservation, so
`mprotect` accepts it:
```c
void *res = mmap(NULL, HEAP_PAGE_ALIGN + HEAP_PAGE_SIZE, ...);
page->mmap_reservation      = res;                 /* for munmap/mprotect */
page->mmap_reservation_size = HEAP_PAGE_ALIGN + HEAP_PAGE_SIZE;
void *aligned = __builtin_align_up(res, HEAP_PAGE_ALIGN);
page->body = __builtin_cheri_bounds_set(aligned, HEAP_PAGE_SIZE);
/* DO NOT munmap the head/tail slack. */
```
Untrimmed slack costs address space only (no RSS). This is the
**prerequisite for the compaction read barrier (AP64):** `mprotect`
PROT_NONE/PROT_READ now succeeds on heap pages.

**Distinct from AP58** (MAP_SHARED cannot carry capabilities): AP58 is
about the kernel stripping LOAD/STORE_CAP on shared mappings; AP62 is
about the immutability of a private mmap *reservation* under the PCuABI
`mprotect`/`munmap` contract.

Found in: Ruby v3.4.9 `gc/default/default.c` (commit `3048aee8`), which
set `HEAP_PAGE_ALLOC_USE_MMAP=true` on CHERI to fix the four
`Process.warmup` "Couldn't protect page" SIGABRTs and to unblock
compaction. See AP61, AP64.

**Allocator manifestation (jemalloc 5.4.0) — the reservation contract turns a
disabled "retain" into extent corruption.** jemalloc's musl configure branch
gated its `default_retain` setting on `LG_SIZEOF_PTR==3`, so under purecap
(`LG_SIZEOF_PTR==4`) **retain was silently OFF** — an AP59-family pointer-width
proxy (see AP59). With retain off, jemalloc `munmap`s freed and coalesced
extents instead of holding them; but a `munmap` that **spans or sub-divides a
PCuABI reservation** fails with ERESERVATION ("Bad memory reservation") /
EINVAL, exactly the AP62 immutability rule. The failed unmaps corrupt extent
bookkeeping, surfacing downstream as **CHERIBNDERR (0xc)** in unrelated
alloc/free paths (a cascade through `junk`/`zero`/`mallctl`). An empirical
probe confirmed that *partial* `munmap` works on this target **when the
capability carries full reservation bounds** — so the failures were precisely
the cross-/sub-reservation unmaps that retain avoids. **Fix: enable retain
under purecap** (give `LG_SIZEOF_PTR==4` the same `default_retain=1` as
`==3`). Retain keeps whole reservations mapped and purges with
`madvise(MADV_DONTNEED)` instead of unmapping — the AP62-canonical "don't
trim the reservation" discipline, at the allocator's own extent layer. Note
the fix requires a reconfigure (the `JEMALLOC_RETAIN` define flows from
`configure.ac`). **Related platform limitation:** musl/PCuABI has no working
`brk` (probe: `sbrk(0)` → ENOSYS, `sbrk(incr)` → ENOMEM), so jemalloc's DSS
extent source is advertised but broken — build with `--disable-dss` so
`have_dss=0` and the DSS tests skip honestly (the same honest-skip path macOS
takes). Found in: jemalloc 5.4.0 `configure.ac` (`default_retain` for
`LG_SIZEOF_PTR==4`, plus `--disable-dss`).

## AP63: Conservative-GC Scan Range Exceeds a Byte-Precise Allocation

**Signal:** CHERIBNDERR (0xc) when the GC conservatively marks a live
temporary buffer mid-operation. On a non-CHERI allocator the same code
is silently fine because malloc's size rounding leaves slack.

**Root cause:** CHERI purecap `malloc` is **byte-precise** — a
`malloc(20)` returns a capability of length exactly 20, with no rounding
slack. Any code that allocates `size` bytes but *scans* the buffer as
`cnt = ceil(size / sizeof(VALUE))` slots reads `cnt * sizeof(VALUE)`
bytes, which exceeds `size` by up to `sizeof(VALUE) - 1`. The trailing
conservative scan then over-reads past the buffer capability and traps.

In Ruby, `rb_alloc_tmp_buffer_with_count(store, size, cnt)` xmalloc'd
exactly `size` bytes, but the GC conservatively scans the tmpbuf as
`cnt` `VALUE`s over `[ptr, ptr + cnt*sizeof(VALUE))`; callers derive
`cnt = ceil(size/sizeof(VALUE))`. Reproduced by `TestInteger#test_pow`
(a huge-Rational subtract whose `bary_mul_toom3` BDIGIT tmpbuf triggers
GC mid-multiply).

**Detect:** grep for `rb_alloc_tmp_buffer_with_count` / `ALLOCV_N`
tmpbufs, and more generally any allocation whose size and whose
conservative-scan slot count are computed independently.

**Fix:** allocate for the scan range, not just the payload:
```c
size_t scan_bytes = cnt * sizeof(VALUE);
void *buf = ruby_xmalloc(size > scan_bytes ? size : scan_bytes);
```
i.e. `max(size, cnt*sizeof(VALUE))`, so the buffer capability covers the
whole conservatively-scanned range. This is a general correctness fix
that is merely *masked* off-CHERI; it is mandatory under purecap.

Found in: Ruby v3.4.9 `imemo.c` (commit `fd15492a`). Applies to any
conservative GC whose scan granularity is a pointer/`VALUE` word while
the allocation is sized in bytes.

## AP64: Moving/Compacting GC Under CHERI Requires Slot-Bounded Forwarding Pointers

**Signal:** CHERIBNDERR/CHERITAG on a relocated object's reference after
`GC.compact`, or a SEGV inside the read-barrier signal handler.

**Requirement:** a moving/compacting GC relocates objects, so every
reference to a moved object must be rewritten to point at the object's
*new* address. On CHERI that rewritten reference must be a **slot-bounded,
tagged capability at the new address** — not a page-wide cap, not an
untagged integer. The Ruby v3.4.9 port achieved a fully working
compacting GC (`GC.compact` / `GC.verify_compaction_references`) with
**zero CHERI faults and no compaction-specific CHERI code**, because the
prerequisites from AP61 and AP62 already made it correct:

1. `gc_move` re-derives BOTH src and dest through the slot-bounds
   re-derive helper (`__builtin_cheri_bounds_set` to the dest page's
   `slot_size`) *before* the `memcpy`, so the forwarding pointer
   `RMOVED(src)->destination = dest` stores a **slot-bounded tagged
   cap**.
2. `rb_gc_impl_location` returns that stored slot-bounded destination —
   a capability store/load preserves tag + bounds — so every
   reference-update reader gets a valid slot-bounded new-location cap.
3. `rb_gc_impl_mark_and_move` during the update-references phase
   re-derives then writes back via `rb_gc_impl_location`: slot-bounded,
   no page-wide leak.
4. The `mprotect` read barrier (`lock/unlock_page_body`, PROT_NONE /
   PROT_READ) works **because AP62 made every heap page a full mmap
   reservation** — on `posix_memalign` pages it would EINVAL.
5. The SEGV `read_barrier_handler` resolves the faulting page from
   `si_addr` via the address-indexed page directory
   (`GET_PAGE_BODY`/`GET_HEAP_PAGE`), so it works even when the faulting
   capability is untagged or mis-bounded — it never depends on the fault
   cap's tag or bounds.

**Detect:** enabling `GC.compact` / `verify_compaction_references` under
purecap; any object-move code that stores a forwarding pointer or walks
references to rewrite them.

**Fix / rule:** derive the destination capability to the destination
*slot* bounds before storing it as the forwarding pointer; let the
reference-update machinery propagate that stored cap; back the pages
with reservations (AP62) for the read barrier; and resolve read-barrier
faults through the address directory rather than the faulting cap.

**Depends on AP61 + AP62.** In Ruby, enabling compaction required no
source change beyond those two: `GC_COMPACTION_SUPPORTED =
GC_CAN_COMPILE_COMPACTION(1) && HEAP_PAGE_ALLOC_USE_MMAP`, and AP62 had
already set `HEAP_PAGE_ALLOC_USE_MMAP=true` on CHERI.

Found in: Ruby v3.4.9 `gc/default/default.c` (verified at dispatch #27,
0 CHERI faults across `GC.compact`, `verify_compaction_references`, and
`test_gc_compact`). See AP61 (slot-bounds discipline) and AP62
(reservation pages).

## AP65: Flat argv/environ Clobber for the Process Title (PS_USE_CLOBBER_ARGV)

**Signal:** CHERIBNDERR (0xc) in the `snprintf`/`memmove` that writes the
process title — in *every forked child*, not the initial process.
**Detect:** grep for `ps_status.c`, `PS_USE_CLOBBER_ARGV`, or
`ps_buffer = argv[0]`. The distinguishing symptom under a server/daemon:
the main process starts fine (it may never update its own title before
forking) but every forked worker/aux process SIGSEGVs immediately as it
sets its title, and the supervisor loops "reinitializing".

**Root cause.** The `PS_USE_CLOBBER_ARGV` technique (the default on
Linux) treats `argv[]` and `environ[]` as one contiguous flat region:
`save_ps_display_args()` walks both, computes an `end_of_area` spanning
the whole argv+environ block, then sets
```c
ps_buffer      = argv[0];                        /* ps_status.c:186 */
ps_buffer_size = end_of_area - argv[0];          /* :187 — large span */
```
and later `snprintf(ps_buffer, ps_buffer_size, "postgres: %s ", ...)`
writes a title spanning that whole block **through `argv[0]`'s
capability**. On CHERI/musl `argv[0]` is a capability bounded to just its
own string (musl gives each argv/environ entry tight per-string bounds),
so the write immediately exceeds `argv[0]`'s bounds and traps
CHERIBNDERR. The *length* arithmetic (`end_of_area - argv[0]`) is
correct; the capability **bounds** of `ps_buffer` are wrong. Capability
bounds are **monotonic** — you cannot widen `argv[0]` to span the block —
so the clobber technique is fundamentally incompatible with CHERI's flat
requirement that one pointer cover the whole region.

**Fix.** Add a `__CHERI_PURE_CAPABILITY__` branch to the per-OS strategy
selection that chooses the upstream-supported `PS_USE_NONE` mode
(process-title update disabled). The process title is cosmetic (it only
affects what `ps`/`top` show for backend processes); disabling it has
**zero functional impact**. This is the CHERI-correct choice — not a
workaround — because no in-bounds capability over `[argv[0], end_of_area)`
can be derived from `argv[0]`.
```c
#if defined(PS_USE_CLOBBER_ARGV) && defined(__CHERI_PURE_CAPABILITY__)
/* argv[0] is a capability bounded to its own string; the flat
 * argv/environ clobber cannot be represented on CHERI. Bounds are
 * monotonic, so argv[0] cannot be widened. ps title is cosmetic. */
#undef PS_USE_CLOBBER_ARGV
#define PS_USE_NONE
#endif
```
**GUARD:** `__CHERI_PURE_CAPABILITY__`.

Distinct from AP40 (a shmem capability *store*, 0xd) and AP58 (the
MAP_SHARED StoreCap ceiling): AP65 is a purely process-local argv/stack
capability-**bounds** issue (0xc), unrelated to shared memory. Confirmed
by: PostgreSQL REL_18_4 multiuser milestone,
`src/backend/utils/misc/ps_status.c` (commit `53ec6f27286`) — this was
the first multiuser frontier (103 forked-child faults → 0).

**Cross-project recurrence (PHP 8.4.9).** PHP ships the *same* PostgreSQL
`ps_status.c` code, vendored as `sapi/cli/ps_title.c`. It is reached not
by forking but by the `cli_set_process_title()` builtin — surfaced by the
`Zend/tests/arginfo_zpp_mismatch` test, which calls every internal
function with null args, so `cli_set_process_title(null)` writes the flat
argv/environ span through `argv[0]`'s musl-tight capability and traps
CHERIBNDERR (0xc). Identical root cause, identical fix (select
`PS_USE_NONE` under `__CHERI_PURE_CAPABILITY__`); the process title is
cosmetic in the CLI (the string form gracefully returns false, "Not
available on this OS"). That two unrelated projects (a server and an
interpreter) both inherit this exact clobber technique makes it worth
grepping for `PS_USE_CLOBBER_ARGV` early in any port of software that
vendors it.

## AP67: Manual Header+Payload Sub-Allocation Carves the Payload at a Sub-16 Offset

**Signal:** SIGBUS / BUS_ADRALN (`si_code=1`) — **not** a CHERI `si_code`
(0xa/0xc/0xd). A plain alignment fault when a 16-byte capability lands at
an 8-aligned address. Easy to misdiagnose as "not a CHERI problem" because
`strace` shows no `si_code=0x[acd]`.
**Detect:** grep for a single allocation carved into a fixed header plus a
variable-size payload where the carve offset is a **raw** `sizeof(header)`:
`emalloc(sizeof(A) + n)` then `p = (B*)((char*)a + sizeof(A))`, or
`p += sizeof(header)`, or a struct that inlines `header; payload[]` and is
allocated at the allocator's default (8-byte) granularity. The payload
must contain a pointer/capability field for the fault to fire.

**Root cause.** Bytecode interpreters and VMs assume 8-byte pointers and
8-byte alignment, and pervasively sub-allocate: one `malloc`/`emalloc`
holds a small fixed header immediately followed by a variable-size payload,
with the payload's offset computed from a **raw `sizeof(header)`**. When
the header is not a multiple of 16 (e.g. an 8-byte `zend_ast_ref`
immediately followed by a `zend_ast` whose child pointers are 16-byte
capabilities), the payload lands at an 8-aligned offset. On CHERI the
strict purecap ABI requires capability stores to be 16-aligned, so the
first capability write into the payload raises **SIGBUS**, not a CHERI
tag/bounds fault. This is the *systemic* form of the single-struct case in
AP37 (pad one header) — here the same mistake recurs at every manual
sub-allocation site in the engine.

**Fix.** Route the carve offset through the engine's **own aligned-size
macro**, which is already 16 under purecap, instead of a raw `sizeof`:
```c
/* Zend already defines this; ZEND_MM_ALIGNMENT == 16 under purecap. */
#define ZEND_MM_ALIGNED_SIZE(size) \
    (((size) + ZEND_MM_ALIGNMENT - 1) & ~(ZEND_MM_ALIGNMENT - 1))

/* WRONG: payload lands at an 8-aligned offset on purecap */
zend_ast *ast = (zend_ast *)((char *)ref + sizeof(zend_ast_ref));
/* RIGHT: payload starts at a 16-aligned offset */
zend_ast *ast = (zend_ast *)((char *)ref + ZEND_MM_ALIGNED_SIZE(sizeof(zend_ast_ref)));
```
Equivalently, pad the header struct to a 16-byte multiple (the AP37 fix) so
`sizeof(header)` is *already* aligned — do this when the header is a public
struct whose size other code depends on. Prefer the aligned-size macro when
the header size is used only to compute the carve offset. Every allocator
whose minimum bin / chunk granularity feeds these sites must itself be
16-aligned first (AP36/AP12) or the aligned offset still lands on an
8-aligned base.

**One root cause, ≥4 engine sites (PHP 8.4.9 Zend).** The same fix was
applied uniformly across the Zend Memory Manager small-bin table
(`zend_alloc.c` / `zend_alloc_sizes.h`, 16-align the 25-bin table, min 32),
the packed `HashTable` data block (`zend_hash.c` / `zend_types.h`), the
`zend_ast` carved after a `zend_ast_ref` (`zend_ast.c`, `zend_enum.c` —
`GC_AST` / `create_enum_case_ast` / `zend_ast_copy`), and the bcmath stack
arena `n_value` capability store (`ext/bcmath/bcmath.c`). All produced
SIGBUS BUS_ADRALN, all resolved by making the carve/arena granularity 16.

**Broadly reusable.** Every interpreter/VM/language-runtime port hits this:
Python, Ruby, Lua, and JS engines all carve a fixed object header followed
by an inline variable payload from one allocation. Grep the engine's
allocator and object-construction paths for `sizeof(<header>)`-relative
offsets before running the suite; a SIGBUS with no CHERI `si_code` deep in
`emalloc`/object-init paths is this pattern until proven otherwise.
**GUARD:** `__CHERI_PURE_CAPABILITY__`. See **AP37** (single-struct header
padding), **AP36**/**AP12** (the underlying allocator alignment these sites
depend on), and the type-safety note that `sizeof(void*) == 16` on purecap.

## AP69: Conservative Stack Scan Derived from a Small Stack Local

**Detect:** in any conservative GC / root scanner, find where the scan
pointer comes from. Look for `&some_local`, `&regs`, a `jmp_buf` address,
or a `stack_top`/`stack_start` field initialised from `&stack_dummy`. Then
compare `__builtin_cheri_length_get()` of that capability against the
distance the scan actually walks.
**Signal:** **CHERIBNDERR (`si_code=0xc`)** at a `0xffff…` stack address,
on **every** collection — not intermittently.

**Anti-pattern.** A conservative scanner spills the callee-saved registers
into a local buffer, takes that buffer's address as the low end of the
scan, and walks the whole C stack through it:

```c
/* shared/runtime/gchelper_generic.c — WRONG on purecap */
void gc_helper_collect_regs_and_stack(void) {
    regs_t regs;                     /* a jmp_buf: 0x1b0 bytes */
    gc_helper_get_regs(regs);
    /* the scan pointer inherits regs' 0x1b0-byte bounds ... */
    void **sp = (void **)(void *)&regs;
    gc_collect_root(sp, ((uintptr_t)MP_STATE_THREAD(stack_top) - (uintptr_t)sp)
                        / sizeof(uintptr_t));   /* ...then walks kilobytes */
}
```

On a conventional target this "works" because a pointer is just an address
and nothing bounds the walk. On purecap the scan capability carries `&regs`'
bounds and traps on the first load past them.

**This is the *authority* question, not the *object* question** — which is
what distinguishes it from AP53 (re-derive the object through the
allocator's page directory), AP06/AP21 (symbol-derived / virtual base
pointers), and AP17 (one-past-end). Here the target region is genuinely
valid memory; the problem is that no in-scope capability legitimately spans
it.

**Measured bounds in the MicroPython port — nothing local can be widened:**

| Candidate source | Length | Verdict |
|------------------|--------|---------|
| `&regs` (a `jmp_buf`) | `0x1b0` | far too small |
| `MP_STATE_THREAD(stack_top)` — declared `char *` | **`0x4`** | clang narrowed it: `py/cstack.c` initialises it from `&stack_dummy`, a `volatile int` |
| `__builtin_cheri_stack_get()` (CSP) | `0x8010000` main / `0x20000` pthread | the only authority spanning the stack |

Note the trap in row two: a field *declared* as `char *` is not
automatically a wide capability. Its bounds come from whatever it was
derived from, and capability bounds are **monotonic** — nothing derived
from a length-4 or length-0x1b0 capability can ever be widened back.

**Fix — derive from CSP, re-address, size from raw addresses:**

```c
#if defined(__CHERI_PURE_CAPABILITY__)
    void *csp = __builtin_cheri_stack_get();      /* spans this thread's stack */
    ptraddr_t lo  = __builtin_cheri_address_get((void *)&regs);
    ptraddr_t hi  = __builtin_cheri_address_get((void *)MP_STATE_THREAD(stack_top));
    ptraddr_t cb  = __builtin_cheri_base_get(csp);
    ptraddr_t ct  = cb + __builtin_cheri_length_get(csp);

    if (lo < cb) lo = cb;                          /* clamp to CSP's own extent */
    if (hi > ct) hi = ct;
    lo = (lo + sizeof(void *) - 1) & ~(ptraddr_t)(sizeof(void *) - 1);  /* round IN */
    hi &= ~(ptraddr_t)(sizeof(void *) - 1);
    if (hi <= lo) return;

    void **sp = (void **)__builtin_cheri_address_set(csp, lo);
    gc_collect_root(sp, (hi - lo) / sizeof(void *));
#else
    /* original expression preserved verbatim */
#endif
```

Four things matter and each is load-bearing:

1. **`__builtin_cheri_stack_get()` (CSP), not DDC.** DDC would also "work"
   and is **AP15** — it hands the GC unbounded authority over the whole
   address space, destroying the spatial safety the port exists to gain.
   (On musl purecap Linux, DDC is NULL anyway.)
2. **Compute the length from `ptraddr_t` differences.** Subtracting two
   capability-typed `uintptr_t` operands is **AP50** and emits
   `-Wcheri-provenance`; going through `__builtin_cheri_address_get()`
   clears it and states the intent.
3. **Round the window *inward* to `sizeof(void *)` (16 B).** Every
   conservative load is capability-sized; an unaligned one is `SIGBUS
   BUS_ADRALN`, not a CHERI `si_code`, and will be mis-triaged.
4. **Clamp to CSP's own base/top.** Both endpoints are attacker-of-last-
   resort inputs (one is another thread's recorded `stack_top`); clamping
   keeps the derived capability inside the authority you actually hold.

**Verify no alternate signal stack.** This whole approach assumes CSP spans
the *thread's* stack at the moment the scan runs. If the scan can be
entered from a signal handler installed with `sigaltstack()` /
`SA_ONSTACK`, CSP there spans the **altstack**, not the thread stack, and
the derivation silently produces a window over the wrong memory. In the
MicroPython port `sigaltstack`/`SA_ONSTACK` appear **nowhere** in the tree,
which was checked explicitly before adopting this — the `MP_THREAD_GC_SIGNAL`
handler runs on the signalled thread's own stack. Grep for it; if one is
installed, capture the thread's stack capability at thread start instead.

**Verify the GC still *reclaims*, not merely survives.** A bounds fix that
silently truncates the scan window makes collections stop faulting while
losing roots. Confirm with an allocate/drop/`collect` cycle that returns
the heap to its pre-allocation level (here: 50 x 2000 objects, `mem_alloc()`
back to baseline). Fixed 12 tests in this port.

**Guard:** `__CHERI_PURE_CAPABILITY__`. See **AP53** (object-side
re-derivation through the allocator's page directory), **AP06**, **AP21**,
**AP17**, **AP50**, **AP15**.

Found in: MicroPython v1.29.0-preview (`af38ee165f`)
`shared/runtime/gchelper_generic.c`; `ports/unix/gccollect.c` and
`ports/unix/mpthreadport.c` inherit the fix.

## AP70: A Benign Upstream Stack-Limit Race Becomes a Fatal (and Diagnosable) CHERIBNDERR

**Detect:** in the thread-creation path, look for a size/limit field that is
adjusted **after** `pthread_create()` but is **read by the new thread
itself** to compute its own stack limit. Intermittent by nature — a
pass/fail count will read completely clean; only a **whole-suite** CHERI
fault gate (see the harness note in the Debugging chapter) ever sees it.
**Signal:** **CHERIBNDERR (`si_code=0xc`)** where every `si_addr` sits at a
constant small offset below a page boundary — here every one ended in
`f80`, i.e. 128 bytes past the base of a page-aligned stack mapping.

**Anti-pattern.**

```c
/* ports/unix/mpthreadport.c — WRONG: the child races this subtraction */
pthread_attr_setstacksize(&attr, *stack_size);
pthread_create(&id, &attr, thread_entry, th_args);
*stack_size -= THREAD_STACK_OVERFLOW_MARGIN;   /* too late */
```

`*stack_size` aliases `th_args->stack_size`, which the new thread reads
(`thread_entry` -> `mp_thread_init_state` -> `mp_cstack_init_with_top`) to
set `MP_STATE_THREAD(stack_limit)`. With the GIL disabled the child runs
genuinely concurrently and can win the read, adopting a soft recursion
limit equal to the **whole** stack mapping (131072) rather than the
reserved value (122880) — larger than the 130832 bytes that actually exist
below `stack_top`. The soft check can then never fire and the recursion
runs off the base of the stack.

**Why CHERI changes the outcome.** On a conventional target this is a
latent guard-page crash, or nothing at all. On purecap the thread's **CSP
is bounded to exactly its stack mapping**, so descending past the base
traps immediately, deterministically, and with an address that names the
cause. Two consequences worth internalising:

- **CHERI is a bug-finding tool for upstream concurrency bugs.** This race
  is an **upstream MicroPython bug**, not CHERI-introduced. A porter who
  triages it as "a CHERI regression" will look in the wrong place for a
  long time. Report it upstream.
- **The purecap frame is ~2x larger**, which widens the race window and
  eats the margin. Measured here: one Python-level recursion costs
  **1104 bytes** of C stack on purecap — every saved register and every
  `mp_obj_t` in a frame is 16 bytes.

**Prove it by correlation, not by inspection.** Instrument the limit the
child *actually adopts* and run the reproducer many times:

| limit the thread adopted | outcome |
|--------------------------|---------|
| 122880 (correct: 131072 - 8192) | trips with 6992 bytes left -> `RuntimeError`, **11/11 passed** |
| 131072 (racing: unadjusted) | exceeds the 130832 that exist -> check never fires, **9/9 faulted** |

That 20/20 split is what turned a plausible story into a root cause. It
also *ruled out* the two leading hypotheses cheaply: no
`sigaltstack`/`SA_ONSTACK` anywhere in the tree, and no `SIGRT_8` (the GC
signal) in the crashing run's signal log — so the conservative stack-scan
fix (AP69) was not implicated and was left untouched.

**Fix — two parts, both needed:**

```c
/* (a) publish the final value BEFORE the child can observe it */
pthread_attr_setstacksize(&attr, *stack_size);   /* mapping unchanged */
*stack_size -= THREAD_STACK_OVERFLOW_MARGIN;     /* moved up */
pthread_create(&id, &attr, thread_entry, th_args);

/* (b) scale the MARGIN with pointer size, not just the stack */
#if defined(__CHERI_PURE_CAPABILITY__)
#define THREAD_STACK_OVERFLOW_MARGIN (8192 * (sizeof(void *) / 8))
#else
#define THREAD_STACK_OVERFLOW_MARGIN (8192)
#endif
```

Part (b) generalises well beyond this project: **any stack-overflow margin
or recursion-depth constant must scale with `sizeof(void *)`, not merely
the stack size itself.** Many projects already scale the *stack* with
pointer size (here `ports/unix/stack_size.h` did) and forget the margin
protecting it — at 2x frame size, a fixed 8192-byte margin is only ~6
frames of slack for the deepest frame plus everything the "recursion depth
exceeded" path needs.

Hit rate before -> after: `thread/stress_recurse.py` alone, traced: 9/20 ->
**0/20**; the `thread/` subset via the suite runner: 10/10 -> **0/20** (and
27 tests passing where 26 did).

**Distinct from AP14** (stack size underestimation). Here the stack is the
right size — the *limit* is wrong — and the mechanism is a data race, which
AP14 is not.

**Guard:** `__CHERI_PURE_CAPABILITY__`.

Found in: MicroPython v1.29.0-preview (`af38ee165f`)
`ports/unix/mpthreadport.c`, via `tests/thread/stress_recurse.py`.

## AP71: Callback / Timer Sub-Object Embedded in a MAP_SHARED Zone

**Signal:** CHERIPERM (0xd) at **worker/child startup** — on the store of a
function-pointer handler or a capability `data`/`log` field into the zone,
*not* on later data access.
**Detect:** grep for shm/slab-zone-resident structs that embed an event,
timer, or work-item carrying a function-pointer `handler` plus capability
`data`/`log` plus rbtree/list links. The tell is that a plain use of the
zone works, but a config that arms the embedded callback (nginx: a
`server ... resolve` inside an upstream `zone`, which sets up an in-zone
resolve timer) faults the instant a worker calls `init_worker` /
`ngx_add_timer`.

The AP40/AP58 offset-conversion recipe re-derives *pointer fields* from a
process-local base — but it has no answer for a **callback object**. A timer
event is a process-local rbtree node whose `handler` is a raw function
pointer (a code capability that cannot be an offset) and whose `data`/`log`
are live per-process capabilities. Storing any of those into MAP_SHARED
clears the tag on the store (AP58), so the first `event->data = uscf` /
`ngx_add_timer(&host->event, …)` faults CHERIPERM before the callback ever
runs.

**Anti-pattern (nginx dynamic-DNS resolve into a shared upstream zone):**
```c
/* the resolvable host lives in the shm zone; its timer event does too */
host->event.handler = ngx_http_upstream_zone_resolve_handler;
host->event.data    = uscf;              /* CAP store into MAP_SHARED -> 0xd */
ngx_add_timer(&host->event, timer);      /* rbtree links into the zone too */
```

**Fix:** You cannot offset-convert a callback object field-by-field. Move the
**whole object out of the zone** into per-worker process-local memory and
recover it in the callback:
```c
/* per-worker, allocated from cycle->pool (process-local, full caps) */
typedef struct {
    ngx_event_t                     event;   /* handler + data + timer links */
    ngx_http_upstream_srv_conf_t   *uscf;
    ngx_http_upstream_host_t       *host;    /* real cap to the in-zone host */
} ngx_http_upstream_zone_resolve_ctx_t;

ctx = ngx_pcalloc(cycle->pool, sizeof(*ctx));   /* NOT in the zone */
ctx->event.handler = resolve_handler;
ctx->event.data    = ctx;                        /* process-local: fine */
ngx_add_timer(&ctx->event, timer);
/* the handler recovers everything by casting event->data back to ctx */
```
Only zone-resident **data** (peer records, sockaddrs, list links) gets the
AP40/AP58 offset treatment; the callback machinery is lifted out entirely.
On non-CHERI the `#else` branch keeps the upstream in-zone event.

Distinct from AP40 (offset-convert a data pointer field) and the general
"function pointers can't live in shm" note under AP40: AP71 is the *fix
strategy* for an embedded callback/timer aggregate — relocate the object,
don't convert it. See AP58 for why the store faults at all, AP72 for the
list-walk that pairs with it.

**Guard:** `__CHERI_PURE_CAPABILITY__`.

Found in: nginx 1.30.2 `src/http/modules/ngx_http_upstream_zone_module.c`
(`ngx_http_upstream_zone_resolve_ctx_t`), via `upstream_resolver.t` and 5
other `server ... resolve`-in-`zone` tests (all crashed a worker at startup
before the fix; all PASS after, 0 CHERI faults).

## AP72: Intrusive-List `**pp` Splice Can't Carry a Shared-Memory Re-Derivation Base

**Signal:** CHERITAG (0xa) or CHERIBNDERR (0xc) on dereference of a link that
was spliced through a `T **` "pointer to the link slot".
**Detect:** grep offset-converted intrusive lists still spliced with the
classic `for (pp = &head; *pp; pp = &(*pp)->next) …; *pp = (*pp)->next;`
idiom. In an offset-based shm list the link slot holds an *untagged in-zone
address*, so a `T **` aimed at that slot has no base capability from which to
re-derive the next node.

The `**pp` idiom is elegant on flat memory because the link slot *is* a
pointer. Under the AP40/AP58 offset discipline the slot is a bare
`ngx_shm_addr_t` (a `size_t` address); taking its address as a `T **` and
loading `*pp` yields a raw integer reinterpreted as a capability — tag 0, or
bounds inherited from the wrong object — which faults on the next hop.

**Anti-pattern:**
```c
for (pp = &peers->peer; *pp; pp = &(*pp)->next) {   /* *pp is an offset now */
    if (*pp == target) { *pp = (*pp)->next; break; }
}
```

**Fix:** Walk with an explicit `(prev, node)` pair, re-deriving each node's
full capability from the zone base every step, and write links through the
shm-writer — never through a `T **`:
```c
prev = NULL;
for (peer = ngx_rr_deref(base, peers->peer); peer;
     peer = ngx_rr_deref(base, peer->next))
{
    if (peer == target) {
        if (prev) ngx_shm_pset(&prev->next, peer->next);   /* writer macro */
        else      ngx_shm_pset(&peers->peer, peer->next);
        break;
    }
    prev = peer;
}
```

Distinct from AP47 (choosing the wrong derivation *base*): AP72 is the
control-flow shape — the double-indirection splice has *no* base to offer at
all and must be rewritten as a single-indirection walk. Pairs with AP40/AP58
list conversion.

**Guard:** `__CHERI_PURE_CAPABILITY__`.

Found in: nginx 1.30.2 upstream shared-zone peer-list removal
(`ngx_http_upstream_zone_module.c` `remove_peer_locked` / the resolve
`preresolve` splice).

## AP75: Reading Your Own Sealed .text / Code Segment as Data (Startup CRC/Checksum over the Code Region)

**Signal:** **CHERISEAL (si_code 0xb)** — a *sealed*-capability fault, a
family distinct from the CHERITAG(0xa)/CHERIBNDERR(0xc)/CHERIPERM(0xd)
codes. A plain `si_code=0x[acd]` fault grep MISSES it — widen the gate to
`0x[a-d]`.
**Detect:** grep for a CRC / hash / integrity scan whose start address is
derived from a *code* symbol — `&_init`, `&_fini`, a function address, or
any `(cpuaddr)&<code_symbol>` — that is then walked byte-by-byte as data.
The classic site is a boot-time checksum over the program's own text
segment.

**Root cause.** On CHERI purecap, the address of a code symbol (`&_init`)
is a **sealed code-sentry capability** — it carries EXECUTE authority and
is sealed so it can only be used as a branch target, never dereferenced as
data. A data-read loop over that capability traps CHERISEAL (0xb) on the
first load. Neither `__builtin_cheri_ddc_get()` nor
`__builtin_cheri_global_data_get()` is a substitute: they cover the DATA
region, not `.text`, so re-basing one onto a text address yields an
untagged capability that then faults CHERITAG (0xa).

**Anti-pattern (NASA cFS PSP core-image CRC):**
```c
/* psp/fsw/pc-linux/src/cfe_psp_memory.c — CFE_PSP_GetCFETextSegmentInfo */
extern char _init, _fini;
*SizeOfCFESegment = (cpuaddr)&_fini - (cpuaddr)&_init;
return (void *)(cpuaddr)&_init;      /* sealed code-sentry cap */
/* consumed by cfe_es_task.c:405 CFE_ES_CalculateCRC → reads it as data
   → CHERISEAL (0xb) on the first byte. */
```

**Fix.** Derive a **LOAD-permitted DATA capability** that covers the text
range `[_init, _fini)` from the **program counter capability** (PCC spans
the executable mapping with LOAD permission), then bound it to the range —
with a **tag-check fallback** to the existing "PSP text info unavailable"
path (checksum sentinel `0xFFFF`) if PCC does not span the requested
range:
```c
#ifdef __CHERI_PURE_CAPABILITY__
    void *pcc = __builtin_cheri_program_counter_get();
    ptraddr_t start = (ptraddr_t)(cpuaddr)&_init;
    ptraddr_t end   = (ptraddr_t)(cpuaddr)&_fini;
    void *seg = __builtin_cheri_address_set(pcc, start);
    seg = __builtin_cheri_bounds_set(seg, end - start);
    if (!__builtin_cheri_tag_get(seg)) {
        /* PCC bounds don't span [_init,_fini) — report unavailable */
        return CFE_PSP_ERROR;            /* CRC path uses 0xFFFF sentinel */
    }
    *PtrToCFESegment = seg;              /* LOAD-permitted DATA view of .text */
#else
    *PtrToCFESegment = (void *)(cpuaddr)&_init;
#endif
```
The CRC then reads `.text` as data cleanly, with no behavioural change on
non-CHERI.

**Guard:** `__CHERI_PURE_CAPABILITY__`.

Distinct from AP06 (subobject bounds on a *data* symbol address). AP75 is
specifically about reading a **code** region as data: the address is a
sealed executable capability, not merely a narrowly-bounded data one. If
the checksum is purely cosmetic and PCC-derivation is not desired, guarding
it to the existing unavailable-path sentinel under
`__CHERI_PURE_CAPABILITY__` is an acceptable alternative.

Found in: NASA cFS (Bootes, 97dbe0ed) PSP
`psp/fsw/pc-linux/src/cfe_psp_memory.c` `CFE_PSP_GetCFETextSegmentInfo`,
fault surfacing at `cfe/modules/es/fsw/src/cfe_es_task.c:405`
(`CFE_ES_CalculateCRC` over the CFE core image). Runtime-proven: T3 boots
`core-cpu1` through `CFE_ES_TaskInit` into the functional suite, 0 CHERI
faults.

## AP76: Caller/Test Backing Storage Sized for 8-Byte Pointers Overruns When an API Writes a 16-Byte Capability

**Signal:** CHERIBNDERR (0xc) — inside an out-parameter API that writes a
`void*`, faulting on the store into caller-provided backing storage whose
element is too small to hold a capability.
**Detect:** grep for an out-parameter API that writes a pointer/address
(`void*`) into a caller-supplied array or struct slot whose element type is
sized on a `sizeof(void*)==8` assumption — an 8-byte scalar, a
`long`/`uint64_t`, or a struct whose element size is 8 bytes. The store is
correct; the *destination element* is too small.

**Root cause.** This is an **AP04-class storage-type bug on the CALLER
side.** The API contract is to write a full `void*` — 16 bytes on purecap.
Caller backing storage declared as an 8-byte-per-element array (valid only
because `sizeof(void*)==8` on conventional targets) is overrun by the
16-byte capability store, tripping the element's bounds.

**Anti-pattern (NASA cFS cfe_testcase TBL GetAddresses):**
```c
/* cfe/modules/cfe_testcase/src/tbl_content_access_test.c */
CFE_TEST_TestTable_t *TblPtrs[2];        /* WRONG: 8 bytes/elem on
                                            conventional targets */
CFE_TBL_GetAddresses((void **)TblPtrs, 2, TblHandles);
/* CFE_TBL_GetAddresses writes a table ADDRESS (void*) via *TblPtrs[i]
   → a 16-byte capability store overruns the 8-byte element → 0xc */
```
Here the array element type happened to be 8 bytes; the cast to `void**`
hid that the stride did not match a capability.

**Fix.** Type the backing storage to hold a full `void*` capability —
`void*[]`, capability-sized. No assertion or API change is needed; the cFE
API itself is correct.
```c
void *TblPtrs[2];                        /* capability-sized elements */
CFE_TBL_GetAddresses(TblPtrs, 2, TblHandles);
```

**Guard:** `__CHERI_PURE_CAPABILITY__` (the storage may keep its original
type on non-CHERI, or simply use `void*[]` unconditionally).

Cross-reference **AP04** (const-strip / pointer round-trip through an
integer type) and **AP29** (`void*` write-target size mismatch): AP76 is
the *caller-side backing-storage* form — the API writes a valid capability,
but the destination slot cannot hold it. When triaging a CHERIBNDERR
*inside* a pointer-writing API, suspect the caller's out-parameter storage
type before the API.

Found in: NASA cFS (Bootes, 97dbe0ed)
`cfe/modules/cfe_testcase/src/tbl_content_access_test.c`
(`TestGetReleaseAddresses`, ~line 113). Runtime-proven fixed: T3
cfe_testcase functional suite, 0 CHERI faults.

## AP77: Morello LLVM `-O2` Miscompile (Isolate per-object `-O1` / per-function `optnone`)

**Signal:** **none.** This is not a CHERI fault — there is **no `si_code`,
no SIGSEGV/SIGBUS, no compiler warning, and strace is clean.** It surfaces
as a *silent wrong runtime value* produced by correct, well-defined C. In
wolfSSL 5.9.1 the symptom was `wc_EncryptedInfoParse` returning
`BUFFER_E` (-132) when parsing an encrypted PEM key (`DEK-Info: DES-CBC,…`),
failing three API tests with no fault of any kind.
**Detect:** the defining profile is an **optimization-level dependence that
is specific to purecap**:

1. The same patched tree built **natively** (matched configure flags, host
   compiler) **passes**.
2. The purecap build **passes at `-O1` and `-O0`** but **fails at `-O2`**.
3. Rebuilding the one library object at `-O1` (archive-member swap:
   `ar r lib.a obj.o`) **fixes it** — that names the file.
4. `__attribute__((optnone))` on a single function in that file **fixes it**
   — that names the function.

See the debugging chapter, *Isolate a failure that appears only under
purecap at `-O2`*, for the full mechanical narrowing procedure (native A/B →
`-O1`/`-O0` → per-object archive swap → per-function `optnone` →
UB-vs-codegen classification).

**Root cause.** A Morello LLVM `-O2` code-generation defect — **not** a CHERI
type/provenance bug in the source. Before claiming this, read the isolated
function for undefined behavior (out-of-bounds pointer creation, provenance
laundered through an integer, aliasing violations). If it is UB, fix the
code — it is one of the other anti-patterns, not AP77. AP77 applies **only**
when the C is well-defined and the result is still wrong at `-O2`. In wolfSSL
`wc_EncryptedInfoParse` the body is pointer comparisons and subtractions
within a single buffer — well-defined — yet `-O2` miscompiles it under
purecap.

**Anti-pattern / fix (wolfSSL `wolfcrypt/src/asn.c`):** apply
`__attribute__((optnone))` to the **single** miscompiled function, guarded
for purecap + clang, leaving the body **unchanged**:
```c
#if defined(__CHERI_PURE_CAPABILITY__) && defined(__clang__)
/* Morello LLVM -O2 miscompiles this function under purecap: encrypted-PEM
 * parsing returns BUFFER_E (-132) at -O2 only (passes native, and purecap
 * -O1/-O0). The C is well-defined; this is a toolchain codegen bug. Pin
 * this one function to no optimization until the toolchain is fixed.
 * Reported upstream. See guide AP77. */
__attribute__((optnone))
#endif
int wc_EncryptedInfoParse(EncryptedInfo *info, const char **pBuffer,
                          size_t bufSz)
{
    /* ... body unchanged ... */
}
```
Do **not** lower optimization for the whole library, do **not** rewrite the
function, and **report the reproducer upstream to the toolchain** — the
`optnone` is a pin, not a repair.

**`optnone`, not `-O1` on the whole object.** Pinning the single function is
narrower (and self-documenting at the defect site) than compiling the entire
file at `-O1`; prefer it once step 4 has localized the function.

**Pervasive form — when the miscompile is NOT isolable, build the WHOLE
project at `-O1` (Qt Base v6.11.1).** The wolfSSL case above is the *isolated*
form: a single function, pinned with `optnone`. A large C++ framework can hit
the *pervasive* form, where the Morello LLVM 1.9 `-O2` defect reaches dozens of
unrelated translation units and no single function/object isolation terminates.
In the qtbase core-only port, **69 corelib tests pass at `-O1` but fail at
`-O2`** (Qt's `RelWithDebInfo` default is `-O2 -g`), spanning the most
fundamental types — `QPoint`, `QString`, `QDate`, `QList`, `QMetaObject` — with
a *mix* of symptoms: some are silent wrong values (the classic AP77 profile),
and some are `-O2`-exposed capability-bounds faults (CHERIBNDERR 0xc) that
simply do not occur at `-O1`. The per-object/per-function narrowing does not
converge because the defect is spread across the framework, not localized.

The correct mitigation is to **force the entire project down to `-O1`** rather
than hunt per-function pins. For a CMake/Qt project:
```bash
# build.sh / CMake configure — override Qt's RelWithDebInfo -O2 default
-DQT_USE_DEFAULT_CMAKE_OPTIMIZATION_FLAGS=ON \
-DCMAKE_C_FLAGS_RELWITHDEBINFO="-O1 -g" \
-DCMAKE_CXX_FLAGS_RELWITHDEBINFO="-O1 -g"
```
`QT_USE_DEFAULT_CMAKE_OPTIMIZATION_FLAGS=ON` makes Qt honor the standard CMake
`CMAKE_*_FLAGS_<CONFIG>` variables instead of substituting its own tuned
`-O2`/`-O3` sets, so the `-O1` override actually takes effect. Document the
pin loudly in `build.sh` so a future maintainer does not "optimize" it back to
`-O2`, and see the build-systems note in *index.md → Build System Tips*.

**Decision rule — isolated vs pervasive.** First try to isolate (steps 3–4
above). If per-object `-O1` swap and per-function `optnone` name a *single*
function, use `optnone` (wolfSSL). If the miscompile recurs across many
unrelated TUs and dozens of tests — so that no isolation terminates — stop
hunting and build the whole project at `-O1` (qtbase). Either way the root
cause is identical (a Morello LLVM `-O2` codegen defect, not a CHERI source
bug) and the correct response is the same: **report the reproducer upstream to
the toolchain**; the `-O1`/`optnone` pin is a stopgap, not a repair.

**Debug / printf / trace builds MASK it — do not chase it with
instrumentation.** `--enable-debug`, extra logging, or an added `printf`
change code generation and can make the failure disappear entirely (observed
with wolfSSL's `--enable-debug` and `--enable-debug-trace-errcodes`). A
diagnostician who reaches for prints first will conclude the bug "went away"
and re-triage it as flaky — this cost **six fixer dispatches** on wolfSSL,
most of them spent instrumenting the *symptom* (an apparent "Proc-Type
header omitted on write" value-divergence) rather than isolating the
miscompile. Narrow it by **optimization level and object/function swaps**,
never by adding diagnostics to the hot path.

**Guard:** `__CHERI_PURE_CAPABILITY__` (plus `__clang__`, since the attribute
and the defect are specific to Morello LLVM).

Cross-reference the debugging chapter's *Isolate a failure that appears only
under purecap at `-O2`* (the step-by-step isolation) and *Establish a
non-CHERI host baseline with MATCHED flags* (step 1). See also AP70 — like
that upstream stack race, CHERI/the toolchain is the **detector** of a defect
that is not a CHERI type bug, and the correct response includes an upstream
report, not just a local pin. Found in: wolfSSL 5.9.1
`wolfcrypt/src/asn.c` (`wc_EncryptedInfoParse`); single site; fixes
`test_wolfSSL_PEM_PrivateKey`, `test_wolfSSL_PEM_write_bio_encryptedKey`,
`test_wolfSSL_PEM_get_EVP_CIPHER_INFO`, and the `test_wolfSSL_PEM_read`
family (isolated form). Also found in: Qt Base v6.11.1 — the **pervasive**
form, mitigated by building the whole project at `-O1` (69 corelib tests
fail at `-O2`, across `QPoint`/`QString`/`QDate`/`QList`/`QMetaObject`).

## AP79: musl Purecap `pthread_setname_np` / `pthread_getname_np` on the Calling Thread Return EFAULT

**Signal:** **EFAULT** (returned as the error code: `14`, "Bad address"). It
is **not** a CHERI fault. There is no `si_code`, and the process keeps
running. Most projects ignore the return value or only log it ("failed to
set name"), so the only visible symptom is threads with no names, or
warn-level log noise.
**Detect:**
- grep `pthread_setname_np(pthread_self()` and
  `pthread_getname_np(pthread_self()`, plus wrappers that pass the calling
  thread.
- With strace, the libc call becomes a `prctl` that the kernel rejects
  although strace can still decode the string:
  ```
  prctl(PR_SET_NAME, "selfname")      = -1 EFAULT (Bad address)
  prctl(PR_GET_NAME, 0xfffff00e951c)  = -1 EFAULT (Bad address)
  ```
  A direct `prctl(PR_SET_NAME, "name")` from the application in the same
  process returns 0.

**Root cause (libc defect, not application code):** for the calling thread,
musl implements these functions with `prctl(PR_SET_NAME/PR_GET_NAME, ...)`.
In the Morello musl build (checked on LLVM 1.9 / musl
`morello-release-1.9.0`), the name buffer reaches the variadic `prctl` as
an untagged integer. A PCuABI kernel needs a valid capability for that
argument, so it rejects the call with EFAULT. This is the AP01 shape
inside libc. The **other-thread** path is not affected: it writes
`/proc/self/task/<tid>/comm` through `open`/`write`, and naming a
different thread works.

**Fix:** for the calling thread, call `prctl` yourself so that the kernel
receives a real pointer. Keep the upstream call for every other target:
```c
#include <sys/prctl.h>
#if defined(__CHERI_PURE_CAPABILITY__)
    (void)prctl(PR_SET_NAME, name);                 /* self only */
#else
    (void)pthread_setname_np(pthread_self(), name);
#endif

#if defined(__CHERI_PURE_CAPABILITY__)
    prctl(PR_GET_NAME, thread_name);                /* buffer >= 16 bytes */
#else
    pthread_getname_np(pthread_self(), thread_name, sizeof(thread_name));
#endif
```
Only use this at call sites that name the *calling* thread. A call that
names another thread (`pthread_setname_np(tid, ...)` from the creator) is
fine as written. `PR_SET_NAME` truncates the name to 15 characters plus
the NUL, which is the same limit Linux applies to `pthread_setname_np`.

**Guard:** `__CHERI_PURE_CAPABILITY__`. Remove it once the musl defect is
fixed. Rerun the strace probe above on new toolchain releases.

**Do not label it a project bug.** Record these sites in PATCHES.md as a
libc workaround, like AP51 (a kernel artifact). The fix is local and
mechanical, but it does recur: PX4-Autopilot v1.17.0 had **10 self-naming
sites in 7 files**. Four came from the earlier port's patch (two in
`tasks.cpp`, one each in `px4_posix_impl.cpp` and `px4_sem.cpp`). The other
six only showed up as EFAULT in the Phase 5 strace run (`WorkQueue.cpp`,
`work_thread.c`, the `sim_send`/`sim_rcv` threads in `SimulatorMavlink.cpp`,
and two `getname` calls in `cdev_platform.cpp`). Grep for all of them up front instead of fixing them
one test run at a time. After the fix: 17 `PR_SET_NAME` calls across the
29-test run, 0 EFAULT.

## AP80: musl mallocng Cannot free() an Allocation ≥ 4 GiB under Purecap (libc Defect)

**Signal:** CHERITAG (0xa) with `si_addr=0x20`, faulting **inside musl's own
`get_meta`** (reached from `free`), with **no application code on the stack**.
The `malloc` itself *succeeds*; only the matching `free` faults. This is a
musl libc limitation, **not** an application anti-pattern — but it is worth a
catalog entry because a test that *deliberately* allocates ≥ 4 GiB (large-file
/ big-buffer stress tests) cannot pass on musl purecap, and the fault
signature misleads: a CHERITAG at a tiny `si_addr` inside libc looks like an
application tag-strip bug until you see there is no application frame.

**Detect:**
- grep tests for deliberate ≥ 4 GiB allocations (`malloc`/`new`/`reserve`/
  `resize` of `4*1024*1024*1024` or larger; "bigdata"/"large" test names).
- strace shows the fault with `si_addr=0x20` and the backtrace bottoms out in
  musl `get_meta` / `free`, not in the project.
- Confirm with a minimal, no-project reproducer — one `free(malloc(N))`:

```c
/* musl-free-4gib.c — crashes at N >= 4 GiB, OK just below */
#include <stdlib.h>
int main(int argc, char **argv) {
    size_t n = strtoull(argv[1], 0, 0);
    void *p = malloc(n);     /* succeeds */
    free(p);                 /* CHERITAG (0xa), si_addr=0x20, in get_meta */
    return 0;
}
/* ./m 4294967296  -> crashes   (exactly 4 GiB)
 * ./m 4261412864  -> OK        (just under 4 GiB) */
```

**Root cause (libc, not the application):** musl's mallocng stores the offset
from an allocation back to its group metadata in a **32-bit field**
(group-offset). An allocation ≥ 4 GiB (2³² bytes) cannot be addressed by that
field, so on `free` the metadata recovery (`get_meta`) derives an invalid
capability and faults with a cleared tag. The ceiling is exactly 4 GiB: the
reproducer above passes at `0xFEFF0000` and crashes at `0x100000000`.

**Fix:** none at the application layer — the defect is in musl mallocng and is
**out of scope** for an application port. Options, in order of preference:
1. **Classify the test(s) as BLOCKED-ON-MUSL** and document them (with the
   minimal reproducer) rather than editing the application. This is the
   correct disposition — do not alter test assertions or sizes to "pass"
   (that is a prohibited test fix).
2. If the project's own allocations (not a stress test) need ≥ 4 GiB, route
   those through `mmap(MAP_ANONYMOUS)` directly, which does not go through the
   mallocng group metadata.
3. Report upstream to the Morello musl maintainers; remove the classification
   once the group-offset field is widened.

**Guard:** `__CHERI_PURE_CAPABILITY__` (the 4 GiB ceiling is specific to the
purecap mallocng build). Distinct from AP56 (`malloc_usable_size` reading
*before* the allocation): AP80 is `free` of a *too-large* allocation, inside
`get_meta`, driven by a 32-bit metadata field — not a bounds read of chunk
headers.

**strace renders this fault SYMBOLICALLY.** On the CHERI-Linux/Morello host
the `0xa` CHERITAG shows up in strace as `si_code=SEGV_CPERR`, **not** as a
numeric `si_code=0xa`. A fault-count gate matching only the numeric form will
miss it entirely (see the debugging chapter's symbolic-`si_code` note) — which
is exactly how the original zstd port's `--max` fault went undetected.

**Application-side fix (zstd v1.5.7 reopen — confirming instance of option 2).**
Where a project's *own* allocation (not a stress test) legitimately needs
≥ 4 GiB, routing it through `mmap`/`munmap` is the correct disposition. `zstd
--max` sets `ldmHashLog=30`, making the custom `cwksp` workspace a single
~8.6 GiB `malloc` whose `free` faulted `SEGV_CPERR` in musl `get_meta` **even
though the returned capability was `addr == base`** and the compression output
was byte-identical to native (so it is a size-threshold bug, not an alignment
or representability one — distinct from AP12). The fix backs cwksp allocations
≥ a 4 GiB threshold with `mmap`/`munmap` instead of `malloc`/`free`, guarded by
`__CHERI_PURE_CAPABILITY__` and applied only on the default-allocator path
(custom-allocator and `< 4 GiB` paths unchanged); no compression-output change.
See `lib/compress/zstd_cwksp.h` (`ZSTD_cwksp_mmap_alloc`/`_free`,
`ZSTD_CWKSP_MMAP_THRESHOLD`).

Found in: Qt Base v6.11.1 — 4 corelib tests deliberately allocate ≥ 4 GiB and
hit this (`tst_qbuffer`, `tst_qbytearray_large`, `tst_qbytearraymatcher`,
`tst_qcryptographichash_bigdata`); classified OUT-OF-SCOPE with repro
`_work/qtbase/repro/musl-free-4gib.c`. Also zstd v1.5.7 reopen — `zstd --max`
(~8.6 GiB cwksp), fixed in-application via mmap-backed large allocations
(above).

## AP81: Integer-Derived Pointer Reconstruction Fails on a NULL-DDC Platform (Morello-Linux/musl)

**Signal:** CHERITAG (0xa) — strace renders it `si_code=SEGV_CPERR` (see the
debugging chapter's symbolic-`si_code` note).
**Applies to:** any port on Morello-Linux/musl that round-trips a pointer through
a language-level or stored integer and reconstructs it later.

**The platform fact.** On Morello-Linux/musl the **Default Data Capability (DDC)
is NULL (tag=0)** — measured directly on the target. The CheriBSD idiom "rebuild a
pointer from a bare integer address via `__builtin_cheri_address_set()` on the DDC"
(or `cheri_ddc_get()`, AP15) therefore yields an **untagged** pointer, and the first
dereference faults CHERITAG. There is no process-wide authority capability to launder
a bare integer back into a usable pointer. This is the single **dominant systemic
driver** on this platform: every API that stores a pointer as an integer and rebuilds
it elsewhere is broken.

**Detect:** grep for `(void *)(uintptr_t)<int>`, `PyLong_AsVoidPtr`, a live OS handle
(dlopen handle, `pthread_t`) stashed in an `int`/`uint64_t`/Python-int field and cast
back at the use site. `-Wcheri-capability-misuse` catches the explicit C cast (AP01);
the dangerous cases compile **clean** because the round-trip happens at the language
level (a Python `int`, a stored `uint64`).

**Fix — thread the REAL capability through; never reconstruct from the integer.**
Store the live `void*`/handle in a capability-carrying container (a `PyCapsule`, the
actual pointer type, or a companion map keyed by identity, AP15) and recover it where
it is used.

CPython 3.13.3 exemplars (the dominant lever in the whole port):
- **ctypes CDLL `_handle`.** Upstream stores the `dlopen` handle as a Python `int` and
  rebuilds it via `PyLong_AsVoidPtr` for every `dlsym`/`in_dll`/`dlclose`. On null-DDC
  the rebuilt handle is untagged → `dlsym` faults → **~20 `test_ctypes` submodules crash
  from the ONE plain `dll.func` idiom.** Fix: `py_dl_open` returns a `PyCapsule` carrying
  the real `void*` (`_ctypes_dlhandle_new`), recovered via `_ctypes_dlhandle_get` at every
  use site (`_ctypes/callproc.c`, `_ctypes/_ctypes.c`). Off-CHERI it still returns a
  `PyLong` — behavior identical. This one fix also cleared the spawned-child
  multiprocessing/subprocess/`concurrent.futures` cluster.
- **`pthread_t`.** The `ident → (pthread_t)(uintptr_t)id` round-trip in `pthread_kill`
  (`signalmodule.c`) and `pthread_getcpuclockid` (`timemodule.c`) produced an untagged
  `pthread_t` → SEGV_CPERR in musl. Fix: an `ident → pthread_t` **companion map**
  (`thread_pthread.h`), populated at thread start, recovered via
  `_Py_pthread_ident_to_handle` (AP15). A `(pthread_t)(uintptr_t)id` cast is NOT a fix —
  it is still provenance-free.

**FUNDAMENTAL (unfixable) sub-case.** When a bare integer is the ONLY input and no live
capability of the same provenance is in scope, reconstruction is **impossible** on
null-DDC. `ctypes.from_address(int)`, `PyLong_AsVoidPtr(int)`, `cast(int, …)`: the caller
hands a raw address and expects a usable pointer. Classify these **CHERI-EXPECTED /
CHERI-FUNDAMENTAL** (same class as 16-byte `sizeof`/`repr` differences), prove each
per-subtest by **deselection** (removing exactly that subtest leaves the file CHERI-clean
while its non-integer siblings PASS), and document them as platform limitations. Do NOT
fabricate a capability from the integer.

**Reusable pattern — the address→capability provenance registry (test harnesses and
interpreters that pass pointers as text).** When a harness or embedded interpreter
round-trips object pointers through a **decimal/hex string** (SQLite's `testfixture` prints
pointers with `"%p"` and parses them back with `sqlite3TestTextToPtr`; many TCL/Python test
glues do the same), the null-DDC fact applies at scale: the string carries only an address,
so the parse side cannot rebuild a tagged pointer. The companion-map idea (AP15) generalizes
into a **per-process registry keyed by address**:
- **Producers register.** Every site that stringifies a live pointer (`"%p"`, a
  make-pointer-string helper, an `*_addr` function) first calls
  `sqlite3TestRegisterPtr(p)` to record the full capability under its address.
- **Consumers look up, never rebuild.** The parse side (`sqlite3TestLookupPtr`) returns the
  registered capability for an exact address match, and for an **interior** address falls
  back to a bounds-**containment** scan and re-derives via `__builtin_cheri_address_set()`
  from the registered base capability (preserving tag/provenance/bounds). This handles
  test expressions that form `&p[2]` as `[expr {$PTR+16}]`.

SQLite 3.53.2 exemplar: a registry in `src/test1.c` with producers hooked across
`test1/2/3/_blob/_malloc/_mutex/_quota.c` resolved the dominant testfixture hazard — a
crash-sim child recovering an untagged `Btree*` (`crash8.test`), interior-pointer table
functions (`tabfunc01`), and (once `test_malloc.c`'s `hexToInt` was taught to accept the
**uppercase** hex `"%p"` emits) the `memsubsys2` free-accounting cascade. This is the
harness-side analogue of AP16's "a bug in the harness is still a real bug" rule: registering
a pointer is **not** test tampering (expect the automated test-mod warning to flag the
registry file — a false positive), and the whole mechanism is guarded
`#ifdef __CHERI_PURE_CAPABILITY__` with the non-CHERI path unchanged.

**Relationship:** AP01 is the compile-visible explicit-cast form; AP15 is the
companion-map recovery technique; AP35 is the `PyCapsule` technique for language runtimes.
AP81 is the platform fact that ties them together and makes the CheriBSD DDC-rebuild
workaround inapplicable on Morello-Linux. AP86 is the same NULL-DDC fact on the
*read-a-libc-const-global* side (no integer involved). **Guard:** `__CHERI_PURE_CAPABILITY__`.

## AP82: libffi Has No Working Purecap Closure or Variadic Path on Morello-Linux (BLOCKED-ON-DEP)

**Signal:** CHERITAG (0xa) / `si_code=SEGV_CPERR`.
**Disposition:** external dependency defect — same class as AP80 (BLOCKED-ON-MUSL).

The CTSRD-CHERI libffi fork (`v3.4.4-cheriabi`, CheriBSD-targeted) **assembles and
links** under `-mabi=purecap` on Morello-Linux (its aarch64 asm uses c-registers,
clearing the AP10 blocker that stops upstream libffi 3.4.6), and **plain `ffi_call`
works.** But two paths have no working purecap implementation on Morello-Linux/musl:

1. **Closures (ctypes `CFUNCTYPE` callbacks).** `ffi_closure_SYSV` returns with
   `csp` / frame-pointer `c29` **UNTAGGED** across the closure's inner call+return,
   even though every invariant holds at entry (tag valid, in-bounds, LoadCap,
   16-aligned, Executive mode) → SEGV_CPERR on every callback.
2. **Variadic `ffi_call`.** Faults inside musl `pop_arg` / `va_arg` reading a
   capability variadic argument (musl's `va_arg` handling of a 16-byte cap).

**Proof it is external:** a standalone ~30-line C program linked against `libffi.a`
reproduces both with **zero application involvement**. A static-trampoline swap and an
Executive-mode entry were both **proven non-fixes**.

**Detect:** FFI tests that create a `CFUNCTYPE` callback or call a variadic C function
(printf-style) fault SEGV_CPERR, with the frame bottoming out in `ffi_closure_SYSV` /
musl `pop_arg`·`printf_core`, scoped to the FFI dependency, not the application.

**Fix:** none in-tree. Classify the affected tests **BLOCKED-ON-DEP**, document them with
the standalone reproducer, and report upstream. All libffi edits live inline in
`build.sh` (it is an external dep fetched there), **never** in the application patch. Do
not edit test assertions or scope to make it "pass" (a prohibited test fix). CPython:
16 faults — closures: `test_ctypes.{callbacks,refcounts,random_things,simplesubclasses,memfunctions,code}`;
variadic: `test_capi.{exceptions,sys,unicode}`, `test_ctypes.python_api`, `test_bytes`.

**Guard:** `__CHERI_PURE_CAPABILITY__`. Related: AP80 (same disposition), AP10 (the asm
blocker the fork clears), AP81 (null-DDC, the broader platform fact), AP83 (the other
Executive-mode-execution limitation).

## AP83: JIT / Perf Trampoline Needs the Executive Permission, Unavailable to Userspace mmap on Morello-Linux

**Signal:** CHERIPERM (0xd) — code entered from an mmap'd trampoline runs in Restricted
mode with `csp` = null RCSP and faults.

A JIT entry stub or a perf stack trampoline that `mmap`s an executable region and jumps
into it needs the capability **Executive** permission to run that code with a usable
`csp`. On Morello-Linux, **userspace `mmap` cannot grant Executive** — mmap'd `PROT_EXEC`
memory runs in **Restricted** mode (`csp` = Restricted CSP = null, `RCSP=0`), so the
trampoline faults CHERIPERM on first use. There is no `mmap` flag/prot that grants
Executive from userspace; this is a platform limitation, not an application bug.

**Detect:** a feature that `mmap`s `PROT_EXEC` memory and transfers control into it (perf
profiler trampolines, JIT entry stubs). It faults CHERIPERM at the first call into the
mmap'd code, `csp` null/RCSP.

**Fix:** disable the feature through the platform's **own** capability/feature gate so the
test **skips honestly**, rather than leaving a faulting path or hacking the test. CPython:
leave `PY_HAVE_PERF_TRAMPOLINE` **undefined** in the purecap `pyconfig.h` (via `build.sh`)
— `sys.activate_stack_trampoline` cleanly raises, `-Xperf` is a no-op, `test_perf_profiler`
SKIPS (0 faults), and `perf_jit_trampoline.c` is restored to upstream (net-zero patch).
Same unsupportable class as the libffi closures (AP82), which also need Executive-mode
execution. **Guard:** `__CHERI_PURE_CAPABILITY__`.

## AP84: musl/Morello Offsets a 16-Byte-Aligned `__thread` Aggregate's Runtime TLS Image by +16 (TCB-Gap ABI Defect)

**Signal:** CHERITAG (0xa) / `SEGV_CPERR` on the first dereference of a
capability read out of a `__thread` / `_Thread_local` **struct** — the
loaded value is a neighbouring field's bytes, not the stored capability, so
its tag is clear and the address is garbage.
**Detect:** grep `__thread` / `_Thread_local` aggregates that contain a
16-byte-aligned (capability-bearing) member. The tell is a runtime read of
the wrong field at a *correct* compile-time offset. Confirm with a
standalone ~20-line reproducer (no allocator needed): a `__thread` struct
with a capability member at offset N and scalars after it — at runtime the
member at N reads the initializer bytes of the field at N+16.

**Root cause — a musl libc defect, not an application bug** (same family as
AP79 / AP80). On Morello-Linux musl purecap, the runtime TLS *image* of a
thread-local aggregate whose alignment is a full capability width (16) is
shifted by one capability width (**+16**) relative to where the linker's
`&tlsvar` and the compile-time `.tdata`/`.tbss` layout place it — a
disagreement over the TCB gap between the linker's TLS-variable addressing
and musl's TLS setup. The compile-time section is correct; only the runtime
image is displaced. It reproduces identically under `-static`, dynamic
linking, and `-ftls-model=initial-exec`, so it is not a TLSDESC bug.

**Anti-pattern (jemalloc `tsd_t`):**
```c
/* tsd_t is a 16-byte-aligned __thread aggregate; .arena is a void* (a
 * capability) at offset 224, .arena_decay_ticker (two int32s) at 240. */
static __thread tsd_t tsd;
/* First malloc derefs tsd.arena — but the +16-shifted image makes offset
 * 224 read the ticker initializer {1000,1000} → address 0x3e8000003e8,
 * tag clear → CHERITAG on the first arena access, before main()'s work. */
```

**Fix:** do not place a capability-bearing aggregate in `__thread` storage
under purecap. Route thread-local state through the `pthread_getspecific`
backend instead. jemalloc has a first-class config for exactly this (its
TLS-less-platform mode), so the fix is a configure change, not a source
edit:
```
# configure.ac, under purecap (ac_cv_sizeof_void_p == 16):
force_tls=0           # selects tsd_generic.h (pthread_getspecific); #undef JEMALLOC_TLS
```
A plain `__thread` *pointer* (16 bytes, fits the initial-exec model) to a
heap-allocated block is unaffected — only the in-TLS aggregate is displaced.
So the AP45-style "TLS pointer + heap block" rewrite is also a valid
source-level fix where no configure switch exists.

**Distinct from AP54** (TLSDESC symbol resolution for `__thread` vars in a
*shared library* returns an untagged pointer) and **AP45** (a large TLS
object exceeds musl's TLS *capability bounds*). AP84 is a *layout* defect:
the variable is small, statically linked, and the bounds are fine — the
image is simply shifted, so a capability field reads its neighbour. Report
the reproducer upstream.

**Guard:** `__CHERI_PURE_CAPABILITY__`. Found in: jemalloc 5.4.0 — first
`malloc()` CHERITAG-faulted on `tsd->arena`; root-caused with a standalone
`__thread`-struct reproducer and fixed with `force_tls=0` (pthread-based
generic TSD backend).

**Second confirmation (libxml2 2.15.3 full/shared port).** libxml2's
`static _Thread_local xmlGlobalState globalState` (globals.c, selected by
`USE_TLS`) is a textbook AP84+AP54 aggregate: a 16-byte-aligned
`__thread` struct full of capability members (the `malloc`/`free`/
`genericError`/`structuredError` function pointers, an `xmlError lastError`
carrying pointers, a context `void*`, `const char *treeIndentString`). Built
into `libxml2.so` with `LIBXML2_WITH_TLS=ON`, the very first access faults
**`SIGSEGV si_code=SEGV_CPERR si_addr=NULL`, exit 139, before any output** —
the loaded capability is a neighbour field's bytes, tag clear, address null.
The fix is the pthread-key branch libxml2 already ships: gate `USE_TLS` off
under purecap so `globalState` comes from `pthread_getspecific` instead —
```c
/* globals.c — the USE_TLS #if, +!defined(__CHERI_PURE_CAPABILITY__) */
#if defined(HAVE_POSIX_THREADS) && defined(XML_THREAD_LOCAL) \
    && !defined(__CHERI_PURE_CAPABILITY__)
#define USE_TLS       /* now OFF under purecap → pthread_key_t backend */
#endif
```
a +17/-1 one-file change that cleared the fault; full suite 7632/7632, 0
faults. Same remedy family as jemalloc `force_tls=0` and wolfSSL
`--disable-threadlocal` (AP54): route a cap-bearing thread-local aggregate
through the `pthread_key_t` backend, never `__thread`.

## AP85: Faithful Bounds-Narrowing Malloc Conflicts with an In-Place-GROW API That Returns Only a Size (CHERI Monotonicity)

**Signal:** CHERIBNDERR (0xc) when a caller, after an in-place *grow*
request on an allocation, accesses the grown tail **through its original
pointer**. Only the grow path faults; shrink, same-size, and move-realloc
are fine.
**Detect:** an allocator that returns *tightly bounded* capabilities
(narrowed to the usable size — the faithful-purecap design) AND also offers
an **in-place resize** API that returns a `size_t`, not a pointer:
jemalloc's `xallocx()`, a `malloc_good_size()`+in-place-grow idiom, or any
"grow this block without moving it" entry point. Grep for resize APIs whose
return type is a size.

**Root cause — inherent to CHERI, not fixable within the API contract.**
CHERI capabilities are **monotonic**: a narrowed capability can never be
widened. A faithful allocator narrows every returned pointer to its usable
size for spatial safety. An in-place-grow API returns only the new *size*;
the caller keeps using the **same capability it already holds**, which is
bounded to the *old* usable size. After a successful in-place grow the
region is larger, but the caller's cap cannot cover it — so the first
access past the old usable size traps CHERIBNDERR. Tight returned bounds and
in-place growth are mutually exclusive under CHERI. (CheriBSD's allocator
hits the same wall.)

**Fix — make in-place GROWTH decline under purecap**, forcing callers onto
the move path, which mints a fresh, correctly-re-narrowed capability:
```c
/* jemalloc ixalloc (jemalloc_internal_inlines_c.h), purecap only */
#ifdef __CHERI_PURE_CAPABILITY__
    if (size > oldsize) {
        /* decline in-place growth: caller falls back to rallocx → new cap */
        *newsize = oldsize;
        return true;                 /* "could not grow in place" */
    }
    if (extra > oldsize - size) {
        extra = oldsize - size;      /* clamp: never promise a wider cap */
    }
#endif
    /* shrink / same-size continue normally — monotone narrowing is allowed */
```
Shrink and same-size requests still succeed (narrowing is monotone).
Well-written callers already tolerate "could not grow in place" by falling
back to the move-realloc (`rallocx`/`realloc`), which allocates a fresh
block and returns a new, re-narrowed capability — so **no test assertion
needs weakening**: jemalloc's own `test/integration/xallocx` detects the
no-grow result and rallocx-moves, and uses `expect_zu_le` for grow sizes, so
it passes unchanged with narrowing active.

**Narrowing policy that keeps this AP56-safe:** narrow returned pointers to
the **usable size-class size** (not the requested size) so
`malloc_usable_size` writes stay in-bounds, and apply narrowing only at the
public mint points (`!is_internal`) — free and realloc resolve the
allocation by **address** through the radix tree, which narrowing leaves
untouched, so a narrowed pointer frees fine without carrying the super-cap.
Large allocations may carry a few-hundred-byte outward representability
slack (Morello compressed bounds; smallest imprecise bound ≈ 16 KiB), still
within the mapped extent.

**Distinct from AP56** (which is about `malloc_usable_size` reading
allocator metadata outside the bounds — here the *narrowing itself* is what
exposes the conflict) and **AP62** (reservation immutability). AP85 is the
design-level consequence of minting tight bounds in an allocator that also
exposes in-place growth. Document it as a known limitation and
deselection-prove the grow-then-access-through-the-same-pointer case.

**Guard:** `__CHERI_PURE_CAPABILITY__`. Found in: jemalloc 5.4.0 — faithful
`__builtin_cheri_bounds_set` narrowing at the four public mint points, with
`xallocx` made to decline in-place growth; full suite 146/146, 0 CHERI
faults with narrowing active, zero test weakening.

## AP86: Reading a libc Const Global Aggregate Faults — Its Static Capability Image Is Untagged under NULL-DDC (Morello-Linux/musl)

**Signal:** CHERITAG (0xa) — strace renders it `si_code=SEGV_CPERR`.
**Applies to:** any port on Morello-Linux/musl that reads (or struct-copies) a
**const global aggregate exported by libc** — e.g. `in6addr_any`, `in6addr_loopback`.

**The platform fact (shares AP81's root cause from the other direction).** On
Morello-Linux/musl the DDC is NULL (tag=0), and the capability image materialised
for a *libc* const global data object can come out **untagged**. Forming a capability
to that global — which the compiler does for even a plain read or a 16-byte
struct-copy — therefore yields `tag=0`, and the load faults CHERITAG. gdb at the
fault shows the global's capability as `(invalid)`:

```
$c1 = <in6addr_any> (invalid)      # tag = 0
```

This is *not* AP81's integer round-trip (there is no integer anywhere) and *not*
AP16's misaligned byte-copy. The value read is a fully-initialised constant; the
**reference to it** is what is untagged. It is the same NULL-DDC platform fact as
AP81, surfacing on the *read-a-libc-global* side rather than the
*rebuild-from-an-integer* side.

**Detect:** grep for assignments / struct-copies whose right-hand side is a libc
const global aggregate — `= in6addr_any`, `= in6addr_loopback`, `memcpy(&x, &in6addr_any, …)`.
The compile is **clean** (`-Wcheri-capability-misuse` does not fire — there is no
cast). It surfaces only at runtime as a `SEGV_CPERR` inside a `memcpy`/load at the
libc-global's address; a whole-suite `strace -f` is what exposes it (a fail-stop
harness undercounts the repeated server crashes as one "core dumped").

**Fix — do not read the libc global; construct the value in-place.** `in6addr_any`
is all-zero, so under `__CHERI_PURE_CAPABILITY__` replace the struct-copy with an
explicit zero of the destination field (which the preceding `memset(&sa6,0,…)` has
usually already done):

```c
#ifdef __CHERI_PURE_CAPABILITY__
    memset(&addr.sin6_addr, 0, sizeof addr.sin6_addr);   /* == in6addr_any, no libc-global read */
#else
    addr.sin6_addr = in6addr_any;
#endif
```

For a non-zero global (`in6addr_loopback`) set the bytes explicitly instead. Native
builds keep the idiomatic assignment; the guard confines the workaround to purecap.

**Relationship:** AP81 (the same NULL-DDC platform fact, integer-reconstruction
side), AP15 (DDC is not a laundering authority here), AP16 (the other struct-copy
CHERITAG, but that one is an alignment/byte-copy bug, not an untagged source).
**Guard:** `__CHERI_PURE_CAPABILITY__`. Found in: curl 8.20.0 — the purecap IPv6
test servers (`tests/server/{util,sws,rtspd,dnsd,tftpd}.c`) all did
`X.sa6.sin6_addr = in6addr_any;` at startup and tag-faulted; the whole-suite strace
fault surface went 8 → 0 once each was converted to a guarded field `memset`. curl
proper (`lib/`, `src/`) does not use `in6addr_any`.

## AP87: Zeroing (`calloc`-Backed) `operator new` Dropped by a Link Change → Uninitialised Pointer Members Hold Untagged Garbage

**Signal:** CHERITAG (0xa) / `SEGV_CPERR` — a destructor or allocator path
dereferences or `free()`s a pointer member that was never set by the constructor,
and on CHERI that member now holds a non-NULL *untagged* capability. Classic
**moving-target**: each "just initialise this one member" fix merely shifts the
fault to the next class whose constructor also relied on zeroed memory
(ArduPilot's reopen walked `ekf_imu_buffer::buffer` → `Device::_checked.regs`
(`delete[]`) → `GCS_MAVLINK*` in `MissionItemProtocol::update` → `send_text` on a
garbage `this`).

**Detect:**
1. Confirm the project actually depends on a zeroing `operator new`. Many C/C++
   codebases (ArduPilot `AP_Common/c++.cpp`, embedded/RTOS trees) deliberately
   define `operator new`/`new[]` to `calloc` so that pointer members a constructor
   leaves unset read back as NULL. On a conventional target an untagged garbage
   pointer that happens to be non-NULL is usually still a readable address, so the
   latent bug is invisible; under CHERI the garbage lacks a tag and faults.
2. Verify that TU *actually links*. Disassemble the final binary and check that the
   global `operator new` symbol (`_Znwm` / `_ZnwmRKSt9nothrow_t` / `_Znam`) resolves
   to the project's **calloc-backed** definition — `_Znwm` should tail-call
   `calloc`, not `malloc`. If it tail-calls `malloc` you are getting libc++abi's
   **weak, non-zeroing** `operator new` and the zero-init invariant is silently gone.
3. `grep` for classes with pointer members that are dereferenced or freed in a
   destructor but never assigned in every constructor path.

**Root cause (ArduPilot reopen).** A build/link change dropped
`-Wl,--wrap,malloc`, which left the override TU (`AP_Common/c++.o`) with an
unresolved `__real_malloc` reference. The linker therefore **excluded the whole
object**, and `operator new` resolved to libc++abi's weak `malloc`-backed (NON-zeroing)
definition. Every class relying on calloc-zeroed storage then had untagged garbage in
its unset pointer members. The provider TU was present in the build but **not in the
link** — a weak-symbol precedence problem, not a missing source file.

**Fix — restore the zeroing `operator new`, as a WHOLE-CLASS fix, not per-site:**
1. Remove whatever excluded the override TU. Here: `#ifdef` out the now-dead
   `__wrap_malloc` under `__CHERI_PURE_CAPABILITY__` so the dangling `__real_malloc`
   reference disappears and the object links cleanly.
2. Make the project's **strong** calloc-backed definition win over libc++abi's weak
   one. Link the C++ runtime at the **END** of the link line (via the build system's
   final-slot mechanism — waf `env.LIB`, not early `LINKFLAGS`), and force-reference
   the symbol so the strong definition is pulled in and kept:
   ```
   -Wl,-u,_ZnwmRKSt9nothrow_t      # force-undefine the operator-new symbol
   # link order: … <project archives> … -lc++ … (C++ runtime LAST)
   ```
   Then re-verify step 2 of Detect: `_Znwm` must tail-call `calloc`.
3. **Value-initialise the offending pointer members** (`T *p{};` / `_checked{}`) as
   defence-in-depth — but note this alone is a per-site patch against a systemic
   problem; it is a backstop, not the fix.

**Only a deep runtime driver reproduces it.** This fault needs real objects to be
constructed, used, and *destroyed* on a dirty heap — a shallow init smoke
("binary starts, `--help` works") never reaches the destructor/allocator paths that
touch the uninitialised members. ArduPilot's fault surfaced **only** under the
pymavlink-poked SITL autotest (which drives `AP_Notify`/MAVLink object lifecycles);
25× standalone 30 s runs and 6×200 s degraded (no-poke) runs never hit it, and it was
intermittent (~1/50) because it depends on what garbage the heap happened to hold.
Gate a project like this with a runtime driver that exercises object teardown, not an
init smoke.

**Relationship:** AP43 (the narrow "one uninitialised variable" instance — a single
`buffer`/flag member left unset; AP87 is the *systemic* form where the whole-program
zero-init invariant is silently removed by a link change, so init-one-member fixes
chase a moving target). Distinct from AP12/AP16 (those are tag loss from
*misalignment/byte-copy* of a valid capability; here the capability was never
constructed — the member holds non-pointer garbage). Note ArduPilot's earlier
"completed" port recorded `-Wl,--wrap,malloc` *removal* as the fix for a related
operator-new bug — this reopen shows that removal is exactly what later dropped the
override TU, so the correct fix is to make the override link, not to delete the wrap
blindly. **Guard:** `__CHERI_PURE_CAPABILITY__`. Found in: ArduPilot Copter-4.6.3
reopen (`libraries/AP_Common/c++.cpp`, `Tools/ardupilotwaf/boards.py`,
`libraries/AP_HAL/Device.h`, `libraries/AP_NavEKF/EKF_Buffer.cpp`).
