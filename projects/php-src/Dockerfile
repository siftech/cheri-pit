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

# projects/php-src/Dockerfile — reproducible CHERI purecap build of PHP 8.4.9.
#
# Builds FROM the cheri-linux base, clones PHP at the PINNED upstream ref, applies
# cherilinux.patch, and builds the CLI SAPI. `docker build` of this file IS the port's
# reproducibility guarantee — it must succeed on Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-php-src projects/php-src/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/php-src/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ------------------------------------------------------------------------------
# PHP's configure needs the re2c lexer generator (a build-time host tool, not a purecap lib) to
# generate its lexers. Install it from the tarball provider baked into the base.
RUN /opt/cheri-deps/build-re2c.sh

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/php/php-src.git
ARG UPSTREAM_REF=3683f1cd7c9aa18d0f75ade9c25d93ae200188fc
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" php-src \
    && cd php-src \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/php-src
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf sapi/cli/php | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
