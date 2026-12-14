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

# projects/redis/Dockerfile — reproducible CHERI purecap build of Redis.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. `docker build` of this file IS the port's
# reproducibility guarantee — it must succeed on Morello hardware and produce
# a purecap binary.
#
#   docker build --network=host -t cheri-port-redis projects/redis/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/redis/ so cherilinux.patch, build.sh, and test.sh are COPYable.
#
# Allocator: redis builds its OWN bundled deps/jemalloc (jemalloc 5.3.0, redis fork with the
# je_ prefix + active-defrag additions) via `make MALLOC=jemalloc` in build.sh. cherilinux.patch
# makes that bundled jemalloc purecap (backporting the cheri-pit jemalloc purecap fix set onto
# 5.3.0). This replaces the musl-purecap mallocng allocator, whose mallocmap small-chunk-churn
# metadata-loss defect (AP84 libc defect; repro kept in musl-churn-repro/) previously blocked the
# suite — that allocator is no longer used, so the defect is moot. redis bundles all build deps
# in-tree, so there is NO `RUN /opt/cheri-deps/build-dep.sh jemalloc` here (the external cheri-pit
# jemalloc LIBRARY ships upstream 5.4.0 with the default empty symbol prefix and no get_defrag_hint,
# so it does not satisfy redis's je_ prefix + active-defrag integration and is not consumed).
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Test driver (NATIVE, non-purecap) -------------------------------------------------------
# redis's Tcl test suite is only a DRIVER: it spawns redis-server as a separate process and talks
# TCP, so the driver need not be purecap. The cheri-linux base ships NO tclsh — its absence was the
# root cause of the prior hollow port (./runtest printed "need tcl 8.5+", exited 1, and `|| true`
# swallowed it, so the suite never ran). Install native apt Tcl + tcl-tls (>=1.6, for the --tls
# variant) on the Debian host userland. Only redis-server and the dlopen'd test modules are purecap.
RUN apt-get update \
    && apt-get install -y --no-install-recommends tcl tcl-tls \
    && rm -rf /var/lib/apt/lists/*

# Redis bundles all build dependencies (hiredis, linenoise, lua, hdr_histogram, fpconv, jemalloc)
# in-tree. The ONE external dependency is purecap OpenSSL, needed for BUILD_TLS=yes: libssl.a /
# libcrypto.a + openssl/*.h are NOT present in the lean cheri-linux base sysroot. They are provided
# by the projects/openssl LIBRARY port (kind: library): the base bakes its recipe into
# /opt/cheri-deps/recipes/, and build-dep.sh runs openssl's build.sh then install.sh, placing the
# purecap static libs + headers into the sysroot (/morello/musl) BEFORE redis builds.
RUN /opt/cheri-deps/build-dep.sh openssl

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/redis/redis.git
ARG UPSTREAM_REF=009837ec26475d53982241fe2c0ba3b8d68ee40d
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" redis \
    && cd redis \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/redis
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf src/redis-server | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: redis-server purecap binary verified"
RUN /morello/bin/morello_elf src/redis-cli | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: redis-cli purecap binary verified"
RUN /morello/bin/morello_elf src/redis-benchmark | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: redis-benchmark purecap binary verified"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
COPY test.sh /tmp/test.sh
