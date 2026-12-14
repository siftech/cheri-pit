---
phase: "Phase 8 (Complete)"
status: completed
build_status: success
test_status: success
pinned_ref: ed8617c565083c81939cfb99f1594af1cb539850
version: 0.9.4
upstream_repo: https://github.com/vstakhov/libucl.git
difficulty: medium
cross_compile: false
last_agent: guide-updater
build_fixer_dispatches: 1
test_fixer_dispatches: 2
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 8
  total: 8
  faults: 0
---

# libucl CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/vstakhov/libucl.git
- **Pinned ref / version**: ed8617c565083c81939cfb99f1594af1cb539850 (v0.9.4)
- **Build system**: CMake (CMakeLists.txt)
- **Test suite**: CTest with 8 test executables and shell wrapper scripts
- **Test framework**: Custom test binaries with shell wrappers (.test files)
- **Test runner command**: `cd build-cheri && ctest --output-on-failure`
- **Binary path**: build-cheri/tests/test_basic (representative)
- **Dependencies**: None for core library (math library only)
- **Difficulty**: MEDIUM
- **Existing CHERI patches**: None found

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| libm       | Yes (musl)  | N/A                | No           | Use from sysroot |
| libcurl    | N/A         | N/A                | Yes          | Disabled (ENABLE_URL_INCLUDE=OFF) |
| OpenSSL    | N/A         | N/A                | Yes          | Disabled (ENABLE_URL_SIGN=OFF) |
| Lua        | N/A         | N/A                | Yes          | Disabled (ENABLE_LUA=OFF) |

## Recommended Configure Flags
```
cmake -B build-cheri \
    -DCMAKE_TOOLCHAIN_FILE=/workspace/cheri-purecap-toolchain.cmake \
    -DCMAKE_C_COMPILER=/morello/llvm/bin/clang \
    -DENABLE_URL_INCLUDE=OFF \
    -DENABLE_URL_SIGN=OFF \
    -DENABLE_LUA=OFF \
    -DENABLE_UTILS=OFF \
    -DBUILD_SHARED_LIBS=OFF
```

## Anti-Pattern Scan Results
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| uthash/uthash.h:230-240 | `(ptrdiff_t)(ptr) + offset` cast destroys provenance | ptr-to-int | AP01 |
| uthash/uthash.h:151 | `hho` field computed via char* subtraction (OK) | offset computation | N/A |
| src/mum.h:346 | `(size_t) str & 0x7` alignment check on pointer | ptr-to-int | AP03 |
| src/mum.h:129 | aarch64 inline asm for umulh (OK for Morello) | asm | N/A |
| src/mum.h:246,255 | `(uint64_t*) str` strict aliasing cast | type punning | N/A |
| include/ucl.h:237-244 | Union mixes int64_t/double (8B) with void* (16B on CHERI) | union type-pun | AP02 |
| src/ucl_util.c:2732,2742 | `(void*)(uintptr_t)idx` int-to-ptr round-trip for array iterator | int-to-ptr | AP01 |
| src/ucl_internal.h:135 | `__DECONST` macro uses `(uintptr_t)` round-trip | ptr-to-int | AP04 |

## Active Anti-Patterns
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01 | uthash/uthash.h (HASH_DELETE lines 230,234,240) | open | ptrdiff_t casts destroy capability provenance; causes CHERITAG at runtime |
| AP02 | include/ucl.h (ucl_object_t value union) | open | Union members av/ov/ud are void* (16B) sharing space with int64_t iv/double dv (8B) |
| AP03 | src/mum.h:346 | open | `(size_t) str & 0x7` alignment check casts pointer to integer |
| AP01 | src/ucl_util.c:2732,2742 | open | Array iterator stores int index through void* iter API |

## Architectural Decisions

### User Decision: uthash (AP01)
User chose: "Patch in-place -- fix the specific ptrdiff_t casts in bundled uthash 1.9.8 to use char* pointer arithmetic. Minimal change, well-scoped risk."

Implementation: Replace `(UT_hash_handle*)((ptrdiff_t)(ptr) + offset)` patterns in HASH_DELETE
with `(UT_hash_handle*)((char*)(ptr) + offset)`. The `hho` field is already a `ptrdiff_t`
holding the byte offset from element start to hash handle, and `ELMT_FROM_HH` already uses
`(char*)` arithmetic correctly. The HASH_DELETE macro is the only place that uses the broken
ptrdiff_t cast pattern.

