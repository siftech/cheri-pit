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

# apr — Run the CuTest-based test suite on CHERI purecap (Morello hardware).
# Run from the upstream source root (with cherilinux.patch applied and build completed).
# Must NOT reduce scope, skip tests, or append `|| true`.
# A valid port has ZERO CHERI faults (no SIGPROT si_code 0xa/0xc/0xd).
set -euo pipefail
LOGFILE="apr-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

SRCDIR="$(pwd)"

# Check that test binary exists
TESTBIN="$SRCDIR/test/testall"
if [ ! -f "$TESTBIN" ]; then
    echo "ERROR: Test binary not found at $TESTBIN — run build.sh first"
    exit 1
fi

echo "=== Testing apr CHERI purecap build ==="

# Run the full test suite from the test/ directory (tests expect data/ relative to cwd)
cd "$SRCDIR/test"
LD_LIBRARY_PATH=../.libs ./testall 2>&1
TEST_RC=$?

if [ "$TEST_RC" -ne 0 ]; then
    echo "ERROR: Test suite returned exit code $TEST_RC"
fi

# MANDATORY: run under strace to catch silent CHERI faults
echo ""
echo "=== CHERI fault check (strace) ==="
cd "$SRCDIR/test"
strace -f -e trace=none -e signal=sigsegv env LD_LIBRARY_PATH=../.libs ./testall 2>&1 | tee /tmp/apr-strace-output.log
STRACE_RC=$?
CHERI_FAULTS=$(grep -c 'si_code=0x' /tmp/apr-strace-output.log 2>/dev/null || true)
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    grep 'si_code=0x' /tmp/apr-strace-output.log
    exit 1
fi

echo ""
echo "=== Tests complete ==="
exit $TEST_RC
