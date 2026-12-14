# ruby — CHERI Linux (Morello) Port Patches

**Project**: ruby (CRuby/MRI 3.4.9)
**Total files changed**: 54
**Lines added/removed**: +1165 / -148
**Patch file**: `cherilinux.patch`

## Summary

This is a **full** CHERI purecap port of Ruby 3.4.9: the complete `ruby` interpreter
(not just `miniruby`) with the **full garbage collector — mark-sweep AND the
compacting/moving GC** (`GC.compact` / `GC.verify_compaction_references`). It supersedes
the earlier miniruby-only recipe.

The core CHERI problems addressed:

1. **`VALUE` is a 128-bit capability, not a `long`.** CRuby's central `VALUE` type is
   redefined as `unsigned __intcap`; `sizeof(VALUE) == 16 != sizeof(long) == 8`. Every
   tag/flag/immediate operation that used to treat `VALUE` as an integer had to be routed
   through the capability address (`__builtin_cheri_address_get/set`, `ptraddr_t`,
   `uint64_t`) so it does not (a) strip a capability's tag/provenance or (b) trip
   `-Wcheri-provenance` / `-Wcheri-capability-misuse`. (AP01, AP02, AP15, AP50)

2. **The garbage collector must respect per-object spatial bounds.** The original port's
   `cheri_rederive_obj` handed *page-wide* capabilities to every object, silently defeating
   CHERI heap spatial safety. The port now enforces a **slot-bounds discipline**: object
   capabilities are narrowed to their slot at the single allocation choke point, page-wide
   scope is sourced transiently from the page directory, and the moving GC re-derives
   slot-bounded forwarding pointers. (AP53, plus AP61/AP64 — see below)

3. **Pointer-sized storage words must be 64-bit, not capability-wide.** Bitmap words,
   iseq bit-vectors, hash `ar_table` bounds, and `st_index_t` were capability-width and
   broke marking/hashing; each is pinned to `uint64_t` under purecap. (AP32)

4. **Byte-precise purecap `malloc` + PCuABI reservation semantics.** CHERI `malloc` is
   byte-precise (no rounding slack) and Morello/PCuABI mmap reservations are immutable, which
   broke conservative-scan buffers and the compaction `mprotect` read barrier; both are fixed
   at the allocator level. (AP36, AP49, plus AP62/AP63)

5. **musl / Morello environment.** No `execinfo.h`, capability-width atomics, coroutine
   assembly avoided, poll/ppoll EFAULT-on-signal retry, and 16-byte alignment for the dtoa
   Bignum pool. (AP06, AP07, AP10, AP12, AP17, AP31, AP51)

**Result:** full `ruby` builds purecap-clean (0 correctness-class CHERI warnings; the 91
`-Wcheri-inefficient` notes are the unavoidable tag-preserving `memcpy` in `memory.h`, NOT
suppressed) and `make test-all` runs **25631/25868 passing with 0 CHERI faults**, including
the compacting GC.

## Design Decisions

- **`VALUE` = `unsigned __intcap`** with a macro-layer rewrite (proven in the prior 3.5-dev
  port). 1600+ cast sites inherit corrected semantics through the macro layer.
- **Slot-bounds GC discipline** (user-approved architectural re-plan): objects carry
  slot-wide capabilities in normal VM use; page-wide derivation is confined to transient,
  just-in-time GC-internal access sourced from the page directory.
- **Heap pages are untrimmed mmap reservations** (`HEAP_PAGE_ALLOC_USE_MMAP=true` on CHERI),
  keeping the full reservation capability for `munmap`/`mprotect` — the prerequisite for the
  compaction read barrier.
- **All native extensions disabled** (`openssl,psych,zlib,readline,fiddle,bigdecimal,-test-/*`)
  — no purecap builds of those libraries exist in the sysroot.
- **JIT disabled** (`--disable-yjit --disable-zjit --disable-rjit --disable-jit-support`) —
  no Morello Rust target.
- **Coroutine = pthread** (`--with-coroutine=pthread`) — arm64 coroutine assembly uses
  x-registers, not c-registers (AP10).
