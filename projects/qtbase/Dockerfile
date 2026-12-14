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

# projects/qtbase/Dockerfile — reproducible CHERI purecap build of Qt Base v6.11.1.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. `docker build` of this file IS the port's
# reproducibility guarantee — it must succeed on Morello hardware and produce
# purecap binaries.
#
#   docker build --network=host -t cheri-port-qtbase projects/qtbase/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/qtbase/ so cherilinux.patch, build.sh, test.sh, and
# cheri-purecap-toolchain.cmake are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (qtbase uses all bundled 3rdparty; no infra/deps scripts needed) ------
# No /opt/cheri-deps scripts required — qtbase bundles pcre2, zlib,
# double-conversion, tinycbor, harfbuzz-ng, and forkfd.

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/qt/qtbase.git
ARG UPSTREAM_REF=59c81a3c2247b821b9b84b4eb8d939b77e07e276
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" qtbase \
    && cd qtbase \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/qtbase
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY cheri-purecap-toolchain.cmake /tmp/cheri-purecap-toolchain.cmake
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify key binaries are purecap ---------------------------------------------------------
RUN /morello/bin/morello_elf build/lib/libQt6Core.so | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: libQt6Core.so is purecap" \
    && /morello/bin/morello_elf build/libexec/moc | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: moc is purecap" \
    && /morello/bin/morello_elf build/libexec/rcc | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: rcc is purecap" \
    && /morello/bin/morello_elf build/libexec/uic | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: uic is purecap"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
