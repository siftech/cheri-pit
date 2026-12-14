---
description: Mandatory CHERI purecap compiler flags and binary verification for ARM Morello
globs: "**/*.{c,h,cpp,hpp,cc,cxx,S,s,mk,cmake,sh}|**/Makefile|**/CMakeLists.txt"
---

# CHERI Purecap Toolchain Rules

When compiling for CHERI purecap, ALL of these flags are mandatory — omitting any one produces a non-purecap binary that may link or run but is NOT a valid port:

```
CC=/morello/llvm/bin/clang
--target=aarch64-linux-musl_purecap
-march=morello
-mabi=purecap
--sysroot=/morello/musl
-rtlib=compiler-rt
-fuse-ld=lld          # link step only
```

## Verification

Always verify binaries with `/morello/bin/morello_elf <binary>` — must show `EF_AARCH64_CHERI_PURECAP`. If it doesn't, the build is broken regardless of exit code.

## Prohibited

- Never suppress CHERI warnings (`-Wno-cheri-*`, `-Wno-error=cheri-*`). These indicate real pointer safety bugs.
- Never use `gcc` or system `clang` — only `/morello/llvm/bin/clang`.
- Never omit `--sysroot=/morello/musl` — the system libc is not purecap.
- Never omit `-fuse-ld=lld` from link commands — the system linker cannot handle purecap relocations.
