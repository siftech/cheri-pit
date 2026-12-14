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

# projects/<name>/Dockerfile — reproducible CHERI purecap build of one port.
#
# Builds FROM the cheri-linux base, installs the dependencies this port needs (using the
# scripts baked into the base at /opt/cheri-deps/), clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. `docker build` of this file IS the port's reproducibility
# guarantee — it must succeed on Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-example projects/example/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/<name>/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (delete if deps: [] in project.yaml) ---------------------------------------
# One RUN per dep in project.yaml `deps:`. Tarball providers are called directly; previously-ported
# libraries go through the generic build-dep.sh (which builds their port recipe + installs it).
# RUN /opt/cheri-deps/build-pcre2.sh              # tarball provider
# RUN /opt/cheri-deps/build-dep.sh zlib           # library port (projects/zlib, kind: library)

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/example/example.git
ARG UPSTREAM_REF=0000000000000000000000000000000000000000
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" example \
    && cd example \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/example
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
# Replace ./example with the actual built binary path.
RUN /morello/bin/morello_elf ./example | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
