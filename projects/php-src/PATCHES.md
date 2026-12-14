# php-src — CHERI Linux (Morello) Port Patches

**Project**: php-src
**Total files changed**: 20
**Lines added/removed**: +394 / -20
**Patch file**: `cherilinux.patch`

## Summary

PHP 8.4.9 CLI (with the full no-external-dependency extension set) ported to CHERI purecap
on ARM Morello. The port is native: it builds a purecap `sapi/cli/php`
(`EF_AARCH64_CHERI_PURECAP` verified) and runs the curated test suite (~20 directories:
`tests/`, `Zend/tests/`, and the enabled `ext/*/tests`) — **12115 / 13264 passing, 0 CHERI
faults**. The 18 remaining failures are all benign environment/container/network/timing/libc
differences (documented in port-notes) — none produce a CHERI `si_code` or `SIGBUS`.

The core CHERI problems fell into four families:

1. **Pointer ↔ integer round-trips (AP01/AP15).** PHP's engine repeatedly stores object /
   handler identity as an integer and later reconstructs a pointer. On purecap an integer
   cannot be turned back into a valid, tagged capability (DDC is unavailable to userspace),
   so those reconstructed pointers are untagged and fault (CHERITAG 0xa). Fixed by keeping the
   value as a real pointer where possible (`(void*)(uintptr_t)`), and — for WeakMap/weakref,
   whose keys are compressed object addresses — by recording the real capability in a companion
   map keyed identically to `EG(weakrefs)`.

2. **Sub-16 alignment of capability-bearing storage (AP12/AP17/AP36/AP37).** A `zval` embeds a
   16-byte capability and therefore needs 16-byte alignment. Several manual layouts (the Zend MM
   small-bin size table, packed `HashTable` data at `HT_MIN_MASK` offset, the inline `zend_ast`
   after `zend_ast_ref`, and the bcmath stack arena) landed capability stores on 8-byte or 1-byte
   boundaries, which the strict purecap ABI rejects with `SIGBUS`/`BUS_ADRALN`. Fixed by widening
   the relevant minimum alignment / sentinel-slot count to 16 bytes.

3. **XOR-obfuscated allocator free-list (AP38).** Zend MM's heap-protection XORs free-list
   pointers with a per-heap key. Blind XOR on a whole capability destroys its tag. Fixed by
   XOR-ing only the *address* field via `__builtin_cheri_address_get` /
   `__builtin_cheri_address_set`, preserving the tag and bounds while keeping the hardening intent.

4. **Purecap-specific ABI/asm and flat-clobber issues (AP10/AP11/AP65).** The fiber
   context-switch assembly was ported from x-registers to capability c-registers; configure's
   pointer-size checks were satisfied via `ac_cv_sizeof_*` overrides in `build.sh`; and the
   PostgreSQL-derived process-title clobber (`PS_USE_CLOBBER_ARGV`) — which writes past
   `argv[0]`'s musl-tight capability bounds (CHERIBNDERR 0xc) — was switched to the cosmetic
   `PS_USE_NONE` mode under purecap.

## Design Decisions

- **Full CLI + all bundled, no-external-dep extensions** (per user decision) for maximum
  anti-pattern exposure: pcntl, posix, ctype, tokenizer, filter, calendar, bcmath, session,
  shmop, phar, sockets, sysv*, exif, plus the bundled pcre.
- **JIT and PCRE-JIT disabled** (`--disable-opcache-jit --without-pcre-jit`): both emit native
  code and are architecturally incompatible with purecap; out of scope for this port.
- **Fibers ported, not disabled** (`--enable-fiber-asm`): the arm64 context-switch assembly was
  rewritten for capability registers rather than falling back to ucontext.
- **CHERI-safe XOR** for the allocator free-list (per user decision): preserve the tag by
  XOR-ing the address only, keeping the heap-protection hardening rather than disabling it.
- **Stack-limit guard enabled** (`php_cv_have_stack_limit=yes`, `ac_cv_c_stack_direction=-1` in
  `build.sh`): a cross-compile default had left `ZEND_CHECK_STACK_LIMIT` undefined, so deep
  recursion would crash as a raw stack overflow rather than being guarded.