- **baseruby 3.1.7 built from source** as a build-time host tool (see Dockerfile / build.sh).
- **Two-stage build**: `miniruby` first, then the full `ruby` (which drives the ERB enc.mk
  encoding-table generation — the historical prior-port blocker, now cleared).

### New anti-patterns (AP61–AP64)

Phase 5 discovered **four** new anti-patterns. The Phase-8 guide-updater assigned them the
append-only ids **AP61–AP64** (rows in `guide/src/ap-table.md`, `## APNN:` sections in
`guide/src/anti-patterns-runtime.md`); they are recorded in `project.yaml` `anti_patterns`.

1. **AP61 — Slot-bounds discipline for a GC on CHERI** (AP53 evolution) — commit `76612678`.
   Mint slot-bounded object capabilities at the single mutator handout; source page scope
   transiently from the page directory (CHERI monotonicity forbids widening a slot cap).
2. **AP62 — PCuABI reservation immutability** — commit `3048aee8` (message loosely labels it
   "AP58"; it is DISTINCT from the existing AP58 "MAP_SHARED can't carry capabilities").
   `mprotect`/`munmap` need a capability spanning the whole immutable mmap reservation;
   heap pages must be untrimmed mmap reservations.
3. **AP63 — Byte-precise-allocator conservative-GC-scan overrun** — commit `fd15492a`. Allocate
   `max(size, cnt*sizeof(VALUE))` so the conservatively-scanned range fits the buffer cap.
4. **AP64 — Moving/compacting GC on CHERI = slot-bounded forwarding** — no source change; enabled
   by (1) + (2). `gc_move` re-derives a slot-bounded tagged destination; the read barrier
   resolves faults via the address directory, independent of the fault cap's tag/bounds.

## Changed Files

### Type system — `VALUE` as a 128-bit capability (AP15, AP01)

### `include/ruby/internal/value.h`
**Change type**: fundamental type redefinition
**What**: Define `VALUE`/`ID` as `unsigned __intcap` and `SIGNED_VALUE` as `__intcap` under
`__CHERI_PURE_CAPABILITY__`; `SIZEOF_VALUE = SIZEOF_VOIDP` (16).
**Why**: `VALUE` must be able to hold a full tagged capability. A `long`-based `VALUE`
truncates every heap pointer to 8 bytes, destroying the tag. (AP15)

### `include/ruby/internal/special_consts.h`
**Change type**: tag/immediate macro rewrite
**What**: Rewrite the immediate/tag macros (Fixnum/Flonum/Symbol/special-const tests and
`RB_IMMEDIATE_P`) to operate on the capability *address* rather than reinterpreting the whole
capability as an integer.
**Why**: Immediate tagging lives in the low address bits; testing/masking must use
`__builtin_cheri_address_get` so a real heap capability's tag and bounds are preserved. (AP15)

### `include/ruby/internal/arithmetic/long.h`
**Change type**: pointer-integer cast fix
**What**: Route `LONG2FIX`/`FIX2LONG`/`INT2FIX` and the `VALUE`↔`long` conversions through
the address component with `__builtin_cheri_address_set` on the round-trip-to-pointer path.
**Why**: Casting a `VALUE` to `long` and back would yield an untagged (invalid) capability.
The address round-trip keeps immediates correct without forging pointers. (AP01, AP15)

### `include/ruby/internal/config.h`
**Change type**: musl/Morello config guard
**What**: Exclude the non-CHERI `__aarch64__` fast-path branch when
`__CHERI_PURE_CAPABILITY__` is defined.
**Why**: The generic aarch64 branch assumes `sizeof(void*)==8`; on purecap it is 16. (AP15)

### `parser_value.h`
**Change type**: fundamental type redefinition (parser copy)
**What**: Mirror the `VALUE`/`ID`/`SIGNED_VALUE` `unsigned __intcap` definitions for the
standalone parser translation unit.
**Why**: The parser is compiled separately and needs the identical capability-width `VALUE`
to stay ABI-compatible with the interpreter. (AP15)

### Garbage collector — slot-bounds discipline, reservation pages, conservative scan

