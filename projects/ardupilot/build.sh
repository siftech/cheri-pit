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

# ardupilot — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
#
# REOPEN NOTE (2026-11-11): the `class morello` waf board lives in cherilinux.patch
# (Tools/ardupilotwaf/boards.py), which the Dockerfile applies BEFORE running build.sh. It is
# the single authoritative definition of the purecap toolchain/flags — DO NOT re-inject a copy
# here (the old heredoc had drifted out of sync with the committed class). This script asserts
# the class is present and fails loudly if the patch was not applied.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

# ---- CHERI Purecap Toolchain (documentation; waf drives the real flags via the board class) ----
CC=/morello/llvm/bin/clang
CXX=/morello/llvm/bin/clang++
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC CXX

# ---- Step 1: Assert the Morello board class is present (provided by cherilinux.patch) ----
echo "=== Checking morello waf board class ==="
if ! grep -q 'class morello' Tools/ardupilotwaf/boards.py 2>/dev/null; then
    echo "ERROR: 'class morello' not found in Tools/ardupilotwaf/boards.py." >&2
    echo "       The CHERI purecap board class is defined in cherilinux.patch and must be" >&2
    echo "       applied to the source tree before building (the Dockerfile does this with" >&2
    echo "       'git apply cherilinux.patch'). Apply the patch, then re-run build.sh." >&2
    exit 1
fi
echo "Board class present."

# ---- Step 2: Configure (morello board) ----
# DYNAMIC purecap SITL build of all 6 vehicles + the gtest unit suite. The morello board class
# (cherilinux.patch) sets STATIC_LINKING=False, enables AP_Module (dlopen via libdl) and
# networking via the SITL host-socket backend (AP_NETWORKING_BACKEND_SITL, no lwip). Do NOT pass
# `--static` (it forces STATIC_LINKING=True in the root wscript, which would break dlopen) and do
# NOT pass `--disable-networking` (networking is enabled on the board). `--enable-scripting` keeps
# AP_Scripting in the build (Lua-VM hardening is not a completion gate unless a test exercises it).
echo "=== Configuring ardupilot for CHERI purecap (morello board, dynamic) ==="
python3 ./waf configure \
    --board morello \
    --no-submodule-update \
    --enable-scripting 2>&1

# ---- Step 3: Build all 6 vehicles (user decision: ALL vehicles) ----
echo "=== Building all ardupilot vehicles for CHERI purecap ==="
python3 ./waf copter plane rover sub antennatracker blimp -j"$(nproc)" 2>&1

# ---- Integrity check: no CHERI warning suppression reached the compiler ----
# Scan the build log's compiler invocation lines only. Cannot self-match because this script's
# own 'grep -Wno-cheri ...' source line does not begin with a compiler driver.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# ---- Verify all vehicle binaries are purecap ELFs ----
echo "=== Verifying purecap ELF flags ==="
VEHICLES="arducopter arduplane ardurover ardusub antennatracker blimp"
for v in $VEHICLES; do
    BINARY="build/morello/bin/$v"
    if [ -f "$BINARY" ]; then
        echo "--- $v ---"
        /morello/bin/morello_elf "$BINARY"
    else
        echo "ERROR: Binary not found at $BINARY"
        exit 1
    fi
done

# Primary binary check (ArduCopter is the reference vehicle)
BINARY="build/morello/bin/arducopter"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Primary binary not found at $BINARY"
    exit 1
fi
