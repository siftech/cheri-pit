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

# projects/ncurses/Dockerfile — reproducible CHERI purecap build of ncurses.
#
# FULL WORKING PORT (reopen). Builds FROM the cheri-linux base, clones the PINNED
# upstream ref, applies cherilinux.patch, and builds the wide-char SHARED libraries
# (libncursesw / libformw / libmenuw / libpanelw / libncurses++w) PLUS the real
# programs (progs/: tic, infocmp, tput, toe, tabs, clear, tset), the test/ demos,
# and the C++ binding + demo. `docker build` of this file IS the port's
# reproducibility guarantee — it must succeed on Morello hardware and produce
# purecap binaries.
#
#   docker build --network=host -t cheri-port-ncurses projects/ncurses/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/ncurses/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (none — ncurses is self-contained) ----------------------------------------

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/mirror/ncurses.git
ARG UPSTREAM_REF=87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" ncurses \
    && cd ncurses \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/ncurses
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the built binary is purecap ------------------------------------------------------
# ncurses produces the real programs; progs/tic is the primary artifact (and the test fixture
# that compiles the terminfo DB in test.sh). It MUST be a purecap ELF.
RUN /morello/bin/morello_elf progs/tic | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
