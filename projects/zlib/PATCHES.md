# zlib 1.3.2 -- CHERI Purecap Patch Documentation

| Field | Value |
|-------|-------|
| Project | zlib 1.3.2 |
| Files changed | 0 |
| Insertions | 0 |
| Deletions | 0 |

## Summary

zlib 1.3.2 is **CHERI-clean**: it compiles and passes all tests under the full CHERI purecap
toolchain with zero source modifications, zero CHERI warnings, and zero runtime CHERI faults.

The `cherilinux.patch` file is intentionally empty. No source changes were required.

### Why zlib is CHERI-clean

zlib's core compression algorithms (deflate, inflate, CRC32, Adler32) operate almost entirely on
integer arithmetic over byte buffers. Pointer usage follows standard C patterns with no
pointer-integer round-trips, no unions overlapping pointer and integer fields, and no custom
allocators that assume `sizeof(void*) == sizeof(long)`.

Two code patterns were reviewed and confirmed safe:

- **`crc32.c:527`** -- `(z_size_t)buf & 7` extracts only the address for an alignment check
  with no round-trip back to a pointer. This is safe on CHERI.

- **`gzwrite.c:527`** -- `sizeof(int) != sizeof(void *)` guard intentionally disables the
  non-stdarg K&R fallback path for `gzprintf()`. On CHERI purecap this condition is true
  (as it is on all LP64 and purecap targets), correctly routing to the `gzvprintf()` path.
  This is upstream-intentional behavior.

No anti-patterns from the CHERI Porting Guide were exercised.

---

_No per-file sections follow because no files were changed._
