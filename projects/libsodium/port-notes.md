---
phase: Phase 8 (Complete)
status: completed
build_status: success
test_status: success
pinned_ref: 77e1ce5d6dee871c49ef211222ba18ef0c486bda
version: 1.0.22-RELEASE
upstream_repo: https://github.com/jedisct1/libsodium.git
difficulty: trivial
cross_compile: false
last_agent: guide-updater
build_fixer_dispatches: 0
test_fixer_dispatches: 1
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 101
  total: 101
  faults: 0
---

# libsodium CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/jedisct1/libsodium.git
- **Pinned ref / version**: 77e1ce5d6dee871c49ef211222ba18ef0c486bda (tag: 1.0.22-RELEASE)
- **Build system**: autotools (configure.ac / Makefile.am)
- **Test suite**: extensive suite in test/ directory (~80 test programs)
- **Test framework**: custom (each test is a standalone C program, run via make check)
- **Test runner command**: make check
- **Binary path**: src/libsodium/.libs/libsodium.a (static) or .so (dynamic)
- **Dependencies**: none beyond libc
- **Difficulty**: LOW (~5 fixes across 3 files)
- **Existing CHERI patches**: none found

## Dependency Assessment
<!-- Filled by scout -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| libc (musl) | yes | N/A | no | provided by sysroot |

## Recommended Configure Flags
<!-- Filled by scout -->

## Anti-Pattern Scan Results
<!-- Filled by scout — files likely to need CHERI changes -->
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| src/libsodium/sodium/utils.c:577 | Page alignment via integer cast in sodium_malloc | pointer-alignment | AP03 |
| src/libsodium/crypto_secretbox/crypto_secretbox_easy.c:30-33 | Overlap detection via uintptr_t comparison | ptr-to-int | AP01 |
| src/libsodium/crypto_secretbox/crypto_secretbox_easy.c:107-110 | Overlap detection via uintptr_t comparison | ptr-to-int | AP01 |
| src/libsodium/crypto_secretbox/xchacha20poly1305/secretbox_xchacha20poly1305.c:34-37 | Overlap detection via uintptr_t comparison | ptr-to-int | AP01 |
| src/libsodium/crypto_secretbox/xchacha20poly1305/secretbox_xchacha20poly1305.c:114-117 | Overlap detection via uintptr_t comparison | ptr-to-int | AP01 |

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP03 | utils.c | pending | Page alignment via `(uintptr_t)ptr & ~mask` — fix with `__builtin_align_down()` |
| AP01 | crypto_secretbox_easy.c, secretbox_xchacha20poly1305.c | pending | Overlap detection uses `(uintptr_t)` casts — use `ptraddr_t` for address-only comparison |
| AP10 | 12 files | safe | All x86 asm behind proper arch guards |
| AP11 | argon2-core.c | safe | sizeof(void*) clamped to 32 bits |
| AP12 | utils.c | safe | Allocator alignment >= 64 |
| AP44 | all constant-time code | safe | All cmov/cswap ops on integers, not pointers |
| AP54 | randombytes_internal_random.c | safe | _Thread_local contains only integers/bytes |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: {specific anti-patterns or files for this dispatch}
Reference chapters to read: {list of specific guide/src chapter files}

<!-- Record every decision and why -->
- **Static build**: Using --disable-shared --enable-static for simpler CHERI verification. Static archives are easier to verify and don't require TLSDESC support.
- **Assembly disabled**: Using --disable-asm because x86/SSE/AVX assembly is not compatible with aarch64/Morello. libsodium has C fallbacks for all crypto primitives.
- **SSP disabled**: Using --disable-ssp because the Morello toolchain's stack protector support may conflict with purecap capabilities.
- **PIE disabled**: Using --disable-pie because static libraries don't need position-independent executables.
- **uintptr_t usage is safe**: The overlap detection patterns (AP01) use uintptr_t, which is a capability-sized type on CHERI. The casts preserve provenance. While ptraddr_t would be more idiomatic for address-only comparisons, the existing code is functionally correct.
- **Page alignment (AP03)**: The integer-based alignment in utils.c uses uintptr_t which preserves the capability on CHERI. While __builtin_align_down() would be more idiomatic, the existing code works because uintptr_t retains provenance. This is a code quality improvement for a future patch, not a correctness fix.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|

