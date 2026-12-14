#!/usr/bin/env bash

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

# cfs (NASA cFS) — Configure + build for CHERI purecap (Morello), NATIVE.
# Two-stage CMake superbuild:
#   Stage 1 (this cmake) uses the HOST compiler (/usr/bin/cc) for code-generation
#           tools (elf2cfetbl, tblCRCTool, ...).
#   Stage 2 (spawned per-target sub-build) uses sample_defs/toolchain-morello-purecap.cmake
#           (selected by cpu1_SYSTEM=morello-purecap) to produce PURECAP binaries that run
#           natively on this Morello host.
#
# Run from the upstream source root (scratch tree during a port; the cloned source inside
# the project Dockerfile at reproduction time). Accepts the source root as $1 (defaults to $PWD).
set -euo pipefail

SRCDIR="${1:-$(pwd)}"
BUILDDIR="${SRCDIR}/build-morello-purecap"
LOGFILE="${SRCDIR}/build.log"
exec > >(tee -a "$LOGFILE") 2>&1

cd "$SRCDIR"

# NOTE: do NOT run `git submodule update --init --recursive --force` here.
# Submodules are already initialized before this script runs (the Dockerfile clones
# with `git submodule update --init --recursive` BEFORE apply-patch.sh; the scratch
# tree is initialized by the port setup). Re-running `--force` here would reset every
# submodule working tree back to its recorded (UPSTREAM, un-patched) gitlink SHA —
# silently discarding the cherilinux.patch that apply-patch.sh applied to osal/cfe/psp/
# apps just moments earlier — and the purecap build would then fail on unpatched source
# (e.g. os-impl-tasks.c). The patched working trees must be left exactly as apply-patch
# left them. (See port-notes "GOTCHA": submodule-only fixes are reverted by --force.)

# cFS needs 3.19 <= cmake < 4.0, so pin it:
#   - >= 3.19: cmake/target/CMakeLists.txt reads get_target_property(... SOURCES) on an
#     INTERFACE_LIBRARY, which older CMake rejects. The base image's apt cmake (3.18.4) is too old.
#   - <  4.0 : CMake 4 removed support for cFS's older cmake_minimum_required(VERSION < 3.5).
# No `|| true` — a failed install must fail the build, not silently fall back to the too-old cmake.
pip3 install 'cmake>=3.19,<4'
export PATH=/usr/local/bin:"$PATH"

# clang 15 (Morello LLVM 1.9) rejects cFS's own -Wstrict-prototypes under -Werror on an old-style
# empty-parameter declarator (osal/src/unit-tests/osfile-test/ut_osfile_test.c:73); clang 14
# (LLVM 1.8) does not. We suppress it ONLY on the purecap build by appending
# -Wno-strict-prototypes via add_compile_options.
#
# WHERE: the END of the top-level sample_defs/global_build_options.cmake — NOT the toolchain file.
# cFS adds -Wstrict-prototypes with add_compile_options in sample_defs/global_build_options.cmake
# (seen at :41 in the built 1.8 image), which the mission build include()s AFTER the toolchain
# file is read. A toolchain-file add_compile_options therefore lands BEFORE cFS's on the compile
# line and loses (C1's bug: osal_file_UT flags.make showed `-Wno-strict-prototypes
# -Wstrict-prototypes -Werror`). Appending to the END of global_build_options.cmake, after cFS's
# own line, makes ours the later add_compile_options -> later in COMPILE_OPTIONS -> it wins.
# (This build uses the top-level sample_defs because build.sh passes -DSAMPLE_DEFS="${SRCDIR}/
# sample_defs"; cfe/cmake/sample_defs/* are only default templates and are not the active copy.)
#
# GUARDED to Clang so the Stage-1 HOST (gcc /usr/bin/cc) compile is untouched; -Wno-strict-
# prototypes is known to both clang 14 and 15, so it is safe on both bases. It is a C-standards
# compat flag, NOT a CHERI-warning suppression — the -Wno-cheri* integrity check below still bites.
# Done here (not in cherilinux.patch) so the committed patch's CHERI changes stay untouched;
# idempotent (marker-guarded) so re-runs do not duplicate it.
GLOBAL_OPTS="${SRCDIR}/sample_defs/global_build_options.cmake"
if [ -f "$GLOBAL_OPTS" ] && ! grep -q 'cheri-pit: clang 15 -Wno-strict-prototypes' "$GLOBAL_OPTS"; then
    {
        printf '\n# cheri-pit: clang 15 -Wno-strict-prototypes (purecap only) — MUST be after cFS'\''s own\n'
        printf '# -Wstrict-prototypes above so the later flag wins on the compile line.\n'
        printf 'if(CMAKE_C_COMPILER_ID MATCHES "Clang")\n'
        printf '  add_compile_options($<$<COMPILE_LANGUAGE:C>:-Wno-strict-prototypes>)\n'
        printf 'endif()\n'
    } >> "$GLOBAL_OPTS"
    echo "build.sh: appended clang-15 -Wno-strict-prototypes to $(basename "$GLOBAL_OPTS") (after cFS's own)"
fi

echo "=== Configuring cfs for CHERI purecap (native Morello) ==="
# ENABLE_UNIT_TESTS=TRUE builds the arch test tree (coverage-* + OSAL functional tests) and
# calls enable_testing() in the Stage-2 arch build (cfe/CMakeLists.txt), registering ctest tests
# at build-morello-purecap/morello-purecap/default_cpu1 — the correct dir for test.sh.
# CMAKE_INSTALL_PREFIX + mission-install populate the runtime exe dir (exe/cpu1/) with core-cpu1,
# the app .so modules, tables, and cf/cfe_es_startup.scr — required for the T3 integration boot.
cmake -B "$BUILDDIR" \
    -DCMAKE_C_COMPILER=/usr/bin/cc \
    -DSAMPLE_DEFS="${SRCDIR}/sample_defs" \
    -DMISSIONCONFIG=sample \
    -DENABLE_UNIT_TESTS=TRUE \
    -DCMAKE_BUILD_TYPE=debug \
    -DCMAKE_INSTALL_PREFIX="${BUILDDIR}" \
    -Wno-dev \
    "${SRCDIR}/cfe"

echo "=== Building cfs for CHERI purecap ==="
cmake --build "$BUILDDIR" --target mission-prebuild -- VERBOSE=1
cmake --build "$BUILDDIR" --target mission-all -j"$(nproc)" -- VERBOSE=1
# Populate the runtime exe dir (exe/cpu1/) for the T3 integration smoke test.
cmake --build "$BUILDDIR" --target mission-install -- VERBOSE=1

# Integrity check: no CHERI-warning suppression may reach the compiler.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

echo "=== Verification ==="
CORE="${BUILDDIR}/morello-purecap/default_cpu1/cpu1/core-cpu1"
if [ -f "$CORE" ]; then
    /morello/bin/morello_elf "$CORE" 2>&1 | grep -q "EF_AARCH64_CHERI_PURECAP" \
        && echo "PASS: core-cpu1 is purecap" \
        || { echo "FAIL: core-cpu1 is NOT purecap"; exit 1; }
else
    echo "FAIL: core-cpu1 not found at $CORE"; exit 1
fi

FAIL=0
for so in $(find "$BUILDDIR" -name "*.so" -type f); do
    /morello/bin/morello_elf "$so" 2>&1 | grep -q "EF_AARCH64_CHERI_PURECAP" \
        || { echo "FAIL: $(basename "$so") is NOT purecap"; FAIL=1; }
done
[ $FAIL -eq 0 ] && echo "PASS: all shared libraries are purecap"

echo "Build complete."
