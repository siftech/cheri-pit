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

# projects/libsodium/Dockerfile -- reproducible CHERI purecap build of libsodium.
#
# libsodium 1.0.22 compiles and passes all 101 tests with ZERO source modifications
# on CHERI purecap. The cherilinux.patch is empty -- no changes needed.
#
#   docker build --network=host -t cheri-port-libsodium projects/libsodium/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/libsodium/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ---------------------------------------------------------------------------
# libsodium has no external dependencies beyond libc (provided by the sysroot).

# --- Fetch upstream at the pinned ref -------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/jedisct1/libsodium.git
ARG UPSTREAM_REF=77e1ce5d6dee871c49ef211222ba18ef0c486bda
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" libsodium \
    && cd libsodium \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch (empty for libsodium -- no source changes needed) -----------
WORKDIR /src/libsodium
COPY cherilinux.patch /tmp/cherilinux.patch
RUN if [ -s /tmp/cherilinux.patch ]; then git apply /tmp/cherilinux.patch; fi

# --- Build ----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap -----------------------------------------------------------
# libsodium produces a static library; verify an object file from the archive.
RUN SAMPLE_OBJ=$(ar t src/libsodium/.libs/libsodium.a | head -1) \
    && TMPDIR_OBJ=$(mktemp -d) \
    && cd "$TMPDIR_OBJ" \
    && ar x /src/libsodium/src/libsodium/.libs/libsodium.a "$SAMPLE_OBJ" \
    && /morello/bin/morello_elf "$SAMPLE_OBJ" | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified" \
    && cd / && rm -rf "$TMPDIR_OBJ"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
