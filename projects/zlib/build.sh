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

# zlib — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# Use llvm tools from the Morello SDK for static library management
export AR=/morello/llvm/bin/llvm-ar
export RANLIB=/morello/llvm/bin/llvm-ranlib

echo "=== Configuring zlib for CHERI purecap ==="
# zlib uses a custom (non-autoconf) configure script.
# --static: build only the static library (avoids shared lib linking complexity).
# CC, CFLAGS, LDFLAGS are picked up from environment variables.
# The configure script detects clang, appends -fPIC to CFLAGS, and generates
# the Makefile from Makefile.in.
if [ ! -f Makefile ] || ! grep -q 'morello' Makefile 2>/dev/null; then
    ./configure --static
fi

echo "=== Building zlib for CHERI purecap ==="
make -j"$(nproc)" static

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger. Requires verbose
# compile output (the default for make without -s).
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binaries
for BINARY in example minigzip; do
    if [ -f "$BINARY" ]; then
        echo "=== Verifying $BINARY ==="
        /morello/bin/morello_elf "$BINARY"
    else
        echo "ERROR: Binary not found at $BINARY"
        exit 1
    fi
done

# Also verify the static library exists
if [ -f libz.a ]; then
    echo "=== Build succeeded: libz.a, example, minigzip ==="
else
    echo "ERROR: libz.a not found"
    exit 1
fi
