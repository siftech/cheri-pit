---
phase: Phase 8 (Complete)
status: completed
build_status: success
test_status: success
pinned_ref: 8f48565e5cfedc74d3f7512f1e0188e9d85dc1de
version: 1.8.1
upstream_repo: https://github.com/dgibson/dtc.git
difficulty: low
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
  passing: 2068
  total: 2068
  faults: 0
---

# dtc CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/dgibson/dtc.git
- **Pinned ref / version**: 8f48565e5cfedc74d3f7512f1e0188e9d85dc1de (v1.8.1)
- **Build system**: Make (GNU Makefile) -- override CC, CFLAGS, LDFLAGS on command line; uses pkg-config for optional deps
- **Test suite**: Custom shell-based harness (`tests/run_tests.sh`), ~50-80 test cases
- **Test framework**: Custom (shell harness + individual C test programs)
- **Test runner command**: `make check` or `cd tests && ./run_tests.sh`
- **Test location**: `tests/` directory
- **Binary path**: `dtc` (main binary); also `fdtdump`, `fdtget`, `fdtput`, `fdtoverlay`; `libfdt/libfdt.a` / `libfdt.so`
- **Codebase size**: ~22,000 lines of C across ~107 files
- **Dependencies**: flex, bison (required); libyaml (optional, YAML input support); valgrind (optional, test memory checking); no threading, no mmap, no IPC
- **Difficulty**: LOW -- only 1 high-severity anti-pattern; core dtc/libfdt is naturally CHERI-safe (integer-offset design)
- **Existing CHERI patches**: None specific to CHERI Linux. CheriBSD inherits dtc from FreeBSD base system. This is the first CHERI Linux port.

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| flex       | Check needed | No                | No (required) | Must be available at build time (host tool, not linked) |
| bison      | Check needed | No                | No (required) | Must be available at build time (host tool, not linked) |
| libyaml    | Check needed | No                | Yes (optional) | Disable via `NO_YAML=1` if not in purecap sysroot |
| valgrind   | No           | No                | Yes (optional) | Test-only; disable if unavailable |

## Recommended Configure Flags
- Override `CC`, `CFLAGS`, `LDFLAGS` on the make command line
- `NO_YAML=1` if libyaml is not available in the purecap sysroot
- `NO_VALGRIND=1` for test runs without valgrind
- Dynamic linking needed for 2 test programs (`asm_tree_dump.c`, `value-labels.c`) that use `dlopen()`/`dlsym()`

## Anti-Pattern Scan Results
| File | Pattern Found | Severity | AP ID | Description |
|------|--------------|----------|-------|-------------|
| `tests/tests.h:22-23` | `PALIGN` casts ptr to `unsigned long` | HIGH | AP01, AP03 | Destroys capability tag. Fix: `__builtin_align_up(p, a)` |
| `fdtdump.c:23-24` | `PALIGN` casts ptr to `uintptr_t` | MEDIUM | AP03 | Works on CHERI but `__builtin_align_up()` preferred |
| `fdtdump.c:49,105,141,142` | `uintptr_t blob_off` for offset arithmetic | MEDIUM | AP01 | Works but `ptraddr_t` more idiomatic |
| `fdtoverlay.c:116,135` | `(unsigned long)` on `size_t` for `%lu` | LOW | AP07 | Should use `%zu` format specifier |
| `tests/value-labels.c:78-80` | `(long)` on `ptrdiff_t` for `%ld` | LOW | AP07 | Should use `%td` format specifier |
| `tests/asm_tree_dump.c:31,35` | `dlopen()`/`dlsym()` in tests | LOW | AP08 | Requires dynamic linking |
| `tests/value-labels.c:60,73,94` | `dlopen()`/`dlsym()` in tests | LOW | AP08 | Requires dynamic linking |

### Safe Patterns (No Fix Needed)
- `libfdt/libfdt.h` (6 sites) -- const-strip via `(void*)(uintptr_t)` -- CHERI-safe
- `libfdt/libfdt_internal.h` (2 sites) -- same const-stripping pattern
- `libfdt/fdt_rw.c:261,506` -- same const-stripping
- `libfdt/fdt.c:26,94` -- `(uintptr_t)fdt & 7` alignment check -- works on CHERI
- `dtc.h:105` -- `ALIGN` macro used only with integer arguments
- `libfdt/libfdt_internal.h:10-11` -- `FDT_ALIGN`/`FDT_TAGALIGN` -- integer-only

### Clean Anti-Patterns (Not Found)
AP02, AP05, AP10, AP11, AP12, AP15, AP18, AP23 -- none detected. No musl incompatibilities. No architecture-specific code.

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01 | `tests/tests.h`, `fdtdump.c` | fixed | Pointer-to-integer cast destroys tag -- replaced with `__builtin_align_up()` and `ptraddr_t` |
| AP03 | `tests/tests.h`, `fdtdump.c` | fixed | PALIGN macro -- replaced with `__builtin_align_up()` |
| AP07 | `fdtoverlay.c`, `tests/value-labels.c`, `fdtdump.c` | fixed | Format specifier mismatches -- `%zu` for `size_t`, `%td` for `ptrdiff_t`, `%lx` for `ptraddr_t` |
| AP08 | `tests/asm_tree_dump.c`, `tests/value-labels.c` | open | `dlopen()`/`dlsym()` -- requires dynamic linking support |
| AP17 | `checks.c` | fixed | Buffer over-read: %s on non-null-terminated prop value in check_alias_paths -- CHERIBNDERR (0xc) |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Port complete. No further dispatches needed.

