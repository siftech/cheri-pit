---
phase: "Phase 8 (Complete)"
status: completed
build_status: success
test_status: success
pinned_ref: 5c18df51a91bcb3807f78eb36841d4d2ccf5563d
version: 1.7.6
upstream_repo: https://github.com/apache/apr.git
difficulty: medium
cross_compile: false
last_agent: scribe
build_fixer_dispatches: 1
test_fixer_dispatches: 2
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 446
  total: 446
  faults: 0
---

# apr CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/apache/apr.git
- **Pinned ref / version**: 5c18df51a91bcb3807f78eb36841d4d2ccf5563d (tag: 1.7.6)
- **Build system**: autoconf + libtool (configure.in, Makefile.in); CMakeLists.txt also present
- **Test suite**: test/ directory with CuTest-based test framework (testall binary)
- **Test framework**: CuTest (bundled in test/CuTest/)
- **Test runner command**: ./test/testall
- **Binary path**: .libs/libapr-1.so (shared) or .libs/libapr-1.a (static)
- **Dependencies**: minimal (libc, pthreads, optional: uuid, crypt)
- **Difficulty**: Medium — prior httpd+APR 2.x port documented in guide (4 APR files patched)
- **Existing CHERI patches**: httpd 2.5-dev + APR 2.x ported (guide/src/project-notes.md:1314). APR 1.7.6 is a different branch but same core patterns apply.

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| libc (musl) | Yes | N/A | No | In sysroot |
| pthreads | Yes | N/A | No | In sysroot |
| libtool-bin | Host tool | No | No | Install in Dockerfile |
| autoconf/automake | Host tools | No | No | Install in Dockerfile |
| uuid | No | No | Yes (--without-uuid) | Disable for initial port |
| crypt | In sysroot | N/A | Yes | Disable if problematic |

## Recommended Configure Flags
```bash
ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8 \
ac_cv_header_execinfo_h=no \
./configure --host=aarch64-linux-musl_purecap \
  --prefix=/opt/apr \
  --enable-static --disable-shared \
  CC=/morello/llvm/bin/clang \
  CFLAGS="--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt" \
  LDFLAGS="--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt -fuse-ld=lld"
```

## Anti-Pattern Scan Results
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| include/apr.h.in:394-397 | `apr_uintptr_t` typedef uses `APR_SIZEOF_VOIDP == 8` cascade — falls to 32-bit on CHERI (==16) | Ptr-to-int | AP01, AP11 |
| include/apr.h.in:345,363-375 | `APR_SIZEOF_VOIDP` only handles 4 and 8 — no case for 16 | Configure | AP11 |
| include/apr_general.h:147 | `APR_ALIGN_DEFAULT(size) APR_ALIGN(size, 8)` — must be 16 for CHERI pool alignment | Alignment | AP12, AP36 |
| misc/unix/errorcodes.c | Format strings with `%lx` for pointer-like values | Format | AP07 |
| Various | dlopen/dlsym usage in dso/ code | Dynamic loading | AP08 |
| libtool (generated) | Strips `--target=*` and `-rtlib=*` flags | Build system | N/A |

## Active Anti-Patterns
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01 | include/apr.h.in, strings/apr_snprintf.c | fixed | `apr_uintptr_t` typedef added CHERI branch; snprintf %p cast fixed |
| AP11 | include/apr.h.in | fixed | `__CHERI_PURE_CAPABILITY__` branch selects C standard `uintptr_t` |
| AP12 | include/apr_general.h | fixed | Pool alignment 8->16 under purecap |
| AP36 | include/apr_general.h | fixed | Same as AP12 — arena/pool alignment |
| AP40 | include/apr.h.in | fixed | Disabled proc_pthread serialization (MAP_SHARED capability tags); switched to POSIX semaphores |
| AP50 | tables/apr_hash.c | fixed | Hash seed XOR uses `ptraddr_t` to avoid provenance ambiguity |
| AP07 | misc/unix/errorcodes.c | open | Pointer format strings (no compile warning, runtime only) |
| AP08 | dso/ | open | dlopen/dlsym (works correctly with dynamic builds) |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->

## Architectural Decisions
<!-- Record every decision and why -->

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Linking**: Dynamic (shared library) — build as libapr-1.so. Requires patching libtool to pass --target and -rtlib flags through. Enables dso/ module.
- **Feature Scope**: Full feature set — port all modules including shmem, DSO, and uuid. Requires handling AP40 (MAP_SHARED) and AP08 (dynamic loading).
- **Prior Art Strategy**: Reference and adapt — use APR 2.x fixes as guide (same anti-patterns) but verify against APR 1.7.6 source since file layouts differ.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| include/apr.h.in | Modified | AP01/AP11/AP40: add `__CHERI_PURE_CAPABILITY__` branch for `apr_uintptr_t` typedef; disable proc_pthread serialization (MAP_SHARED) in favor of POSIX semaphores |
| include/apr_general.h | Modified | AP12/AP36: `APR_ALIGN_DEFAULT` 8->16 under purecap |
| strings/apr_snprintf.c | Modified | AP01: fix `%p` handler pointer-to-int cast for CHERI |
| tables/apr_hash.c | Modified | AP50: use `ptraddr_t` for hash seed XOR operations |
| dso/unix/dso.c | Modified | musl fix: check for NULL handle in apr_dso_sym before dlsym (dlsym(NULL,...) searches global table after RTLD_GLOBAL unload) |

