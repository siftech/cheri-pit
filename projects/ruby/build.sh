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

# ruby — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
set -euo pipefail

# Change to source tree
SOURCE_ROOT="${SOURCE_ROOT:-_work/ruby}"
if [ -d "$SOURCE_ROOT" ]; then
    cd "$SOURCE_ROOT"
fi
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

# ============================================================================
# Stage 0: Build baseruby from source if not already present
# ============================================================================
# Ruby >= 3.1 is needed as the "baseruby" — a host Ruby used at build time to
# generate encoding tables, id.h, mini_builtin.c via tool/*.rb scripts.
# The Morello SDK / Debian base image ships no Ruby at all.
BASERUBY=/opt/baseruby/bin/ruby

if [ ! -x "$BASERUBY" ]; then
    echo "=== Building baseruby (Ruby 3.1.7) from source ==="
    BASERUBY_VERSION="3.1.7"
    BASERUBY_URL="https://cache.ruby-lang.org/pub/ruby/3.1/ruby-${BASERUBY_VERSION}.tar.gz"
    BASERUBY_BUILD_DIR="/tmp/baseruby-build"

    mkdir -p "$BASERUBY_BUILD_DIR"
    # Remember source root for return
    RUBY_SRC_ROOT="$(pwd)"
    cd "$BASERUBY_BUILD_DIR"

    if [ ! -f "ruby-${BASERUBY_VERSION}.tar.gz" ]; then
        echo "Downloading Ruby ${BASERUBY_VERSION}..."
        curl -fSL -o "ruby-${BASERUBY_VERSION}.tar.gz" "$BASERUBY_URL"
    fi

    if [ ! -d "ruby-${BASERUBY_VERSION}" ]; then
        tar xzf "ruby-${BASERUBY_VERSION}.tar.gz"
    fi

    cd "ruby-${BASERUBY_VERSION}"

    # Build with system (native) compiler — this is a host tool, NOT purecap
    if [ ! -f Makefile ]; then
        ./configure \
            --prefix=/opt/baseruby \
            --disable-install-doc \
            --disable-install-rdoc \
            --disable-install-capi \
            --without-gmp \
            --disable-yjit \
            --disable-rjit
    fi

    make -j"$(nproc)"
    make install

    # Return to source root
    cd "$RUBY_SRC_ROOT"
    # Clean up build dir to save space
    rm -rf "$BASERUBY_BUILD_DIR"

    echo "=== baseruby installed at $BASERUBY ==="
    $BASERUBY --version
fi

# ============================================================================
# Stage 1: CHERI purecap toolchain setup
# ============================================================================
CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# --- VCS / revision.h robustness --------------------------------------------
# Ruby's build embeds the git revision into revision.h via
# tool/file2lastrev.rb, which wraps every git call in `without_gitconfig`
# (it deletes $HOME/$GIT_* and points GIT_CONFIG_GLOBAL at a temp file).
# If the global gitconfig ($HOME/.gitconfig) already contains any
# `safe.directory` entries, vcs.rb populates SAFE_DIRECTORIES and then tries to
# REPLAY them with `git config --global --add ...` while $HOME is unset ->
# `fatal: $HOME not set` (exit 128) -> `.revision.time` (revision.h) fails.
# Point HOME at a clean, isolated dir with no .gitconfig so SAFE_DIRECTORIES is
# empty and vcs.rb takes the NullDevice path; `git rev-parse`/`git log` still
# succeed (source tree owned by the build user) and embed the REAL revision.
export GIT_CONFIG_SYSTEM=/dev/null
RUBY_BUILD_HOME="$(mktemp -d "${TMPDIR:-/tmp}/ruby-build-home.XXXXXX")"
export HOME="$RUBY_BUILD_HOME"

# ============================================================================
# Stage 2: GC tuning environment variables
# ============================================================================
# These delay the first major GC collection past the enc.mk ERB-driven
# bootstrap stage. miniruby allocates heavily during encoding table generation.
# This is unblocking infrastructure — the real fix is deeper GC entry point
# coverage in cheri_rederive_obj (AP53).
export RUBY_GC_HEAP_INIT_SLOTS=500000
export RUBY_GC_HEAP_GROWTH_FACTOR=2.0
export RUBY_GC_MALLOC_LIMIT=134217728
export RUBY_GC_OLDMALLOC_LIMIT=134217728

