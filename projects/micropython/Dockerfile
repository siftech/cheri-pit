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

# projects/micropython/Dockerfile — reproducible CHERI purecap build of MicroPython v1.29.0-preview.
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies
# cherilinux.patch, and builds. `docker build` of this file IS the port's
# reproducibility guarantee — it must succeed on Morello hardware and produce
# a purecap binary.
#
#   docker build --network=host -t cheri-port-micropython projects/micropython/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/micropython/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ---------------------------------------------------------------------------
# deps: [] in project.yaml — the MicroPython unix port needs only libc/libm, both already in
# the musl purecap sysroot. Optional upstream deps (libffi, readline, mbedtls/axtls) are
# disabled for this port; see PATCHES.md "Disabled Features".
#
# test.sh additionally needs, at RUN time (all present in the cheri-linux base — nothing to
# install here, listed so a future base change that drops one is caught):
#   python3   — tests/run-tests.py, the upstream test runner
#   strace    — pass 2 of test.sh is the CHERI-fault gate (`strace -f ... -e signal=...`)
#   find      — stale/new core-dump detection around the traced pass
# test.sh also lowers RLIMIT_NOFILE to 1024 itself (`ulimit -n 1024`), matching upstream CI;
# `docker run` must therefore allow lowering it, which is the default.

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/micropython/micropython.git
ARG UPSTREAM_REF=af38ee165f23040e4a78a19f8d8391d89d94fc4c
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" micropython \
    && cd micropython \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/micropython
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binary is purecap ------------------------------------------------------------
RUN /morello/bin/morello_elf ./ports/unix/build-standard/micropython | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap binary verified"

# --- Tests -----------------------------------------------------------------------------------
# test.sh is copied for use on Morello hardware, not run at build time (the build host may not
# be able to execute purecap binaries):
#
#   docker run --rm cheri-port-micropython bash /tmp/test.sh
#
# The image's WORKDIR is the source root, which is where test.sh expects to run; it also
# resolves the root from $MICROPY_SRC or its own location if invoked from elsewhere. It runs
# the full suite TWICE — pass 1 untraced (the authoritative 934/934 pass/fail gate) and pass 2
# under strace (the CHERI-fault gate: 0 si_code=0x[acd], 0 SIGBUS, 0 core dumps). Pass 2's
# pass/fail count is deliberately discarded; see PATCHES.md "Known Limitations" for why.
COPY test.sh /tmp/test.sh
