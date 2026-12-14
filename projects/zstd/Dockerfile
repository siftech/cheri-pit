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

# projects/zstd/Dockerfile — reproducible CHERI purecap build of zstd v1.5.7.
#
#   docker build --network=host -t cheri-port-zstd projects/zstd/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/zstd/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (none — zstd is self-contained) -------------------------------------------
# No external dependencies needed: HAVE_LZ4=0, HAVE_ZLIB=0, HAVE_LZMA=0.

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/facebook/zstd.git
ARG UPSTREAM_REF=f8745da6ff1ad1e7bab384bd1f9d742439278e99
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" zstd \
    && cd zstd \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/zstd
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf programs/zstd | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