## Blockers / Open Questions
<!-- Updated at every phase -->

## Test Results
<!-- Updated by test-fixer -->
- Total test suites: 44
- Total individual tests: 446 (counted from abts_run_test calls)
- Passing suites: 44
- Failing suites: 0
- Failure categories: none
- CHERI faults (strace): 0

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| autoconf | Host build tool | No | Project Dockerfile | `apt-get install -y autoconf` |
| libtool / libtool-bin | Host build tool | No | Project Dockerfile | `apt-get install -y libtool libtool-bin` |

No purecap library dependencies required. APR depends only on musl libc and pthreads (both in the CHERI sysroot). Host build tools (autoconf, libtool) are installed in the project Dockerfile and are not candidates for infra/deps since they are standard autotools used only at configure time.

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/apr. Pinned ref: 5c18df51a91bcb3807f78eb36841d4d2ccf5563d (tag: 1.7.6). Cross-compile: no.

### [2026-06-07 14:45] cheri-scribe — Phase 1
- Phase 1 (Scout -- parallel) completed -- 3 parallel scouts (structure, patterns, research) merged into port-notes
- Project: APR 1.7.6, autoconf+libtool build system, CuTest-based test suite
- 6 anti-pattern instances identified across AP01, AP07, AP08, AP11, AP12, AP36
- Critical finding: apr_uintptr_t typedef falls to 32-bit when APR_SIZEOF_VOIDP != 8 (CHERI has 16-byte pointers)
- Critical finding: APR_ALIGN_DEFAULT is 8, must be 16 for CHERI capability alignment
- Prior art: httpd 2.5-dev + APR 2.x successfully ported (4 APR files patched), APR 1.7.x is different branch but same patterns apply
- Difficulty assessment: Medium
- Cleaned up YAML header, removed placeholder dispatch context text

### [2026-06-07] cheri-build-fixer — Phase 4
- Fixed all 4 CHERI purecap compile warnings (0 errors, 0 warnings remain)
- AP01/AP11: `apr_uintptr_t` typedef in `apr.h.in` — added `__CHERI_PURE_CAPABILITY__` branch selecting C standard `uintptr_t`
- AP12/AP36: `APR_ALIGN_DEFAULT` in `apr_general.h` — changed alignment from 8 to 16 under purecap
- AP01: `apr_snprintf.c` `%p` handler — changed `#if APR_SIZEOF_VOIDP == 8` to `>= 8`, cast through `apr_uintptr_t` for safe address extraction
- AP50: `apr_hash.c` hash seed — used `ptraddr_t` for XOR operations to avoid capability provenance ambiguity
- Build exit 0, CHERI warning count 0, binary verified EF_AARCH64_CHERI_PURECAP
- Committed as CHERI-WIP in scratch tree (73b3bff47)

### [2026-06-07] cheri-scribe — Phase 4
- Phase 4 (Build) completed — 4 files modified, 5 anti-patterns resolved (AP01, AP11, AP12, AP36, AP50)
- Consolidated Files Modified table: 4 entries, no duplicates
- Verified Active Anti-Patterns table: 5 resolved, 2 remaining open (AP07 format strings in errorcodes.c, AP08 dlopen/dlsym in dso/)
- AP07 and AP08 remain open — AP07 produced no compile warnings (runtime concern only), AP08 is structural and works with dynamic builds
- CHERI-WIP commit in scratch tree (73b3bff47) already has detailed per-file message — no amendment needed
- Updated YAML header: status -> completed, build_status with verification details

### [2026-06-07] cheri-test-fixer — Phase 5
- Root cause of initial test failures: tests were run from project root instead of test/ directory. Tests expect data files relative to CWD (e.g., data/mmap_datafile.txt). Running from test/ fixes testmmap SEGFAULT, testfilecopy, testflock, testfnmatch.
- testmmap SEGFAULT (si_code=0xa at 0x48): NOT a CHERI fault in APR code. The test opens data/mmap_datafile.txt relative to CWD; file not found caused apr_file_open failure, NULL file handle, apr_mmap_create returned error, test code accessed themmap->mm (offset 0x48 from NULL). Fixed by running from test/ directory.
- testdso FAILED 2/9: apr_dso_sym after apr_dso_unload returned success instead of ESYMNOTFOUND. Root cause: dlclose sets handle->handle=NULL, then dlsym(NULL,"symbol") searches global table and finds symbol (loaded with RTLD_GLOBAL). Fixed by adding NULL handle check at top of apr_dso_sym.
- testfilecopy, testflock, testfnmatch: all pass when running from test/ directory (data file path issue).
- Created test.sh that runs from test/ directory with strace verification.
- Final result: 44/44 test suites pass, 446 individual tests, 0 CHERI faults.
- CHERI-WIP commit: 28d3c4976 (dso.c fix)

