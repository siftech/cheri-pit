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

# projects/curl/Dockerfile -- reproducible CHERI purecap build of curl 8.20.0 (COMPREHENSIVE).
#
# Builds FROM the cheri-linux base, installs its purecap deps (OpenSSL TLS + zlib) into the
# sysroot, clones curl at the PINNED upstream ref, applies cherilinux.patch, and builds the
# purecap curl plus the purecap test-harness bundles. `docker build` of this file IS the port's
# reproducibility guarantee -- it must succeed on Morello hardware and produce a purecap binary.
#
#   docker build --network=host -t cheri-port-curl projects/curl/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/curl/ so cherilinux.patch, build.sh, test.sh, and smoke.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (deps: [openssl, zlib] in project.yaml) ------------------------------------
# build.sh hard-checks /morello/musl/lib/{libssl.a,libcrypto.a,libz.a} + headers and fails loudly
# if missing. Install them into the sysroot via the generic build-dep.sh, which builds each
# library port (projects/{openssl,zlib}) from its baked recipe. zlib first (openssl is larger).
RUN /opt/cheri-deps/build-dep.sh zlib \
    && /opt/cheri-deps/build-dep.sh openssl

# --- Host-side test-harness tools (NATIVE, not purecap) --------------------------------------
# curl's runtests.pl suite is Perl, run on the HOST, driving the purecap curl binary and the
# purecap test servers. stunnel4 is MANDATORY: secureserver.pl wraps the test server with it, and
# WITHOUT it the ~139 HTTPS/FTPS tests SILENTLY SKIP -- re-hollowing the TLS coverage this reopen
# exists to provide (the RUN-floor gate in test.sh catches such a mass-skip). The openssl CLI
# generates the test CA/server certs (tests/certs/genserv.pl) at test time; gzip feeds the
# Content-Encoding/libz test data and smoke.sh's gzip-inflate exercise; perl drives the whole
# harness and the pure-Perl FTP/IMAP/POP3/SMTP servers.
RUN apt-get update && apt-get install -y --no-install-recommends \
      stunnel4 \
      openssl \
      gzip \
      perl \
    && rm -rf /var/lib/apt/lists/*

# --- Fetch upstream at the pinned ref -------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/curl/curl.git
ARG UPSTREAM_REF=a05f34973e6c4bb629d018f7cb51487be1c904d8
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" curl \
    && cd curl \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch -------------------------------------------------------------
WORKDIR /src/curl
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build ----------------------------------------------------------------------------------
# build.sh configures CMake (OpenSSL TLS + zlib ON, all unprovided backends OFF, BUILD_TESTING=ON),
# builds purecap curl, then the `tt` aggregate (servers + libtests + units + curlinfo).
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap -----------------------------------------------------------
RUN /morello/bin/morello_elf build/src/curl | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh + smoke.sh are copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries). test.sh runs
# the full runtests.pl suite and invokes smoke.sh (found next to itself in /tmp) for its strace
# CHERI-fault gate over the real TLS + gzip transfer paths.
COPY test.sh /tmp/test.sh
COPY smoke.sh /tmp/smoke.sh
