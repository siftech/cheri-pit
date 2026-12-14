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

# freertos -- Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
#
# Builds TWO purecap binaries from the Posix_GCC Makefile:
#   1. posix_demo     -- the full 26-check/3-cycle demo (test.sh gate 1, direct fatal-signal gate)
#   2. freertos_smoke -- a dedicated, tracer-survivable purecap smoke that exercises the AMP
#                        capability side-table round-trip + capability-bearing kernel paths and
#                        exits 0 (test.sh gate 2 + plan.json smoke_command; strace fault gate).
# The full signal-driven demo cannot run under `strace -f` (ptrace stops on every SIGALRM tick /
# SIGUSR1 context switch and the POSIX port deadlocks), so the strace CHERI-fault gate runs the
# short freertos_smoke binary instead -- see test.sh and port-notes for the full rationale.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC

# FreeRTOS Posix_GCC Makefile uses := for CFLAGS/LDFLAGS, so we override on
# the make command line (command-line overrides always win over := in GNU Make).
# We keep -ggdb3 for debug info and add -Wno-error so all warnings are visible
# without aborting. -Wno-unknown-warning-option silences GCC-specific flags.
# -pthread is needed for the POSIX port.
CFLAGS="-ggdb3 ${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error -Wno-unknown-warning-option"
LDFLAGS="-ggdb3 -pthread -fuse-ld=lld ${PURECAP_FLAGS}"

echo "=== Building FreeRTOS Posix_GCC demo for CHERI purecap ==="
echo "CC=${CC}"
echo "CFLAGS=${CFLAGS}"
echo "LDFLAGS=${LDFLAGS}"

# Build BOTH the full demo (default target) and the dedicated smoke target with NO_TRACING=1
# (skip FreeRTOS-Plus-Trace sources -- user decision). The Makefile lives at
# FreeRTOS/Demo/Posix_GCC/Makefile; we invoke make -C from the source root.
#   posix_demo output:     FreeRTOS/Demo/Posix_GCC/build/posix_demo
#   freertos_smoke output: FreeRTOS/Demo/Posix_GCC/build/freertos_smoke
make -C FreeRTOS/Demo/Posix_GCC \
    CC="${CC}" \
    CFLAGS="${CFLAGS}" \
    LDFLAGS="${LDFLAGS}" \
    NO_TRACING=1 \
    -j"$(nproc)" \
    posix_demo freertos_smoke

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger. Requires verbose
# compile output (the default for make without -s).
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify BOTH binaries are purecap ELFs.
rc=0
for BINARY in \
    "FreeRTOS/Demo/Posix_GCC/build/posix_demo" \
    "FreeRTOS/Demo/Posix_GCC/build/freertos_smoke"; do
    if [ -f "$BINARY" ]; then
        echo "=== Built: $BINARY ==="
        /morello/bin/morello_elf "$BINARY"
    else
        echo "ERROR: Binary not found at $BINARY"
        rc=1
    fi
done
[ "$rc" -eq 0 ] || exit 1
echo "=== Build succeeded (posix_demo + freertos_smoke) ==="