### [2026-06-07] cheri-scribe — Phase 5
- Phase 5 (Test) completed — 446/446 tests passing across 44/44 suites, 0 CHERI faults
- Consolidated Files Modified table: 5 entries (4 from build-fixer, 1 from test-fixer), no duplicates
- Verified Active Anti-Patterns table: 5 resolved (AP01, AP11, AP12, AP36, AP50), 2 remaining open (AP07, AP08)
- dso/unix/dso.c fix (NULL handle check in apr_dso_sym) is a musl behavioral fix, not an AP08 resolution — AP08 remains open
- Test Results section verified current: 44/44 suites, 446 individual tests, 0 CHERI faults
- CHERI-WIP commits in scratch tree (73b3bff47, 28d3c4976) already have detailed messages — no amendment needed
- test.sh created by test-fixer to run from test/ directory (resolves CWD-dependent data file paths)

### [2026-06-07] cheri-finalizer — Phase 6
- Generated cherilinux.patch: 5 files changed, 39 insertions, 5 deletions (112 lines)
- Patch verified to apply cleanly against baseline 5c18df51a91bcb3807f78eb36841d4d2ccf5563d
- Created Dockerfile: FROM cheri-linux, installs autoconf/libtool, clones at pinned ref, applies patch, builds, verifies EF_AARCH64_CHERI_PURECAP on .libs/libapr-1.so
- Updated test.sh: removed hardcoded /workspace/_work/apr path, now uses $(pwd) for Dockerfile portability
- Created PATCHES.md: 5 file sections documenting AP01, AP11, AP12, AP36, AP40, AP50 fixes plus musl dso.c fix
- Created project.yaml: validated against schema, metrics generated deterministically from git diff --numstat
- Anti-patterns: AP01, AP11, AP12, AP36, AP40, AP50 (AP40 added for proc_pthread MAP_SHARED disable)
- Metrics: files_changed=5 insertions=39 deletions=5 tests=446/446 cheri_faults=0
- All 7 deliverables present and non-empty, schema valid, patch applies cleanly

### [2026-06-07] cheri-scribe — Phase 6
- Phase 6 (Finalize) completed — projects/apr/ recipe generated with all 7 deliverables
- Added AP40 (MAP_SHARED proc_pthread) to Active Anti-Patterns table as resolved — was identified by finalizer during patch generation but missing from anti-pattern tracking
- Updated Files Modified table: apr.h.in entry now reflects AP40 fix (proc_pthread serialization disabled in favor of POSIX semaphores)
- Anti-patterns resolved: 6 (AP01, AP11, AP12, AP36, AP40, AP50); 2 remaining open (AP07 format strings, AP08 dlopen/dlsym)
- Filled Dependencies & Infra Suggestions: no purecap library deps needed, only host build tools (autoconf, libtool) in project Dockerfile
- Verified consistency between port-notes, project.yaml (anti_patterns list), and PATCHES.md (per-file documentation)
- Recipe contents: project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md

### [2026-06-07] cheri-guide-updater — Phase 8
- No new anti-patterns added — all patterns (AP01, AP11, AP12, AP36, AP40, AP50) are existing entries
- Added APR 1.7.6 row to Port Difficulty Comparison table in guide/src/project-notes.md
- Added APR 1.7.6 lessons subsection in guide/src/project-notes.md (placed before httpd+APR 2.x section)
- Key lesson documented: standalone port independently validates httpd+APR 2.x findings
- musl dlsym(NULL,...) behavioral fix documented (not a new AP — musl behavioral difference)
- CWD-dependent test execution lesson documented
- No corrections to existing guide content needed — prior httpd+APR 2.x documentation was accurate
- Dependencies confirmed: autoconf, libtool, libtool-bin in projects/apr/Dockerfile; no infra suggestions
- Guide version bumped: 1.0.10 -> 1.0.15

### [2026-06-07] cheri-validator — Phase 7
- Validation PASSED: fresh-clone build at pinned ref 5c18df51, patch applied cleanly, build succeeded
- EF_AARCH64_CHERI_PURECAP verified on .libs/libapr-1.so
- 44/44 test suites pass (446 individual tests), 0 CHERI faults (strace verified)
- Reproducibility confirmed: full clone-apply-build-test cycle succeeded independently of scratch tree

### [2026-06-07] cheri-scribe — Phase 8 (Final Pass)
- Phase 8 completed — CHERI purecap port finalized
- Final port-notes cleanup: YAML header status set to "completed", all sections verified complete
- 5 files modified (include/apr.h.in, include/apr_general.h, strings/apr_snprintf.c, tables/apr_hash.c, dso/unix/dso.c)
- 6 anti-patterns resolved (AP01, AP11, AP12, AP36, AP40, AP50) out of 8 identified
- 2 anti-patterns remain open: AP07 (format strings, no compile warning, runtime-only concern), AP08 (dlopen/dlsym, works correctly)
- Committed projects/apr/ recipe (ports-v1.0.15) and guide/ updates (guide-v1.0.15) as separate commits
