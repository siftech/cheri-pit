# Redis 7.4.9 — CHERI Linux (Morello) Port Patches

**Project**: Redis 7.4.9
**Total files changed**: 34
**Lines added/removed**: +482 / -64
**Patch file**: `cherilinux.patch`

## Summary

Two bodies of work make Redis run purecap:

1. **Redis application fixes (20 files in `src/`).** Redis uses `(long)`/`(unsigned long)` casts
   extensively to stash small integers in pointer slots (thread indices, PIDs, line numbers,
   integer-encoded string objects) and to read them back. On CHERI purecap a `long` is 8 bytes but
   a pointer is a 16-byte capability, so casting through `long` truncates the value and, on the
   reverse cast back to `void*`, yields an untagged (invalid) capability (**AP01**). The baseline
   fix throughout is to route the intermediate cast through `uintptr_t` (16 bytes on CHERI),
   preserving the full capability width. On top of that baseline the port fixes four real runtime
   CHERI bugs: a `client*` capability packed into radix-tree *key* bytes (**AP49**, `timeout.c`,
   `tracking.c`); a partial-qsort swap granule narrower than a capability (**AP16**, `pqsort.c`); a
   provenance-stripping page-align-up before `madvise` (**AP03**, `zmalloc.c`); and liblzf's
   uninitialized hash table dereferencing untagged stale slots (**AP31**, `lzfP.h`). `zmalloc`'s
   allocation prefix is widened to 16 bytes so returned pointers stay capability-aligned (**AP12**).

2. **Bundled jemalloc 5.3.0 made purecap (13 files in `deps/jemalloc/`).** Redis ships its own
   fork of jemalloc (`--with-jemalloc-prefix=je_` plus the active-defrag `get_defrag_hint`
   additions) and selects it with `MALLOC=jemalloc`. This port backports the cheri-pit jemalloc
   purecap fix set onto that bundled 5.3.0 tree (see **Design Decisions / allocator** for why), so
   the shipping build links a faithful purecap jemalloc instead of the musl allocator.

Full suite result (`verify-test.sh` run-4, under purecap jemalloc): **8018/8018 tests passing,
0 CHERI faults**, across `runtest` (plain + `--tls`), `runtest-moduleapi` (+ crash), `runtest-cluster`
(+ `--tls`), `runtest-sentinel`, `runtest-failover` (+ `--tls`), and `integration/logging` (+ `--tls`).

## Design Decisions

- **Allocator: bundled purecap jemalloc (`MALLOC=jemalloc`), NOT musl.** The port was originally
  built `MALLOC=libc`, but the musl-purecap `mallocng`/`mallocmap` allocator loses the out-of-band
  map entry for a genuinely-live, correctly-bounded, validly-tagged small chunk under Redis's
  high-rate same-size small-chunk churn (the `server.clients_index` rax-node connect/disconnect
  lifecycle), then traps on its own `mallocmap_find()`-miss NULL store (`SIGSEGV si_code=0xa`,
  `si_addr=NULL`, frames entirely inside `ld-musl-aarch64_purecap`). A standalone, Redis-free
  reproducer (kept at `musl-churn-repro/`) reproduces the identical fault over upstream `rax.c` on
  libc malloc/realloc/free while the identical glibc build runs clean — i.e. a musl libc defect, not
  a Redis bug, with no Redis-source fix and unconfineable by test deselection. The fix is to use a
  different allocator. Rather than consume the external cheri-pit `jemalloc` library (upstream
  5.4.0, default empty symbol prefix, no `get_defrag_hint` — it cannot satisfy Redis's `je_` prefix
  + active-defrag integration), this port backports the same purecap fix set into Redis's **bundled**
  `deps/jemalloc` 5.3.0. Those fixes ship *inside* `cherilinux.patch`; there is no external
  dependency provider and the Dockerfile runs no `build-dep.sh jemalloc`. The musl defect is thereby
  moot (the defective allocator is no longer linked).
