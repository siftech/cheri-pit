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

# projects/zlib/Dockerfile — reproducible CHERI purecap build of zlib.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch (empty for zlib — no source changes needed), and builds.
# `docker build` of this file IS the port's reproducibility guarantee — it must
# succeed on Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-zlib projects/zlib/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/zlib/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (none — zlib depends only on musl libc in the sysroot) --------------------

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/madler/zlib.git
ARG UPSTREAM_REF=da607da739fa6047df13e66a2af6b8bec7c2a498
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" zlib \
    && cd zlib \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch (empty — zlib is CHERI-clean) --------------------------------
WORKDIR /src/zlib
COPY cherilinux.patch /tmp/cherilinux.patch
RUN if [ -s /tmp/cherilinux.patch ]; then git apply /tmp/cherilinux.patch; fi

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf ./example | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: example purecap binary verified"
RUN /morello/bin/morello_elf ./minigzip | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: minigzip purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
