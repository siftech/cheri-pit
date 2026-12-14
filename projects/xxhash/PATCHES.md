# xxHash v0.8.3 -- CHERI Purecap Patch Documentation

| | |
|---|---|
| **Project** | xxHash v0.8.3 |
| **Files changed** | 0 |
| **Insertions** | 0 |
| **Deletions** | 0 |

## Summary

xxHash v0.8.3 requires **zero source modifications** to compile and run correctly under CHERI
purecap on ARM Morello. The `cherilinux.patch` file is empty.

The codebase compiles cleanly with all CHERI warning flags enabled (`-Wcheri`,
`-Wcheri-capability-misuse`, `-Wcheri-provenance`) -- zero warnings, zero errors. All six
tests in `make check` pass, and strace confirms zero CHERI runtime faults.

### Latent anti-patterns observed (not patched)

The scout identified 16 instances of latent anti-patterns that do **not** produce CHERI
warnings or runtime faults on Morello, and therefore do not require patching:

- **AP03** (11 instances in `xxhash.h`, `cli/xsum_bench.c`, `tests/bench/benchfn.c`):
  Pointer-to-`size_t` casts used for alignment arithmetic. Since `size_t` is 8 bytes on
  purecap and Morello user-space addresses fit in 48 bits, no address bits are lost during
  truncation. These are alignment checks and calculations, not pointer dereferences, so the
  capability tag is not needed for these values.

- **AP11** (4 instances in `xxhash.h`, `cli/xxhsum.c`): `sizeof(void*)` comparisons used
  for 32-bit vs 64-bit detection. On purecap, `sizeof(void*)` is 16, which correctly selects
  the 64-bit code paths. The `g_nbBits` cosmetic display reports "128" but this is harmless.

- **AP12** (1 instance in `xxhash.h`): Custom aligned allocator `XXH_alignedMalloc` uses a
  `(size_t)base` cast for alignment arithmetic (subsumes the AP03 instance at line 6252).
  Same reasoning as AP03 -- works correctly on Morello.

These patterns are worth noting for upstream awareness but do not affect correctness on
current Morello hardware.

---

_No files were changed. xxHash is CHERI-clean out of the box._
