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

# projects/px4-autopilot/Dockerfile — reproducible CHERI purecap build of PX4-Autopilot v1.17.0
# (SITL/POSIX, board px4_sitl_cheri).
#
# Builds FROM the cheri-linux base, installs PX4's host-side build tools, clones PX4 at the
# PINNED upstream ref, initializes only the 4 submodules the SITL cheri board needs, applies
# cherilinux.patch, and builds a dynamically linked purecap px4 plus the dlopen'd
# examples__dyn_hello.px4mod. `docker build` of this file IS the port's reproducibility guarantee.
#
#   docker build --network=host -t cheri-port-px4-autopilot projects/px4-autopilot/
#   docker run --rm --network=host cheri-port-px4-autopilot bash /tmp/test.sh
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/px4-autopilot/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ------------------------------------------------------------------------------
# No infra/deps purecap libraries (deps: [] in project.yaml): PX4's third-party code comes from
# in-tree submodules. Host-side tools only:
#   ninja-build  CMake generator used by build.sh
#   strace       test.sh runs every test under strace -f as the CHERI fault gate
#   procps       pgrep/pkill used by test.sh to clear a stray px4 between tests
#   Python codegen (uORB/empy, Kconfig, MAVLink, libevents); empy must stay 3.x (Tools/setup/
#   requirements.txt: empy>=3.3,<4). The base sets PIP_BREAK_SYSTEM_PACKAGES=1.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ninja-build strace procps \
    && rm -rf /var/lib/apt/lists/*
RUN pip3 install --no-cache-dir empy==3.3.4 pyros-genmsg jinja2 kconfiglib packaging pyyaml \
        jsonschema toml future lark

# --- Fetch upstream at the pinned ref (tag v1.17.0) -------------------------------------------
ARG UPSTREAM_REPO=https://github.com/PX4/PX4-Autopilot.git
ARG UPSTREAM_REF=d6f12ad1c4f70ad3230afd7d86e971421e02fef4
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" px4-autopilot \
    && cd px4-autopilot \
    && git checkout "${UPSTREAM_REF}"

# --- Submodules: only the 4 the SITL cheri board needs (any clone failure is fatal) ----------
WORKDIR /src/px4-autopilot
RUN git submodule update --init --recursive src/modules/mavlink/mavlink \
    && git submodule update --init src/lib/events/libevents \
    && git submodule update --init src/drivers/gps/devices \
    && git submodule update --init src/lib/heatshrink/heatshrink

# --- Apply the CHERI port patch --------------------------------------------------------------
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
# build.sh re-checks the Python packages and submodules (no-ops here), writes the purecap CMake
# toolchain file, configures px4_sitl_cheri, and builds px4 + examples__dyn_hello.
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify the binaries are purecap ---------------------------------------------------------
RUN /morello/bin/morello_elf build/px4_sitl_cheri/bin/px4 | grep -q EF_AARCH64_CHERI_PURECAP \
    && /morello/bin/morello_elf build/px4_sitl_cheri/src/examples/dyn_hello/examples__dyn_hello.px4mod \
        | grep -q EF_AARCH64_CHERI_PURECAP \
    && echo "OK: purecap px4 and examples__dyn_hello.px4mod verified"

# --- Runtime prerequisites for the dynamically linked px4 ------------------------------------
# px4's PT_INTERP is the purecap musl loader, and its RUNPATH (set by build.sh) is
# /morello/musl/lib, where the purecap libc.so and libc++.so.1 live. Both come from the base;
# fail the build here rather than at test time if either is missing.
RUN test -e /lib/ld-musl-aarch64_purecap.so.1 \
    && test -e /morello/musl/lib/libc.so \
    && test -e /morello/musl/lib/libc++.so.1 \
    && /morello/llvm/bin/llvm-readelf -d build/px4_sitl_cheri/bin/px4 | grep -q 'RUNPATH.*/morello/musl/lib' \
    && echo "OK: purecap loader, runtime libraries and RUNPATH present"

# test.sh is not run at build time. Validation runs it afterwards from this WORKDIR
# (/src/px4-autopilot, the upstream source root) with
# `docker run --rm --network=host <image> bash /tmp/test.sh`.
COPY test.sh /tmp/test.sh
