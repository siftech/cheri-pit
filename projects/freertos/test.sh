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

# freertos -- Test CHERI purecap build (Morello). TWO complementary, un-weakened gates.
#
# WHY TWO GATES (reopen replan 2026-11-16): the full Posix_GCC demo is a signal-driven RTOS
# simulator -- the tick is a SIGALRM at configTICK_RATE_HZ=1000 and every context switch is a
# SIGUSR1. `strace -f` ptrace-stops on EVERY signal, and the POSIX port's rt_sigprocmask-based
# critical sections then DEADLOCK under the tracer (a task masks SIGALRM, spins, and the tick
# never advances). This was proven empirically (dispatches 5 and 6): no tick rate both boots the
# 1000Hz-tuned demo AND survives tracing. So the full demo provably CANNOT be the strace target.
# Instead:
#
#   GATE 1 (PRIMARY functional + whole-workload fault gate): run the FULL demo DIRECTLY (NOT under
#     the tracer) to its deterministic bounded exit. The POSIX port installs signal handlers only
#     for SIGALRM/SIGUSR1/SIGINT -- there is NO SIGSEGV or SIGBUS handler anywhere in the build.
#     Therefore ANY CHERI fault (si_code 0xa-0xd / SEGV_CPERR / BUS_ADRALN) is an unhandled fatal
#     signal that kills the process with a non-zero exit BEFORE it can print its PASS summary.
#     Reaching `FREERTOS_RESULT: PASS healthy_checks=26 cycles=3` with exit 0 over the whole
#     26-check / 3-consecutive-healthy-cycle workload is therefore a CONCLUSIVE 0-CHERI-fault proof
#     for the entire demo -- not merely "no fault observed". healthy_checks is DERIVED at runtime by
#     prvCheckTask's per-poll-site counter (never hand-mapped); this gate asserts it == 26.
#
#   GATE 2 (dedicated tracer-survivable smoke, explicit strace fault scan): run freertos_smoke
#     under `strace -f` to completion. The smoke exercises the CHERI-relevant paths -- ESPECIALLY
#     the AMP capability side-table round-trip (register a live 16-byte MessageBufferHandle_t in a
#     side table at an integer slot, pass only the slot index through a length-prefixed byte ring,
#     re-derive the tagged handle at the receiver, assert the tag survived, send/receive a real
#     message) plus capability-bearing queue/list/pointer ops -- then exit(0). It is built to emit
#     minimal signal traffic so it completes under ptrace without the full-demo deadlock. This
#     gives an explicit si_code fault scan over the headline capability logic, complementing gate 1.
#
# Neither gate is weakened: gate 1 is the full un-rescoped 26/3 workload; gate 2 adds a direct
# strace si_code scan. A hang-guard timeout on EITHER gate is treated as FAILURE.
#
# This script runs from the source root (scratch tree during the port; cloned source in the
# Dockerfile at reproduction time). All paths are relative to the root.
set -euo pipefail
LOGFILE="freertos-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

DEMO_BIN="FreeRTOS/Demo/Posix_GCC/build/posix_demo"
SMOKE_BIN="FreeRTOS/Demo/Posix_GCC/build/freertos_smoke"
DEMO_OUT="posix_demo_output.log"
SMOKE_OUT="freertos_smoke_output.log"

EXPECTED_CHECKS=26
EXPECTED_CYCLES=3

# ---------------------------------------------------------------------------
# Gate-integrity helper.  On ANY gate failure we MUST emit a CHERI_PIT_TESTS line
# with passing < EXPECTED_CHECKS *before* exiting non-zero.  Otherwise a failing
# run exits with no count line, verify-test.sh downgrades the missing count to a
# WARN, and the overall VERDICT can still come out SUCCESS -- a flaky/failed gate
# going green.  Emitting passing<total makes verify-test.sh's "test counts
# reported" check FAIL (passing != total), so a failing run forces VERDICT: FAIL.
# Only the all-gates-pass path at the end emits CHERI_PIT_TESTS: 26/26.
derive_passing() {
    # Count of health polls observed healthy when the error was latched, parsed
    # from the demo's own FAIL/PASS summary; 0 if none was produced.
    local h
    h=$(sed -n 's/.*healthy_checks=\([0-9][0-9]*\).*/\1/p' "${DEMO_OUT}" 2>/dev/null | tail -1)
    echo "${h:-0}"
}
emit_fail_counts() {
    local passing="${1:-0}"
    case "$passing" in ''|*[!0-9]*) passing=0 ;; esac
    if [ "$passing" -ge "$EXPECTED_CHECKS" ]; then
        passing=$(( EXPECTED_CHECKS - 1 ))
    fi
    echo "CHERI_PIT_TESTS: ${passing}/${EXPECTED_CHECKS}"
}
fail_gate() {
    # $1 = passing count to report (clamped <26 by emit_fail_counts); rest = message
    local passing="$1"; shift
    emit_fail_counts "$passing"
    echo "$*"
    exit 1
}

