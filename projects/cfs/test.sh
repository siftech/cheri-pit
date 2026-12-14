#!/usr/bin/env bash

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

# cfs (NASA cFS) — NATIVE CHERI purecap test gate (Morello).
#
# Three tiers, each gated on ZERO CHERI faults (strace si_code=0x[a-d]) AND a NONZERO
# executed-test count (a 0-fault gate over 0 tests is meaningless — this is the exact
# defect that made the prior cross-compile port "pass" with 0 tests):
#
#   T1  stub-linked coverage-* ctest subset at the CORRECT arch dir
#       (build-morello-purecap/morello-purecap/default_cpu1 — NOT the Stage-1 host dir).
#       Runs the REAL module code (deps stubbed); coverage-es-ALL exercises the real
#       cfe_es_generic_pool carve logic (AP12/AP36/AP37).
#   T2  functional / real-OS ctest subset (everything NOT coverage-*): OSAL functional tests
#       (osal/src/tests/* -> queue-test, mutex-test, timer-test, ...) and OSAL unit-tests
#       (osal/src/unit-tests/* -> osal_loader_UT=dlopen, osal_core_UT, ...). These link the
#       REAL osal backend -> real mqueue/dlopen/threads/semaphores (the AP05 replacement path).
#   T3  integration smoke test: boot core-cpu1 with cfe_assert + cfe_testcase and run the
#       CFE functional suite. SBSendRecv ships a CFE_SB_BufferD_t* THROUGH the queue backend
#       (the AP05 pointer-through-queue proof) and ESMemPool exercises the real pool end-to-end
#       (AP12). A minimal startup script (cfe_assert lib + cfe_testcase app only) is used so the
#       simplified sch_lab/to_lab table apps do not perturb the integration proof.
#
# Run from the upstream source root (scratch tree during a port; cloned source in the Dockerfile).
# Source-root resolution (so `bash /tmp/test.sh` with NO argument runs the same tests as
# `./test.sh /build/cfs` does today):
#   * an explicit $1 always wins (standalone use, or a non-default clone location);
#   * otherwise use the Dockerfile clone /build/cfs ONLY when its purecap build tree is present
#     — this is the CI `docker run --network=host <img> bash /tmp/test.sh` case, where the
#     process cwd is not guaranteed to be the source root;
#   * otherwise FAIL LOUDLY. Never fall back to $PWD: a $PWD without a build tree would run zero
#     tests and could silently "pass" the wrong directory — the exact defect this gate exists to
#     prevent. A standalone run from a scratch source tree must pass that root explicitly as $1.
set -uo pipefail

if [ -n "${1:-}" ]; then
    SRCDIR="$1"
elif [ -d /build/cfs/build-morello-purecap ]; then
    SRCDIR=/build/cfs
else
    echo "ERROR: no source root given and no build tree at /build/cfs/build-morello-purecap." >&2
    echo "       Pass the cFS source root explicitly, e.g.: bash $0 /path/to/cfs" >&2
    echo "       (refusing to fall back to \$PWD — that would risk testing the wrong directory)." >&2
    exit 2
fi
BUILDDIR="${SRCDIR}/build-morello-purecap"
ARCHDIR="${BUILDDIR}/morello-purecap/default_cpu1"
LOGFILE="${SRCDIR}/cfs-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Use the pinned cmake/ctest (>=3.19,<4) that build.sh installed; fall back if missing.
export PATH=/usr/local/bin:"$PATH"
if ! ctest --version >/dev/null 2>&1 || [ "$(ctest --version | awk 'NR==1{split($3,v,"."); print (v[1]>3 || (v[1]==3 && v[2]>=19))}')" != "1" ]; then
    pip3 install 'cmake>=3.19,<4'
fi

CORE="${ARCHDIR}/cpu1/core-cpu1"
if [ ! -f "$CORE" ]; then
    echo "ERROR: core-cpu1 not found at $CORE — run projects/cfs/build.sh first"
    exit 1
fi
/morello/bin/morello_elf "$CORE" 2>&1 | grep -q "EF_AARCH64_CHERI_PURECAP" \
    || { echo "ERROR: core-cpu1 is NOT EF_AARCH64_CHERI_PURECAP"; exit 1; }

# CHERI runtime faults are SIGSEGV/SIGPROT with si_code 0xa (TAG), 0xb (SEAL),
# 0xc (BND), 0xd (PERM). The range 0x[a-d] covers all four (the prior 0x[acd]
# MISSED CHERISEAL 0xb — e.g. the T3 sealed-.text CRC fault).
CHERI_SICODE='si_code=0x[a-d]'
OVERALL_RC=0

# Cross-tier tallies for the final one-line summary (test count + fault count).
TOTAL_EXEC=0; TOTAL_FAIL=0; TOTAL_FAULTS=0

