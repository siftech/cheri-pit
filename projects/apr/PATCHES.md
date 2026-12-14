# APR 1.7.6 -- CHERI Purecap Patch Documentation

**Project**: APR 1.7.6
**Files changed**: 5
**Insertions**: 39, **Deletions**: 5

Human-readable record of every change in `cherilinux.patch`, keyed to anti-pattern IDs from the
[CHERI Porting Guide](../../guide/src/ap-table.md).

## Core CHERI Problems

APR defines its own `apr_uintptr_t` typedef using a size-based cascade (`APR_SIZEOF_VOIDP == 8`
selects `apr_uint64_t`, else `apr_uint32_t`). On CHERI purecap, `sizeof(void*) == 16`, so the
cascade falls through to the 32-bit branch, producing a 4-byte type that cannot hold a pointer.
This breaks every consumer of `apr_uintptr_t` and any code that round-trips pointers through it.

APR's default memory pool alignment (`APR_ALIGN_DEFAULT`) is hardcoded to 8 bytes. CHERI
capabilities require 16-byte alignment; misaligned capability loads lose their tag and fault with
CHERITAG (0xa).

The `apr_snprintf` `%p` handler casts pointer values through `apr_uint64_t`, which truncates the
128-bit capability to 64 bits. The hash table seed XOR casts pool/table addresses through
`apr_uintptr_t` (which, before the fix, was only 4 bytes wide on CHERI and even after the fix
should use `ptraddr_t` for address-only arithmetic to avoid capability provenance ambiguity).

APR's cross-process mutex implementation (`APR_USE_PROC_PTHREAD_SERIALIZE`) places a
`pthread_mutex_t` in `MAP_SHARED` memory. On CHERI, `pthread_mutex_t` contains capability fields
(`volatile void *`) whose tags are not preserved across shared-memory page mapping, causing
CHERIPERM faults. The fix disables this mechanism in favor of POSIX semaphores.

Finally, `dlsym(NULL, ...)` on musl searches the global symbol table, which means after
`dlclose` of an RTLD_GLOBAL-loaded DSO, symbols remain resolvable through the NULL handle. APR's
`apr_dso_sym` must check for a NULL handle before calling `dlsym`.

---

## `include/apr.h.in`

**What:** Added a `__CHERI_PURE_CAPABILITY__` guard that includes `<stdint.h>` and typedefs
`apr_uintptr_t` to the C standard `uintptr_t` (128-bit on CHERI), bypassing the
`APR_SIZEOF_VOIDP`-based cascade entirely. Also added a CHERI guard that disables
`APR_USE_PROC_PTHREAD_SERIALIZE` and `APR_HAS_PROC_PTHREAD_SERIALIZE` (set to 0) and enables
`APR_USE_POSIXSEM_SERIALIZE` (set to 1) to avoid placing `pthread_mutex_t` (which contains
capability fields) in `MAP_SHARED` memory.

**Why:** **AP01/AP11** -- the `APR_SIZEOF_VOIDP` cascade only handles values 4 and 8; CHERI's
value of 16 falls through to `apr_uint32_t`, a 4-byte type that cannot hold a 16-byte capability.
Using C standard `uintptr_t` is always correct regardless of pointer size. **AP40** -- the
proc_pthread serialization mechanism stores `pthread_mutex_t` in shared memory via `mmap(MAP_SHARED)`;
capability tags are not preserved across shared mappings, causing CHERIPERM (0xd) faults. POSIX
semaphores use kernel-managed state and never store capabilities in shared memory.

```c
// before (apr_uintptr_t)
#if APR_SIZEOF_VOIDP == 8
typedef  apr_uint64_t            apr_uintptr_t;
#else
typedef  apr_uint32_t            apr_uintptr_t;
// after
#if defined(__CHERI_PURE_CAPABILITY__)
#include <stdint.h>
typedef  uintptr_t               apr_uintptr_t;
#elif APR_SIZEOF_VOIDP == 8
typedef  apr_uint64_t            apr_uintptr_t;
```

---

## `include/apr_general.h`

**What:** Added a `__CHERI_PURE_CAPABILITY__` guard that sets `APR_ALIGN_DEFAULT` to align to
16 bytes instead of 8.

**Why:** **AP12/AP36** -- CHERI capabilities require 16-byte alignment. APR's memory pools use
`APR_ALIGN_DEFAULT` to align all allocations; with 8-byte alignment, allocated pointers can be
misaligned for capability loads, causing CHERITAG (0xa) faults when the tag bit is lost.