### `gc/default/default.c`
**Change type**: GC capability-derivation architecture (AP53 + AP61 slot-bounds + AP62
reservation-immutability + AP64 moving-GC forwarding)
**What**: (1) Narrow the object capability to `slot_size` via `__builtin_cheri_bounds_set`
at the single mutator handout `ractor_cache_allocate_slot`. (2) Redefine `GET_PAGE_BODY`
under purecap to source `page->body` transiently from the page directory (`heap_page_for_ptr`)
— a slot cap cannot be widened, so page scope must come from the directory. (3)
`cheri_rederive_obj` canonicalizes to a **slot**-bounded cap; add a `cheri_page_body()`
transient helper; freelist/sweep/each_obj stay page-wide (GC-internal). (4) Heap pages are
untrimmed `mmap` reservations (`HEAP_PAGE_ALLOC_USE_MMAP=true`), storing the full-reservation
cap+size on `struct heap_page` (`mmap_reservation`) for `munmap`, handing out a page-length
`__builtin_cheri_bounds_set` sub-cap as `page->body`. (5) `gc_move` re-derives slot-bounded
src/dest before the copy, so forwarding pointers are slot-bounded tagged caps; the SEGV
read-barrier handler resolves the page via the address directory (tag/bounds-independent).
**Why**: Page-wide object caps defeat CHERI spatial safety heap-wide — a wrong-size write
silently corrupts a neighbor slot instead of trapping (this masked the `test_ast` fstring UAF
as silent corruption). Slot bounds make every out-of-bounds store TRAP. PCuABI reservations
are immutable: `posix_memalign` pages cannot be `mprotect`'d (EINVAL) and trimmed mmap pages
cannot be freed (ERESERVATION), so the compaction read barrier requires untrimmed reservation
pages. Slot-bounded forwarding is what makes a moving GC correct on CHERI. (AP53; AP61, AP62,
AP64)

### `gc.c`
**Change type**: conservative-scan tag validation (AP53)
**What**: Add `RBIMPL_GC_CONSERVATIVE_TAGGED(obj)` guarding the *traverse* branch of
`RB_GC_MARK_OR_TRAVERSE` (used only by `ObjectSpace.reachable_objects_from_root`) so a
conservatively-scanned candidate is dereferenced only if it is a valid tagged capability.
**Why**: The traverse path dereferenced a raw scanned stack/register word without the
`cheri_rederive_obj` the normal path applies. An untagged integer that happens to land in a
heap page passed the address-only check and then faulted (CHERITAG). A live heap reference on
CHERI is always a tagged capability, so an untagged scanned word is never a real reference. (AP53)

### `imemo.c`
**Change type**: conservative-scan buffer sizing (AP63)
**What**: In `rb_alloc_tmp_buffer_with_count`, allocate `max(size, cnt*sizeof(VALUE))`.
**Why**: The GC conservatively scans a tmpbuf as `cnt` `VALUE`s (`cnt*16` bytes) but only
`size` bytes were requested (`cnt = ceil(size/16)`, up to 15 bytes short). Byte-precise
purecap `malloc` gives no rounding slack, so the trailing scan overruns the buffer capability
→ CHERIBNDERR when GC marks a live tmpbuf mid-bignum-multiply. (AP63)

### `internal/gc.h`
**Change type**: machine-stack-end capture (AP53)
**What**: Under `__CHERI_PURE_CAPABILITY__`, define `SET_MACHINE_STACK_END` with
`mov %0, csp` (capability stack pointer), not the x-register form.
**Why**: Conservative stack scanning needs the *capability* stack pointer so scanned stack
slots carry valid bounds/tag. (AP53)

### `include/ruby/internal/memory.h`
**Change type**: alignment-assumption removal (AP49, AP36)
**What**: Remove the `__builtin_assume_aligned(dst/src, _Alignof(void*))` (16-byte) hint in
the bulk memcpy helper.
**Why**: Many callers copy 8-byte-aligned integer buffers (e.g. the GC `bits_t` page bitmaps
in `gc_setup_mark_bits`). Asserting 16-byte alignment made the compiler emit 16-byte
capability loads/stores that fault SIGBUS/BUS_ADRALN on those buffers. Plain memcpy already
preserves tags for capability-aligned data. (AP49, AP36)

