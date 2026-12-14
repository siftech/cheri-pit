# micropython — CHERI Linux (Morello) Port Patches

**Project**: MicroPython v1.29.0-preview (upstream commit `af38ee165f23040e4a78a19f8d8391d89d94fc4c`)
**Total files changed**: 19
**Lines added/removed**: +511 / -34
**Patch file**: `cherilinux.patch`

**Result**: 934 tests performed, 934 passed, 0 failed, 179 skipped, **0 CHERI faults**,
0 SIGBUS, 0 core dumps. Build: 0 errors, 98 `-Wcheri-provenance` warnings (see
"Known Limitations"), `EF_AARCH64_CHERI_PURECAP` verified.

## Summary

MicroPython supports four object representations (REPR_A…REPR_D). This port uses the default
**REPR_A**, where `mp_obj_t` is `void *` — already a full 16-byte capability on purecap, so
object references keep their tags for free. REPR_D (nanboxing into a `uint64_t`) was evaluated
and **rejected**: musl purecap has a NULL DDC, so there is no authority from which to rebuild a
capability out of a 64-bit payload.

Choosing REPR_A moves the difficulty elsewhere. Under REPR_A, `mp_int_t`/`mp_uint_t` are
`intptr_t`/`uintptr_t` — i.e. `__intcap` — which is the load-bearing fact of this whole port:
**16 bytes of storage carrying only 64 bits of value.** Six distinct classes of bug follow.

1. **Conservative GC stack scan derived from the wrong capability (AP53/AP06, AP21/AP17).**
   The register/stack scan built its scan pointer from `&regs`, a `jmp_buf` local whose
   capability is only 0x1b0 bytes long, then walked kilobytes of C stack. Every `gc.collect()`
   died with CHERIBNDERR. `MP_STATE_THREAD(stack_top)` was no help — clang's purecap stack
   narrowing gives it length **4**.

2. **Storage width vs. value width (AP55, structurally AP39).** MicroPython assumes
   `sizeof(mp_int_t) * 8` is the number of *value* bits. On purecap that expression is 128 where
   64 is meant, silently and with no diagnostic: shift-overflow guards never fire, float→int
   range classification accepts values up to 2^125, `int.to_bytes()` sizing is off by 8, and
   `struct`'s double-packing branch takes the 32-bit split path.

3. **Pointers laundered through Python integers (AP01 → AP02 → CHERITAG).** `uctypes` publishes
   raw addresses to Python and casts them back; `struct`'s `'S'` typecode reconstructs a
   `const char *` out of a byte buffer. Every such round trip produced a tag=0 capability that
   faulted on first dereference.

4. **A data race made fatal by capability bounds (AP14 variant).** `mp_thread_create()` reserved
   the stack-overflow margin *after* `pthread_create()`, racing the child that reads the same
   field. This is an **upstream MicroPython bug**, not CHERI-introduced — CHERI merely converts a
   silent stack overrun into a hard, diagnosable CHERIBNDERR.

5. **Capability-typed binary expressions (AP50)** in address arithmetic and in the GC scan-length
   computation, where the compiler cannot tell which operand supplies provenance.

6. **Ordinary purecap type friction (AP03, AP11):** an alignment macro that round-trips through
   `uintptr_t`, a bitfield declared with a capability base type, and a hardcoded iterator-slot
   count that is 5 rather than 4 once `mp_obj_base_t` is 16 bytes.

## Design Decisions

- **REPR_A, not REPR_D.** REPR_D would need capability reconstruction from a 64-bit payload, and
  musl purecap's DDC is NULL. REPR_A keeps `mp_obj_t` a real capability end to end.
- **`MP_INT_BITS`, a new macro, rather than changing `mp_int_t`.** It names the *value* width
  (64 on purecap REPR_A) and expands to exactly the old `sizeof(mp_int_t) * MP_BITS_PER_BYTE`
  expression on every non-CHERI target, so the patch is a no-op off Morello.
- **`MP_BYTES_PER_OBJ_WORD` deliberately NOT changed.** It must stay `sizeof(mp_uint_t)` = 16 to
  match `sizeof(mp_obj_t)` under REPR_A. Breaking that identity was measured to produce
  `BUS_ADRALN` on `print(2.5)`.
