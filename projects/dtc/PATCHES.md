# dtc v1.8.1 -- CHERI Purecap Patch Documentation

5 files changed, +22 insertions, -15 deletions.

Core CHERI problems: pointer-to-integer casts that destroy capability tags (AP01/AP03),
format specifier mismatches for pointer-derived values (AP07), and a pre-existing buffer
over-read exposed by CHERI capability bounds enforcement (AP17).

---

## `fdtdump.c`

**What:** Replaced the `PALIGN` macro implementation from integer-cast alignment
(`(void *)(ALIGN((uintptr_t)(p), (a)))`) to `__builtin_align_up(p, a)`, which preserves
capability provenance. Changed `blob_off` from `uintptr_t` to `ptraddr_t` since it holds
an address-only offset used for debug printing, not a value that round-trips back to a
pointer. Fixed format specifiers from `PRIxPTR` (which would print a 128-bit capability)
to `%lx` (which correctly prints the 64-bit `ptraddr_t` address offset).

**Why:** **AP01** -- casting a pointer to `uintptr_t` for alignment arithmetic works on
CHERI but is not idiomatic; `__builtin_align_up()` is the canonical CHERI-safe alignment
primitive. **AP03** -- the old PALIGN cast `(uintptr_t)(p)` round-trips through an integer
unnecessarily. **AP07** -- `PRIxPTR` with `uintptr_t` on CHERI prints a 128-bit capability
representation; since `blob_off` is address-only, `ptraddr_t` + `%lx` is correct.

```c
// before
#define PALIGN(p, a)    ((void *)(ALIGN((uintptr_t)(p), (a))))
uintptr_t blob_off = (uintptr_t)blob;
dumpf("%04"PRIxPTR": tag: ...", (uintptr_t)p - blob_off - 4, ...);

// after
#define PALIGN(p, a)    (__builtin_align_up((p), (a)))
ptraddr_t blob_off = (ptraddr_t)blob;
dumpf("%04lx: tag: ...", (ptraddr_t)p - blob_off - 4, ...);
```

---

## `tests/tests.h`

**What:** Added a `__CHERI_PURE_CAPABILITY__` guard around the `PALIGN` macro. Under CHERI
purecap, the macro uses `__builtin_align_up()` which preserves capability provenance. The
original integer-cast implementation is retained for non-CHERI builds.

**Why:** **AP01/AP03** -- the original `PALIGN` casts the pointer to `unsigned long`, which
on CHERI purecap truncates the 128-bit capability to a 64-bit integer, destroying the tag.
Casting back to `void*` produces an untagged (invalid) capability that faults on dereference.

```c
// before
#define PALIGN(p, a)    ((void *)ALIGN((unsigned long)(p), (a)))

// after
#if defined(__CHERI_PURE_CAPABILITY__)
#define PALIGN(p, a)    ((void *)(__builtin_align_up((p), (a))))
#else
#define PALIGN(p, a)    ((void *)ALIGN((unsigned long)(p), (a)))
#endif
```

---

## `fdtoverlay.c`

**What:** Changed two `fprintf` format specifiers from `%lu` with `(unsigned long)` cast to
`%zu` without a cast, since `buf_len` and `ov_len` are `size_t` values.

**Why:** **AP07** -- on CHERI purecap, `unsigned long` is 8 bytes while `size_t` is also
8 bytes, so this happens to work, but the cast is unnecessary and the format specifier is
technically incorrect. Using `%zu` is the portable, correct approach for `size_t`.

```c
// before
fprintf(stderr, "... (%lu / %" PRIu32 " bytes read)\n",
        (unsigned long)buf_len, fdt_totalsize(blob));

// after
fprintf(stderr, "... (%zu / %" PRIu32 " bytes read)\n",
        buf_len, fdt_totalsize(blob));
```

---

## `tests/value-labels.c`

**What:** Changed the format specifier from `%ld` with `(long)` cast to `%td` with
`(ptrdiff_t)` cast for a pointer difference expression.

**Why:** **AP07** -- `p - prop->data` is a `ptrdiff_t`, not a `long`. On CHERI purecap,
`ptrdiff_t` is 8 bytes and `long` is also 8 bytes, so the sizes match, but `%td` is the
correct, portable format specifier for `ptrdiff_t`.

```c
// before
FAIL("... offset %ld instead of %d ...",
     (long)(p - prop->data), off, name);

// after
FAIL("... offset %td instead of %d ...",
     (ptrdiff_t)(p - prop->data), off, name);
```

---

## `checks.c`

**What:** Changed `check_alias_paths()` to use `%.*s` with `prop->val.len` instead of `%s`
when printing property values that may not be null-terminated. Added explicit checks for
zero-length values and missing null terminators before calling `get_node_by_path()`.

**Why:** **AP17** -- the property value `prop->val.val` is a byte buffer of exactly
`prop->val.len` bytes, with no guarantee of a trailing null. Using `%s` causes `printf` to
scan past the buffer boundary looking for a null terminator. On conventional architectures
this is silent undefined behavior (buffer over-read). On CHERI, capability bounds are
tight -- the allocation is exactly `prop->val.len` bytes -- so reading past it triggers
CHERIBNDERR (si_code 0xc). The fix bounds the string read with `%.*s` and guards the
`get_node_by_path()` call to avoid passing non-null-terminated data to string functions.

```c
// before
if (!prop->val.val || !get_node_by_path(dti->dt, prop->val.val)) {
    FAIL_PROP(c, dti, node, prop, "... (%s)", prop->val.val);

// after
if (!prop->val.val
    || prop->val.len == 0
    || prop->val.val[prop->val.len - 1] != '\0'
    || !get_node_by_path(dti->dt, prop->val.val)) {
    FAIL_PROP(c, dti, node, prop, "... (%.*s)", prop->val.len, prop->val.val);
```
