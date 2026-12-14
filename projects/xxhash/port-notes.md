---
phase: "Phase 8 (Complete)"
status: completed
build_status: success
test_status: success
pinned_ref: e626a72bc2321cd320e953a0ccf1584cad60f363
version: 0.8.3
upstream_repo: https://github.com/Cyan4973/xxHash.git
difficulty: low
cross_compile: false
last_agent: scribe
build_fixer_dispatches: 0
test_fixer_dispatches: 0
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 6
  total: 6
  faults: 0
---

# xxhash CHERI Linux Port -- Working Notes

## Project Info
- **Upstream repo**: https://github.com/Cyan4973/xxHash.git
- **Pinned ref / version**: e626a72bc2321cd320e953a0ccf1584cad60f363 (v0.8.3)
- **Build system**: Makefile (GNU Make)
- **Library type**: Header-only (xxhash.h); also builds as shared/static library via Makefile
- **Test suite**: Built-in tests via `make check` and `make test`
- **Test framework**: Custom (shell-based test runner in Makefile)
- **Test runner command**: `make check`
- **Binary path**: `xxhsum` (CLI tool), `libxxhash.so` / `libxxhash.a` (library)
- **Dependencies**: None (self-contained, no external dependencies)
- **Difficulty**: Low -- core hashing is pure integer arithmetic, CHERI-safe
- **Existing CHERI patches**: None required. CheriBSD ports has xxhash v0.8.2 unpatched (builds and runs under purecap without modifications). Upstream has no CHERI-related issues or PRs.

## Dependency Assessment
<!-- No external dependencies -- xxHash is self-contained -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| (none)     | N/A         | N/A                | N/A          | N/A      |

## Recommended Configure Flags
<!-- xxHash uses a Makefile; CHERI toolchain flags passed via environment variables -->
```
CC=/morello/llvm/bin/clang
CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap -Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
LDFLAGS="-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
DISPATCH=0
```

## Anti-Pattern Scan Results
<!-- Filled by scout -- files likely to need CHERI changes -->
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| `xxhash.h:6252` | `(size_t)base & (align - 1)` in `XXH_alignedMalloc` -- alignment arithmetic via pointer-to-size_t cast | Pointer alignment | AP03 |
| `xxhash.h:6256` | `(size_t)ptr % align == 0` -- alignment assert | Pointer alignment (assert) | AP03 |
| `xxhash.h:5787` | `((size_t)acc & (XXH_ACC_ALIGN-1)) == 0` -- alignment assert | Pointer alignment (assert) | AP03 |
| `xxhash.h:5833` | `(((size_t)acc) & (XXH_ACC_ALIGN-1)) == 0` -- alignment assert | Pointer alignment (assert) | AP03 |
| `xxhash.h:5042` | `((size_t)customSecret & 63) == 0` -- alignment assert | Pointer alignment (assert) | AP03 |
| `xxhash.h:5051-5052` | `((size_t)src & 63) == 0` / `((size_t)dest & 63) == 0` -- alignment asserts | Pointer alignment (assert) | AP03 |
| `xxhash.h:5151-5152` | `((size_t)src & 31) == 0` / `((size_t)dest & 31) == 0` -- alignment asserts | Pointer alignment (assert) | AP03 |
| `xxhash.h:5263-5264` | `((size_t)src16 & 15) == 0` / `((size_t)dst16 & 15) == 0` -- alignment asserts | Pointer alignment (assert) | AP03 |
| `cli/xsum_bench.c:397` | `(buffer+15) - (((size_t)(buffer+15)) & 0xF)` -- manual 16-byte alignment | Pointer alignment | AP03 |
| `cli/xsum_bench.c:437` | Same manual alignment pattern repeated | Pointer alignment | AP03 |
| `tests/bench/benchfn.c:177` | `(size_t)buffer % tfs_alignment` -- alignment check | Pointer alignment | AP03 |
| `xxhash.h:6238-6263` | `XXH_alignedMalloc` custom aligned allocator | Custom allocator | AP12 |
| `xxhash.h:3551,3580,6696` | `sizeof(void*) < sizeof(xxh_u64)` -- 32-bit detection | Pointer size assumption | AP11 |
| `cli/xxhsum.c:66` | `sizeof(void*)*8` -- reports 128 on purecap (cosmetic) | Pointer size assumption | AP11 |

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP03 | `xxhash.h`, `cli/xsum_bench.c`, `tests/bench/benchfn.c` | open (latent) | 11 instances: pointer-to-`size_t` casts for alignment arithmetic. 3 HIGH (runtime alignment logic), 8 MEDIUM (debug asserts). Build passes cleanly -- no CHERI warnings emitted. Morello user-space addresses fit in 48 bits so truncation to `size_t` (8 bytes) does not lose address bits. Latent concern, not a build or runtime blocker. |
| AP11 | `xxhash.h`, `cli/xxhsum.c` | open (latent) | 4 instances: `sizeof(void*)` comparisons. Functionally correct on purecap (takes 64-bit path). `g_nbBits` cosmetically reports 128. No CHERI warnings. Low priority. |
| AP12 | `xxhash.h` | open (latent) | 1 instance: `XXH_alignedMalloc` custom allocator uses `(size_t)base` cast for alignment. Subsumes the AP03 instance at line 6252. No CHERI warnings. Latent concern only. |