# ============================================================================
# Stage 3: Generate configure script
# ============================================================================
echo "=== Running autoreconf ==="
if [ ! -f configure ]; then
    ./autogen.sh
fi

# Ruby configure needs config.guess/config.sub. The download path uses
# tool/downloader.rb which requires OpenSSL (unavailable in baseruby).
# Copy system versions instead.
for f in config.guess config.sub; do
    if [ ! -f "tool/$f" ] || [ ! -s "tool/$f" ]; then
        cp "/usr/share/misc/$f" "tool/$f"
        chmod +x "tool/$f"
    fi
done

# ============================================================================
# Stage 4: Configure for CHERI purecap
# ============================================================================
echo "=== Configuring ruby for CHERI purecap ==="

# Autoconf cache overrides for the Morello SDK sysroot.
# On CHERI purecap: sizeof(void*) = 16, sizeof(long) = 8, sizeof(size_t) = 8.
# musl does not provide execinfo.h (no backtrace()).
if [ ! -f Makefile ]; then
    ac_cv_sizeof_void_p=16 \
    ac_cv_sizeof_long=8 \
    ac_cv_sizeof_size_t=8 \
    ac_cv_sizeof_long_long=8 \
    ac_cv_sizeof_int=4 \
    ac_cv_header_execinfo_h=no \
    ./configure \
        --host=aarch64-linux-musl \
        --build="$(uname -m)-linux-gnu" \
        --disable-yjit \
        --disable-zjit \
        --disable-rjit \
        --disable-jit-support \
        --disable-shared \
        --with-static-linked-ext \
        --with-out-ext='openssl,psych,zlib,readline,fiddle,bigdecimal,-test-/*' \
        --without-gmp \
        --with-coroutine=pthread \
        --with-baseruby="$BASERUBY" \
        CC="$CC" \
        CFLAGS="$CFLAGS" \
        LDFLAGS="$LDFLAGS"
fi

# ============================================================================
# Stage 5: Two-stage build — miniruby first, then full ruby
# ============================================================================

# --- Stage 5a: Build miniruby (primary target) ---
echo "=== Building miniruby (Stage 1) ==="
make -j"$(nproc)" miniruby

echo "=== Verifying miniruby ELF ==="
if [ -f miniruby ]; then
    /morello/bin/morello_elf miniruby
    echo "miniruby build SUCCEEDED"
else
    echo "ERROR: miniruby binary not found"
    exit 1
fi

# --- Stage 5b: Build full ruby ---
echo "=== Building full ruby (Stage 2) ==="
# The enc.mk generation step is where the prior 3.5-dev port blocked.
# GC tuning env vars (set above) help miniruby survive the allocation-heavy
# ERB-driven encoding table generation.
make -j"$(nproc)" || {
    echo "WARNING: Full ruby build failed. miniruby is still available."
    echo "Attempting to identify the failure point..."
    # Even if full ruby fails, miniruby is the primary deliverable
    if [ -f miniruby ]; then
        echo "miniruby is available as the primary deliverable"
    fi
    exit 1
}

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binaries — BOTH miniruby and full ruby MUST be purecap ELFs.
echo "=== Build verification ==="
for BINARY in miniruby ruby; do
    if [ ! -f "$BINARY" ]; then
        echo "ERROR: expected purecap binary '$BINARY' not found"
        exit 1
    fi
    echo "--- $BINARY ---"
    /morello/bin/morello_elf "$BINARY"
    if /morello/bin/morello_elf "$BINARY" | grep -q EF_AARCH64_CHERI_PURECAP; then
        echo "OK: $BINARY is EF_AARCH64_CHERI_PURECAP"
    else
        echo "ERROR: $BINARY is NOT a purecap binary (missing EF_AARCH64_CHERI_PURECAP)"
        exit 1
    fi
done

echo "=== Build succeeded: miniruby AND full ruby verified purecap ==="
