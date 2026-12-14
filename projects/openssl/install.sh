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

# openssl — install step for the dependency-provider mechanism.
#
# Presence of this file marks openssl as a reusable library (kind: library): the base bakes its
# recipe and `/opt/cheri-deps/build-dep.sh openssl` runs build.sh then this, installing the purecap
# static libs + headers into the sysroot for dependent ports (nginx, …). Run from the built source
# root. build.sh's Configure sets no --prefix, so we copy the dev artifacts explicitly (the subset
# `make install_dev` would place: static libs + public headers; no docs/man/pkgconfig needed for
# static linking).
set -euo pipefail
PREFIX="${1:-/morello/musl}"

for f in libcrypto.a libssl.a; do
    [ -f "$f" ] || { echo "ERROR: expected build artifact '$f' not found — run build.sh first" >&2; exit 1; }
done
[ -d include/openssl ] || { echo "ERROR: include/openssl not found — run build.sh first" >&2; exit 1; }

install -d "$PREFIX/lib" "$PREFIX/include/openssl"
install -m 644 libcrypto.a libssl.a "$PREFIX/lib/"
# Public + Configure-generated headers (configuration.h, opensslconf.h, …) all live here.
cp -a include/openssl/. "$PREFIX/include/openssl/"
echo "openssl: installed libcrypto.a + libssl.a + headers to $PREFIX"