- **`MP_INT_TYPE=MP_INT_TYPE_INT64` (an upstream flag needing no source edit) was measured and
  rejected**, not assumed: it yields 208 capability-misuse warnings and 567 passed / 341 failed,
  with `BUS_ADRALN` on `print(2.5)`. `mp_int_t` must stay capability-typed for the object-word
  identity and the small-int tag encoding to hold.
- **Provenance is recovered from a companion registry, never from DDC.** `py/cheriprov.c`
  implements AP15's endorsed fix: producers record the originating capability, consumers
  re-derive with `__builtin_cheri_address_set()`, inheriting exactly the source bounds and
  permissions. `__builtin_cheri_global_data_get()` is *not* used on any live path — it would hand
  every `uctypes` access unbounded authority over the address space.
- **The GC scan authority is CSP**, obtained with `__builtin_cheri_stack_get()`, not DDC. It
  legitimately spans the running thread's stack (0x8010000 for the main thread, 0x20000 for a
  pthread) and is valid inside the `MP_THREAD_GC_SIGNAL` handler, since no `sigaltstack` is
  installed anywhere in the tree.
- **Every change is surgical and upstream-friendly.** Each `#if defined(__CHERI_PURE_CAPABILITY__)`
  keeps the original expression in its `#else`. No function, module, or translation unit is
  wrapped out; the two new files compile to nothing off CHERI.
- **No warning was suppressed.** There is no `-Wno-cheri*` anywhere; `build.sh` greps its own
  compile lines for suppression flags and fails the build if one appears.
- **The one test file changed was strengthened, not weakened.** No `.exp` file was touched, no
  test disabled, no scope reduced — the skip count is unchanged at 179 from baseline to final.

## Changed Files

### `shared/runtime/gchelper_generic.c`

**Change type**: conservative-GC stack-scan bounds fix

**What**: Under `#if defined(__CHERI_PURE_CAPABILITY__)` (original kept in `#else`),
`gc_helper_collect_regs_and_stack()` now derives its scan capability as
`__builtin_cheri_address_set(__builtin_cheri_stack_get(), addr_of(&regs))`, computes the scan
length from `ptraddr_t` differences via `__builtin_cheri_address_get()`, rounds the window
inwards to `sizeof(void *)` (16 B) so every conservative load is capability-aligned, and clamps
the window to CSP's own base/top.

**Why**: **AP53/AP06** (with **AP21/AP17** as the related forms) — a pointer derived from one
small object used to walk a far larger region. The scan capability came from `&regs`, a `jmp_buf`
local bounded to 0x1b0 bytes, so every `gc.collect()` faulted CHERIBNDERR (`si_code=0xc`);
`MP_STATE_THREAD(stack_top)`, though a real `char *`, is narrowed by clang to length 4 because
`py/cstack.c` initialises it from `&stack_dummy` (a `volatile int`). Capability bounds are
monotonic, so nothing derived from either can be widened. CSP is the only authority that
legitimately spans the thread's stack. Computing the length from raw addresses also clears the
**AP50** provenance warning that subtracting two capability-typed `uintptr_t` operands produced.
**AP15 avoided**: DDC would have worked and is explicitly not used. Fixed 12 tests
(`basics/gc1`, `memoryview_gc`, `memoryerror`, `stress/dict_create_max`, `stress/gc_trace`,
`thread/stress_heap`, `misc/rge_sm`, `micropython/extreme_exc`, and four more).

### `py/mpconfig.h`

**Change type**: new value-width macros; MSB constant fix

**What**: Adds `MP_INT_BITS` (64 on purecap with `MP_INT_TYPE_INTPTR`, else
`sizeof(mp_int_t) * MP_BITS_PER_BYTE`) and `MP_BYTES_PER_INT_VALUE`. Also defines
`MP_OBJ_WORD_MSBIT_HIGH` as `((mp_uint_t)1) << 63` on purecap instead of computing the shift from
`MP_BYTES_PER_OBJ_WORD * MP_BITS_PER_BYTE - 1`.

**Why**: **AP55** (structurally **AP39**) — `mp_int_t` is `__intcap`, so storage width (16) and
value width (8) have diverged and `sizeof()` no longer answers "how many value bits?".
`MP_BYTES_PER_OBJ_WORD` is 16, so the original MSB expression shifts by 127, which is undefined
in the 64-bit address domain that actually holds the value. `sys.maxsize` is unchanged at
9223372036854775807.