# Hang-guards ONLY. A healthy direct demo run reaches its bounded exit in ~30-40s; the smoke
# completes in a handful of ticks (well under a second of work). These safety timeouts are far
# above that so a healthy run always finishes first. Hitting one means the binary did NOT reach
# its deterministic exit -> FAILURE, never success.
DEMO_HANG_GUARD=240
SMOKE_HANG_GUARD=120

# This host's strace prints si_code 0xa (CHERITAG) symbolically as SEGV_CPERR; 0xc/0xd print as
# hex. Match hex 0x[abcd] OR any SEGV_C...ERR capability code, plus SIGBUS BUS_ADRALN. EXACT
# definition from skills/cheri-pit/smoke-check.sh (symbolic form included so a capability fault
# cannot hide behind a hex-only regex).
FAULT_RE='SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN'

for b in "$DEMO_BIN" "$SMOKE_BIN"; do
    if [ ! -f "$b" ]; then
        echo "ERROR: Binary not found at $b -- run projects/freertos/build.sh first"
        exit 1
    fi
done

echo "=== Testing FreeRTOS CHERI purecap build (two un-weakened gates) ==="

# ---------------------------------------------------------------------------
# GATE 1 -- full demo, DIRECT (untraced) run to deterministic bounded exit.
# The fatal-signal property (no SIGSEGV/SIGBUS handler) makes a clean exit(0)
# over the whole 26-check/3-cycle workload a conclusive 0-CHERI-fault proof.
# ---------------------------------------------------------------------------
echo "=== GATE 1: full demo direct run to bounded exit (fatal-signal fault gate) ==="
set +e
timeout -s KILL "${DEMO_HANG_GUARD}" ./"${DEMO_BIN}" > "${DEMO_OUT}" 2>&1
DEMO_RC=$?
set -e

echo "--- Demo output ---"
cat "${DEMO_OUT}" || true
echo "--- End demo output ---"
echo "DEMO_EXIT: ${DEMO_RC}"

if [ "${DEMO_RC}" -eq 124 ] || [ "${DEMO_RC}" -eq 137 ]; then
    fail_gate "$(derive_passing)" "FAIL: demo did not reach its deterministic bounded exit within ${DEMO_HANG_GUARD}s (hang-guard tripped)."
fi

SUMMARY=$(grep -E '^FREERTOS_RESULT:' "${DEMO_OUT}" | tail -1 || true)
if [ -z "${SUMMARY}" ]; then
    fail_gate "$(derive_passing)" "FAIL: no FREERTOS_RESULT summary line -- demo did not reach its counted bounded exit."
fi
echo "SUMMARY: ${SUMMARY}"

case "${SUMMARY}" in
    "FREERTOS_RESULT: PASS"*) ;;
    *) fail_gate "$(derive_passing)" "FAIL: demo reported a non-PASS result: ${SUMMARY}" ;;
esac

# A non-zero exit after a PASS summary would mean a fatal signal (e.g. a CHERI fault) killed the
# process -- fail closed. The fatal-signal property is precisely what makes exit 0 a fault proof.
if [ "${DEMO_RC}" -ne 0 ]; then
    fail_gate "$(derive_passing)" "FAIL: demo exited non-zero (${DEMO_RC}) -- a fatal signal (possible CHERI fault) after/at the summary."
fi

