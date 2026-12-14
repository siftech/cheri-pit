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

# dtc — Test CHERI purecap build (Morello)
# Invoked by the Dockerfile from the upstream source root, or from the monorepo root during porting.
set -euo pipefail

# Auto-detect source tree: if _work/dtc/Makefile exists and we're not already there, cd into it.
if [ ! -f Makefile ] && [ -f _work/dtc/Makefile ]; then
    cd _work/dtc
fi

LOGFILE="dtc-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Check that binaries exist
BINARIES="dtc fdtdump fdtget fdtput fdtoverlay"
for BINARY in $BINARIES; do
    if [ ! -f "$BINARY" ]; then
        echo "ERROR: Binary not found at $BINARY — run projects/dtc/build.sh first"
        exit 1
    fi
done

echo "=== Testing dtc CHERI purecap build ==="

# Run the full test suite via make check.
# STATIC_BUILD=1 tells the Makefile to exclude dlopen-based tests (asm_tree_dump,
# value-labels) since we build statically.
# NO_YAML=1 and NO_VALGRIND=1 match the build configuration.
# NO_PYTHON=1 disables pylibfdt tests (Python bindings not built for purecap).
# The test harness in tests/run_tests.sh already guards asm_tree_dump and
# value-labels with `if [ -x ./asm_tree_dump ]` / `if [ -x ./value-labels ]`,
# so they are skipped gracefully when not built.
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
make check \
    CC=/morello/llvm/bin/clang \
    EXTRA_CFLAGS="${PURECAP_FLAGS} -Wcheri -Wcheri-capability-misuse -Wcheri-provenance -Wno-unknown-warning-option" \
    AFLAGS="${PURECAP_FLAGS}" \
    LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}" \
    NO_YAML=1 \
    NO_VALGRIND=1 \
    STATIC_BUILD=1 \
    NO_PYTHON=1 \
    V=1

# MANDATORY: run under strace to catch silent CHERI faults
echo "=== CHERI fault check (strace) ==="
strace -f -e trace=none -e signal=sigsegv ./dtc -I dts -O dtb -o /dev/null tests/test_tree1.dts 2>&1 | tee strace-output.log
STRACE_RC=$?
CHERI_FAULTS=$(grep -c 'si_code=0x' strace-output.log 2>/dev/null || true)
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    exit 1
fi

echo "=== Tests complete ==="