### `py/runtime.c`

**Change type**: shift-limit fix

**What**: `mp_binary_op()`'s LSHIFT overflow guard, RSHIFT clamp condition, and RSHIFT clamp
value now use `MP_INT_BITS` instead of `sizeof(lhs_val) * MP_BITS_PER_BYTE`.

**Why**: **AP55** — the guards compared against 128 instead of 64, so `1 << 66` evaluated to `4`
(the shift overflowed silently rather than promoting to a big int) and `1 >> 64` clamped to 127
and returned `1`. No diagnostic is emitted for this class of bug; only the wrong answer.

### `py/objint.c`

**Change type**: float classification and `to_bytes` sizing fix

**What**: `mp_classify_fp_as_int()`'s REPR_A and REPR_B thresholds and both branches of the
`int.to_bytes()` length computation now use `MP_INT_BITS`.

**Why**: **AP55** — floats up to ~2^125 were classified `MP_FP_CLASS_FIT_SMALLINT`, so
`int(2.0**66)` and `int(1e25)` both returned `-1`. The `to_bytes` `slen` was 8 too large, making
`(10).to_bytes(8, "little")` raise `OverflowError: buffer too small`. The tell was that
`mp_clz_mpi()` (which dispatches on `MP_INT_MAX == INTPTR_MAX`) correctly returns a 64-bit
count while `sizeof(mp_int_t) * 8` in the same expression said 128.

### `py/objfloat.c`

**Change type**: float-hash shift-range fix

**What**: `mp_float_hash()`'s range test uses `MP_INT_BITS - 1` instead of
`MP_BITS_PER_BYTE * sizeof(mp_int_t) - 1`.

**Why**: **AP55** — exponents in 63…126 took the shift branch, producing an undefined shift.

### `py/mpz.h`

**Change type**: big-int digit-count fix

**What**: `MPZ_NUM_DIG_FOR_INT` computes from `MP_INT_BITS` rather than `sizeof(mp_int_t) * 8`.

**Why**: **AP55** — benign but wasteful: 8 digits were allocated where 4 suffice, doubling
several fixed-size buffers in `objint_mpz.c` and `mpz.c`.

### `py/binary.c`

**Change type**: pack-branch fix, byte-offset fix, `'S'` typecode provenance fix

**What**: Three changes.
(a) The double-packing branch tests `MP_BYTES_PER_INT_VALUE == 8` instead of
`MP_BYTES_PER_OBJ_WORD == 8`.
(b) `mp_binary_set_int()` now copies from a value-width local (`uint64_t` on purecap) rather than
indexing the raw storage of the 16-byte `mp_uint_t` parameter, and gained a defined answer for
the case where the destination field is wider than the value (sign/zero-extend the field, then
narrow to the value bytes).
(c) The `'S'` typecode read side in `mp_binary_get_val()` re-derives its `const char *` with
`mp_cheri_prov_lookup((ptraddr_t)(mp_uint_t)val)` instead of casting the integer directly.

**Why**: (a) **AP55** — the branch asks "can one `mp_uint_t` carry all 64 bits of a double?", a
*value*-width question that upstream spells as a storage test because on non-CHERI targets the two
coincide. With `MP_BYTES_PER_OBJ_WORD == 16` the test was false and the 32-bit split path was
taken. `MP_BYTES_PER_INT_VALUE == 8` is identical on every non-CHERI configuration (including
REPR_D on 32-bit) and restores the intended single-word path.
(b) **AP68 corollary** — `(byte *)&val + sizeof(mp_uint_t) - val_sz` with a 16-byte
`mp_uint_t` indexes into capability *metadata* bytes (bounds, perms, otype), not sign-extension
bytes. Latent only because callers clamped `val_sz` to ≤ 8 — exactly the hazard that would have
detonated once `to_bytes` sizing was corrected. The extension block is unreachable dead code off
CHERI, so behaviour there is bit-identical. `(uint64_t)val` on `unsigned __intcap` is an
integer→integer conversion, not a pointer cast, so it emits no `-Wcheri-capability-misuse`.
(c) **AP02** — `val` is an integer freshly decoded out of a packed byte buffer with no
provenance; casting it to `const char *` produced a tag=0 capability that
`mp_obj_new_str_from_cstr()` immediately `strlen()`ed, faulting CHERITAG (`si_code=0xa`). The
address was published by `uctypes.addressof()`, which registers its capability, so the lookup
recovers exactly the string object's bounds. **The write side needs no counterpart**: `'S'` falls
through to `default:` in `mp_binary_set_val()`, which calls `mp_obj_get_int()` — so
`struct.pack("<S", x)` requires `x` to already be an integer and no pointer ever reaches it.

