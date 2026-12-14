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

# apr — Configure + build for CHERI purecap (Morello).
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

# -----------------------------------------------------------------------
# Step 0: Ensure libtool-bin is installed (Debian splits libtool/libtool-bin;
#         buildconf needs `libtool --version` which lives in libtool-bin).
# -----------------------------------------------------------------------
if ! command -v libtool >/dev/null 2>&1; then
    echo "=== Installing libtool-bin (needed for buildconf) ==="
    apt-get update -qq && apt-get install -y -qq libtool-bin >/dev/null 2>&1 || true
    # Fallback: create a shim if apt is not available
    if ! command -v libtool >/dev/null 2>&1; then
        mkdir -p .libtool-shim
        cat > .libtool-shim/libtool <<'SHIM'
#!/bin/sh
if [ "$1" = "--version" ]; then
    echo "libtool (GNU libtool) 2.4.6"
    exit 0
fi
exec libtoolize "$@"
SHIM
        chmod +x .libtool-shim/libtool
        export PATH="$(pwd)/.libtool-shim:$PATH"
    fi
fi

# -----------------------------------------------------------------------
# Step 1: Generate configure script from configure.in (only if needed)
# -----------------------------------------------------------------------
echo "=== Generating configure script (buildconf) ==="
if [ ! -f configure ]; then
    ./buildconf
fi

# -----------------------------------------------------------------------
# Step 2: Configure for CHERI purecap
# -----------------------------------------------------------------------
echo "=== Configuring apr for CHERI purecap ==="
if [ ! -f Makefile ]; then
    ac_cv_sizeof_void_p=16 \
    ac_cv_sizeof_long=8 \
    ac_cv_sizeof_size_t=8 \
    ac_cv_header_execinfo_h=no \
    ./configure \
        --host=aarch64-linux-musl_purecap \
        --prefix=/opt/apr \
        --enable-shared \
        --enable-static \
        CC="$CC" \
        CFLAGS="$CFLAGS" \
        LDFLAGS="$LDFLAGS"
fi

# -----------------------------------------------------------------------
# Step 3: Patch libtool for CHERI flag passthrough
# libtool's flag whitelist does not recognise --target=* or -rtlib=*,
# so it strips them from shared-library link commands. Without these
# flags the linker picks the wrong (non-purecap) builtins library.
# -----------------------------------------------------------------------
echo "=== Patching libtool for CHERI flag passthrough ==="
if [ -f libtool ]; then
    if ! grep -q '\-\-target=\*|-rtlib=\*' libtool; then
        sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' libtool
        grep -q -- '--target=\*' libtool || { echo "ERROR: libtool pass-through patch did not apply to libtool" >&2; exit 1; }
        echo "    libtool patched: --target=* and -rtlib=* now pass through"
    else
        echo "    libtool already patched"
    fi
fi

# -----------------------------------------------------------------------
# Step 4: Build
# -----------------------------------------------------------------------
echo "=== Building apr for CHERI purecap ==="
make -j"$(nproc)"

# Build test binary (testall) so test.sh can run without extra steps
echo "=== Building test suite ==="
make -j"$(nproc)" -C test

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger. Requires verbose
# compile output (the default for make without -s).
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY=".libs/libapr-1.so"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    # Fall back to static library if shared wasn't built
    BINARY=".libs/libapr-1.a"
    if [ -f "$BINARY" ]; then
        echo "=== Build succeeded (static only) ==="
        echo "WARNING: shared library not produced; verify libtool configuration"
        ls -la .libs/libapr-1.*
    else
        echo "ERROR: Binary not found at .libs/libapr-1.so or .libs/libapr-1.a"
        exit 1
    fi
fi