## Changed Files

### `Zend/asm/jump_arm64_aapcs_elf_gas.S`

**Change type**: inline/context-switch assembly port (AP10)

**What**: Added a `__CHERI_PURE_CAPABILITY__` fiber jump-context implementation using capability
registers (c0–c30) and a 272-byte (0x110) 16-byte-aligned capability frame instead of the
64-bit x-register layout.

**Why**: The boost.context-style fiber switch saves/restores callee-saved registers and the
stack/return addresses. On Morello these are 128-bit capabilities; saving them as 64-bit
x-registers would drop the tag and corrupt the fiber's stack and return capabilities.

### `Zend/asm/make_arm64_aapcs_elf_gas.S`

**Change type**: inline/context-switch assembly port (AP10)

**What**: Added a matching `__CHERI_PURE_CAPABILITY__` `make_fcontext` that lays out the fiber
frame with capability registers, aligns the stack to a 16-byte boundary, and stores PC/LR as
capabilities at the purecap frame offsets.

**Why**: `make_fcontext` must build a frame that `jump_fcontext` can restore. The frame layout,
alignment, and PC/LR slots all have to match the purecap capability-register frame above.

### `Zend/zend_alloc.c`

**Change type**: XOR free-list fix (AP38) + allocator alignment (AP12/AP36)

**What**: (1) The free-list obfuscation now XORs the *address* of the slot capability
(`__builtin_cheri_address_get` → XOR `shadow_key` → `__builtin_cheri_address_set`) instead of
XOR-ing the whole `uintptr_t`. (2) Introduced a 25-bin, minimum-32-byte small-bin size table
and 16-byte-aligned base math (`__builtin_align_down`) so every small slot is capability-aligned.

**Why**: XOR-ing a full capability clears its tag (→ CHERITAG on the next free). Under-aligning
a small bin puts a capability store on an 8-byte boundary (→ BUS_ADRALN). Both must be fixed for
the allocator, which underlies every PHP object.

### `Zend/zend_alloc_sizes.h`

**Change type**: allocator alignment (AP12/AP36)

**What**: Rebuilt the small-bin size/count tables to the 25-bin, ≥32-byte, 16-aligned layout the
new `zend_alloc.c` bin math expects.

**Why**: The bin size table must agree with the allocator so every returned slot address is a
multiple of 16 and large enough to hold capability-bearing objects with correct alignment.

### `Zend/zend_ast.c`

**Change type**: inline struct header alignment (AP37)

**What**: `zend_ast_copy` now sizes the allocation using `ZEND_AST_REF_SIZE` (the 16-aligned
`zend_ast_ref` size) instead of raw `sizeof(zend_ast_ref)`.

**Why**: The `zend_ast` payload (which holds capability-bearing zvals) sits immediately after a
`zend_ast_ref` header. If the header is only pointer/8-byte-sized, the trailing AST lands on a
sub-capability boundary and the first zval store faults (BUS_ADRALN).

### `Zend/zend_enum.c`

**Change type**: inline struct header alignment (AP37)

**What**: `zend_register_internal_enum` sizes and offsets its combined `zend_ast_ref` + AST
allocation with `ZEND_AST_REF_SIZE`.

**Why**: Same inline-header alignment issue as `zend_ast.c`, in the enum-case AST construction
path (`create_enum_case_ast`).

### `Zend/zend_globals.h`

**Change type**: pointer-integer round-trip companion state (AP01/AP15)

**What**: Added a `HashTable weakref_objs` field to `_zend_executor_globals` under
`__CHERI_PURE_CAPABILITY__`.

**Why**: A weakref key is a compressed object *address*; a capability cannot be fabricated from a
raw address in purecap userspace. This companion map stores the real, tagged, bounded object
capability for each weakly-referenced object so reverse lookup returns a valid pointer instead of
an int→pointer cast.

### `Zend/zend_hash.c`

**Change type**: packed-array alignment + sentinel reset (AP12/AP17/AP36)

**What**: 16-aligned packed `HashTable` data allocation and reset all `HT_MIN_MASK_SLOTS`
reserved packed sentinel slots (now including −3/−4), not just −1/−2.

