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

# verify-build.sh — Deterministic build verification for cheri-pit supervisor.
# Called by post-agent-continue hook or manually by the supervisor.
#
# Usage: verify-build.sh [--tree <dir>] <target-name> <binary-path> <pinned-ref>
# Output: Structured pass/fail results for each check.
#
# --tree builds and measures <dir> instead of the scratch tree _work/<target-name>. A constrained
# parallel fixer uses it for its worktree. Such a run is not recorded in the convergence ledger:
# one partition's count is not the cycle's, and the supervisor measures the merged tree.

set -uo pipefail

TREE=""
if [ "${1:-}" = "--tree" ]; then
    TREE="${2:?--tree needs a directory}"
    shift 2
fi
TARGET_NAME="${1:?Usage: verify-build.sh [--tree <dir>] <target-name> <binary-path> <pinned-ref>}"
BINARY="${2:?Missing binary path}"
PINNED_REF="${3:?Missing pinned ref (the resolved 40-char upstream SHA)}"

PASS=0
FAIL=0
WARN=0

check() {
    local name="$1" result="$2" detail="$3"
    if [ "$result" = "PASS" ]; then
        echo "  PASS: $name${detail:+ — $detail}"
        ((PASS++))
    elif [ "$result" = "WARN" ]; then
        echo "  WARN: $name — $detail"
        ((WARN++))
    else
        echo "  FAIL: $name — $detail"
        ((FAIL++))
    fi
}

echo "=== BUILD VERIFICATION: $TARGET_NAME ==="

# 0. Pre-flight
if [ ! -f "projects/${TARGET_NAME}/build.sh" ]; then
    check "build script exists" "FAIL" "projects/${TARGET_NAME}/build.sh not found"
    echo "=== RESULT: FAIL (${PASS} pass, ${FAIL} fail, ${WARN} warn) ==="
    exit 1
fi
check "build script exists" "PASS" ""

# 1. CHERI warning flags present
if grep -qE '\-Wcheri|\-Wcheri-capability-misuse|\-Wcheri-provenance' "projects/${TARGET_NAME}/build.sh" 2>/dev/null; then
    check "CHERI warning flags present" "PASS" ""
else
    check "CHERI warning flags present" "FAIL" "flags missing from build script"
fi

# 2. Build exits 0
# Run the recipe from the scratch tree, i.e. the upstream source root, as the Dockerfile does
# (see templates/build.sh.tmpl). This script stays at the repo root; the log path is relative to
# it, and <binary-path> may be relative to it or to the scratch tree (step 5).
SCRATCH="_work/${TARGET_NAME}"
RECORD=1
if [ -n "$TREE" ] && [ "${TREE%/}" != "$SCRATCH" ]; then
    [ -d "$TREE" ] || { check "tree present" "FAIL" "--tree $TREE not found"; echo "VERDICT: FAIL"; exit 1; }
    SCRATCH="${TREE%/}"
    RECORD=0
fi
# One log per tree, so parallel fixers never share one. The scratch tree's is <target>-verify-build.log.
LOG="$(basename "$SCRATCH")-verify-build.log"
if [ -d "$SCRATCH" ]; then
    ( cd "$SCRATCH" && bash "$OLDPWD/projects/${TARGET_NAME}/build.sh" ) > "$LOG" 2>&1
    BUILD_EXIT=$?
else
    check "scratch tree present" "WARN" "$SCRATCH missing; ran build.sh from $PWD instead of the source root"
    bash "projects/${TARGET_NAME}/build.sh" > "$LOG" 2>&1
    BUILD_EXIT=$?
fi
if [ "$BUILD_EXIT" -eq 0 ]; then
    check "build exits 0" "PASS" ""
else
    check "build exits 0" "FAIL" "exit code $BUILD_EXIT"
fi

