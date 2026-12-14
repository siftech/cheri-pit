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

# curl — Configure + build for CHERI purecap (Morello). COMPREHENSIVE scope.
# Invoked by the Dockerfile from the upstream source root (with cherilinux.patch already applied),
# and usable standalone in the dev image. Must NOT suppress CHERI warnings.
#
# Comprehensive reopen (2026-11-10): the prior HTTP-only hollow build is replaced by a full build
# with OpenSSL TLS + zlib compression ENABLED, the real runtests.pl test harness (BUILD_TESTING),
# and the test server/client bundles (servers + libtests + units) built purecap. nghttp2 (HTTP/2)
# and c-ares (async DNS) stay OFF — no purecap provider exists; those tests auto-skip.
set -euo pipefail

# Support running from workspace root (verify-build.sh) or from source tree (Dockerfile)
if [ ! -f CMakeLists.txt ] && [ -d "_work/curl" ]; then
    cd "_work/curl"
fi
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

# ---------------------------------------------------------------------------
# CHERI purecap toolchain
# ---------------------------------------------------------------------------
CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# ---------------------------------------------------------------------------
# Cross-compile pkg-config hygiene (prevents HOST libs leaking into the purecap link)
# ---------------------------------------------------------------------------
# CMake's FindOpenSSL consults pkg-config for the static dependency list. On this
# host the system openssl.pc (from libssl-dev, built WITH zstd) lives in
# /usr/lib/aarch64-linux-gnu/pkgconfig and lists `-L/usr/lib/aarch64-linux-gnu -lz
# -lzstd -ldl -pthread` as Libs.private. Those HOST paths/libs were being appended
# verbatim to the purecap curl link line, pulling in a non-existent purecap libzstd
# (`ld.lld: error: unable to find library -lzstd`). Restrict pkg-config to the purecap
# sysroot so only purecap .pc files (and their purecap deps) are ever consulted; the
# sysroot has no openssl.pc, so FindOpenSSL falls back to OPENSSL_ROOT_DIR (correct).
export PKG_CONFIG_DIR=
export PKG_CONFIG_LIBDIR=/morello/musl/lib/pkgconfig:/morello/musl/share/pkgconfig
export PKG_CONFIG_SYSROOT_DIR=/morello/musl

# ---------------------------------------------------------------------------
# Dependencies: OpenSSL (libssl.a + libcrypto.a) and zlib (libz.a) must already be
# installed, purecap and STATIC, into the Morello musl sysroot. In the project
# Dockerfile this is done BEFORE build.sh runs via:
#     /opt/cheri-deps/build-dep.sh zlib
#     /opt/cheri-deps/build-dep.sh openssl
# (backed by the committed projects/{zlib,openssl}/ library ports). In the dev image
# they are pre-installed. Hard-check them here and fail loudly if missing — a silent
# fallback to no-TLS/no-zlib is exactly the hollow trap this reopen fixes.
# ---------------------------------------------------------------------------
echo "=== Verifying purecap dependencies in sysroot ==="
for lib in libssl.a libcrypto.a libz.a; do
    if [ ! -f "/morello/musl/lib/$lib" ]; then
        echo "ERROR: Required purecap library $lib not found in /morello/musl/lib/."
        echo "       The Dockerfile must run /opt/cheri-deps/build-dep.sh {openssl,zlib} first."
        exit 1
    fi
    echo "  OK: /morello/musl/lib/$lib"
done
for hdr in openssl/ssl.h zlib.h; do
    if [ ! -f "/morello/musl/include/$hdr" ]; then
        echo "ERROR: Required header $hdr not found in /morello/musl/include/."
        exit 1
    fi
    echo "  OK: /morello/musl/include/$hdr"
done

# ---------------------------------------------------------------------------
# CMake toolchain file for CHERI purecap cross-compilation
# ---------------------------------------------------------------------------
TOOLCHAIN_FILE="cheri-purecap-toolchain.cmake"
cat > "${TOOLCHAIN_FILE}" <<'TCEOF'
# CHERI purecap (Morello) CMake toolchain file
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)

set(CMAKE_C_COMPILER /morello/llvm/bin/clang)
set(CMAKE_C_COMPILER_TARGET aarch64-linux-musl_purecap)

# Skip the compiler test — the Morello clang works but cmake's try_compile
# may fail without the full flag set.
set(CMAKE_C_COMPILER_WORKS TRUE)

set(CMAKE_SYSROOT /morello/musl)

set(CMAKE_C_FLAGS_INIT "-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap -Wcheri -Wcheri-capability-misuse -Wcheri-provenance")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap")

set(CMAKE_FIND_ROOT_PATH /morello/musl)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)

# CHERI purecap type sizes — void* is 16 bytes (128-bit capability)
set(CMAKE_SIZEOF_VOID_P 16)
TCEOF

echo "=== Configuring curl for CHERI purecap (comprehensive: OpenSSL TLS + zlib) ==="

# CMake configure: static build; OpenSSL TLS + zlib ENABLED; all other optional
# backends OFF (no purecap provider). BUILD_TESTING=ON so the real test harness + the
# server/client bundles are available. find_package resolves OpenSSL/ZLIB from the
# sysroot (/morello/musl) via the toolchain file's FIND_ROOT_PATH.
cmake -B build \
  -DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN_FILE}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_STATIC_LIBS=ON \
  -DBUILD_STATIC_CURL=ON \
  -DBUILD_CURL_EXE=ON \
  -DCURL_ENABLE_SSL=ON \
  -DCURL_USE_OPENSSL=ON \
  -DOPENSSL_USE_STATIC_LIBS=ON \
  -DOPENSSL_ROOT_DIR=/morello/musl \
  -DCURL_ZLIB=ON \
  -DZLIB_USE_STATIC_LIBS=ON \
  -DZLIB_ROOT=/morello/musl \
  -DCURL_BROTLI=OFF \
  -DCURL_ZSTD=OFF \
  -DUSE_NGHTTP2=OFF \
  -DUSE_NGHTTP3=OFF \
  -DUSE_NGTCP2=OFF \
  -DENABLE_ARES=OFF \
  -DCURL_USE_LIBPSL=OFF \
  -DCURL_USE_LIBSSH2=OFF \
  -DCURL_USE_LIBSSH=OFF \
  -DCURL_USE_GSASL=OFF \
  -DCURL_USE_GSSAPI=OFF \
  -DCURL_DISABLE_LDAP=ON \
  -DCURL_DISABLE_LDAPS=ON \
  -DENABLE_DEBUG=OFF \
  -DCURL_WERROR=OFF \
  -DBUILD_TESTING=ON \
  -DBUILD_LIBCURL_DOCS=OFF \
  -DENABLE_CURL_MANUAL=OFF \
  -DCURL_CA_BUNDLE=none \
  -DCURL_CA_PATH=none \
  -DCURL_DISABLE_INSTALL=ON

echo "=== Building curl for CHERI purecap ==="
cmake --build build -j"$(nproc)" --verbose

# Build the test harness binaries (purecap): the server bundle (servers), the libtest
# client bundle (libtests), and the unit-test bundle (units). The `tt` aggregate target
# depends on all of them plus curlinfo; building it avoids a hollow test run where unit
# and libtest cases silently skip because their bundle was never built.
echo "=== Building test harness bundles (servers + libtests + units) ==="
cmake --build build --target tt -j"$(nproc)"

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
BINARY="build/src/curl"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