## Key Files
- `dtc.h` -- main header, ALIGN macro (integer-only, safe)
- `util.h` -- xmalloc/xrealloc wrappers (standard malloc, safe)
- `tests/tests.h` -- test utilities including PALIGN macro (CHERI-unsafe!)
- `libfdt/libfdt.h` -- public API
- `libfdt/libfdt_internal.h` -- internal helpers, FDT_ALIGN (integer-only, safe)

## Existing CHERI Work
- **CheriBSD/FreeBSD**: dtc is included in FreeBSD base system; CheriBSD inherits it. Targets FreeBSD + CHERI-RISC-V/Morello.
- **CHERI Porting Guide**: dtc is already listed in the difficulty comparison table as "Small | 3 | Low | Buffer overread" and under "Projects that port easily" due to integer-offset-based API design.
- **This port**: First CHERI Linux + musl port. Build system differences (FreeBSD make vs GNU make) mean CheriBSD patches may not apply directly.
- **Key insight**: libfdt's API works with integer offsets into a flat binary blob, not pointer arithmetic, making it inherently CHERI-safe.

## Architectural Decisions
<!-- Record every decision and why -->
- Build statically with `STATIC_BUILD=1` to avoid needing a purecap dynamic linker for the tools, and to exclude `dlopen`-based tests naturally.
- Use `EXTRA_CFLAGS` (not overriding `CFLAGS`) to inject purecap flags, preserving the Makefile's own warning/optimization flags.
- The `fdtdump.c` `blob_off` variable and offset computations should use `ptraddr_t` instead of `uintptr_t` since these are address-only offsets for debug printing, not values that need to round-trip back to pointers.
- The `tests/tests.h` PALIGN macro needs `__builtin_align_up()` to replace the integer cast approach.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Scope**: Full port — all tools (dtc, fdtdump, fdtget, fdtput, fdtoverlay), libfdt, and the full test suite
- **libyaml**: Disable with NO_YAML=1 (skip YAML input support)
- **dlopen tests**: Build statically, skip asm_tree_dump and value-labels tests (use dlopen/dlsym)

## Plan Summary

### Build Strategy
- Make-based build with `EXTRA_CFLAGS` for purecap flags, `CC` and `LDFLAGS` overridden
- `STATIC_BUILD=1`, `NO_YAML=1`, `NO_VALGRIND=1`
- All tools built: dtc, fdtdump, fdtget, fdtput, fdtoverlay, convert-dtsv0
- libfdt.a built (shared lib excluded due to STATIC_BUILD)
- Configure flags validated via dry-run (3 errors found in fdtdump.c)

### Anticipated Fixes (4 files)
1. **fdtdump.c** (AP01/AP03/AP07): `blob_off` type change to `ptraddr_t`; PALIGN macro fix; format specifier fixes for offset printing
2. **tests/tests.h** (AP01/AP03): PALIGN macro rewrite to use `__builtin_align_up()`
3. **fdtoverlay.c** (AP07): `%lu` format for `size_t` should be `%zu`
4. **tests/value-labels.c** (AP07): `%ld` for `ptrdiff_t` should be `%td` (not built in static mode but should be fixed for completeness)

### Test Strategy
- `make check` with same build flags
- `NO_PYTHON=1` (pylibfdt not built for purecap)
- `STATIC_BUILD=1` naturally excludes asm_tree_dump and value-labels tests
- Full test suites: libfdt, utilfdt, dtc, dtbs_equal, fdtget, fdtput, fdtdump, fdtoverlay
- strace verification for silent CHERI faults

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| `fdtdump.c` | AP01/AP03/AP07 | `blob_off` uintptr_t->ptraddr_t; PALIGN->__builtin_align_up(); format specifiers |
| `tests/tests.h` | AP01/AP03 | PALIGN macro: __builtin_align_up() under CHERI guard |
| `fdtoverlay.c` | AP07 | %lu/(unsigned long) -> %zu for size_t (2 sites) |
| `tests/value-labels.c` | AP07 | %ld/(long) -> %td for ptrdiff_t |
| `checks.c` | AP17 (buffer over-read) | %s -> %.*s for non-null-terminated property values in check_alias_paths |

## Blockers / Open Questions
<!-- Updated at every phase -->
None. Port complete.

## Test Results
<!-- Updated by test-fixer -->
- Total tests: 2068
- Passing: 2068
- Failing: 0
- Failure categories: none
- CHERI faults (must be 0): 0

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| flex       | Host build tool | Yes (base image) | N/A | N/A |
| bison      | Host build tool | Yes (base image) | N/A | N/A |

