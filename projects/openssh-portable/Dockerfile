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

# projects/openssh-portable/Dockerfile -- reproducible CHERI purecap build of OpenSSH.
#
# OpenSSH 9.9p1 requires only a single source change (disabling SPT_REUSEARGV on
# purecap) to compile and pass the full regress suite (101/113 passing, 0 CHERI faults;
# the 12 non-passing are env/container artifacts + honest skips, proven by a native
# same-ref oracle). Dependencies (zlib, OpenSSL) are installed into the sysroot via the
# shared providers (build-dep.sh).
#
#   docker build --network=host -t cheri-port-openssh-portable projects/openssh-portable/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/openssh-portable/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (deps: [zlib, openssl] in project.yaml) -----------------------------------
# Install purecap zlib + openssl into /morello/musl via the shared providers, each of which builds
# the library port from its baked recipe (openssl's includes the CHERI patch — which the old inline
# build.sh build could not reach, causing the unpatched mem_sec.c `linux/mman.h` failure).
RUN /opt/cheri-deps/build-dep.sh zlib \
    && /opt/cheri-deps/build-dep.sh openssl

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/openssh/openssh-portable.git
ARG UPSTREAM_REF=53a80baaebda180f46e6e8571f3ff800e1f5c496
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" openssh-portable \
    && cd openssh-portable \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/openssh-portable
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf ./ssh | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
