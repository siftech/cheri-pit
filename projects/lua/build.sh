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

# lua — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC

echo "=== Building lua for CHERI purecap ==="

# Lua uses a plain Makefile with overridable variables.
# Key overrides:
#   CC        — use Morello clang
#   CFLAGS    — full purecap flags + CHERI warnings (replaces makefile's CFLAGS
#               which has -march=native and GCC-specific flags)
#   MYCFLAGS  — platform defines and LUA_DEBUG test infrastructure
#   MYLDFLAGS — purecap linker flags + -Wl,-E for dlopen symbol export
#   MYLIBS    — -ldl (musl stub), no readline
#   AR/RANLIB — use llvm tools from sysroot
#
# The developer makefile hardcodes -march=native and GCC-only warning flags
# in CFLAGS. We override CFLAGS entirely on the command line to avoid conflicts.
# We also override MYCFLAGS to set LUA_USE_LINUX (enables POSIX + dlopen) and
# LUA_USER_H (enables ltests.h/LUA_DEBUG test infrastructure), dropping
# -DLUA_USE_READLINE since we don't need or have readline.

make -j"$(nproc)" all \
    CC="$CC" \
    CFLAGS="-Wall -O2 ${PURECAP_FLAGS} ${CHERI_WARN} -Wno-unknown-warning-option -fno-stack-protector -fno-common" \
    MYCFLAGS='-std=c99 -DLUA_USE_LINUX -DLUA_USER_H="\"ltests.h\""' \
    MYLDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS} -Wl,-E" \
    MYLIBS="-ldl" \
    AR="llvm-ar rc" \
    RANLIB="llvm-ranlib"

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="lua"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
