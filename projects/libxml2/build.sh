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

# libxml2 -- Configure + build for CHERI purecap (Morello).  FULL working port.
#
# Full feature set: shared library (BUILD_SHARED_LIBS=ON) + threads + TLS + zlib + modules
# (dlopen). Exercises the DSO/dlopen (AP54) and TLS (AP84) capability paths the prior hollow
# static port bypassed. zlib is a purecap library dependency (projects/zlib); iconv/pthreads/
# libdl come from musl. ICU/lzma/readline/python stay OFF (no purecap provider).
#
# Run from the upstream source root (the scratch tree during a port; the cloned source inside
# the project Dockerfile at reproduction time). Paths are relative to the source root.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Navigate to source root (scratch tree during port, WORKDIR in Dockerfile)
if [ ! -f "CMakeLists.txt" ] && [ -d "_work/libxml2" ]; then
    cd _work/libxml2
fi

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# Confine pkg-config to the purecap sysroot so a CMake find_package(ZLIB) pkg-config fallback
# cannot splice host .pc libs into the purecap link (porting-guide Build System Tips).
export PKG_CONFIG_LIBDIR=/morello/musl/lib/pkgconfig:/morello/musl/share/pkgconfig
export PKG_CONFIG_SYSROOT_DIR=/morello/musl
export PKG_CONFIG_DIR=

# --- zlib purecap dependency ------------------------------------------------------------------
# zlib is a library port (projects/zlib). In the Dockerfile the generic provider installs it into
# the sysroot (RUN /opt/cheri-deps/build-dep.sh zlib); do it here too if it is not present so the
# build is self-sufficient in the scratch tree.
if [ ! -f /morello/musl/lib/libz.a ]; then
    if [ -x /opt/cheri-deps/build-dep.sh ]; then
        echo "=== Building/installing purecap zlib dependency ==="
        /opt/cheri-deps/build-dep.sh zlib
    else
        echo "ERROR: purecap zlib (/morello/musl/lib/libz.a) missing and no /opt/cheri-deps/build-dep.sh provider." >&2
        echo "       Build projects/zlib for purecap and install it into /morello/musl first." >&2
        exit 1
    fi
fi

# --- CMake toolchain file (self-contained; works in scratch tree and Dockerfile) --------------
TOOLCHAIN_FILE="${TMPDIR:-/tmp}/cheri-purecap-libxml2-toolchain.cmake"
cat > "$TOOLCHAIN_FILE" << 'CMAKE_EOF'
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER /morello/llvm/bin/clang)
set(CMAKE_C_COMPILER_TARGET aarch64-linux-musl_purecap)
set(CMAKE_C_COMPILER_WORKS TRUE)
set(CMAKE_AR /morello/llvm/bin/llvm-ar)
set(CMAKE_RANLIB /morello/llvm/bin/llvm-ranlib)
set(CMAKE_NM /morello/llvm/bin/llvm-nm)
set(CMAKE_STRIP /morello/llvm/bin/llvm-strip)
set(CMAKE_SYSROOT /morello/musl)
set(CHERI_PURECAP_FLAGS "-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap")
set(CHERI_WARN_FLAGS "-Wcheri -Wcheri-capability-misuse -Wcheri-provenance")
# -Wno-error: surface ALL CHERI warnings in one build instead of stopping at the first. Warnings
# are FIXED in source, never suppressed (no -Wno-cheri*); verify-build.sh gates on the count.
set(CMAKE_C_FLAGS_INIT "${CHERI_PURECAP_FLAGS} ${CHERI_WARN_FLAGS} -Wno-error")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld ${CHERI_PURECAP_FLAGS}")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld ${CHERI_PURECAP_FLAGS}")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld ${CHERI_PURECAP_FLAGS}")
# Find purecap libs/headers (zlib) ONLY in the sysroot; never pull host libraries into the link.
set(CMAKE_FIND_ROOT_PATH /morello/musl)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(CMAKE_SIZEOF_VOID_P 16)
CMAKE_EOF

