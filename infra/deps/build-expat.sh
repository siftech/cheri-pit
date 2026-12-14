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

# build-expat.sh — Build expat for CHERI purecap and install into the musl sysroot.
# Reusable across ports (APR/httpd). Applies a CHERI alignment fix (EXPAT_MALLOC_ALIGNMENT
# must be 16 under purecap, not sizeof(long long)). Run inside a Dockerfile FROM cheri-linux,
# or interactively in the dev image.
#
# Usage: build-expat.sh [VERSION_TAG] [PREFIX]
#   VERSION_TAG  expat release tag (default R_2_7_4 -> 2.7.4)
#   PREFIX       install prefix (default /morello/musl)
set -euo pipefail

VERSION_TAG="${1:-R_2_7_4}"
VERSION="${VERSION_TAG#R_}"; VERSION="${VERSION//_/.}"
PREFIX="${2:-/morello/musl}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

curl -fsSL "https://github.com/libexpat/libexpat/releases/download/${VERSION_TAG}/expat-${VERSION}.tar.gz" | tar xz
cd "expat-${VERSION}"

# CHERI alignment fix: EXPAT_MALLOC_ALIGNMENT must be 16 under purecap.
python3 - <<'PY'
from pathlib import Path
path = Path('expat/lib/internal.h')
text = path.read_text()
old = '#define EXPAT_MALLOC_ALIGNMENT sizeof(long long) // largest parser (sub)member'
new = ('#if defined(__CHERI_PURE_CAPABILITY__)\n'
       '#define EXPAT_MALLOC_ALIGNMENT 16\n'
       '#else\n'
       '#define EXPAT_MALLOC_ALIGNMENT sizeof(long long) // largest parser (sub)member\n'
       '#endif')
if old not in text:
    raise SystemExit('expected Expat alignment definition not found')
path.write_text(text.replace(old, new, 1))
PY

CC="/morello/llvm/bin/clang" \
CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl --target=aarch64-linux-musl_purecap -rtlib=compiler-rt -O2 -w" \
LDFLAGS="-static -fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl --target=aarch64-linux-musl_purecap -rtlib=compiler-rt" \
    ./configure --prefix="$PREFIX" --host=aarch64-linux-musl --disable-shared --enable-static
make -j"$(nproc)"
make install
echo "expat ${VERSION} installed to ${PREFIX}"
