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

# px4-autopilot — Test CHERI purecap build (Morello).
# Run from the upstream source root.
#
# Faithful re-implementation of upstream's SITL harness, platforms/posix/cmake/sitl_tests.cmake,
# which is only configured under BUILD_TESTING (and that pulls in fuzztest/abseil, which can't
# be built purecap). For every upstream test this script:
#   * generates the startup script from the same template (test_template.in,
#     test_cmd_template.in, cmd_template.in) with the same @var@ substitution,
#   * runs px4 with the same argv from the same WORKING_DIRECTORY, with stdin </dev/null,
#   * applies ctest's semantics: when a PASS_REGULAR_EXPRESSION is set, the exit code is
#     ignored, the output must match it, and a FAIL_REGULAR_EXPRESSION match always fails.
# Addition required by the User Decisions: i2c_spi_cli, run through test_template.in.
# Each test also runs under strace -f, and any CHERI fault (SIGSEGV si_code 0xa-0xd, or
# SIGBUS BUS_ADRALN) fails that test. Nothing is skipped and no failure is masked.
set -euo pipefail
LOGFILE="px4-autopilot-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

SRC="$(pwd)"
BUILD_DIR="${SRC}/build/px4_sitl_cheri"
BINARY="${BUILD_DIR}/bin/px4"
ROOTFS="${BUILD_DIR}/rootfs"                 # SITL_WORKING_DIR
TEST_DIR="${SRC}/posix-configs/SITL/init/test"
GEN_DIR="${BUILD_DIR}/cheri-tests"           # generated scripts (kept out of the source tree)
OUT_DIR="${BUILD_DIR}/cheri-tests/out"
TIMEOUT=1500                                  # ctest's default per-test timeout
FAULT_RE='SIGSEGV \{[^}]*si_code=0x[abcd]|SIGBUS \{[^}]*BUS_ADRALN'

if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run projects/px4-autopilot/build.sh first"
    exit 1
fi
if [ ! -e /lib/ld-musl-aarch64_purecap.so.1 ]; then
    echo "ERROR: purecap dynamic loader /lib/ld-musl-aarch64_purecap.so.1 missing (px4 is dynamically linked)"
    exit 1
fi
command -v strace >/dev/null || { echo "ERROR: strace is required for the CHERI fault gate"; exit 1; }

