# Compile-Time Anti-Patterns

Patterns that primarily manifest as compiler warnings or link/configure errors.
For the compressed lookup table, see [ap-table.md](ap-table.md).
Query a single pattern's full prose with:
`kb-query.sh --pattern AP01`

---

## AP01: Pointer-to-Integer Cast and Back

**Detect:** `-Wcheri-capability-misuse`
**Fix:** Keep as pointer. `(char *)ptr + offset` preserves capability.
If must pass integer through `void *`: `(void *)(uintptr_t)value` (DDC-derived, for round-trip only).

> **On Morello-Linux/musl the DDC is NULL (tag=0), so the "DDC-derived round-trip"
> escape hatch above DOES NOT WORK** — a pointer rebuilt from a bare integer is
> untagged and faults CHERITAG on first use. See **AP81** for the platform fact and
> the correct fix (thread the live capability through a `PyCapsule` / companion map,
> never reconstruct from the integer). The language-level form of this round-trip
> (a pointer stashed as a Python `int` or a stored `uint64`) compiles clean with no
> warning — grep, do not rely on the compiler.

**Function pointer variant:** when converting a function pointer to
`void *` for opaque display/comparison (e.g., `lua_topointer`), cast
**directly** — `(const void *)func_ptr` — with no integer intermediate.
Widening through `uintptr_t` still triggers `-Wcheri-capability-misuse`
because the integer-to-pointer cast creates a provenance warning even
when the width is correct. The direct cast preserves the capability tag
and avoids the warning entirely:
```c
/* WRONG — triggers -Wcheri-capability-misuse */
return (const void *)(uintptr_t)fvalue(o);

/* CORRECT — direct cast, no integer intermediate */
return (const void *)fvalue(o);
```
Found in: Lua 5.4.7 `lapi.c:478` (`lua_topointer` for `LUA_VLCF`
light C functions). The initial fix widened `size_t` to `uintptr_t`
(fixing the truncation) but still produced the provenance warning;
the second iteration eliminated the integer intermediate entirely.

**Project-defined pointer-width typedef variant.** When a project
defines its own pointer-sized integer type via a `sizeof(void*)`
or `PTRSIZE` switch, the fallthrough case may select a type too
narrow for CHERI. SQLite's `uptr` typedef (in `sqliteInt.h`) has
branches for `HAVE_STDINT_H` (`uintptr_t`), `SQLITE_PTRSIZE==4`
(`u32`), and else (`u64`). On CHERI purecap, `SQLITE_PTRSIZE`
evaluates to 16 -- not 4, not 8 -- so `uptr` falls through to
`u64` (8 bytes), silently destroying capability tags wherever
`uptr` is used for pointer arithmetic. Fix: add an explicit
`#elif defined(__CHERI_PURE_CAPABILITY__)` branch selecting
`uintptr_t`. Same pattern in wolfSSL (`wc_ptr_t`), Apache APR
(`apr_uintptr_t`). **Grep for `SIZEOF_VOIDP`, `PTRSIZE`,
`sizeof(void*)` in typedef cascades and verify the 16-byte case
is handled.**

**Hash/order-key variant — truncating a capability to `(unsigned long)` for a lookup key.**
When a pointer identity is used only as a hash-table key or a sort-order key (never rebuilt
into a pointer), a `(unsigned long)(uintptr_t)ptr` cast silently truncates the 128-bit
capability to its low 64 bits. The key-generation side compiles clean (the value is never
dereferenced), but on CHERI the full cap and the truncated address diverge, so lookups and
ordering go wrong — a correctness bug, not a fault. Found in OpenSSL 3.6.2 QUIC CID maps:
`ssl/quic/quic_srtm.c` (the LHASH key **and** the `(uintptr_t)cur->opaque > opaque`
sorted-insert order comparison, ~lines 71/248/253) and `ssl/quic/quic_lcidm.c` (conn hash,
~line 103).
```c
/* WRONG — truncates the 128-bit capability to its low 64 bits for the key */
unsigned long h = (unsigned long)(uintptr_t)opaque;

/* CORRECT — key on the raw 64-bit address; no pointer is ever rebuilt */
ptraddr_t h = __builtin_cheri_address_get(opaque);
```
This is a **hash/order key only**: because nothing is reconstructed into a pointer there is
no NULL-DDC trap (contrast AP81), so `__builtin_cheri_address_get` is exactly the right tool
and the non-CHERI path stays unchanged under `__CHERI_PURE_CAPABILITY__`. If the full pointer
identity (not just the address) must disambiguate keys, key on `ptraddr_t` but keep a
companion map to the live capability per AP15.

## AP02: Union Type-Punning (Pointer/Integer)

**Detect:** `-Wcheri-capability-misuse`
**Fix:** Replace union with struct + explicit conversion helpers:
```c
typedef struct { void *opaque_arg; } Wrapper_t;
static inline Wrapper_t Wrapper_FromId(uint32_t id) {
    Wrapper_t w; w.opaque_arg = (void *)(uintptr_t)id; return w;
}
```

## AP03: Pointer Alignment via Integer Cast

**Detect:** `-Wcheri-provenance`
**Fix:** `__builtin_align_up(p, alignment)` / `__builtin_align_down(p, alignment)`

Affects: zstd `ZSTD_cwksp_reserve_object_aligned` (custom workspace
allocator -- `(size_t)start + surplus) & ~mask` alignment arithmetic;
single site, 24 TU-level warnings from header inclusion), lz4 `fdtdump.c`
/ `tests/tests.h` PALIGN macros, any custom allocator with manual pointer
alignment.

## AP04: Const-Stripping via Integer Roundtrip

**Detect:** `-Wcheri-provenance`
**Fix:** Derive mutable pointer from the original mutable source, not via `uintptr_t` roundtrip.

**Not the ioctl-argument case.** Earlier PX4 port notes labeled the
`ioctl(..., unsigned long arg)` → `uintptr_t` widening "AP04". That change
has nothing to do with const-stripping. It now has its own entry, **AP78**.

**Related width case — a pointer-sized *value* in a narrower slot.** When
a type is declared "pointer-sized" (`SIZEOF_POINTER`, `ALIGNOF_POINTER`)
its width becomes 16 on purecap, and every slot/alignment class that
enumerates 1/2/4/8 rejects it. Do **not** "fix" this by declaring a
narrower width than the value really occupies — that turns a loud error
into a silent capability-tag drop. See the `TYPALIGN_CAP` landmark under
AP39 (PostgreSQL `internal` / `pg_ddl_command`, REL_18_4).

## AP06: Sub-Object Bounds on Symbol Addresses

**Detect:** CHERIBNDERR at runtime
**Fix:** Avoid scanning memory regions through symbol-derived pointers. Use fallback values for diagnostics.

## AP07: Format Strings for Pointer Values

**Detect:** `-Wformat`
**Fix:** `%p` for pointers, `%tx` for ptrdiff_t, `%zx` for size_t. Never `%lx` with `(unsigned long)ptr`.

A *hand-rolled* `printf` that selects its `%p` `va_arg` width from a `sizeof(ptr)==N` ternary
is a related trap that `-Wformat` cannot see: on purecap the ternary mis-selects a too-narrow
type and desyncs the whole vararg cursor. See the SQLite `etPOINTER` manifestation under AP59.

## AP08: Dynamic Loading with Static Builds

**Detect:** Link error (missing `dlopen`/`dlsym`) in statically-linked builds
**Fix:** Use dynamic linking (preferred), or static linkage + compile-time symbol table:
```c
struct { const char *name; void (*func)(void); } symbols[] = {
    {"func_a", func_a}, {NULL, NULL}
};
```
Note: `dlopen()`/`dlsym()` work with dynamically-linked purecap binaries.

## AP09: Struct/Typedef Init via NULL Cast

**Detect:** `-Wcheri-capability-misuse`
**Fix:** `static pthread_t thr = { 0 };` instead of `(pthread_t) NULL`.

## AP10: x86 Inline Assembly on aarch64

**Detect:** Assembler error
**Fix:** `#if defined(__x86_64__)` / `#elif defined(__aarch64__)` guards. `NOP` → `nop`.

**Fiber/coroutine context-switch assembly (boost.context variant).**
Projects using boost.context arm64 assembly for fibers or coroutines
(`jump_arm64_aapcs_elf_gas.S`, `make_arm64_aapcs_elf_gas.S`) need a
full purecap port. The standard arm64 assembly saves/restores x19-x28,
x29 (FP), x30 (LR), sp, and d8-d15 (FPU) using 8-byte `stp/ldp`
instructions. Under Morello purecap, all general-purpose callee-saved
registers are capabilities (c19-c28, c29/cfp, c30/clr, csp) at 16
bytes each, requiring `str/ldr c-register` instructions. Key changes:
- Frame grows from 160 bytes (non-CHERI) to 272 bytes (purecap) --
  10 capability regs x 16 + FP/LR x 16 + PC x 16 + 4 FPU pairs x 16
- FP/NEON saves (d8-d15) stay as `stp/ldp d-register` (unchanged)
- `sp` → `csp`, all `x`-register references → `c`-register
- `make_fcontext` uses `alignd c0, c0, #4` for 16-byte stack
  alignment (replaces `and x0, x0, ~0xF`)
- `ret c4` (return via capability register, not x4)
Guard with `#if defined(__CHERI_PURE_CAPABILITY__)` at the top,
`#else` for original arm64, `#endif` at the bottom. Same pattern
applies to Ruby's `coroutine/arm64/Context.S` (which falls back to
ucontext instead) and any project embedding boost.context.

Found in: PHP 8.4.9 `Zend/asm/jump_arm64_aapcs_elf_gas.S` and
`Zend/asm/make_arm64_aapcs_elf_gas.S` (full purecap port), Ruby
3.5-dev (disabled via `--with-coroutine=ucontext`), PHP 8.6.0-dev
(disabled via `--disable-fiber-asm`).

## AP11: Configure Scripts Checking Pointer Size

**Detect:** Configure script failure
**Fix:** Add `16)` case in switch/if statements. Pre-set `ac_cv_sizeof_void_p=16`.

**Test-code variant (lz4 `tests/fuzzer.c`).** Not just configure scripts --
test code also checks `sizeof(void*)`. lz4's `FUZ_AddressOverflow` uses
`sizeof(void*)==8` to skip 32-bit overflow tests on 64-bit platforms.
On CHERI (`sizeof(void*)==16`) the equality fails and the 32-bit tests
run erroneously. Fix: `sizeof(void*)>=8`. **Grep for `sizeof(void*).*==.*8`
in test code, not just configure scripts.**

**128-bit capability atomics require `-latomic` (link-time variant).**
`std::atomic<T*>` on CHERI expands to 128-bit atomic operations
(`__atomic_load`, `__atomic_compare_exchange`, `__atomic_exchange`).
The compiler may inline small atomics (32-bit, 64-bit) but emits
library calls for 128-bit operations that require `libatomic`. CMake
projects using `find_package(WrapAtomic)` or similar atomic detection
must test pointer-sized atomics separately -- the 64-bit atomic test
passes without `-latomic` even when 128-bit atomics need it. Fix:
add an explicit `std::atomic<void*>` CAS test to the atomic detection
logic, and force `-latomic` when `CMAKE_SIZEOF_VOID_P > 8`. Found in
Qt Base v6.11.1 `cmake/FindWrapAtomic.cmake` -- affected
`QSemaphore`, `QReadWriteLock`, and the property system (all use
`QBasicAtomicInteger<quintptr>`, which is 128-bit on CHERI).

**Static-assert variant (`sizeof(size_t) == sizeof(void*)`).**
Projects commonly assert `sizeof(size_t) == sizeof(void*)` as a
portability check. On CHERI purecap, `sizeof(size_t) == 8` but
`sizeof(void*) == 16` -- the assert fires. Guard with
`#ifndef __CHERI_PURE_CAPABILITY__` and add CHERI-specific asserts
(`sizeof(size_t) == 8`, `sizeof(void*) == 16`). Found in Qt Base
v6.11.1 `src/corelib/global/qtypes.cpp` and `src/corelib/tools/qhash.cpp`.

## AP13: RTOS Stack Type Width

**Detect:** `-Wcheri-capability-misuse`
**Fix:** Under purecap, `typedef uintptr_t StackType_t` (was `unsigned long`).

**FreeRTOS (canonical instance).** The Posix port defines
`portSTACK_TYPE = unsigned long` (8 bytes on AArch64). The POSIX
port layer stores `Thread_t*` (containing `pthread_t`, function
pointers) in `StackType_t`-indexed stack positions via `port.c`.
Without widening, capabilities are truncated on store and the
retrieved context pointer has `tag=0` (CHERITAG 0xa). Fix in
`portmacro.h`:
```c
#if defined( __CHERI_PURE_CAPABILITY__ )
    #define portSTACK_TYPE       uintptr_t
#else
    #define portSTACK_TYPE       unsigned long
#endif
```
One `#define`, zero cascade files, immediate effect across the
entire kernel. The simplest, most self-contained AP13 instance.
Pair with AP12 (`portBYTE_ALIGNMENT` 8 to 16) in the same header.

## AP15: Pointer Bit Tagging

**Detect:** `-Wcheri-capability-misuse`
**Fix:** Use `uintptr_t` (not `uint64_t`) for all bit manipulation on pointers:
```c
node->parent = (node_t *)((uintptr_t)parent | RED_FLAG);
node_t *real = (node_t *)((uintptr_t)node->parent & ~0x1);
```