# --- Configure --------------------------------------------------------------------------------
# Full-port options: shared + zlib + threads + TLS + modules ON; core XML features ON (html,
# xpath, xinclude, schemas, schematron, relaxng, catalog, c14n, regexp, valid, reader, writer,
# pattern, push are ON by default). ICU/lzma/readline/python OFF (no purecap provider).
#
# NOTE: LIBXML2_WITH_TLS=ON activates the `_Thread_local xmlGlobalState` aggregate (globals.c),
# which faults at runtime on musl/Morello (AP84 TLS-image +16 shift; AP54 TLSDESC in the DSO).
# The build-fixer gates USE_TLS off under __CHERI_PURE_CAPABILITY__ so the already-present
# pthread_key_t per-thread backend is used. That source change does not affect THIS compile
# (the fault is a runtime one), so configure+build succeed before the fix is applied.
CMAKE_ARGS=(
    -S . -B build
    -DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN_FILE}"
    -DCMAKE_BUILD_TYPE=Release
    -DBUILD_SHARED_LIBS=ON
    -DLIBXML2_WITH_ICONV=ON
    -DLIBXML2_WITH_ZLIB=ON
    -DLIBXML2_WITH_THREADS=ON
    -DLIBXML2_WITH_TLS=ON
    -DLIBXML2_WITH_MODULES=ON
    -DLIBXML2_WITH_ICU=OFF
    -DLIBXML2_WITH_LZMA=OFF
    -DLIBXML2_WITH_PYTHON=OFF
    -DLIBXML2_WITH_READLINE=OFF
    -DLIBXML2_WITH_PROGRAMS=ON
    -DLIBXML2_WITH_TESTS=ON
)

# Idempotency: cmake caches internally, but a stale cache from a DIFFERENT configuration (e.g. the
# prior hollow static build) will not pick up changed *_INIT toolchain flags. Stamp the config and
# wipe build/ only when it changes, so the fix-loop's warm incremental rebuilds stay fast.
CONFIG_STAMP="$(printf '%s ' "${CMAKE_ARGS[@]}" | sha256sum | awk '{print $1}')"
if [ -f build/CMakeCache.txt ] && [ "$(cat build/.cheri-config-stamp 2>/dev/null || true)" != "$CONFIG_STAMP" ]; then
    echo "=== Config changed since last cmake run — wiping build/ for a clean configure ==="
    rm -rf build
fi

echo "=== Configuring libxml2 (full purecap feature set) ==="
cmake "${CMAKE_ARGS[@]}"
mkdir -p build
echo "$CONFIG_STAMP" > build/.cheri-config-stamp

echo "=== Building libxml2 for CHERI purecap ==="
# --verbose so build.log carries the compiler invocation lines (the -Wno-cheri integrity check
# below and verify-build.sh both read the log).
cmake --build build -j"$(nproc)" --verbose

# --- Build the testModule plugin (CMake does not build testdso; autotools does via testdso.la) --
# testModule dlopen()s ./.libs/testdso<ext> relative to its CWD. Compile testdso.c as a purecap
# shared module into build/.libs so `testModule` (run from build/) exercises the real dlopen path.
echo "=== Building testdso purecap plugin for testModule ==="
mkdir -p build/.libs
/morello/llvm/bin/clang ${CFLAGS} -fPIC -shared \
    -I include -I build \
    testdso.c -o build/.libs/testdso.so ${LDFLAGS}
/morello/bin/morello_elf build/.libs/testdso.so | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: testdso.so is purecap"

# Integrity check: scan the build log's compiler invocation lines only for a CHERI-warning
# suppression flag. Cannot self-match (this grep source line has no compiler driver at the start).
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# --- Verify the primary binary is purecap -----------------------------------------------------
BINARY="build/xmllint"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
