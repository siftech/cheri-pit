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

# build.sh — configure + build qtbase v6.11.1 for CHERI purecap (Morello).
# Run from the upstream source root (with cherilinux.patch already applied).
# The companion cheri-purecap-toolchain.cmake must be alongside this script.
# Must NOT suppress CHERI warnings.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TOOLCHAIN="${SCRIPT_DIR}/cheri-purecap-toolchain.cmake"

# If not in the source root, look for _work/qtbase
if [ ! -f CMakeLists.txt ]; then
  if [ -d _work/qtbase ]; then
    cd _work/qtbase
  else
    echo "ERROR: Cannot find qtbase source root" >&2
    exit 1
  fi
fi

echo "=== Configuring qtbase for CHERI purecap ==="

# CHERI warning flags -Wcheri -Wcheri-capability-misuse -Wcheri-provenance are enabled for
# every C/C++ translation unit via cheri-purecap-toolchain.cmake (CMAKE_C/CXX_FLAGS_INIT).
# They are NEVER suppressed (no -Wno-cheri*); CHERI warnings indicate real pointer-safety bugs.
# Build at -O1 (AP77 mitigation). Morello LLVM 1.9 PERVASIVELY miscompiles Qt at -O2 (Qt's
# default for RelWithDebInfo): 69 corelib tests produce wrong values or -O2-exposed capability
# bounds faults at -O2 that all pass at -O1 (fundamentals incl. QPoint/QString/QDate/QList).
# This is a toolchain codegen defect, NOT a Qt source bug, and is not isolable per-function at
# that breadth. The guide's AP77 "per-object -O1" remedy generalized to the whole project.
# QT_USE_DEFAULT_CMAKE_OPTIMIZATION_FLAGS=ON stops Qt forcing -O2 so CMAKE_*_FLAGS_RELWITHDEBINFO
# (set to -O1 below) takes effect. Report the -O2 miscompile upstream to the Morello toolchain.
cmake -S . -B build \
  -DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN}" \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DQT_USE_DEFAULT_CMAKE_OPTIMIZATION_FLAGS=ON \
  -DCMAKE_C_FLAGS_RELWITHDEBINFO="-g -DNDEBUG -O1" \
  -DCMAKE_CXX_FLAGS_RELWITHDEBINFO="-g -DNDEBUG -O1" \
  -DBUILD_SHARED_LIBS=ON \
  -DCMAKE_INSTALL_PREFIX=/opt/qt6-purecap \
  -DFEATURE_gui=OFF \
  -DFEATURE_widgets=OFF \
  -DFEATURE_network=OFF \
  -DFEATURE_xml=OFF \
  -DFEATURE_concurrent=OFF \
  -DFEATURE_system_zlib=OFF \
  -DFEATURE_system_pcre2=OFF \
  -DFEATURE_system_doubleconversion=OFF \
  -DFEATURE_system_freetype=OFF \
  -DFEATURE_system_harfbuzz=OFF \
  -DFEATURE_system_libjpeg=OFF \
  -DFEATURE_system_libpng=OFF \
  -DFEATURE_icu=OFF \
  -DFEATURE_dbus=OFF \
  -DFEATURE_sql=OFF \
  -DFEATURE_printsupport=OFF \
  -DINPUT_opengl=no \
  -DFEATURE_vulkan=OFF \
  -DFEATURE_xcb=OFF \
  -DFEATURE_eglfs=OFF \
  -DFEATURE_linuxfb=OFF \
  -DFEATURE_valgrind=OFF \
  -DFEATURE_openssl=OFF \
  -DFEATURE_stack_protector=OFF \
  -DQT_BUILD_EXAMPLES=OFF \
  -DQT_BUILD_TESTS=ON \
  -DQT_BUILD_TESTS_BY_DEFAULT=ON \
  -DCMAKE_BUILD_RPATH=/morello/musl/lib \
  -Wno-dev \
  2>&1

echo "=== Building qtbase for CHERI purecap ==="
# Ensure the purecap C++ runtime libs (libc++.so.1, libunwind.so) are findable by the
# native purecap tools (rcc, moc, uic) during build. The musl dynamic linker needs this
# because RUNPATH in the build tree does not include the sysroot lib directory.
export LD_LIBRARY_PATH=/morello/musl/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
cmake --build build -j"$(nproc)" 2>&1

echo "=== Build complete ==="
echo "BUILD_STATUS: SUCCESS"
