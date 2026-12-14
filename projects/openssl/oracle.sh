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
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#

# openssl — NATIVE (non-purecap) same-ref test ORACLE.
#
# Purpose: classify every non-passing recipe in the purecap run as CHERI-caused vs
# pre-existing. It builds the SAME pinned ref with the SAME functional scope through the
# IDENTICAL test harness, but WITHOUT the purecap ABI, then emits the set of recipes that
# fail even natively (oracle-fails.txt). Those are environment/libc artifacts, NOT CHERI
# regressions — the test-fixer copies them into ORACLE_PREEXISTING in test.sh.
#
# This is a Phase-5 DEV-TREE companion; it is NOT run inside the shipped Docker image.
#
# Toolchain selection (override via env):
#   To correctly reproduce musl-specific failures (e.g. 02-test_errstr.t: musl strerror()
#   strings differ from glibc), the oracle must hold EVERYTHING constant except the purecap
#   ABI — i.e. same compiler + same musl libc, non-purecap. Set NATIVE_* to a non-purecap
#   aarch64 musl toolchain on the host. If only a glibc host toolchain is available, musl-
#   specific failures will NOT reproduce here; classify those by inspection + the libc
#   difference and note it. The test-fixer confirms the exact host toolchain.
set -euo pipefail

PINNED_REF="fe686e15d84334b284f883118ed92f64b409b3aa"   # openssl-3.6.2
UPSTREAM="${UPSTREAM:-https://github.com/openssl/openssl.git}"
ORACLE_DIR="${ORACLE_DIR:-/tmp/openssl-oracle}"
OUT="${OUT:-$(pwd)/oracle-fails.txt}"

NATIVE_CC="${NATIVE_CC:-/morello/llvm/bin/clang}"
# Non-purecap target/ABI. Default: Morello clang, plain aarch64 musl (no -mabi=purecap,
# no -march=morello). Provide NATIVE_SYSROOT for a non-purecap musl sysroot if present.
NATIVE_TARGET="${NATIVE_TARGET:---target=aarch64-linux-musl}"
NATIVE_SYSROOT="${NATIVE_SYSROOT:-}"
NATIVE_CFLAGS="${NATIVE_CFLAGS:-${NATIVE_TARGET} ${NATIVE_SYSROOT:+--sysroot=${NATIVE_SYSROOT}}}"
NATIVE_LDFLAGS="${NATIVE_LDFLAGS:-${NATIVE_TARGET} ${NATIVE_SYSROOT:+--sysroot=${NATIVE_SYSROOT}} -fuse-ld=lld}"

echo "=== Native oracle: cloning $UPSTREAM @ $PINNED_REF into $ORACLE_DIR ==="
if [ ! -d "$ORACLE_DIR/.git" ]; then
    git clone "$UPSTREAM" "$ORACLE_DIR"
fi
git -C "$ORACLE_DIR" fetch --depth 1 origin "$PINNED_REF" 2>/dev/null || true
git -C "$ORACLE_DIR" checkout -f "$PINNED_REF"

cd "$ORACLE_DIR"

echo "=== Native oracle: configure (same scope, NON-purecap) ==="
# Same functional scope as the purecap build; the CHERI source patches are guarded by
# __CHERI_PURE_CAPABILITY__ so they are inert natively — upstream behavior is preserved.
if [ ! -f Makefile ]; then
    perl Configure linux-aarch64 \
        no-asm enable-ktls \
        no-zlib no-brotli no-zstd \
        CC="$NATIVE_CC" \
        CFLAGS="$NATIVE_CFLAGS" \
        LDFLAGS="$NATIVE_LDFLAGS"
fi

echo "=== Native oracle: build ==="
make -j"$(nproc)"

echo "=== Native oracle: run identical harness (HARNESS_JOBS=1) ==="
HARNESS_JOBS=1 make test 2>&1 | tee oracle-harness.log || true

echo "=== Native oracle: extracting pre-existing failing recipes ==="
CLEAN="$(sed -r 's/\x1b\[[0-9;]*m//g' oracle-harness.log)"
printf '%s\n' "$CLEAN" \
  | grep -oE '[0-9A-Za-z_./-]+\.t' | sort -u \
  | while read -r r; do
        b="$(basename "$r")"
        printf '%s\n' "$CLEAN" | grep -qE "(^|[[:space:]/])$b .*Failed: [1-9]" && echo "$b"
    done | sort -u > "$OUT"

echo "=== Oracle pre-existing (native) failing recipes -> $OUT ==="
cat "$OUT" || true
echo "=== Copy these (each justified) into ORACLE_PREEXISTING in projects/openssl/test.sh ==="