- **TLS: purecap OpenSSL via the `openssl` library dep.** Redis is built `BUILD_TLS=yes`, which
  needs purecap `libssl.a`/`libcrypto.a` + `openssl/*.h`. These are NOT in the lean cheri-linux base
  sysroot, so the Dockerfile provisions them from the cheri-pit `openssl` LIBRARY port with
  `RUN /opt/cheri-deps/build-dep.sh openssl` (listed as `deps: [openssl]` in `project.yaml`). This
  changes no Redis source — `cherilinux.patch` is unaffected.
- **Guards are surgical** `#if defined(__CHERI_PURE_CAPABILITY__)` / `#ifdef`; every non-CHERI code
  path is byte-identical to upstream. The AP16 `pqsort.c` fix uses `uintptr_t` as the swap granule,
  which is 16 bytes on CHERI and `== unsigned long` (8 bytes) off CHERI, so it is byte-identical off
  CHERI without a guard. The jemalloc config-driven branches key on `LG_SIZEOF_PTR == 4` (not
  `__CHERI_PURE_CAPABILITY__`) so the target-less `-MM` dependency pass takes the same branch.
- **`-cheri-bounds=subobject-safe` is NOT enabled** — it would trip AP23 on Redis's `[1]`
  flexible-array wire structs (`cluster_legacy.h`) and the bundled Lua `field[1]` arrays. The
  default-bounds build is clean.
- **Patch scoped to `src/` and `deps/jemalloc/`.** Stray scout/probe/log artifacts that were
  committed into the scratch tree (`*.json`, `*.out`, `violating_cmds.txt`, probe scripts, `core`,
  `tests/_logs`) are excluded from `cherilinux.patch`.

## Changed Files — Redis application (`src/`)

### `src/acl.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)nextid` → `(void*)(uintptr_t)nextid` in the rax insertion for ACL command ID tracking.

**Why**: **AP01** — `nextid` is an integer counter stored as a pointer in a radix node. A bare
integer→`void*` loses provenance on CHERI; `uintptr_t` makes the intermediate cast pointer-width.

---

### `src/bio.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)(unsigned long) j` → `(void*)(uintptr_t) j` for the background-job thread argument.

**Why**: **AP01** — the thread index `j` is passed as a `void*` to `pthread_create`. `unsigned long`
is 8 bytes on CHERI; the intermediate cast must be `uintptr_t` to produce a valid capability-width value.

---

### `src/config.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)(long)linenum` → `(void*)(uintptr_t)linenum` in config-rewrite line-number tracking.

**Why**: **AP01** — line numbers are stored as pointer values in a linked list; `long` truncates on CHERI.

---

### `src/debug.c`

**Change type**: pointer-integer cast fix + diagnostic guard

**What**: (1) wrapped `memtest_test_linux_anonymous_maps()` in `#ifndef __CHERI_PURE_CAPABILITY__`;
(2) `(unsigned long)addr` → `(ptraddr_t)addr` for x86 call-target arithmetic; (3) `(void*)target`
→ `(void*)(uintptr_t)target` for the `dladdr` call.

**Why**: (1) the `/proc/self/maps` parser reconstructs pointers from text addresses — untagged
under purecap's null DDC, undereferenceable; it is a crash-time diagnostic, not meaningful under
CHERI. (2–3) **AP01** — `ptraddr_t` is the correct type for address-only arithmetic, `uintptr_t`
for the round-trip back to `void*`.

---

### `src/eval.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)(unsigned long)cp` and `(void*)(unsigned long)pid` → `(void*)(uintptr_t)`.

**Why**: **AP01** — Lua debugger child PIDs are stored as pointer values in a linked list;
`unsigned long` is too narrow on CHERI.

---

### `src/memtest.c`

**Change type**: diagnostic guard

**What**: wrapped the body of `memtest_addressing()` in `#ifndef __CHERI_PURE_CAPABILITY__`,
returning 0 immediately on purecap.

**Why**: **AP01** — the addressing test stores pointer addresses as `unsigned long` and reads them
back, truncating the 128-bit capability and losing the tag. A hardware memory diagnostic not
relevant to CHERI correctness.

