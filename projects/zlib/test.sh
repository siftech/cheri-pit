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

# zlib — Test CHERI purecap build (Morello)
# Run from the project's top-level directory.
set -euo pipefail
LOGFILE="zlib-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Check that binaries exist
for BINARY in example minigzip; do
    if [ ! -f "$BINARY" ]; then
        echo "ERROR: Binary not found at $BINARY — run build.sh first"
        exit 1
    fi
done

echo "=== Testing zlib CHERI purecap build ==="

# Run the standard zlib static test suite:
# 1. minigzip compress/decompress round-trip
# 2. example test program (comprehensive API test)
TMPST=tmpst_$$
echo "--- minigzip round-trip test ---"
echo hello world | ./minigzip | ./minigzip -d

echo "--- example test program ---"
./example "$TMPST"
rm -f "$TMPST"

echo "--- zlib test OK ---"

# MANDATORY: run under strace to catch silent CHERI faults
echo "=== CHERI fault check (strace) ==="
TMPST2=tmpst2_$$
strace -f -e trace=none -e signal=sigsegv ./example "$TMPST2" 2>&1 | tee strace-output.log
STRACE_RC=$?
rm -f "$TMPST2"
CHERI_FAULTS=$(grep -c 'si_code=0x' strace-output.log 2>/dev/null || true)
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    exit 1
fi

# Goal-metric contract for verify-test.sh (see templates/test.sh.tmpl). zlib runs two fixed
# self-checking tests (minigzip round-trip, example) and this script is `set -e`, so reaching
# this line means both passed; a failure exits earlier and verify-test.sh falls back to the
# exit code rather than reading a stale count.
echo "CHERI_PIT_TESTS: 2/2"

echo "=== Tests complete ==="
