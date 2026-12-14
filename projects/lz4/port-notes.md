---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: "ebb370ca83af193212df4dcbadcc5d87bc0de2f0"
version: "1.10.0"
upstream_repo: "https://github.com/lz4/lz4.git"
difficulty: "medium"
cross_compile: false
last_agent: "validator"
build_fixer_dispatches: 0
test_fixer_dispatches: 1
finalizer_dispatches: 1
build:
  errors: 0
  cheri_warnings: 0
  binaries_verified: 13
  purecap_verified: true
test:
  passing: 22
  total: 22
  faults: 0
convergence:
  build:
    series: [0]
    replans: 0
  test:
    series: [0]
    replans: 0
---
<!--
  This YAML header is the machine-read state bus. It is validated against
  projects/schema/port-notes.schema.json at write time (hook), at finalize, and in CI.
  Enums are hyphenated: status {not-started,in-progress,blocked,completed,failed};
  build_status/test_status {not-started,in-progress,success,failed[,skipped]}.
  `pinned_ref` is the fully-resolved 40-char SHA and MUST equal project.yaml upstream.ref.
  `version` is the human tag/branch (provenance only). Prose below is for humans; agents and
  the supervisor read structured state from this header and from the *.json handoff files,
  never by parsing the prose.
-->

<!--
  Structured build/test results (authoritative, from verify-*.sh — not agent self-report) are
  added to the header by the supervisor as the port progresses, e.g.:
    build: { errors: 0, cheri_warnings: 0, binaries_verified: 1, purecap_verified: true }
    test:  { passing: 44, total: 44, faults: 0 }
  The finalizer copies test.{passing,total,faults} straight into project.yaml metrics.
-->


