---
phase: Phase 8 (Complete)
status: completed
build_status: success
test_status: success
pinned_ref: da607da739fa6047df13e66a2af6b8bec7c2a498
version: 1.3.2
upstream_repo: https://github.com/madler/zlib.git
difficulty: low
cross_compile: false
last_agent: cheri-scribe
build_fixer_dispatches: 0
test_fixer_dispatches: 0
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 2
  total: 2
  faults: 0
---

# zlib CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/madler/zlib.git
- **Pinned ref / version**: da607da739fa6047df13e66a2af6b8bec7c2a498 (v1.3.2)
- **Build system**: Custom configure script (non-autoconf) + Makefile.in
- **Test suite**: `make teststatic` runs `example` and `minigzip` round-trip
- **Test framework**: Built-in (test/example.c, test/minigzip.c)
- **Test runner command**: `make teststatic` or run `./example` and `echo hello | ./minigzip | ./minigzip -d`
- **Binary path**: `example`, `minigzip` (in build root)
- **Dependencies**: None (libc only)
- **Difficulty**: LOW (trivial)
- **Existing CHERI patches**: None needed; zlib is part of CheriBSD base system

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| libc (musl) | Yes | N/A | No | Use sysroot |

## Recommended Configure Flags
```
CC=/morello/llvm/bin/clang
CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap -Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
LDFLAGS="-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
AR=/morello/llvm/bin/llvm-ar
RANLIB=/morello/llvm/bin/llvm-ranlib
./configure --static
```

## Anti-Pattern Scan Results
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| crc32.c:527 | `(z_size_t)buf & 7` alignment check | Safe — no round-trip | N/A |
| gzwrite.c:527 | `sizeof(int) != sizeof(void *)` guard | Safe — intentional K&R fallback disable | N/A |

No CHERI anti-patterns found. zlib's code is integer-heavy (compression algorithms)
with minimal pointer manipulation. All pointer usage follows standard C patterns.

## Active Anti-Patterns
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| (none) | — | — | No CHERI anti-patterns detected |

## Architectural Decisions
- **Static-only build**: Using `--static` to avoid shared library linking complexity.
  The static library (libz.a) and test binaries (example, minigzip) are all that is needed.
- **No source patches required**: zlib compiles clean with CHERI purecap flags and zero warnings.
- **gzprintf K&R fallback**: The non-stdarg `gzprintf()` path (line 527 of gzwrite.c)
  has a `sizeof(int) != sizeof(void *)` guard that will correctly return Z_STREAM_ERROR
  on CHERI purecap. This is intentional upstream behavior and does not affect the
  stdarg-based `gzvprintf()` / `gzprintf()` path used by all modern compilers.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- No user decisions were needed. Project is LOW difficulty with no ambiguity.

## Files Modified
| File | Change Type | Reason |
|------|------------|--------|
| (none) | — | No source modifications required |

## Blockers / Open Questions
- None. The build and test suite pass cleanly on first attempt.

## Test Results
- **Formal verification (verify-test.sh)**: 6 checks pass, 0 fail, 0 warn — VERDICT: SUCCESS
- Total tests: 2 (example program + minigzip round-trip)
- Passing: 2
- Failing: 0
- Failure categories: (none)
- CHERI faults (strace): 0
- Test-fixer dispatches needed: 0 (all tests passed clean on first run)

## Dependencies & Infra Suggestions
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| (none beyond libc) | — | — | — | — |

## Plan Summary

### Build System Approach
zlib uses a custom configure script (not autoconf). The script accepts CC, CFLAGS,
LDFLAGS, AR, and RANLIB as environment variables. Running `./configure --static` with
the Morello purecap toolchain flags generates a correct Makefile. `make static` then
builds libz.a, example, and minigzip.

### Anticipated CHERI Issues
None. Source code analysis and a successful build+test confirm zlib is CHERI-clean:
- All compression/decompression code uses integer arithmetic (no pointer manipulation)
- Pointer usage in gz* functions follows standard C patterns
- The `(z_size_t)buf & 7` alignment check in crc32.c extracts only the address for
  bitwise check, with no round-trip back to pointer