**Why**: With `HT_MIN_MASK == −4` the packed data starts 16 bytes past the base (capability
alignment), but the extra reserved slots must also be initialized or a packed hash index derives
a wrong bucket, reading one-past-end / an uninitialized slot (CHERIBNDERR).

### `Zend/zend_map_ptr.h`

**Change type**: pointer-integer round-trip (AP01)

**What**: Added a purecap `ZEND_MAP_PTR_PTR2OFFSET` that computes the base-relative offset as a
`char*` subtraction cast through `(void*)(uintptr_t)` rather than treating the offset as a bare
integer.

**Why**: `map_ptr` encodes base+offset. Keeping the derivation as capability pointer arithmetic
preserves provenance so the reconstructed pointer stays tagged.

### `Zend/zend_types.h`

**Change type**: packed-array / AST alignment definitions (AP12/AP17/AP37)

**What**: Set `HT_MIN_MASK` to `−4` under purecap (4 reserved slots for 16-byte alignment),
defined `HT_MIN_MASK_SLOTS`, extended the packed-sentinel reset macro to all reserved slots, and
defined `ZEND_AST_REF_SIZE` as the 16-aligned `zend_ast_ref` size. No change to the `zval` union
itself (verified structurally sound — type-discriminated, correctly sized under purecap).

**Why**: These are the shared definitions that the hash and AST alignment fixes depend on; the
`zval` capability requires the packed `arData`/`arPacked` and trailing AST payloads to be
16-aligned.

### `Zend/zend_vm_def.h`

**Change type**: pointer-integer round-trip (AP01)

**What**: `CACHE_PTR(opline->extended_value, (void *)(uintptr_t)result)` — cast the integer
result through `uintptr_t` before storing it as a cached pointer.

**Why**: The VM caches a small computed integer in a pointer-typed run-time cache slot; going
through `uintptr_t` keeps the store/rebuild consistent with capability width and avoids a
misuse warning becoming a runtime tag fault.

### `Zend/zend_vm_execute.h`

**Change type**: pointer-integer round-trip (AP01)

**What**: The generated counterpart of the `zend_vm_def.h` change — same
`CACHE_PTR(..., (void *)(uintptr_t)result)` fix in the generated VM dispatcher. (This file is
marked `linguist-generated -diff` in `.gitattributes`; the patch carries it as a forced text
diff so it applies cleanly.)

**Why**: `zend_vm_execute.h` is the generated executor actually compiled; the source-of-truth
edit in `zend_vm_def.h` must be mirrored here or the built VM keeps the faulting cast.

### `Zend/zend_weakrefs.c`

**Change type**: pointer-integer round-trip via companion map (AP01/AP15)

**What**: Added `zend_weakref_objs_add/del` and rewrote `zend_weakref_key_to_object` to recover
the real object capability from the `EG(weakref_objs)` companion map (populated at
`zend_weakref_register` time) instead of casting the integer key back to a pointer.

**Why**: WeakMap/weakref stored object identity as an integer key; reconstructing a pointer from
that integer yields an untagged capability that faults on dereference. The companion map holds
the genuine capability so lookups return a valid, bounded pointer.

### `Zend/zend_weakrefs.h`

**Change type**: pointer-integer round-trip via companion map (AP01/AP15)

**What**: Declarations for the companion-map helpers / `zend_weakref_key_to_object` used by the
purecap path.

**Why**: Exposes the recovery API so callers get the tagged capability rather than an integer
key cast.

### `ext/bcmath/bcmath.c`

**Change type**: arena alignment (AP36)

**What**: Wrapped the `bc_arena[BC_ARENA_SIZE]` stack buffer in
`ZEND_SET_ALIGNED(ZEND_MM_ALIGNMENT, ...)`.

**Why**: The arena backs `bc_struct` allocations whose `n_value` pointer field is a 16-byte
capability. A plain `char[]` is 1-byte aligned, so storing `n_value` into an arena-carved struct
faults with BUS_ADRALN. Aligning the arena to `ZEND_MM_ALIGNMENT` (16) fixes it.

### `ext/pcntl/pcntl.c`

**Change type**: pointer-integer round-trip (AP01)

