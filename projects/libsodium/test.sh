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

# libsodium -- Test CHERI purecap build (Morello)
# Run from the project's top-level directory.
set -euo pipefail
LOGFILE="libsodium-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Check that library exists
BINARY="src/libsodium/.libs/libsodium.a"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY -- run projects/libsodium/build.sh first"
    exit 1
fi

echo "=== Testing libsodium CHERI purecap build ==="

# Run the full test suite via make check.
# Test programs are in test/default/ and are built + executed by the autotools harness.
make check

# MANDATORY: run under strace to catch silent CHERI faults
# Pick a representative test binary to strace (the core utils test exercises sodium_malloc)
echo "=== CHERI fault check (strace) ==="
TEST_BIN="test/default/sodium_utils3"
if [ ! -f "$TEST_BIN" ]; then
    # Fall back to any test binary that was built
    TEST_BIN=$(find test/default -maxdepth 1 -type f -executable -not -name "*.sh" -not -name "*.exp" | head -1)
fi

if [ -n "$TEST_BIN" ] && [ -f "$TEST_BIN" ]; then
    # Test binaries must run from test/default/ to find .exp files
    (cd test/default && strace -f -e trace=none -e signal=sigsegv "./$(basename "$TEST_BIN")" 2>&1) | tee strace-output.log
    STRACE_RC=$?
    CHERI_FAULTS=$(grep -c 'si_code=0x' strace-output.log 2>/dev/null || true)
    echo "STRACE_EXIT: $STRACE_RC"
    echo "CHERI_FAULTS: $CHERI_FAULTS"
    if [ "$CHERI_FAULTS" -gt 0 ]; then
        echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
        exit 1
    fi
else
    echo "WARNING: No test binary found for strace check"
fi

echo "=== Tests complete ==="
