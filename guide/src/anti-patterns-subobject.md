# Subobject-Safe Bounds Anti-Patterns

Patterns triggered by `-Xclang -cheri-bounds=subobject-safe`, which tightens capability
bounds to individual struct members. These cause CHERIBNDERR (0xc) faults.

For the compressed lookup table, see [ap-table.md](ap-table.md).
Query a single pattern with: `kb-query.sh --pattern AP18`.

---

## AP18: `container_of()` and Sub-Object Bounds

**Signal:** CHERIBNDERR — `container_of` subtracts `offsetof` to reach parent, going outside member bounds
**Detect:** grep for `container_of`, `offsetof.*member`, intrusive linked list patterns

**Fix (option 1):** Annotate the struct:
```c
struct parent {
    int value;
    struct child inner;
} __attribute__((cheri_no_subobject_bounds));
```

**Fix (option 2):** Don't use aggressive sub-object bounds (`-cheri-bounds=subobject-safe` default avoids this).

---

## AP23: C89 Flexible Array Members `[1]`

**Signal:** CHERIBNDERR — bounds tightened to declared array size (1 element), but allocation is larger
**Detect:** grep for `field[1]` at end of structs (C89 flexible array idiom)

**Fix:** Annotate the field:
```c
#ifdef __CHERI_PURE_CAPABILITY__
#define CHERI_FLEX_ARRAY \
    __attribute__((cheri_subobject_bounds_use_remaining_size))
#else
#define CHERI_FLEX_ARRAY
#endif

char contents[1] CHERI_FLEX_ARRAY;
```

**Best alternative:** Convert to C99 flexible array `field[]` if the codebase allows C99+.

---

## AP24: Union Member Address Tightens Bounds

**Signal:** CHERIBNDERR — `&(cast_u(o))->ts` tightens to `sizeof(TString)`, can't reach flexible tail
**Common in:** GC systems with union type-punning (Lua, Ruby)

**Fix:** Cast through `void*` to preserve allocation bounds:
```c
#ifdef __CHERI_PURE_CAPABILITY__
#define gco2ts(o)  ((TString *)(void *)(o))   // preserves bounds
#else
#define gco2ts(o)  (&(cast_u(o))->ts)
#endif
```
Safe because all union members start at offset 0.

---

## AP25: Nested Member Access Tightens Bounds

**Signal:** CHERIBNDERR — each `->` in a chain tightens bounds to that member's size
**Example:** `&l->l.l` tightens twice: first to `sizeof(LX)`, then to `sizeof(lua_State)`

**Fix:** Use `offsetof` from allocation base:
```c
#ifdef __CHERI_PURE_CAPABILITY__
lua_State *L = (lua_State *)((char *)l + offsetof(LG, l.l));
#else
lua_State *L = &l->l.l;
#endif
```

---

## AP26: Intrusive Linked Lists

**Signal:** CHERIBNDERR — `&desc->Link` narrows to `sizeof(Link_t)`, later cast back to container fails
**Detect:** grep for `container_of`, intrusive list patterns with embedded link nodes

**Fix:** Annotate the embedded link member:
```c
typedef struct BufferDesc {
#ifdef __CHERI_PURE_CAPABILITY__
    Link_t Link __attribute__((cheri_no_subobject_bounds));
#else
    Link_t Link;
#endif
    int RouteId;
} BufferDesc_t;
```

---

## AP27: Variably-Sized Union/Struct Members

**Signal:** CHERIBNDERR — union member bounds tightened to declared size, but allocation is larger
**Example:** `Buffer_t` union allocated larger than `sizeof(Buffer_t)` for message data

**Fix:** Annotate variably-sized members:
```c
typedef union {
#ifdef __CHERI_PURE_CAPABILITY__
    Message_t Msg __attribute__((cheri_no_subobject_bounds));
#else
    Message_t Msg;
#endif
} Buffer_t;
```

---

## AP28: Returning Subobject Address Breaks `free()`

**Signal:** Crash in `free()` — allocator can't find metadata with narrow bounds
**Detect:** Pattern: `alloc = malloc(...); return &alloc->member;` where `free()` later receives the narrow pointer

**Fix:** Cast through `void*`:
```c
return (Node_t *)(void *)alloc;  // preserves malloc bounds
```

---

## AP29: `void*` Write Target Size Mismatch

**Signal:** CHERIBNDERR — API writes `void*` (16 bytes) through pointer to smaller target (4 bytes)
**Fix:** Use `void*`-sized targets: `void *targets[N];`

---

## AP30: Choosing Subobject-Safe Annotations — Decision Tree

| Strategy | Attribute | When to Use |
|----------|-----------|-------------|
| **Remaining size** | `cheri_subobject_bounds_use_remaining_size` | C89 flexible arrays (`field[1]`) |
| **No bounds** | `cheri_no_subobject_bounds` | Intrusive list nodes, variably-sized members, fields passed to `free()` |
| **`void*` cast** | `(Type *)(void *)ptr` | Union members at offset 0 used for type-punning |

**Decision tree:**
1. C89 flexible array trailing a struct? → `cheri_subobject_bounds_use_remaining_size` (or convert to C99 `[]`)
2. Embedded struct used with `container_of()` or cast back to enclosing type? → `cheri_no_subobject_bounds` on field
3. Union member whose address is returned (including to `free()`)? → `cheri_no_subobject_bounds` on field
4. Cast from union pointer to member type, member at offset 0? → `(Type *)(void *)ptr`

**Never** apply `cheri_no_subobject_bounds` to an entire struct/typedef — only to specific fields.
