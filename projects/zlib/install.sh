#!/bin/bash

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
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#

# zlib — install step for the dependency-provider mechanism.
#
# Presence of this file marks zlib as a reusable library (kind: library): the base image bakes its
# recipe and `/opt/cheri-deps/build-dep.sh zlib` runs build.sh then this, installing the purecap
# static lib + headers into the sysroot so dependent ports (cpython, nginx, …) can link it. Run
# from the built source root (build.sh leaves libz.a + zlib.h + zconf.h there).
set -euo pipefail
PREFIX="${1:-/morello/musl}"

for f in libz.a zlib.h zconf.h; do
    [ -f "$f" ] || { echo "ERROR: expected build artifact '$f' not found — run build.sh first" >&2; exit 1; }
done

install -d "$PREFIX/lib" "$PREFIX/include"
install -m 644 libz.a "$PREFIX/lib/"
install -m 644 zlib.h zconf.h "$PREFIX/include/"
echo "zlib: installed libz.a + headers to $PREFIX"
