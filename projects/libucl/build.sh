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

# libucl — Configure + build for CHERI purecap (Morello).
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

echo "=== Configuring libucl for CHERI purecap ==="

# Use CMake toolchain file if it exists at the repo root (from cheri-pit workspace),
# otherwise pass flags directly via environment variables.
TOOLCHAIN_FILE=""
if [ -f /workspace/cheri-purecap-toolchain.cmake ]; then
    TOOLCHAIN_FILE="-DCMAKE_TOOLCHAIN_FILE=/workspace/cheri-purecap-toolchain.cmake"
fi

cmake -B build-cheri \
    ${TOOLCHAIN_FILE} \
    -DCMAKE_C_COMPILER=/morello/llvm/bin/clang \
    -DCMAKE_C_FLAGS="${PURECAP_FLAGS} ${CHERI_WARN}" \
    -DCMAKE_EXE_LINKER_FLAGS="-fuse-ld=lld ${PURECAP_FLAGS}" \
    -DCMAKE_SHARED_LINKER_FLAGS="-fuse-ld=lld ${PURECAP_FLAGS}" \
    -DENABLE_URL_INCLUDE=OFF \
    -DENABLE_URL_SIGN=OFF \
    -DENABLE_LUA=OFF \
    -DENABLE_UTILS=OFF \
    -DBUILD_SHARED_LIBS=OFF

echo "=== Building libucl for CHERI purecap ==="
cmake --build build-cheri -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="build-cheri/tests/test_basic"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
