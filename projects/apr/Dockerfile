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

# projects/apr/Dockerfile — reproducible CHERI purecap build of APR 1.7.6.
#
# Builds FROM the cheri-linux base, installs build tools (autoconf, libtool),
# clones the PINNED upstream ref, applies cherilinux.patch, and builds.
# `docker build` of this file IS the port's reproducibility guarantee — it must
# succeed on Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-apr projects/apr/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/apr/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies -------------------------------------------------------------------------------
# APR uses autoconf/libtool to generate the configure script from configure.in.
# These are host build tools, not purecap libraries.
RUN apt-get update -qq && apt-get install -y -qq autoconf libtool libtool-bin >/dev/null 2>&1

# --- Fetch upstream at the pinned ref -----------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/apache/apr.git
ARG UPSTREAM_REF=5c18df51a91bcb3807f78eb36841d4d2ccf5563d
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" apr \
    && cd apr \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch -----------------------------------------------------------------
WORKDIR /src/apr
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build --------------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ---------------------------------------------------------------
RUN /morello/bin/morello_elf .libs/libapr-1.so | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: libapr-1.so purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
