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

# wolfssl -- Test CHERI purecap build (Morello)
# Run from the project's top-level (source) directory.
set -uo pipefail
LOGFILE="wolfssl-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Check that the shared library exists
BINARY="src/.libs/libwolfssl.so"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Shared library not found at $BINARY -- run build.sh first"
    exit 1
fi

echo "=== Testing wolfssl CHERI purecap build ==="

# ---------------------------------------------------------------------------
# 1. Functional gate: the full Automake test suite (make check).
#    This runs wolfcrypt/test/testwolfcrypt, testsuite/testsuite.test,
#    tests/unit.test, and ~22 scripts/*.test harnesses. A hard crash on any of
#    them shows up here as an Automake FAIL.
# ---------------------------------------------------------------------------
MAKE_CHECK_LOG="make-check.log"
make check 2>&1 | tee "$MAKE_CHECK_LOG"
MAKE_CHECK_RC=${PIPESTATUS[0]}

# Emit machine-readable pass/total from the Automake test-suite summary.
# Automake prints lines like "# TOTAL: 21", "# PASS: 15", "# SKIP: 5", "# FAIL: 1".
TOTAL=$(grep -E '^# TOTAL:' "$MAKE_CHECK_LOG" | tail -1 | grep -oE '[0-9]+' | tail -1 || true)
PASS=$(grep -E '^# PASS:'  "$MAKE_CHECK_LOG" | tail -1 | grep -oE '[0-9]+' | tail -1 || true)
SKIP=$(grep -E '^# SKIP:'  "$MAKE_CHECK_LOG" | tail -1 | grep -oE '[0-9]+' | tail -1 || true)
if [ -n "${TOTAL:-}" ] && [ -n "${PASS:-}" ]; then
    # SKIPped targets (network/interop) count as non-failing: passing = PASS + SKIP.
    PASSING=$(( PASS + ${SKIP:-0} ))
    echo "CHERI_PIT_TESTS: ${PASSING}/${TOTAL}"
else
    echo "CHERI_PIT_TESTS: unknown"
fi

# ---------------------------------------------------------------------------
# 2. HARDENED CHERI fault gate (strace).
#    wolfSSL is a TLS library: the capability-bearing socket/handshake paths
#    live in testsuite/testsuite.test (internal TLS client+server over loopback)
#    and tests/unit.test (API unit tests incl. client/server threads), NOT only
#    in wolfcrypt/test/testwolfcrypt (crypto KATs). make check runs all three but
#    does NOT strace them, so a SILENT capability fault (tag-clear / masked-child)
#    on the TLS paths could pass unseen behind Automake's exit code. We strace all
#    three here.
#
#    Fault matcher mirrors the tool's smoke-check.sh EXACTLY: this Morello-Linux
#    strace renders CHERITAG symbolically as SEGV_CPERR, so a hex-only
#    'si_code=0x' grep is blind to it. strace -f follows forked children so a
#    masked-child fault is caught.
# ---------------------------------------------------------------------------
echo "=== Hardened CHERI fault check (strace -f, all TLS/crypto binaries) ==="
FAULT_RE='SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN'
TOTAL_FAULTS=0
for BIN in wolfcrypt/test/testwolfcrypt testsuite/testsuite.test tests/unit.test; do
    if [ ! -f "$BIN" ]; then
        echo "ERROR: expected test binary $BIN not found -- run build.sh / make check first"
        exit 1
    fi
    STRACE_LOG="strace-$(basename "$BIN").log"
    echo "--- strace $BIN (from source root) ---"
    # Each binary runs from the source root so its ./certs/ relative paths resolve.
    strace -f -e trace=none -e signal=sigsegv,sigbus "./$BIN" > "$STRACE_LOG" 2>&1
    BIN_RC=$?
    N=$(grep -cE "$FAULT_RE" "$STRACE_LOG" 2>/dev/null || true)
    N=${N:-0}
    echo "STRACE_EXIT[$BIN]: $BIN_RC   CHERI_FAULTS[$BIN]: $N"
    if [ "$N" -gt 0 ]; then
        echo "--- CHERI fault lines in $STRACE_LOG ---"
        grep -E "$FAULT_RE" "$STRACE_LOG" | head -5
    fi
    TOTAL_FAULTS=$(( TOTAL_FAULTS + N ))
done
echo "CHERI_FAULTS: $TOTAL_FAULTS"

# ---------------------------------------------------------------------------
# 3. Verdict. Fail on ANY CHERI fault across the three binaries AND on ANY
#    make check FAIL. Neither condition is weakened.
# ---------------------------------------------------------------------------
if [ "$TOTAL_FAULTS" -gt 0 ]; then
    echo "ERROR: $TOTAL_FAULTS CHERI fault(s) detected across testwolfcrypt/testsuite/unit"
    exit 1
fi

if [ "$MAKE_CHECK_RC" -ne 0 ]; then
    echo "ERROR: make check reported failures (rc=$MAKE_CHECK_RC)"
    exit "$MAKE_CHECK_RC"
fi

echo "=== Tests complete ==="
