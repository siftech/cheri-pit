---
description: CHERI purecap pointer and integer type sizes — prevents the most common porting errors (AP01, AP02, AP07, AP15)
globs: "**/*.{c,h,cpp,hpp,cc,cxx}"
---

# CHERI Purecap Type Safety

On CHERI purecap (Morello), pointer types are 128-bit capabilities:

| Type | Size | Notes |
|------|------|-------|
| `void*`, all pointer types | 16 bytes | Capability — carries bounds, permissions, tag |
| `uintptr_t` | 16 bytes | Holds a full capability, NOT just an address |
| `ptraddr_t` | 8 bytes | Raw address for arithmetic (XOR, hash, align) |
| `size_t`, `ptrdiff_t` | 8 bytes | Unchanged from non-CHERI |
| `long`, `unsigned long` | 8 bytes | CANNOT hold a pointer |
| `int`, `unsigned int` | 4 bytes | CANNOT hold a pointer |

## Critical invariant

`sizeof(void*) != sizeof(long)` on CHERI. This breaks most pointer-integer round-trips.

## Common violations

- **AP01**: A pointer→integer→pointer round-trip destroys the tag. Rebuild only via
  `__builtin_cheri_address_set()` on a live capability with the same provenance — never from a bare
  integer, and never via `cheri_ddc_get()` (see AP15).
- **AP02**: Union type-punning a pointer and an integer through one slot clears the tag. Use a
  struct plus explicit conversion helpers.
- **AP07**: Using `%lx`/`%lu` to print pointers — wrong size. Use `%p` or `#p` (CHERI-extended),
  and `%tx` for `ptrdiff_t`.
- **AP15**: Storing a pointer in a `uint64_t` field truncates it to 8 bytes. Use `uintptr_t`, or
  the actual pointer type. The project-wide pointer-width-typedef form of this is AP39.

## Rule

Never cast between pointer and integer types without verifying which integer type is used. When pointer-sized integers are needed for arithmetic (not dereferencing), prefer `ptraddr_t`. When the value must round-trip back to a pointer, use `uintptr_t`.
