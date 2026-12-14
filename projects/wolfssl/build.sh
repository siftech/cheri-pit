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

# wolfssl -- Configure + build for CHERI purecap (Morello).
# When SOURCE_DIR is set (scratch tree), cd there first; otherwise assume CWD is the source root.
set -euo pipefail
if [ -n "${SOURCE_DIR:-}" ]; then
    cd "$SOURCE_DIR"
fi
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

echo "=== Generating configure (autogen.sh) ==="
if [ ! -f configure ]; then
    bash autogen.sh
fi

echo "=== Configuring wolfssl for CHERI purecap ==="
# Guard configure for idempotency — re-run only if Makefile is absent.
if [ ! -f Makefile ]; then
    ./configure \
        --host=aarch64-linux-musl \
        --enable-all \
        --enable-sp-math-all \
        --disable-fastmath \
        --disable-asm \
        --disable-armasm \
        --enable-shared \
        --enable-static \
        --disable-threadlocal \
        ac_cv_sizeof_void_p=16 \
        ac_cv_sizeof_long=8 \
        ac_cv_sizeof_size_t=8 \
        ac_cv_header_execinfo_h=no

    # Patch libtool to pass --target and -rtlib through to the linker step.
    # Libtool's flag whitelist does not recognize these clang flags, so they get
    # stripped from shared-library link commands, causing the linker to pick the
    # wrong (non-purecap) compiler-rt.
    sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' libtool
    grep -q -- '--target=\*' libtool || { echo "ERROR: libtool pass-through patch did not apply to libtool" >&2; exit 1; }
fi

echo "=== Building wolfssl for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify primary binary — the shared library
BINARY="src/.libs/libwolfssl.so"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded (shared library) ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Shared library not found at $BINARY"
    exit 1
fi

# Also verify test binaries if they were built
for testbin in wolfcrypt/test/testwolfcrypt testsuite/testsuite.test; do
    if [ -f "$testbin" ]; then
        echo "=== Verifying $testbin ==="
        /morello/bin/morello_elf "$testbin"
    fi
done