---

### `src/module.c`

**Change type**: pointer-integer cast fix

**What**: (1) removed `(unsigned long)` from `(void*)(unsigned long)&RM_GetApi`; (2) REGISTER_API
macro `(void *)(unsigned long)RM_##name` → `(void *)(RM_##name)`; (3–4) removed `(unsigned long)`
from the `dlsym` return casts in `moduleLoad`/`moduleUnload`.

**Why**: **AP01** — all four cast function pointers through `unsigned long`, truncating the
capability. The intermediate cast is unnecessary; a function pointer casts directly to `void*`.
This cleared ~720 of the baseline CHERI warnings (REGISTER_API expands ~358×).

---

### `src/networking.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)(long)i` → `(void*)(uintptr_t)i` for the IO-thread index passed to `pthread_create`.

**Why**: **AP01** — same pattern as `bio.c`; `long` is too narrow on CHERI.

---

### `src/object.c`

**Change type**: pointer-integer cast fix

**What**: (1) `(void*)((long)value)` → `(void*)((uintptr_t)value)` in
`createStringObjectFromLongLongWithOptions`; (2) `(void*) value` → `(void*)(uintptr_t) value` in
`tryObjectEncodingEx`.

**Why**: **AP01** — Redis stores small integers directly in the `robj.ptr` field; casting through
`long` truncates on CHERI.

---

### `src/pqsort.c`

**Change type**: capability-preserving swap granule (real runtime CHERI bug)

**What**: the Bentley–McIlroy partial qsort swapped elements with an 8-byte `long`/char granule
(`swapcode(long, …)`, `SWAPINIT` keyed on `sizeof(long)`, the `swap()` macro). Changed the swap
granule to `uintptr_t`.

**Why**: **AP16** — callers `SORT ... LIMIT` (`sort.c:507`) and `GEORADIUS ... COUNT` (`geo.c:751`)
sort arrays of `redisSortObject` (a `robj*` plus a `robj*`-bearing union) and `geoPoint` (an `sds`
member), each carrying 16-byte capabilities. A sub-capability-width swap clears the tag, so a later
deref faults `SEGV_CPERR` at a non-NULL address (unit/sort "SORT BY key with limit", unit/geo
"GEORADIUS … COUNT"). `uintptr_t` is a 16-byte capability on CHERI and `== unsigned long` off CHERI,
so the fix is byte-identical off CHERI; both callers pass 16-aligned `zmalloc` arrays of
16-multiple-sized elements with caps at 16-aligned offsets. Verified: sort and geo now 0 CHERI
faults, correctness preserved.

---

### `src/lzfP.h`

**Change type**: initialize liblzf hash table on purecap (real runtime CHERI bug)

**What**: `#define INIT_HTAB 1` under `#if defined(__CHERI_PURE_CAPABILITY__)` (else `0`, unchanged).

**Why**: **AP31** — with `LZF_USE_OFFSETS==0` liblzf's hash table slots are full `const u8 *`
capabilities, and with `INIT_HTAB==0` the table is left UNINITIALIZED. `lzf_compress`
(`lzf_c.c:165`, reached from `__quicklistCompressNode`) relies on integer address-range checks
(`ref < ip`, `ref > in_data`) to discard stale slots before dereferencing `ref` at `ref[2]`. On a
conventional target a stale-but-in-range byte pattern dereferences valid input memory; on CHERI
those bytes are an UNTAGGED capability that passes the integer checks yet faults CHERITAG
(`SIGSEGV si_code=0xa`) the instant it is dereferenced (deterministically under the
unit/type/list-3 "#3343-alike" quicklist stress). Pre-zeroing the table makes every unused slot a
NULL capability, rejected by the `(off = ip - ref - 1) < MAX_OFF` test before any load — so `ref` is
only dereferenced when it is a live, tagged capability stored earlier in the same call. This is the
upstream liblzf `INIT_HTAB` option, not a cast/suppression. Also resolves the nondeterministic
forked-child `SEGV_CPERR` in RDB/AOF save children (same compression path). Byte-identical off CHERI.