HEALTHY=$(sed -n 's/.*healthy_checks=\([0-9][0-9]*\).*/\1/p' <<<"${SUMMARY}")
CYCLES=$(sed -n 's/.*cycles=\([0-9][0-9]*\).*/\1/p' <<<"${SUMMARY}")
HEALTHY=${HEALTHY:-0}
CYCLES=${CYCLES:-0}
echo "DERIVED healthy_checks=${HEALTHY}  cycles=${CYCLES}"

if [ "${HEALTHY}" -ne "${EXPECTED_CHECKS}" ]; then
    fail_gate "$HEALTHY" "FAIL: derived healthy_checks=${HEALTHY}, expected ${EXPECTED_CHECKS} (Baseline+AMP+TaskNotifyArray active-poll set)."
fi
if [ "${CYCLES}" -ne "${EXPECTED_CYCLES}" ]; then
    fail_gate "$HEALTHY" "FAIL: cycles=${CYCLES}, expected ${EXPECTED_CYCLES} consecutive healthy cycles."
fi
echo "GATE 1 PASS: ${EXPECTED_CYCLES} consecutive fully-healthy cycles, ${HEALTHY}/${EXPECTED_CHECKS} health checks, exit 0 (fatal-signal 0-fault proof)."

# ---------------------------------------------------------------------------
# GATE 2 -- dedicated smoke under strace -f, explicit si_code CHERI-fault scan.
# ---------------------------------------------------------------------------
echo "=== GATE 2: freertos_smoke under strace -f (explicit CHERI-fault scan) ==="
SMOKE_STRACE="freertos_smoke-strace.log"
set +e
timeout -s KILL "${SMOKE_HANG_GUARD}" strace -f -e trace=none -e signal=sigsegv,sigbus \
    ./"${SMOKE_BIN}" > "${SMOKE_OUT}" 2> "${SMOKE_STRACE}"
SMOKE_RC=$?
set -e

echo "--- Smoke output ---"
cat "${SMOKE_OUT}" || true
echo "--- End smoke output ---"
echo "SMOKE_EXIT: ${SMOKE_RC}"

if [ "${SMOKE_RC}" -eq 124 ] || [ "${SMOKE_RC}" -eq 137 ]; then
    emit_fail_counts $(( EXPECTED_CHECKS - 1 ))
    echo "FAIL: freertos_smoke did not complete under strace within ${SMOKE_HANG_GUARD}s (hang-guard tripped)."
    echo "      The smoke MUST be tracer-survivable; a hang here is a smoke-design failure, not a pass."
    exit 1
fi

CHERI_FAULTS=$(grep -cE "${FAULT_RE}" "${SMOKE_STRACE}" 2>/dev/null || true)
CHERI_FAULTS=${CHERI_FAULTS:-0}
echo "CHERI_FAULTS: ${CHERI_FAULTS}"
if [ "${CHERI_FAULTS}" -gt 0 ]; then
    emit_fail_counts $(( EXPECTED_CHECKS - 1 ))
    echo "ERROR: ${CHERI_FAULTS} CHERI fault(s) detected in freertos_smoke"
    grep -E "${FAULT_RE}|\+\+\+ killed by" "${SMOKE_STRACE}" 2>/dev/null | head -10 | sed 's/^/  /'
    exit 1
fi
if [ "${SMOKE_RC}" -ne 0 ]; then
    emit_fail_counts $(( EXPECTED_CHECKS - 1 ))
    echo "FAIL: freertos_smoke exited non-zero (${SMOKE_RC}) -- the capability round-trip did not complete cleanly."
    exit 1
fi
echo "GATE 2 PASS: freertos_smoke completed under strace -f, exit 0, 0 CHERI faults."

# verify-test.sh goal metric: passing == total == the derived full-demo check count. Both gates
# passed, so the whole workload is healthy and CHERI-clean.
echo "CHERI_PIT_TESTS: ${HEALTHY}/${EXPECTED_CHECKS}"
echo "PASS: gate 1 (${HEALTHY}/${EXPECTED_CHECKS}, ${EXPECTED_CYCLES} healthy cycles, fatal-signal 0-fault proof) + gate 2 (smoke 0 CHERI faults under strace)."
echo "=== Tests complete ==="
