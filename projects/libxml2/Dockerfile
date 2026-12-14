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

# projects/libxml2/Dockerfile -- reproducible CHERI purecap build of libxml2 (FULL working port).
#
# Builds FROM the cheri-linux base, installs the purecap zlib dependency, clones the PINNED
# upstream ref, applies cherilinux.patch (the globals.c USE_TLS purecap gate, AP84/AP54), and
# builds the full feature set (shared library + threads + TLS + zlib + modules/dlopen).
# `docker build` of this file IS the port's reproducibility guarantee -- it must succeed on
# Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-libxml2 projects/libxml2/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/libxml2/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ----------------------------------------------------------------------------
# zlib is a purecap library port (projects/zlib). The generic provider builds that recipe and
# installs libz.a + zlib.h into the sysroot (/morello/musl). libxml2 is built with ZLIB=ON.
RUN /opt/cheri-deps/build-dep.sh zlib

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/GNOME/libxml2.git
ARG UPSTREAM_REF=c94eb0210183b9d7cb43f8e7fddc6be55843ef49
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" libxml2 \
    && cd libxml2 \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
# globals.c USE_TLS purecap gate (AP84 TLS-image +16 shift / AP54 TLSDESC-in-DSO).
WORKDIR /src/libxml2
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build (full feature set) ----------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf build/xmllint | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# --- Pre-vendor the W3C XML Conformance Suite (for runxmlconf) --------------------------------
# Pinned URL + sha256 (identical to test.sh). Pre-vendoring lets runxmlconf run even without
# network at test time; test.sh self-fetches the same pinned tarball as a fallback if absent.
RUN XMLCONF_URL="https://www.w3.org/XML/Test/xmlts20130923.tar.gz" \
    && XMLCONF_SHA256="9b61db9f5dbffa545f4b8d78422167083a8568c59bd1129f94138f936cf6fc1f" \
    && curl -fsSL --retry 3 -o /tmp/xmlts.tar.gz "$XMLCONF_URL" \
    && echo "${XMLCONF_SHA256}  /tmp/xmlts.tar.gz" | sha256sum -c - \
    && tar xzf /tmp/xmlts.tar.gz -C /src/libxml2 \
    && rm -f /tmp/xmlts.tar.gz \
    && test -f /src/libxml2/xmlconf/xmlconf.xml

# test.sh is copied for use on Morello hardware; validation runs it afterwards with
#   docker run --rm --network=host <image> bash /tmp/test.sh
# from this WORKDIR (/src/libxml2) -- NOT run at build time (the build host may not be able to
# execute purecap binaries).
COPY test.sh /tmp/test.sh