# ---- Tier helper: run a ctest subset under strace, gate on 0 faults AND nonzero test count ----
# $1 = tier label   $2 = ctest selector flag (-R|-E)   $3 = regex
run_ctest_tier() {
    local label="$1" flag="$2" regex="$3"
    local trace="${BUILDDIR}/${label}-strace.log"
    local out="${BUILDDIR}/${label}-ctest.log"
    echo ""
    echo "=================================================================="
    echo "=== ${label}: ctest ${flag} '${regex}' at ${ARCHDIR}"
    echo "=================================================================="
    : > "$trace"
    # strace writes the fault trace to -o; ctest's own stdout stays clean for summary parsing.
    # HARD TIMEOUTS (no run may hang indefinitely):
    #   * ctest --timeout 120 : CTest reliably SIGKILLs any single test's process group if it
    #     exceeds 120s (normal tests run <1s) — the primary per-test bound.
    #   * timeout -s KILL --kill-after=60 1800 : outer backstop bounding the whole tier at 30min.
    # A SIGKILL is NOT a CHERI si_code, so it cannot trip the fault gate; a killed tier leaves no
    # clean ctest summary -> total stays 0 -> the "executed ZERO tests" check below FAILS the gate
    # (a hang is reported as a failure, never a silent pass).
    timeout -s KILL --kill-after=60 1800 \
        strace -f -e trace=none -e signal=all -o "$trace" \
        ctest --test-dir "$ARCHDIR" "$flag" "$regex" --output-on-failure --timeout 120 -j"$(nproc)" \
        2>&1 | tee "$out"
    local tier_rc=${PIPESTATUS[0]}
    if [ "$tier_rc" -eq 137 ] || [ "$tier_rc" -eq 124 ]; then
        echo "ERROR: ${label} hit the hard tier timeout (rc=${tier_rc}) — treating as FAILURE."
        OVERALL_RC=1
    fi

    # ctest summary line: "NN% tests passed, F tests failed out of T"
    # (note: CTest prints "passed, F tests failed out of T" — comma after
    #  "passed", so do not require a literal space immediately after it.)
    local summary failed total
    summary=$(grep -E 'tests passed.* out of [0-9]+' "$out" | tail -1)
    failed=$(echo "$summary" | sed -nE 's/.* ([0-9]+) tests? failed out of [0-9]+.*/\1/p')
    total=$(echo "$summary" | sed -nE 's/.* out of ([0-9]+).*/\1/p')
    failed="${failed:-999}"; total="${total:-0}"

    local faults
    faults=$(grep -c "$CHERI_SICODE" "$trace" 2>/dev/null || true)

    echo "--- ${label} result: executed=${total} failed=${failed} cheri_faults=${faults} ---"
    TOTAL_EXEC=$((TOTAL_EXEC + total))
    TOTAL_FAIL=$((TOTAL_FAIL + failed))
    TOTAL_FAULTS=$((TOTAL_FAULTS + faults))
    if [ "$total" -le 0 ]; then
        echo "ERROR: ${label} executed ZERO tests — a 0-fault gate over 0 tests is meaningless."
        OVERALL_RC=1
    fi
    if [ "$failed" -ne 0 ]; then
        echo "ERROR: ${label} had ${failed} failing test(s)."
        OVERALL_RC=1
    fi
    if [ "$faults" -ne 0 ]; then
        echo "ERROR: ${label} produced ${faults} CHERI fault(s) (si_code 0x[a-d])."
        OVERALL_RC=1
    fi
}

# ---- T1: stub-linked coverage tests (real module code) ----
run_ctest_tier "T1-coverage" -R '^coverage-'

# ---- T2: functional / real-OS tests (OSAL functional + unit-tests: real mqueue/dlopen/threads) ----
run_ctest_tier "T2-functional" -E '^coverage-'

# ---- T3: integration smoke test — boot core-cpu1 + CFE functional suite (SB put/get + mempool) ----
echo ""
echo "=================================================================="
echo "=== T3-integration: boot core-cpu1 + cfe_testcase (SB pipe put/get, mempool)"
echo "=================================================================="
RUNSRC="${BUILDDIR}/cpu1"
if [ ! -d "$RUNSRC" ] || [ ! -f "${RUNSRC}/core-cpu1" ]; then
    echo "ERROR: runtime exe dir not found at ${RUNSRC} — build.sh must run 'mission-install'."
    exit 1
fi
T3DIR="${BUILDDIR}/t3-run"
rm -rf "$T3DIR"
cp -a "$RUNSRC" "$T3DIR"