mkdir -p "$ROOTFS" "$GEN_DIR" "$OUT_DIR"
rm -f "$OUT_DIR"/*

PASSING=0
TOTAL=0
TOTAL_FAULTS=0
FAILED_TESTS=()

kill_stragglers() {
    if pgrep -x px4 >/dev/null 2>&1; then
        pkill -9 -x px4 >/dev/null 2>&1 || true   # cleanup only; never masks a test result
        sleep 1
    fi
    rm -f /tmp/px4_lock-0 /tmp/px4-sock-0
}

# run_test <name> <workdir> <pass_regex> <fail_regex|""> -- <px4 args...>
run_test() {
    local name="$1" workdir="$2" pass_re="$3" fail_re="$4"
    shift 5
    local out="${OUT_DIR}/${name}.log" st="${OUT_DIR}/${name}.strace"
    TOTAL=$((TOTAL + 1))
    kill_stragglers
    echo "=== [${TOTAL}] ${name} ==="
    local rc=0
    ( cd "$workdir" && timeout --signal=KILL "$TIMEOUT" \
        strace -f -o "$st" -e trace=none -e signal=sigsegv,sigbus "$BINARY" "$@" </dev/null ) \
        > "$out" 2>&1 || rc=$?
    local faults
    faults=$(grep -cE "$FAULT_RE" "$st" 2>/dev/null || true)
    faults=${faults:-0}
    TOTAL_FAULTS=$((TOTAL_FAULTS + faults))

    local verdict="PASS" why=""
    if [ "$rc" -eq 137 ]; then verdict="FAIL"; why="timeout ${TIMEOUT}s"; fi
    if ! grep -qE -- "$pass_re" "$out"; then verdict="FAIL"; why="${why:+$why; }no match for PASS regex '$pass_re'"; fi
    if [ -n "$fail_re" ] && grep -qE -- "$fail_re" "$out"; then verdict="FAIL"; why="${why:+$why; }FAIL regex '$fail_re' matched"; fi
    if [ "$faults" -gt 0 ]; then
        verdict="FAIL"; why="${why:+$why; }${faults} CHERI fault(s)"
        grep -E "$FAULT_RE" "$st" | head -5 | sed 's/^/    /'
    fi
    if [ "$verdict" = "PASS" ]; then
        PASSING=$((PASSING + 1))
        echo "RESULT ${name}: PASS (exit ${rc})"
    else
        FAILED_TESTS+=("$name")
        echo "RESULT ${name}: FAIL (exit ${rc}; ${why})"
        tail -40 "$out" | sed 's/^/    /'
    fi
}

gen() {  # gen <template> <var> <value> <dest>
    sed "s/@$2@/$3/g" "$1" > "$4"
}

# 1. Per-test list (sitl_tests.cmake "tests") + i2c_spi_cli (User Decision)
for t in atomic_bitset bitset bson dataman file2 float hrt int IntrusiveQueue \
         IntrusiveSortedList List mathlib matrix param parameters perf search_min sleep \
         versioning i2c_spi_cli; do
    s="${GEN_DIR}/test_${t}_generated"
    gen "${TEST_DIR}/test_template.in" test_name "$t" "$s"
    run_test "sitl-${t}" "$ROOTFS" "${t} PASSED" "${t} FAILED" -- \
        -s "$s" -t "${SRC}/test_data" "${SRC}/ROMFS/px4fmu_test"
done

# 2. Standalone cmd tests
for t in controllib_test lightware_laser_test rc_tests uorb_tests; do
    s="${GEN_DIR}/test_${t}_generated"
    gen "${TEST_DIR}/test_cmd_template.in" test_name "$t" "$s"
    run_test "sitl-${t}" "$ROOTFS" "PASS" "FAIL" -- \
        -s "$s" -t "${SRC}/test_data" "${SRC}/ROMFS/px4fmu_test"
done

# 3. IMU filtering
run_test "sitl-imu_filtering" "$ROOTFS" "ALL TESTS PASSED" "FAIL" -- \
    -s "${TEST_DIR}/test_imu_filtering" -t "${SRC}/test_data" "${SRC}/ROMFS/px4fmu_test"

# 4. Dynamic module loading
run_test "dyn" "${BUILD_DIR}/src/examples/dyn_hello" "1: PASSED" "" -- \
    -s "${TEST_DIR}/test_dyn_hello"

# 5. Arbitrary posix commands (argv order as upstream: rootfs first)
for c in hrt_test cdev_test wqueue_test; do
    s="${GEN_DIR}/cmd_${c}_generated"
    gen "${TEST_DIR}/cmd_template.in" cmd_name "$c" "$s"
    run_test "posix_${c}" "$ROOTFS" "Exiting NOW\." "" -- \
        "${SRC}/ROMFS/px4fmu_test" -s "$s" -t "${SRC}/test_data"
done
kill_stragglers

echo "=== CHERI fault check (strace) ==="
echo "CHERI_FAULTS: $TOTAL_FAULTS"
echo "TESTS_PASSED: ${PASSING}/${TOTAL}"
if [ "${#FAILED_TESTS[@]}" -gt 0 ]; then
    echo "FAILED: ${FAILED_TESTS[*]}"
fi
echo "CHERI_PIT_TESTS: ${PASSING}/${TOTAL}"

if [ "$TOTAL" -eq 0 ]; then
    echo "ERROR: zero tests ran"
    exit 1
fi
if [ "$TOTAL_FAULTS" -gt 0 ]; then
    echo "ERROR: $TOTAL_FAULTS CHERI fault(s) detected"
    exit 1
fi
if [ "$PASSING" -ne "$TOTAL" ]; then
    echo "ERROR: $((TOTAL - PASSING)) test(s) failed"
    exit 1
fi
echo "=== Tests complete ==="
