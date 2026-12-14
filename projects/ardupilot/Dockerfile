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

# projects/ardupilot/Dockerfile — reproducible CHERI purecap build of ArduPilot Copter-4.6.3.
#
# Builds FROM the cheri-linux base, clones ArduPilot at the PINNED upstream ref, initializes
# required submodules, applies cherilinux.patch, and builds all 6 vehicle binaries (arducopter,
# arduplane, ardurover, ardusub, antennatracker, blimp) as DYNAMIC purecap ELFs.
#
# REOPEN (2026-11-12): the morello waf board is now DYNAMIC-linked (not --static), which enables
# AP_Module (dlopen via libdl) and networking via the SITL host-socket backend. test.sh runs the
# REAL gtest unit suite (51 execs) under a whole-suite CHERI-fault gate with a native same-ref
# oracle, PLUS a bounded pymavlink-poked SITL autotest. The MAVLink poke is the ONLY reliable
# trigger for the systemic AP43 operator-new fault class, so pymavlink/MAVProxy/pexpect MUST be
# installed or the autotest step runs DEGRADED and misses that bug class; dronecan is required by
# the native-oracle `--board sitl` build inside test.sh (the morello board builds with_can=False).
#
#   docker build --network=host -t cheri-port-ardupilot projects/ardupilot/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/ardupilot/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies -------------------------------------------------------------------------
# ArduPilot needs Python3 + empy (pinned 3.3.4 — ArduPilot breaks on empy 4.x) + pexpect for waf
# build-time codegen, host g++ (build-essential) for the native same-ref test oracle, and the
# MAVLink/DroneCAN python stack that test.sh's gate depends on:
#   - pymavlink MAVProxy pexpect : the bounded SITL autotest's MAVLink poke (REQUIRED — without it
#     the autotest runs DEGRADED and misses the systemic AP43 operator-new fault class).
#   - dronecan                   : needed by the native-oracle `--board sitl` build in test.sh.
# No infra/deps purecap libraries required — ArduPilot is self-contained with submodules; the
# networking SITL backend uses in-tree libraries/AP_Networking/config/lwipopts.h (board-gated
# includes resolve to in-tree AP_HAL headers only), so NO modules/lwip submodule is needed.
ENV PIP_BREAK_SYSTEM_PACKAGES=1
RUN apt-get update && apt-get install -y --no-install-recommends \
        python3 python3-pip python3-setuptools git build-essential \
    && pip3 install empy==3.3.4 future pexpect pymavlink MAVProxy dronecan \
    && rm -rf /var/lib/apt/lists/*

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/ArduPilot/ardupilot.git
ARG UPSTREAM_REF=92b0cd788ec29406f26c6f9c31d5ceedbd1cc538
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" ardupilot \
    && cd ardupilot \
    && git checkout "${UPSTREAM_REF}"

# --- Initialize required submodules ----------------------------------------------------------
# Only waf, mavlink, gtest, and DroneCAN (recursive, for its DSDL/dronecan_dsdlc/libcanard deps)
# are needed for the SITL/morello build and the native oracle. ChibiOS/ESP32/lwip are NOT needed.
WORKDIR /src/ardupilot
RUN git submodule update --init --recursive \
        modules/waf \
        modules/mavlink \
        modules/gtest \
        modules/DroneCAN

# --- Apply the CHERI port patch --------------------------------------------------------------
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build (DYNAMIC purecap: all 6 vehicles + gtest unit suite) ------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf build/morello/bin/arducopter | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified (arducopter)"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
