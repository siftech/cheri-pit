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

# build-pcre2.sh — Build PCRE2 for CHERI purecap and install into the musl sysroot.
# Reusable across ports (httpd, PHP, nginx, …). Run inside a Dockerfile FROM cheri-linux,
# or interactively in the dev image.
#
# Usage: build-pcre2.sh [VERSION] [PREFIX]
#   VERSION  PCRE2 release (default 10.45)
#   PREFIX   install prefix (default /morello/musl)
set -euo pipefail

VERSION="${1:-10.45}"
PREFIX="${2:-/morello/musl}"
CC=/morello/llvm/bin/clang

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

curl -fsSL "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-${VERSION}/pcre2-${VERSION}.tar.gz" | tar xz
cd "pcre2-${VERSION}"

cmake -B build \
    -DCMAKE_SYSTEM_NAME=Linux \
    -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_C_COMPILER_WORKS=TRUE \
    -DCMAKE_SYSROOT=/morello/musl \
    -DCMAKE_C_FLAGS="-march=morello -mabi=purecap --target=aarch64-linux-musl_purecap -rtlib=compiler-rt -O2 -w" \
    -DCMAKE_EXE_LINKER_FLAGS="-static -fuse-ld=lld -march=morello -mabi=purecap --target=aarch64-linux-musl_purecap -rtlib=compiler-rt --sysroot=/morello/musl" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_STATIC_LIBS=ON \
    -DPCRE2_BUILD_PCRE2GREP=OFF \
    -DPCRE2_BUILD_TESTS=OFF \
    -DPCRE2_SUPPORT_JIT=OFF
cmake --build build -j"$(nproc)"
cmake --install build
echo "PCRE2 ${VERSION} installed to ${PREFIX}"
