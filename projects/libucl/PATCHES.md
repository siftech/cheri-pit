# libucl -- CHERI Purecap Patch Documentation

**Project**: libucl v0.9.4
**Upstream**: https://github.com/vstakhov/libucl.git @ ed8617c565083c81939cfb99f1594af1cb539850
**Files changed**: 10 | **+94 / -78 lines**

## Summary of Core CHERI Problems

libucl's primary CHERI issue is a union (`ucl_object_t.value`) that stores both 8-byte scalars
(`int64_t`, `double`) and 16-byte CHERI capabilities (`void*`, `const char*`) in overlapping
storage. On CHERI purecap, writing a scalar and reading back a pointer (or vice versa) destroys
the capability tag, causing CHERITAG faults at runtime. A secondary issue is the bundled uthash
1.9.8, which casts element pointers through `ptrdiff_t` to compute hash handle addresses --
this destroys capability provenance. A third issue is the array iterator API, which stores an
integer index through a `void*` iterator parameter using a bare `(void*)(uintptr_t)idx`
round-trip that creates an untagged capability on CHERI.

---

## `include/ucl.h`

**What:** Split the `ucl_object_t` value union into two separate unions: `value` (scalars:
`int64_t iv`, `double dv`) and `ptr` (pointers: `const char *sv`, `void *av`, `void *ov`,
`void *ud`).

**Why:** **AP02** -- The original union mixed 8-byte scalar members with 16-byte pointer
members. On CHERI purecap, writing `obj->value.iv` and then reading `obj->value.sv` (or any
pointer member) returns an untagged capability, faulting with CHERITAG (si_code 0xa) on
dereference. Splitting ensures pointers are never aliased with scalars.

```c
// before
union {
    int64_t iv;
    const char *sv;
    double dv;
    void *av;
    void *ov;
    void *ud;
} value;

// after
union {
    int64_t iv;
    double dv;
} value;
union {
    const char *sv;
    void *av;
    void *ov;
    void *ud;
} ptr;
```

---

## `uthash/uthash.h`

**What:** Changed three `(ptrdiff_t)` pointer casts in the `HASH_DELETE` macro to `(char*)`
casts, preserving capability provenance while computing hash handle addresses from element
pointers.

**Why:** **AP01** -- The `(ptrdiff_t)(ptr)` cast strips the capability tag, producing a bare
integer. Adding `hho` (the hash handle offset) to this integer and casting back to
`UT_hash_handle*` creates an untagged pointer that faults with CHERITAG on dereference.
Using `(char*)(ptr)` preserves the capability while allowing byte-offset arithmetic.

```c
// before
(UT_hash_handle*)((ptrdiff_t)((delptr)->hh.prev) + (head)->hh.tbl->hho)
// after
(UT_hash_handle*)((char*)((delptr)->hh.prev) + (head)->hh.tbl->hho)
```

---

## `src/ucl_util.c`

**What:** Three categories of changes:

1. **Union split follow-through** (majority of changes): All accesses to pointer members
   changed from `obj->value.sv`, `obj->value.av`, `obj->value.ov`, `obj->value.ud` to
   `obj->ptr.sv`, `obj->ptr.av`, `obj->ptr.ov`, `obj->ptr.ud`. Scalar accesses
   (`obj->value.iv`, `obj->value.dv`) remain unchanged.

2. **Array iterator fix** (lines 2728-2753): The array iterator stores an integer index through
   the `void* iter` API. On CHERI, the bare `(void*)(uintptr_t)idx` round-trip creates an
   untagged capability. Fixed to use `cheri_address_get(*iter)` to extract the index and
   `cheri_address_set(obj, (ptraddr_t)idx)` to store it, preserving a valid capability tag
   derived from the array object.

3. **Copy function fix** (`ucl_object_copy_internal`): Added `memset(&new->ptr, 0, sizeof(new->ptr))`
   alongside the existing `memset(&new->value, ...)` to zero both unions when re-adding
   elements during deep copy.

**Why:**

- Changes (1): **AP02** -- mechanical follow-through of the union split in `ucl.h`.
- Changes (2): **AP01** -- the `(void*)(uintptr_t)idx` pattern creates an untagged capability
  on CHERI. Using `cheri_address_set()` derives a valid capability from an existing tagged
  pointer.
- Changes (3): **AP02** -- after splitting the union, both `value` and `ptr` must be zeroed
  to avoid stale capability tags in copied objects.

```c
// before (array iterator)
idx = (unsigned int)(uintptr_t)(*iter);
*iter = (void*)(uintptr_t)idx;

// after (array iterator, CHERI purecap)
idx = (unsigned int)cheri_address_get(*iter);
*iter = (void*)cheri_address_set(obj, (ptraddr_t)idx);
```

---

## `src/ucl_emitter.c`

**What:** Changed all `obj->value.sv`, `obj->value.ov`, `obj->value.ud` accesses to use
the `ptr` union (`obj->ptr.sv`, `obj->ptr.ov`, `obj->ptr.ud`). Twelve changes total across
the JSON, config, and msgpack emitter paths.

**Why:** **AP02** -- mechanical follow-through of the union split. Every pointer member access
must use `obj->ptr` instead of `obj->value`.

---

## `src/ucl_emitter_utils.c`

**What:** Changed `obj->value.sv` to `obj->ptr.sv` in two places: the single-JSON emitter
and the long-string detection function.

**Why:** **AP02** -- follow-through of the union split.

---

## `src/ucl_hash.c`

**What:** Changed `elt->obj->value.ov` to `elt->obj->ptr.ov` in the recursive sort function.

**Why:** **AP02** -- follow-through of the union split.

---

## `src/ucl_msgpack.c`

**What:** Changed `obj->value.sv` to `obj->ptr.sv` in the msgpack string parser.

**Why:** **AP02** -- follow-through of the union split.

---

## `src/ucl_parser.c`

**What:** Changed all `obj->value.ov` and `obj->value.sv` accesses to `obj->ptr.ov` and
`obj->ptr.sv`. Eleven changes across object container creation, element insertion, and
string value parsing.

**Why:** **AP02** -- follow-through of the union split.

---

## `src/ucl_sexp.c`

**What:** Changed `obj->value.sv` to `obj->ptr.sv` in the S-expression parser.

**Why:** **AP02** -- follow-through of the union split.

---

## `tests/CMakeLists.txt`

**What:** Added `set_tests_properties(test_msgpack PROPERTIES TIMEOUT 300)` to give the
msgpack test a 5-minute timeout.

**Why:** The test_msgpack test performs extensive fuzzing-style iteration. Under CHERI purecap
emulation the additional capability checks make it significantly slower, causing it to exceed
CTest's default timeout. This is not a code fix but a test infrastructure adjustment to avoid
false timeout failures.
