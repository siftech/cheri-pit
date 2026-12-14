---
phase: "Phase 8 (Complete)"
status: completed
build_status: success
test_status: success
pinned_ref: 3683f1cd7c9aa18d0f75ade9c25d93ae200188fc
version: 8.4.9
upstream_repo: https://github.com/php/php-src.git
difficulty: very-high
cross_compile: false
last_agent: scribe
build_fixer_dispatches: 4
test_fixer_dispatches: 5
finalizer_dispatches: 3
build:
  errors: 0
  cheri_warnings: 0
  binaries_verified: 1
  purecap_verified: true
test:
  passing: 10661
  total: 11737
  faults: 0
convergence:
  test:
    series: [5, 3, 1, 1, 0]
    replans: 1
    last_replan_cycle: 1
---

# php-src CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/php/php-src.git
- **Pinned ref / version**: 3683f1cd7c9aa18d0f75ade9c25d93ae200188fc (tag: php-8.4.9)
- **Build system**: autoconf/automake (configure.ac + Zend/Zend.m4 + ext/*/config.m4)
- **Test suite**: ~20,279 .phpt test files
- **Test framework**: PHP's own run-tests.php
- **Test runner command**: `TEST_PHP_EXECUTABLE=./sapi/cli/php ./sapi/cli/php run-tests.php`
- **Binary path**: sapi/cli/php
- **Dependencies**: Minimal build needs only libc; extensions have optional deps
- **Difficulty**: VERY HARD — custom allocator w/ XOR free-list, zval union, JIT, fibers
- **Existing CHERI patches**: None found

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| libxml2 | yes (purecap) | yes | --disable-xml | Enable if available |
| zlib | yes (purecap) | yes | --without-zlib | Enable if available |
| openssl | yes (purecap) | yes | --without-openssl | Disable initially |
| sqlite3 | unknown | no | --without-sqlite3 | Disable initially |
| pcre2 | bundled | n/a | n/a | Use bundled (ext/pcre) |
| oniguruma | optional | no | --disable-mbstring | Disable |

## Recommended Configure Flags
> **SUPERSEDED — `projects/php-src/build.sh` is authoritative.** The early scout/planner draft
> below (which said `--disable-fiber-asm` and lacked the extension set) does NOT match the
> committed, verified recipe. The port ships with `--enable-fiber-asm` (fibers work under purecap),
> `--without-pcre-jit`, and the full no-external-dep extension set. Reconciled configure below
> reflects build.sh at ref of the frozen recipe; do not re-derive from this section.

Reconciled to match `build.sh` (authoritative):
```
./configure \
  --disable-all --disable-cgi --disable-phpdbg --disable-fpm \
  --enable-cli --disable-shared --enable-static --without-valgrind \
  --disable-opcache-jit --without-pcre-jit \
  --enable-fiber-asm \
  --disable-zend-signals \
  --enable-pcntl --enable-posix --enable-ctype --enable-tokenizer --enable-filter \
  --enable-calendar --enable-bcmath --enable-session --enable-shmop --enable-phar \
  --enable-sockets --enable-sysvmsg --enable-sysvsem --enable-sysvshm --enable-exif \
  --host=aarch64-linux-musl \
  --build=$(uname -m)-pc-linux-gnu \
  ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8 \
  ac_cv_sizeof_intmax_t=8 ac_cv_sizeof_ssize_t=8 ac_cv_sizeof_ptrdiff_t=8 \
  ac_cv_sizeof_off_t=8 ac_cv_header_execinfo_h=no \
  php_cv_have_stack_limit=yes ac_cv_c_stack_direction=-1 \
  php_cv_align_mm="(size_t)16 (size_t)4 0" \
  php_cv_func_getaddrinfo=yes php_cv_func_copy_file_range=yes php_cv_have__asm_goto=yes
# CC=/morello/llvm/bin/clang
# CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt \
#         --target=aarch64-linux-musl_purecap -Wcheri -Wcheri-capability-misuse -Wcheri-provenance -Wno-error"
# LDFLAGS="-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt \
#          --target=aarch64-linux-musl_purecap -static -all-static"
```

## Anti-Pattern Scan Results
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| Zend/zend_alloc.c | XOR-encoded free-list pointers | Allocator | AP38 |
| Zend/zend_alloc.c | Ptr→int hash truncation + reconstruction | Ptr-int cast | AP01 |
| Zend/zend_alloc.c | Alignment detection (mm_align_test) | Alignment | AP12 |
| Zend/zend_types.h | zval union (ptr/int/double overlap) | Union type-pun | AP02 |
| Zend/zend_vm_execute.skl | Opcode handler ptr→int→ptr round-trip | Ptr-int cast | AP01 |
| Zend/zend_hash.c | HT_POISONED_PTR from integer | Ptr sentinel | AP01 |
| Zend/zend_vm_def.h | Property offset as uintptr_t | Ptr-int cast | AP01 |
| Zend/asm/*.S | Fiber context-switch assembly (arm64) | Inline asm | AP10 |
| ext/opcache/jit/ | JIT compiler (217 ptr-int casts) | JIT | AP01/AP10 |
| Zend/zend_cpuinfo.c | x86 inline asm (cpuid) | Inline asm | AP10 |
| Zend/zend_operators.h | Overflow detection inline asm | Inline asm | AP10 |

> **AP reconciliation (finalizer Phase 6):** the shipped `cherilinux.patch` contains
> [AP01, AP10, AP11, AP12, AP15, AP17, AP36, AP37, AP38, AP65] — this is the authoritative set in
> `project.yaml`. **AP02** (zval union) was scanned above but verified structurally sound under
> purecap with NO source change → dropped from the shipped set. **AP07** (pointer-format `%p`/`%tx`)
> was considered for `ext/spl/php_spl.c` but that change is an `intptr_t`→`size_t` size-match for
> `%zx`, not a pointer-format fix → AP07 dropped. Both are recorded here for provenance, not as
> shipped fixes.

## Active Anti-Patterns
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP38 | Zend/zend_alloc.c | resolved | XOR-encoded free-list → CHERI-safe obfuscation via cheri_address_set (Phase 4). Preserves capability tags; hardening intent retained. |
| AP01 | Zend/zend_alloc.c, zend_vm_execute.h, Zend/zend_weakrefs.c | resolved | Ptr→int casts fixed: VM handler int→ptr round-trip (Phase 4); WeakMap/weakref object caps recovered from companion map, not integer key (Phase 5, commit 6ecf8f3). |
| AP02 | Zend/zend_types.h | not-in-patch | zval union structurally OK (type-discriminated); verified sound under purecap — NO source change made. Considered during scan but NOT part of the shipped patch; dropped from project.yaml `anti_patterns`. |
| AP10 | Zend/asm/*.S, zend_cpuinfo.c | resolved | Fiber context-switch asm ported to purecap c-registers (Phase 4, --enable-fiber-asm); x86 cpuid asm arch-guarded (never reached on Morello). |
| AP11 | configure.ac | resolved | sizeof(void*) configure checks satisfied via ac_cv_sizeof_* overrides in build.sh (16/8). |
| AP12 | Zend/zend_alloc.c, Zend/zend_hash.c, Zend/zend_types.h | resolved | 16-align Zend MM small bins (25-bin table, min 32; commit 0fb4507) + 16-align packed HashTable data with HT_MIN_MASK=-4 (commit 6b52e66). |
| AP15 | Zend/zend_weakrefs.c, zend_weakrefs.h, zend_globals.h | resolved | WeakMap/weakref stored object identity as integer key, losing the capability. Recover full cap from a companion map (Phase 5, commit 6ecf8f3). |
| AP17 | Zend/zend_hash.c, Zend/zend_types.h | resolved | HT_MIN_MASK=-4 requires resetting all HT_MIN_MASK_SLOTS packed sentinels (-3/-4 too) or bounds derive wrong (commit 33dbfb9). |
| AP36 | Zend/zend_alloc.c, zend_alloc_sizes.h, Zend/zend_hash.c, ext/bcmath/bcmath.c | resolved | Under-aligned arenas storing capabilities → misaligned cap store (SIGBUS BUS_ADRALN). 16-aligned: MM small bins (0fb4507), packed HashTable data (6b52e66), bcmath stack arena n_value cap store (b568081). |
| AP37 | Zend/zend_ast.c, Zend/zend_enum.c, Zend/zend_types.h | resolved | zend_ast allocated at 8-byte alignment then storing a zend_ast_ref cap after it → misaligned. 16-align zend_ast after zend_ast_ref (GC_AST / create_enum_case_ast / zend_ast_copy) (commit 8ffcd05). |
| AP65 | sapi/cli/ps_title.c | resolved | Flat argv/environ clobber (PostgreSQL PS_USE_CLOBBER_ARGV) wrote process title past argv[0]'s cap bounds → CHERIBNDERR(0xc). Fixed: __CHERI_PURE_CAPABILITY__ → PS_USE_NONE (commit a61b461). |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: {specific anti-patterns or files for this dispatch}
Reference chapters to read: {list of specific guide/src chapter files}

## Architectural Decisions
<!-- Record every decision and why -->

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Build Scope**: Full CLI with all bundled extensions — enable every extension that has no external deps. Broader scope, more anti-pattern exposure.
- **Allocator Fix**: Replace XOR with CHERI-safe obfuscation — implement alternative that preserves capability tags (e.g., address permutation via cheri_address_set). More complex, preserves hardening intent.
- **Fibers**: Attempt purecap assembly port — port arm64 context-switch assembly to handle capability registers (c0-c30). Very complex work.
- **Test Scope**: All enabled extension tests — full test suite for all enabled extensions (5000+ tests). Most thorough coverage.
- **VM Opcode Handlers** (defaulted): Store handlers as void* in hash table to fix ptr→int→ptr round-trip.
- **Allocator Huge Block Tracking** (defaulted): Store full capability in tracking structure to eliminate AP01 round-trip.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
### Phase 4 (Build) source changes — committed in cherilinux.patch baseline
| File | Change Type | Reason |
|------|------------|--------|
| Zend/asm/jump_arm64_aapcs_elf_gas.S | source (AP10) | Fiber context-switch assembly ported to purecap c-registers (c0-c30). |
| Zend/asm/make_arm64_aapcs_elf_gas.S | source (AP10) | Fiber make-context assembly ported to purecap c-registers. |
| Zend/zend_alloc.c | source (AP38/AP01) | XOR free-list obfuscation → CHERI-safe via cheri_address_set (preserves tags). |
| Zend/zend_map_ptr.h | source (AP01) | map_ptr base/offset ptr-int handling under purecap. |
| Zend/zend_vm_def.h | source (AP01) | Property-offset / handler ptr-int handling. |
| Zend/zend_vm_execute.h | source (AP01) | VM execute handler int→ptr cast fixed. |
| ext/pcntl/pcntl.c | source (AP01) | Signal-handler pointer casts. |
| ext/sockets/sockets.c | source | BPF/socket include + off64_t→off_t. |
| ext/spl/php_spl.c | source | Format-string / pointer-print fix. |
| main/streams/cast.c | source | off64_t→off_t stream cast. |

### Phase 5 (Test) source changes — CHERI-WIP commits on top of baseline a4d1de4931c
| File | Change Type | Reason |
|------|------------|--------|
| Zend/zend_alloc.c, Zend/zend_alloc_sizes.h | source (AP36/AP12) | 16-align Zend MM small bins (25-bin table, min 32). Under-aligned arena → misaligned cap store (SIGBUS BUS_ADRALN). Commit 0fb4507. |
| Zend/zend_hash.c, Zend/zend_types.h | source (AP36/AP12/AP17) | 16-align packed HashTable data (HT_MIN_MASK=-4) + reset all HT_MIN_MASK_SLOTS packed sentinels (-3/-4). Commits 6b52e66, 33dbfb9. |
| Zend/zend_ast.c, Zend/zend_enum.c, Zend/zend_types.h | source (AP37) | 16-align zend_ast after zend_ast_ref (GC_AST / create_enum_case_ast / zend_ast_copy). Commit 8ffcd05. |
| ext/bcmath/bcmath.c | source (AP36) | 16-align bcmath stack arena (n_value cap store). Commit b568081. |
| Zend/zend_weakrefs.c, Zend/zend_weakrefs.h, Zend/zend_globals.h | source (AP01/AP15) | Recover WeakMap/weakref object caps from companion map, not integer key. Commit 6ecf8f3. |
| sapi/cli/ps_title.c | source (AP65) | `#if defined(PS_USE_CLOBBER_ARGV) && defined(__CHERI_PURE_CAPABILITY__)` → `#undef PS_USE_CLOBBER_ARGV; #define PS_USE_NONE`. Flat argv/environ clobber wrote the process title past argv[0]'s musl-tight capability bounds → CHERIBNDERR(0xc). Fixes arginfo_zpp_mismatch crash. Commit a61b461. |

### Recipe changes
| File | Change Type | Reason |
|------|------------|--------|
| projects/php-src/build.sh | recipe | Added `php_cv_have_stack_limit=yes` + `ac_cv_c_stack_direction=-1` — cross-compile skipped PHP's stack-overflow guard (ZEND_CHECK_STACK_LIMIT), so deep-recursion tests would crash as plain stack overflow (commit 9bc32f2, scratch rebuild 0dc369a). |
| projects/php-src/test.sh | recipe | Added `@cli_set_process_title("cheri-test")` to the strace fault-gate probe so the AP65 site is covered by the gate (commit 1a320d9). |

## Blockers / Open Questions
<!-- Updated at every phase -->

## Test Results
<!-- Updated by test-fixer; reconciled to the SHIPPED test.sh harness scope (re-finalize 2026-08-19) -->
> **Scope note:** these numbers are the authoritative in-image run of the *committed* `test.sh`
> harness (validator's docker-build run). The prior 13264/12115 figures came from a BROADER ad-hoc
> scratch-tree run that also swept ext/date, ext/hash, ext/random, ext/reflection — directories the
> shipped test.sh does NOT run. The shipped-harness scope below is the reproducible source of truth.
- Total tests: 11737
- Passing: 10661
- Failing: 3 (benign)
- Pass rate: green in-image; 0 CHERI faults, 0 SIGBUS
- The 3 benign failures in the shipped scope:
  - concat_003 = pure 1.0s performance-timing threshold; takes far longer on emulated Morello (output correct) — 1
  - posix_pathconf, posix_fpathconf = musl-vs-glibc limit-value differences (limit constants differ from Linux glibc expectations) — 2
  - All 3 confirmed benign (timing / libc-diff); none produce a CHERI si_code or SIGBUS; none had assertions edited or tests skipped.
- CHERI faults (must be 0): 0 — verify-test.sh / in-image validation VERDICT: SUCCESS
  - One CHERI fault found and FIXED this dispatch: arginfo_zpp_mismatch → cli_set_process_title(null) → SIGSEGV si_code=0xc CHERIBNDERR → AP65 (ps_title.c PS_USE_NONE). Now passes.
  - The earlier build-phase runtime SIGBUS (BUS_ADRALN) was root-caused to under-aligned capability-bearing arenas (AP36/AP37) and resolved via the 16-align commits above — zero SIGBUS across the full suite.

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| (none) | — | — | — | No new dependencies needed |

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/php-src. Pinned ref: 3683f1cd7c9aa18d0f75ade9c25d93ae200188fc (php-8.4.9). Cross-compile: no.

### [2026-06-07] Scout — Phase 1
- Analyzed project structure: ~1033 .c files, ~1034 .h files, 51 .S files, ~20279 .phpt tests
- CLI SAPI is primary target (sapi/cli/php)
- Critical findings: XOR-encoded allocator free-list (AP38), ptr-int round-trips in VM (AP01), zval union (AP02), fiber asm (AP10)
- JIT must be disabled (ext/opcache/jit — 217 ptr-int casts, generates native code)
- No existing CHERI support found
- Difficulty: VERY HARD

### [2026-06-08] Build Fixer — Phase 4
- **3 dispatches** to fix all build errors and warnings
- Dispatch 1: Fixed fiber assembly (purecap c-registers), sockets BPF include, off64_t→off_t
- Dispatch 2: Fixed Zend MM XOR encoding (CHERI-safe via cheri_address_set), zend.c map_ptr, pcntl signal casts, spl format string
- Dispatch 3: Fixed VM execute handler int→ptr cast
- Added --without-pcre-jit to configure
- **Result**: 0 errors, 0 CHERI warnings, EF_AARCH64_CHERI_PURECAP verified
- **Files modified**: Zend/asm/jump_arm64_aapcs_elf_gas.S, Zend/asm/make_arm64_aapcs_elf_gas.S, Zend/zend_alloc.c, Zend/zend_map_ptr.h, Zend/zend_vm_def.h, Zend/zend_vm_execute.h, ext/pcntl/pcntl.c, ext/sockets/sockets.c, ext/spl/php_spl.c, main/streams/cast.c

### [2026-06-08] Guide Updater -- Phase 8
- Updated AP38 section in anti-patterns-compile.md with CHERI-safe XOR obfuscation pattern from PHP Zend MM
- Updated AP10 section with fiber/coroutine context-switch assembly (boost.context) purecap port guidance
- Updated AP table rows for AP38 (added address_get/address_set alternative) and AP10 (added fiber asm note)
- Added PHP 8.4.9 row to Port Difficulty Comparison table in project-notes.md
- Added PHP 8.4.9 lessons subsection in project-notes.md (CHERI-safe XOR, purecap fiber asm, zval union safety, VM handlers, signal casts, musl compat)
- No new anti-pattern IDs needed -- AP38 and AP10 expanded with new techniques
- No new dependencies
- Guide version bumped: 1.0.19 -> 1.0.20

### [2026-08-18] Setup (reconstitute) — Phase 0
- Reconstituted scratch tree `_work/php-src` for native runtime testing (NOT cross-compile).
- Cloned https://github.com/php/php-src.git, checked out pinned ref 3683f1cd7c9aa18d0f75ade9c25d93ae200188fc (tag php-8.4.9) — HEAD SHA confirmed.
- Applied existing projects/php-src/cherilinux.patch via `git apply` — applied cleanly (10 files, 182 insertions, 7 deletions; `git apply --check` RC 0).
- Committed applied patch in scratch tree: `CHERI-WIP: reapply cherilinux.patch baseline for native port` (scratch commit a4d1de4931cb262531ab8c4638bc7d6b7dcd2d5f).
- Preserved existing port-notes prose and header (header already set by supervisor: phase Phase 0, status in-progress, cross_compile false, test_status not-started). No header fields changed; pinned_ref confirmed correct.
- Baseline for native port = checked-out pinned ref (no new orphan baseline created).

### [2026-08-18] Build Fixer (re-verify) — Phase 4
- **Re-verification of existing patch in the native environment** (not a from-scratch fix loop).
- Ran `bash /workspace/projects/php-src/build.sh` from `_work/php-src/` (redirected to build-run.log to protect context).
- Host tools confirmed: re2c 3.1 (/usr/local/bin), bison, autoconf, pkg-config, make; toolchain /morello/llvm/bin/clang (clang 14 Morello).
- **Result: clean build reproduced with ZERO drift.** Build EXIT 0; `grep -c error:` = 0; `grep -c cheri/capability warning` = 0; all-warnings = 0.
- Binary `sapi/cli/php` produced (13,674,560 bytes). `/morello/bin/morello_elf` reports **EF_AARCH64_CHERI_PURECAP** — purecap verified.
- Suppression integrity check in build.sh passed (no `-Wno-cheri*` reached the compiler).
- **No new source edits** — the existing cherilinux.patch built clean as-is. Nothing to hand to the finalizer.
- RUNTIME NOTE (out of scope for build phase, for Phase 5 test-fixer): the binary faults at runtime with **SIGBUS (signal 7)**, not SIGPROT/CHERI-capability. `php -n -v` returns rc 0 but `php -r '...'` cores with a Bus error (3× SIGBUS under strace, no si_code=0x[acd] CHERI faults). SIGBUS on Morello purecap typically indicates an **alignment fault** (misaligned capability load/store the strict purecap ABI rejects) — this is the first thing the test-fixer should investigate, likely in the Zend allocator / zval access paths. Build is nonetheless clean and purecap-verified; runtime remediation belongs to the test-fix loop.

### [2026-08-18] Test Fixer — Phase 5 (FULL SUITE + AP65)
- **Step 1 (stack-limit build fix):** Confirmed cache-var `php_cv_have_stack_limit` (companion `ac_cv_c_stack_direction`) in configure. Cross-compile had left it `no` → `ZEND_CHECK_STACK_LIMIT` undefined → deep recursion would crash as raw stack overflow (not CHERI). Added `php_cv_have_stack_limit=yes` + `ac_cv_c_stack_direction=-1` to build.sh configure block; verified both pthread stack probes present in musl + config (HAVE_PTHREAD_GETATTR_NP / HAVE_PTHREAD_ATTR_GETSTACK). Force reconfigure+rebuild: EXIT 0, EF_AARCH64_CHERI_PURECAP verified, `ZEND_CHECK_STACK_LIMIT 1` now defined, `php -n -v` and `php -r` exit 0. Committed (build.sh recipe + scratch rebuild).
- **Step 2 (gate):** test.sh strace gate already caught SIGBUS/BUS_ADRALN + si_code 0x{a,c,d} and asserted nonzero test count. Extended the strace probe with `cli_set_process_title` to cover the AP65 site.
- **Step 3 (THE BIG ONE):** Ran the full curated suite in ONE parallel invocation (`-j$(nproc)`, tests/ Zend/tests/ + 19 ext dirs) to completion — **13264 tests, 12115 passed (91.3% / 99.8% non-skipped), 18 failed, 1126 skipped, 5 xfail, 0 workers crashed**, 145.8s.
- **Step 4 (triage):** Scanned every failed test's .diff/.out/.log for crash signatures. Exactly ONE real crash: `Zend/tests/arginfo_zpp_mismatch` (enumerates every internal fn with 0-8 null args). Isolated the crashing builtin by instrumented enumeration → `cli_set_process_title(null)` → strace `SIGSEGV si_code=0xc` = **CHERIBNDERR**. Root cause **AP65**: `sapi/cli/ps_title.c` is the PostgreSQL PS_USE_CLOBBER_ARGV code; `ps_buffer=argv[0]` but `strlcpy`/`memset` span the whole flat argv+environ block through argv[0]'s musl-tight capability. Applied the canonical AP65 fix (`__CHERI_PURE_CAPABILITY__` → PS_USE_NONE). Rebuilt; `cli_set_process_title(null)`→"OK", string form gracefully returns false "Not available on this OS" (cosmetic no-op, zero functional impact). **arginfo_zpp_mismatch now PASSES.** Committed.
- **Remaining 17 failures — all BENIGN, cataloged, NOT edited/skipped:** 6× posix_spawn unavailable in container (cli-server harness can't fork); 5× stream_isatty on redirected fds; 2× musl pathconf limit values; 2× HTTP-redirect tests needing a live server; 1× concat_003 (1.0s timing threshold, actually 24.3s on emulated Morello, output correct); 1× bug81145 (+4GB copy EFAULT in emulated kernel path). None produce a CHERI si_code or SIGBUS.
- **GATE MET:** 0 CHERI faults across the full suite; strace exits 0; `verify-test.sh` → VERDICT SUCCESS (6 pass / 0 fail). GOAL_METRIC (CHERI faults) = 0.
- **SITES_FIXED_THIS_DISPATCH:** sapi/cli/ps_title.c:~104 (AP65, 1 distinct site).

### [2026-08-18] Finalizer — Phase 6 (Finalize, native recipe)
- Replaced the prior cross-compile-only recipe in place with the NATIVE, runtime-tested recipe.
- Removed 4 stray tracked logs from the scratch tree (build-ps.log, build-stacklimit.log,
  build.log, suite.log) and committed (CHERI-WIP: remove stray build/suite logs).
- Regenerated `cherilinux.patch` from `git diff --text 3683f1cd..HEAD` with source-only pathspec
  excludes (no *.log / core / *.dump). Forced `--text` so the `linguist-generated -diff`
  `Zend/zend_vm_execute.h` renders as a readable unified diff. Patch = **20 files**, +394 / −20.
  PROVED it applies against the pinned ref in a disposable worktree: `git apply --check` and a
  real `git apply` both RC 0.
- `project.yaml`: cross_compile=false; status=wip; kind=application; metrics regenerated
  deterministically (files_changed=20, insertions=394, deletions=20; tests_passing=12115,
  tests_total=13264, cheri_faults=0 verbatim from the test object). anti_patterns reconciled to
  what the patch ACTUALLY contains: [AP01, AP10, AP11, AP12, AP15, AP17, AP36, AP37, AP38, AP65].
  DROPPED AP07 (no pointer-format `%p`/`%tx` fix in the patch — php_spl.c is an intptr_t→size_t
  size-match for `%zx`, not a ptr-format fix) and DROPPED AP02 (zval union verified sound; no
  source change present).
- `test.sh`: fixed the CWD-robustness gap (was hardcoded `BINARY="sapi/cli/php"` relative to CWD).
  Now resolves the build root deterministically: PHP_BUILD_ROOT / TEST_PHP_EXECUTABLE override
  first, else searches script dir + common roots + bounded find for the dir containing
  sapi/cli/php, and cd's there. Runs from ANY CWD and in the shipped image. Kept the
  SIGBUS/BUS_ADRALN + si_code 0x{a,c,d} strace fault gate, the AP65 cli_set_process_title probe,
  and the nonzero-test-count assertion. No `|| true` on the gate; no test reduction.
- `build.sh`: kept authoritative version as-is (stack-limit ac_cv overrides, --enable-fiber-asm,
  full extension set, no -Wno-cheri*).
- `Dockerfile`: FROM cheri-linux; re2c via /opt/cheri-deps/build-re2c.sh; clone@3683f1cd; git
  apply cherilinux.patch; build.sh; morello_elf sapi/cli/php verifies EF_AARCH64_CHERI_PURECAP.
  No install.sh (application).
- `PATCHES.md`: rewritten per canonical template — header (20 files, +394/−20), summary of the
  four CHERI problem families, one What/Why section per changed file keyed to AP IDs.
- Ran the per-port gate `validate-port.sh php-src`.

### [2026-08-18] Scribe — Phase 6 (Finalize) cleanup
- Phase 6 (Finalize) completed — projects/php-src/ native recipe generated (source-only
  cherilinux.patch: 20 files, +394/−20; Dockerfile w/ re2c dep; CWD-robust test.sh; PATCHES.md;
  project.yaml cross_compile=false, status=wip, metrics tests_passing=12115/13264, cheri_faults=0).
- Reconciled the AP tables to the SHIPPED set. project.yaml anti_patterns =
  [AP01, AP10, AP11, AP12, AP15, AP17, AP36, AP37, AP38, AP65] (10 shipped). Annotated AP02
  (zval union, verified sound, no change) and AP07 (php_spl.c `%zx` size-match, not a ptr-format
  fix) as considered-but-not-in-patch — provenance retained, nothing deleted.
- Verified port-notes YAML header validates against schema (RC 0). Dispatch counters left
  unchanged (build_fixer=4, test_fixer=5, finalizer=2).
- Committed the uncommitted recipe changes (PATCHES.md, cherilinux.patch, port-notes.md,
  project.yaml, test.sh) to branch cheri-pit/php-src. Did NOT tag or create a delivery branch
  (Phase 8 owns delivery).

### [2026-08-19] Finalizer — Phase 6 (narrow re-finalize: two recipe bugs)
- Surgical re-finalize surfaced by docker-build validation. The port is HEALTHY (docker build
  PASSED, in-image binary EF_AARCH64_CHERI_PURECAP, suite GREEN in-image: 10,661 passed /
  3 benign failures / 0 CHERI faults / 0 SIGBUS). Fixed exactly two recipe bugs; did NOT touch
  cherilinux.patch, build.sh, or Dockerfile; did NOT re-run the full suite.
- **BUG 1 (test.sh TESTS_RUN parser):** the bottom-of-script nonzero-count guard used
  `grep -cE '^(PASS|FAIL|...)\b'`, but run-tests.php prints its status token mid-line and
  ANSI-colorized (`TEST n/m [path]<ANSI>PASS<ANSI> ...`), so the `^`-anchored regex matched ZERO
  lines → TESTS_RUN=0 → false-zero → `exit 1` on a fully-green run. FIX: parse run-tests.php's own
  summary block — strip ANSI (`sed -r 's/\x1b\[[0-9;]*m//g'`), then take the FIRST integer of the
  `Number of tests :` / `Tests passed :` / `Tests failed :` lines into TESTS_TOTAL / TESTS_PASSED /
  TESTS_FAILED. Guard now asserts TESTS_TOTAL > 0. Echoes all three for a legible log. The
  SIGBUS/BUS_ADRALN + si_code 0x{a,c,d} strace fault gate, the AP65 @cli_set_process_title probe,
  find_build_root, the full test-dir list, and all run-tests.php flags are UNCHANGED. No `|| true`,
  no test reduction. Sanity-checked on a live `tests/basic/` run: old parser → 0 (false-zero); new
  parser → TESTS_TOTAL=91 TESTS_PASSED=28 TESTS_FAILED=1 (nonzero, correct).
- **BUG 2 (project.yaml metrics):** reconciled to the reproducible shipped-harness numbers from the
  validator's authoritative in-image run of the committed test.sh: tests_total 11737,
  tests_passing 10661, cheri_faults 0. Prior 13264/12115 came from a broader ad-hoc scratch-tree
  run (extra dirs ext/date, ext/hash, ext/random, ext/reflection) the shipped test.sh does NOT run.
  files_changed/insertions/deletions left AS-IS (source patch unchanged: 20 / 394 / 20). All other
  project.yaml fields unchanged (status wip, kind application, deps, anti_patterns, upstream.ref).
- port-notes header `test:` object → passing 10661, total 11737, faults 0; "## Test Results" prose
  rescoped to the shipped harness (3 benign: concat_003 timing, posix_pathconf, posix_fpathconf
  musl-vs-glibc limit diffs). Dispatch counters UNCHANGED (build_fixer=4, test_fixer=5,
  finalizer=3). Did NOT regenerate cherilinux.patch; did NOT run docker validation.

### [2026-08-19] Validator — Phase 7 (Validate, re-validation after test.sh parser fix)
- Re-validation triggered by the narrow test.sh parser fix (BUG 1 above). Ran the full reproducible
  docker-build validation against the committed projects/php-src/ recipe on cheri-linux:latest.
- **Step 1 (schema gate):** `validate-port.sh php-src` RC 0 — schemas, 7 recipe files, pinned_ref
  agreement (project.yaml upstream.ref == port-notes pinned_ref == 3683f1cd...) all pass.
- **Step 2 (ap-xref):** all 10 shipped APs [AP01, AP10, AP11, AP12, AP15, AP17, AP36, AP37, AP38,
  AP65] present in guide. No missing.
- **Step 3 (build):** `pd_build_port` — docker build clone@3683f1cd → git apply cherilinux.patch →
  build.sh SUCCEEDED (=== Build succeeded ===). morello_elf sapi/cli/php → EF_AARCH64_CHERI_PURECAP
  verified ("OK: purecap binary verified"). BUILD_PIPE_EXIT 0.
- **Step 4 (test):** in-image full suite completed. run-tests.php summary: Number of tests : 11737,
  Tests passed : 10661, Tests failed : 3 (benign: concat_003 timing, posix_pathconf, posix_fpathconf
  musl-vs-glibc limit diffs), Tests skipped 1069, xfail 4. The FIXED test.sh parser correctly read
  the summary block: TESTS_TOTAL 11737 / TESTS_PASSED 10661 / TESTS_FAILED 3 (nonzero-count guard
  satisfied — no false-zero). strace fault gate: CHERI_FAULTS 0 / SIGBUS_FAULTS 0 / TOTAL_FAULTS 0.
  test.sh EXITED 0. Time 439s.
- **Step 5 (cleanup):** validation image removed. RC 0.
- **VERDICT: SUCCESS.** The narrow test.sh fix works as intended; port fully reproducible from the
  committed recipe. Metrics in project.yaml (11737 / 10661 / 0) match the in-image run verbatim.
  Did NOT change dispatch counters or metrics; appended this log entry only.

### [2026-08-19] Guide Updater — Phase 8 (native port lessons, v1.0.35)
- Minted **AP67** (interpreter manual header+payload sub-allocation alignment) — new row in
  ap-table.md, new `## AP67:` section in the owning chapter, cross-referenced from the PHP Zend MM
  / zend_ast / bcmath 16-align lessons.
- Expanded existing sections with PHP native-port findings: **AP15** (companion-map cap recovery for
  WeakMap/weakref), **AP01** (VM handler int→ptr round-trip via void* handler table), **AP12**
  (Zend MM small-bin + packed HashTable 16-align), **AP17** (HT_MIN_MASK sentinel reset), **AP65**
  (PS_USE_CLOBBER_ARGV → PS_USE_NONE under purecap).
- Added two build-system-tips gotchas (cross-compile skipping the stack-limit guard; run-tests.php
  ANSI/mid-line status token defeating a `^`-anchored harness parser).
- Added the PHP 8.4.9 row to the Port Difficulty Comparison table (project-notes.md) reflecting the
  native runtime-tested result. No new dependencies.
- Bumped guide/VERSION 1.0.34 → 1.0.35.

### [2026-08-19] Scribe — Phase 8 (FINAL documentation pass)
- Final port-notes cleanup: header status in-progress → **completed**, last_agent guide-updater →
  **scribe**. Left ALL machine-read result objects (build:/test:/convergence:) and dispatch counters
  (build_fixer=4, test_fixer=5, finalizer=3) UNCHANGED. Header re-validated against schema.
- Confirmed the Files Modified, Test Results, and Active Anti-Patterns sections are coherent and
  final (all 10 shipped APs marked resolved; AP02/AP07 retained as considered-but-not-in-patch
  provenance; Test Results scoped to the shipped-harness 11737/10661/3-benign/0-faults).
- **Recipe commit** (branch cheri-pit/php-src, CHERI-PIT author, DCO-signed): staged ONLY
  projects/php-src/ (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md,
  port-notes.md). Tagged **ports-v1.0.35**. Native port: converted cross-compile → native;
  0 CHERI faults; 10661/11737; APs [AP01 AP10 AP11 AP12 AP15 AP17 AP36 AP37 AP38 AP65].
- **Guide commit** (same branch/author/DCO): staged ONLY guide/ (src/*.md + VERSION). Tagged
  **guide-v1.0.35**. AP67 minted; AP01/AP12/AP15/AP17/AP65 expanded; build-tips + PHP difficulty row.
- No _work/, *.log, core, or .ap-table.lock staged (staged with explicit paths, not git add -A).
- **Phase 8 completed — CHERI purecap port finalized. 20 files modified (source patch), 10/10
  shipped anti-patterns resolved (AP02/AP07 considered-but-not-shipped).** Did NOT push; commits +
  tags left local on cheri-pit/php-src.
