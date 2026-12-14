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
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#

# verify-test.sh — Deterministic test verification for cheri-pit supervisor.
# Called by post-agent-continue hook or manually by the supervisor.
#
# Usage: verify-test.sh <target-name> <binary-path> <pinned-ref> <smoke-test-command>
# Output: Structured pass/fail results for each check.

set -uo pipefail

TARGET_NAME="${1:?Usage: verify-test.sh <target-name> <binary-path> <pinned-ref> <smoke-test-cmd>}"
BINARY="${2:?Missing binary path}"
PINNED_REF="${3:?Missing pinned ref (the resolved 40-char upstream SHA)}"
SMOKE_CMD="${4:?Missing smoke-test command}"

PASS=0
FAIL=0
WARN=0

check() {
    local name="$1" result="$2" detail="$3"
    if [ "$result" = "PASS" ]; then
        echo "  PASS: $name"
        ((PASS++))
    elif [ "$result" = "WARN" ]; then
        echo "  WARN: $name — $detail"
        ((WARN++))
    else
        echo "  FAIL: $name — $detail"
        ((FAIL++))
    fi
}

echo "=== TEST VERIFICATION: $TARGET_NAME ==="

# 0. Pre-flight
if [ ! -f "projects/${TARGET_NAME}/test.sh" ]; then
    check "test script exists" "FAIL" "projects/${TARGET_NAME}/test.sh not found"
    echo "=== RESULT: FAIL (${PASS} pass, ${FAIL} fail, ${WARN} warn) ==="
    exit 1
fi
check "test script exists" "PASS" ""

# <binary-path> is relative to the repo root; a path relative to the scratch tree is also accepted.
SCRATCH="_work/${TARGET_NAME}"
if [ ! -f "$BINARY" ] && [ -f "$SCRATCH/$BINARY" ]; then
    BINARY="$SCRATCH/$BINARY"
fi
if [ ! -f "$BINARY" ]; then
    check "binary exists" "FAIL" "$BINARY not found"
    echo "=== RESULT: FAIL (${PASS} pass, ${FAIL} fail, ${WARN} warn) ==="
    exit 1
fi
check "binary exists" "PASS" ""

# 1. Test script is non-trivial
TEST_LINES=$(wc -l < "projects/${TARGET_NAME}/test.sh" 2>/dev/null || echo "0")
if [ "$TEST_LINES" -lt 10 ]; then
    check "test script non-trivial" "FAIL" "only $TEST_LINES lines (suspiciously short)"
else
    check "test script non-trivial" "PASS" "$TEST_LINES lines"
fi

# 2. Tests actually run and produce output
# Run the recipe from the scratch tree (the source root), as the Dockerfile does. The smoke
# command below runs from the repo root.
if [ -d "$SCRATCH" ]; then
    ( cd "$SCRATCH" && bash "$OLDPWD/projects/${TARGET_NAME}/test.sh" ) > "${TARGET_NAME}-verify-test.log" 2>&1
    TEST_EXIT=$?
else
    check "scratch tree present" "WARN" "$SCRATCH missing; ran test.sh from $PWD instead of the source root"
    bash "projects/${TARGET_NAME}/test.sh" > "${TARGET_NAME}-verify-test.log" 2>&1
    TEST_EXIT=$?
fi
echo "  INFO: test exit code = $TEST_EXIT"

ACTIVITY=$(grep -cE 'PASS|FAIL|OK|ERROR|assert|Test' "${TARGET_NAME}-verify-test.log" 2>/dev/null); ACTIVITY=${ACTIVITY:-0}
if [ "$ACTIVITY" -lt 1 ]; then
    check "test activity detected" "FAIL" "no test-related output found"
else
    check "test activity detected" "PASS" "$ACTIVITY activity lines"
fi