## Architectural Decisions
- **Scope**: Full port -- all library code (xxhash.h, xxhash.c), CLI tools (xxhsum), and tests.
- **Build approach**: Makefile with CC/CFLAGS/LDFLAGS overrides; DISPATCH=0 to disable x86 vector dispatch.
- **Dependencies**: None to handle.
- **CHERI patches**: None needed at compile time. xxHash v0.8.3 compiles cleanly under purecap with zero CHERI warnings. The AP03/AP12 alignment patterns are in assert-only code paths or use `size_t` casts that happen to work correctly on purecap because `size_t` is 8 bytes and can hold an address for alignment arithmetic. However, on a purecap system with `sizeof(void*)=16`, the functional alignment code in `XXH_alignedMalloc` (AP03/AP12) may produce incorrect results if the upper 64 bits of the pointer address are significant. In practice, user-space addresses on Morello fit in 48 bits, so the truncation to `size_t` (8 bytes) does not lose address bits. This is a latent correctness concern, not a build blocker.
- **Test strategy**: `make check` runs the full CLI test suite including sanity checks, benchmarks, and all hash algorithms. The `test_sanity` sub-target compiles and runs a standalone correctness test.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- No user questions were needed. Scope: full (all library, CLI, and tests). Straightforward low-difficulty port.

## Porting Plan Summary
xxHash v0.8.3 compiles and passes all tests under CHERI purecap Morello with zero source modifications and zero CHERI warnings. The build script (`projects/xxhash/build.sh`) builds `xxhsum` and `libxxhash.a` using the mandatory CHERI purecap toolchain flags with `DISPATCH=0`. The test script (`projects/xxhash/test.sh`) runs `make check` and a strace-based CHERI fault check. Both scripts were validated against the scratch tree: build succeeds, `morello_elf` confirms `EF_AARCH64_CHERI_PURECAP`, all tests pass, and zero CHERI faults detected.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| (none) | N/A | xxHash compiles cleanly without modifications |

## Blockers / Open Questions
<!-- Updated at every phase -->
- None. Build and tests pass cleanly.

## Test Results
<!-- Updated by test-fixer -->
- Total tests: 6 (`make check` -- sanity test + CLI battery)
- Passing: 6/6
- Failing: 0
- Failure categories: None
- CHERI faults (strace verified): 0
- Test-fixer dispatches: 0 (all tests passed without source modifications)

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| (none) | N/A | N/A | N/A | N/A |

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/xxhash. Pinned ref: e626a72bc2321cd320e953a0ccf1584cad60f363 (v0.8.3). Cross-compile: no.

### [2026-06-06 00:00] Planner -- Phase 3
- Reviewed scout findings: 11 AP03 instances (alignment casts), 4 AP11 instances (sizeof(void*)), 1 AP12 instance (custom allocator). All compile cleanly.
- Dry-run build: xxhsum and libxxhash.a compile with zero warnings under full CHERI warning flags.
- Dry-run test: `make check` passes all tests. strace confirms zero CHERI faults.
- Created build.sh and test.sh in projects/xxhash/.
- Conclusion: xxHash requires zero source modifications for CHERI purecap. The AP03 alignment patterns use size_t (8 bytes) which truncates the 16-byte capability address, but since Morello user-space addresses fit in 48 bits, no address bits are lost. This is a latent concern, not a runtime bug.