### `py/cheriprov.c` (new)

**Change type**: new file — address→capability provenance registry

**What**: A 64-entry round-robin table with two entry points, the whole file inside
`#if defined(__CHERI_PURE_CAPABILITY__)`:
`void mp_cheri_prov_register(void *cap, size_t len)` publishes a capability;
`void *mp_cheri_prov_lookup(ptraddr_t addr)` re-derives a pointer for an address. Lookup scans
newest-first (so a GC-recycled region resolves to its current owner) in two passes: pass 0
requires the address to lie inside the region as published, pass 1 relaxes to the recorded
capability's own bounds so address arithmetic done in Python still resolves without granting
authority the capability did not already carry. Registering an untagged capability is a no-op.
An unknown address yields `__builtin_cheri_address_set((void *)NULL, addr)` — correctly
addressed, deliberately untagged.

**Why**: **AP15**'s endorsed fix — a companion map keyed by identity. MicroPython's `uctypes`
and `struct` APIs *intentionally* launder pointers through Python integers (**AP01** out,
**AP02** back); the only way to keep those APIs working under purecap without inventing authority
is to remember the originating capability. **DDC is explicitly NOT used**: it is the AP15
anti-pattern and would give every `uctypes` access an unbounded view of memory. The untagged
fallback is deliberate — `tests/extmod/uctypes_addressof.py` calls `bytearray_at(1 << i, 8)` on
synthetic addresses and `basics/memoryview_slice_size.py` calls `bytearray_at(0, huge)`; those
must construct and print fine and fault only if actually dereferenced, matching non-CHERI
behaviour. The table is intentionally **not a GC root**: handing out a bare integer address never
kept a buffer alive either, so rooting it would leak every buffer ever exposed.

The registry was first written inside `extmod/moductypes.c` and later lifted into `py/` as a
**linkage requirement, not tidying**: it sat below `#if MICROPY_PY_UCTYPES`, so a core file such
as `py/binary.c` could not call it and any `MICROPY_PY_UCTYPES=0` build would fail to link.

### `py/cheriprov.h` (new)

**Change type**: new file — declarations

**What**: `MICROPY_INCLUDED_PY_CHERIPROV_H` guard; declares the two registry functions inside
`#if defined(__CHERI_PURE_CAPABILITY__)`.

**Why**: lets core files (`py/binary.c`) and extmod files (`extmod/moductypes.c`) share one
registry. On a non-CHERI build both new files compile to an empty object.

### `py/py.mk`

**Change type**: build wiring

**What**: `cheriprov.o` added to `PY_CORE_O_BASENAME`, immediately after `binary.o`.

**Why**: makes every make-based port link the registry (and include it in the `SRC_QSTR` scan
like any other core file). Must stay in sync with `py/py.cmake`.

### `py/py.cmake`

**Change type**: build wiring

**What**: `${MICROPY_PY_DIR}/cheriprov.c` added to `MICROPY_SOURCE_PY` after `binary.c`.

**Why**: the cmake-based ports (esp32, rp2, …) would otherwise fail to link. Not needed by the
unix build itself, but required to keep the tree consistent.

### `extmod/moductypes.c`

**Change type**: provenance fixes at every address↔pointer boundary; value-width fix

**What**: Adds `#include "py/cheriprov.h"` and four static wrappers —
`uctypes_addr_to_ptr()`, `uctypes_ptr_to_addr_obj()`, `uctypes_load_ptr_field()`,
`uctypes_load_ptr_field_addr()` — each with a `#else` branch carrying the original upstream
expression. Sites rerouted: `uctypes_struct_make_new()`, `uctypes_struct_addressof()` (now
*registers* before returning the address), `uctypes_struct_bytearray_at()`,
`uctypes_struct_bytes_at()`, and both the subscript and `MP_UNARY_OP_INT_MAYBE` paths for `PTR`
aggregate fields. Separately, `set_aligned()`'s `if (sizeof(mp_int_t) == 8)` becomes
`if (MP_INT_BITS == 64)`.

