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

# libsodium -- Configure + build for CHERI purecap (Morello).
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

echo "=== Configuring libsodium for CHERI purecap ==="

# Guard configure: only run if Makefile does not exist yet (configure is slow).
# If you need to reconfigure, remove Makefile first.
if [ ! -f Makefile ]; then
    ./configure \
        --host=aarch64-linux-musl \
        --disable-shared \
        --enable-static \
        --disable-asm \
        --disable-ssp \
        --disable-pie \
        --with-pthreads \
        ac_cv_sizeof_void_p=16 \
        ac_cv_sizeof_long=8 \
        ac_cv_sizeof_size_t=8 \
        ac_cv_header_execinfo_h=no

    # Libtool passthrough fix: libtool's flag whitelist does not recognise
    # --target=* or -rtlib=*, so it strips them from link commands. Without
    # these flags the linker picks the wrong (non-purecap) builtins library.
    if [ -f libtool ]; then
        sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' libtool
        grep -q -- '--target=\*' libtool || { echo "ERROR: libtool pass-through patch did not apply to libtool" >&2; exit 1; }
    fi
fi

echo "=== Building libsodium for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="src/libsodium/.libs/libsodium.a"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    # For static libraries, verify a test binary if one exists; otherwise
    # report the archive was produced. morello_elf works on ELF objects.
    # Check an object file from the archive for purecap flags.
    # `| head -1` would close the pipe early and, under `set -o pipefail`, make `ar t` die with
    # SIGPIPE (exit 141) — spuriously failing an otherwise-successful build. `sed -n '1p'` consumes
    # all of ar's output (no early close) while still printing only the first entry.
    SAMPLE_OBJ=$(ar t "$BINARY" | sed -n '1p')
    if [ -n "$SAMPLE_OBJ" ]; then
        TMPDIR_OBJ=$(mktemp -d)
        (cd "$TMPDIR_OBJ" && ar x "$OLDPWD/$BINARY" "$SAMPLE_OBJ" && /morello/bin/morello_elf "$SAMPLE_OBJ" ; rm -f "$SAMPLE_OBJ")
        rmdir "$TMPDIR_OBJ" 2>/dev/null || true
    fi
    echo "Static library built: $BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