### Storage-width fixes — pointer-sized words pinned to 64-bit (AP32)

### `vm_core.h`
**Change type**: storage width fix (AP32)
**What**: Define `iseq_bits_t` as `uint64_t` under purecap (was `uintptr_t` = 128-bit).
**Why**: `ISEQ_MBITS_BITLENGTH` became 128 while `ntz_intptr` scans the low 64 bits, so
`iseq_scan_bits` marked the wrong `code[]` slot → CHERIBNDERR in `gc_mark`. (AP32)

### `internal/bits.h`
**Change type**: bit-op width + builtin workaround (AP32, AP50)
**What**: Provide manual `MUL_OVERFLOW_*`/`ADD_OVERFLOW_*` fallbacks operating on `long`/`int`
under purecap instead of `__builtin_*_overflow[_p]` on `__intcap`.
**Why**: `__builtin_mul_overflow` on `__intcap` crashes the Morello clang-14 backend (MULO
node in DAGCombiner); the fixnum overflow checks only need the 64-bit numeric value. (AP32, AP50)

### `internal/hash.h`
**Change type**: storage width fix (AP32)
**What**: Pin `RHASH_AR_TABLE_MAX_SIZE` to 8 and widen the `ar_table` bound/hint word to
`uint64_t`.
**Why**: `RHASH_AR_TABLE_MAX_SIZE = SIZEOF_VALUE` became 16, overflowing the 4-bit
size/bound field and mis-sizing the hint word → silent hash-entry loss (size 16→0). (AP32)

### `hash.c`
**Change type**: storage width fix (AP32)
**What**: Adjust `ar_table` size/bound accessors to the pinned 8-entry / `uint64_t`-hint
layout.
**Why**: Companion to `internal/hash.h`; keeps the small-hash implementation self-consistent
under purecap. (AP32)

### `iseq.h`
**Change type**: non-constexpr immediate encoding
**What**: Encode `CATCH_TYPE_*` enum values as `(i << 1) | RUBY_FIXNUM_FLAG` literals.
**Why**: `INT2FIX` is a function (`address_set`) under purecap, not a constant expression, so
it cannot initialize an enum. (AP15)

### Object flags / shapes packed in `VALUE` flag words (AP33, AP50)

### `include/ruby/internal/fl_type.h`
**Change type**: flag-word helper introduction (AP33, AP50)
**What**: Add `RB_FL_BITS_AND/OR/SET` and `RB_VALUE_ADDR` helpers that perform flag
arithmetic on the capability address (`ptraddr_t`/`uint64_t`), and adjust the shape/embed-len
bit layout so `shape_id` occupies bits 32-63 with no overlap.
**Why**: `flags` is a capability-typed `VALUE`; bitwise `&`/`|`/`^` on two capability operands
trips `-Wcheri-provenance`, and packing `shape_id` into the flag word must not collide with
embed-length bits. (AP33, AP50)

### `method.h`
**Change type**: flag-word op rewrite (AP50)
**What**: Rewrite the `METHOD_ENTRY_*` flag getters/setters to use `RB_FL_BITS_AND/OR/SET`.
**Why**: The raw `&`/`|=` on capability-typed `me->flags` is a provenance-ambiguous operation
on purecap. (AP50)

### `internal/imemo.h`
**Change type**: flag comparison rewrite (AP50)
**What**: Compare imemo type via `RB_VALUE_ADDR(expected_type) == RB_FL_BITS_AND(flags, mask)`.
**Why**: Same capability-typed flag-word masking issue. (AP50)

### `shape.h`, `shape.c`
**Change type**: shape-id packing (AP33)
**What**: Set `SHAPE_FLAG_SHIFT = 32` under purecap and use address-based extraction for the
packed `shape_id`.
**Why**: The shape id shares the flag word with embed-length bits; on the 128-bit flag word
it must live in the upper 32 bits to avoid type-confusion with a T_ARRAY embed-len. (AP33)

