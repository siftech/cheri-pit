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

# projects/libucl/Dockerfile -- reproducible CHERI purecap build of libucl.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. `docker build` of this file IS the port's
# reproducibility guarantee -- it must succeed on Morello hardware and produce
# a purecap binary.
#
#   docker build --network=host -t cheri-port-libucl projects/libucl/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/libucl/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- No external dependencies required ---------------------------------------------------------

# --- Fetch upstream at the pinned ref -----------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/vstakhov/libucl.git
ARG UPSTREAM_REF=ed8617c565083c81939cfb99f1594af1cb539850
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" libucl \
    && cd libucl \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch -----------------------------------------------------------------
WORKDIR /src/libucl
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build --------------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ---------------------------------------------------------------
RUN /morello/bin/morello_elf ./build-cheri/tests/test_basic | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