```c
// before
#define APR_ALIGN_DEFAULT(size) APR_ALIGN(size, 8)
// after
#if defined(__CHERI_PURE_CAPABILITY__)
#define APR_ALIGN_DEFAULT(size) APR_ALIGN(size, 16)
#else
#define APR_ALIGN_DEFAULT(size) APR_ALIGN(size, 8)
#endif
```

---

## `strings/apr_snprintf.c`

**What:** Changed the `%p` format handler's guard from `APR_SIZEOF_VOIDP == 8` to
`APR_SIZEOF_VOIDP >= 8` and cast the `va_arg` pointer through `apr_uintptr_t` before
truncating to `apr_uint64_t` for the hex conversion.

**Why:** **AP01** -- on CHERI, `APR_SIZEOF_VOIDP` is 16, so the `== 8` guard was false and the
handler fell through to the 32-bit path. Casting directly from `void*` to `apr_uint64_t`
truncates the capability; going through `apr_uintptr_t` first extracts the address safely.

```c
// before
#if APR_SIZEOF_VOIDP == 8
                    if (sizeof(void *) <= sizeof(apr_uint64_t)) {
                        ui_quad = (apr_uint64_t) va_arg(ap, void *);
// after
#if APR_SIZEOF_VOIDP >= 8
                    if (sizeof(apr_uintptr_t) >= sizeof(apr_uint64_t)) {
                        ui_quad = (apr_uint64_t)(apr_uintptr_t) va_arg(ap, void *);
```

---

## `tables/apr_hash.c`

**What:** Added a `__CHERI_PURE_CAPABILITY__` guard that casts pool, hash table, and stack
addresses through `ptraddr_t` instead of `apr_uintptr_t` for the hash seed XOR computation.

**Why:** **AP50** -- XOR-ing multiple pointer values together creates a value with ambiguous
capability provenance (which pointer does the result derive from?). Using `ptraddr_t` (an 8-byte
address-only type) strips capability metadata before the arithmetic, making the intent explicit
and avoiding compiler warnings about provenance ambiguity.

```c
// before
    ht->seed = (unsigned int)((now >> 32) ^ now ^ (apr_uintptr_t)pool ^
                              (apr_uintptr_t)ht ^ (apr_uintptr_t)&now) - 1;
// after (under __CHERI_PURE_CAPABILITY__)
    ht->seed = (unsigned int)((now >> 32) ^ now ^ (ptraddr_t)pool ^
                              (ptraddr_t)ht ^ (ptraddr_t)&now) - 1;
```

---

## `dso/unix/dso.c`

**What:** Added a NULL handle check at the top of `apr_dso_sym()`: if `handle->handle` is NULL
(DSO already unloaded), return `APR_ESYMNOTFOUND` with the error message "DSO not loaded"
immediately, before calling `dlsym`.

**Why:** On musl, `dlsym(NULL, "symbol")` searches the global symbol table rather than returning
an error. When a DSO loaded with `RTLD_GLOBAL` is unloaded via `dlclose`, its symbols remain in
the global table. Without this check, `apr_dso_sym` after `apr_dso_unload` would succeed instead
of returning `APR_ESYMNOTFOUND`, breaking the `testdso` test suite's `test_unload_module` and
`test_unload_library` tests. This is a musl behavioral difference, not a CHERI-specific issue,
but it manifests on CHERI Linux (which uses musl as its C library).

```c
// before
APR_DECLARE(apr_status_t) apr_dso_sym(apr_dso_handle_sym_t *ressym,
                                      apr_dso_handle_t *handle,
                                      const char *symname)
{
#if defined(DSO_USE_SHL)
// after
APR_DECLARE(apr_status_t) apr_dso_sym(apr_dso_handle_sym_t *ressym,
                                      apr_dso_handle_t *handle,
                                      const char *symname)
{
    if (handle->handle == NULL) {
        handle->errormsg = "DSO not loaded";
        return APR_ESYMNOTFOUND;
    }

#if defined(DSO_USE_SHL)
```

---

_5 files changed, 39 insertions, 5 deletions. All changes are minimal, targeted fixes for
CHERI capability safety or musl compatibility. No test assertions were modified, no tests
were skipped, and no CHERI warnings were suppressed._