# 3. No CHERI warning suppression reached the compiler
# Compiler-anchored scan of the verify-build log; cannot self-match because
# a script's own 'grep -Wno-cheri …' source line does not begin with a
# compiler driver. '^ERROR:' is excluded defensively so a tee'd error line
# from the build script cannot re-trigger.
SUPPRESSED_LINES=$(grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOG" 2>/dev/null | grep -v '^ERROR:' | head -3 || true)
if [ -z "$SUPPRESSED_LINES" ]; then
    check "no CHERI warning suppression" "PASS" ""
else
    check "no CHERI warning suppression" "FAIL" "compiler invoked with -Wno-cheri*: $(echo "$SUPPRESSED_LINES" | tr '\n' '|')"
fi

# 4. CHERI warning count
# grep -c outputs "0" AND exits 1 when there are no matches, which causes
# `|| echo "0"` to append a second "0" producing "0\n0" — a non-integer that
# breaks the `[ -eq 0 ]` test. Fix: use `|| true` and default empty to 0.
CHERI_WARNS=$(grep -c 'warning:.*cheri\|warning:.*capability' "$LOG" 2>/dev/null || true)
CHERI_WARNS=${CHERI_WARNS:-0}
# Warnings declared inherent in port-notes (build.accepted_residual) don't count, matching the
# goal metric. The raw count is always shown.
PORT_NOTES="projects/${TARGET_NAME}/port-notes.md"
RESIDUAL=0
if [ -f "$PORT_NOTES" ]; then
    RESIDUAL=$(bash "$(dirname "${BASH_SOURCE[0]}")/record-metric.sh" "$PORT_NOTES" residual 2>/dev/null) \
        || { check "accepted residual readable" "WARN" "could not read $PORT_NOTES; treating it as 0"; RESIDUAL=0; }
fi
if [ "$CHERI_WARNS" -eq 0 ]; then
    check "zero CHERI warnings" "PASS" ""
elif [ "$CHERI_WARNS" -le "$RESIDUAL" ]; then
    check "zero CHERI warnings" "PASS" "$CHERI_WARNS present, all within the accepted residual of $RESIDUAL"
else
    check "zero CHERI warnings" "FAIL" "$CHERI_WARNS CHERI warnings remain ($RESIDUAL accepted)"
fi

# 4b. Compiler error count — the OTHER half of the build goal metric.
# SKILL.md defines the goal metric as "CHERI-warning count + error count", but until now this
# script only ever computed the warning half, so the metric it is the authoritative source for
# was not obtainable from it. Same `|| true` + :-0 guard as above: grep -c prints 0 AND exits 1.
# Anchored on compiler/linker diagnostic shapes: "file.c:12:5: error:" and "ld: error: ...".
# "file.c:12:5: fatal error:" counts too. A missing header is clang's usual way to stop a build
# dead, and it used to record errors=0 while the build failed.
# A bare 'error:' grep would also catch the build script's own banners, make's "Error 2", and
# source lines like printf("error: %s"), inflating the metric with noise the fixer cannot fix.
BUILD_ERRORS=$(grep -cE '^[^:]*:[0-9]+:[0-9]+: (fatal )?error:|^(ld|ld\.lld|lld|collect2)[^:]*: error:|: undefined reference to' "$LOG" 2>/dev/null || true)
BUILD_ERRORS=${BUILD_ERRORS:-0}
if [ "$BUILD_ERRORS" -eq 0 ]; then
    check "zero compile errors" "PASS" ""
else
    check "zero compile errors" "FAIL" "$BUILD_ERRORS compile errors"
fi

# 5. Binary exists and passes morello_elf
# <binary-path> is relative to the repo root; a path relative to the scratch tree is also accepted.
# Under --tree the tree-relative path wins: a repo-root path could name the scratch tree's
# binary, which is not the one this run built.
if { [ "$RECORD" -eq 0 ] || [ ! -f "$BINARY" ]; } && [ -f "$SCRATCH/$BINARY" ]; then
    BINARY="$SCRATCH/$BINARY"
fi
if [ ! -f "$BINARY" ]; then
    check "binary exists" "FAIL" "$BINARY not found"
else
    check "binary exists" "PASS" ""
    ELF_OUT=$(/morello/bin/morello_elf "$BINARY" 2>&1 || true)
    if echo "$ELF_OUT" | grep -q "EF_AARCH64_CHERI_PURECAP"; then
        check "morello_elf purecap" "PASS" ""
    else
        check "morello_elf purecap" "FAIL" "$ELF_OUT"
    fi
fi

# 6. Diff stats (deletion ratio)
# Measured in the scratch tree, working tree vs the pinned ref (uncommitted edits count).
# A git failure is reported rather than read as zero.
if NUMSTAT_RAW=$(git -C "$SCRATCH" diff --numstat "$PINNED_REF" 2>&1); then
    NUMSTAT=$(echo "$NUMSTAT_RAW" | awk '$1 != "-" {add+=$1; del+=$2} END {printf "%d %d", add, del}')
else
    check "deletion ratio measurable" "WARN" "git diff in $SCRATCH failed: $(echo "$NUMSTAT_RAW" | head -1)"
    NUMSTAT="0 0"
fi
ADDITIONS=$(echo "$NUMSTAT" | awk '{print $1}')
DELETIONS=$(echo "$NUMSTAT" | awk '{print $2}')
if [ "$ADDITIONS" -gt 0 ]; then
    RATIO=$(awk "BEGIN {printf \"%.1f\", $DELETIONS / $ADDITIONS}")
else
    RATIO="$DELETIONS"
fi
if awk "BEGIN { exit !($RATIO > 3.0) }"; then
    check "deletion ratio < 3:1" "FAIL" "additions=$ADDITIONS deletions=$DELETIONS ratio=$RATIO"
else
    check "deletion ratio < 3:1" "PASS" "additions=$ADDITIONS deletions=$DELETIONS ratio=$RATIO"
fi

# --- Goal metric + convergence ledger -----------------------------------------------------
# Emitted on BOTH paths. Previously the counts appeared only inside a FAIL detail string, so on
# the success path the supervisor had no number to read at all. record-metric.sh prints the
# METRIC_* lines and appends convergence.build.series itself, so the ledger is a by-product of
# verification rather than something an agent is asked to narrate. (PORT_NOTES is set in step 4.)
echo ""
if [ "$RECORD" -eq 0 ]; then
    echo "METRIC_BUILD_ERRORS: $BUILD_ERRORS"
    echo "METRIC_BUILD_CHERI_WARNINGS: $CHERI_WARNS"
    echo "LEDGER: not recorded (--tree $SCRATCH is a partition, not the scratch tree)"
elif [ -f "$PORT_NOTES" ]; then
    if ! bash "$(dirname "${BASH_SOURCE[0]}")/record-metric.sh" \
            "$PORT_NOTES" build "errors=$BUILD_ERRORS" "cheri_warnings=$CHERI_WARNS"; then
        echo "WARNING: goal metric NOT recorded — the convergence backstop has no data for this" >&2
        echo "         cycle. This does not change the verdict below." >&2
    fi
else
    echo "METRIC_BUILD_ERRORS: $BUILD_ERRORS"
    echo "METRIC_BUILD_CHERI_WARNINGS: $CHERI_WARNS"
    echo "WARNING: $PORT_NOTES not found — metric printed but not recorded." >&2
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