### `node.h`, `rubyparser.h`, `parser_bits.h`, `parse.y`
**Change type**: node-flag arithmetic rewrite (AP50)
**What**: Compute `nd_set_line` / `nd_init_type` / node type-mask updates and the parser bit
rotates (`RUBY_BIT_ROTL/ROTR` corrected to a 64-bit rotate) on `ptraddr_t`/`uint64_t`, then
store back into the `VALUE` flags word.
**Why**: `node->flags` is a capability-typed `VALUE`; the `&`/`|` node-tag updates are
provenance-ambiguous, and the old `m=127` rotate mask gave a UB complementary shift on the
64-bit datum. (AP50)

### `vm_callinfo.h`
**Change type**: pointer-tagged callinfo unpack (AP50)
**What**: Add `VM_CI_ADDR`/`VM_CI_FROM_ADDR` (address_get / address_set) and route the
embedded callinfo tag/argc/flag/id extraction through them; relax the `SIZEOF_VALUE==8`
packing assertion under purecap.
**Why**: The callinfo packs data into the address part of a `VALUE`; extracting via the
address avoids provenance warnings and the 64-bit packing-width static assert. (AP50)

### Clean-build provenance / capability-misuse sweep (AP50, AP02)

### `numeric.c`
**Change type**: integer arithmetic on capability operands (AP50)
**What**: Compute `round`/`floor`/`ceil`/`truncate` intermediate arithmetic in `int64_t`
locals.
**Why**: The pure-integer math had capability-typed operands, tripping `-Wcheri-provenance`. (AP50)

### `compile.c`
**Change type**: fixnum increment macro (AP50)
**What**: Fix `FIXNUM_INC` (8 sites) to compute on the address/`uint64_t`.
**Why**: `-Wcheri-provenance` on capability-typed fixnum arithmetic. (AP50)

### `bignum.c`, `addr2line.c`, `io.c`, `st.c`, `vm_eval.c`, `vm_insnhelper.c`, `ractor.c`, `object.c`
**Change type**: provenance-clean bit/flag/hash arithmetic (AP50)
**What**: Cast capability-typed operands through `uint64_t`/`ptraddr_t` for the affected
bitwise/hash/flag computations (e.g. `object.c` `RBASIC(obj)->flags` flag-word update computed
on `uint64_t`), casting back to the storage type on store.
**Why**: These are pure integer/hash/flag computations whose operands happen to be
capability-typed (`VALUE`/`SIGNED_VALUE`/`st_data_t`/`stack_type`); computing via the address
keeps the result correct and silences `-Wcheri-provenance` without stripping any real pointer.
(AP50)

### `thread_pthread.c`
**Change type**: capability-preserving container_of (AP02)
**What**: `thread_sched_waiting_thread` container_of computed via `(char*)w` pointer
arithmetic instead of `(size_t)w`.
**Why**: Casting the pointer to `size_t` strips the capability, yielding an
undereferenceable pointer (cast-from-provenance-free-integer). (AP02)

### `ext/socket/ancdata.c`
**Change type**: capability-preserving thread-func return (AP02)
**What**: `nogvl_recvmsg_func` returns `(void*)(VALUE)ssize` matching the sibling
`nogvl_sendmsg_func` idiom, instead of a bare `(void*)ssize`.
**Why**: Smuggling an `ssize_t` through a `void*` via a bare cast creates a provenance-free
pointer; the `(VALUE)` round-trip keeps it a valid (untagged-but-address-correct) integer
carrier. (AP02)

### st-table hash index width (AP50)

### `include/ruby/st.h`, `st.c`, `parser_st.h`, `parser_st.c`
**Change type**: hash-index storage width (AP50)
**What**: Define `st_data_t` as `unsigned __intcap` (must hold keys that may be `VALUE`s) but
`st_index_t` as `uint64_t` (`SIZEOF_ST_INDEX_T = 8`), and drop the
`SIZEOF_VOIDP == sizeof(st_index_t)` static check.
**Why**: `st_index_t` is a hash value / table index that never carries pointer provenance;
keeping it capability-width tripped `-Wcheri-provenance` on the XOR/multiply/shift hashing.
Keys still round-trip as full capabilities via `st_data_t`. (AP50)