### [2026-06-06] Scribe -- Phase 4 (Build)
- Phase 4 (Build) completed -- 0 files modified, 0 anti-patterns resolved
- Build verification: 8/8 checks PASS, VERDICT: SUCCESS
- Zero compilation errors, zero CHERI warnings, zero source modifications needed
- Binary `xxhsum` verified as EF_AARCH64_CHERI_PURECAP via morello_elf
- No build-fixer dispatched (cheri-triage confirmed clean build)
- All 16 anti-pattern instances (AP03, AP11, AP12) remain open as latent concerns -- they do not produce CHERI warnings or runtime faults on Morello
- Updated YAML header: status to "completed", build_status to "passed", last_agent to "cheri-triage"

### [2026-06-06] Scribe -- Phase 5 (Test)
- Phase 5 (Test) completed -- 6/6 tests passing
- Test verification: 6/6 PASS, VERDICT: SUCCESS
- `make check` passes completely (sanity test + CLI battery)
- strace confirms zero CHERI faults at runtime
- No test-fixer dispatched -- all tests pass unmodified on CHERI purecap
- Zero source modifications for the entire port (build and test phases)
- All 16 anti-pattern instances (AP03, AP11, AP12) remain open as latent concerns -- functionally correct on Morello but not idiomatic CHERI code
- Updated YAML header: test_status to "passed", last_agent to "scribe"

### [2026-06-06] Finalizer -- Phase 6
- Assembled complete project recipe under projects/xxhash/
- cherilinux.patch: empty (zero source modifications needed)
- Dockerfile: FROM cheri-linux, clones at pinned ref, applies patch, builds, verifies purecap ELF
- PATCHES.md: documents zero-change port with latent AP03/AP11/AP12 observations
- project.yaml: validated against schema -- metrics: 0 files changed, 0 insertions, 0 deletions, 6/6 tests passing, 0 CHERI faults
- build.sh and test.sh: retained from planner (already validated in Phases 4-5)
- All 7 deliverable files present and verified
- Schema validation: PASS

### [2026-06-06] Scribe -- Phase 6 (Finalize)
- Phase 6 (Finalize) completed -- projects/xxhash/ recipe generated
- Verified all 7 deliverable files present: project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md
- cherilinux.patch is empty (zero source modifications -- xxHash is CHERI-clean)
- project.yaml metrics consistent with port-notes: 0 files changed, 0 insertions, 0 deletions, 6/6 tests passing, 0 CHERI faults
- PATCHES.md correctly documents zero-change port with latent AP03/AP11/AP12 observations
- Dockerfile builds FROM cheri-linux, clones at pinned ref, applies patch, builds, verifies purecap ELF
- Dependencies & Infra Suggestions section verified complete (no dependencies)
- All sections consistent across deliverables -- no discrepancies found
- Updated YAML header: last_agent to "scribe"

### [2026-06-06] Guide-Updater -- Phase 8
- Added dedicated "xxHash 0.8.3 lessons" subsection to guide/src/project-notes.md
- No new anti-patterns discovered (AP count unchanged at AP53)
- No corrections to existing guide content needed
- No new dependencies -- xxHash is self-contained, Dockerfile confirmed correct
- No infra suggestions needed
- Bumped guide version 1.0.0 -> 1.0.1

### [2026-06-06] Scribe -- Phase 8 (Final)
- Phase 8 completed -- CHERI purecap port finalized. 0 files modified, 0 anti-patterns resolved/16 anti-patterns found
- Updated YAML header: phase to "Phase 8 (Final)", status to "completed", last_agent to "scribe"
- Verified all port-notes sections complete: Project Info, Dependency Assessment, Configure Flags, Anti-Pattern Scan Results, Active Anti-Patterns, Architectural Decisions, User Decisions, Porting Plan Summary, Files Modified, Blockers, Test Results, Dependencies & Infra Suggestions, Session Log
- No placeholder text remaining in any section
- All tables well-formatted and consistent
- Committed projects/xxhash/ recipe (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md)
- Committed guide/ updates (guide/src/project-notes.md, guide/VERSION 1.0.0 -> 1.0.1)
- Tagged: ports-v1.0.1, guide-v1.0.1
