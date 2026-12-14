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

# jemalloc — Test CHERI purecap build (Morello).
# Run from the upstream source root (scratch tree during a port; cloned source in the image).
#
# Runs jemalloc's own in-tree harness (test/test.sh: per-exe exit 0=pass, 1=skip, 2=fail)
# over unit + integration (+C++) + stress, PLUS the dirty/muzzy decay MALLOC_CONF variants of
# the integration suite (mirrors `make check_integration_decay`). prof is disabled at build.
#
# CRITICAL — fail-stop avoidance: jemalloc's test/test.sh aborts the WHOLE run with a "Test
# harness error" the moment one exe exits with a code other than 0/1/2 (a CHERI fault crashes
# with a signal => 128+signo). To get the TRUE fault + pass surface instead of stopping at the
# first crash, each test exe is run in its OWN test/test.sh invocation (its own process) under
# strace, and the per-exe results are aggregated here.
set -uo pipefail
LOGFILE="jemalloc-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

SHARED="lib/libjemalloc.so.2"
STATIC="lib/libjemalloc.a"
if [ ! -f "$SHARED" ] || [ ! -f "$STATIC" ]; then
    echo "ERROR: jemalloc libraries not found (need $SHARED and $STATIC) — run projects/jemalloc/build.sh first"
    exit 1
fi

echo "=== Building jemalloc test suite (make tests) ==="
make -j"$(nproc)" tests

# CHERI fault definition — identical to skills/cheri-pit/smoke-check.sh. This host's strace
# renders si_code 0xa symbolically as SEGV_CPERR; match the hex codes OR the SEGV_C...ERR names.
FAULT_RE='SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN'

# Build the exe list from sources. objroot == srcroot (in-tree build), so each test/<grp>/X.c
# compiles to the sibling executable test/<grp>/X (no suffix on Linux). Skip analyze/ (prof).
exes_from() {
    local pat
    for pat in "$@"; do
        for src in $pat; do
            [ -e "$src" ] || continue
            local exe="${src%.c}"; exe="${exe%.cpp}"
            [ -x "$exe" ] && printf '%s\n' "$exe"
        done
    done
}

PASS=0; SKIP=0; FAIL=0; TOTAL=0; FAULTS=0; TIMEOUTS=0

# Hard, finite per-test-exe wall-clock cap. Generous enough for a legitimately slow
# test under purecap+strace (the alignment/size sweeps allocate aggressively), but
# finite so a NON-TERMINATING test (a CHERI-induced infinite loop) is recorded as a
# counted FAIL instead of deadlocking the gate forever. See AP59 (a pointer-width
# proxy that zeroes a loop stride) for the class of bug this guards against.
PER_TEST_TIMEOUT="${PER_TEST_TIMEOUT:-600}"

