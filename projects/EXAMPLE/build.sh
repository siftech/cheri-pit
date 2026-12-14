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

# build.sh — configure + build this project for CHERI purecap.
# Invoked by the Dockerfile from the upstream source root (with cherilinux.patch already applied),
# and usable standalone in the dev image. Must NOT suppress CHERI warnings.
set -euo pipefail

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# --- Replace with the project's real build invocation ---------------------------------------
# Autoconf example:
#   ./configure --host=aarch64-linux-musl
#   make -j"$(nproc)"
# CMake example:
#   cmake -B build -DCMAKE_C_COMPILER="$CC" -DCMAKE_C_COMPILER_WORKS=TRUE \
#         -DCMAKE_C_FLAGS="$CFLAGS" -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS"
#   cmake --build build -j"$(nproc)"
echo "EXAMPLE: replace build.sh with the real build commands for this project." >&2
exit 1