## Blockers / Open Questions
<!-- Updated at every phase -->

## Test Results
<!-- Updated by test-fixer -->
- Total tests: 101
- Passing: 101
- Failing: 0
- Failure categories: none
- CHERI faults (must be 0): 0

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|

No new dependencies. libsodium has no external dependencies beyond libc (provided by the musl sysroot). Confirmed in projects/libsodium/Dockerfile.

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/libsodium. Pinned ref: 77e1ce5d6dee871c49ef211222ba18ef0c486bda (1.0.22-RELEASE). Cross-compile: no.

- Phase 1 scouts completed. 3 parallel scouts dispatched (structure, patterns, research). Patterns scout identified LOW difficulty: ~5 fixes across 3 files (AP01, AP03). No existing CHERI support. All constant-time crypto ops on integers (safe). No external dependencies.

### [2026-06-07 01:13] Planner -- Phase 2-3
- Configure dry-run: SUCCEEDED on first attempt
- Build dry-run: SUCCEEDED -- library compiles cleanly with zero CHERI warnings
- Test dry-run: 101/101 tests PASS with no modifications
- Anti-patterns AP01 (overlap detection via uintptr_t) and AP03 (page alignment via integer cast) are present in source but do NOT trigger compiler warnings because uintptr_t is a valid capability type on CHERI purecap. The code is functionally correct as-is because uintptr_t preserves capability provenance on CHERI.
- Configure flags: --host=aarch64-linux-musl --disable-shared --enable-static --disable-asm --disable-ssp --disable-pie --with-pthreads ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8 ac_cv_header_execinfo_h=no
- Libtool passthrough fix applied (`--target=*` and `-rtlib=*` added to whitelist)
- Binary verification: EF_AARCH64_CHERI_PURECAP confirmed on object files in libsodium.a
- Created build.sh and test.sh in projects/libsodium/

### [2026-06-07 02:00] Test-Fixer -- Phase 5
- Ran full test suite via `make check`: 101/101 tests PASS (0 FAIL, 0 SKIP, 0 ERROR)
- Ran strace on 30+ representative test binaries covering crypto primitives (aead, box, secretbox, sign), hashing (generichash, hash, shorthash), key derivation (kdf, scalarmult), encoding (codecs), memory utilities (sodium_utils), and random number generation
- Zero CHERI faults detected (no si_code=0xa/0xc/0xd in any strace output)
- The deliberate SIGSEGV in sodium_utils3 is SI_TKILL (test self-raises signal to test handler) — not a CHERI fault
- No source modifications needed — libsodium 1.0.22 is CHERI-clean as-is with the configure flags from the planner

### [2026-06-07 03:30] Guide-Updater -- Phase 8
- Added libsodium to Port Difficulty Comparison table (None difficulty, 0 files, 0 lines)
- Added libsodium 1.0.22 lessons subsection to project-notes.md covering:
  - Zero-modification result (101/101 tests, 0 CHERI faults)
  - uintptr_t false-positive scanning lesson (most important finding)
  - Crypto constant-time integer ops are inherently CHERI-safe
  - --disable-asm provides clean C fallbacks
  - Autotools ac_cv_sizeof_void_p=16 works smoothly
- Added general observations: false-positive scanning, crypto constant-time safety
- No new anti-patterns discovered
- No corrections to existing guidance needed
- No new dependencies (confirmed in Dockerfile)
- Bumped guide version: 1.0.8 -> 1.0.9
- Phase 8 complete. Guide updated (project-notes.md), version bumped to 1.0.9. Fresh-clone validation passed: 101/101 tests, zero CHERI faults, zero source modifications. Recipe committed on branch cheri-pit/libsodium.