**Ruby `VALUE = unsigned __intcap` — deepest language-runtime
instance.** Ruby's `VALUE` packs Fixnum, Symbol, Qnil, Qtrue,
Qfalse, and (when `USE_FLONUM`) Flonum in the low bits of what is
otherwise a heap pointer. 1628 `(VALUE)(...)` casts and ~132
tag-bit ops in the 3.5-dev tree. **Fix at the macro layer, not at
call sites.** Recipe:

1. Add `SIZEOF_VOIDP == 16` branch in `include/ruby/internal/value.h`:
   ```c
   #if SIZEOF_VOIDP == 16
   typedef unsigned __intcap VALUE;
   typedef unsigned __intcap ID;
   ```
2. Rewrite `RB_FIXNUM_P`/`INT2FIX`/`FIX2LONG`/`RB_IMMEDIATE_P`/
   `RB_SYMBOL_P`/`RB_SPECIAL_CONST_P`/`RB_TEST`/`ID2SYM` in
   `include/ruby/internal/special_consts.h` and
   `include/ruby/internal/arithmetic/long.h` to: extract address
   via `__builtin_cheri_address_get`, tag-op on the resulting
   `uint64_t`, reconstruct via
   `__builtin_cheri_address_set(original_value, masked_addr)`.
3. Force `USE_FLONUM=0` under `__CHERI_PURE_CAPABILITY__`.
4. Don't touch the 1628 call sites — they inherit corrected
   semantics through the macro layer.

**General rule for any language runtime:** change tag-encoding
semantics at the **single set of macros** every cast flows through.
Don't patch call sites — find the macro layer instead. Companion
patterns: AP33 (split `RBasic.shape_id` out of `RBasic.flags`),
AP49/AP50 (store/load and binary ops on the same `unsigned __intcap`
type). (Ruby commit `fd3151b`.)

**Identity-keyed companion map for an opaque OS handle (CPython
`pthread_t`).** When an API exposes a kernel/libc handle as a
language-level integer *identity* (CPython's `thread.get_ident()`
returns a `pthread_t` as a Python `int`), the integer cannot be cast
back to a usable handle on a null-DDC platform — `(pthread_t)(uintptr_t)id`
is provenance-free and faults SEGV_CPERR inside musl (`pthread_kill`,
`pthread_getcpuclockid`). Keep a side map `ident → pthread_t` (the LIVE
capability), populated at thread start and once per thread from
`get_ident`, and recover the handle via the map at the call site
(`_Py_pthread_ident_to_handle`), never via a cast. This is the
companion-map half of **AP81** (null-DDC reconstruction); the DDC is
**not** an acceptable authority here (see the AP15 table note).

**Qt `QTaggedPointer` -- deepest C++ framework instance.** Qt's
`QTaggedPointer<T, Tag>` in `src/corelib/tools/qtaggedpointer.h`
stores a pointer and a small integer tag in a single `quintptr d`
via bitwise OR of the tag into the pointer's low alignment bits.
On CHERI, `quintptr` is `unsigned __intcap` (a capability type);
any bitwise OR destroys the capability tag, producing CHERITAG (0xa)
faults on every subsequent dereference through the tagged pointer.
`QTaggedPointer` is used pervasively in Qt's signal/slot system
(`QObjectPrivate::TaggedSignalVector`), property system
(`QPropertyBindingData::d_ptr`), QVariant internals, QEventLoop
locker, QReadWriteLock, and QSemaphore.

**Fix:** Split the single `quintptr d` into separate `T *d_ptr`
(unmodified capability) and `ptraddr_t d_tag` (integer tag) fields
under `__CHERI_PURE_CAPABILITY__`. Update all constructors,
`setTag()`, `tag()`, `data()`, and `swap()` to operate on the
separate fields. For inline usage sites that don't go through
`QTaggedPointer` (e.g., `QPropertyBindingData::d_ptr` flag bits),
use `__builtin_cheri_address_get()` / `__builtin_cheri_address_set()`
to manipulate address bits without corrupting the capability:
```cpp
#ifdef __CHERI_PURE_CAPABILITY__
// Extract address, test flag bit, reconstruct pointer
ptraddr_t addr = __builtin_cheri_address_get(d_ptr);
bool hasFlag = (addr & FlagBit) != 0;
auto *ptr = reinterpret_cast<Observer *>(
    __builtin_cheri_address_set(d_ptr, addr & ~FlagBit));
#else
bool hasFlag = (d_ptr & FlagBit) != 0;
auto *ptr = reinterpret_cast<Observer *>(d_ptr & ~FlagBit);
#endif
```

**Scale of impact in Qt:** 51 files, 557 insertions, 44 deletions.
The `QTaggedPointer` rewrite itself is compact (~50 lines), but
every subsystem that uses tagged pointers directly (bypassing
`QTaggedPointer`) needed individual `address_get`/`address_set`
fixes: ~15 AP50 sites across 6 subsystems.

**General rule for C++ frameworks:** when a framework provides a
templated tagged-pointer class (Qt `QTaggedPointer`, folly
`TaggedPtr`, LLVM `PointerIntPair`), the class must be rewritten
for CHERI using the separate-field approach. Additionally, audit
all code that bypasses the class and manipulates `quintptr` /
`uintptr_t` tagged values directly -- these are AP50 sites.

Found in: Qt Base v6.11.1 `src/corelib/tools/qtaggedpointer.h`,
`src/corelib/kernel/qobject_p_p.h`, `src/corelib/kernel/qproperty*.h`,
`src/corelib/thread/qreadwritelock.*`, `src/corelib/thread/qsemaphore.cpp`,
`src/corelib/kernel/qeventloop.*`, `src/corelib/kernel/qvariant.*`.

**PHP WeakMap/WeakReference — bit-tag + identity-key provenance loss
(AP15 × AP01).** PHP's `Zend/zend_weakrefs.c` combines two hazards. First,
it tags the **low bit** of the referenced object pointer to distinguish a
weak reference from a weak map in the same slot — the plain AP15 bit-tag
that clears the capability tag on CHERI. Second, and more subtly, the weak
storage keys entries by **object identity** (the object's address as an
integer) and later reconstructs an object pointer from that integer key —
an AP01 pointer→integer→pointer round-trip that yields an *untagged*
capability. **Fix:** recover the full object capability from a
process-local **companion map** keyed by identity, rather than
reconstructing a pointer from the integer key. Store the live capability
(added `Zend/zend_globals.h` companion-map state, `Zend/zend_weakrefs.h`
accessors) and look it up on notification/dtor. **Explicitly do NOT use
`cheri_ddc_get()` / DDC-derivation to rebuild the pointer:** the DDC grants
process-wide bounds, so the reconstructed capability would be valid but
*enormous*, silently defeating spatial safety for every weakref
dereference. The companion-map capability carries the object's true bounds.
Companion patterns: AP15 (the low-bit tag), AP01 (the identity-key
round-trip). (PHP 8.4.9 commit `6ecf8f3`.)

## AP17: One-Past-End Speculative Reads

**Detect:** CHERIBNDERR at runtime (precise bounds)
**Fix:** Check bounds before reading: `if (i >= n) break; v = p[i];`

**Variant: argv/environ region overwrites (setproctitle).** Portable
daemons using `SPT_REUSEARGV` overwrite the contiguous `argv+environ`
region through a single `argv[0]` pointer to set the process title
visible in `ps`. On CHERI, each argv string carries tight capability
bounds covering only its own allocation -- writing past `argv[0]`
traps with CHERIBNDERR. Fix: disable the feature on purecap:
```c
#if defined(__CHERI_PURE_CAPABILITY__) && SPT_TYPE == SPT_REUSEARGV
# undef SPT_TYPE
# define SPT_TYPE SPT_NONE
#endif
```
Projects using this pattern: OpenSSH (`openbsd-compat/setproctitle.c`),
nginx (`ngx_setproctitle`), and potentially Postfix, Dovecot, and
PostgreSQL (`set_ps_display`). Grep for `SPT_REUSEARGV` or manual
`argv[0]` region overwrites. (See also **AP65** for the PostgreSQL/PHP
`PS_USE_CLOBBER_ARGV` variant, which faults on *every* title update.)

**Variant: negative packed-array sentinel mask when the data block is
re-aligned (PHP HashTable).** When a bump to 16-byte alignment (AP12/AP36)
changes a packed-array's data-block offset macro, any **negative sentinel
index** that walks *back* from the data pointer must be widened in lockstep.
PHP's packed `HashTable` addresses the arData block via `HT_MIN_MASK`
(default `-2`); the 16-align fix moved it to `-4`, which requires resetting
**all** `HT_MIN_MASK_SLOTS` packed sentinels (`-3` and `-4` too), not just
the first. Miss one and the capability for the data block is derived from
the wrong base offset → wrong bounds → CHERIBNDERR on the one-past-end
speculative packed-array read. The tell is that *most* packed-array reads
work but a specific index (the one covered by the un-reset sentinel) faults.
Grep every negative-index sentinel that is derived relative to a re-aligned
data pointer. (PHP 8.4.9 `Zend/zend_hash.c` / `zend_types.h`, commits
`6b52e66`, `33dbfb9`.)

## AP19: CHERI Intrinsics for Defensive Programming

Use `<cheriintrin.h>` or `__builtin_cheri_*` for allocators, bounds checks, diagnostics.
Feature detect: `#if __has_feature(capabilities)`

## AP22: Pointer Arithmetic Associativity

**Detect:** CHERITAG/CHERIBNDERR at runtime
**Fix:** Parenthesize to compute integer offset first:
```c
result = ptr + (A - B);  // not: ptr + A - B
```

**lz4hc.c case study (confirmed).** Five sites in `lib/lz4hc.c` use
`prefixPtr + idx - prefixIdx` where `prefixPtr + idx` creates an
intermediate capability pointing past the prefix buffer's bounds before
`- prefixIdx` brings it back in range. CHERI checks bounds at every
intermediate step, producing CHERIBNDERR even though the final address
is valid. Fix: `prefixPtr + (idx - prefixIdx)` forces the integer
subtraction first. Affected functions: `LZ4MID_fillHTable` (3 sites),
`LZ4MID_compress` (1 site), `LZ4HC_Insert` (1 site),
`LZ4HC_InsertAndGetWiderMatch` (1 site for `dictEnd` computation).
**Detection grep:** `grep -nE '[a-zA-Z_]+Ptr\s*\+\s*[a-zA-Z_]+\s*-\s*[a-zA-Z_]+' lib/lz4hc.c`
catches the `ptr + A - B` pattern in any compression library using
indexed hash-table lookups.

**PostgreSQL REL_18_4 TOAST-slice landmark — representable range is
stricter than bounds (confirmed, multiuser milestone).** The clearest
demonstration that the intermediate need not merely go out-of-bounds
but can *irreversibly clear the tag*. In `heap_fetch_toast_slice`
(`src/backend/access/heap/heaptoast.c:770`) the memcpy destination was
written as:
```c
VARDATA(result) + curchunk * TOAST_MAX_CHUNK_SIZE - sliceoffset + chcpystrt
```
Left-association first forms `VARDATA(result) + curchunk*TOAST_MAX_CHUNK_SIZE`
= `result + 4 + 49*2000` ≈ `result + 98 KB`, which overshoots `result`'s
8192-byte allocation by ~90 KB. That overshoot exceeds the capability's
**representable range** — a stricter limit than its bounds — and on
Morello **clears the tag permanently**: even though `- sliceoffset`
brings the address back to `result + 4` (net offset 0, always in
`[0, result_len)`), the tag never returns, and the subsequent 32-bit
store faults **CHERITAG (0xa)**, not CHERIBNDERR. Tag probes proved every
C-level operand (`result`, `chunk`, `chunkdata`) was tag=1 immediately
before the memcpy — only the *computed* dest lost its tag. Fix is the
canonical AP22 parenthesization so the pointer only ever advances to the
valid final address:
```c
VARDATA(result) + (curchunk * TOAST_MAX_CHUNK_SIZE - sliceoffset + chcpystrt)
```
Reproduced reliably only under the multiuser postmaster (the single-user
path took a different chunk layout), isolated to the 2-arg
`SELECT substr(f1, 99995) FROM toasttest;` (strings regression test). See
also **AP41**. This is a great "representable range vs bounds" teaching
example: a pointer whose *final* address is perfectly in-bounds can still
be dead if any intermediate overshot the representable window.

## AP31: Hash Table Reset on CHERI

**Fix:** Force hash table reset on every call under CHERI (stale entries produce OOB pointers).

**Redis / liblzf uninitialized compressor hash table (exemplar).** Redis
bundles `liblzf` for quicklist node compression (`lzf_compress`,
`lzf_c.c:165`, reached via `__quicklistCompressNode`). With
`LZF_USE_OFFSETS==0` the hash table is an array of `const u8 *` slots that
liblzf deliberately leaves **UNINITIALIZED** (`INIT_HTAB==0`) for speed: it
relies on integer address-range checks (`ref < ip`, `ref > in_data`, and the
`(off = ip - ref - 1) < MAX_OFF` test) to skip stale slots *before* ever
dereferencing `ref`. On a conventional target a stale-but-in-range byte
pattern just derefs some valid input byte; on CHERI those same bytes are an
**untagged capability** that passes every integer range check yet faults
CHERITAG (si_code 0xa) at the `ref[2]` load. Detected at runtime (the
`unit/type/list` "#3343-alike" quicklist stress triggered it; RDB/AOF save
children hit the same path in a forked child → nondeterministic SEGV_CPERR).