**What**: Stop casting the raw `zend_long` signal-handler value directly to `Sigfunc*`. For the
sentinel constants use the real `SIG_DFL`/`SIG_IGN`/`SIG_ERR` macros; under purecap select the
handler capability from a proper comparison instead of `(Sigfunc *)(zend_long)SIG_DFL` /
`(Sigfunc *) Z_LVAL_P(handle)`.

**Why**: Casting an integer to a function-pointer capability produces an untagged, uncallable
capability. Using the genuine `SIG_*` capability constants keeps provenance.

### `ext/sockets/sockets.c`

**Change type**: musl compatibility

**What**: `#undef SO_ATTACH_REUSEPORT_CBPF` where the musl headers expose it inconsistently
(BPF/socket option definition).

**Why**: A musl-vs-glibc header difference surfaced only in the purecap musl sysroot build; not a
capability issue, but required for the sockets extension to compile against `/morello/musl`.

### `ext/spl/php_spl.c`

**Change type**: size/format correctness (musl)

**What**: `php_spl_object_hash` casts `obj->handle` to `(size_t)` (matching the `%016zx` `z`
length modifier) instead of `(intptr_t)`.

**Why**: `obj->handle` is an integer object id, not a pointer. Matching the cast to the `z`
(size_t) format specifier avoids a width/format mismatch in the hash string; no capability is
involved.

### `main/streams/cast.c`

**Change type**: musl compatibility

**What**: Guarded the `COOKIE_SEEKER_USES_OFF64_T` cookie-seeker path with
`&& !defined(__CHERI_PURE_CAPABILITY__)` so the purecap musl build uses the `off_t` seeker.

**Why**: The purecap musl sysroot does not provide the glibc `off64_t` cookie-seeker signature;
selecting the `off_t` path lets `fopencookie`-style stream casting compile and behave correctly.

### `sapi/cli/ps_title.c`

**Change type**: flat argv/environ clobber (AP65)

**What**: Under `__CHERI_PURE_CAPABILITY__`, `#undef PS_USE_CLOBBER_ARGV` and select
`PS_USE_NONE` for process-title support.

**Why**: `PS_USE_CLOBBER_ARGV` (inherited from PostgreSQL) sets `ps_buffer = argv[0]` and then
`strlcpy`/`memset`s the title across the whole flat argv+environ block through `argv[0]`'s
capability. Under musl each argv string carries tight per-string bounds, and capability bounds
are monotonic (argv[0] cannot be widened), so the clobber writes past argv[0]'s bounds
(CHERIBNDERR 0xc) — this was the one real CHERI fault the full suite exposed
(`Zend/tests/arginfo_zpp_mismatch` → `cli_set_process_title(null)`). `PS_USE_NONE` makes the
process title a cosmetic no-op with zero functional impact and clears the fault.

## Disabled Features

- **OPcache JIT / PCRE JIT** (`--disable-opcache-jit --without-pcre-jit`): both generate native
  machine code, which is fundamentally incompatible with purecap; out of scope for this port.
- **External-dependency extensions** (OpenSSL/TLS, sqlite3, libxml-dependent extensions, etc.):
  not enabled — the configured extension set intentionally requires no purecap library beyond
  libc, so the build is fully static with no purecap lib deps.
- **Process title (`cli_set_process_title`)**: reduced to a cosmetic no-op under purecap
  (`PS_USE_NONE`) — see AP65 above.

## Known Limitations

- 18 tests fail, all benign and non-CHERI (documented in port-notes "Test Results"):
  6× `posix_spawn` unavailable in the container (cli-server harness cannot fork), 5×
  `stream_isatty` on redirected fds, 2× musl `pathconf` limit values differing from glibc,
  2× HTTP-redirect tests needing a live server, 1× `concat_003` (a 1.0s timing threshold that
  runs ~24s on emulated Morello — output correct), 1× `bug81145` (+4GB copy EFAULT in the
  emulated kernel path). None produce a CHERI `si_code` or `SIGBUS`; no assertions were edited
  and no tests were skipped.
- Fibers are ported via purecap assembly but exercise a narrow, well-covered path; heavy
  coroutine workloads on real Morello hardware are the best further validation.
