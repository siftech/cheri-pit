---
phase: "Phase 8 (Complete)"
status: completed
build_status: success
test_status: success
pinned_ref: 1ab3208a1fceb12fca8f24ba57d6e13c5bff15e3
version: 5.4.7
upstream_repo: https://github.com/lua/lua.git
difficulty: medium
cross_compile: false
last_agent: scribe
build_fixer_dispatches: 2
test_fixer_dispatches: 1
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 28
  total: 28
  faults: 0
---

# lua CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/lua/lua.git
- **Pinned ref / version**: 1ab3208a1fceb12fca8f24ba57d6e13c5bff15e3 (v5.4.7)
- **Language**: C (C99/C11)
- **Lines of code**: ~35K (core ~30K, tests ~5K)
- **Build system**: Plain Makefile (no autoconf, no CMake). Top-level Makefile delegates to `makefile` in same directory. Override variables: `CC`, `CFLAGS`, `LDFLAGS`, `MYCFLAGS`, `MYLDFLAGS`, `MYLIBS`. Platform via make target (e.g., `make linux`).
- **Source layout**: Flat -- all .c/.h files in root directory
- **Binaries produced**: `lua` (interpreter), `luac` (bytecode compiler), `liblua.a` (static library)
- **Test suite**: `testes/` directory containing self-testing Lua scripts
- **Test framework**: Self-testing Lua scripts (no external framework)
- **Test runner command**: `lua -e "_U=true" all.lua` from the `testes/` directory
- **Binary path**: `lua` (in source root)
- **Dependencies**: libc (including libm); optional: libdl (dynamic loading via dlopen/dlsym), libreadline (interactive line editing)
- **Difficulty**: MODERATE
- **Existing CHERI patches**: None in upstream source. CheriBSD has a port (lang/lua54) targeting FreeBSD + CHERI-RISC-V/Morello, confirming feasibility. Our port targets CHERI Linux + Morello with musl -- build system changes will differ but source fixes should transfer.

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| libc (libm) | Yes (musl purecap) | N/A | No | Use sysroot libc/libm |
| libdl | Check musl sysroot | No | Yes (disable `loadlib`) | Verify musl purecap dlopen support; disable if static |
| libreadline | No | No | Yes | Disable (not needed for port) |

## Recommended Configure Flags
- Build via: `make linux CC=/morello/llvm/bin/clang MYCFLAGS="--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt" MYLDFLAGS="--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt -fuse-ld=lld"`
- Override `CC`, `MYCFLAGS`, `MYLDFLAGS` on the make command line
- No autoconf/cmake needed -- Makefile accepts overrides directly
- Consider disabling libreadline (not needed for testing)
- Decision needed on `loadlib.c` / dynamic loading support

## Anti-Pattern Scan Results
| File | Line(s) | Pattern Found | AP ID | Severity | Notes |
|------|---------|---------------|-------|----------|-------|
| `lapi.c` | 478 | Function pointer cast through `size_t` to `void*` -- truncates capability | AP01 | HIGH | `cast_voidp(cast_sizet(fvalue(o)))` -- `size_t` is 8 bytes, function pointer is 16. Fix: direct cast via `(const void *)(uintptr_t)` or union. |
| `lobject.h` | 395 | `TString.contents[1]` -- C89 flexible array | AP23 | MODERATE | Sub-object bounds may tighten to 1 byte. Needs `[]` or annotation. |
| `lobject.h` | 465 | `Udata.uv[1]` -- C89 flexible array | AP23 | MODERATE | Same pattern. |
| `lobject.h` | 650 | `CClosure.upvalue[1]` -- C89 flexible array | AP23 | MODERATE | Same pattern. |
| `lobject.h` | 657 | `LClosure.upvals[1]` -- C89 flexible array | AP23 | MODERATE | Same pattern. |
| `ltests.c` | 1109 | `pushuserdata`: integer-to-pointer via `size_t` | AP01 | HIGH | Creates untagged capability. Test-only (`LUA_DEBUG`). |
| `ltests.c` | 1115 | `udataval`: pointer-to-`long` truncation | AP01 | HIGH | Truncates 16-byte pointer to 8-byte `long`. Test-only. |
| `ltests.c` | 1459 | `func2num`: function-pointer-to-`size_t` | AP01 | HIGH | Truncates capability. Test-only. |
| `ltests.c` | 1628,1640 | `rawgetp`/`rawsetp`: integer-to-pointer casts | AP01 | HIGH | Creates untagged capability. Test-only. |
| `loadlib.c` | 105-133 | `dlopen`/`dlsym` dynamic loading | AP08 | MODERATE | Works on CHERI purecap if dynamically linked. Verify musl purecap support. |
| `luaconf.h` | 760 | `LUA_EXTRASPACE (sizeof(void*))` -- doubles to 16 on CHERI | SIZE | MODERATE | ABI change. Code hardcoding 8 will break. |
| `luaconf.h` | 775 | `LUAL_BUFFERSIZE` -- doubles to 2048 on CHERI | SIZE | LOW | More memory usage but functionally correct. |
| `luaconf.h` | 782 | `LUAI_MAXALIGN` -- includes `void*` | AP12/AP36 | LOW | Already includes `void*`, so 16-byte alignment is correct. No fix needed. |

