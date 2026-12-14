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

# projects/ruby/Dockerfile — reproducible CHERI purecap build of Ruby (CRuby/MRI).
#
# Builds FROM the cheri-linux base, installs the dependencies this port needs,
# clones the PINNED upstream ref, applies cherilinux.patch, and builds.
# `docker build` of this file IS the port's reproducibility guarantee — it must
# succeed on Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-ruby projects/ruby/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/ruby/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies -----------------------------------------------------------------------
# Ruby requires a "baseruby" (host Ruby >= 3.1) for build-time code generation.
# build.sh handles building baseruby from source if not present.
# No infra/deps scripts needed — all native extensions are disabled.

# --- Fetch upstream at the pinned ref ----------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/ruby/ruby.git
ARG UPSTREAM_REF=76cca827ab52ab1d346a728f068d5b8da3e2952b
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" ruby \
    && cd ruby \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch ----------------------------------------------------------
WORKDIR /src/ruby
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify BOTH binaries are purecap ----------------------------------------------------
# The full deliverable is the complete `ruby` interpreter (not just miniruby) with the
# full garbage collector, so both binaries must carry EF_AARCH64_CHERI_PURECAP.
RUN /morello/bin/morello_elf ./miniruby | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: miniruby purecap binary verified" \
    && /morello/bin/morello_elf ./ruby | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: ruby purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
