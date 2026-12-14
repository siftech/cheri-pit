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

# projects/cpython/Dockerfile -- reproducible CHERI purecap build of CPython 3.13.3.
#
# Self-hosted: builds native Python 3.13 first (for Argument Clinic / freeze_module),
# then cross-compiles the purecap interpreter with --with-build-python.
#
#   docker build --network=host -t cheri-port-cpython projects/cpython/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/cpython/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ---------------------------------------------------------------------------
# The patch builds all extension modules static (Modules/Setup.local), including the zlib module,
# which needs zlib.h + libz.a in the sysroot. build-dep.sh installs the purecap zlib port
# (deps: [zlib] in project.yaml) into /morello/musl. Other modules need no external purecap libs.
RUN /opt/cheri-deps/build-dep.sh zlib

# --- Fetch upstream at the pinned ref -------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/python/cpython.git
ARG UPSTREAM_REF=6280bb547840b609feedb78887c6491af75548e8
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" cpython \
    && cd cpython \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch -------------------------------------------------------------
WORKDIR /src/cpython
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build ----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap -----------------------------------------------------------
RUN /morello/bin/morello_elf ./python | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
