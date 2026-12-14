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

# projects/dtc/Dockerfile — reproducible CHERI purecap build of dtc (Device Tree Compiler).
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies cherilinux.patch,
# and builds. `docker build` of this file IS the port's reproducibility guarantee — it must
# succeed on Morello hardware and produce purecap binaries.
#
#   docker build --network=host -t cheri-port-dtc projects/dtc/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/dtc/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies -----------------------------------------------------------------------------
# flex and bison are build-time host tools (lexer/parser generators); they produce C source
# that is then compiled with the purecap toolchain. They are NOT linked into the final binaries.
# They should already be present in the cheri-linux base image. If not, install them:
# RUN apt-get update && apt-get install -y flex bison && rm -rf /var/lib/apt/lists/*

# --- Fetch upstream at the pinned ref ----------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/dgibson/dtc.git
ARG UPSTREAM_REF=8f48565e5cfedc74d3f7512f1e0188e9d85dc1de
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" dtc \
    && cd dtc \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch ----------------------------------------------------------------
WORKDIR /src/dtc
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -------------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify binaries are purecap ---------------------------------------------------------------
RUN /morello/bin/morello_elf ./dtc | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: dtc purecap verified" \
    && /morello/bin/morello_elf ./fdtdump | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: fdtdump purecap verified" \
    && /morello/bin/morello_elf ./fdtget | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: fdtget purecap verified" \
    && /morello/bin/morello_elf ./fdtput | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: fdtput purecap verified" \
    && /morello/bin/morello_elf ./fdtoverlay | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: fdtoverlay purecap verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
