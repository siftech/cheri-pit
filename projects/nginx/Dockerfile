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

# projects/nginx/Dockerfile — reproducible CHERI purecap build of nginx 1.30.2.
#
# Builds FROM the cheri-linux base, installs its purecap deps into the sysroot, clones nginx at
# the PINNED upstream ref, applies cherilinux.patch, and builds.
#
#   docker build --network=host -t cheri-port-nginx projects/nginx/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/nginx/ so cherilinux.patch, build.sh, test.sh, and smoke.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies (deps: [pcre2, zlib, openssl] in project.yaml) -----------------------------
# nginx's build.sh hard-checks /morello/musl/lib/{libpcre2-8.a,libz.a,libssl.a,libcrypto.a}.
# Install them into the sysroot: pcre2 via its tarball provider; zlib + openssl via the generic
# build-dep.sh, which builds each library port from its baked recipe.
RUN /opt/cheri-deps/build-pcre2.sh \
    && /opt/cheri-deps/build-dep.sh zlib \
    && /opt/cheri-deps/build-dep.sh openssl

# --- Host-side Perl test dependencies (NATIVE, not purecap) ----------------------------------
# The nginx-tests suite is Perl (Test::Nginx) run by `prove` on the HOST, driving the purecap
# nginx binary. Without these modules ~315 files SKIP — which the comprehensive module set and
# the RUN-floor gate in test.sh exist to prevent. Install them explicitly (do not rely on git's
# recommends to provide `prove`). The memcached/fastcgi/scgi/websocket servers are implemented
# in-Perl by the test helpers — no extra system daemon is needed. SCGI has no trixie package, so
# the ~7 scgi*.t files stay skipped (documented; within the RUN-floor margin).
RUN apt-get update && apt-get install -y --no-install-recommends \
      perl \
      libio-socket-ssl-perl \
      libnet-ssleay-perl \
      libcryptx-perl \
      libfcgi-perl \
      libcache-memcached-perl \
      libcache-memcached-fast-perl \
      libprotocol-websocket-perl \
      libio-compress-perl \
      openssl \
      curl \
    && rm -rf /var/lib/apt/lists/*
# openssl (cert generation for the ssl_ocsp_cache / HPACK smoke paths) and curl
# (HTTP/2 h2c + https handshake driver, built against nghttp2 on trixie) make
# test.sh's strace smoke gate (smoke.sh) NON-vacuous for the HPACK Huffman (AP59)
# and MAP_SHARED OCSP response-cache (AP40/AP58) code paths — the two silent-fault
# classes a prior dispatch found slipping the gate.

# --- Fetch upstream at the pinned ref -------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/nginx/nginx.git
ARG UPSTREAM_REF=a92a537860c7b87d3793d9eb41c9cf3ed833b53c
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" nginx \
    && cd nginx \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch -------------------------------------------------------------
WORKDIR /src/nginx
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build ----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap -----------------------------------------------------------
RUN /morello/bin/morello_elf ./objs/nginx | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# --- Bake the nginx-tests suite into the image at BUILD time --------------------------------
# The external Perl test suite lives in a separate repo. Clone it here (the build host has
# network egress) to a fixed location so the test container needs NO runtime network access.
# PIN it to a specific ref (defect (c)) so file counts, the RUN-floor and the filename-keyed
# allowlist are reproducible — the suite is a moving repo (493 files at pin-time -> 512 at HEAD).
# test.sh auto-detects /opt/nginx-tests and re-pins it to NGINX_TESTS_REF.
ARG NGINX_TESTS_REF=47e78403ba756629adc3a8421bab700f344b7e3b
RUN git clone https://github.com/nginx/nginx-tests.git /opt/nginx-tests \
    && git -C /opt/nginx-tests checkout "${NGINX_TESTS_REF}"

# test.sh + smoke.sh are copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
# test.sh picks up the pre-baked /opt/nginx-tests checkout (no runtime clone needed) and invokes
# smoke.sh (found next to itself in /tmp) for its strace CHERI-fault gate over the new modules.
COPY test.sh /tmp/test.sh
COPY smoke.sh /tmp/smoke.sh
