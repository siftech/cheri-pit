#!/bin/bash

#
# Copyright (c) 2026 Smart Information Flow Technologies, LLC
# SPDX-License-Identifier: MIT
#
# This material is based upon work supported by DARPA and NIWC PAC under Contract
# No. N66001-25-C-4001.
#
# Disclaimer: Any opinions, findings and conclusions or recommendations expressed in
# this material are those of the author(s) and do not necessarily reflect the views of
# DARPA and NIWC PAC.
#

# lz4 — REAL test suite for the CHERI purecap build (Morello).
#
# This script is the central deliverable of the lz4 re-port: the prior port reported
# tests_total=0 (vacuous green). Here we enumerate ~22 INDIVIDUAL test cases as genuine
# per-case pass/fail units, run each REAL workload under `strace`, and gate every case on
# ZERO CHERI faults (si_code=0x{a,c,d}) and ZERO alignment faults (SIGBUS/BUS_ADRALN).
#
# Each case is one pass/fail unit. A case PASSES iff (exit code == 0) AND (0 runtime faults).
# We NEVER shrink datagen sizes, NEVER skip/disable a case to make it pass, NEVER append
# `|| true` to a test workload. Fuzzer/frametest are bounded deterministically with `-i N`
# at the upstream default counts (NOT wall-clock -T, NOT reduced).
set -uo pipefail

# CWD-robust: when run by verify-test.sh from the repo root, descend into the scratch tree.
# Inside the Dockerfile we are already at the source root. Resolve an absolute SRC_ROOT so
# every case is independent of the caller's working directory.
if [ -d "_work/lz4" ]; then
    cd "_work/lz4"
fi
SRC_ROOT="$(pwd)"