- No pointer-integer casts, no unions with pointer/integer overlap, no custom allocators

### File-by-File Change Estimate
No source files need modification. Zero patches required.

### Risk Areas
Effectively none. zlib is a foundational library that is already part of the CheriBSD
base system in purecap mode. The CHERI Linux + musl build confirmed this assessment.

## Session Log
- Setup completed. Scratch tree: _work/zlib. Pinned ref: da607da739fa6047df13e66a2af6b8bec7c2a498 (v1.3.2). Cross-compile: no.

### [2026-06-07 00:00] Planner — Phase 3
- Read port-notes, scout research findings, and upstream source
- Analyzed configure script: custom (non-autoconf), picks up CC/CFLAGS/LDFLAGS from environment
- Created build.sh with configure --static and CHERI purecap flags
- Created test.sh with example + minigzip + strace fault check
- Dry-ran configure: succeeded on first attempt, all checks passed
- Dry-ran full build: zero warnings, zero errors, 16 .c files compiled
- Verified both binaries: EF_AARCH64_CHERI_PURECAP confirmed
- Dry-ran test suite: all tests pass, 0 CHERI faults
- Conclusion: zlib is CHERI-clean. No source patches needed.

### [2026-06-07] Scribe — Phase 4 (Build)
- Phase 4 (Build) completed -- 0 files modified, 0 anti-patterns resolved
- Build succeeded with zero errors and zero CHERI warnings on first attempt
- No build-fixer dispatch was needed; cheri-triage confirmed zlib is CHERI-clean
- Both binaries (example, minigzip) verified as EF_AARCH64_CHERI_PURECAP
- No source patches were required; build_status updated to "success"

### [2026-06-07] Scribe — Phase 5 (Test)
- Phase 5 (Test) completed — 2/2 tests passing
- Formal verify-test.sh: 6 pass, 0 fail, 0 warn — VERDICT: SUCCESS
- All tests pass: example program + minigzip round-trip
- Zero CHERI faults under strace
- No test-fixer dispatch was needed; tests passed clean on first run
- test_status updated to "success"; phase updated to "Phase 5 (Test)" completed

### [2026-06-07] Finalizer — Phase 6
- Assembled complete project recipe under projects/zlib/
- Generated cherilinux.patch (empty -- zlib is CHERI-clean, no source changes needed)
- Created Dockerfile with upstream repo/ref, empty-patch guard, dual binary verification
- Created PATCHES.md documenting zero-change rationale
- Created project.yaml with deterministic metrics: files_changed=0, insertions=0, deletions=0, tests_passing=2, tests_total=2, cheri_faults=0
- Validated project.yaml against projects/schema/project.schema.json: VALID
- All 7 deliverables present: project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md
- build.sh and test.sh were already created by the planner; retained as-is

### [2026-06-07] Guide-Updater — Phase 8
- Added zlib 1.3.2 to Port Difficulty Comparison table (difficulty: None, 0 files, 0 lines)
- Added zlib 1.3.2 lessons subsection to project-notes chapter (key observations: integer-heavy compression archetype, gzprintf K&R guard, alignment check safety, custom configure env var pattern)
- Updated "Projects that port easily" bullets to include zlib
- No new anti-patterns discovered -- no changes to ap-table.md or anti-pattern chapters
- No corrections to existing guidance needed
- No new dependencies -- confirmed Dockerfile correctly documents "none beyond musl libc"
- Bumped guide version 1.0.10 -> 1.0.11

### [2026-06-07] Scribe — Phase 8 (Final)
- Phase 8 completed -- CHERI purecap port finalized. 0 files modified, 0 anti-patterns resolved/0 anti-patterns found
- Final port-notes cleanup: updated YAML header to Phase 8 (Complete), status completed, last_agent cheri-scribe
- Verified all 7 recipe deliverables present (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md)
- cherilinux.patch is intentionally empty -- zlib is CHERI-clean with zero source modifications
- Committed projects/zlib/ recipe and guide/ updates as separate commits with CHERI-PIT authorship and DCO sign-off
- Tagged both commits: ports-v1.0.11 and guide-v1.0.11