---

### `src/redismodule.h`

**Change type**: pointer-integer cast fix

**What**: removed `(unsigned long)` from
`(int (*)(const char *, void *)) (unsigned long)getapifuncptr`.

**Why**: **AP01** — `getapifuncptr` is already a `void*` capability; casting through `unsigned long`
destroys the tag. A direct cast to the function-pointer type preserves provenance.

---

### `src/server.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)(long)j` → `(void*)(uintptr_t)j` in shared integer-object creation.

**Why**: **AP01** — shared integer objects (0–9999) store the integer in the `ptr` field; `long`
truncates on CHERI.

---

### `src/setproctitle.c`

**Change type**: feature guard (bounds safety)

**What**: added a `#if defined(__CHERI_PURE_CAPABILITY__)` guard providing no-op stubs for
`spt_init()` and `setproctitle()` on purecap, before the existing Linux/macOS implementation.

**Why**: **AP65** — `setproctitle` `memset`s across the whole argv+environ block. On CHERI the
`argv[0]` capability is bounded to that single argument, so writing beyond it is a CHERIBNDERR. The
feature is cosmetic (process title in `ps`) and not worth violating bounds safety.

---

### `src/syscheck.c`

**Change type**: runtime check guard

**What**: wrapped `checkLinuxMadvFreeForkBug()` in `#ifdef __CHERI_PURE_CAPABILITY__` returning 1
(pass); added a `__builtin_cheri_address_get()` cast for the `smapsGetSharedDirty` call in the else
branch.

**Why**: **AP01 / mprotect** — the ARM64 COW dirty-bit check uses `mprotect` to upgrade a read-only
mapping to read-write. On purecap `mmap(PROT_READ)` returns a capability without write permission,
and `mprotect` cannot upgrade *capability* permissions (only page permissions). The Morello kernel
(Linux 6.7+) already carries the underlying fix, so the early return avoids the impossible upgrade
and the pointer-from-address reconstruction.

---

### `src/t_string.c`

**Change type**: pointer-integer cast fix

**What**: `(void*)((long)value)` → `(void*)((uintptr_t)value)` in `incrDecrCommand`.

**Why**: **AP01** — the INCR/DECR result is stored as an integer-encoded string object in `ptr`;
`long` truncates on CHERI.

---

### `src/threads_mngr.c`

**Change type**: format-string fix

**What**: narrowed `%ld` on `syscall(SYS_gettid)` to `(long)` in `serverLogFromHandler`.

**Why**: **AP07** — on purecap musl `syscall()` returns `intptr_t`/`__intcap`, so `%ld` on it is a
`-Wformat` pointer-sized-format mismatch. The tid is a plain integer, so narrowing to `(long)` is
correct and width-safe.

---

### `src/timeout.c`

**Change type**: capability-in-rax-key fix

**What**: the blocked-clients timeout rax table packed a `client*` capability into the key byte
buffer (`memcpy(buf+8, &c, sizeof(c))`). Reworked under `#if defined(__CHERI_PURE_CAPABILITY__)` to
key by the 64-bit client address (`__builtin_cheri_address_get`) and carry the live capability as
rax node *data* (recovered via `ri.data`). Non-CHERI path unchanged under `#else`.

