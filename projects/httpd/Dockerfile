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

# projects/httpd/Dockerfile — reproducible CHERI purecap build of Apache HTTPD 2.4.67.
#
# Builds FROM the cheri-linux base, clones httpd at the PINNED upstream ref, clones
# APR 1.7.5 and APR-util 1.6.3 into srclib/, applies cherilinux.patch (which covers
# both httpd and APR source changes), builds the full DSO module set (all three MPMs),
# and installs to /usr/local/apache2.
#
#   docker build --network=host -t cheri-port-httpd projects/httpd/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/httpd/ so cherilinux.patch, build.sh, smoke.sh, and test.sh
# are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Host build + test-client packages (installed at BUILD time, not at `docker run`) --------
# These are NATIVE (non-purecap) host tools / Perl modules — the server is purecap, the test
# CLIENT is native. Installing them here (not in test.sh's runtime apt) guarantees a cold
# `docker run` with no network cannot silently SKIP the modules' tests (the prior port's
# hollowing failure). libtool-bin: apr's `buildconf` needs the standalone `libtool` binary
# (the base ships only libtoolize). psmisc: provides `fuser`, used by test.sh's orphan/port
# reaper. The Gate-A client Perl modules back the WWW/URI/HTTP/SSL/DAV/DateTime tests.
RUN apt-get update && apt-get install -y --no-install-recommends \
        libtool-bin \
        psmisc \
        libwww-perl \
        liburi-perl \
        libhttp-message-perl \
        libnet-ssleay-perl \
        libio-socket-ssl-perl \
        libtime-hires-perl \
        libhttp-dav-perl \
        libcrypt-ssleay-perl \
        libdatetime-perl \
    && rm -rf /var/lib/apt/lists/*

# --- Dependencies (deps: [pcre2, openssl, zlib] in project.yaml) -----------------------------
# pcre2 (httpd core / mod_*) is a tarball provider; openssl (mod_ssl) and zlib (mod_deflate,
# http2) are previously-ported purecap LIBRARIES resolved through the generic build-dep.sh.
# (expat is built inline by build.sh; sqlite DBD is optional and stays disabled.)
RUN /opt/cheri-deps/build-pcre2.sh \
    && /opt/cheri-deps/build-dep.sh openssl \
    && /opt/cheri-deps/build-dep.sh zlib

# --- Fetch upstream at the pinned ref -------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/apache/httpd.git
ARG UPSTREAM_REF=1284d059e417308158be7594be7b14d321a2ac61
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" httpd \
    && cd httpd \
    && git checkout "${UPSTREAM_REF}"

# --- Clone APR and APR-util into srclib/ (required before the patch can apply) ---------------
# cherilinux.patch carries CHERI fixes rooted at srclib/apr/..., so the APR source must be
# present at the matching versions before `git apply`.
WORKDIR /src/httpd
RUN git clone --depth=1 --branch=1.7.5 https://github.com/apache/apr.git srclib/apr \
    && git clone --depth=1 --branch=1.6.3 https://github.com/apache/apr-util.git srclib/apr-util

# --- Apply the CHERI port patch (covers both httpd and APR files) ---------------------------
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build (full DSO: --enable-so, all feature modules shared, all three MPMs) ---------------
COPY build.sh /tmp/build.sh
COPY smoke.sh /tmp/smoke.sh
RUN bash /tmp/build.sh

# --- Verify the installed binary is purecap -------------------------------------------------
RUN /morello/bin/morello_elf /usr/local/apache2/bin/httpd | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# test.sh is copied for use on Morello hardware; validation runs it after the build with
# `docker run --rm --network=host <image> bash /tmp/test.sh`. It is NOT run at build time
# (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
