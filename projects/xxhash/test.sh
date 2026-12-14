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

# xxhash — Test CHERI purecap build (Morello)
# Run from the project's top-level directory.
set -euo pipefail
LOGFILE="xxhash-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Navigate to source root (scratch tree during port, WORKDIR in Dockerfile)
if [ ! -f "Makefile" ] && [ -d "_work/xxhash" ]; then
    cd _work/xxhash
fi

# Check that binary exists
BINARY="xxhsum"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run projects/xxhash/build.sh first"
    exit 1
fi

echo "=== Testing xxhash CHERI purecap build ==="

# Run the full test suite via make check.
# This builds test_sanity (a standalone sanity test binary) and runs the xxhsum CLI
# through a battery of tests: stdin hashing, multi-file hashing, internal benchmarks,
# all hash algorithm variants (XXH32, XXH64, XXH128, XXH3), and error handling.
# DISPATCH=0 since we are on aarch64, not x86.
CC=/morello/llvm/bin/clang \
CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap -Wcheri -Wcheri-capability-misuse -Wcheri-provenance" \
LDFLAGS="-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap" \
DISPATCH=0 \
make check

# MANDATORY: run under strace to catch silent CHERI faults
echo "=== CHERI fault check (strace) ==="
strace -f -e trace=none -e signal=sigsegv ./xxhsum xxhash.c 2>&1 | tee strace-output.log
STRACE_RC=$?
CHERI_FAULTS=$(grep -c 'si_code=0x' strace-output.log 2>/dev/null || true)
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    exit 1
fi

echo "=== Tests complete ==="