### User Decision: Scope
User chose: "Core library + tests -- port the core libucl library (parser, emitter, schema, hash, msgpack, sexp) and all test binaries. Disable optional features (URL includes, OpenSSL, Lua)."

Implementation: CMake options `ENABLE_URL_INCLUDE=OFF`, `ENABLE_URL_SIGN=OFF`, `ENABLE_LUA=OFF`, `ENABLE_UTILS=OFF`.

### User Decision: Union restructure (AP02)
User chose: "Restructure union -- split ucl_object_t value union into explicit pointer and scalar fields. Safer approach, changes public API struct layout."

Implementation: The current union:
```c
union {
    int64_t iv;
    const char *sv;
    double dv;
    void *av;
    void *ov;
    void *ud;
} value;
```
On CHERI, pointer members (sv, av, ov, ud) are 16 bytes while scalar members (iv, dv) are 8 bytes.
The union size is determined by the largest member (16 bytes on CHERI), but storing a pointer and
then reading it as int64_t (or vice versa) destroys the capability tag.

The fix splits into:
```c
union {
    int64_t iv;
    double dv;
} value;  /* scalar values only */
union {
    const char *sv;
    void *av;
    void *ov;
    void *ud;
} ptr;    /* pointer values only */
```

This requires updating all `obj->value.sv` to `obj->ptr.sv`, `obj->value.av` to `obj->ptr.av`,
`obj->value.ov` to `obj->ptr.ov`, `obj->value.ud` to `obj->ptr.ud` across the codebase.
Scalar accesses (`obj->value.iv`, `obj->value.dv`) remain unchanged.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses -->
- **uthash**: Patch in-place — fix the specific ptrdiff_t casts in bundled uthash 1.9.8 to use char* pointer arithmetic. Minimal change, well-scoped risk.
- **Scope**: Core library + tests — port the core libucl library (parser, emitter, schema, hash, msgpack, sexp) and all test binaries. Disable optional features (URL includes, OpenSSL, Lua).
- **Union**: Restructure union — split ucl_object_t value union into explicit pointer and scalar fields. Safer approach, changes public API struct layout.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|

## Blockers / Open Questions
- mum.h `(size_t) str & 0x7` alignment check: on CHERI, `size_t` is 8 bytes and pointers are 16 bytes; this cast truncates the address. Should use `(uintptr_t)str & 0x7` or `__builtin_align_up`. However, since `_MUM_UNALIGNED_ACCESS` is 1 on aarch64, this code path is dead code on our target.
- mum.h inline asm `umulh`: This is standard A64 and works on Morello. The surrounding comma-expression `lo = v * p, hi;` is a benign bug (hi is unused on this path).

## Test Results
- Total tests: 8
- Passing: 8
- Failing: 0
- Failure categories: none
- CHERI faults (must be 0): 0

## Dependencies & Infra Suggestions
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| None required | - | - | - | - |

## Session Log
### [2026-06-06 00:00] Setup — Phase 0
- Setup completed. Scratch tree: _work/libucl. Pinned ref: ed8617c565083c81939cfb99f1594af1cb539850. Cross-compile: no.

### [2026-06-06 00:01] Planner — Phase 2-3
- Dry-run build confirmed: compiles cleanly with 3 CHERI warnings (all uthash ptrdiff_t casts in HASH_DELETE).
- All 8 tests fail at runtime with CHERITAG (si_code=0xa) faults.
- Binary verified as EF_AARCH64_CHERI_PURECAP.
- Created build.sh and test.sh.
- Plan: 3 categories of fixes needed: (1) uthash ptrdiff_t casts, (2) ucl_object_t value union restructure, (3) array iterator int-to-ptr roundtrip.
- mum.h alignment check is dead code on aarch64 (_MUM_UNALIGNED_ACCESS=1); mum.h inline asm is valid A64.

### [2026-06-06] Build-Fixer — Phase 4
- Fixed AP01: uthash ptrdiff_t casts → char* pointer arithmetic in HASH_DELETE (uthash/uthash.h)
- Fixed AP02: Restructured ucl_object_t value union — split into value (iv/dv) and ptr (sv/av/ov/ud) unions. Updated all .c files.
- Fixed AP01: Array iterator int-to-ptr roundtrip in ucl_util.c
- Build: zero CHERI warnings, binary verified EF_AARCH64_CHERI_PURECAP
- 9 files modified, 92 insertions, 78 deletions
