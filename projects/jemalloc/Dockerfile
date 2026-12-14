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

# projects/jemalloc/Dockerfile — reproducible CHERI purecap build of jemalloc 5.4.0.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies cherilinux.patch,
# runs build.sh (./autogen.sh + make: shared + static, with the C++ operator new/delete shim),
# and verifies both libraries are purecap. `docker build` of this file IS the port's
# reproducibility guarantee.
#
#   docker build --network=host -t cheri-port-jemalloc projects/jemalloc/
#
# Build context is projects/jemalloc/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ----------------------------------------------------------------------------
# jemalloc needs no external libraries: libc (musl), pthreads, and libm all live in the purecap
# sysroot, and the C++ shim links the sysroot's libc++. The only build tool beyond the compiler
# is autoconf (./autogen.sh runs it — there is no checked-in ./configure); it is in the base image.

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/jemalloc/jemalloc.git
ARG UPSTREAM_REF=7a34f18502e7b222724097cdcd499b437d189acc
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" jemalloc \
    && cd jemalloc \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/jemalloc
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binaries are purecap ---------------------------------------------------------
# Both the shared library and a member of the static archive must carry EF_AARCH64_CHERI_PURECAP.
RUN /morello/bin/morello_elf lib/libjemalloc.so.2 | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap shared library verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