```c
/* liblzf lzfP.h — the upstream option exists; just enable it on CHERI. */
#ifndef INIT_HTAB
# if defined(__CHERI_PURE_CAPABILITY__)
#  define INIT_HTAB 1   /* zero the hash table so stale slots are NULL */
# else
#  define INIT_HTAB 0
# endif
#endif
```

With `INIT_HTAB 1` every unused slot is NULL, so the `(off = ip - ref - 1) <
MAX_OFF` test rejects it before any load. No cast, no warning suppression, and
byte-identical off CHERI. **Reusable lesson:** any compressor/hash accelerator
that leaves its table uninitialized and gates access with *integer address-range
checks* (rather than a tag/NULL check) is an AP31 site — the range check cannot
distinguish a stale untagged capability from a live one.

## AP32: Bitmap Word-Size Breakage

**Detect:** Incorrect bitmap logic (`8 * sizeof(uintptr_t)` = 128 instead of 64)
**Fix:** `typedef uint64_t slab_word_t;` for bitmap arithmetic instead of `uintptr_t`.

**Ruby GC heap-page bitmap (`bits_t`).** The same pattern in Ruby's
GC: pristine `bits_t = uintptr_t` (used by `mark_bits`, `pinned_bits`,
`uncollectible_bits`, `marking_bits`, `wb_unprotected_bits`,
`remembered_bits`, `age_bits`) becomes 16-byte capability loads under
purecap on pure-bit storage → CHERIBNDERR. Fix:
```c
#if defined(__CHERI_PURE_CAPABILITY__)
typedef uint64_t bits_t;
#else
typedef uintptr_t bits_t;
#endif
```
Companion: `GET_PAGE_BODY` macro under purecap must use
`__builtin_align_down((void *)(x), HEAP_PAGE_ALIGN)` rather than
`(bits_t)(x) & ~mask` — when `bits_t` shrinks to 8 bytes the integer
mask strips provenance. (Ruby commit `e1ab9a3`.)

**Ruby UTF-8 bulk-scan (`BULK_LEAD_WORD_T`).** Same class in
non-bitmap code that walks user-controlled byte buffers with
`uintptr_t`-sized strides. `count_utf8_lead_bytes_with_word`,
`enc_strlen` UTF-8 fast path, and `str_utf8_nth` in `string.c` walk
strings as `const uintptr_t *` — under purecap each load is
capability-tagged against arbitrary string bytes, raising CHERITAG
on any pattern that happens to look like `tag=0`. Fix: parallel
word-width typedef:
```c
#if defined(__CHERI_PURE_CAPABILITY__)
typedef uint64_t BULK_LEAD_WORD_T;
# define BULK_LEAD_WORD_SIZE 8
#else
typedef uintptr_t BULK_LEAD_WORD_T;
# define BULK_LEAD_WORD_SIZE SIZEOF_VOIDP
#endif
```
Change `const uintptr_t *` → `const BULK_LEAD_WORD_T *` at all
three sites; the popcount fast path is disabled under CHERI (sized
for capability words). (Ruby commit `72f7222`.)

**Ruby `search_nonascii` word-at-a-time scan (`SCAN_WORD_T`).** A
third instance in the same codebase: `search_nonascii()` in `string.c`
uses `uintptr_t`-sized word loads with `SIZEOF_VOIDP`-based stride
for high-speed non-ASCII byte detection. Under purecap,
`SIZEOF_VOIDP == 16` makes these 16-byte capability-tagged loads over
arbitrary byte data. Fix: introduce `SCAN_WORD_T = uint64_t` and
`SCAN_WORD_SZ = 8` under `__CHERI_PURE_CAPABILITY__`, replacing
`uintptr_t` and `SIZEOF_VOIDP` in the scan loop, alignment
calculation, and `NONASCII_MASK` constant. Same class as
`BULK_LEAD_WORD_T` above. (Ruby v3.4.9 commit `05978bb`.)

**General rule:** any subsystem that uses `uintptr_t` as a *storage
width* (bitmaps, bloom filters, byte-scan strides, parallel-bit
tricks) needs an explicit `uint64_t` typedef on CHERI. Audit:
"would I ever store a tagged capability through this `uintptr_t *`
load/store?" If no, the type is wrong; use `uint64_t`.

## AP33: Pointer-Type-Tagging in Structs

**Detect:** `-Wcheri-capability-misuse`
**Fix:** Split `prev` (real pointer) + `type` (integer) fields under `#ifdef`.

## AP34: Serialised Integer Offsets in Pointer Fields

**Detect:** `-Wcheri-capability-misuse`
**Fix:** Disable binary cache under CHERI, or use `uint64_t` offset field.

## AP37: Inline Struct Header Alignment Cascades

**Detect:** BUS_ADRALN at runtime
**Fix:** Pad header struct to 16 bytes:
```c
#ifdef __CHERI_PURE_CAPABILITY__
typedef struct { uint32_t refcount; uint32_t type_info; char _pad[8]; } header_t;
#endif
```