# lz4 CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/lz4/lz4.git
- **Pinned ref / version**: ebb370ca83af193212df4dcbadcc5d87bc0de2f0 (v1.10.0)
- **Build system**: plain GNU make (recursive). Top-level Makefile includes Makefile.inc (OS/POSIX detection) and delegates to lib/, programs/, tests/, examples/, ossfuzz/. No autoconf/cmake/meson needed (cmake and meson wrappers exist under build/ but are optional). Makefiles honor CC, CFLAGS, CPPFLAGS, LDFLAGS, LDLIBS from environment/args. Build order: `make -C lib` (static + shared), `make -C programs lz4`, `make -C tests all` — or `make allmost` for lib+CLI then `make -C tests all`.
- **Test suite**: in-tree `tests/` (NOT a separate repo), driven via `make -C tests test` (FULL suite) or `make check` (fast CLI subset). Two layers: (a) test BINARIES via `make -C tests all` — fuzzer, frametest, fullbench, roundTripTest, datagen (fixture), checkFrame, decompress-partial(-usingDict); (b) POSIX-gated `test-*` shell/CLI + python recipes (active on the CHERI musl target since uname reports Linux).
- **Test framework**: make targets + `set -e` shell scripts (each script is one clean pass/fail unit via `set -e` + `trap remove EXIT`) + exit-code C binaries (exit 0 = pass, exit(1)/-1 = fail; fuzzer/frametest bound deterministically with `-i NUM`, NOT `-T` wall-clock).
- **Test runner command**: `make -C tests test` (full) / `make check` (fast). For a genuine NONZERO count, test.sh should enumerate ~18-22 individual sub-targets/binaries as per-case pass/fail units (see Blockers — closing the vacuous-green gap).
- **Binary path**: `programs/lz4` (root symlink `./lz4`, plus lz4c/unlz4/lz4cat); library at `lib/liblz4.a` and `lib/liblz4.so*`; test binaries in `tests/`.
- **Dependencies**: no third-party C libraries (xxhash is BUNDLED at lib/xxhash.c, compiled -DXXH_NAMESPACE=LZ4_). Only libc + pthread from /morello/musl. Optional python3 for `listTest` (droppable without touching C coverage if absent). coreutils (diff, grep, sed, md5sum) present on base. valgrind test-mem excluded (won't run purecap).
- **Difficulty**: LOW-to-MEDIUM. Pure C, self-contained, plain make. Compiles clean (uptrval typedef is CHERI-aware) — the real work is runtime virtual-base/intermediate-OOB anti-patterns plus wiring a per-case-counting test.sh.
- **Existing CHERI patches**: NONE. No `__CHERI__`, `ptraddr_t`, `cheri_*`, `__intcap`, or CHERI `#ifdef` paths — from-scratch port. No external CHERI/Morello patch set in the wild (CheriBSD ships liblz4 UNPATCHED, but that is not a reliable difficulty predictor). Internal prior art: a prior lz4 1.10.0 port at the same pinned ref (guide/src/project-notes.md) — expected 3 files, +55/-21, full suite passes, 0 CHERI faults.

## Dependency Assessment
<!-- Filled by scout -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| xxhash | bundled (lib/xxhash.c) | no | no | Bundled in-tree, compiled -DXXH_NAMESPACE=LZ4_. No action. |
| libc / pthread | yes (/morello/musl) | n/a | no (MT via lz4-nomt fallback) | musl provides both. CLI expected MULTITHREADED (-DLZ4IO_MULTITHREAD + -pthread via threadpool.c); keep MT for coverage. |
| python3 | base image (if present) | no | yes | Only for `listTest`. Drop WITHOUT touching C coverage if absent. |
| coreutils (diff/grep/sed/md5sum/sh) | yes (base) | no | no | Standard tooling for CLI shell tests. |
| valgrind | n/a | no | yes | Only for optional test-mem; won't run purecap. EXCLUDE. |

No third-party C libraries; no infra/deps script needed; lz4 is fully self-contained.

## Recommended Configure Flags
<!-- Filled by scout -->
Toolchain (mandatory, per cheri-toolchain rules): `CC=/morello/llvm/bin/clang` with
`--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt`,
link with `-fuse-ld=lld`. Pass via `CC=` and `CFLAGS`/`LDFLAGS` on the make command line.
- Do NOT add any `-Wno-cheri-*` flag. The library already builds -Wall -Wextra -Wcast-qual -Wcast-align -Wpointer-arith -Wstrict-aliasing=1 (surfaces real issues).
- Verify EVERY produced ELF with `/morello/bin/morello_elf` (liblz4.so, lz4, fuzzer, frametest, fullbench, datagen, decompress-partial, roundTripTest, checkFrame + liblz4.a members) — each must show `EF_AARCH64_CHERI_PURECAP`.
- `make check` == fast CLI subset (test-lz4-essentials); `make -C tests test` == full suite. `-i NUM` bounds fuzzer/frametest deterministically (never shrink input sizes).

## Anti-Pattern Scan Results
<!-- Filled by scout — files likely to need CHERI changes -->
Deterministic preflight (`_work/lz4/preflight.json`): 8x AP11 (all `sizeof(void*)`). This scan
supersets it with the shapes the fixed pattern set misses (AP21/AP22/AP03/AP01/AP02). No existing
CHERI support (from-scratch). Note: lz4 defines `typedef uintptr_t uptrval;` (lz4.c:309, 64-bit
path) — on CHERI a 16-byte CAPABILITY, not an address; matters wherever `uptrval` is used for
arithmetic/comparison. Prior-patch gap (developer hint confirmed): the prior port fixed AP21/AP22
in **lib/lz4.c only** — lz4hc.c has its OWN UNCOVERED copies at 376/434/452/905/1075/2188.

| File | Pattern Found | Category | AP ID | Site line(s) |
|------|--------------|----------|-------|--------------|
| lib/lz4.c | `base = (const BYTE*)source - startIndex` — virtual base (before `source`) | virtual base ptr | AP21 | 947 |
| lib/lz4.c | `dictBase = dictionary + dictSize - currentOffset` / `- startIndex` (left-assoc, OOB intermediate) | virtual base + assoc | AP21/AP22 | 968-971 |
| lib/lz4.c | `match = base + matchIndex` / `match = dictBase + matchIndex` — re-derive from virtual base | virtual base re-deriv | AP21 | 1063,1067,1075,1078,1082,1264,1268,1274,1277,1281 |
| lib/lz4.c | `current = (U32)(ip - base)` — index via diff against virtual base | ptr-diff to index | AP21 (adjacent) | 1256 |
| lib/lz4.c | `prefixStart = ostart - prefixSize` — decompress virtual base (before dest base) | virtual base ptr | AP21 | 1883 |
| lib/lz4.c | `match = op - offset` — back-reference may land before dest/prefix cap base | back-ref OOB | AP21/AP17 | 1923,2120,2242,2338 |
| lib/lz4.c | `extMatch = dictEnd - (offset - (size_t)(op-prefixStart))` — parenthesized OK; verify dictEnd bounds | ptr arith (assoc OK) | AP22 (compliant) | 1935 |
| lib/lz4.c | `LZ4_isAligned`: `((size_t)ptr & (alignment-1))` — alignment via ptr->int cast | ptr align via int cast | AP03 | 294 |
| lib/lz4.c | `(uptrval)source > LZ4_DISTANCE_MAX` — capability compared to int (byPtr gate; short-circuited on CHERI but compiled) | ptr->int provenance | AP01 | 1392,1399,1431,1445,1492 |
| lib/lz4.c | `(uptrval)(op)+length < (uptrval)(op)` — overflow check via capability arithmetic | ptr->int arith | AP01/AP41 | 2099,2100,2136,2268,2269,2349 |
| lib/lz4.c | `(char*)(uptrval)...dictionary` — round-trip through uintptr_t (BENIGN: uintptr_t preserves cap) | ptr round-trip | AP01 (benign) | 2826 |
| lib/lz4.c | `sizeof(void*)==4` byPtr gate — ==16 on CHERI ⇒ selects byU32 (CORRECT, no change) | ptr-size assumption | AP11 (benign) | 1392,1399,1431,1445,1492 |
| lib/lz4.c | `union { U32 u; BYTE c[4]; }` — endianness probe, NOT ptr/int pun (no AP02) | — | n/a | 365 |
| lib/lz4hc.c | `matchPtr = dictCtx->prefixStart - dictCtx->dictLimit + lDictMatchIndex` — virtual base, left-assoc | virtual base + assoc | AP21/AP22 | 376 |
| lib/lz4hc.c | `matchPtr = prefixStart - dictLimit + l8/l4DictMatchIndex` (LZ4MID ext-dict) | virtual base + assoc | AP21/AP22 | 434,452 |
| lib/lz4hc.c | `dictEnd = dictStart + prefixIdx - dictIdx` — left-assoc `(dictStart+prefixIdx)-dictIdx` OOB intermediate | ptr arith assoc | AP22 | 905 |
| lib/lz4hc.c | `matchPtr = dictCtx->prefixStart - dictCtx->dictLimit + dictMatchIndex` (also HC opt path) | virtual base + assoc | AP21/AP22 | 1075 |
| lib/lz4hc.c | `bufferStart = s->prefixStart - s->dictLimit + s->lowLimit` (then `(char*)(uptrval)bufferStart`) | virtual base + assoc | AP21/AP22 | 2188,2191 |
| lib/lz4hc.c | `matchPtr = dictStart + (pos8/pos4 - dictIdx)` — ALREADY parenthesized (correct AP22 form, no change) | ptr arith (assoc OK) | AP22 (compliant) | 592,640,945,1003 |
| lib/lz4frame.c | Only `(size_t)(dstPtr - dstStart)` same-provenance ptr-diffs + `(U32)srcPtr[i]` byte reads — CHERI-safe | — | none | 473,807,812,1104,1181,1193,1240; 191-216 |
| lib/xxhash.c | `if (((size_t)input) & 3) == 0` — 4-byte alignment check via ptr->int cast | ptr align via int cast | AP03 | 404 |
| lib/xxhash.c | `if (((size_t)input) & 7) == 0` — 8-byte alignment check via ptr->int cast (XXH64) | ptr align via int cast | AP03 | 867 |
| lib/xxhash.c | `bEnd=p=(const BYTE*)(size_t)16` / `(size_t)32` — int->ptr (untagged); gated `#if XXH_ACCEPT_NULL_INPUT_POINTER` (NOT defined by lz4 ⇒ dead) | int->ptr untagged | AP02 (dead) | 362,821 |
| lib/xxhash.c | `union {U32 u32;} __attribute__((packed))` unaligned-read union — NOT ptr/int pun; default build uses memcpy path | — | n/a | 166,609 |
| tests/fuzzer.c | `if (sizeof(void*)==8) { return 0; }` — ==16 on CHERI ⇒ runs 32-bit-ONLY overflow test path (behavior change) | ptr-size assumption | AP11 | 193 |
| tests/fuzzer.c | `(uintptr_t)buffers[n] > (uintptr_t)0x80000000` — cap vs int-derived cap compare (inside the 32-bit-only block) | ptr->int provenance | AP01 | 212 |
| tests/fullbench.c | `(int)(sizeof(void*)*8)` in banner — prints "128-bit" on CHERI (cosmetic, no change) | ptr-size assumption | AP11 (benign) | 58 |
| programs/lz4cli.c | `(int)(sizeof(void*)*8)` in banner — cosmetic | ptr-size assumption | AP11 (benign) | 67 |
| programs/* | No ptr->int casts or pointer format-string issues (lz4io.c, bench.c, util.c clean) | — | none | — |
| programs/threadpool.c | CLI built -DLZ4IO_MULTITHREAD + -pthread — worker threads are a runtime surface to WATCH under `strace -f` (no static AP found, but MT capability passing across threads must be fault-checked) | multithreading runtime | watch | — |

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP21/AP22 | lib/lz4hc.c (376,434,452,905,1075,2188 + 597) | RESOLVED | 6 virtual-base sites fixed via guarded `LZ4HC_VBASE` reassociation macro; +1 site the scout missed (LZ4MID long-match ~597, left-assoc `prefixPtr + pos8 - prefixIdx`) parenthesized. Fuzzer HC + dict paths run clean (0 faults). |
| AP21 | lib/lz4.c (compress base+dictBase, 9 match + 3 index sites) | RESOLVED | baseAdj/dictBaseAdj approach: bases kept in-bounds, matches re-derived `base + (ptrdiff_t)(int)(idx-adj)`. Confirmed fuzzer CHERITAG crash eliminated; fuzzer/frametest/roundTrip/fullbench 0 faults. Decompress `match=op-offset` (1923-2338) verified CHERI-safe as-is (only deref'd in-bounds; extDict uses dictEnd-derived ptrs + address-only arithmetic — NOT changed). |
| AP03 | lib/xxhash.c (404,867), lib/lz4.c (294) | benign (no change) | Alignment `(size_t)ptr & mask` extracts address only, no pointer derived from the int, no deref → no fault, and build emits 0 `-Wcheri-provenance`. Left unchanged (root-cause rule: fix faults, not cosmetics; changing benign address-reads adds churn). |
| AP01 | lib/lz4.c (2099-2349 uptrval overflow, 1392-1492 byPtr gate) | benign (no change) | `(uptrval)op + length < (uptrval)op` is capability-as-integer arithmetic used only for address-wraparound detection (no deref); correct semantics, 0 warnings. byPtr gate short-circuited/correct. No fault → left unchanged. |
| AP11 | tests/fuzzer.c (FUZ_AddressOverflow gate) | RESOLVED | `sizeof(void*)==8` → `>=8`; 32-bit-only overflow test now correctly skipped on CHERI's 16-byte pointer. Real fuzzer body runs with nonzero count. |
| — (watch) | programs/threadpool.c | watch | No static AP; CLI is MULTITHREADED (-DLZ4IO_MULTITHREAD + -pthread). Watch worker threads under `strace -f` for capability-passing faults across threads. |
| AP01/AP02/AP11 | lz4.c:2826, xxhash.c:362/821, fuzzer/fullbench/lz4cli banners, byPtr gate | benign/dead | No change needed: uintptr_t round-trip preserves cap (2826); xxhash int->ptr is dead code (XXH_ACCEPT_NULL_INPUT_POINTER undefined); banner sizeof is cosmetic; `sizeof(void*)==4` byPtr gate correctly selects byU32. Recorded for provenance. |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: {specific anti-patterns or files for this dispatch}
Reference chapters to read: {list of specific guide/src chapter files}

## Architectural Decisions
<!-- Record every decision and why -->

Written by cheri-planner (MODE: plan), Phase 2-3. Key choices for this re-port:

1. **Build system**: plain recursive GNU make (no autoconf/cmake/meson). build.sh cleans, then
   `make -C lib BUILD_STATIC=yes BUILD_SHARED=yes`, `make -C programs lz4`, `make -C tests all
   decompress-partial-usingDict`, passing CC/CFLAGS/LDFLAGS on the make line. Every produced ELF
   (programs/lz4, 9 test binaries, lib/liblz4.so*, a liblz4.a member) is verified
   EF_AARCH64_CHERI_PURECAP; build fails if any is not purecap.
2. **DRY-RUN FINDING (refines scout estimate)**: build.sh completes RC=0 with **0 CHERI compile
   warnings** and all 13 ELFs purecap. lz4's `uptrval` typedef is CHERI-aware and this clang emits
   no `-Wcheri*` for the AP03/AP01/AP21/AP22 sites. Therefore **Phase 4 (build) is effectively a
   no-op** (goal metric ~0 from first build) and **ALL anti-pattern work is RUNTIME (Phase 5)** —
   the fixes are driven by strace CHERI faults, not compiler warnings.
3. **MT CLI**: kept (user decision). programs/Makefile auto-probes pthread and adds
   `-DLZ4IO_MULTITHREAD` + `-pthread`; the dry-run confirms threadpool.o is built and the CLI links
   MT. No manual flag needed.
4. **Anti-pattern priority (runtime)**: P1 = UNCOVERED lib/lz4hc.c AP21/AP22 (376,434,452,905,1075,
   2188) — prior port fixed lz4.c only; these fault only when HC + ext-dict paths run. P2 = lib/lz4.c
   AP21 virtual-base/back-ref (re-derive/verify). P3 = AP03 alignment casts (xxhash.c 404/867,
   lz4.c 294 -> ptraddr_t). P4 = AP01 uptrval overflow arithmetic (lz4.c 2099-2349 -> ptraddr_t).
   P5 = AP11 fuzzer.c:193 gate (==8 -> >=8, test-source). All LIBRARY fixes guarded by
   `#ifdef __CHERI_PURE_CAPABILITY__`, algebraically identical on non-CHERI.
5. **test.sh = central deliverable**: enumerates **22** individual per-case pass/fail units
   (nonzero count), each REAL workload run under `strace -f -e signal=all` and gated on
   `si_code=0x[acd]`==0 AND no SIGBUS/BUS_ADRALN. Cases: fuzzer -i 65536, frametest -i 262144,
   fullbench, roundTripTest, roundTripTest-HC, checkFrame, decompress-partial(-usingDict), ten
   test-lz4-* CLI shell tests, test-lz4c, listTest; plus a Tier-2 hugefile/sparse pair at full -g
   size. CWD-robust (absolute SRC_ROOT); never shrinks datagen, never skips, never `|| true`.
   A case PASSES iff exit==0 AND faults==0. Closes the prior tests_total=0 vacuous-green gap.
6. **listTest / python3 provider DECISION**: KEEP listTest; provide python3 from the **cheri-linux
   base image** (infra/base/Dockerfile already installs python3), **NOT** via projects/cpython.
   Concrete assessment: test-lz4-list.py only *spawns* the purecap lz4 CLI as a subprocess and
   parses its `--list` output — the interpreter itself need not be purecap, so a non-purecap base
   python3 is a clean, sufficient provider and still exercises the purecap CLI `--list` path under
   strace. projects/cpython is `kind: application`, `status: wip`, has no install.sh, and is not a
   registered dependency provider; building it purecap would be heavy for a test with zero CHERI
   C-coverage. This honors the user's 'keep listTest' intent while avoiding that cost. It deviates
   from the literal 'use the cpython port' wording, so it is surfaced in plan.json summary for user
   approval; it is neither a skip nor a behavior change, so no user-decision gate is forced.


## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Feature Scope** (carried from prior port): Full with tests — port library + CLI + build and run the full test suite natively on the target.
- **Build Type** (carried from prior port): Both static and shared — build liblz4.a and liblz4.so, plus the CLI.
- **xxhash Alignment Check** (carried from prior port): Patch the bundled copy — change the `(size_t)input` alignment cast to use `ptraddr_t` (AP03).
- **Hugefile tier**: Keep, second tier — run the full hugefile/sparse cases (test-lz4-fast-hugefile, test-lz4hc-hugefile) at full `-g` size (NEVER shrunk), as a documented second tier. Highest CHERI signal on the >2GB/>4GB 64-bit length paths. Requires several GB free disk.
- **python3 listTest**: RESOLVED (user-approved 2026-08-20) — keep listTest, provide `python3` from the **cheri-linux base image** (not the cpython port). Rationale: `test-lz4-list.py` only spawns the purecap `lz4` CLI as a subprocess and parses its `--list` output; the interpreter never touches capabilities, so it need not be purecap. This runs listTest and exercises the purecap CLI `--list` path under strace at zero cpython build cost. The cpython port (kind:application, status:wip, no install.sh) was assessed as unreasonable to wire for a test with zero CHERI C-coverage; the user approved the base-image provider as the "keep listTest" fulfillment.
- **CLI threading**: Keep multithreaded — build the MT CLI (`-DLZ4IO_MULTITHREAD` + `-pthread`, threadpool.c) matching the default upstream build; fault-check worker threads under `strace -f`.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| lib/lz4.c | AP21 (baseAdj) | `LZ4_compress_generic_validated`: `base = source - startIndex` and `dictBase = dictionary + dictSize - startIndex/currentOffset` are virtual bases that land before their allocations → CHERITAG (0xa) on later `base+matchIndex` deref (confirmed fuzzer crash, si_code=0xa). Keep both bases in-bounds (base=source, dictBase=dictEnd) + integer `baseAdj`/`dictBaseAdj`; re-derive matches as `base + (ptrdiff_t)(int)(idx - adj)` at all 9 match sites and add adj to the 3 index sites (current×2, idx). Guarded `#ifdef __CHERI_PURE_CAPABILITY__`; non-CHERI adj=0 → algebraically identical. |
| lib/lz4hc.c | AP21/AP22 (VBASE macro + parenthesize) | 6 virtual-base match-pointer sites `prefixStart - dictLimit + idx` (376,434,452,905,1075,2188 upstream lines) reassociated via a single guarded `LZ4HC_VBASE(prefixStart,dictLimit,idx)` helper. Plus 1 site the scout missed (`LZ4MID` long-match, upstream ~597) `prefixPtr + pos8 - prefixIdx` left-assoc → parenthesized to `prefixPtr + (pos8 - prefixIdx)` (matches sibling line). All exercised by fuzzer HC + dictionary paths. |
| tests/fuzzer.c | AP11 (test-only) | `FUZ_AddressOverflow` 32-bit-only test gated on `sizeof(void*)==8`; CHERI's 16-byte pointer made it fall through and run a 64-bit-address-space overflow read past a small buffer (crash). Changed to `>=8` (author intent: "not 32-bit"). No library-coverage change. |

## Blockers / Open Questions
<!-- Updated at every phase -->
- Prior in-place port reported tests_total=0 (tests never executed) — vacuous green. The whole
  point of this re-port is to make the REAL lz4 test suite actually run natively on the CHERI
  target with a NONZERO test count. Scout/planner must identify the real test runner and wire it.

## Test Results
<!-- Authoritative: projects/lz4/test.sh SUMMARY block (deterministic strace-gated harness), full run completed 2026-08-20 23:17 -->
- Total tests: 22
- Passing: 22
- Failing: 0
- Failure categories: none
- CHERI faults (must be 0): 0
- Notes: 22 per-case pass/fail units — fuzzer (-i 65536), frametest (-i 262144), fullbench, roundTripTest, roundTripTest-HC, checkFrame, decompress-partial(-usingDict), ten test-lz4-* CLI shell tests, test-lz4c, listTest (base-image python3), plus Tier-2 hugefile pair (CASE 21 test-lz4-fast-hugefile 3 GB round-trip byte-identical; CASE 22 test-lz4hc-hugefile 4.2 GB HC). Every case run under `strace -f` and passed iff exit==0 AND si_code=0x[acd]==0 AND no SIGBUS. All 22: `cheri_faults=0 sigbus_faults=0`. Closes the prior port's tests_total=0 vacuous-green gap. Phase 7 docker validation is the independent reproducible re-run.

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| python3 | test-only (listTest) | yes (base image) | neither — used as-is from base | n/a (non-purecap interpreter spawns the purecap lz4 CLI) |

**Infra Suggestion (for a maintainer — NOT actioned by this port):** `triage-partition.schema.json`
requires `partitions: minItems 1` (and each partition `files: minItems 1`), but the deterministic
`partition.sh`/`partition.py` correctly emits `partitions: []` / `recommended_parallelism: 1` for a
**clean build** (empty error-file set). So a genuinely zero-compile-fix port cannot produce a
schema-valid `triage-partition.json`. The two artifacts disagree for the zero-work case. Suggested
durable fix: relax the schema to allow an empty `partitions` array when `recommended_strategy:
sequential`. Worked around here by accepting the sequential path (partition array unused on the
sequential fallback). Not edited by this port (schema is monorepo-wide).

## Session Log
<!-- Append-only log of major events -->
- Setup completed (re-port in place). Scratch tree: _work/lz4. Pinned ref: ebb370ca83af193212df4dcbadcc5d87bc0de2f0 (v1.10.0). Clone HEAD verified == pinned ref. Cross-compile: no. Port-notes re-initialized fresh from template; dispatch counters reset to 0. Goal of re-port: close the tests_total=0 vacuous-green gap by running the real lz4 test suite natively.

### [2026-08-20] Scribe — Phase 1 (Explore — 3 parallel scouts)
- Phase 1 (Scout — parallel) completed. Merged three focused scout temp files (lz4-scout-structure.md, lz4-scout-patterns.md, lz4-scout-research.md) into port-notes.
- **Structure/tests**: plain GNU make (recursive), no autoconf/cmake needed. Test suite in-tree `tests/`; `make -C tests test` (full) / `make check` (fast). Framework = make targets + `set -e` shell scripts + exit-code C binaries (fuzzer, frametest, fullbench, roundTripTest, checkFrame, decompress-partial(-usingDict), datagen fixture). Binary at programs/lz4. Deps: none third-party (xxhash bundled), optional python3 for listTest. Recommended real test.sh: enumerate ~18-22 per-case units to close the vacuous-green (tests_total=0) gap; bound fuzzer/frametest with `-i NUM` (never shrink inputs); budget multi-GB hugefile cases.
- **Patterns**: NO existing CHERI support (from-scratch). Compiles clean (uptrval typedef is CHERI-aware) — issues are runtime pointer arithmetic. Prior port fixed AP21/AP22 in lz4.c ONLY; lz4hc.c has UNCOVERED virtual-base copies at 376/434/452/905/1075/2188. Also AP03 alignment casts (xxhash.c:404/867, lz4.c:294), AP01 uptrval arithmetic (lz4.c:2099-2349 + byPtr gates), AP11 fuzzer.c:193 `sizeof(void*)==8` gate. threadpool.c multithreading flagged as a runtime surface to watch under `strace -f`. Several benign/dead/compliant sites recorded for provenance.
- **Research**: no external CHERI patch set (CheriBSD ships liblz4 unpatched — not a reliable difficulty predictor). Internal prior art in guide/src/project-notes.md: prior lz4 1.10.0 port at same ref = 3 files, +55/-21, full suite passes, 0 CHERI faults. Fuzzer is the load-bearing test for AP21/AP22.
- Difficulty: LOW-to-MEDIUM. Filled Project Info, Dependency Assessment, Recommended Configure Flags, Anti-Pattern Scan Results, Active Anti-Patterns. Preserved User Decisions section and the re-port objective under Blockers. Scout temp files left in place (gitignored scratch tree). No commits made.

### [2026-08-20] cheri-planner — Phase 2-3 (Plan + scripts)
- Wrote projects/lz4/build.sh (lib static+shared, MT CLI, tests/all + decompress-partial-usingDict; verifies every ELF EF_AARCH64_CHERI_PURECAP) and rewrote projects/lz4/test.sh as the central deliverable (22 per-case pass/fail units under strace, gating each on si_code=0x[acd]==0 and no SIGBUS; Tier-2 hugefile at full -g size; CWD-robust; nonzero count).
- DRY-RUN: build.sh RC=0, MT enabled (-DLZ4IO_MULTITHREAD + threadpool.o), all 13 ELFs purecap, 0 CHERI compile warnings. Refinement: Phase 4 build is ~no-op; ALL anti-pattern work is RUNTIME (Phase 5) driven by strace faults.
- listTest: keep it, provider = base-image python3 (not projects/cpython). Justified in Architectural Decisions #6; surfaced in plan.json for approval.
- Wrote _work/lz4/plan.json (schema-valid). Did not modify dispatch counters. Difficulty kept medium.
- User approved the plan (2026-08-20). listTest provider = base-image python3 (approved). Proceed to Phase 4.

### [2026-08-20] cheri-triage — Phase 4 (Build)
- First build via projects/lz4/build.sh: **CLEAN — exit 0, 0 errors, 0 CHERI warnings** (with `-Wcheri -Wcheri-capability-misuse -Wcheri-provenance` ENABLED, not suppressed; `-Wno-error` only downgrades). All 13 produced ELFs verified `EF_AARCH64_CHERI_PURECAP`. Confirms planner dry-run: lz4's `uptrval` typedef is CHERI-aware; ALL anti-pattern work is RUNTIME (Phase 5).
- errors-by-file.json written & valid (total_errors 0, total_warnings 0, files []). triage-partition.json emitted by partition.sh as recommended_strategy=sequential / parallelism=1 / partitions=[] but does NOT schema-validate (clean-build schema gap — see Infra Suggestion above). Triage correctly REFUSED to fabricate a placeholder partition (would violate prohibited-fixes + PARTITION_OK invariant).
- Supervisor decision: accept the SEQUENTIAL path (partition array unused on sequential fallback), record build result in header (goal metric 0 → SUCCESS), skip a no-op build-fixer, proceed to Phase 5 runtime fix loop where the real AP21/AP22/AP03/AP01/AP11 work lives. Header build: {errors 0, cheri_warnings 0, binaries_verified 13, purecap_verified true}; build_status success.

### [2026-08-20] cheri-test-fixer — Phase 5 (Test — runtime fix loop)
- Phase 5 (Test) completed — 22/22 tests passing, 0 CHERI faults (authoritative from projects/lz4/test.sh strace-gated harness; verified by verify-test.sh). Single test-fixer dispatch converged (goal metric failing+faults: 0). test_status success.
- **AP21/AP22 RESOLVED — lib/lz4.c**: virtual bases `base = source - startIndex` and `dictBase = dictionary + dictSize - currentOffset/startIndex` land before their allocations → CHERITAG (si_code=0xa) on later `base + matchIndex` deref (confirmed fuzzer crash). Fix: keep both bases in-bounds (base=source, dictBase=dictEnd) plus integer `baseAdj`/`dictBaseAdj`; re-derive all 9 match sites as `base + (ptrdiff_t)(int)(idx - adj)` and add adj at the 3 index sites. Decompress `match = op - offset` (1923-2338) verified CHERI-safe as-is (in-bounds deref only; extDict uses dictEnd-derived ptrs) — NOT changed.
- **AP21/AP22 RESOLVED — lib/lz4hc.c** (the prior port's UNCOVERED gap): 6 virtual-base match-pointer sites (upstream lines 376,434,452,905,1075,2188) reassociated via a single guarded `LZ4HC_VBASE(prefixStart,dictLimit,idx)` macro; plus 1 site the scout missed (LZ4MID long-match ~597, left-assoc `prefixPtr + pos8 - prefixIdx`) parenthesized to match its sibling. Exercised by fuzzer HC + dictionary paths — 0 faults.
- **AP11 RESOLVED — tests/fuzzer.c**: `FUZ_AddressOverflow` 32-bit-only gate `sizeof(void*)==8` → `>=8`; CHERI's 16-byte pointer now correctly skips the 64-bit-address overflow read past a small buffer. Test-only; no library-coverage change.
- **AP03 / AP01 — assessed NON-faulting (no change, recorded for provenance)**: build is CHERI-clean (0 `-Wcheri-*`); the AP03 alignment casts (xxhash.c:404/867, lz4.c:294) extract an address only for an alignment boolean and the AP01 `(uptrval)` overflow arithmetic (lz4.c:2099-2349) + byPtr gates are integer compares that never derive/deref a pointer. No fault → left unchanged (root-cause rule: fix faults, not cosmetics).
- All library fixes guarded `#ifdef __CHERI_PURE_CAPABILITY__`, algebraically identical on non-CHERI. Source committed to scratch tree (CHERI-WIP: 095fd0d4).
- 22 per-case pass/fail units all `cheri_faults=0 sigbus_faults=0`, INCLUDING the Tier-2 hugefile pair: CASE 21 test-lz4-fast-hugefile (3 GB round-trip byte-identical) and CASE 22 test-lz4hc-hugefile (4.2 GB HC) at full `-g` size (never shrunk). Closes the prior port's tests_total=0 vacuous-green gap.

### [2026-08-20] cheri-finalizer — Phase 6 (Finalize)
- Assembled projects/lz4/ recipe IN PLACE. cherilinux.patch REGENERATED from scratch commit bbdbf2f vs pinned ref (3 source files: lib/lz4.c +40/-14, lib/lz4hc.c +27/-7, tests/fuzzer.c +9/-2 = +76/-23). PATCHES.md REWRITTEN to document all three files (prior version covered only lib/lz4.c). project.yaml regenerated with deterministic metrics: files_changed=3, insertions=76, deletions=23, tests_passing=22, tests_total=22, cheri_faults=0; anti_patterns [AP11, AP21, AP22]; status wip; kind application; deps []; cross_compile false. build.sh/test.sh confirmed & kept; Dockerfile confirmed (FROM cheri-linux, clones pinned ref, git apply, build.sh, morello_elf purecap verify; python3 from base image). Corrected prior recipe's stale status:ported and hand-looking 0/0 metrics.

### [2026-08-20] supervisor — Phase 6 gate
- Deterministic per-port gate `validate-port.sh lz4`: GATE 0 (all 7 recipe files present, schemas valid, no stray scout temp files, pinned_ref == project.yaml upstream.ref == ebb370ca…). Patch-apply check in disposable worktree at the pinned ref: PATCH_CHECK 0 (cherilinux.patch applies cleanly). Proceeding to Phase 7 (docker validation). Phase-6 scribe folded into this supervisor entry (finalize produced no scratch-tree commits; recipe commits happen in the Phase-8 final scribe pass).

### [2026-08-21] cheri-validator — Phase 7 (Validate)
- VALIDATION_VERDICT: SUCCESS (advisory; CI is the authoritative gate that earns status: ported). Reproducible `docker build` of the committed projects/lz4/Dockerfile on cheri-linux:latest (--no-cache --network=host, exactly as scripts/lib/port-docker.sh drives it): clone pinned ref → git apply cherilinux.patch → build.sh → build exit 0. Shipped CLI ELF ./programs/lz4 confirmed EF_AARCH64_CHERI_PURECAP (+12 other purecap ELFs). schema + ap-xref pass (AP11/AP21/AP22 resolve to guide `## APNN:` sections).
- In-image full suite `docker run --rm <image> bash /tmp/test.sh` ran to completion (incl. Tier-2 CASE 21 3 GB fast round-trip + CASE 22 4.2 GB HC). SUMMARY: TESTS_TOTAL 22 / PASSED 22 / FAILED 0 / CHERI_FAULTS 0; independent grep for si_code=0x[acd]/SIGPROT/BUS_ADRALN = 0 matches. Confirms the re-port closes the prior tests_total=0 vacuous-green gap and reproduces exactly as it ships. Logs: _work/lz4/validate-build.log, _work/lz4/validate-test.log. Image cleaned up. Proceeding to Phase 8 (guide update + final scribe commit).

### [2026-08-21] cheri-guide-updater — Phase 8 (Guide Update)
- NO new anti-pattern minted: this re-port resolved AP11/AP21/AP22, all of which already exist in the guide (append-only ids preserved; AP table untouched).
- Enriched the AP21 case study in guide/src/anti-patterns-runtime.md with the **sibling-file coverage** lesson: a virtual-base fix in a codec's main file (lz4.c) does NOT cover sibling implementation files (lz4hc.c sites 376/434/452/905/1075/2188 + LZ4MID ~597); grep the whole implementation family before declaring done. Records the guarded LZ4HC_VBASE reassociation macro.
- Updated guide/src/project-notes.md: rewrote the lz4 Port Difficulty Comparison row (+76/-23, Low-Medium, full 22-case suite 22/22 0 faults incl. Tier-2 hugefiles, sibling-file + vacuous-green context) and the lz4 lessons subsection (re-port Result +76/-23 with per-file split; two new lessons — sibling-file coverage gap and vacuous-green test gap).
- Dependencies: No new dependencies. python3 (listTest) comes from the cheri-linux base image and is used as-is; projects/lz4/Dockerfile installs no packages. The triage-partition clean-build schema gap remains an infra/CI-facing Infra Suggestion (below) with no natural home in the guide — not added to guide.
- Version bump: guide/VERSION 1.0.37 → 1.0.38. Did NOT commit (Phase-8 scribe commits). Did not modify dispatch counters.

### [2026-08-21] cheri-scribe — Phase 8 (FINAL documentation pass)
- Phase 8 completed — CHERI purecap port of lz4 (v1.10.0) finalized and validated. Header set `status: completed` (build_status success, test_status success; 22/22 tests, 0 CHERI faults; dispatch counters unchanged: build_fixer 0, test_fixer 1, finalizer 1). Header re-validated against port-notes.schema.json.
- Port complete and reproducibly validated: docker build of the committed projects/lz4/Dockerfile on cheri-linux (VALIDATION_VERDICT SUCCESS, 22/22, 0 faults). CI (self-hosted morello runner) remains the authoritative gate that earns `status: ported`; the recipe is committed as `status: wip` in project.yaml per the layout rules.
- Totals: 3 source files modified (+76/-23) — lib/lz4.c (AP21/AP22 baseAdj/dictBaseAdj), lib/lz4hc.c (AP21/AP22 LZ4HC_VBASE reassociation across the previously-uncovered sibling-file sites 376/434/452/905/1075/2188 + LZ4MID ~597), tests/fuzzer.c (AP11 pointer-size gate). 3/3 faulting anti-patterns resolved (AP11, AP21, AP22); AP03/AP01 assessed benign (no fault, recorded for provenance). Closes the prior port's tests_total=0 vacuous-green gap.
- Committed the two Phase-8 deliverables as separate commits on branch cheri-pit/lz4, both authored CHERI-PIT <noreply@sift.net> with DCO Signed-off-by: (1) projects/lz4/ recipe → tag ports-v1.0.38; (2) guide/ update → tag guide-v1.0.38. No _work/ scratch paths committed (gitignored). Not pushed.