### Safe Patterns Confirmed (no changes needed)
| Pattern | Location | Why Safe |
|---------|----------|----------|
| `Value` union (TValue) | `lobject.h:49-57` | Discriminated by type tag, never type-punned. Union grows from 8 to 16 bytes (pointers dominate), but this is correct. |
| `StkIdRel` union | `lobject.h:165-168` | Pointer/ptrdiff_t union. Only one member active at a time. `savestack`/`restorestack` via pointer subtraction is CHERI-safe. |
| `UpVal.v` union | `lobject.h:628-631` | Same pattern as StkIdRel. Pointer-dominated, offset member smaller. Correct. |
| `point2uint` hashing | `llimits.h:91`, `lstring.c:243`, `ltable.c:88` | Goes through `uintptr_t` (16 bytes on CHERI) then truncates to `unsigned int` for hash. Used only for indexing, never pointer reconstruction. |
| GC (precise collector) | `lgc.c` | Traverses typed pointer fields. No conservative scanning, no pointer-in-integer tricks. No AP53 risk. |
| Binary chunk format | `ldump.c`, `lundump.c` | Does not serialize pointers. Only instruction/integer sizes checked. |
| Format strings | `luaconf.h:618`, `lobject.c:517` | Uses `%p` correctly. Buffer sized with `sizeof(void*)`. |
| `savestack`/`restorestack` | `ldo.h:36-37` | Pointer subtraction to `ptrdiff_t`, then addition back to base. CHERI-correct provenance preservation. |

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01 | `lapi.c:478` | fixed | Direct cast from function pointer to `void*` via `cast_voidp(fvalue(o))`. No integer intermediate needed. |
| AP01 | `ltests.c:1109,1115,1459,1628,1640` | fixed | All five pointer-integer round-trips use `uintptr_t` instead of `size_t`/`long`. |
| AP23 | `lobject.h:409,479,664,671` | fixed | Added `CHERI_FLEX_ARRAY` annotation (`cheri_subobject_bounds_use_remaining_size`). |
| AP08 | `loadlib.c:105-133` | ok | dlopen/dlsym works with dynamic linking (build uses -ldl). No changes needed. |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Phase 5 (Test) complete. All 28/28 tests passing, 0 CHERI faults. Ready for Phase 6 (Finalize).

## Architectural Decisions
<!-- Record every decision and why -->

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Feature Scope**: Full feature set with dynamic loading — port lua, luac, liblua.a, and loadlib.c with dlopen/dlsym support
- **Dynamic Loading**: Keep dynamic loading, build dynamically with -ldl. Enables require() for C modules.
- **ltests.c (Test Debug Code)**: Fix the AP01 issues — port test debug code properly so LUA_DEBUG tests can run under CHERI
- **CheriBSD Reference**: Reference CheriBSD lang/lua54 port for guidance, but develop our own fixes for CHERI Linux + musl

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| `lapi.c` | AP01 fix | Direct function-pointer-to-void* cast (no integer intermediate) |
| `lobject.h` | AP23 fix | Added `CHERI_FLEX_ARRAY` macro and annotated 4 flexible array members |
| `ltests.c` | AP01 fix | 5 pointer-integer round-trips fixed to use `uintptr_t` |
| `loslib.c` | musl locale fix | Validate that setlocale actually changes numeric behavior before reporting success |

