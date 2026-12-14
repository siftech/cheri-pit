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

# jemalloc — install step for the dependency-provider mechanism.
#
# jemalloc is a LIBRARY port: this file is its self-registration marker. Its presence makes
# project.yaml `kind: library`, causes the cheri-linux base to bake this recipe into
# /opt/cheri-deps/recipes/, and lets a dependent port (e.g. redis) install the purecap jemalloc
# with:   RUN /opt/cheri-deps/build-dep.sh jemalloc
# build-dep.sh runs build.sh first, then this script, from the built source root.
#
# Installs the purecap static + shared libraries and the single public header
# (<jemalloc/jemalloc.h>, which is what applications #include) into $PREFIX (the purecap sysroot).
# We copy the exact artifacts build.sh produced rather than `make install`, because build.sh's
# configure sets no --prefix (it would default to /usr/local).
set -euo pipefail
PREFIX="${1:-/morello/musl}"

# Fail early if build.sh hasn't produced the artifacts yet.
for f in lib/libjemalloc.a lib/libjemalloc.so.2 include/jemalloc/jemalloc.h; do
    [ -f "$f" ] || { echo "ERROR: expected build artifact '$f' not found — run build.sh first" >&2; exit 1; }
done

install -d "$PREFIX/lib" "$PREFIX/include/jemalloc"

# Static archives: the plain archive and the PIC archive (if present).
install -m 644 lib/libjemalloc.a "$PREFIX/lib/"
[ -f lib/libjemalloc_pic.a ] && install -m 644 lib/libjemalloc_pic.a "$PREFIX/lib/"

# Shared library + the unversioned development symlink dependents link with (-ljemalloc).
install -m 755 lib/libjemalloc.so.2 "$PREFIX/lib/"
ln -sf libjemalloc.so.2 "$PREFIX/lib/libjemalloc.so"

# Single concatenated public header applications include as <jemalloc/jemalloc.h>.
install -m 644 include/jemalloc/jemalloc.h "$PREFIX/include/jemalloc/"

echo "jemalloc: installed to $PREFIX (lib/libjemalloc.a, lib/libjemalloc.so.2, include/jemalloc/jemalloc.h)"