**Why**: **AP01** on the way out (`addressof`, `int(S.ptr)` publish bare integers) and **AP02**
on the way back (`struct()`, `bytearray_at()`, `bytes_at()`, and a `PTR` field read straight out
of a described buffer with `*(void **)self->addr`). Each produced a tag=0 capability and died
with CHERITAG on first field access. The `PTR` field paths load an 8-byte `ptraddr_t` rather than
a 16-byte capability on purpose: a capability load additionally requires 16-byte alignment that a
uctypes-described buffer does not guarantee, risking SIGBUS. On Morello the address occupies the
low 64 bits, so this reads the right value whether the field was written as an integer by Python
or as a real capability by C. The `set_aligned()` change is **AP55**: `sizeof(mp_int_t)` is 16, so
the condition was false and 64-bit stores fell through to a hardcoded big-endian encoder. The
file carries `#if !defined(MP_INT_BITS) #error` rather than a local fallback, so the coupling to
`py/mpconfig.h` can never miscompile silently (an undefined macro in `#if` evaluates to 0 and
would quietly take the wrong branch). Cleared 15 failing tests.

### `ports/unix/mpthreadport.c`

**Change type**: thread stack-limit race fix; margin scaling; `pthread_t` truncation fix

**What**: Three changes. (a) `*stack_size -= THREAD_STACK_OVERFLOW_MARGIN` moved to *before*
`pthread_create()`. (b) `THREAD_STACK_OVERFLOW_MARGIN` becomes `(8192 * (sizeof(void *) / 8))`
on purecap, with the original `8192` in the `#else`. (c) `mp_thread_get_id()` and the return of
`mp_thread_create()` cast through `ptraddr_t` before narrowing to `mp_uint_t`.

**Why**: (a) An **upstream MicroPython data race**, not CHERI-introduced. `*stack_size` aliases
`th_args->stack_size`, which the *new thread itself* reads: `thread_entry()` passes it to
`mp_thread_init_state()` → `mp_cstack_init_with_top()`, which sets
`MP_STATE_THREAD(stack_limit)`. With `MICROPY_PY_THREAD_GIL=0` the child runs genuinely
concurrently and can win the race, adopting a soft recursion limit equal to the *whole* stack
mapping (131072) rather than the reserved value (122880) — a limit larger than the 130832 bytes
that actually exist below `stack_top`, so `mp_cstack_check()` can never fire and the recursion
runs off the base of the stack. **CHERI makes this fatal and diagnosable**: the thread's CSP is
bounded to exactly its stack mapping, so descending past the base traps CHERIBNDERR
(`si_code=0xc`) instead of quietly hitting a guard page. Proven by a 20/20 correlation
experiment on `tests/thread/stress_recurse.py` — every run that observed `limit=131072` faulted,
every run that observed `limit=122880` passed (9 faults in 20 traced runs before; 0 in 20 after).
The `pthread_attr_setstacksize()` call still receives the full size, so the actual mapping is
unchanged; only the value the new thread reads moves. This is an **AP14** variant: not a stack
that is too small, but a *limit* that is wrong.
(b) **AP14** — one level of Python recursion costs a measured 1104 bytes of C stack on purecap
(every saved register and every `mp_obj_t` in a frame is 16 bytes), roughly double a conventional
64-bit build, so a fixed 8192-byte margin is only ~6 frames of slack for the deepest frame plus
everything `mp_raise_recursion_depth()` needs. `ports/unix/stack_size.h` already scales the stack
with pointer size; the margin protecting it did not.
(c) **AP01** — `pthread_t` is a 16-byte capability while `mp_uint_t` is 8 bytes in configurations
where it is not `uintptr_t`; a direct cast truncates. The address component is a sufficient
unique thread identifier.

### `ports/unix/modmachine.c`

**Change type**: provenance disambiguation in address arithmetic

**What**: In `mod_machine_mem_get_addr()`, the page-offset operand is cast to `ptraddr_t` before
being added to the mmap-returned capability.