run_group() {
    # run_group <label> <malloc_conf> <exe>...
    local label="$1"; local mconf="$2"; shift 2
    echo "--- group: ${label} (MALLOC_CONF='${mconf}') ---"
    local exe per sum rc
    for exe in "$@"; do
        per=$(mktemp)
        # One exe per test/test.sh process => a crash cannot abort the others.
        # setsid + timeout -s KILL: the exe runs in its own session/process group, so
        # a timeout reaps the WHOLE tree (strace + traced test + any children) and
        # leaves no orphan. A timed-out test is counted as a FAIL, never skipped.
        setsid timeout -s KILL -k 5 "$PER_TEST_TIMEOUT" \
            strace -f -e trace=none -e signal=sigsegv,sigbus \
            env MALLOC_CONF="${mconf}" sh test/test.sh "$exe" > "$per" 2>&1
        rc=$?
        cat "$per"
        # timeout exits 124 (TERM path) or 137 (128+SIGKILL) when it fires.
        if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
            echo "ERROR: TIMEOUT after ${PER_TEST_TIMEOUT}s for $exe (rc=$rc) — non-terminating, counting as 1 fail"
            TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1)); TIMEOUTS=$((TIMEOUTS + 1))
            # A fault may still have been captured before the kill.
            local tf; tf=$(grep -cE "$FAULT_RE" "$per" 2>/dev/null || true); tf=${tf:-0}
            FAULTS=$((FAULTS + tf))
            rm -f "$per"
            continue
        fi
        sum=$(grep -E 'Test suite summary: pass:' "$per" | tail -1 || true)
        if [[ "$sum" =~ pass:\ ([0-9]+)/([0-9]+),\ skip:\ ([0-9]+)/[0-9]+,\ fail:\ ([0-9]+)/[0-9]+ ]]; then
            PASS=$((PASS + BASH_REMATCH[1]))
            TOTAL=$((TOTAL + BASH_REMATCH[2]))
            SKIP=$((SKIP + BASH_REMATCH[3]))
            FAIL=$((FAIL + BASH_REMATCH[4]))
        else
            # No summary line => the harness aborted (crash / harness error) before printing it.
            # Count this exe as one failing test so it is never silently dropped.
            echo "WARNING: no summary for $exe (harness aborted) — counting as 1 fail"
            TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
        fi
        local f
        f=$(grep -cE "$FAULT_RE" "$per" 2>/dev/null || true); f=${f:-0}
        FAULTS=$((FAULTS + f))
        rm -f "$per"
    done
}

UNIT_EXES=$(exes_from 'test/unit/*.c')
INTEGRATION_EXES=$(exes_from 'test/integration/*.c' 'test/integration/cpp/*.cpp')
STRESS_EXES=$(exes_from 'test/stress/*.c' 'test/stress/cpp/*.cpp')

echo "=== Running jemalloc test suite under strace (CHERI-fault gate) ==="
# shellcheck disable=SC2086
run_group "unit"               ""                                   $UNIT_EXES
# shellcheck disable=SC2086
run_group "integration"        ""                                   $INTEGRATION_EXES
# shellcheck disable=SC2086
run_group "integration-decay1" "dirty_decay_ms:-1,muzzy_decay_ms:-1" $INTEGRATION_EXES
# shellcheck disable=SC2086
run_group "integration-decay2" "dirty_decay_ms:0,muzzy_decay_ms:0"   $INTEGRATION_EXES
# shellcheck disable=SC2086
run_group "stress"             ""                                   $STRESS_EXES

echo "=== CHERI fault check (strace) ==="
echo "CHERI_FAULTS: $FAULTS"
echo "TIMEOUTS: $TIMEOUTS (per-test cap ${PER_TEST_TIMEOUT}s; each counted as 1 fail)"
echo "Aggregated: pass: $PASS/$TOTAL, skip: $SKIP/$TOTAL, fail: $FAIL/$TOTAL"
echo "SKIP: $SKIP (legitimately-skipped tests — excluded from the pass/total gate below)"

# Report pass/total for verify-test.sh's goal metric (failing tests + CHERI faults).
# Established convention (see projects/openssl/test.sh ~line 161, projects/curl/test.sh
# ~79-94): a legitimately-skipped test is NOT a failure and must not count against the
# gate. SKIPs are removed from BOTH the numerator and the denominator, so the goal metric
# is pass/(pass+fail) — i.e. the REAL (runnable) test surface. The full pass/skip/fail
# breakdown stays visible on the Aggregated + SKIP lines above. This is metric arithmetic
# only: no test is disabled, skipped, or weakened here.
GATE_TOTAL=$((PASS + FAIL))
echo "CHERI_PIT_TESTS: $PASS/$GATE_TOTAL"

RC=0
if [ "$FAULTS" -gt 0 ]; then
    echo "ERROR: $FAULTS CHERI fault(s) detected"
    RC=1
fi
if [ "$FAIL" -gt 0 ]; then
    echo "ERROR: $FAIL test(s) failed"
    RC=1
fi
if [ "$TOTAL" -eq 0 ]; then
    echo "ERROR: no tests ran"
    RC=1
fi

echo "=== Tests complete ==="
exit "$RC"