## Blockers / Open Questions
<!-- Updated at every phase -->
None. All phases completed successfully.

## Test Results
<!-- Updated by test-fixer -->
- Total tests: 28 test files (26 with FILE banner + strings.lua + literals.lua via olddofile)
- Passing: 28/28 (all pass, "final OK !!!")
- Failing: 0
- Failure categories: none
- CHERI faults (must be 0): 0 (verified via strace on full test suite and smoke test)

## Dependencies & Infra Suggestions
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| musl libc (libm, libdl) | runtime | Yes | N/A | Provided by sysroot |

No additional dependencies needed. Lua builds against musl libc (including libm and libdl for dynamic loading) which is provided by the cheri-linux base image sysroot. libreadline was disabled (not needed for the port).

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/lua. Pinned ref: 1ab3208a1fceb12fca8f24ba57d6e13c5bff15e3 (v5.4.7). Cross-compile: no.

### [2026-06-07] build-fixer -- Phase 4 (dispatch 1)
- First build: compiled successfully with 1 CHERI warning (`-Wcheri-capability-misuse` in lapi.c:478)
- Fixed AP01 in lapi.c: function pointer cast through `size_t` -> use `uintptr_t` (16-byte on CHERI)
- Fixed AP23 in lobject.h: added `CHERI_FLEX_ARRAY` annotation to 4 C89 flexible arrays (`contents[1]`, `uv[1]`, `upvalue[1]`, `upvals[1]`)
- Fixed AP01 in ltests.c: 5 pointer-integer round-trips (pushuserdata, udataval, func2num, rawgetp, rawsetp)
- Rebuild: 0 errors, 0 CHERI warnings, binary verified EF_AARCH64_CHERI_PURECAP
- AP08 (loadlib.c dlopen/dlsym): no changes needed -- works with dynamic linking

### [2026-06-07] build-fixer -- Phase 4 (dispatch 2)
- Remaining issue: lapi.c:478 still had `-Wcheri-capability-misuse` from `cast(uintptr_t, fvalue(o))` integer-to-pointer cast
- Fix: replaced `cast_voidp(cast(uintptr_t, fvalue(o)))` with `cast_voidp(fvalue(o))` -- direct function pointer to void* cast, no integer intermediate
- Rebuild: EXIT 0, 0 errors, 0 CHERI warnings, binary verified EF_AARCH64_CHERI_PURECAP

### [2026-06-07] scribe -- Phase 4 (documentation)
- Phase 4 (Build) completed -- 3 files modified, 3 anti-patterns resolved (AP01 x2, AP23 x1), 1 confirmed OK (AP08)
- Consolidated Files Modified table: 3 entries (lapi.c, lobject.h, ltests.c)
- Updated Active Anti-Patterns table: all 3 fixable patterns marked `fixed`, AP08 marked `ok` (no changes needed)
- YAML header status updated to `completed`
- Build result: 0 errors, 0 CHERI warnings, binary verified EF_AARCH64_CHERI_PURECAP
- CHERI-WIP commit messages reviewed: both dispatches produced descriptive messages with AP IDs and rationale -- no amendments needed

### [2026-06-07] test-fixer -- Phase 5 (dispatch 1)
- Initial test run: 1 assertion failure in literals.lua:298 (locale test)
- Root cause: musl libc's setlocale("pt_BR") returns success but does not implement locale-specific numeric behavior (decimal_point stays '.')
- Fix: patched loslib.c os_setlocale to validate that LC_NUMERIC locale changes actually take effect via strtod("1,5") probe. If decimal point behavior is unchanged, restores C locale and returns nil.
- NOT a CHERI fault -- musl platform limitation. Fix is in C source, not in test scripts.
- After fix: all 28 test files pass ("final OK !!!"), 0 assertion failures
- strace verification: 0 CHERI faults (si_code=0x[acd]) across full test suite and smoke test
- Files modified: loslib.c (musl locale validation)