**Why**: **AP50** — `map_page + (addr & MICROPY_PAGE_MASK)` is a binary expression on two
capability-typed `uintptr_t` operands, so the compiler cannot tell which one supplies provenance.
Casting the offset to a plain integer type makes provenance unambiguously come from `map_page`.

### `py/compile.c`

**Change type**: iterator-slot count fix

**What**: Removed `MP_STATIC_ASSERT(MP_OBJ_ITER_BUF_NSLOTS == 4)` and replaced the three
hardcoded `EMIT(load_null)` calls in the `SCOPE_GEN_EXPR` path with a loop running
`MP_OBJ_ITER_BUF_NSLOTS - 2` times.

**Why**: **AP11** — `mp_obj_base_t` contains a pointer, so `sizeof(mp_obj_base_t)` is 16 and
`MP_OBJ_ITER_BUF_NSLOTS` becomes 5, not 4. The static assert failed at compile time, and even
bypassed, three null pushes would leave the iterator buffer one slot short and corrupt the stack.
The loop is correct on every target.

### `py/misc.h`

**Change type**: alignment macro fix

**What**: `MP_ALIGN` uses `__builtin_align_up(ptr, alignment)` on purecap; the original
integer-arithmetic version is kept in the `#else`.

**Why**: **AP03** — the original casts to `uintptr_t`, does the arithmetic, and casts back. The
round trip through integer arithmetic loses the capability's provenance (and would strip the tag
on a target where `uintptr_t` were not itself capability-typed). `__builtin_align_up()` adjusts
the address while preserving bounds, permissions, and tag.

### `py/stream.h`

**Change type**: bitfield base-type fix

**What**: `mp_stream_p_t::is_text` declared `unsigned int : 1` instead of `mp_uint_t : 1`.

**Why**: under REPR_A `mp_uint_t` is `uintptr_t`, a capability type, which cannot serve as a
bitfield base type — it carries metadata beyond its integer value. `unsigned int` satisfies both
the C standard and CHERI's constraints, and is bit-identical on every non-CHERI target.

### `py/obj.h`

**Change type**: REPR_D capability reconstruction (inactive path)

**What**: Adds `#include <cheriintrin.h>` under `__CHERI_PURE_CAPABILITY__`, and — **inside the
REPR_D block only** — `mp_obj_to_ptr_cheri()` / `mp_obj_from_ptr_cheri()`, redefining
`MP_OBJ_TO_PTR` / `MP_OBJ_FROM_PTR` to rebuild a capability from the 64-bit nanboxed payload.

**Why**: **AP01** — under REPR_D, `mp_obj_t` is `uint64_t`, so converting one back to a
dereferenceable pointer needs an authority capability; without it every `MP_OBJ_TO_PTR` yields an
untagged pointer and faults CHERITAG.

**Caveat — read before enabling REPR_D.** This path is **not compiled in this port** (REPR_A is
selected) and is therefore **unverified**. It derives from
`__builtin_cheri_global_data_get()` (DDC), which is **AP15's anti-pattern**: it grants
process-wide bounds. It is also inert on this platform — musl purecap has a **NULL DDC**, which
is precisely why REPR_D was rejected here (see "Design Decisions"). Anyone enabling REPR_D must
replace this with a bounded authority (the `py/cheriprov.c` registry shape, or a heap-derived
capability), not ship it as written.

### `tests/extmod/uctypes_sizeof_native.py`

**Change type**: test assertion **strengthened** (the only test file touched)

**What**: `assert uctypes.sizeof(S6) in (4, 8)` — whose own upstream comment reads "As if there're
no other arch bitnesses" — is replaced by an equality check against `struct.calcsize("P")`,
guarded by a `try: import struct` so the test still runs where `struct` is unavailable.

**Why**: The C is right and the test was wrong. A `PTR` field is one native pointer wide;
`moductypes.c` correctly returns `sizeof(void *)` = 16 under purecap. The replacement asks the
interpreter how wide a pointer is via an **independent oracle** — `struct.calcsize("P")` does not
go through `uctypes` — so it is a *strictly stronger* check than the membership test, not a
relaxation. Verified passing on CHERI (16) **and** on a non-CHERI host build (8). Because the old
line was a bare `assert`, its failure also killed the rest of the file; `S7` and `S8` now execute
for the first time on this platform. **No `.exp` file was modified.**

