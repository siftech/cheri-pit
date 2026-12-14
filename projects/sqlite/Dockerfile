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

# projects/sqlite/Dockerfile -- reproducible CHERI purecap build of SQLite 3.53.2.
#
# This is a DOUBLE port. SQLite's REAL test harness is `testfixture`, which links a TCL
# interpreter and compiles ~50 src/test*.c files the old amalgamation-only port never built.
# No purecap TCL exists in the sysroot, so build.sh FIRST builds a purecap Tcl 8.6 static
# library (libtcl8.6.a + tcl.h + tclConfig.sh) from source, then builds sqlite3 + libsqlite3 +
# testfixture against it. cherilinux.patch is SQLite-source-only (14 files: 13 under src/ +
# ext/misc/spellfix.c); the Tcl-subtree CHERI fixes (TCL_ALIGN, initTosPtr) live INLINE in build.sh.
#
#   docker build --network=host -t cheri-port-sqlite projects/sqlite/
#   (--network=host needed so build.sh can clone Tcl, and on rootless hosts set up with
#    --skip-iptables; harmless otherwise)
#
# Build context is projects/sqlite/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Build-time + test-time host tools -------------------------------------------------------
# tcl       : a NON-purecap host tclsh >= 8.5 for SQLite codegen, the has_tclsh85 check, and
#             --with-tclsh. (build.sh builds the PURECAP Tcl itself; this host tclsh never links
#             into testfixture.) Debian trixie's `tcl` provides /usr/bin/tclsh8.6.
# perl      : build.sh applies the inline Tcl CHERI source fixes (TCL_ALIGN / initTosPtr) with
#             `perl -0pi -e`.
# util-linux: setpriv + ionice, used by test.sh to drop privilege and de-prioritize the suite.
# (strace, git, make, cmake, python3 are already in the cheri-linux base.)
RUN apt-get update && apt-get install -y --no-install-recommends \
        tcl perl util-linux \
    && rm -rf /var/lib/apt/lists/*

# --- Non-root test user ----------------------------------------------------------------------
# A cluster of upstream tests deliberately makes a file/dir unwritable and asserts SQLite reports
# SQLITE_READONLY/EACCES; root BYPASSES DAC checks, so those ~26 tests would falsely "fail" (not a
# CHERI bug). test.sh detects uid 0 and re-execs testfixture as an unprivileged user via setpriv,
# preferring a `sqltest` account (falling back to `nobody`). Create that account here. test.sh (run
# as root by `docker run`) creates its per-run working dir under /src/sqlite/.testrun and chowns it
# to this user, so the read-only source tree stays read-only and only the CWD is writable.
RUN useradd -m -s /bin/bash sqltest

# --- Dependencies ----------------------------------------------------------------------------
# purecap zlib (libz.a + zlib.h + zconf.h -> /morello/musl): REQUIRED because testfixture links
# ext/misc/zipfile.c, which #include <zlib.h>. The lean cheri-linux base has no purecap zlib, so
# build it from the baked zlib library port (projects/zlib/, kind: library) via build-dep.sh. It
# installs into /morello/musl, exactly where SQLite's autosetup configure auto-detects zlib and
# the testfixture link picks up -lz. deps: [zlib] in project.yaml. (The other link dependency,
# purecap Tcl 8.6 static, is built from source INLINE by build.sh -- see the double-port note.)
# (Infra suggestion recorded in port-notes: a reusable infra/deps/build-tcl.sh would turn this
# project-specific Tcl build into a shared purecap dependency.)
RUN /opt/cheri-deps/build-dep.sh zlib

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/sqlite/sqlite.git
ARG UPSTREAM_REF=ccc132c5be20ab5c755c97a08d06b1b592fef330
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" sqlite \
    && cd sqlite \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/sqlite
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build (purecap Tcl 8.6 static, then sqlite3 + libsqlite3 + testfixture) ------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binaries are purecap ---------------------------------------------------------
RUN /morello/bin/morello_elf ./sqlite3 | grep -q EF_AARCH64_CHERI_PURECAP \
    && /morello/bin/morello_elf ./testfixture | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binaries verified (sqlite3 + testfixture)"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`), not run at
# build time (the build host may not be able to execute purecap binaries). It runs from WORKDIR
# /src/sqlite, finds ./testfixture, and drives the real upstream TCL/C suite (veryquick default)
# under a whole-suite strace CHERI-fault gate, resource-bounded + non-root.
COPY test.sh /tmp/test.sh
