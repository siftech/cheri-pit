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

# projects/cfs/Dockerfile — reproducible CHERI purecap build of NASA core Flight System (cFS).
#
# Builds FROM the cheri-linux base, clones the cFS superproject at the PINNED upstream ref,
# initializes ALL submodules recursively, applies cherilinux.patch via the sectioned
# apply-patch.sh, and runs the two-stage CMake superbuild (build.sh) to produce native purecap
# binaries. `docker build` of this file IS the port's reproducibility guarantee — it must succeed
# on Morello hardware and produce a purecap core-cpu1.
#
#   docker build --network=host -t cheri-port-cfs projects/cfs/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/cfs/ so cherilinux.patch, apply-patch.sh, build.sh, and test.sh
# are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ----------------------------------------------------------------------------
# cFS is self-contained (POSIX + its own submodules); no infra/deps purecap libraries are
# needed (project.yaml deps: []). The host-side CMake (3.19 <= x < 4) that the two-stage build
# requires is pip-installed inside build.sh — kept there so a standalone `bash build.sh` works
# too — not baked in here as an apt/base dependency.

# --- Fetch upstream at the pinned ref --------------------------------------------------------
# cFS is a git superproject; submodules are initialized recursively HERE (before the patch), so
# build.sh never re-runs `submodule update --force` (which would reset the patched trees).
ARG UPSTREAM_REPO=https://github.com/nasa/cFS.git
ARG UPSTREAM_REF=97dbe0ed2c73b6b2e8c19ac0c236a2b48a487993
WORKDIR /build
RUN git clone "${UPSTREAM_REPO}" cfs \
    && cd cfs \
    && git checkout "${UPSTREAM_REF}" \
    && git submodule update --init --recursive --force

# --- Apply the CHERI port patch (sectioned; applied by apply-patch.sh) -----------------------
# apply-patch.sh resolves cherilinux.patch next to itself ($(dirname "$0")/cherilinux.patch),
# so both are copied together to /tmp; it takes the source root as $1.
COPY cherilinux.patch /tmp/cherilinux.patch
COPY apply-patch.sh /tmp/apply-patch.sh
RUN bash /tmp/apply-patch.sh /build/cfs

# --- Build (two-stage CMake superbuild; build dir /build/cfs/build-morello-purecap) ----------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh /build/cfs

# --- Verify a built binary is purecap --------------------------------------------------------
RUN /morello/bin/morello_elf /build/cfs/build-morello-purecap/morello-purecap/default_cpu1/cpu1/core-cpu1 \
      | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified (core-cpu1)"

# test.sh is copied for use on Morello hardware (`docker run --network=host ... bash /tmp/test.sh`),
# NOT run at build time (the build host may not be able to execute purecap binaries). With no
# argument it defaults to the /build/cfs clone; it still accepts an explicit source root as $1.
WORKDIR /build/cfs
COPY test.sh /tmp/test.sh
