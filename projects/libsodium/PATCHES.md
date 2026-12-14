# libsodium 1.0.22 -- CHERI Purecap Patch Documentation

| | |
|---|---|
| **Project** | libsodium 1.0.22-RELEASE |
| **Files changed** | 0 |
| **Insertions** | 0 |
| **Deletions** | 0 |

## Summary

libsodium 1.0.22 compiles and passes all 101 tests on CHERI purecap (ARM Morello) with **zero
source modifications**. The `cherilinux.patch` file is empty.

### Why no changes were needed

libsodium's codebase is already well-suited for CHERI purecap because:

1. **Correct use of `uintptr_t` for pointer-integer operations.** The overlap detection in
   `crypto_secretbox_easy.c` and `secretbox_xchacha20poly1305.c` (flagged as AP01 during
   scanning) uses `uintptr_t` casts for address comparison. On CHERI, `uintptr_t` is a
   capability-sized type (16 bytes) that preserves provenance, so these casts are safe.

2. **Page alignment via `uintptr_t` is safe.** The memory allocator alignment in `utils.c`
   (flagged as AP03) performs alignment arithmetic on `uintptr_t` values, which preserves
   the capability tag on CHERI.

3. **All architecture-specific assembly is properly guarded.** The x86/SSE/AVX assembly
   routines (flagged as AP10) are behind `#ifdef` guards that correctly exclude them on
   non-x86 architectures. C fallback implementations are used instead.

4. **All constant-time operations work on integers, not pointers.** The conditional-move
   and conditional-swap primitives (flagged as AP44) operate on byte arrays and integer
   types, never on capability-bearing pointer values.

5. **Thread-local storage contains only scalar types.** The `_Thread_local` usage in
   `randombytes_internal_random.c` (flagged as AP54) stores only integers and byte buffers,
   avoiding any TLSDESC-related capability issues.

### Build configuration

The key configure flags that enable the clean build are:
- `--disable-asm` -- disables x86 assembly, uses portable C implementations
- `--disable-shared --enable-static` -- avoids dynamic linking complexity
- `--disable-ssp` -- avoids stack protector conflicts with purecap capabilities
- `ac_cv_sizeof_void_p=16` -- tells configure that pointers are 16 bytes (capabilities)

---

_No per-file sections follow because no files were modified._