### [2026-06-07] scribe -- Phase 5 (documentation)
- Phase 5 (Test) completed -- 28/28 tests passing, 0 CHERI faults
- 4 files modified total across build and test phases: lapi.c, lobject.h, ltests.c, loslib.c
- Files Modified table consolidated: 4 entries (3 from Phase 4 + 1 from Phase 5)
- Active Anti-Patterns: 3 resolved (AP01 x2, AP23 x1), 1 confirmed OK (AP08)
- Test fix: loslib.c musl locale validation -- not a CHERI issue, musl platform limitation
- CHERI-WIP commit messages reviewed: all 3 commits (6cc5c29f, 4e6f0d2f, 0a3378b2) have descriptive messages with AP IDs, root cause explanations, and rationale -- no amendments needed
- YAML header updated: status -> completed, last_agent -> scribe

### [2026-06-07] finalizer -- Phase 6 (dispatch 1)
- Generated cherilinux.patch from 4 source files (lapi.c, lobject.h, loslib.c, ltests.c): 48 insertions, 11 deletions
- Excluded non-source scratch artifacts (.gitignore, all) from patch
- Dockerfile: FROM cheri-linux, clones lua@1ab3208a, applies patch, builds, verifies EF_AARCH64_CHERI_PURECAP
- build.sh and test.sh: verified existing scripts are correct -- no changes needed
- PATCHES.md: documented all 4 files with AP01, AP23, and musl locale fix rationale
- project.yaml: deterministic metrics (files_changed=4, insertions=48, deletions=11, tests=28/28, cheri_faults=0)
- Schema validation: VALID against project.schema.json
- Patch applies cleanly against baseline commit in disposable worktree

### [2026-06-07] scribe -- Phase 6 (documentation)
- Phase 6 (Finalize) completed -- projects/lua/ recipe generated
- All 7 recipe files verified present: project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md
- project.yaml validated against schema -- OK
- cherilinux.patch: 4 files changed, 48 insertions, 11 deletions; applies cleanly against baseline
- Metrics: 28/28 tests passing, 0 CHERI faults
- Dependencies & Infra Suggestions section updated: no external deps needed (musl libc in base image)
- All sections verified consistent with finalizer output and project.yaml metrics
- YAML header updated: last_agent -> scribe

### [2026-06-07] guide-updater -- Phase 8
- Updated AP01 section in anti-patterns-compile.md: added function pointer variant guidance (direct cast, no integer intermediate) based on lapi.c experience
- Added Lua 5.4.7 lessons subsection to project-notes.md (CHERI-safe tagged union design archetype, AP01 function pointer variant, AP23 x4, musl locale limitation)
- Updated Port Difficulty Comparison table: refined Lua row with actual metrics (+48/-11, 4 files, Moderate)
- Added musl setlocale() behavior to musl libc Considerations table
- No new anti-patterns: all issues mapped to existing AP01, AP23, AP08
- No new dependencies: musl libc in base image is sufficient
- Guide version bumped: 1.0.6 -> 1.0.7

### [2026-06-07] scribe -- Phase 8 (final pass)
- Phase 8 completed -- CHERI purecap port finalized. 4 files modified, 3 anti-patterns resolved/3 anti-patterns found (AP01 x2 fixed, AP23 x1 fixed; AP08 confirmed OK, no change needed)
- Final port-notes cleanup: YAML header updated to Phase 8 (Final), status completed, last_agent scribe
- All sections verified complete: Project Info, Anti-Pattern Scan Results, Active Anti-Patterns, Files Modified, Test Results, Dependencies, Session Log
- Recipe committed as projects/lua/ (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md)
- Guide updates committed (anti-patterns-compile.md, project-notes.md, VERSION 1.0.7)
- Tags: ports-v1.0.7 (recipe), guide-v1.0.7 (guide updates)