## Disabled Features

Configured off for this port; none were disabled to make a test pass.

- **libffi** (`MICROPY_PY_FFI`) — no purecap libffi in the sysroot. Closure trampolines would
  need capability-aware codegen; a substantial port in its own right.
- **readline / termios line editing beyond the built-in** — MicroPython's own readline is used.
- **SSL/TLS (axtls, mbedtls)** — bundled submodules, not built for this port.
- **Viper and native code emitters, `sys.settrace`, btree, littlefs/FAT VFS, weakref, tstring** —
  off in the standard unix variant, accounting for part of the 179 skips. The skip count is
  **identical to the pre-port baseline** (179 → 179); nothing was newly skipped by this work.

## Known Limitations

- **98 `-Wcheri-provenance` warnings remain, and this is inherent to REPR_A on CHERI — not
  unfixed sloppiness.** They arise because `mp_int_t`/`mp_uint_t` *must* stay capability-typed
  (`__intcap`) for the `MP_BYTES_PER_OBJ_WORD == sizeof(mp_obj_t)` identity and the small-int tag
  encoding to hold. The alternative was measured, not assumed: `MP_INT_TYPE=MP_INT_TYPE_INT64`
  produces **208 capability-misuse warnings** (a worse class than provenance) and **567 passed /
  341 failed** with `BUS_ADRALN` on `print(2.5)`. All 98 are `-Wcheri-provenance`; there are
  **zero** `-Wcheri-capability-misuse` and zero errors. Concentrated in
  `extmod/modframebuf.c` (36), `extmod/moductypes.c` (10), `py/objrange.c` (7),
  `shared/timeutils/timeutils.c` (6), `py/emitbc.c` (6), and a long tail. **Do not "fix" these by
  changing `mp_int_t`.**
- **The `'O'` struct typecode round-trips untagged.** `mp_binary_get_val()` returns
  `(mp_obj_t)(mp_uint_t)val`, but `mp_binary_set_int()` writes only `MP_BYTES_PER_INT_VALUE` (8)
  bytes, so the packed buffer holds the object's address, not its capability. `struct_micropython`
  only asserts `o is o2[0]`, and pointer `==` on Morello compares addresses, so identity genuinely
  holds and the object is never dereferenced. Routing `'O'` through the registry would work but
  changes no test outcome and risks evicting live entries from the 64-slot table.
- **The provenance table holds 64 entries, round-robin.** Ample for the test suite and for any
  realistic `uctypes` workload, but a program that publishes more than 64 live addresses will see
  the oldest resolve to an untagged capability. Sizing it, or keying it by object identity rather
  than address, is the obvious follow-up.
- **`py/obj.h`'s REPR_D path is unverified and DDC-based** — see that file's entry above.
- **`py/mpprint.c:151,284`** still size print buffers with `sizeof(mp_int_t) * 4`, giving 2×
  oversized (but correct) buffers. Left alone deliberately: no behavioural gain.
- **`test.sh` runs the suite twice** — untraced for correctness, then under `strace` purely as a
  CHERI-fault gate. The traced pass's pass/fail count is **not** authoritative: `strace -f`
  latency perturbs a 20 ms `select()` gap in `tests/run-tests.py`'s PTY driver, which races
  `mp_hal_stdio_mode_raw()` (called *before* the banner is printed in `shared/runtime/pyexec.c`)
  and makes `cmdline/repl_inspect.py` intermittently collect one duplicated input echo. That test
  passes 35/35 untraced. Upstream already classes these PTY REPL tests as timing-sensitive under
  instrumentation (`flaky_tests_to_ignore` in `run-tests.py`). Both passes are kept because the
  fault gate is the **only** thing that caught two real faults in this port whose stdout matched
  `.exp` and which betrayed themselves solely through exit status.
- **The thread stack-limit race is worth reporting upstream.** It is not CHERI-specific; CHERI
  only converts a silent stack overrun into a hard fault.
- **Diagnostic trap for future work**: MicroPython replaces `snprintf()` with
  `shared/libc/printf.c`, which does not support the `#` flag — `%#lx` prints literally and
  mis-consumes varargs. Format diagnostic numbers by hand.