No new dependencies. flex and bison are host-side tools already in the base image.
libyaml disabled via NO_YAML=1. No purecap libraries needed.
No infra suggestions.

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/dtc. Pinned ref: 8f48565e5cfedc74d3f7512f1e0188e9d85dc1de (v1.8.1). Cross-compile: no.

### [2026-06-06] Test-Fixer — Phase 5
- Diagnosed 4 test failures: all 4 failing tests crashed with SIGSEGV when processing tests/aliases.dts
- strace confirmed CHERIBNDERR (si_code=0xc) -- out-of-bounds read in strchrnul called from strchr
- Root cause: checks.c:check_alias_paths() used %s format to print prop->val.val in FAIL_PROP, but the `nonull = [626164]` property value is NOT null-terminated (3 bytes of data, no trailing '\0'). The %s format reads past the allocated buffer searching for null, triggering CHERIBNDERR since CHERI capability bounds are tight.
- Fix: changed `%s` to `%.*s` with `prop->val.len` to bound the string read (1 file, 1 line change)
- This is a pre-existing undefined behavior (buffer over-read) that CHERI makes a hard fault
- Full test suite: 2068/2068 PASS, 0 FAIL, 0 CHERI faults
- Committed as 81c819e

### [2026-06-06] Build-Fixer — Phase 4
- Fixed 4 source files: fdtdump.c, tests/tests.h, fdtoverlay.c, tests/value-labels.c
- AP01/AP03: Replaced PALIGN macros with __builtin_align_up() (fdtdump.c unconditional, tests/tests.h guarded with __CHERI_PURE_CAPABILITY__)
- AP01: Changed blob_off from uintptr_t to ptraddr_t in fdtdump.c (address-only, no round-trip needed)
- AP07: Fixed format specifiers: %lx with ptraddr_t (fdtdump.c), %zu for size_t (fdtoverlay.c), %td for ptrdiff_t (value-labels.c)
- Build clean: 0 errors, 0 CHERI warnings
- All 5 binaries verified EF_AARCH64_CHERI_PURECAP: dtc, fdtdump, fdtget, fdtput, fdtoverlay
- libfdt.a built successfully
- Committed as 924e6c5

### [2026-06-06 00:00] Planner — Phase 3
- Created porting plan based on scout findings and user decisions
- User decisions acknowledged: full scope (all tools + full tests), NO_YAML=1, STATIC_BUILD=1 (skip dlopen tests)
- Dry-run build attempted: 3 compile errors in fdtdump.c (format specifier mismatches with `uintptr_t` offset arithmetic under CHERI)
- All other source files (dtc core, libfdt, tests) compile cleanly
- Created build.sh and test.sh scripts
- Estimated 4 files need modification, all LOW-MEDIUM severity

### [2026-06-06] Guide-Updater -- Phase 8
- No new anti-patterns: AP01, AP03, AP07, AP17 all confirmed by this port
- Updated dtc row in difficulty comparison table: predicted Low, confirmed Low, 5 files changed, +22/-15
- Added dtc v1.8.1 lessons subsection to project-notes.md (integer-offset API design, PALIGN fix, AP17 buffer overread, EXTRA_CFLAGS build tip, STATIC_BUILD test exclusion)
- Updated Build System Tips in index.md: added EXTRA_CFLAGS guidance for Make projects
- Dependencies: flex/bison in base image, no new deps, no infra suggestions
- Bumped guide version: 1.0.0 -> 1.0.1
- Files edited: guide/src/project-notes.md, guide/src/index.md, guide/VERSION

### [2026-06-07] Scribe -- Phase 8 (Final Pass)
- Final documentation cleanup: updated YAML header to phase "Phase 8 (Complete)", status "completed"
- Verified all port-notes sections complete, no placeholder text remaining, all tables well-formatted
- Committed project recipe: projects/dtc/ (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md)
- Committed guide updates: guide/VERSION (1.0.1), guide/src/index.md, guide/src/project-notes.md
- Tagged ports-v1.0.1 and guide-v1.0.1
- Phase 8 completed -- CHERI purecap port finalized. 5 files modified, 4 anti-patterns resolved/5 anti-patterns found (AP08 remains open: dlopen tests excluded via STATIC_BUILD)

### [2026-06-06] Finalizer -- Phase 6
- Generated cherilinux.patch from git diff 8f48565..HEAD (5 files, +22/-15 lines)
- Verified patch applies cleanly against baseline in disposable worktree
- Created Dockerfile (FROM cheri-linux, clones at pinned ref, applies patch, builds, verifies purecap ELF)
- Created PATCHES.md with per-file rationale keyed to AP01, AP03, AP07, AP17
- Created project.yaml with deterministic metrics: files_changed=5, insertions=22, deletions=15, tests=2068/2068, cheri_faults=0
- Validated project.yaml against projects/schema/project.schema.json -- VALID
- Verified existing build.sh and test.sh are production-ready (correct purecap flags, no template placeholders)
- All 7 required deliverables present and non-empty