# 2b. Pass/total from the suite's own contract line — the OTHER half of the test goal metric.
# ACTIVITY above counts lines mentioning PASS|FAIL|OK|..., which is a liveness signal, NOT a pass
# count; SKILL.md's goal metric needs `total - passing`, which nothing in this script could
# produce. Each projects/<name>/test.sh is required to print its runner's real numbers as
# `CHERI_PIT_TESTS: <passing>/<total>` (see templates/test.sh.tmpl), or the literal
# `CHERI_PIT_TESTS: unknown` when its runner cannot. Take the LAST such line: suites that run in
# stages print one per stage and the final line is the roll-up.
TESTS_LINE=$(grep -E '^CHERI_PIT_TESTS:' "${TARGET_NAME}-verify-test.log" 2>/dev/null | tail -1 || true)
TESTS_PASSING=""
TESTS_TOTAL=""
if [[ "$TESTS_LINE" =~ ^CHERI_PIT_TESTS:[[:space:]]*([0-9]+)/([0-9]+)[[:space:]]*$ ]]; then
    TESTS_PASSING="${BASH_REMATCH[1]}"
    TESTS_TOTAL="${BASH_REMATCH[2]}"
    if [ "$TESTS_PASSING" -eq "$TESTS_TOTAL" ]; then
        check "test counts reported" "PASS" ""
    else
        check "test counts reported" "FAIL" "$((TESTS_TOTAL - TESTS_PASSING)) of $TESTS_TOTAL tests failing"
    fi
elif [ -n "$TESTS_LINE" ]; then
    # Present but not numeric — `unknown`, or malformed. Either way, do not invent a number.
    check "test counts reported" "WARN" "suite reported '${TESTS_LINE#CHERI_PIT_TESTS: }'; goal metric falls back to the suite exit code"
else
    check "test counts reported" "WARN" "no CHERI_PIT_TESTS line; add one to projects/${TARGET_NAME}/test.sh (see templates/test.sh.tmpl)"
fi

# 3. Show test summary (last 30 lines)
echo ""
echo "--- Test output tail ---"
tail -30 "${TARGET_NAME}-verify-test.log"
echo "--- End tail ---"
echo ""

# 4. strace verification for CHERI faults
# smoke-check.sh owns the fault definition: SIGSEGV si_code 0xa-0xd, plus SIGBUS BUS_ADRALN
# (capability misalignment). This step used to trace SIGSEGV only.
SMOKE_OUT=$(bash "$(dirname "${BASH_SOURCE[0]}")/smoke-check.sh" "$TARGET_NAME" "$SMOKE_CMD" 2>&1)
echo "$SMOKE_OUT" | sed 's/^/  /'
CHERI_FAULTS=$(echo "$SMOKE_OUT" | sed -n 's/^CHERI_FAULTS: //p' | head -1)
CHERI_FAULTS=${CHERI_FAULTS:-0}
if [ "$CHERI_FAULTS" -eq 0 ]; then
    check "zero CHERI faults (strace)" "PASS" ""
else
    check "zero CHERI faults (strace)" "FAIL" "$CHERI_FAULTS CHERI faults detected"
fi

# 5. Check for test tampering
# In the scratch tree, working tree vs the pinned ref.
if CHANGED=$(git -C "$SCRATCH" diff --name-only "$PINNED_REF" 2>&1); then
    TAMPERED=$(echo "$CHANGED" | grep -iE 'test|spec|check' || true)
else
    check "tampering measurable" "WARN" "git diff in $SCRATCH failed: $(echo "$CHANGED" | head -1)"
    TAMPERED=""
fi
if [ -n "$TAMPERED" ]; then
    check "no test tampering" "WARN" "test files modified — review: $TAMPERED"
else
    check "no test tampering" "PASS" ""
fi

# --- Goal metric + convergence ledger -----------------------------------------------------
# Emitted on BOTH paths; record-metric.sh appends convergence.test.series itself.
PORT_NOTES="projects/${TARGET_NAME}/port-notes.md"
echo ""
if [ -f "$PORT_NOTES" ]; then
    if [ -n "$TESTS_PASSING" ]; then
        METRIC_ARGS=("passing=$TESTS_PASSING" "total=$TESTS_TOTAL" "faults=$CHERI_FAULTS")
    else
        METRIC_ARGS=("counts=unknown" "faults=$CHERI_FAULTS" "exit_code=$TEST_EXIT")
    fi
    if ! bash "$(dirname "${BASH_SOURCE[0]}")/record-metric.sh" \
            "$PORT_NOTES" test "${METRIC_ARGS[@]}"; then
        echo "WARNING: goal metric NOT recorded — the convergence backstop has no data for this" >&2
        echo "         cycle. This does not change the verdict below." >&2
    fi
else
    echo "WARNING: $PORT_NOTES not found — metric not recorded." >&2
fi

echo ""
echo "=== RESULT: ${PASS} pass, ${FAIL} fail, ${WARN} warn ==="
if [ "$FAIL" -gt 0 ]; then
    echo "VERDICT: FAIL"
    exit 1
else
    echo "VERDICT: SUCCESS"
    exit 0
fi