# Startup: load the assert lib, sample_lib + sample_app (the CFE functional suite's
# shared-table tests share "SAMPLE_APP.ExampleTable", which sample_app registers — this
# is exactly the app set NASA's cfe_testrunner uses), then the functional-test app.
# CFE_TestMain registers and runs the whole CFE functional suite (SBSendRecv ships a
# CFE_SB_BufferD_t* through the queue = AP05 proof; ESMemPool exercises the real pool =
# AP12 proof). This deliberately avoids the simplified sch_lab/to_lab table apps so the
# integration proof is clean and deterministic. sample_app is loaded (and its ExampleTable
# registered) before cfe_testcase runs.
cat > "${T3DIR}/cf/cfe_es_startup.scr" <<'SCR'
CFE_LIB, cfe_assert,   CFE_Assert_LibInit, ASSERT_LIB, 0,   0,      0x0, 0;
CFE_LIB, sample_lib,   SAMPLE_LIB_Init,    SAMPLE_LIB, 0,   0,      0x0, 0;
CFE_APP, sample_app,   SAMPLE_APP_Main,    SAMPLE_APP, 50,  32768,  0x0, 0;
CFE_APP, cfe_testcase, CFE_TestMain,       CFE_TEST,   60,  262144, 0x0, 0;
!
SCR

T3TRACE="${BUILDDIR}/T3-integration-strace.log"
T3OUT="${BUILDDIR}/T3-integration.log"
: > "$T3TRACE"; : > "$T3OUT"
# core-cpu1 idles forever after the suite finishes; timeout-KILL it once "TEST COMPLETE" prints.
# (SIGKILL from timeout is not a CHERI si_code, so it cannot trip the fault gate.)
( cd "$T3DIR" && timeout -s KILL 600 strace -f -e trace=none -e signal=all -o "$T3TRACE" ./core-cpu1 ) \
    2>&1 | tee "$T3OUT" || true

# cfe_assert writes the per-assertion [ PASS]/[ FAIL] lines and the final SUMMARY
# to cf/cfe_test.log (a separate fd), NOT stdout. Parse that file for the counts;
# the SUMMARY line is authoritative. TEST COMPLETE and the boot log stay on stdout.
T3LOG="${T3DIR}/cf/cfe_test.log"
t3_pass=$(grep -c '\[ PASS\]' "$T3LOG" 2>/dev/null || true)
t3_fail=$(grep -c '\[ FAIL\]' "$T3LOG" 2>/dev/null || true)
t3_complete=$(grep -c 'TEST COMPLETE' "$T3OUT" 2>/dev/null || true)
# AP05 proof: the SB Transmit/Receive suites must actually run (SbSendRecv path).
t3_sb=$(grep -cE 'Test (Basic|Zero Copy) Transmit/Receive|SB.*(Send|Recv|Transmit|Receive)' "$T3LOG" 2>/dev/null || true)
# AP12 proof: the ES Mem Pool suites must actually run.
t3_mempool=$(grep -ciE 'Mem Pool (Create|Get Buf|Put Buf|Delete)' "$T3LOG" 2>/dev/null || true)
t3_faults=$(grep -c "$CHERI_SICODE" "$T3TRACE" 2>/dev/null || true)
echo "--- T3 cfe_test.log SUMMARY: $(grep -E '\[  END\] .*SUMMARY' "$T3LOG" 2>/dev/null | tail -1) ---"

echo "--- T3 result: pass=${t3_pass} fail=${t3_fail} complete=${t3_complete} sb_lines=${t3_sb} mempool_lines=${t3_mempool} cheri_faults=${t3_faults} ---"
TOTAL_EXEC=$((TOTAL_EXEC + t3_pass + t3_fail))
TOTAL_FAIL=$((TOTAL_FAIL + t3_fail))
TOTAL_FAULTS=$((TOTAL_FAULTS + t3_faults))
if [ "$t3_complete" -le 0 ]; then
    echo "ERROR: T3 never reached 'TEST COMPLETE' — the functional suite did not finish (boot hang or early abort)."
    OVERALL_RC=1
fi
if [ "$t3_pass" -le 0 ]; then
    echo "ERROR: T3 executed ZERO passing functional assertions — integration proof is vacuous."
    OVERALL_RC=1
fi
if [ "$t3_fail" -ne 0 ]; then
    echo "ERROR: T3 had ${t3_fail} failing functional assertion(s)."
    OVERALL_RC=1
fi
if [ "$t3_sb" -le 0 ]; then
    echo "ERROR: T3 did not run the SB send/recv test — the AP05 pointer-through-queue path was not exercised."
    OVERALL_RC=1
fi
if [ "$t3_faults" -ne 0 ]; then
    echo "ERROR: T3 produced ${t3_faults} CHERI fault(s) (si_code 0x[a-d])."
    OVERALL_RC=1
fi

echo ""
echo "=================================================================="
# One-line machine-greppable summary with the total executed-test count across all tiers
# (T1 coverage + T2 functional ctest tests + T3 functional assertions).
echo "=== SUMMARY: executed=${TOTAL_EXEC} failed=${TOTAL_FAIL} cheri_faults=${TOTAL_FAULTS} (T1 coverage + T2 functional + T3 integration) ==="
if [ "$OVERALL_RC" -eq 0 ]; then
    echo "=== ALL TIERS PASSED: T1 + T2 + T3, 0 CHERI faults, nonzero test counts ==="
else
    echo "=== TEST GATE FAILED (see per-tier ERROR lines above) ==="
fi
exit "$OVERALL_RC"
