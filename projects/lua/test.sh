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

# lua — Test CHERI purecap build (Morello)
# Run from the upstream source root.
set -euo pipefail
LOGFILE="lua-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

BINARY="./lua"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run build.sh first"
    exit 1
fi

echo "=== Testing lua CHERI purecap build ==="

# Smoke test: run a basic Lua script
echo 'print("Hello from CHERI purecap Lua!")' | "$BINARY" -
SMOKE_RC=$?
echo "SMOKE_TEST: $SMOKE_RC"
if [ "$SMOKE_RC" -ne 0 ]; then
    echo "ERROR: Smoke test failed"
    exit 1
fi

# Run the full Lua test suite from testes/ directory
if [ -d "testes" ]; then
    echo "=== Running Lua test suite ==="
    cd testes
    ../"$BINARY" -e "_U=true" all.lua
    TEST_RC=$?
    cd ..
    echo "TEST_SUITE_EXIT: $TEST_RC"
    if [ "$TEST_RC" -ne 0 ]; then
        echo "ERROR: Test suite failed with exit code $TEST_RC"
        exit 1
    fi
else
    echo "WARNING: testes/ directory not found, skipping test suite"
fi

# MANDATORY: run under strace to catch silent CHERI faults
echo "=== CHERI fault check (strace) ==="
echo 'for i=1,100 do io.write(i," ") end; print(); collectgarbage(); print("GC OK")' | strace -f -e trace=none -e signal=sigsegv "$BINARY" - 2>strace-output.log
STRACE_RC=$?
CHERI_FAULTS=$(grep -c 'si_code=0x' strace-output.log 2>/dev/null || true)
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    exit 1
fi

echo "=== Tests complete ==="
