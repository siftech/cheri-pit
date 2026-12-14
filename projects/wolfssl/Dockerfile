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

# projects/wolfssl/Dockerfile — reproducible CHERI purecap build of wolfSSL.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. `docker build` of this file IS the port's
# reproducibility guarantee — it must succeed on Morello hardware and produce
# a purecap binary.
#
#   docker build --network=host -t cheri-port-wolfssl projects/wolfssl/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/wolfssl/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ---------------------------------------------------------------------------
# wolfSSL is self-contained; no runtime deps. Build tools (autoconf, automake, libtool)
# are already present in the cheri-linux base image.

# --- Fetch upstream at the pinned ref -------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/wolfSSL/wolfssl.git
ARG UPSTREAM_REF=1d363f3adceba9d1478230ede476a37b0dcdef24
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" wolfssl \
    && cd wolfssl \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch -------------------------------------------------------------
WORKDIR /src/wolfssl
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build ----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap -----------------------------------------------------------
RUN /morello/bin/morello_elf src/.libs/libwolfssl.so | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified (libwolfssl.so)"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
