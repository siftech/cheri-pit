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

# projects/freertos/Dockerfile — reproducible CHERI purecap build of FreeRTOS.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, initializes
# the FreeRTOS-Kernel submodule (the AP12/AP13 portmacro.h fix lives inside it),
# applies cherilinux.patch, and builds the Posix_GCC demo plus the dedicated
# tracer-survivable smoke. `docker build` of this file IS the port's reproducibility
# guarantee — it must succeed on Morello hardware and produce purecap binaries.
#
#   docker build --network=host -t cheri-port-freertos projects/freertos/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/freertos/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- No extra dependencies needed (pthreads/libc/signals all in musl sysroot) ----------------

# --- Fetch upstream at the pinned ref --------------------------------------------------------
# cherilinux.patch spans the superproject AND the FreeRTOS/Source kernel submodule, so the
# submodule MUST be initialized before `git apply` (the portmacro.h AP12/AP13 fix is inside it).
ARG UPSTREAM_REPO=https://github.com/FreeRTOS/FreeRTOS.git
ARG UPSTREAM_REF=b72aef2d316c0571eaf6a9e528e759b8e2ba107b
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" freertos \
    && cd freertos \
    && git checkout "${UPSTREAM_REF}" \
    && git submodule update --init FreeRTOS/Source

# --- Apply the CHERI port patch --------------------------------------------------------------
# Applied from the superproject root; the FreeRTOS/Source/... hunk lands inside the submodule.
WORKDIR /src/freertos
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
# build.sh builds BOTH posix_demo (GATE 1) and freertos_smoke (GATE 2) and verifies both purecap.
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify BOTH binaries are purecap --------------------------------------------------------
RUN /morello/bin/morello_elf FreeRTOS/Demo/Posix_GCC/build/posix_demo | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: posix_demo purecap binary verified" \
    && /morello/bin/morello_elf FreeRTOS/Demo/Posix_GCC/build/freertos_smoke | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: freertos_smoke purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