When the payload is carved out of the *same* allocation as the header at an
offset computed from a raw `sizeof(header)`, and this recurs across many
sites in an interpreter/VM allocator, see the systemic form in **AP67**
(route the carve offset through the allocator's own aligned-size macro).

**AP37 inside a bundled build-time dependency (SQLite's Tcl 8.6).** Porting a C dependency to
build a test harness surfaces the same alignment cascade in *that* code, and the fix belongs in
the dependency build step (`build.sh` inline block), **not** the application patch. SQLite's
`testfixture` links a purecap Tcl 8.6, which had two sub-16 carve bugs: (1) `TCL_ALIGN(x)`
rounds to 8, but the bytecode blob carves a cap-bearing `Tcl_Obj**`/aux-data array at
`TCL_ALIGN` offsets → BUS_ADRALN in `TclInitByteCodeObj`; (2) `initTosPtr = initCatchTop +
maxExceptDepth` places the `Tcl_Obj*` object stack right after an 8-byte `ptrdiff_t` catch
stack, so it is 8-misaligned whenever `maxExceptDepth` is odd → BUS_ADRALN on every
`PUSH_OBJECT`. Fixes: round `TCL_ALIGN` to 16 under purecap, and
`__builtin_align_up(..., sizeof(Tcl_Obj*))` the object-stack base (the allocation already
reserves `sizeof(void*)` per catch entry, so the bump always fits). Keep such
dependency-subtree fixes idempotent (grep-guarded markers in `build.sh`) and out of the app's
`cherilinux.patch`, whose scope stays the application source only.

## AP38: XOR-Encoded Free-List Pointers

**Detect:** CHERITAG at runtime
**Fix:** Disable XOR encoding on CHERI — hardware provides memory safety.
Alternatively, use CHERI-safe XOR obfuscation that preserves capability
metadata by operating only on the address component.

**CHERI-safe XOR obfuscation (PHP Zend MM).** The "disable XOR"
approach works but sacrifices the free-list hardening that the XOR
encoding was designed to provide. PHP 8.4.9's Zend Memory Manager
demonstrates a superior alternative: XOR only the **address component**
of the capability using `__builtin_cheri_address_get` /
`__builtin_cheri_address_set`, preserving the tag, bounds, and
permissions:
```c
#if defined(__CHERI_PURE_CAPABILITY__)
static zend_always_inline zend_mm_free_slot*
zend_mm_encode_free_slot(const zend_mm_heap *heap,
                         const zend_mm_free_slot *slot)
{
    ptraddr_t addr = __builtin_cheri_address_get(slot);
    addr ^= (ptraddr_t)heap->shadow_key;
    return (zend_mm_free_slot *)
        __builtin_cheri_address_set((void *)slot, addr);
}
#endif
```
The `shadow_key` is XORed with the address only (8 bytes), then the
result is injected back into the original capability via
`address_set`. The capability tag, bounds, and permissions survive
the round-trip. An attacker who does not know `shadow_key` cannot
predict the stored address, so the hardening intent is preserved under
CHERI — strictly stronger than disabling XOR entirely. The same
decode function mirrors the encode (XOR is its own inverse).
**Decision rule:** if the project's XOR encoding is a security
hardening measure (heap free-list obfuscation, cookie poisoning),
prefer the `address_get`/`address_set` approach. If it is purely
debug instrumentation, disabling under `__CHERI_PURE_CAPABILITY__`
is simpler and sufficient.

Found in: PHP 8.4.9 `Zend/zend_alloc.c` (encode/decode free-slot),
PHP 8.6.0-dev (same pattern, disabled instead). CPython's mimalloc
(disabled entirely via `--disable-mimalloc`).

## AP39: Fundamental Type as uintptr_t

**Detect:** `-Wcheri-capability-misuse`, widespread truncation
**Fix:** `typedef uintptr_t Datum;` under purecap (massive ripple effects in large codebases).

**PostgreSQL Datum cascade.** Once `Datum` becomes `uintptr_t`, the
following must all accept 16-byte values:
- `DatumGetXxx`/`XxxGetDatum` macros (already pass through `(Datum)`).
- Tuple slot layouts (`TupleTableSlot`, `MinimalTupleData`).
- Function manager (`FunctionCallInfoBaseData.args[]`).
- Detoasted varlena pointer reconstruction. Morello DDC is *untagged*
  on Linux — `DatumGetEOHP` cannot use `__builtin_cheri_global_data_get()`;
  re-derive the header by subtracting `offsetof(...)` from the
  already-tagged Datum pointer.
On-disk format becomes incompatible with non-CHERI dumps — accepted.
Companion patterns: AP42 (struct padding for MAXALIGN), AP49 (under-
aligned Datum store/load), AP50 (Datum binary-expression provenance),
AP60 (runtime handle/iovec stores).

**Accept 8-byte by-value scalar types where `Datum` is 16 bytes
(REL_18_4 multiuser, commit `1528d52e18e`).** Once `Datum` is a 16-byte
capability, code paths that assume a value slot is `sizeof(Datum)` must
still accept genuinely 8-byte by-value types (e.g. an `int8`/`float8`
passed by value) without widening or reinterpreting them as capabilities.
The fix is to size the by-value copy from the type's *own* width, not
`sizeof(Datum)`, so an 8-byte scalar is not read as (or padded into) a
16-byte capability slot. Confirmed load-bearing for the multiuser
backend — parallel-query and AIO paths exercised it.

**The mirror case: a genuinely 16-byte by-value type needs a NEW
alignment class (`TYPALIGN_CAP`, REL_18_4 full-pg_regress, commit
`c75afb7c2ed`).** Upstream declares `internal` and `pg_ddl_command` as
`typlen => SIZEOF_POINTER, typbyval => t`, which is 4 or 8 on every
platform upstream supports and **16** on purecap.
`fetch_att`/`store_att_byval` handled only 1/2/4/8, so
`pg_event_trigger_ddl_commands()` (a `pg_ddl_command` column through a
tuplestore tuple) failed loudly with `ERROR: unsupported byval length: 16`.
Adding a whole-capability `case sizeof(Datum)` alone is **not**
sufficient: a capability can only be stored 16-byte aligned, and once
`ALIGNOF_DOUBLE` is restored to its true value of 8 (see the AP59
landmark) `TYPALIGN_DOUBLE` no longer supplies that. So the fix adds the
genuinely missing alignment class `TYPALIGN_CAP 'p'` (`pg_type.h` inside
`EXPOSE_TO_CLIENT_CODE`, the `ALIGNOF_POINTER` BKI substitution in
`initdb.c`, an `att_align_nominal` branch, `CompactAttribute.attalignby`
= `MAXIMUM_ALIGNOF`, and a `TypeCreate` check).

Two things worth carrying forward:

- **On Morello an unaligned capability store is NOT a silent tag strip —
  it raises SIGBUS.** Verified with a standalone `-O0` probe (store a
  tagged capability through `*(Datum *) slot` at offsets 0/8/16/24,
  opaque barrier, reload, report `__builtin_cheri_tag_get`): 16-aligned
  offsets round-trip `tag=1`; 8-aligned offsets **Bus error**. So the
  16-byte case without `TYPALIGN_CAP` would have hard-crashed every such
  attribute rather than degrading. *A capability memory-round-trip probe
  must be `-O0` plus an opaque barrier* — an earlier `-O1` version
  reported `tag=1` at every offset because the compiler forwarded the
  store to the load and eliminated the memory round-trip entirely.
- **`TYPALIGN_CAP` was KEPT, not removed, and the safety argument needs
  no proof-of-a-negative** about where such values materialise. Tuple
  forming does not apply the narrow layout alignment (AP66) blindly — it
  uses `TupleDescDataAlignby(tupdesc)`, the max over the descriptor's
  `attalignby`, so a capability-bearing tuple still gets `t_hoff = 32`
  and the capability still lands 16-aligned *wherever* it materialises.
  Index tuples are the one place a per-descriptor decision is impossible
  (readers have only `t_info`), so `index_create()` **rejects** such a
  column outright rather than relying on "no operator class exists".
  The rejected alternative — declaring a `typlen` *smaller* than the
  value's real width (8) to satisfy a test's hard-coded
  `typlen IN (1,2,4,8)` list — would make `store_att_byval` write 8 of
  16 bytes and drop the capability tag **silently, with no fault at the
  store**: trading a loud failure for a silent one to satisfy a closed
  enumeration is the wrong direction. The cost of keeping it is one
  honest, documented test failure (`type_sanity`), whose hard-coded list
  purecap contradicts by construction and for which upstream ships no
  alternative expected file.

## AP41: Pointer Arithmetic with Intermediate Out-of-Bounds

**Fix:** Parenthesize integer arithmetic: `ptr + (offset - adjustment)`
Or use `__builtin_align_up`/`__builtin_align_down` for alignment macros.

**PostgreSQL REL_18_4 TOAST-slice destination (confirmed).** The
sharpest instance of the AP41 hazard: `heap_fetch_toast_slice`
(`heaptoast.c:770`) formed the memcpy dest as
`VARDATA(result) + curchunk*TOAST_MAX_CHUNK_SIZE - sliceoffset + chcpystrt`.
The left-associated intermediate `result + curchunk*CHUNK` overshot
`result`'s 8192-byte allocation by ~90 KB, exceeding the capability's
**representable range** and clearing the tag *irreversibly* — the final
in-bounds address (net offset 0) then faulted CHERITAG on the store.
Parenthesize the whole integer offset so it folds before touching the
pointer:
`VARDATA(result) + (curchunk*TOAST_MAX_CHUNK_SIZE - sliceoffset + chcpystrt)`.
Sibling paths (`toast_fetch_datum` full fetch, `detoast.c:327`
`attrdata + sliceoffset`) do not overshoot and need no change. See the
matching AP22 landmark note for the full representable-range analysis.

## AP42: Struct Padding for MAXALIGN Changes

**Fix:** Add padding in array-header structs when `MAXIMUM_ALIGNOF > 8`:
```c
#if MAXIMUM_ALIGNOF > 8
    char _pad_to_maxalign[MAXIMUM_ALIGNOF - 8];
#endif
```

**PostgreSQL configure-cap workaround.** PostgreSQL's `configure`
*explicitly* caps `MAXIMUM_ALIGNOF` at 8 regardless of any env override.
The reliable fix is a post-configure `sed` inside `prepare.sh`:
```bash
./configure ... ac_cv_sizeof_void_p=16 MAXIMUM_ALIGNOF=16
sed -i -E 's/^(#define MAXIMUM_ALIGNOF) [0-9]+/\1 16/' \
       src/include/pg_config.h
```
Cascade: tuple data layout (every `MAXALIGN(...)` site widens),
on-disk page format (incompatible with non-CHERI dumps), oidvector /
int2vector flexible-array padding so `values[]` lands at offset 32
(was 24), memory context block layout. Watch for the same configure-
cap pattern in any project that minimises padding "to save disk".

## AP43: Uninitialized Variable Masks Shared-Memory Conversion

**Fix:** Ensure flag variables (e.g., `isshared`) are initialized before first use. Invisible on non-CHERI builds where the conversion is a no-op.

## AP49: Underaligned Datum / Capability Load-Store in Serialised Streams

**Detect:** `-Wcheri-inefficient` on `*(Datum *)ptr = val` /
`*(Datum *)ptr` reads where `ptr` is byte-aligned (alignment 1).
**Fix:** under `__CHERI_PURE_CAPABILITY__`, replace the typed access
with `memcpy(ptr, &val, sizeof(Datum))` (or the load equivalent).
For bulk-memcpy of a capability-bearing struct into a byte-aligned
serialisation buffer (e.g., `memcpy(dst, &tuple, sizeof(HeapTupleData))`),
cast `dst` to `(char *)` so the compiler treats it as raw bytes —
the data is being serialised to disk/wire and tag-stripping is
intentional. Found in PostgreSQL: `datum.c`, `network.c`, `spgutils.c`,
`uuid.c`, `gininsert.c`, `vacuumlazy.c`, `reorderbuffer.c`.

**`-Wcheri-inefficient` is not a soft perf hint** — it indicates the
compiler emitted a non-tag-preserving sequence; downstream code that
expects a tagged capability will see `tag=0` and fault. Treat every
site as a candidate AP49 fix; never suppress the warning.

**Bundled third-party C libraries inside an interpreter / large-app
source tree are a common AP49 site** because they were written
without capability awareness. CPython 3.15 surfaced AP49 in
`Modules/expat/xmltok.c` `XmlInitUnknownEncoding` (passing `void* mem`
of alignment 1 into a memcpy targeting `struct normal_encoding`
which carries function pointers — fix: pass typed `&e->normal` whose
alignment matches `_Alignof(void*)`) and `Modules/_sre/sre_lib.h`
`LAST_PTR_PUSH/POP` / `DATA_STACK_PUSH/POP` (memcpy of a capability
into a byte-aligned regex `data_stack` — fix: `__builtin_assume_aligned`
hints under `__CHERI_PURE_CAPABILITY__`, since the underlying
`data_stack_base` is in fact `PyMem_Realloc`'d 16-aligned and every
push size is a multiple of 16). Audit all vendored libraries
(expat, sqlite, zlib, openssl, ffi, hacl, mpdec) before enabling.

**PostgreSQL `DatumGetEOHP` expanded-datum header (confirmed,
multiuser milestone).** `expandeddatum.c`'s `DatumGetEOHP` must recover
an `ExpandedObjectHeader *` from a Datum that points at a varlena
payload. On CHERI the header cannot be recovered by reading a *stored*
address out of the varlena — a capability written into a varlena payload
via unaligned/bytewise memcpy has already lost its tag (the AP49 store
path). The fix re-derives the header from the incoming **tagged stub
capability** by `offsetof` arithmetic (same-provenance), never trusting
the stored (stripped) address:
```c
/* WRONG — reads a stripped address out of the payload */
EOHeader *eohptr = (EOHeader *) stored_addr;
/* RIGHT — re-derive from the tagged Datum via offsetof (same provenance) */
EOHeader *eohptr = (EOHeader *)((char *) DatumGetPointer(d)
                                - offsetof(struct X, payload));
```
This is the AP49/AP39 companion the PostgreSQL Datum-cascade note warns
about (`DatumGetEOHP cannot use __builtin_cheri_global_data_get()` — the
Morello DDC is untagged on Linux). Fixed in commit `958a8c04aae`
(0xa CHERITAG). Found in `src/backend/utils/adt/expandeddatum.c`.

## AP55: CHERI-Widened `uintptr_t` Breaks Bit-Position Macros

**Detect:** incorrect runtime behavior (wrong integer range, broken
argument parsing); no compile-time warning because the macro evaluates
to a valid constant expression
**Signal:** no fault at the macro itself; downstream logic silently
computes wrong values (e.g., small-int bit count = 1 instead of 63)

**Anti-pattern:** when a language runtime or value-representation layer
uses `uintptr_t` (or a typedef aliased to it) as its fundamental
integer type, bit-position macros that compute the MSB position via
`sizeof * CHAR_BIT - 1` produce bit 127 instead of bit 63 on CHERI
purecap. The resulting constant is outside the 64-bit address range,
breaking all downstream range calculations.

```c
/* MicroPython: mp_uint_t = uintptr_t = 128-bit __intcap on CHERI */
typedef uintptr_t mp_uint_t;
#define MP_OBJ_WORD_MSBIT_HIGH \
    (((mp_uint_t)1) << (MP_BYTES_PER_OBJ_WORD * MP_BITS_PER_BYTE - 1))
/* Evaluates to 1<<127, not 1<<63 — MP_SMALL_INT_BITS becomes 1 */
```

**Fix:** hardcode the 64-bit address width for the MSB constant under
CHERI purecap, since the address field is always 64 bits on Morello
regardless of the capability's 128-bit container width:
```c
#if defined(__CHERI_PURE_CAPABILITY__) && (MP_INT_TYPE == MP_INT_TYPE_INTPTR)
#define MP_OBJ_WORD_MSBIT_HIGH (((mp_uint_t)1) << 63)
#else
#define MP_OBJ_WORD_MSBIT_HIGH \
    (((mp_uint_t)1) << (MP_BYTES_PER_OBJ_WORD * MP_BITS_PER_BYTE - 1))
#endif
```

**Distinct from AP32** (bitmap word-size breakage). AP32 is about
`uintptr_t` used as a *storage width* for non-capability data (bitmaps,
byte-scan strides). AP55 is about `uintptr_t` used as a *value-
representation integer type* where bit-position macros must reflect the
address width (64 bits), not the capability container width (128 bits).
AP32 fixes are typedef-level (`uint64_t` for storage); AP55 fixes are
constant-level (hardcode the address-width bit position).

**General rule:** any project that defines `typedef uintptr_t my_uint_t`
and then computes `(my_uint_t)1 << (sizeof(my_uint_t) * 8 - 1)` for
a "highest bit" or "sign bit" constant will break on CHERI purecap.
Grep for `<< (sizeof` or `<< (.*BYTES.*BITS` in macro definitions that
operate on `uintptr_t`-aliased types.

Found in: MicroPython `py/mpconfig.h` (`MP_OBJ_WORD_MSBIT_HIGH` under
`MP_INT_TYPE_INTPTR` mode). The macro controlled `MP_SMALL_INT_BITS`,
`MP_SMALL_INT_MIN`, `MP_SMALL_INT_MAX`, and all argument parsing --
a single wrong constant broke the entire interpreter.

**AP55 is the narrow tip of AP68.** The full-suite MicroPython port
(934/934) showed that fixing the MSB constant is necessary but nowhere
near sufficient: *every* `sizeof(word_type) * CHAR_BIT` in the codebase —
shift guards, float→int classification, `to_bytes` sizing, hash range
tests, `struct`/`uctypes` encoder branch selection — computes 128 where it
means 64, with no diagnostic. See **AP68** for the systemic form, the
`MP_INT_BITS` value-width-macro fix, the capability-metadata byte-offset
corollary, and the measured evidence that retypedefing the word to
`int64_t` makes things strictly worse.

## AP50: Datum / Capability Binary-Expression Provenance

**Detect:** `-Wcheri-provenance` on `Datum & Datum`, `Datum | Datum`,
`Datum ^ Datum`, or any binary integer op between two capability-
typed operands.
**Fix:** cast each operand to `(uint64_t)` (or `(unsigned long long)`)
before the op, then cast back to `Datum`. **Critical pitfall:** casting
through `(uintptr_t)` is *wrong* — `uintptr_t` is itself a 16-byte
capability under purecap, so the warning persists. Use `(uint64_t)`,
`(unsigned long long)`, or `(ptraddr_t)`.
```c
Datum net = (Datum) ((uint64_t) addr & (uint64_t) mask);
```
Distinct from AP01 (single ptr-to-int): AP50 is binary ops *between
two capabilities*. Found in PostgreSQL `network.c` (CIDR mask),
CPython `Python/remote_debugging.c:130` (a remote-process address
calculation `uintptr_t + uintptr_t`), and APR `apr_hash.c` (hash
seed XOR of three `apr_uintptr_t`-typed pool/table/stack addresses
-- fix: cast each to `ptraddr_t` before XOR, since hash seeds need
only the address component).

**AP50 fires from compilation, not invocation.** A module that is
disabled at link time via `MODULE_*_STATE=disabled` may still be
compiled into a static archive; the warning fires anyway. CPython's
`_remote_debugging` module is never invoked at runtime but still
emits AP50 because the compiler sees the binary expression. Always
grep for AP50 candidates across the *full* source set, including
disabled modules.

**Qt quintptr AP50 case study (qtbase v6.11.1).** Qt defines
`quintptr = uintptr_t` on CHERI (a capability type). Multiple
subsystems store tagged pointers in `quintptr` fields and use bitwise
AND/OR to test or set flag bits: `QPropertyBindingData::d_ptr`
(BindingBit, DelayedNotificationBit), `QReadWriteLock::d_ptr` (state
flags), `QSemaphore` (count + flag mask), `QEventLoopLocker::p` (type
tag), `QResource` (page alignment). Fix: extract the address via
`__builtin_cheri_address_get()`, perform bitwise ops on `ptraddr_t`,
reconstruct via `__builtin_cheri_address_set()`. This is the same
pattern as PostgreSQL Datum but at a higher density -- ~15 sites across
6 subsystems in a single framework. **When porting a C++ framework
that uses a pointer-width integer type (`quintptr`, `uintptr_t`) as a
tagged-pointer storage type, grep for `& ~`, `| flag`, `& mask`
expressions on that type -- each one is an AP50 site.**

**jemalloc 5.4.0 — a REAL allocator correctness bug, not just a warning, and
the dominant operand was a `__int128` OR, not an `&`/`|` mask.**
`edata_cmp_summary_encode` packs an extent's serial number and base address
into one comparison key:
```c
/* WRONG: addr is a uintptr_t (a capability); the OR runs in capability
   arithmetic, and the capability operand DOMINATES, dropping sn<<64. */
return ((__int128)sn << 64) | addr;        /* addr: uintptr_t */
```
Because `addr` is capability-typed, the `|` is evaluated as a capability
operation and the high `sn << 64` bits are **silently discarded** (a probe
showed `hi64 == 0` where `5` was expected). Every extent's fit-summary then
compared equal on its serial number, so first-fit / exact-fit extent
selection picked the **wrong (non-oldest) extent** — a core allocator
correctness defect, surfaced not by the warning alone but by
`test/unit/eset` (`test_eset_insert_remove_fit`) failing against a native
same-ref oracle. **Fix:** cast the capability operand to `(uint64_t)` before
the OR (NOT `(uintptr_t)` — still a capability):
```c
return ((__int128)sn << 64) | (uint64_t)addr;
```
Lesson: the AP50 "cast each operand to `(uint64_t)`" rule applies to **any**
binary op that mixes an integer with a capability-typed operand — including a
wide `__int128` pack — and in an allocator the consequence is a wrong extent
chosen, not a compile artifact. Grep allocator comparison/summary encoders
that OR/ADD a serial number or flag into a `uintptr_t` address.

## AP57: C++ Overload Ambiguity with Capability-Typed Integers

**Detect:** C++ overload resolution error -- "call to ... is ambiguous"
when passing `quintptr` / `WId` / `unsigned __intcap` to overloaded
functions or constructors that accept both integer and pointer types.
**Signal:** compile error (not a warning).

**Anti-pattern:** On CHERI purecap, `quintptr` is `uintptr_t` which is
`unsigned __intcap` -- a capability-typed integer. C++ overload
resolution treats `unsigned __intcap` as neither a standard integer type
nor a standard pointer type. When a function has overloads for both
`int`/`long`/`qint64` and `void*`/`const void*`, the compiler cannot
pick an unambiguous conversion sequence from `unsigned __intcap`.

```cpp
// Qt's QDebug has operator<< for int, uint, qint64, quint64, void*, ...
// Qt's WId is quintptr (= unsigned __intcap on CHERI)
WId wid = window->winId();
qDebug() << Qt::hex << wid;     // ERROR: ambiguous overload
                                  // unsigned __intcap -> qint64? quint64? void*?

// Qt's QVariant has QVariant(int), QVariant(qint64), QVariant(const void*), ...
quintptr id = reinterpret_cast<quintptr>(widget);
tabBar->setTabData(idx, id);     // ERROR: ambiguous QVariant construction
```

**Fix:** Disambiguate with an explicit cast appropriate to the usage
context:

```cpp
// Debug output -- cast to void* (uses %p, CHERI-correct)
qDebug() << (const void *)wid;

// QVariant construction -- use QVariant::fromValue()
tabBar->setTabData(idx, QVariant::fromValue(id));

// Serialization -- narrow to qint64 (address-only, no round-trip)
serialize(static_cast<qint64>(reinterpret_cast<qintptr>(window)));
```

**Root cause:** `unsigned __intcap` is a CHERI-specific type that
carries capability metadata. The C++ standard's implicit conversion
sequences do not account for it, so the compiler sees equally-ranked
conversions to multiple overload candidates. This is **not** an AP01
(pointer-to-integer truncation) issue -- the `unsigned __intcap` is
the correct width. The problem is purely in the C++ type system's
overload ranking.

**Three sub-variants observed in Qt:**
1. **Debug output** (`QDebug << wid`): ambiguous between integer and
   pointer overloads. Fix: `(const void *)wid` or
   `__builtin_cheri_address_get(wid)` depending on desired output.
2. **Implicit construction** (`QVariant(quintptr_val)`): ambiguous
   among `QVariant(int)`, `QVariant(qint64)`, `QVariant(quint64)`.
   Fix: `QVariant::fromValue(val)` bypasses overload resolution.
3. **Streaming/serialization** (`QDataStream << qintptr_val`):
   ambiguous among stream operator overloads. Fix: cast to `qint64`
   when only the address value is needed (no pointer round-trip).

**General rule:** any C++ framework that offers overloaded
functions/operators accepting both integer types and pointer types will
hit this when passed `unsigned __intcap` / `intptr_t` values. Grep for
`operator<<`, constructors, and templated insert/emplace that accept
both `int`/`long` and `void*`. Fix by explicit cast to the intended
target type.

**Distinct from AP01** (pointer-to-integer truncation). AP01 is about
width mismatch and tag loss. AP57 is about C++ type system ambiguity
with a correctly-sized capability type that the overload resolution
rules cannot rank.

Found in: Qt Base v6.11.1 -- `QDebug << WId` (qwidget.cpp,
qwindow.cpp), `QVariant(quintptr)` (qvariant.cpp, qdockarealayout.cpp),
`QDataStream << qintptr` (qmainwindowlayout.cpp), `QSOCKS5_Q_DEBUG <<
qintptr` (qsocks5socketengine.cpp).

## AP59: `SIZEOF_VOID_P == 8 ? X : Y` Pad/Stride Ternary Under-Sizes a Struct with a Capability Member

**Detect:** grep for `SIZEOF_VOID_P == 8 ?` and any cache-line
pad / array-stride macro whose value is gated on an 8-byte-pointer
assumption.
**Signal:** *no compile-time warning and no CHERI `si_code`.* The
code compiles clean and the fault is a **runtime lock/state
corruption** ("stuck spinlock"-style hang, garbage lock word) that
looks nothing like a capability fault.

**Anti-pattern (PostgreSQL buffer manager).** `buf_internals.h`
defines the buffer-descriptor cache-line padding via a ternary that
assumes a pointer is 8 bytes:
```c
/* WRONG on purecap: SIZEOF_VOID_P == 16, so the ternary takes ": 1" */
#define BUFFERDESC_PAD_TO_SIZE  (SIZEOF_VOID_P == 8 ? 64 : 1)

typedef union BufferDescPadded {
    BufferDesc  bufferdesc;
    char        pad[BUFFERDESC_PAD_TO_SIZE];
} BufferDescPadded;
```
The ternary was written to select `64` (a cache-line) on the common
64-bit platform and `1` only on some hypothetical odd pointer size.
On purecap `SIZEOF_VOID_P == 16`, so the `: 1` branch is taken and the
pad collapses to **1 byte**. `BufferDescPadded` is a strided array;
each `BufferDesc` embeds a `content_lock` (an `LWLock`). With the
stride collapsed, every indexed lock lands at a mis-strided / garbage
address, so lock acquisition corrupts unrelated memory — presenting as
a stuck-spinlock hang deep in normal operation, with no CHERI fault at
all (the addresses are in-bounds of the whole array, just wrong).

**Fix:** compute the pad as a power-of-two that *covers*
`sizeof(struct)` for the actual (16-byte) pointer size, and use the
same value in every indexer:
```c
/* Pad to a power-of-two that covers the real struct size on purecap. */
#define BUFFERDESC_PAD_TO_SIZE  (sizeof(BufferDesc) <= 64 ? 64 : 128)
```
Keep the `StaticAssertDecl(sizeof(BufferDescPadded) == BUFFERDESC_PAD_TO_SIZE, ...)`
so a future size increase is caught at compile time rather than
becoming silent corruption again.

**General rule:** any pad / stride / alignment macro of the form
`SIZEOF_VOID_P == 8 ? big : small` (or that hard-codes `8` in a
"pad to cache line" computation) mis-selects the fallback branch on
CHERI purecap. Grep for `SIZEOF_VOID_P == 8 ?`, `sizeof(void*) == 8 ?`,
and any padding macro that enumerates pointer sizes. This is a
*layout* anti-pattern: distinct from AP04 (pointer stored in an
8-byte field) and AP42 (MAXALIGN padding) — here every field type is
correct, but the *inter-element stride* is wrong. Found in PostgreSQL
REL_18_4 `src/include/storage/buf_internals.h` (`BUFFERDESC_PAD_TO_SIZE`).

**PostgreSQL REL_18_4 CONFIRMED LANDMARK — the sharpest real-world
instance: `ac_cv_alignof_double=16`.** The full-pg_regress push found
that this port's *own* build-config workaround, carried since the boot
milestone purely to force `MAXIMUM_ALIGNOF = 16`, was the single largest
defect in the port — the dominant root cause of **~55 of 71** baseline
test failures.

It was, first, **unnecessary**: `configure` computes
`MAXIMUM_ALIGNOF = max(ALIGNOF_DOUBLE, ALIGNOF_LONG, ALIGNOF_PG_INT128_TYPE)`
and on Morello `alignof(__int128) == 16`, so `MAXIMUM_ALIGNOF` was
already 16 regardless.

It was, second, **actively wrong**: `ALIGNOF_DOUBLE` does double duty as
the `TYPALIGN_DOUBLE` **storage** alignment —
`att_align_nominal(off, 'd')` expands to `TYPEALIGN(ALIGNOF_DOUBLE, off)`
and every 8-byte fixed-width SQL type (`int8`, `float8`, `timestamp`,
`interval`, `pg_lsn`, `xid8`, …) is `typalign => 'd'`. Inflating it to 16
desynchronised on-disk **catalog tuple layout** from the C structs
`GETSTRUCT()` casts to, because the C compiler still aligns `int64`
struct members to 8. Field by field on `Form_pg_sequence`:

| field | C struct offset | tuple offset (`'d'` = 16) | what `GETSTRUCT` actually read |
|---|---|---|---|
| `seqrelid` | 0 | 0 | correct |
| `seqstart` | 8 | 16 | tuple padding → **0** |
| `seqincrement` | 16 | 32 | real `seqstart` |
| `seqmax` | 24 | 48 | tuple padding → **0** |
| `seqmin` | 32 | 64 | real `seqincrement` → **1** |

which reproduces `ERROR: MINVALUE (1) must be less than MAXVALUE (0)`
bit for bit. The signal is **a silent wrong answer** — no `si_code`, no
warning — which is exactly why it survived *both* the boot and the
multiuser milestones: those only ever ran `CREATE SEQUENCE`
(`init_params(isInit=true)`, which writes correct values), never
`ALTER SEQUENCE`, which re-reads them through `GETSTRUCT`. Upstream's
`configure.ac` documents the hazard verbatim ("*We require 'double' to
have the strictest alignment among the basic types … That could cause a
mismatch between the tuple layout and the C struct layout of a catalog
tuple*"); the port hit it from the *other* direction, by inflating
`ALIGNOF_DOUBLE` above the ABI's real value.

**The correct move is to derive `MAXIMUM_ALIGNOF` from `sizeof(void *)`**
(already probed by `configure`, so no new autoconf check is needed) and
leave `ALIGNOF_DOUBLE` at its true purecap ABI value of 8. What genuinely
demands a 16-byte MAXALIGN is that palloc'd memory and C structs hold
16-byte **capabilities**, not that `double` is wide. `MAXIMUM_ALIGNOF >
ALIGNOF_DOUBLE` is safe because MAXALIGN is only ever an *upper bound*
(allocator and tuple-start alignment), never a `TYPALIGN_*` value — but
breaking that equality is precisely what opens **AP66**, so the two
patterns must be fixed together.

**General lesson beyond PostgreSQL: a port's own accumulated
build-config workarounds deserve periodic re-audit.** An
`ac_cv_*`/`-D` override added early to get *something* to build becomes
load-bearing scaffolding that nobody re-examines. Here one such override
was, several milestones later, the port's single largest source of wrong
answers. Re-derive each override from first principles once the port
reaches a broader test scope, and ask specifically whether the value has
a **second, unrelated consumer** (as `ALIGNOF_DOUBLE` does).

**nginx 1.30.2 CONFIRMED instance — a preprocessor `#if` guard, not a
ternary, and the silent payload is a mis-written integer accumulator.**
The HPACK Huffman encoder (`src/http/ngx_http_huff_encode.c`) selected its
8-byte accumulator-write macro with a pointer-size preprocessor guard:
```c
/* WRONG on purecap: NGX_PTR_SIZE == 16, so the #else 4-byte path is taken */
#if (NGX_PTR_SIZE == 8)
    *(uint64_t *) dst = /* write the whole 64-bit accumulator */ ;
#else
    *(uint32_t *) dst = htonl(/* only the HIGH 32 bits */) ;
#endif
```
`NGX_PTR_SIZE` is the width of a pointer, used here as a proxy for
`sizeof(ngx_uint_t) == 8`. On purecap `NGX_PTR_SIZE == 16` **but
`ngx_uint_t` stays an 8-byte `unsigned long`** — the two widths decoupled.
The `#else` branch wrote only 4 of the accumulator's 8 bytes, so **every
HPACK-Huffman-encoded response header was silently corrupted** (garbled
header values, no `si_code`, no warning — it passed both the strace fault
gate and the text-diff gate; it surfaced only once the smoke gate was
expanded to exercise HTTP/2). The fix adds purecap to the 8-byte path:
```c
#if (NGX_PTR_SIZE == 8) || defined(__CHERI_PURE_CAPABILITY__)
```
One line cleared ~23 h2/grpc/proxy_h2 test files. **The general rule
generalizes from the ternary to any `#if` that uses a pointer-size token
(`NGX_PTR_SIZE`, `SIZEOF_VOID_P`, `__SIZEOF_POINTER__`) as a stand-in for
an integer or value width.** On every conventional target
`sizeof(void*) == sizeof(long) == sizeof(the int type)`, so the proxy is
invisible; CHERI decouples pointer width from integer width and exposes
it. Grep pointer-size `#if`/ternary guards and ask *what the selected code
path actually depends on* — if it is an integer width, not a pointer
width, the guard is testing the wrong thing. Related: AP73 (`uintptr_t`
byte-packing above the 64-bit word), AP68 / AP55 (pointer-width integer
typedef, storage width ≠ value width).

Related: **AP66** (the other half of this split — every *layout* site
that still says `MAXALIGN` once the equality is broken), AP42 (MAXALIGN
struct padding), AP04.

**Cache-line constant that sizes a hashtable's capacity (OpenSSL 3.6.2
`crypto/hashtable/hashtable.c`).** The same pad/stride-by-pointer-width
family, but here the wrong constant silently **halves a table's
capacity** instead of a pad. OpenSSL's lockless hashtable packs entries
into "neighborhoods" sized to a cache line:
`NEIGHBORHOOD_LEN = CACHE_LINE_BYTES / sizeof(hashtable entry)`. On a
conventional target an entry is 16 bytes and `CACHE_LINE_BYTES` is 64, so
`NEIGHBORHOOD_LEN = 4`. Under purecap the entry embeds a 16-byte
capability, doubling its size (32 vs 16), so `NEIGHBORHOOD_LEN` drops
**4 → 2**. For a *lockless, non-growing* preset that halves the usable
capacity, and the lockless stress test overflowed at exactly 2^21 slots.
There is no warning and no `si_code` — it presents as an insert failure
only once the table fills.
```c
/* The capacity is keyed off the cache-line constant, not the entry size,
   so a doubled (capability-bearing) entry silently halves NEIGHBORHOOD_LEN. */
# if defined(__CHERI_PURE_CAPABILITY__)
#  define CACHE_LINE_BYTES 128   /* 2x: a 16-byte-cap entry is 2x wide */
# else
#  define CACHE_LINE_BYTES 64
# endif
```
Bumping `CACHE_LINE_BYTES` to 128 under purecap restores
`NEIGHBORHOOD_LEN` to 4 and the lockless table to full capacity;
`02-test_lhash.t` passes. This is a **root-cause capacity fix, not a test
change** — the glibc same-ref oracle passed because its entry is 16 bytes.
Grep any `CACHE_LINE`/neighborhood/bucket-span constant that a
capacity or stride is divided out of, not only explicit
`SIZEOF_VOID_P == 8 ?` ternaries: when a capability doubles the element,
a fixed cache-line divisor halves whatever is derived from it.

**jemalloc 5.4.0 — the DOMINANT pattern for allocators, in its most
dangerous "pre-main() init hang" form.** A memory allocator derives nearly
everything from its pointer-size macro (`LG_SIZEOF_PTR`), and under purecap
that macro is `4` (a 16-byte capability) while the address space is still
48-bit and `size_t` is still 8 bytes. jemalloc uses `LG_SIZEOF_PTR` as a
proxy for the 8-byte `size_t` / 48-bit VA width in **many** places, every one
of them **silent** (no warning, no `si_code`):

| Site | What breaks when `LG_SIZEOF_PTR==4` is misread as the value width |
|------|-------------------------------------------------------------------|
| `SC_PTR_BITS` / `SC_LARGE_MAXCLASS` (`sc.h`, `sc.c`) | `ptr_bits` becomes 128, so the size-class construction loop runs toward `2**126` — a **whole-allocator INIT HANG before `main()`** |
| `ffs_zu` / `fls_zu` (`bit_util.h`) | `#error "No implementation for size_t ffs()"` — the size_t ops are keyed on pointer width |
| `prng_state_next_zu`, `prng_lg_range_zu` (`prng.h`) | 128-bit shift `*state >> (128 - lg_range)` on a 64-bit `size_t` = undefined behaviour (non-deterministic output) |
| `JEMALLOC_ATOMIC_U64` gate (`atomic.h`) | native 64-bit atomics disabled because the "has 64-bit" check was `LG_SIZEOF_PTR==3` |
| test-loop strides `size += (alignment >> (LG_SIZEOF_PTR-1)) - 1` | the step underflows to **0** for `alignment==8` → a 99%-CPU **test hang** (five integration test files) |
| 64-bit-OOM-constant `#if LG_SIZEOF_PTR==3` selectors | purecap wrongly takes the 32-bit branch (2 GB) → `test_oom` fails to OOM on a 64-bit-VA machine |

**The hang symptoms are the signature to recognize.** A size-class table built
with `ptr_bits==128` never terminates its construction loop, so the allocator
hangs *during static init, before your program's first line runs*; a test-loop
stride that underflows to 0 pegs a core at 99% CPU forever. Neither looks like
a capability fault — there is no crash to catch.

**Fix:** introduce a **value-width** quantity distinct from the pointer
*storage* width, and key every `#if`/branch on the 8-byte-integer case under
purecap. In library headers that is the config-generated `LG_SIZEOF_PTR==4`
routed to the existing 64-bit-`size_t` branch (give it the same arm as
`==3`); in `sc.c`, pass the literal `3` (not `LG_SIZEOF_PTR`) to
`size_classes()` so `ptr_bits==64`. In the test tree, add a dedicated
`TEST_LG_SIZEOF_WORD` (`==3` under purecap, else `LG_SIZEOF_PTR`) — the
`size_t`/word width — and step/branch on *it*, reproducing the exact
non-purecap iteration pattern with no scope reduction. This is the AP68
"value-width macro distinct from storage width" prescription applied across an
allocator. **CRITICAL build-system corollary:** key these guards on the
**config macro** (`LG_SIZEOF_PTR`), never on `__CHERI_PURE_CAPABILITY__` — an
autotools `-MM` dependency pass runs clang *without* the purecap target flags,
so the CHERI predefine is undefined there and a `#error` guard keyed on it
fires spuriously and fails the build (see the Build System Tips in the
overview). Found in: jemalloc 5.4.0 — `sc.h`/`sc.c` (`SC_LARGE_MAXCLASS`,
`ptr_bits`), `bit_util.h` (`ffs_zu`/`fls_zu`), `prng.h`, `atomic.h`
(`JEMALLOC_ATOMIC_U64`), and the `test/integration/{aligned_alloc,mallocx,
smallocx,posix_memalign,sdallocx}` stride/OOM selectors.

**SQLite 3.53.2 manifestation — a hand-rolled `printf` picks a `va_arg` width from a
pointer-size ternary, and the wrong width desyncs the ENTIRE vararg cursor.** `src/printf.c`'s
`etPOINTER` case fetches the `%p` argument through a width selector:
```c
/* WRONG on purecap: sizeof(char*) == 16, matches NEITHER arm → flag_long == 0 */
flag_long = sizeof(char*)==sizeof(i64) ? 2 : sizeof(char*)==sizeof(long) ? 1 : 0;
...
longvalue = va_arg(ap, unsigned int);   /* flag_long==0 path: consumes only 4 bytes */
```
On purecap `sizeof(char*)==16` while `sizeof(i64)==sizeof(long)==8`, so the ternary falls
through to `0` and a **16-byte capability argument is consumed as a 4-byte `unsigned int`**.
This is doubly bad: the pointer value is wrong *and* the vararg cursor advances by the wrong
amount, so **every subsequent conversion in the same format string reads from the wrong
offset** — corruption far from the `%p`, with no CHERI `si_code` (it is a value/ABI bug, not a
capability fault). This is the AP59 pattern (pointer size misused to select a width) in a
`va_arg` consumer, and it overlaps AP07 (pointer formatting). Fix: a purecap `etPOINTER`
branch that fetches the argument as a pointer, e.g. `va_arg(ap, void*)`, guarded by
`__CHERI_PURE_CAPABILITY__`:
```c
#ifdef __CHERI_PURE_CAPABILITY__
  longvalue = (u64)(uintptr_t)va_arg(ap, void*);   /* consume the full 16-byte capability */
#else
  ... /* original width-ternary path */
#endif
```
**General rule for varargs:** never derive a `va_arg` *type* from a `sizeof(ptr)==N` test —
read a pointer argument with a pointer type. The failure is invisible at compile time and
cascades across the whole format string.

**Apache httpd 2.4.67 CONFIRMED instance — a `switch(sizeof)` type-pun that
matches NEITHER case on purecap.** APR's custom printf (`srclib/apr/strings/apr_snprintf.c`)
formats a thread id for the CHERI-extended `%pT` / `%pt` conversions through
`conv_os_thread_t` (:486) and `conv_os_thread_t_hex` (:666). Each punned the
`apr_os_thread_t` (= `pthread_t`) through a `u64`/`u32` union and then selected a
branch with `switch (sizeof(tid_value))`:
```c
/* WRONG on purecap: sizeof(pthread_t) == 16 matches neither case */
switch (sizeof(tid)) {
    case sizeof(apr_int32_t): u.u32 = ...; break;   /* 4 */
    case sizeof(apr_int64_t): u.u64 = ...; break;   /* 8 */
    /* no case for 16 → the union is left zero */
}
```
On purecap `sizeof(pthread_t) == 16`, so **neither** case ran, the union stayed
zero, and `%pT`/`%pt` silently printed **0**. This is the pure AP59 shape — a
pointer-width value used as a proxy for an integer width — and it **compiles
clean with no CHERI `si_code`**: a correctness bug a strace fault gate can never
catch (only the native same-ref oracle / reading the output does). Fix: under
`__CHERI_PURE_CAPABILITY__`, extract the thread-id address explicitly
(`(apr_uint64_t)(ptraddr_t)*tid`), mirroring the baseline `%p` fix. **Note the
baseline port had already fixed `%p` (AP01) but missed `%pT`/`%pt`** — when one
pointer formatter in a custom printf is patched, audit *every* sibling
conversion in the same file for the same `sizeof`/union assumption.

## AP66: MAXALIGN Serves Two Unrelated Jobs, and CHERI Splits Them

**Detect:** audit **every** `MAXALIGN` (or equivalent "align to the
strictest type") use for *which job it is doing*:
- **allocator / C-struct / shared-memory** alignment — genuinely must
  cover a 16-byte capability on purecap;
- **tuple and page LAYOUT** alignment — needs only cover the widest
  **stored datum** (`ALIGNOF_DOUBLE` = 8). *Nothing in an on-disk
  tuple's attribute data area is ever a capability.*

Upstream code may legitimately conflate the two because its `configure`
**requires** `MAXIMUM_ALIGNOF == ALIGNOF_DOUBLE`. A purecap port
necessarily breaks that equality (see the AP59 `ac_cv_alignof_double`
landmark), and from that moment every layout site still saying `MAXALIGN`
silently **over-aligns**.

**Signal: none.** No `si_code`, no compiler warning, no wrong answer.
The only symptoms are up to **73% on-disk index bloat** and ~7% heap
bloat, which surface *indirectly* as changed query plans (page counts
feed the planner's `estimate_rel_size` density) and as shrunken hard
size limits.

**Diagnosis — this is the transferable part.** The defect is effectively
undiagnosable from the port alone. What cracked it:

1. **Build a non-CHERI reference build of the same source ref and run it
   through the identical test harness.** For PostgreSQL REL_18_4:
   a `git worktree` at the pinned ref, native `gcc`,
   `MAXIMUM_ALIGNOF = ALIGNOF_DOUBLE = 8`, same container, same
   per-test harness → **231/231**. That single measurement retired
   "probably environmental / probably locale / probably musl" as an
   explanation for anything.
2. **Compare per-relation page counts, not test names.** The giveaway is
   a relation whose page count grows while a **deduplicated** index on
   the same table does *not*:

   | relation | reference (MAXALIGN 8) | purecap (MAXALIGN 16) |
   |---|---|---|
   | `tenk1` (heap) | 345 | 371 (+7.5%) |
   | `tenk1_thous_tenthous` (btree, unique keys) | 30 | **52 (+73%)** |
   | `tenk1_hundred` (btree, deduplicated) | 11 | 11 (**unchanged**) |

   Deduplication amortises the per-tuple header away, so an unchanged
   deduplicated index pins the cost to the **header**, not the keys.
3. **Prove causation instead of inferring it.** Bloat the *reference*
   build's relations to the purecap page counts (`fillfactor` +
   `VACUUM FULL` / `REINDEX`, no CHERI involved) and re-run the failing
   query: it reproduced the port's "wrong" plan **byte for byte,
   including the identical cost estimate `249.40..249.41`**. That
   converts "the planner wobbled" into "the planner is correct for the
   relation sizes it was given, and the sizes are wrong."

**Anti-pattern (PostgreSQL REL_18_4).** Layout sites still on
`MAXALIGN` after the equality broke:

| site | purecap | correct | consequence |
|---|---|---|---|
| `t_hoff = MAXALIGN(offsetof(HeapTupleHeaderData, t_bits))` | 32 | 24 | every heap tuple +8 bytes |
| `IndexInfoFindDataOffset() = MAXALIGN(sizeof(IndexTupleData))` | 16 | 8 | every index tuple +8 bytes |
| `GISTMaxIndexKeySize` (→ tsvector `siglen` max) | 2016 | 2024 | a hard limit shrinks |

`tenk1` carries 244 bytes of attribute data: `MAXALIGN16(32+244) = 288`
vs `MAXALIGN16(24+244) = 272` → 27 vs 29 tuples/page → 371 vs 345 pages,
matching the measurement exactly.

**Fix:** introduce a **distinct layout-alignment macro** and keep
`MAXALIGN` for allocation:
```c
/* c.h — allocator alignment must hold a capability; on-disk tuple/page
 * LAYOUT alignment need only hold the widest stored datum. */
#ifdef __CHERI_PURE_CAPABILITY__
#define TUPLE_ALIGNOF   ALIGNOF_DOUBLE          /* 8 */
#else
#define TUPLE_ALIGNOF   MAXIMUM_ALIGNOF         /* textually MAXALIGN elsewhere */
#endif
#define TUPALIGN(LEN)   TYPEALIGN(TUPLE_ALIGNOF, (LEN))
```
Then convert the layout sites (`t_hoff`, `IndexInfoFindDataOffset`,
`MaxHeapTupleSize`, `MinHeapTupleSize`, `MaxHeapTuplesPerPage`,
`MaxIndexTuplesPerPage`, `GISTMaxIndexTupleSize`, `GISTMaxIndexKeySize`)
— **and, critically, everything DERIVED from tuple layout**, not just
the layout sites themselves:
- planner density estimates: `HEAP_OVERHEAD_BYTES_PER_TUPLE`,
  `estimate_rel_size` (`plancat.c`), `relation_byte_size` /
  whole-row width (`costsize.c`), hashed-subplan and hash-entry sizing
  (`subselect.c`, `pathnode.c`, `nodeHash.c`, `nodeAgg.c`);
- TOAST thresholds: `MaximumBytesPerTuple` / `TOAST_MAX_CHUNK_SIZE`;
- per-tuple overhead constants in the access methods
  (`nbtsplitloc.c`, `hashpage.c`, `gistbuild.c`).

Missing the derived set leaves *plan-shape* failures behind even after
the on-disk layout is right: `join` and `insert_conflict` failed purely
because `HEAP_OVERHEAD_BYTES_PER_TUPLE` was 36 instead of 28, giving
~10% fewer estimated rows for every statistics-less table.

**CRITICAL CAVEAT — where a naive fix goes wrong.**
Accept-thresholds that encode "*N items fit on a page*" must use
whatever alignment page items **actually** get. Moving `BTMaxItemSize`
to the narrower alignment while `PageAddItemExtended()` still
`MAXALIGN`s the item made an `INSERT` succeed whose mandatory pivot high
key then could not be built:
```
leaf index tuple = 8 + 4 + 2690 = 2702 -> page item MAXALIGN(2702) = 2704 <= 2704  ACCEPTED
pivot high key   = MAXALIGN(2702) + MAXALIGN(sizeof(ItemPointerData))
                 = 2704 + 16 = 2720   -> 2720 > 2712  REJECTED (_bt_truncate)
3 * 2720 + MAXALIGN(24+12) + MAXALIGN(16) = 8224 > BLCKSZ 8192
```
That trades a *rejected INSERT* for an *unbuildable index* — strictly
worse, a shipped functional bug rather than a loud up-front refusal. So
`BTMaxItemSize`/`BTMaxItemSizeNoHeapTid` were deliberately **restored**
to `MAXALIGN`, and coherence re-checked (an accepted leaf ≤ 2688 yields a
pivot ≤ 2704 = `BTMaxItemSizeNoHeapTid`, and 3×2704 + 48 + 16 = 8176 ≤
8192). `GISTMaxIndexKeySize` was checked for the same hazard and does
*not* have it (4 × 2032 + 24 + 16 = 8168 ≤ 8192), so it stays on the
narrow alignment.

Lifting the page-item alignment itself needs ~90 item-size sites across
`bufpage.{c,h}` and 6 access methods (nbtree, brin, gin, spgist, gist,
hash/heap) to move in the **same** commit, while ~65 adjacent
WAL/SLRU/twophase/`rmgrdesc` sites must **NOT** move — and a single
misclassification is *silent on-disk corruption* rather than a loud
failure. Treat it as its own change, with the non-CHERI reference build
as the oracle.

**Also deliberately NOT moved (each for a reason worth copying):**
- `MINIMAL_TUPLE_OFFSET` stays on `MAXIMUM_ALIGNOF`: on purecap it
  evaluates to **0**, which makes the heap↔minimal conversion offset a
  multiple of *any* attribute alignment. Setting it to 8 would make a
  16-byte-aligned attribute unsatisfiable in both forms at once
  (`hoff` and `hoff + 8` cannot both be multiples of 16).
- `PageAddItemExtended()`'s `MAXALIGN(size)` stays — page items remain
  capability-aligned (conservative, and the prerequisite for the caveat
  above).
- `nodeHash.c`'s `MAXALIGN(HJTUPLE_OVERHEAD + t_len)` chunk offsets stay:
  those are real *allocation* offsets and `HashJoinTupleData` holds a
  pointer.

**Guard:** `__CHERI_PURE_CAPABILITY__`, or more precisely
`MAXIMUM_ALIGNOF > ALIGNOF_DOUBLE` — the condition that the upstream
equality has been broken.

**Relationship to AP59:** AP59 is an alignment assumption collapsing a
layout (`SIZEOF_VOID_P == 8` pads/strides; the `ac_cv_alignof_double=16`
landmark). AP66 is its mirror image: once the port *correctly* breaks the
`MAXALIGN == ALIGNOF_DOUBLE` equality, every layout site that still uses
the allocator's macro over-aligns. Fixing AP59's `ALIGNOF_DOUBLE`
landmark **creates** AP66 — plan for both in one change. Also see AP42
(MAXALIGN struct padding), which is about the *padding* consequence of
the same macro.

Found in: PostgreSQL REL_18_4 full-pg_regress port —
`src/include/c.h` (`TUPLE_ALIGNOF`/`TUPALIGN`), `heaptuple.c`,
`heaptoast.c`, `expandedrecord.c`, `itup.h`, `htup_details.h`,
`nbtree.h`, `gist_private.h`, `plancat.c`, `costsize.c`, `subselect.c`,
`pathnode.c`, `nodeHash.c`, `nodeAgg.c`, `nbtsplitloc.c`, `hashpage.c`,
`gistbuild.c` (commits `81027caeb90`, `f7e74506878`, `fb6e522a59f`).

## AP68: Capability-Typed `intptr_t` as the Fundamental Integer Type — Storage Width != Value Width

**Detect:** grep every `sizeof(<int typedef>) * 8` /
`sizeof(T) * BITS_PER_BYTE`, and every `sizeof(T) == 8` branch test, where
`T` is the project's pointer-width integer typedef (`mp_int_t`, `Datum`,
`VALUE`, `my_uint_t`). Audit **every** width-derived constant, not just the
MSB one.
**Signal:** **none.** It compiles clean, emits no warning, and produces no
`si_code`. Every affected site silently computes **128 where 64 is meant**.

This is the **systemic** form of **AP55** (which is only the MSB-constant
tip of it) and the runtime consequence of **AP39** (the project correctly
typedefs its word as `intptr_t` because it must hold a pointer).

**Anti-pattern:** a project adopts `intptr_t`/`uintptr_t` as its
fundamental integer type — correct, since the type must be able to hold a
pointer — and then uses `sizeof(that) * CHAR_BIT` everywhere it means *how
many value bits does my integer have*. On Morello that typedef is
`__intcap`: **16 bytes of storage carrying only 64 bits of value.** The two
questions have silently diverged and `sizeof()` now answers the wrong one.

```c
/* MicroPython, REPR_A: mp_int_t is intptr_t is __intcap on Morello */
typedef intptr_t  mp_int_t;      /* sizeof == 16, value bits == 64 */
typedef uintptr_t mp_uint_t;

/* WRONG — all of these mean "value bits", all evaluate to 128 */
if (rhs_val >= (mp_int_t)(sizeof(lhs_val) * MP_BITS_PER_BYTE)) { ... }
#define MPZ_NUM_DIG_FOR_INT ((sizeof(mp_int_t) * 8 + MPZ_DIG_SIZE - 1) / MPZ_DIG_SIZE)
if (sizeof(mp_int_t) == 8) { /* dead on purecap: sizeof is 16 */ }
if (MP_BYTES_PER_OBJ_WORD == 8) { /* dead: the object word is 16 */ }
```

Observed damage in the MicroPython port — 8 sites across 6 files, ~25 test
failures, **no diagnostic of any kind**:

| Site | Computes | Observable wrong answer |
|------|----------|-------------------------|
| LSHIFT overflow guard (`py/runtime.c`) | 128 not 64 | `1 << 66` == `4` (never promotes to big int) |
| RSHIFT clamp (`py/runtime.c`) | clamps to 127 | `1 >> 64` == `1` |
| `mp_classify_fp_as_int` (`py/objint.c`) | accepts to 2^125 | `int(2.0**66)` == `-1`, `int(1e25)` == `-1` |
| `int.to_bytes` sizing (`py/objint.c`) | 8 too large | `(10).to_bytes(8,"little")` raises `OverflowError` |
| `mp_float_hash` (`py/objfloat.c`) | 128 not 64 | undefined shift branch |
| `set_aligned` (`extmod/moductypes.c`) | `sizeof(T)==8` false | wrong uctypes value-encoding branch |
| double-pack branch (`py/binary.c`) | `OBJ_WORD==8` false | `struct` takes the 32-bit split path |
| big-int digit buffers (`py/mpz.h`) | 2x oversized | benign |

**Fix:** introduce an explicit **VALUE-width** macro, distinct from storage
width, and route every width-derived site through it. Reserve `sizeof()`
for genuine storage questions.

```c
/* py/mpconfig.h */
#if defined(__CHERI_PURE_CAPABILITY__) && (MP_INT_TYPE == MP_INT_TYPE_INTPTR)
#define MP_INT_BITS            (64)          /* VALUE bits, not storage bits */
#else
#define MP_INT_BITS            (sizeof(mp_int_t) * MP_BITS_PER_BYTE)
#endif
#define MP_BYTES_PER_INT_VALUE (MP_INT_BITS / MP_BITS_PER_BYTE)
```

The macro expands to exactly the original expression on every non-CHERI
target, so the patch is a bit-for-bit no-op off Morello. Consumers become
`if (rhs_val >= (mp_int_t)MP_INT_BITS)`, `if (MP_INT_BITS == 64)`,
`if (MP_BYTES_PER_INT_VALUE == 8)`, and so on.

**Do NOT change the object-word macro.** `MP_BYTES_PER_OBJ_WORD` must stay
`sizeof(mp_uint_t)` = 16 to match `sizeof(mp_obj_t)`; that identity is what
the GC block size, GC scan stride, and object-slot arrays depend on.
Breaking it was measured to produce `SIGBUS BUS_ADRALN`.

**Corollary hazard — metadata bytes, not sign-extension bytes.** Once the
width sites are fixed, byte-offset arithmetic over the word's *storage*
becomes reachable and is wrong:

```c
/* WRONG on purecap: sizeof(mp_uint_t) is 16, so this indexes the
   capability's bounds/perms/otype metadata, not sign-extension bytes */
memcpy(dest, (byte *)&val + sizeof(mp_uint_t) - val_sz, val_sz);

/* RIGHT: copy to a value-width local and index that */
uint64_t v = (uint64_t)val;              /* int->int conversion, no cap misuse */
memcpy(dest, (byte *)&v + sizeof(v) - val_sz, val_sz);
```

This was latent only because callers clamped `val_sz` to <= 8 — exactly the
hazard that detonates once `to_bytes` sizing is corrected.

### The tempting "just make it `int64_t`" fix is WRONG — measured, not assumed

MicroPython has an upstream-supported flag, `MP_INT_TYPE=MP_INT_TYPE_INT64`,
that is `#if !defined()`-guarded, so `-DMP_INT_TYPE=1` selects an
`int64_t`/`uint64_t` word with **no source edit at all**. It looks like a
free one-flag root fix that would also erase all 98 `-Wcheri-provenance`
warnings. It was built and run. It is a trap:

- The 98 `-Wcheri-provenance` warnings become **208
  `-Wcheri-capability-misuse`** — a strictly worse class. All 208 are the
  *encode* direction, a fan-out of just three header macros
  (`MP_OBJ_NEW_SMALL_INT` / `_QSTR` / `_IMMEDIATE_OBJ`); all seven *decode*
  sites are warning-free.
- **Fatal:** `MP_BYTES_PER_OBJ_WORD` is `sizeof(mp_uint_t)`, and the
  interpreter then assumes `mp_obj_t` has that same width (its own comment:
  "Number of bytes in an object word: mp_obj_t, mp_uint_t, mp_uint_t").
  INT64 collapses the object word to 8 while `mp_obj_t` stays a 16-byte
  capability, so GC block size, GC scan stride and object slot arrays get
  8-byte sizing while holding capabilities. `print(2.5)` dies with
  **SIGBUS BUS_ADRALN** at an 8-mod-16 address. Suite: **567 passed / 341
  failed**, against 878/55 for the capability-typed baseline.
- The obvious mitigation — untagged `__builtin_cheri_address_set()`
  encoders — **does not compile**. `MP_ROM_QSTR` / `MP_ROM_INT` alias those
  encoders and appear in ~1600 **static initialisers**, where
  `address_set` is not a constant expression. That holds for *any* base, so
  DDC does not rescue it either (and DDC is AP15 regardless).

**Generalisable rule: in a tagged-pointer interpreter on CHERI, the
fundamental integer type must stay capability-typed** for the object-word
identity and the small-int tag encoding to hold. The resulting
`-Wcheri-provenance` warnings are **inherent, not sloppiness** — record
that prominently in the port's own docs so a future porter does not "fix"
them by retypedefing the word.

Useful side finding from the same experiment: MicroPython never
dereferences before tag-checking (`py/obj.c` `mp_obj_get_type` gates
`MP_OBJ_TO_PTR` behind `mp_obj_is_obj`), so the untagged encoding was
*semantically* sound — it simply cannot be written in a static initialiser.

**Distinct from AP55** (a single MSB bit-position constant), **AP32**
(`uintptr_t` used as a *storage* width for bitmaps — fixed by a
`uint64_t` typedef) and **AP59** (`SIZEOF_VOID_P == 8 ? X : Y` pad/stride
ternaries). AP68 is the whole-codebase sweep: *every* place the project
asked `sizeof()` a value-width question.

**Guard:** `__CHERI_PURE_CAPABILITY__`.

Found in: MicroPython v1.29.0-preview unix port (`af38ee165f`) —
`py/mpconfig.h` (`MP_INT_BITS`, `MP_BYTES_PER_INT_VALUE`), `py/runtime.c`,
`py/objint.c`, `py/objfloat.c`, `py/mpz.h`, `py/binary.c`,
`extmod/moductypes.c`.

**Allocator manifestation (jemalloc 5.4.0).** The same value-width-vs-storage
-width split is the DOMINANT pattern when porting a memory allocator, because
an allocator derives size classes, bit-util helpers, PRNG widths and test
strides from its pointer-size macro (`LG_SIZEOF_PTR==4` under purecap). The
AP68 fix — a dedicated value-width macro (`TEST_LG_SIZEOF_WORD` == the 8-byte
`size_t` width, distinct from the 16-byte pointer storage width) routed
through every width-derived site — is exactly what resolves it, and one of
its symptoms is a *pre-`main()` size-class-construction hang* rather than a
wrong value. See the jemalloc case study under AP59 for the full site
inventory and the init-hang / test-stride-hang signatures.

## AP73: `uintptr_t` Byte-Packing Accumulator Drops Bytes Above the 64-Bit Word

**Signal:** none — silent data loss. Compiles clean, no CHERI warning, no
`si_code`. Bytes at index 8 and above simply vanish from the round-trip.
**Detect:** grep short-buffer / small-string optimizations that pack a few
bytes *into* a `uintptr_t` scalar via `<<=` / `>>=` and unpack them later
(`op->data <<= 8; op->data |= *p;`). Under purecap `uintptr_t` is a 128-bit
capability, but only its low 64 address bits survive integer arithmetic — the
upper 64 bits are the tag/bounds/perms metadata, not a usable second word.

nginx's access-log module optimizes a short literal by packing its bytes into
the `uintptr_t data` field of a log op, then unpacking at write time. On a
conventional 64-bit target this quietly holds up to 8 bytes; the code path is
gated at `len <= sizeof(uintptr_t)` = 16 on CHERI, so a 9–16-byte literal is
*accepted* into the inline path but only its first 8 bytes round-trip.

**Anti-pattern (nginx `ngx_http_log_module.c`):**
```c
if (len <= sizeof(uintptr_t)) {          /* 16 on CHERI — too permissive */
    data = 0;
    while (len--) { data <<= 8; data |= *src++; }   /* byte 8+ lost */
    op->data = data;                     /* only low 64 bits are reliable */
}
```
A 10-byte literal `"long line "` came back as `"long lin "` (byte 8 dropped) —
caught only by diffing against a native, same-ref build (see AP66 / the
debugging chapter's oracle technique).

**Fix:** Cap the inline byte-pack path at the true machine word,
`sizeof(uint64_t)`, under purecap; anything longer takes the ordinary
pointer-copy path:
```c
#if defined(__CHERI_PURE_CAPABILITY__)
    if (len <= sizeof(uint64_t)) {       /* 8, the reliable packed width */
#else
    if (len <= sizeof(uintptr_t)) {
#endif
```

Never treat `uintptr_t` as a ≥9-byte packed register. Related to AP32
(`uintptr_t` as a *bitmap* storage width) and AP55 (a single MSB
bit-position constant) — same root fact (a 128-bit `uintptr_t`), different
manifestation: here it is a byte-shift accumulator whose usable width is 8,
not `sizeof(uintptr_t)`. See AP68 for the whole-codebase form.

**Guard:** `__CHERI_PURE_CAPABILITY__`.

Found in: nginx 1.30.2 `src/http/modules/ngx_http_log_module.c` (access-log
short-copy literal optimization), via `access_log.t`.

## AP74: Array Sized by `sizeof(T*)` but Storing / Indexing `sizeof(T)`-Wide Values

**Signal:** none — silent corruption of multi-element data. No `si_code`, no
warning. The element stride (16) no longer matches the index stride (8), so
every element past the first reads from the wrong offset.
**Detect:** grep array allocations sized `sizeof(TYPE *)` whose elements are
actually written and read as `TYPE` (not `TYPE *`) — e.g. a `size_t` working
array initialised with `sizeof(size_t *)`. This is a latent upstream typo,
benign on every conventional target because `sizeof(T*) == sizeof(T)` there;
CHERI's 16-byte pointer is what splits them apart.

**Anti-pattern (nginx SSI `ngx_http_ssi_evaluate_string`):**
```c
/* elements are size_t, but the array is sized for size_t* (16 on CHERI) */
if (ngx_array_init(&lengths, r->pool, 8, sizeof(size_t *)) != NGX_OK) { … }
…
len = ngx_array_push(&lengths);   /* strides by 16 */
*len = value.len;                 /* but indexed later as size_t (8) */
```
On CHERI the push allocates 16-byte slots while the consumer walks them as
8-byte `size_t`, so a multi-part `$var` + literal SSI expansion reads
interleaved garbage. It surfaced across `ssi_if.t`,
`subrequest_output_buffer_size.t`, and `proxy_keepalive.t` (inmemory
`#include virtual` + `#echo`).

**Fix:** Size the element by the type actually *stored*:
```c
ngx_array_init(&lengths, r->pool, 8, sizeof(size_t));
```

The stray `*` is a real upstream bug — CHERI is only the detector. The
general rule: an array's element size must be `sizeof(<what you store>)`, and
a pointer-level `sizeof` mismatch is invisible until `sizeof(void*)` diverges
from the stored scalar's size. Distinct from AP59 (a `SIZEOF_VOID_P == 8 ?
X : Y` pad/stride *ternary*): AP74 is a plain `sizeof(T*)`-vs-`sizeof(T)`
element-size typo.

**Guard:** `__CHERI_PURE_CAPABILITY__` (the fix is correct unconditionally; a
guard is only needed if upstream compatibility on the buggy path must be
preserved).

Found in: nginx 1.30.2 `src/http/modules/ngx_http_ssi_filter_module.c`
(`ngx_http_ssi_evaluate_string` `lengths` array).

## AP78: Pointer-Carrying `unsigned long` Argument in an ioctl-Style Handler Interface

**Signal:** CHERITAG (`si_code=0xa`) in the *handler*, when it dereferences
`*(T *)arg`. The caller's `(unsigned long)ptr` cast drops the tag, and the
cast is the only place a warning can appear. The interface-level form
(`int ioctl(file *, int cmd, unsigned long arg)`) compiles **silently**,
because an integer that is cast back to a pointer only inside the handler
does not look like a CHERI misuse to the compiler.
**Detect:**
- grep the project's own device/driver layer for `unsigned long arg` (also
  `long arg`, `uint64_t arg`) in `ioctl`/`control`/`command` signatures and
  virtual methods, then check whether any handler casts `arg` to a pointer.
  The NuttX/PX4 character-device model is the classic case, but any
  "fd + cmd + one integer argument" plugin or driver ABI has the same shape.
- grep callers for `(unsigned long)&x`, `(unsigned long)ptr` and
  `(unsigned long)(uintptr_t)ptr`. The last form is especially misleading:
  the `uintptr_t` keeps the tag until the outer `unsigned long` cast drops it.
- After widening a C++ base class, build with `-Woverloaded-virtual`
  (`-Wall` includes it in Morello clang 15). An intermediate class that
  *re-declares* the virtual with the old `unsigned long` type stops
  overriding the widened base. It becomes a new, hiding virtual, and every
  call through the base pointer silently falls back to the base default
  (`-ENOTTY`). Clang reports `'Mid::ioctl' hides overloaded virtual
  function ... type mismatch at 3rd parameter ('uintptr_t' (aka 'unsigned
  __intcap') vs 'unsigned long')`.

This is not AP04 (const-strip). It is the API-signature form of AP01: the
integer type sits in an interface that many callers and handlers share, so
fixing one cast site does not fix the chain. Earlier PX4 ports and guide
text called it "AP04-class". That label was wrong; AP78 replaces it. The
Morello Linux kernel made the same change for its own ioctl handlers
(`unsigned long arg` becomes `user_uintptr_t`).

**Anti-pattern (PX4-Autopilot v1.17.0):**
```cpp
// platforms/common/include/px4_platform_common/posix.h
__EXPORT int px4_ioctl(int fd, int cmd, unsigned long arg);
// src/lib/cdev/CDev.hpp            (cdev::CDev)
virtual int ioctl(file_t *filep, int cmd, unsigned long arg) { return -ENOTTY; };
// src/lib/drivers/device/CDev.hpp  (device::CDev : cdev::CDev, re-declares it)
virtual int ioctl(file_t *filep, int cmd, unsigned long arg) { return -ENOTTY; }

// platforms/common/uORB/uORBManager.cpp, orb_check(): tag dropped here
return px4_ioctl(handle, ORBIOCUPDATED, (unsigned long)(uintptr_t)updated);
// platforms/common/uORB/uORBDeviceNode.cpp: handler dereferences the untagged value
case ORBIOCUPDATED: *(bool *)arg = ...;   // CHERITAG
```

**Fix:** widen the argument to `uintptr_t` across the **whole chain** in a
single change: the public entry point (`px4_ioctl`), every base-class
virtual, every intermediate re-declaration, and every override. Then
change callers to pass `(uintptr_t)ptr` with no `unsigned long` step.
Integer-valued commands still convert into `uintptr_t` implicitly. On the
handler side, take the integer back out explicitly, and size each store to
the type the caller actually passes:
```cpp
virtual int ioctl(file_t *filep, int cmd, uintptr_t arg);          // every level
return px4_ioctl(handle, ORBIOCUPDATED, (uintptr_t)updated);        // caller
case ORBIOCSETINTERVAL:                                             // integer command
    filp_to_subscription(filp)->set_interval_us((unsigned)arg); return PX4_OK;
case ORBIOCISADVERTISED:                                            // store width matches caller
    *(unsigned *)arg = _advertised; return PX4_OK;
```
Widen overrides that are not built for your target as well (NuttX-only
drivers such as PX4's `px4io`, `IridiumSBD` and `led`). If you leave them,
they no longer compile against the widened base (`override` fails), and
the source tree ends up with two ioctl ABIs.

**Not this pattern:** when a *libc/kernel* `ioctl(fd, X, (unsigned long)&v)`
call receives an integer, the PCuABI kernel returns **EFAULT** rather than
a tag fault. Fix that call site under AP01 by passing the pointer itself
(`&v`). PX4 v1.17.0 needed that fix in `mavlink_shell.cpp` (`FIONREAD`) and
`device/posix/I2C.cpp` (`I2C_RDWR`).

**Guard:** none needed. `uintptr_t` is correct on every target, so the
widening can go upstream unguarded.

Found in: PX4-Autopilot fd50e04a, v1.16.2 and v1.17.0. The v1.16.2 recipe
widened only `cdev::CDev` and the uORB node. It missed the `device::CDev`
re-declaration at `src/lib/drivers/device/CDev.hpp:83`, its overriders,
and the narrowing casts in `orb_check`/`orb_get_interval`, although all of
them were already present at v1.16.2. v1.17.0 closed every one, and
`sitl-dataman` exercises `orb_check` with 0 faults.

**Fixed kernel-ABI field you CANNOT widen — pass only the address, keep the
cap your side (OpenSSL 3.6.2 AF_ALG, `engines/e_afalg.c`).** The AP78 fix
is to widen the whole in-process chain to `uintptr_t`. That is not available
when the integer sits in a **kernel ABI struct** whose width is fixed by the
kernel. OpenSSL's AF_ALG engine submits zero-copy crypto via Linux kernel
AIO, whose `struct iocb` carries the user buffer in a `__u64 aio_buf`:
```c
/* WRONG — truncates the 128-bit capability into the kernel's fixed __u64 */
cb->aio_buf = (size_t)buf;          /* or (unsigned long)buf */
```
You cannot widen `aio_buf` — it is the kernel/user ABI, and the kernel only
ever needs the 64-bit **address** to copy from. So the fix is the mirror of
the AP01 hash-key variant: pass only the raw address across the boundary and
keep the live buffer capability on the OpenSSL side for the completion path
(it still holds the valid cap when the AIO result comes back).
```c
# ifdef __CHERI_PURE_CAPABILITY__
cb->aio_buf = __builtin_cheri_address_get(buf);   /* only the address crosses */
# else
cb->aio_buf = (size_t)buf;
# endif
```
This is the kernel-boundary half of AP15 (a pointer narrowed into a fixed
integer slot): when the slot is an in-process interface you own, widen the
chain (AP78 main fix); when it is a fixed kernel/hardware ABI, hand across
only `__builtin_cheri_address_get()` and retain provenance locally. (On this
Morello-Linux test kernel `CONFIG_CRYPTO_USER_API_*` is off, so `socket(AF_ALG)`
returns EPERM and the crypto round-trip runtime-skips; the engine `.so` still
builds, links, and loads as purecap and the fix passes the fault gate for
everything that does execute.)