LOGFILE="lz4-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error -Wno-unknown-warning-option -O2"
LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"
MK=(CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS" PYTHON=python3 V=1)

TRACE_DIR="$SRC_ROOT/tests/traces"
rm -rf "$TRACE_DIR"; mkdir -p "$TRACE_DIR"

echo "=== Ensuring lz4 CHERI purecap binaries exist (idempotent) ==="
# build.sh normally produces these; rebuild idempotently so test.sh is runnable standalone.
make -C lib -j"$(nproc)" "${MK[@]}" BUILD_STATIC=yes BUILD_SHARED=yes
make -C programs -j"$(nproc)" lz4 "${MK[@]}"
make -C tests -j"$(nproc)" all decompress-partial-usingDict "${MK[@]}"

BIN="$SRC_ROOT/programs/lz4"
if [ ! -x "$BIN" ]; then
    echo "ERROR: lz4 CLI not found at $BIN — run projects/lz4/build.sh first"
    exit 1
fi
/morello/bin/morello_elf "$BIN" | grep -q EF_AARCH64_CHERI_PURECAP \
    || { echo "ERROR: $BIN is not a CHERI purecap ELF"; exit 1; }

TESTS_TOTAL=0
TESTS_PASSED=0
TESTS_FAILED=0
TOTAL_FAULTS=0
FAILED_CASES=""

# run_case LABEL -- CMD [ARGS...]
#   Runs CMD under strace (all signals traced, syscalls suppressed for compact logs),
#   captures its exit code, then scans the trace for CHERI/alignment faults.
#   PASS iff exit==0 AND faults==0. Never masks a failure.
run_case() {
    local label="$1"; shift
    [ "$1" = "--" ] && shift
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    local trace="$TRACE_DIR/${label}.strace"
    echo ""
    echo "---- CASE $TESTS_TOTAL: $label ----"

    strace -f -e trace=none -e signal=all -o "$trace" "$@"
    local rc=$?

    local cheri sigbus faults
    cheri=$(grep -cE 'si_code=0x[acd]\b' "$trace" 2>/dev/null || true)
    sigbus=$(grep -cE 'SIGBUS|BUS_ADRALN' "$trace" 2>/dev/null || true)
    cheri=${cheri:-0}; sigbus=${sigbus:-0}
    faults=$((cheri + sigbus))
    TOTAL_FAULTS=$((TOTAL_FAULTS + faults))

    echo "    exit=$rc  cheri_faults=$cheri  sigbus_faults=$sigbus"
    if [ "$rc" -eq 0 ] && [ "$faults" -eq 0 ]; then
        echo "    RESULT: PASS"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        echo "    RESULT: FAIL (exit=$rc faults=$faults)"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_CASES="$FAILED_CASES $label"
    fi
}

# make_case LABEL TARGET : run a tests/ make target (CLI shell test / pipeline) under strace.
# `make -C tests` sets PATH (../programs + tests) and DATAGEN, so lz4/datagen/unlz4/lz4cat
# resolve. strace -f follows the make -> sh -> lz4/datagen fork chain, catching child faults.
make_case() {
    run_case "$1" -- make -C "$SRC_ROOT/tests" "$2" "${MK[@]}"
}

echo ""
echo "=========================================================="
echo "  TIER 1 — C test binaries (deterministic, real workloads)"
echo "=========================================================="

# datagen fixtures (full sizes, never shrunk).
"$SRC_ROOT/tests/datagen" -g16MB          > "$SRC_ROOT/tests/tmp-rtt.bin"
"$SRC_ROOT/tests/datagen" -g16MB -P100    > "$SRC_ROOT/tests/tmp-cf.bin"
# A 4MB-block lz4 frame for the frame checker (blocksizeID 7 == 4 MiB block).
"$BIN" -B7 -f "$SRC_ROOT/tests/tmp-cf.bin" "$SRC_ROOT/tests/tmp-cf.lz4"

# fuzzer: default NB_ATTEMPTS (65536) tests — exercises HC (all clevels incl. opt) and the
# dictionary/ext-dict paths that hit lib/lz4hc.c AP21/AP22 (the vacuous-coverage gap).
run_case "fuzzer"                       -- sh -c "cd '$SRC_ROOT/tests' && ./fuzzer -v -i 65536"
# frametest: default nbTestsDefault (262144 tests) — LZ4F frame round-trips.
run_case "frametest"                    -- sh -c "cd '$SRC_ROOT/tests' && ./frametest -v -i 262144"
# fullbench: benchmark every compress/decompress function over a real 16MB input.
run_case "fullbench"                    -- sh -c "cd '$SRC_ROOT/tests' && ./fullbench --no-prompt -i1 tmp-rtt.bin"
# roundTripTest: random compression level (default 0) round-trip over a 16MB file.
run_case "roundTripTest"                -- sh -c "cd '$SRC_ROOT/tests' && ./roundTripTest tmp-rtt.bin"
# roundTripTest -9: exercise the HC (lz4hc.c) path explicitly.
run_case "roundTripTest-HC"             -- sh -c "cd '$SRC_ROOT/tests' && ./roundTripTest -9 tmp-rtt.bin"
# checkFrame: decode-and-validate a 4MB-block frame (LZ4F frame-info + block decode paths).
run_case "checkFrame"                   -- sh -c "cd '$SRC_ROOT/tests' && ./checkFrame -b7 -B4194304 tmp-cf.lz4"
# decompress-partial / -usingDict: partial-decode and dictionary-decode APIs.
run_case "decompress-partial"           -- sh -c "cd '$SRC_ROOT/tests' && ./decompress-partial"
run_case "decompress-partial-usingDict" -- sh -c "cd '$SRC_ROOT/tests' && ./decompress-partial-usingDict"

echo ""
echo "=========================================================="
echo "  TIER 1 — CLI shell tests (full data sizes) + listTest"
echo "=========================================================="

make_case "test-lz4-basic"              test-lz4-basic
make_case "test-lz4-multiple"           test-lz4-multiple
make_case "test-lz4-multiple-legacy"    test-lz4-multiple-legacy
make_case "test-lz4-frame-concatenation" test-lz4-frame-concatenation
make_case "test-lz4-testmode"           test-lz4-testmode
make_case "test-lz4-contentSize"        test-lz4-contentSize
make_case "test-lz4-dict"               test-lz4-dict
make_case "test-lz4-sparse"             test-lz4-sparse
make_case "test-lz4-skippable"          test-lz4-skippable
make_case "test-lz4-opt-parser"         test-lz4-opt-parser
# lz4c variant: datagen -g256MB | lz4c -l -v | lz4c -t  (multithreaded CLI under strace -f).
make_case "test-lz4c"                   test-lz4c
# listTest: base-image python3 drives the PURECAP lz4 CLI's --list path (see Notes below).
make_case "listTest"                    listTest

echo ""
echo "=========================================================="
echo "  TIER 2 — hugefile / sparse (full -g size, NEVER shrunk)"
echo "=========================================================="
echo "  Requires several GB of free disk (datagen -g6GB / -g3G x2 / -g4200MB)."
echo "  Highest CHERI signal on the >2GB/>4GB 64-bit length paths."

make_case "test-lz4-fast-hugefile"      test-lz4-fast-hugefile
make_case "test-lz4hc-hugefile"         test-lz4hc-hugefile

# Clean up our fixtures (leave nothing but tmp* which `make clean` also handles).
rm -f "$SRC_ROOT/tests/tmp-rtt.bin" "$SRC_ROOT/tests/tmp-cf.bin" "$SRC_ROOT/tests/tmp-cf.lz4"

echo ""
echo "=========================================================="
echo "  SUMMARY"
echo "=========================================================="
echo "TESTS_TOTAL: $TESTS_TOTAL"
echo "TESTS_PASSED: $TESTS_PASSED"
echo "TESTS_FAILED: $TESTS_FAILED"
echo "CHERI_FAULTS: $TOTAL_FAULTS"
[ -n "$FAILED_CASES" ] && echo "FAILED_CASES:$FAILED_CASES"

if [ "$TESTS_TOTAL" -eq 0 ]; then
    echo "ERROR: zero tests executed — vacuous green is not allowed"
    exit 1
fi
if [ "$TESTS_FAILED" -ne 0 ] || [ "$TOTAL_FAULTS" -ne 0 ]; then
    echo "ERROR: $TESTS_FAILED test case(s) failed; $TOTAL_FAULTS runtime fault(s) detected"
    exit 1
fi

echo "=== All $TESTS_PASSED/$TESTS_TOTAL lz4 test cases passed with 0 CHERI faults ==="
