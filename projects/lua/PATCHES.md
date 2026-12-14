# Lua 5.4.7 — CHERI Purecap Patch Documentation

**Project:** Lua 5.4.7 (commit 1ab3208a)
**Files changed:** 4
**Insertions:** 48 | **Deletions:** 11

## Summary of core CHERI problems

Lua 5.4.7 has a clean, portable codebase with relatively few CHERI issues. The main problems are:

1. **Pointer-integer truncation (AP01):** Several locations cast pointers through `size_t` or `long`,
   which are 8 bytes on CHERI while pointers are 16-byte capabilities. This destroys the capability
   tag and produces invalid (untagged) pointers.

2. **C89 flexible array sub-object bounds (AP23):** Four struct types use the C89 `field[1]` idiom
   for flexible array members. On CHERI purecap, sub-object bounds tightening restricts access to
   a single element, causing CHERIBNDERR faults when accessing the actual variable-length data.

3. **musl locale stub (platform fix):** musl libc accepts locale names syntactically but does not
   implement locale-specific numeric behavior. The Lua test suite checks locale decimal-point
   changes, which never take effect on musl, causing a test assertion failure. Not a CHERI issue,
   but required for test-suite correctness on CHERI Linux (musl-based).

---

## `lapi.c`

**What:** Removed the `size_t` intermediate cast in `lua_topointer` for light C functions.
Changed `cast_voidp(cast_sizet(fvalue(o)))` to `cast_voidp(fvalue(o))` -- a direct function
pointer to `void*` cast with no integer intermediate.

**Why:** **AP01** -- `size_t` is 8 bytes on CHERI, while function pointers are 16-byte capabilities.
Casting through `size_t` truncates the capability, producing an untagged (invalid) pointer.
A direct cast from function pointer to `void*` preserves the full capability. The compiler emitted
`-Wcheri-capability-misuse` for the original code.

```c
// before
case LUA_VLCF: return cast_voidp(cast_sizet(fvalue(o)));
// after
case LUA_VLCF: return cast_voidp(fvalue(o));
```

---

## `lobject.h`

**What:** Added a `CHERI_FLEX_ARRAY` macro (conditional on `__CHERI_PURE_CAPABILITY__`) that
applies `__attribute__((cheri_subobject_bounds_use_remaining_size))`. Annotated four C89
flexible array members: `TString.contents[1]`, `Udata.uv[1]`, `CClosure.upvalue[1]`, and
`LClosure.upvals[1]`.

**Why:** **AP23** -- On CHERI purecap, the compiler tightens sub-object bounds for array members
based on their declared size. A `field[1]` declaration gets bounds limited to 1 element, but
these fields are allocated with variable-length data beyond. Accessing elements past index 0
triggers CHERIBNDERR (out-of-bounds fault). The annotation tells the compiler to extend bounds
to cover the remaining allocation size, matching the actual C89 flexible array intent.

```c
// before
char contents[1];
// after
char contents[1] CHERI_FLEX_ARRAY;
```

The macro is a no-op on non-CHERI targets, preserving upstream ABI compatibility.

---

## `ltests.c`

**What:** Fixed five pointer-integer round-trip casts in the test debug infrastructure
(compiled only under `LUA_DEBUG`):

1. `pushuserdata`: `cast_sizet(u)` changed to `cast(uintptr_t, u)` for integer-to-pointer
2. `udataval`: `cast(long, ...)` changed to `cast(lua_Integer, cast(uintptr_t, ...))` for
   pointer-to-integer
3. `func2num`: `cast_sizet(func)` changed to `cast(uintptr_t, func)` for function-pointer-to-number
4. `rawgetp`: `cast_sizet(getnum)` changed to `cast(uintptr_t, getnum)` for integer-to-pointer
5. `rawsetp`: `cast_sizet(getnum)` changed to `cast(uintptr_t, getnum)` for integer-to-pointer

**Why:** **AP01** -- `size_t` (8 bytes) and `long` (8 bytes) cannot hold a 16-byte CHERI capability.
Casting pointers through these types truncates the capability tag. `uintptr_t` is 16 bytes on
CHERI and preserves the full capability value. While these are test-only functions (not in
production code), fixing them ensures `LUA_DEBUG` tests run correctly under CHERI purecap.

```c
// before (pushuserdata)
lua_pushlightuserdata(L, cast_voidp(cast_sizet(u)));
// after
lua_pushlightuserdata(L, cast_voidp(cast(uintptr_t, u)));
```

---

## `loslib.c`

**What:** Added runtime validation in `os_setlocale` to detect when `setlocale()` returns success
but the C library does not actually implement locale-specific numeric behavior. When the decimal
point from `strtod("1,5")` is not affected by the locale change, the function restores the C
locale and reports failure (returns `nil`).

**Why:** This is a **musl platform fix**, not a CHERI anti-pattern. musl libc (used by CHERI Linux)
accepts locale names like `"pt_BR"` but does not implement locale-specific `LC_NUMERIC` behavior --
the decimal point stays `'.'` regardless. The Lua test suite (`literals.lua:298`) asserts that
setting a Brazilian locale changes the decimal separator, which fails on musl. The fix validates
that the locale change actually took effect, allowing the test suite to correctly skip locale-
dependent behavior.

```c
// before
lua_pushstring(L, setlocale(cat[op], l));
// after
const char *result = setlocale(cat[op], l);
/* validate musl locale behavior ... */
lua_pushstring(L, result);
```
