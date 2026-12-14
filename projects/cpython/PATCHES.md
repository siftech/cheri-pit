# cpython — CHERI Linux (Morello) Port Patches

**Project**: cpython (CPython 3.13.3)
**Total files changed**: 42
**Lines added/removed**: +676 / -57
**Patch file**: `cherilinux.patch`

## Summary

CPython is ported to CHERI purecap (ARM Morello, Linux/musl) as a self-hosted build: a native
host Python 3.13 is built first (Argument Clinic / `freeze_module` and the native same-ref test
oracle), then the purecap interpreter is cross-built with `--with-build-python`. The source
changes address the full set of CHERI pointer-safety problems that surface across the interpreter
core, the object layer, and the re-enabled `ctypes` / `multiprocessing` extensions:

- **AP54** — cross-module dynamic symbol references are not tag-set by the musl purecap dynamic
  linker, so extension `.so`s fault on import (`R_MORELLO_GLOB_DAT` to a main-exe `.rodata`
  symbol loads an untagged capability). All extension and C-API test modules are built **static**.
- **AP11** — pointer-size `#if SIZEOF_VOID_P == …` format-code cascades had no 16-byte arm and hit
  `#error`; CHERI arms were added.
- **AP37 / AP12** — struct fields and arena/dict/dtoa/tracemalloc allocations that hold a
  `PyObject*` must be 16-byte aligned (a capability's alignment), not 8.
- **AP50** — bitwise ops performed on two capability-typed `uintptr_t` operands are provenance-
  ambiguous; operands are reduced to `ptraddr_t` for the arithmetic.
- **AP49** — `memcpy`/underaligned loads of capability-bearing slots are hinted 16-byte aligned or
  reduced to address-only copies where the stored value is an address, not a live capability.
- **AP01 / AP35 / AP15 / AP81** — integer→pointer round-trips that destroy provenance on a
  **null-DDC** platform (AP81: Morello-Linux/musl's DDC is NULL(tag=0), so there is no authority
  to rebuild a pointer from a bare integer) are replaced by threading the **live** capability
  through the data path: a `PyCapsule` for the `ctypes` dlopen handle (one fix cleared ~20
  `test_ctypes` submodules), and an `ident → pthread_t` companion map for the thread APIs. The
  bare-int-address ctypes APIs (`from_address(int)`, `PyLong_AsVoidPtr(int)`) are the unfixable
  AP81-fundamental sub-case — documented, not patched. The libffi closure/variadic residue
  (AP82) and the perf-trampoline platform limitation (AP83) live in `build.sh`, not this patch.
- **AP59** — `ctypes.c_size_t` width derivation that assumed `sizeof(void*)` is a `size_t` proxy.
- **AP10** — plain-aarch64 assembly (`asm_trampoline.S`, and libffi's `sysv.S`) does not assemble
  under `-mabi=purecap`.

The adaptive specializer stays disabled (`ENABLE_SPECIALIZATION=0`, AP12 — see Design Decisions).

## Design Decisions

- **All extension modules static (`Modules/Setup.local`).** The decisive AP54 fix: under the musl
  purecap dynamic linker a cross-module `R_MORELLO_GLOB_DAT` reference to a main-executable
  `.rodata` symbol (e.g. `Py_Version`) loads with tag=0 and faults on import. Built-in modules use
  PC-relative references and have no such relocation. This also covers the re-enabled
  `_ctypes`/`_multiprocessing`/`_posixshmem`.
- **libffi is an EXTERNAL dependency built INLINE in `build.sh`, never in `cherilinux.patch`.**
  `ctypes` needs libffi, which is not in the purecap musl sysroot. Upstream libffi's
  `src/aarch64/sysv.S` is plain-aarch64 asm (AP10) and does not assemble under `-mabi=purecap`, so
  `build.sh` clones the CHERI-aware fork `CTSRD-CHERI/libffi @ v3.4.4-cheriabi`
  (`cafc784af4911edb8ea5796b296ec5d25c2d2be5`) and applies its CHERI closure-enablement edits
  inline (the `infra/deps/build-expat.sh` pattern). None of these libffi edits appear in
  `cherilinux.patch` (which is CPython-source-only).
- **Adaptive specializer disabled (`ENABLE_SPECIALIZATION=0`).** Inline caches are `uint16_t`
  slots interleaved into the adaptive bytecode at 2-byte `_Py_CODEUNIT` granularity; a correct
  restore requires widening every pointer-bearing cache slot to 16 bytes AND guaranteeing 16-byte
  alignment inside the interleaved bytecode stream — an upstream-scale, behavior-diverging
  bytecode-format redesign with zero correctness benefit (specialization is only a speed
  optimization). Shipped disabled by user decision.
- **`multiprocessing` + `_posixshmem` re-enabled.** The wip-era AP40 (MAP_SHARED strips tags)
  disable was over-applied: neither C extension stores a capability in shared memory (`_posixshmem`
  wraps `shm_open`/`shm_unlink`; `_multiprocessing` provides POSIX named semaphores). Re-enabled
  and swept clean of `-Wcheri` warnings.
- **`zlib` dependency.** The `zlib` extension is built static and needs `libz.a` + `zlib.h` in the
  sysroot; the Dockerfile installs the `zlib` library port via `build-dep.sh zlib`.

## Changed Files

### Static-link policy & runtime section (AP54)

#### `Modules/Setup.local`
**Change type**: build configuration (gitignored upstream; captured in the recipe).
**What**: forces all extension modules and the C-API test modules
(`_testcapi`/`_testinternalcapi`/`_testbuffer`/`_testlimitedcapi`/`_testclinic`/
`_testexternalinspection`/`_xxtestfuzz`) to build `*static*` (built-in).
**Why**: the musl purecap dynamic linker does not set capability tags on cross-module
`R_MORELLO_GLOB_DAT` references to main-executable `.rodata` symbols, so dynamically-loaded
extensions fault on import. Built-in references are PC-relative. This cleared an import crash that
propagated to ~47 test files. The file is gitignored upstream and is force-added so the build
reproduces.

#### `Python/pylifecycle.c`
**Change type**: section-attribute guard.
**What**: guards the `_PyRuntime` `.PyRuntime` section attribute under CHERI.
**Why**: the custom section placed `_PyRuntime` such that its embedded capabilities were not
tag-initialized (CHERITAG tag=0 on a global). (AP54)

### Pointer-size format cascades (AP11)

#### `Include/longobject.h`
**What**: adds a `__CHERI_PURE_CAPABILITY__ && SIZEOF_VOID_P == 16` arm to the
`_Py_PARSE_INTPTR`/`_Py_PARSE_UINTPTR` cascade (`"L"`/`"K"`).
**Why**: the cascade only matched `void*` against `int`/`long`/`long long` and hit `#error` for a
16-byte capability. (AP11)

#### `Modules/_multiprocessing/multiprocessing.h`
**What**: adds a 16-byte arm defining `F_POINTER="K"` / `T_POINTER=T_ULONGLONG`.
**Why**: the format-code cascade had no 16-byte case and errored out, blocking the
`_multiprocessing` build (and `semaphore.c` / clinic downstream). (AP11)

### Capability alignment (AP37 / AP12)

#### `Include/internal/pycore_dict.h`
**What**: aligns `_DK_ENTRIES` to 16 bytes.
**Why**: dict entries hold `PyObject*` keys/values that require 16-byte capability alignment. (AP37)

#### `Objects/dictobject.c`
**What**: adds alignment padding to the dict keys allocation.
**Why**: companion to `pycore_dict.h` — keeps the `PyDictKeyEntry` array 16-byte aligned. (AP37)

#### `Include/internal/pycore_dtoa.h`, `Python/dtoa.c`
**What**: aligns the dtoa `Bigint`/freelist storage to 16 bytes.
**Why**: dtoa's pool blocks embed pointers that must stay capability-aligned. (AP37)

#### `Include/internal/pycore_tracemalloc.h`
**What**: on CHERI, does not `#pragma pack` `struct tracemalloc_frame`.
**Why**: packing to 12 bytes misaligns the `PyObject *filename` capability field, trapping on
load/store. (AP37)

#### `Python/pyarena.c`
**What**: raises arena `ALIGNMENT` from 8 to 16.
**Why**: arena-allocated objects include `PyObject*`-bearing structs needing 16-byte alignment.
(AP12 — distinct from the disabled specializer.)

#### `Include/internal/pycore_qsbr.h`
**What**: widens the `_qsbr_pad` false-sharing padding from 64 to 128 bytes on CHERI.
**Why**: `_qsbr_thread_state` holds three pointers (16 bytes each) plus scalars and now exceeds 64
bytes; a 64-byte pad would be negative. (AP37-adjacent struct-size)

### Provenance-ambiguous bit operations (AP50)

#### `Include/internal/pycore_ceval.h`, `Python/ceval_gil.c`
**What**: the `eval_breaker` bit tests/sets cast both `uintptr_t` operands to `ptraddr_t` before
the bitwise op.
**Why**: `&`/`|` on two capability-typed operands is provenance-ambiguous on CHERI; the result is
an integer flag, not a derived pointer. (AP50)

#### `Include/internal/pycore_gc.h`
**What**: `_PyGCHead_SET_PREV` extracts the low flag bits as `ptraddr_t` and ORs them onto the
`uintptr_t` prev pointer.
**Why**: avoids a binary op on two capability-typed operands while preserving the prev capability's
provenance. (AP50)

#### `Include/internal/pycore_long.h`
**What**: `_PyLong_BothAreCompact` casts both `lv_tag` operands to `ptraddr_t` before OR.
**Why**: `lv_tag` is `uintptr_t` (capability-typed); the comparison needs only its integer
value. (AP50)

#### `Include/internal/pycore_pyhash.h`
**What**: `_Py_HashPointerRaw` hashes `__builtin_cheri_address_get(ptr)` (a `ptraddr_t`) instead of
casting the 128-bit capability to the 8-byte `Py_hash_t`.
**Why**: hashing must use the 64-bit address, not the whole capability, and must not truncate a
capability into a smaller integer. (AP50/AP07 family)

#### `Modules/_elementtree.c`
**What**: `JOIN_SET` / `JOIN_GET` cast each `uintptr_t` operand to `uint64_t` for the tag-bit op.
**Why**: the join flag is packed into a pointer's low bit; the bitwise op is address-only. (AP50)

### Underaligned / address-only capability loads (AP49)

#### `Include/internal/pycore_code.h`
**What**: `ENABLE_SPECIALIZATION=0`; `read_obj`/`write_obj` do an address-only copy for the
inline-cache slot.
**Why**: with the specializer off the `uint16_t descr[4]` slot is 8 bytes and cannot store a live
16-byte capability; the copy carries only the address. Also clears the 8 generated_cases.c.h
`read_obj` sites. (AP12/AP49)

#### `Modules/_sre/sre_lib.h`
**What**: `__builtin_assume_aligned` on the 16-byte-aligned `data_stack`.
**Why**: the regex data stack stores capabilities; the compiler needs the alignment hint for a
tag-preserving load/store. (AP49)

#### `Objects/memoryobject.c`
**What**: the `'P'` format cases do an address-only copy.
**Why**: memoryview `'P'` values are integer addresses, not live capabilities. (AP49)

#### `Modules/_struct.c`
**What**: `nu_void_p`/`np_void_p` serialize address-only.
**Why**: `struct`'s `'P'` pack/unpack moves an address through a byte-aligned buffer, not a live
capability. (AP49)

#### `Modules/expat/xmltok.c`
**What**: uses a typed `&e->normal` destination for the encoding store.
**Why**: the function-pointer store was underaligned for a capability. (AP49)

#### `Include/internal/pycore_call.h`, `Objects/call.c`
**What**: the vectorcall-slot `memcpy` source is `__builtin_assume_aligned` to
`_Alignof(vectorcallfunc)`.
**Why**: the vectorcall function-pointer field is 16-byte aligned within the object; the hint
yields a tag-preserving capability load. (AP49)

#### `Include/internal/pycore_obmalloc.h`
**What**: adds a CHERI arm to the obmalloc radix tree (`POINTER_BITS 64`, `IGNORE_BITS 0`,
interior nodes).
**Why**: `void*` is a 128-bit capability but the virtual address space is still 64-bit; the radix
tree must key on the 64-bit address. (AP49-adjacent)

### Provenance-free integer→pointer casts (AP01)

#### `Objects/longobject.c`
**What**: drops the dead provenance-free int→ptr cast in the `PyLong_AsVoidPtr` tail.
**Why**: a pointer rebuilt from a bare integer is untagged on a null-DDC platform. (AP01)

#### `Objects/typeobject.c`
**What**: stores the managed-static index in a pointer slot via a tagged capability.
**Why**: the index was cast directly into a `PyObject*` slot, producing an untagged pointer. (AP01)

#### `Python/crossinterp_data_lookup.h`
**What**: routes the int→ptr conversion through a tagged capability.
**Why**: preserves provenance across the cross-interpreter data lookup. (AP01)

#### `Python/perf_jit_trampoline.c`
**What**: writes from the `code_addr` capability rather than the integer `base`.
**Why**: the write target must carry provenance. (AP01) Note: the perf trampoline is
platform-disabled at runtime (see Known Limitations); the file otherwise matches upstream.

#### `Modules/_testexternalinspection.c`
**What**: routes `/proc/<pid>/maps` addresses int→ptr through a tagged capability.
**Why**: addresses parsed from text have no provenance; they are re-derived against a live
capability. (AP01)

#### `Include/internal/pycore_pymem.h`
**What**: `_PyMem_IsPtrFreed` compares `__builtin_cheri_address_get(ptr)` against the debug
fill patterns.
**Why**: the comparison needs the 64-bit address, not the whole capability. (AP01/AP15 family)

### ctypes dlopen handle as a capability (AP01 / AP35 / AP59 — SYSTEMIC)

#### `Modules/_ctypes/_ctypes.c`
**What**: `py_dl_open` returns a `PyCapsule` carrying the real `void*` dlopen handle
(`_ctypes_dlhandle_new`), recovered via `_ctypes_dlhandle_get` at every `dlsym`/`in_dll`/`dlclose`
site; `__builtin_assume_aligned` on the 16-aligned `b_value`.
**Why**: previously the CDLL `_handle` was a Python `int` → `PyLong_AsVoidPtr(int)` produced an
untagged pointer → `dlsym`/`dll.func` faulted. This threads the **live** handle capability through
the data path. One root-cause fix that cleared ~20 `test_ctypes` submodules (the plain `dll.func`
idiom) and the `multiprocessing`/`subprocess`/`concurrent.futures` spawned-child cluster. Off-CHERI
it returns a `PyLong`, behavior identical. (AP01/AP35)

#### `Modules/_ctypes/callproc.c`
**What**: recovers the dlopen-handle capability via `_ctypes_dlhandle_get` at the
`dlsym`/`in_dll`/`dlclose` call sites.
**Why**: companion to the `_ctypes.c` capsule. (AP01/AP35)

#### `Modules/_ctypes/ctypes.h`
**What**: declarations for the dlopen-handle capsule helpers.
**Why**: shared between `_ctypes.c` and `callproc.c`. (AP01/AP35)

#### `Modules/_ctypes/cfield.c`
**What**: `P_set` forms the pointer from a 64-bit address mask on purecap (mirroring
`PyLong_AsVoidPtr`); `z_set`/`Z_set` route int→ptr through a tagged capability.
**Why**: `long long` is narrower than `void*` on CHERI; the no-16-byte `#error` cascade needed a
CHERI arm, and the derivations must preserve provenance. (AP35/AP01)

#### `Lib/ctypes/__init__.py`
**What**: defines `c_size_t`/`c_ssize_t` from the `c_ulong` width on purecap.
**Why**: `sizeof(c_void_p)` is 16, which matches no integer type, so the size-match loop left
`c_size_t` undefined (NameError on `import ctypes`). `sizeof(void*)` is not a `size_t` proxy on
CHERI. (AP59)

### pthread_t companion map (AP01 / AP15 — SYSTEMIC)

#### `Include/internal/pycore_pythread.h`
**What**: declarations for the `ident → pthread_t` companion map.
**Why**: shared across the thread/signal/time modules. (AP15)

#### `Python/thread_pthread.h`
**What**: an `ident → pthread_t` companion map, populated at thread start and once per thread from
`get_ident`, recovered via `_Py_pthread_ident_to_handle`.
**Why**: `pthread_t` is capability-typed on musl purecap; CPython stored it as an integer thread
ident, destroying provenance. The map keeps the live capability. (AP01/AP15)

#### `Modules/signalmodule.c`
**What**: recovers the live `pthread_t` for `pthread_kill` via `_Py_pthread_ident_to_handle`.
**Why**: the earlier `(pthread_t)(uintptr_t)id` cast was still provenance-free and faulted in musl
(SEGV_CPERR). Clears `test_signal`/`test_wsgiref`. (AP01/AP15)

#### `Modules/timemodule.c`
**What**: recovers the live `pthread_t` for `pthread_getcpuclockid` via
`_Py_pthread_ident_to_handle`.
**Why**: same provenance-free cast as `signalmodule.c`; clears `test_time`. (AP01/AP15)

### multiprocessing (AP01)

#### `Lib/multiprocessing/sharedctypes.py`
**What**: passes the live ctypes object to `memset`, not `ctypes.addressof(obj)`.
**Why**: `addressof` returns a bare int → an untagged `c_void_p`; passing the live object keeps
provenance. Identical behavior off CHERI. (AP01)

### Assembly (AP10)

#### `Python/asm_trampoline.S`
**What**: guards the trampoline for the aarch64/purecap target.
**Why**: the hand-written trampoline must assemble under `-mabi=purecap`. (AP10)

## Disabled Features

- **Adaptive specializer** (`ENABLE_SPECIALIZATION=0`, AP12) — architectural inline-cache redesign,
  zero correctness benefit; shipped disabled by user decision.
- **mimalloc** (AP38), **readline**, **`_uuid`** — not requested in scope; disabled with
  justification.
- **perf stack trampoline** (`PY_HAVE_PERF_TRAMPOLINE` undefined via `build.sh`) — the mmap'd JIT
  trampoline cannot be granted the Morello Executive permission from userspace (same class as the
  libffi closures). `sys.activate_stack_trampoline` raises cleanly; `-Xperf` is a no-op;
  `test_perf_profiler` SKIPs. `perf_jit_trampoline.c` is otherwise at upstream.

## Known Limitations

The port holds the user's completion bar — **0 PORT-CAUSED CHERI faults** across the full
~470-module suite (verify-test.sh full partitioned gate, independently reproduced; 469/511
passing per the authoritative port-notes header). The remaining failing files are documented
residue, **not** port faults. Classification is per the port-notes
*"Test Results & Failure Classification (Phase 5 final — cycle 25, AUTHORITATIVE)"* section.

### CHERI-fault residue (all NON-port-caused, per-subtest signature-proven)

- **BLOCKED-ON-DEP — libffi (16 faults).** The external `CTSRD-CHERI/libffi` fork has two
  Morello-Linux bugs with no in-tree remedy: (1) a **closure epilogue** bug — `csp` returns
  untagged across the closure inner call (`ffi_closure_SYSV`, entered via its mmap'd anonymous-exec
  trampoline), breaking `CFUNCTYPE` callbacks; (2) a **variadic** `ffi_call` ↔ musl `va_arg`
  (`pop_arg`/`printf_core`) bug. Scoped to the ctypes/capi partition. Closures:
  `test_ctypes.{callbacks,refcounts,random_things,simplesubclasses,memfunctions,code}`; variadic:
  `test_capi.{exceptions,sys,unicode}`, `test_ctypes.python_api`, `test_bytes`. **All libffi edits
  live inline in `build.sh`** (external dep), never in `cherilinux.patch`. A static-trampoline swap
  and Executive-mode were both proven non-fixes.
- **CHERI-FUNDAMENTAL — bare-integer-address ctypes APIs (5 faults).** A bare integer address
  carries no provenance on this null-DDC platform; unfixable by design. DESELECTION-proven (removing
  exactly the subtest leaves the file CHERI-clean; non-integer siblings pass):
  `test_numbers.{int,float,char}_from_address`, `test_arrays.{from_address,from_addressW}`,
  `test_cast.test_address2pointer`, `test_returnfuncptrs.test_without_prototype`,
  `test_capi.test_long.test_long_asvoidptr` (`from_address(int)`, `PyLong_AsVoidPtr(int)`).
- **DELIBERATE-CRASH (2 faults).** `faulthandler` intentional crashes:
  `test_capi.test_mem.*_is_freed`, `test_capi.test_misc.test_no_FatalError_infinite_loop`.

### Functional failing-file residue (no CHERI fault; value/behavior diffs)

- **CHERI-expected 16-byte `sizeof`/`repr`** — `test_str`, `test_struct`, `test_pickle`, `test_sys`,
  `test_array`, `test_buffer`, `test_itertools`, `test_memoryio`, `test_ordered_dict`:
  `sizeof(void*)==16` changes struct sizes/reprs. Value-level, oracle-consistent.
- **musl libc behavior** — `test__locale`, `test_locale`, `test_c_locale_coercion`, `test_re`,
  `test_strptime`, `test_os`: musl vs glibc locale/`fpathconf` differences, present on musl
  regardless of CHERI.
- **Pre-existing / host (native same-ref oracle-confirmed)** — `test_deadlock`, `test_descr`,
  `test_functools`, `test_init`, `test_inspect`, `test_manager`, `test_misc`, `test_operator`,
  `test_posix`, `test_process_pool`, `test_processes`, `test_pydoc`, `test_rlcompleter`,
  `test_shutdown`: fail under the native same-ref build too; not CHERI.