### `internal/rational.h`
**Change type**: hash return type (AP50)
**What**: `rb_rational_hash` returns `st_index_t` (now `uint64_t`) instead of `VALUE`.
**Why**: A hash value is an 8-byte index, not a capability. (AP50)

### String / fstring correctness (AP17, AP31, fstring UAF root fix)

### `string.c`
**Change type**: fstring-table hash-consistency + heap-pointer bounds (AP17, AP31)
**What**: (1) Remove the CHERI clause from the `PRECOMPUTED_FAKESTR_HASH` **read** guard so
`fstring_hash == rb_str_hash` everywhere (matching the write guard, which is inactive under
purecap since `SIZEOF_VOIDP != SIZEOF_LONG`). (2) `STR_HEAP_PTR_BOUNDS_SET` narrows heap
string pointers to their allocation.
**Why**: The read guard read an uninitialised `capa` as a fakestr hash → inconsistent fstring
key hashing → `st_delete` failed to remove swept fstrings → a stale table entry whose slot was
reused by an embedded T_ARRAY → a dangling array returned by the dedup table → embed-len
corruption → GC mark over-read → CHERIBNDERR. Consistent insert/lookup/delete hashing removes
the UAF. The bounds-set gives heap strings precise spatial safety. (AP17, AP31)

### Format / pack / numeric-serialization (AP01, AP07)

### `vsnprintf.c`
**Change type**: `%"PRIsVALUE"` width fix (AP01, AP07)
**What**: Set `INTPTR_FLAG = LONGINT` and `va_arg(ap, VALUE)` for the `PRIsVALUE` conversion
under purecap.
**Why**: `SIZEOF_VOIDP(16) != SIZEOF_LONG/LONG_LONG(8)` left `INTPTR_FLAG=0`, so a `VALUE`
argument was read as an int and a `\v` marker leaked, corrupting every backtrace label (which
blocked the test runner). (AP01, AP07)

### `pack.c`
**Change type**: `j`/`J` directive address width (AP01)
**What**: Use the 8-byte address width (`ptraddr_t`, new `PACK_INTPTR_SIZE`/`PACK_UINTPTR_SIZE`)
for the `j`/`J`/`j!`/`J!` pack and unpack sites.
**Why**: `j`/`J` serialize a pointer-sized *integer*; `sizeof(uintptr_t)==16` on CHERI exceeds
`MAX_INTEGER_PACK_SIZE(8)` → `rb_bug("unexpected integer size for pack: 16")`. Only the numeric
address is serialized, so the 8-byte width is correct. (AP01)
**Note**: `test_pack.rb#test_pack_unpack_jJ` still fails because the upstream test has no
`when 16` branch for `RbConfig::SIZEOF['uintptr_t']==16` — an upstream test gap, not a CHERI
fault (no si_code / crash); documented, not modified.

### `range.c`
**Change type**: non-constexpr immediate
**What**: Introduce a local `const VALUE ONE = INT2FIX(1)` under purecap.
**Why**: `INT2FIX(1)` is not a constant expression when it compiles to `address_set`. (AP15)

### `darray.h`
**Change type**: memcpy target fix
**What**: Correct the dynamic-array grow memcpy to store into the pointer-to-pointer slot.
**Why**: Storing a reallocated capability through the wrong indirection level would write a
16-byte capability to a mistaken location under purecap. (AP15)

### `load.c`
**Change type**: handle serialization width
**What**: Define `SVALUE2NUM`/`NUM2SVALUE` to convert through the 8-byte address component.
**Why**: `VALUE` (16 bytes) is wider than `long long`; feature-index handles are stored as
numbers via the address portion, reconstructed with `address_set`. (AP01, AP15)

### Concurrency / environment (AP06, AP10, AP12, AP51)

### `include/ruby/atomic.h`
**Change type**: capability-width atomics
**What**: Use `__atomic_exchange_n` / `__atomic_compare_exchange_n` builtins directly under
purecap for pointer/`VALUE`-width atomics.
**Why**: `sizeof(void*)/sizeof(VALUE) == 16 != sizeof(size_t) == 8`; the size_t-based atomic
paths are the wrong width for a capability. (AP15)

