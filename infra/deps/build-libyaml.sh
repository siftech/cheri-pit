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

# build-libyaml.sh — Build libyaml for CHERI purecap and install into the musl sysroot.
# Reusable across ports (e.g. dtc YAML tests). Run inside a Dockerfile FROM cheri-linux,
# or interactively in the dev image.
#
# Usage: build-libyaml.sh [VERSION] [PREFIX]
#   VERSION  libyaml release (default 0.2.5)
#   PREFIX   install prefix (default /morello/musl)
set -euo pipefail

VERSION="${1:-0.2.5}"
PREFIX="${2:-/morello/musl}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

curl -fsSL "https://github.com/yaml/libyaml/releases/download/${VERSION}/yaml-${VERSION}.tar.gz" | tar xz
cd "yaml-${VERSION}"

CC="/morello/llvm/bin/clang" \
CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl --target=aarch64-linux-musl_purecap -rtlib=compiler-rt -Xclang -cheri-bounds=subobject-safe -O2 -w" \
LDFLAGS="-static -fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl --target=aarch64-linux-musl_purecap -rtlib=compiler-rt" \
    ./configure --prefix="$PREFIX" --host=aarch64-linux-musl --disable-shared --enable-static
make -j"$(nproc)"
make install
echo "libyaml ${VERSION} installed to ${PREFIX}"
