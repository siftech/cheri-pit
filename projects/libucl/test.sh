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

# libucl — Test CHERI purecap build (Morello)
# Run from the project's top-level directory.
set -euo pipefail
LOGFILE="libucl-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Check that binary exists
BINARY="build-cheri/tests/test_basic"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run projects/libucl/build.sh first"
    exit 1
fi

echo "=== Testing libucl CHERI purecap build ==="

# Run the CTest suite from the build directory
cd build-cheri
ctest --output-on-failure
CTEST_RC=$?
cd ..

echo "=== CTest exit code: $CTEST_RC ==="

# MANDATORY: run under strace to catch silent CHERI faults
echo "=== CHERI fault check (strace) ==="
strace -f -e trace=none -e signal=sigsegv ./build-cheri/tests/test_generate build-cheri/tests/strace_generate.out 2>&1 | tee strace-output.log
STRACE_RC=$?
CHERI_FAULTS=$(grep -c 'si_code=0x' strace-output.log 2>/dev/null || true)
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    exit 1
fi

echo "=== Tests complete ==="
exit $CTEST_RC