### `include/ruby/internal/attr/packed_struct.h`
**Change type**: alignment safety
**What**: Make the "unaligned packed struct" attribute a no-op under purecap.
**Why**: Capabilities require 16-byte alignment; packing a struct with capability-bearing
members would produce underaligned loads that clear the tag at runtime. (AP12, AP36)

### `thread_pthread_mn.c`, `thread.c`
**Change type**: poll/ppoll EFAULT retry (AP51)
**What**: On `poll`/`ppoll` returning EFAULT, retry only after the pollfd capability provably
validates (tag set, bounds cover the array, PERMIT_LOAD); remap the IO-wait path to EINTR so
`wait_retryable` retries; a genuine bad address still propagates.
**Why**: On Morello the kernel returns EFAULT when a blocking poll is interrupted by an async
signal and restarted (the pollfd capability in the signal frame is not faithfully
reconstructed) — an errno, not a CHERI si_code. Without the retry, `[BUG] poll errno:14`
aborted the test-all gate. (AP51)

### `missing/dtoa.c`
**Change type**: 16-byte alignment of the Bignum pool (AP12, AP36)
**What**: 16-align the dtoa `Bigint` private pool allocation.
**Why**: The pool stores capability-aligned data; under-alignment clears tags / faults. (AP12, AP36)

### `missing/setproctitle.c`
**Change type**: argv-rewrite bounds clamp (AP17, AP06)
**What**: Clamp the setproctitle argv rewrite to the `argv[0]` capability bounds.
**Why**: The rewrite wrote past `argv[0]`'s bounds (an over-wide write once mis-diagnosed as an
AP14 stack overflow) → CHERIBNDERR. Clamping to the actual bounds is the root fix. (AP17, AP06)

### Test excludes

### `test/.excludes/TestArray.rb`
**Change type**: documented, proven-non-CHERI test exclusions
**What**: Exclude the three `*_over_ary_max` cases with an inline proof.
**Why**: These require an 8-EiB (2^63-byte) allocation precondition that cannot be met on the
test host; they are environmental preconditions, not CHERI faults, and not code weakenings.

## Disabled Features

- **All native extensions** — `openssl`, `psych` (libyaml), `zlib`, `readline`, `fiddle`
  (libffi), `bigdecimal`, and the `-test-/*` internal test extensions: no purecap builds of
  these libraries exist in the musl Morello sysroot.
- **JIT** — YJIT/ZJIT/RJIT and JIT support: no Morello Rust target / incompatible codegen.
- **GMP** — `--without-gmp`: not available purecap; Ruby's built-in Bignum is used.
- **Coroutine assembly** — `--with-coroutine=pthread`: the arm64 coroutine assembly uses
  x-registers, not capability registers (AP10).

## Known Limitations

- **~237 non-passing `make test-all` results are expected and are NOT CHERI faults**
  (verified: zero `si_code=0x[acd]`, zero `[BUG]`/SIGSEGV/SIGABRT/BUS across the whole suite):
  - ~133 disabled-extension `ProxyError`/`LoadError` (all native extensions disabled by design).
  - ~74 `TestAllocation` exact-allocation-count divergences — inherent CHERI ABI: the purecap
    calling convention + 16-byte objects change exact allocation counts (not a crash).
  - ~9-10 `*_memory_leak` RSS-ratio artifacts — 2× object width pushes `rss_after/rss_before`
    past the 2.0 threshold (a footprint artifact, not a leak).
  - ~20 minor environmental (RDoc/ripper/socket/resolv; the `test_pack_unpack_jJ` upstream
    `when 16` gap; the excluded-with-proof `*_over_ary_max` 8-EiB preconditions).
- **`test_gc_compact.rb#test_ast_compacts`** — a single failure caused by a verbose-parse
  stderr artifact (PRISM "assigned but unused variable" warnings captured by
  `assert_separately`), proven independent of GC/CHERI.
- **Cross-compile**: `false` — the port was built and fully tested natively; no cross-compile
  caveats apply.
- **New anti-patterns**: the four new patterns above were assigned AP61–AP64 by the Phase-8
  guide-updater and are recorded in `project.yaml` `anti_patterns`.
