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

# micropython -- Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC

# MicroPython's unix port uses its own Makefile rather than autoconf/cmake.
# We pass CHERI flags via CFLAGS_EXTRA and LDFLAGS_EXTRA to avoid overriding
# the project's own -Wall -Werror -Wextra flags in CFLAGS.
# We also need to turn off -Werror so we can see all CHERI warnings at once
# without the build stopping on the first one.

echo "=== Initializing required submodules ==="
# micropython-lib is needed for frozen manifest
git submodule update --init lib/micropython-lib 2>/dev/null || true

echo "=== Building mpy-cross (host tool) ==="
# mpy-cross runs on the host, not on CHERI -- build it with the system compiler.
# It is needed for frozen modules.
if [ ! -f mpy-cross/build/mpy-cross ]; then
    make -C mpy-cross -j"$(nproc)" CC=cc 2>&1 | tail -5
fi

echo "=== Building micropython for CHERI purecap ==="
# Build the unix port with REPR_A (default tagged-pointer representation),
# double-precision floats, and CHERI-safe NLR (setjmp fallback).
#
# Key configuration choices:
#   - REPR_A: mp_obj_t is void* (16-byte capability on CHERI). Small ints
#     and qstrs use low-bit tagging, which works on CHERI because those
#     values are never dereferenced. REPR_D was rejected because its
#     mp_rom_obj_t union is 32 bytes on CHERI (vs 8 for mp_obj_t=uint64_t),
#     breaking ROM map iteration, and DDC is NULL on musl purecap so
#     integer-to-pointer reconstruction is impossible.
#   - MICROPY_NLR_SETJMP=1: safe fallback until nlraarch64.c is patched for c-regs
#   - MICROPY_GCREGS_SETJMP=1: GC register capture via setjmp (safe for capabilities)
#   - MICROPY_PY_FFI=0: disabled initially (libffi needs its own purecap port first)
#   - MICROPY_PY_SSL=0: disabled initially (mbedtls needs its own purecap port first)
#   - MICROPY_PY_BTREE=0: berkeley-db requires sys/cdefs.h missing from musl sysroot
#   - MICROPY_PY_THREAD=1: threading enabled (standard variant default)
#   - MICROPY_VFS_FAT=0, MICROPY_VFS_LFS1=0, MICROPY_VFS_LFS2=0: disable for initial
#     build; these filesystem modules are not critical for the unix port
#
# GC block size: Default is 4 * MP_BYTES_PER_OBJ_WORD. With REPR_A on CHERI,
# mp_uint_t=uintptr_t so MP_BYTES_PER_OBJ_WORD=16, giving
# MICROPY_BYTES_PER_GC_BLOCK=64. The GC scans blocks at sizeof(void*) stride
# (16 bytes), and blocks are aligned to 64 bytes, well above the 16-byte
# CHERI alignment requirement.

# Clean previous build artifacts if any
rm -rf ports/unix/build-standard

make -C ports/unix -j"$(nproc)" \
    CC="${CC}" \
    CFLAGS_EXTRA="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error -Wno-unknown-warning-option -DMICROPY_NLR_SETJMP=1 -DMICROPY_GCREGS_SETJMP=1 -DMICROPY_FLOAT_IMPL=MICROPY_FLOAT_IMPL_DOUBLE" \
    LDFLAGS_EXTRA="-fuse-ld=lld ${PURECAP_FLAGS}" \
    MICROPY_PY_FFI=0 \
    MICROPY_PY_SSL=0 \
    MICROPY_PY_BTREE=0 \
    MICROPY_PY_THREAD=1 \
    MICROPY_PY_THREAD_GIL=0 \
    MICROPY_USE_READLINE=1 \
    MICROPY_STANDALONE=0 \
    MICROPY_VFS_FAT=0 \
    MICROPY_VFS_LFS1=0 \
    MICROPY_VFS_LFS2=0 \
    MICROPY_ROM_TEXT_COMPRESSION=0 \
    V=1

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="ports/unix/build-standard/micropython"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
