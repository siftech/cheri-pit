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

# lz4 — Build for CHERI purecap (Morello): library (static + shared) + CLI + test binaries.
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths are relative to the root.
set -euo pipefail

# CWD-robust: when run by verify-build.sh from the repo root, descend into the scratch
# tree. Inside the Dockerfile we are already at the source root, so this is a no-op.
if [ -d "_work/lz4" ]; then
    cd "_work/lz4"
fi

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC

# lz4 uses a plain recursive GNU Make. CFLAGS/LDFLAGS are passed on the make command
# line for highest priority (lz4 appends user CFLAGS after its own flags via USERCFLAGS).
# -Wno-error keeps every CHERI *warning* VISIBLE (not promoted to a hard error) so the
# build-fixer can see them all in one pass; it is NOT a CHERI suppression. We never add
# any -Wno-cheri* flag. -Wno-unknown-warning-option absorbs GCC-only flags in the Makefile.
CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error -Wno-unknown-warning-option -O2"
LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

MAKEFLAGS_COMMON=(CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS" V=1)

# Clean everything once. tests/clean recurses into programs/ and lib/.
echo "=== Cleaning ==="
make -C tests clean "${MAKEFLAGS_COMMON[@]}" 2>/dev/null || true

echo "=== Building lz4 library (static + shared) for CHERI purecap ==="
make -C lib -j"$(nproc)" "${MAKEFLAGS_COMMON[@]}" \
    BUILD_STATIC=yes \
    BUILD_SHARED=yes

echo "=== Building lz4 CLI (multithreaded) for CHERI purecap ==="
# The programs/ Makefile auto-probes pthread and, on success, adds BOTH
# -DLZ4IO_MULTITHREAD and -pthread (threadpool.c). purecap musl provides pthread, so
# the MT CLI is selected. Confirm the probe result is visible in the log below.
make -C programs -j"$(nproc)" lz4 "${MAKEFLAGS_COMMON[@]}"

echo "=== Building lz4 test binaries for CHERI purecap ==="
# `all` builds: fullbench fuzzer frametest roundTripTest datagen checkFrame decompress-partial.
# decompress-partial-usingDict is a SEPARATE target not covered by `all`; build it explicitly
# so test.sh can exercise the dictionary decode path.
make -C tests -j"$(nproc)" all decompress-partial-usingDict "${MAKEFLAGS_COMMON[@]}"

# Integrity check: no CHERI warning suppression flag reached the compiler.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify EVERY produced ELF is EF_AARCH64_CHERI_PURECAP. A non-purecap ELF means the
# build is broken regardless of exit code.
echo "=== Verifying all produced ELFs are CHERI purecap ==="
ELVES=(
    programs/lz4
    tests/fullbench tests/fuzzer tests/frametest tests/roundTripTest
    tests/datagen tests/checkFrame tests/decompress-partial tests/decompress-partial-usingDict
)
# The real shared object (resolve the versioned file, not the symlinks).
for so in lib/liblz4.so*; do
    [ -f "$so" ] && ELVES+=("$so")
done

FAIL=0
for elf in "${ELVES[@]}"; do
    if [ ! -e "$elf" ]; then
        echo "ERROR: expected ELF not found: $elf"; FAIL=1; continue
    fi
    OUT=$(/morello/bin/morello_elf "$elf" 2>&1 || true)
    if echo "$OUT" | grep -q "EF_AARCH64_CHERI_PURECAP"; then
        echo "PURECAP OK: $elf"
    else
        echo "ERROR: NOT purecap: $elf"; echo "$OUT" | head -5; FAIL=1
    fi
done

# Static archive: verify a representative member (all members share the same toolchain flags).
if [ -f lib/liblz4.a ]; then
    TMPD=$(mktemp -d)
    ( cd "$TMPD" && ar x "$OLDPWD/lib/liblz4.a" lz4.o 2>/dev/null || true )
    if [ -f "$TMPD/lz4.o" ]; then
        if /morello/bin/morello_elf "$TMPD/lz4.o" 2>&1 | grep -q "EF_AARCH64_CHERI_PURECAP"; then
            echo "PURECAP OK: lib/liblz4.a(lz4.o)"
        else
            echo "ERROR: NOT purecap: lib/liblz4.a(lz4.o)"; FAIL=1
        fi
    fi
    rm -rf "$TMPD"
fi

if [ "$FAIL" -ne 0 ]; then
    echo "ERROR: one or more ELFs are not CHERI purecap"
    exit 1
fi

echo "=== Build succeeded — all ELFs verified EF_AARCH64_CHERI_PURECAP ==="