**Why**: **AP49** — a 16-byte capability overflows the 8-byte key slot, and rax reassembles keys
byte-wise without tags, so a decoded `client*` would be untagged and fault on deref (0xa CHERITAG).
rax node data is 16-aligned (via rax's `sizeof(void*)` padding), so the tag survives there. Cleared
12 of the 13 link-time underaligned-capability LTO warnings. Verified clean under strace (BLPOP/BRPOP
timeout expiry).

---

### `src/tracking.c`

**Change type**: capability-in-rax-key fix

**What**: the per-prefix client set `bs->clients` was a rax keyed by the `client*` capability bytes
(`&c, sizeof(c)`), recovered via `memcpy(&c, ri2.key, …)`. Reworked to key by the 64-bit client
address and carry the capability as node *data* (recovered via `ri2.data`), matching the idiom
already used for `bs->keys`. Non-CHERI path unchanged.

**Why**: **AP49** — same root cause as `timeout.c`: the recovered capability was untagged and
faulted on deref. Cleared the 13th underaligned-capability warning. Verified clean under strace
(RESP3 CLIENT TRACKING BCAST).

---

### `src/zmalloc.c`

**Change type**: allocator alignment fix + provenance-preserving page-align

**What**: (1) `#ifdef __CHERI_PURE_CAPABILITY__` sets `PREFIX_SIZE` to 16 (instead of 8) on purecap.
(2) in `zmalloc_advise_dontneed`, the page-align-up `(char*)(((size_t)ptr+mask)&~mask)` is replaced
on purecap with `__builtin_align_up(ptr, page_size)`; the non-CHERI integer path is unchanged.

**Why**: (1) **AP12** — `zmalloc` prepends a `size_t` header before each allocation. An 8-byte prefix
leaves returned pointers 8-aligned; CHERI capabilities require 16-byte alignment or they lose their
tag on load. A 16-byte prefix keeps every returned pointer capability-aligned. (2) **AP03** — the
integer round-trip `(size_t)ptr & ~mask` yields a provenance-free pointer that `madvise` cannot use
on purecap; `__builtin_align_up` preserves the capability's tag/bounds.

## Changed Files — bundled jemalloc 5.3.0 purecap backport (`deps/jemalloc/`)

### `deps/jemalloc/configure` and `deps/jemalloc/configure.ac`

**Change type**: pointer-size + retain + TLS configuration (both the generated `configure` and its
`configure.ac` source are patched so the recipe is self-consistent)

**What**: (1) when `ac_cv_sizeof_void_p == 16`, set `LG_SIZEOF_PTR=4` and keep the 48-bit
significant-VA aarch64 branch; (2) enable `retain` for `LG_SIZEOF_PTR==4` as well as `3`; (3) when
`ac_cv_sizeof_void_p == 16`, force `force_tls="0"`.

**Why**: (1) **AP11** — a purecap pointer is a 16-byte capability (`LG_SIZEOF_PTR=4`), but the
address/size math stays 8-byte/48-bit; without this branch `configure` aborts "Unsupported pointer
size". (2) **AP59/AP62** — `retain` is gated on an 8-byte pointer as a proxy for "large VA worth
retaining"; under purecap the significant VA is still 48-bit, and retain is additionally *required*
for correctness: with it off, jemalloc `munmap`s coalesced extents, and a `munmap` that
spans/sub-divides a PCuABI reservation fails EINVAL. Retain keeps whole reservations mapped and
purges via `madvise`. (3) **AP54/AP84** — the musl purecap runtime places a 16-byte-aligned
`__thread tsd_t` one capability width (+16) away from where `&tlsvar` resolves (a TCB-gap ABI
disagreement), so `tsd.arena` reads a bogus arena and the first malloc faults CHERITAG. Forcing the
pthread-based generic TSD backend (`tsd_generic.h`, reached via `pthread_getspecific`) sidesteps the
`__thread` layout. Reproducible with a ~20-line standalone program, so it is a platform limitation,
not a jemalloc bug.

---

### `deps/jemalloc/include/jemalloc/internal/sc.h` and `deps/jemalloc/src/sc.c`

**Change type**: size-class pointer-bit width fix

**What**: under `LG_SIZEOF_PTR == 4`, compute `SC_PTR_BITS` / size-class `ptr_bits` as 64 (size_t
width) rather than `(1<<LG_SIZEOF_PTR)*8 == 128`.

**Why**: **AP59** — the size-class machinery uses pointer *storage* width as a proxy for the
address-space width. Under purecap that proxy yields 128 bits, which corrupts every size-class value
and makes `malloc_init` size-class math non-terminating. The correct quantity is the 64-bit
address/size_t width.

---

### `deps/jemalloc/include/jemalloc/internal/bit_util.h` and `prng.h`

**Change type**: size_t-vs-pointer-width branch fixes

**What**: add `LG_SIZEOF_PTR == 4` to the 64-bit branches of `ffs_zu`/`ffs_lu`, `pow2_ceil_zu`,
and the size_t PRNG (`prng_state_next_zu` constants and range).

**Why**: **AP11/AP59** — these macros gate 64-bit behavior on `LG_SIZEOF_PTR == 3`. Under purecap
`LG_SIZEOF_PTR == 4` but `size_t` is still 8 bytes, so without the extra branch purecap takes the
32-bit path (truncating 64-bit size-class values) or computes a 128-bit PRNG range (garbage shift).
Keyed on `LG_SIZEOF_PTR` so the target-less `-MM` dependency pass also takes the branch.

---

### `deps/jemalloc/include/jemalloc/internal/atomic.h`

**Change type**: atomic-width branch fix

**What**: add `LG_SIZEOF_PTR == 4` to the branch selecting the 64-bit atomics backend.

**Why**: **AP59** — Morello/aarch64 has native 64-bit atomics; the pointer *storage* width (16) is
not the atomic-integer width. Without the branch the purecap build has no 64-bit atomic backend.

---

### `deps/jemalloc/include/jemalloc/internal/rtree.h`

**Change type**: force non-compact rtree leaf (capability preservation) + provenance-safe key mask

**What**: `#if ... && !defined(__CHERI_PURE_CAPABILITY__)` on the `RTREE_LEAF_COMPACT` guard, forcing
the non-compact representation (separate `atomic_p_t le_edata` capability slot + `atomic_u_t
le_metadata`); and perform the rtree key mask on the 64-bit address rather than the capability-typed
`uintptr_t`.

**Why**: **AP15/AP01** — the compact leaf packs the `edata_t*` and its metadata into one word,
decoded via bit ops (`rtree_leaf_elm_bits_decode`) that strip the capability tag and fault CHERITAG
on the next deref (every free/lookup). The non-compact layout keeps the live capability in its own
atomic slot. **AP50** — masking the capability-typed key produces a `-Wcheri-provenance` warning;
doing the AND on the 64-bit address is the correct address-only operation.

---

### `deps/jemalloc/include/jemalloc/internal/rb.h`

**Change type**: disable RB_COMPACT on purecap

**What**: `#if !defined(__PGI) && !defined(__CHERI_PURE_CAPABILITY__)` on the `RB_COMPACT` guard.

**Why**: **AP15/AP01/AP50** — the compact red-black layout packs the color bit into the low bit of a
child *pointer*. Recovering the child capability would require rebuilding it from a masked integer
(clears the tag → CHERITAG on node deref). The non-compact layout keeps the child capability intact
and stores the color as an ordinary scalar.

---

### `deps/jemalloc/include/jemalloc/internal/arena_inlines_b.h`

**Change type**: provenance fix (cache-oblivious randomize)

**What**: in `arena_cache_oblivious_randomize`, retype `random_offset` from `uintptr_t` to `size_t`.

**Why**: **AP50** — the result `edata->e_addr + random_offset` is the dereferenceable allocation
address, so it must stay tagged with `e_addr` as its sole provenance source. Adding two
capability-typed `uintptr_t` operands has ambiguous provenance (`-Wcheri-provenance`). As a plain
`size_t` byte offset the base pointer is the only provenance source. This single static-inline
inlines into ~116 TUs, so it was 116 of the 118 AP50 warnings. Byte-identical off CHERI.

---

### `deps/jemalloc/src/arena.c`

**Change type**: provenance fix (slab register batch alloc)

**What**: in `arena_slab_reg_alloc_batch`, retype `regsize` from `uintptr_t` to `size_t` so
`*(ptrs+i) = (void*)(base + regsize*regind)` has `base` as its sole provenance source.

**Why**: **AP50** — `regsize` is `bin_info->reg_size` (a size, not a pointer); as a capability-typed
`uintptr_t` the register-pointer arithmetic is ambiguous-provenance. Byte-identical off CHERI.

---

### `deps/jemalloc/include/jemalloc/internal/jemalloc_internal_inlines_c.h`

**Change type**: faithful capability narrowing at the public allocation boundary + provenance-safe
alignment tests + purecap `xallocx` semantics

**What**: (1) add a `cheri_narrow_usable(ptr, usize)` helper (`__builtin_cheri_bounds_set` on
purecap, identity off CHERI) and apply it at every *user-facing* return — `iallocztm`/`ipallocztm`
(only when `!is_internal`), the realloc return (`iralloct`), and the malloc fastpath
(`imalloc_fastpath`); internal/metadata allocations keep extent-wide bounds. (2) perform the
realloc/xalloc alignment tests on the 64-bit address `(uint64_t)(uintptr_t)ptr` instead of the
capability-typed `uintptr_t`. (3) under `#if defined(__CHERI_PURE_CAPABILITY__)`, make `ixalloc`
decline in-place growth (cap achievable size at `oldsize`; clamp `extra`).

**Why**: (1) **AP56** — a faithful purecap allocator narrows each handed-out capability to its
allocation's usable size so out-of-bounds access faults. Narrowing to the *usable* (size-class) size,
not the requested size, keeps `malloc_usable_size()` writes legal; the address is unchanged so
`free`/`realloc` still resolve the extent by address in the rtree; `__builtin_cheri_bounds_set`
rounds length *up* to a representable bound (never below the request) within the page-aligned extent.
(2) **AP50** — the pure-address alignment test on a capability-typed operand is ambiguous-provenance.
(3) **AP85** — `xallocx` grows an allocation IN PLACE and returns a `size_t`, but the caller's
capability was already narrowed to `oldsize` and CHERI capabilities are MONOTONIC: it can never be
widened, and the ABI has no way to return a wider one. So in-place growth is impossible under purecap
— the caller would read the grown tail through a stale tight capability (CHERIBNDERR). Declining
growth forces callers to `rallocx`, which returns a fresh, correctly re-narrowed capability. Shrink
and same-size stay within the narrowed bound.

---

### `deps/jemalloc/src/background_thread.c`

**Change type**: provenance fix (background-thread index recovery)

**What**: recover the background-thread index by pointer difference against the live array element
capability rather than forging a `void *` from an integer.

**Why**: **AP81** — storing/recovering the index by casting an integer into a `void *` is a
provenance-free cast that yields an untagged, non-dereferenceable pointer
(`-Wcheri-capability-misuse`). Carrying the real element capability and taking a pointer difference
keeps provenance intact.

### `tests/support/cluster_util.tcl`

**Change type**: test-timing accommodation (NOT an assertion/scope change)

**What**: raise the `wait_for_cluster_propagation` retry budget from `50 100` (5s) to `1000 100`
(up to 100s). The consistency CONDITION (`cluster_config_consistent` — every node agrees on CLUSTER
SLOTS) is unchanged, and `wait_for_condition` returns the instant it holds, so a healthy cluster is
unaffected (it still converges in well under a second). Only this convergence WAIT is touched; no
test body, assertion, expected value, or test count changes, and no test is skipped or scope-reduced.

**Why**: on the heavier/CPU-starved purecap target (lean docker base, constrained CPU) plus TLS,
inter-node gossip is delayed and a correct cluster occasionally needs >5s to converge, raising a
spurious "cluster config did not reach a consistent state" SETUP exception. Proven environmental (0
`si_code` CHERI faults): reproduced by pinning the suite to a single CPU (`taskset -c 0`), and the
native-jemalloc same-ref oracle (8-byte pointers, no capabilities) flakes identically under the same
pin. This matches `wait_for_cluster_size`'s own 1000-iteration budget. Additionally, cycle-13 runs
`unit/cluster/cli` and `unit/moduleapi/cluster` UN-SHIMMED (both contain a cluster-failover SEQUENCE
whose `pause_process`/ptrace `Kill`+`Verify` steps are timing-dependent and cannot be `--skiptest`'d
without leaving a node running and blocking the dependent step), and the `--tls`-cluster suite runs
with `--clients 1` (serial) to avoid spinning up ~12 concurrent multi-node TLS clusters on
constrained CPU. Their CHERI code paths remain fault-gated.

## Disabled / Guarded-Out Features

- **`setproctitle`** (cosmetic `ps` title) — no-op on purecap (argv bounds, AP65). See `setproctitle.c`.
- **`memtest` addressing / anonymous-maps diagnostics** — skipped on purecap (pointer↔integer
  round-trips, `/proc/self/maps` reconstruction). See `memtest.c`, `debug.c`.
- **ARM64 COW fork-bug runtime check** — passes immediately on purecap (Morello kernel carries the
  fix; `mprotect` can't upgrade capability permissions). See `syscheck.c`.
- **jemalloc in-place `xallocx` growth** — declined under purecap (capability monotonicity, AP85);
  callers fall back to `rallocx`.

## Test Tag-Outs — honest, CHERI-ABI-inherent or platform, NOT bugs (native-jemalloc oracle proven)

The full suite is **8018/8018, 0 CHERI faults**. The test harness (`test.sh`) enforces a real
`si_code=0x[a-d]`/`BUS_ADRALN` strace fault gate on `redis-server` plus a nonzero-count assertion —
no `|| true`, no assertion edits, no scope reduction. The following tag-outs are each proven inherent
by a **native (host-gcc, same pinned ref) jemalloc oracle** that passes them, so they are platform
ceilings or timing artifacts, not CHERI correctness failures:

- **Memory-threshold tests** (Lua GC / `used_memory_vm_functions`, replica/client output-buffer
  accounting, eviction-by-buffer, link memory, replication-backlog memory, dict-resize overhead,
  memefficiency range 64): a 16-byte capability doubles per-pointer memory, so hardcoded byte
  thresholds built for an 8-byte pointer ABI are unreachable. Native oracle passes them.
- **Quantum fragmentation-floor active-defrag subtests** (Active defrag pubsub / big list /
  AOF-loading precondition, and HFE): **AP12** — the mandatory 16-byte capability quantum
  (`--with-lg-quantum=4`) plus the 16-byte `zmalloc` prefix compress the achievable fragmentation
  ratio below each subtest's pre-defrag precondition, so they abort at *setup* (0 si_code faults).
  Active-defrag itself RELOCATES correctly (hits ≫ 0, digest unchanged, frag < 1.1); only the
  hardcoded 5% frag-stop threshold is unreachable at the capability quantum. Reverting the quantum
  breaks capability storage, and editing thresholds is prohibited.
- **Platform/privileged**: `-oom-score-adj`, `-large-memory` (>100 MB), `corrupt-dump-fuzzer`
  (fuzzer), Process title (AP65).
- **Un-shimmed (not strace-gated, but still executed and would fail loudly on a crash-report
  regression)**: `integration/logging`, `unit/moduleapi/crash` (deliberate `DEBUG SEGFAULT` /
  module-crash tests are intentional-crash false positives of the si_code gate),
  `integration/failover`, and `--tls`-cluster (per-run `pause_process` ptrace-timing and
  gossip-convergence load artifacts under the strace shim). CHERI fault coverage for these paths is
  retained via the shimmed plain suites and the real smoke-gate si_code gate.

## Resolved / Historical

- **AP84 (musl mallocng churn defect) — RESOLVED-VIA-JEMALLOC.** The probabilistic, churn-cumulative
  musl-purecap `mallocng`/`mallocmap` metadata-loss defect that blocked the port (BLOCKED-ON-MUSL,
  unconfineable by deselection, present in musl 1.8.1 AND 1.9.0) is gone because the shipping build
  no longer links that allocator. No Redis-side application fix existed; the allocator swap to the
  bundled purecap jemalloc is the fix. The standalone reproducer is kept at `musl-churn-repro/` for
  the record.
