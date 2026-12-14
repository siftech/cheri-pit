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

# projects/postgres/Dockerfile — reproducible CHERI purecap build of the PostgreSQL 18
# SERVER (a full working server: the FULL 231-test upstream pg_regress suite runs against
# a real multiuser postmaster with zero CHERI faults), which also builds and installs the
# full client (libpq + psql + all src/bin tools).
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. There are NO external purecap dependencies — all
# optional features are disabled in build.sh (--without-icu/readline/zlib/perl/
# python/tcl/llvm), so no /opt/cheri-deps scripts are run.
#
#   docker build --network=host -t cheri-port-postgres projects/postgres/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# TEST RUNTIME: test.sh is NOT run at build time (see the COPY at the end), so no build-step
# timeout applies to it. It now runs the FULL 231-test suite, one pg_regress invocation per
# test against one persistent cluster, so expect it to take substantially longer than the
# earlier milestone gates — allow a generous timeout on the `docker run` that invokes it, and
# note it builds src/test/regress itself (pg_regress + regress.so) from the source tree left
# in /src/postgres by this image.
#
# PostgreSQL refuses to run as root, so the server + client tests in test.sh run the binaries
# as an unprivileged user; the image provisions one below.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ----------------------------------------------------------------------------
# None. All optional features are disabled at configure time (see build.sh).

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/postgres/postgres.git
ARG UPSTREAM_REF=f5cc81719e6da4cbdb1f797c48b693e91018153a
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" postgres \
    && cd postgres \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/postgres
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build (configure + make + make install to /opt/pg) --------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binaries are purecap ---------------------------------------------------------
# Sanity re-assert on the server + key client artifacts; build.sh already verifies the full set.
RUN for b in /opt/pg/bin/postgres /opt/pg/bin/initdb /opt/pg/bin/psql \
             /opt/pg/bin/pg_config /opt/pg/lib/libpq.so.5.18; do \
        /morello/bin/morello_elf "$b" | grep -q EF_AARCH64_CHERI_PURECAP \
            || { echo "ERROR: $b is not EF_AARCH64_CHERI_PURECAP"; exit 1; }; \
    done \
    && echo "OK: purecap binaries verified (postgres, initdb, psql, pg_config, libpq)"

# --- Provision an unprivileged user for the on-target test run -------------------------------
# PostgreSQL refuses to run as root; test.sh runs initdb, the postmaster and the full
# pg_regress suite as this user.
RUN useradd -m pgtest || adduser -D pgtest

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
# It must be invoked with the upstream source root as cwd (or SRCROOT set), because it builds
# and runs src/test/regress from the tree this image left at /src/postgres:
#   docker run --rm -w /src/postgres cheri-port-postgres bash /tmp/test.sh
COPY test.sh /tmp/test.sh
