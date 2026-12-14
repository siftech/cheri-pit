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

# dtc — Configure + build for CHERI purecap (Morello).
# Invoked by the Dockerfile from the upstream source root (with cherilinux.patch already applied),
# and usable standalone during porting. If run from the monorepo root, cd to _work/dtc/.
set -euo pipefail

# Auto-detect source tree: if _work/dtc/Makefile exists and we're not already there, cd into it.
if [ ! -f Makefile ] && [ -f _work/dtc/Makefile ]; then
    cd _work/dtc
fi

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"

# dtc uses a Make-based build system. CFLAGS is set with '=' in the Makefile,
# so we use EXTRA_CFLAGS to inject purecap flags while preserving the project's
# own warning and optimization settings. CC and LDFLAGS are overridden directly.
# STATIC_BUILD=1 excludes dlopen-based tests (asm_tree_dump, value-labels).
# NO_YAML=1 disables libyaml dependency (not available in purecap sysroot).
# NO_VALGRIND=1 disables valgrind integration (not available).

echo "=== Building dtc for CHERI purecap ==="
make -j"$(nproc)" \
    CC="$CC" \
    EXTRA_CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-unknown-warning-option" \
    AFLAGS="${PURECAP_FLAGS}" \
    LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}" \
    NO_YAML=1 \
    NO_VALGRIND=1 \
    STATIC_BUILD=1 \
    V=1

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger. Requires verbose
# compile output (the default for make without -s).
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binaries
BINARIES="dtc fdtdump fdtget fdtput fdtoverlay"
for BINARY in $BINARIES; do
    if [ -f "$BINARY" ]; then
        echo "=== Verifying $BINARY ==="
        /morello/bin/morello_elf "$BINARY"
    else
        echo "ERROR: Binary not found at $BINARY"
        exit 1
    fi
done

# Also verify libfdt.a was built
if [ -f "libfdt/libfdt.a" ]; then
    echo "=== libfdt/libfdt.a built ==="
else
    echo "ERROR: libfdt/libfdt.a not found"
    exit 1
fi

echo "=== Build succeeded ==="
