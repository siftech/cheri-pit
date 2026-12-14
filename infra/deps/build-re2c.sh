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

# build-re2c.sh — Build and install re2c, a scanner generator needed at BUILD TIME by some
# projects (e.g. PHP buildconf). This is a HOST tool, not a purecap library — it is built for
# the container's native architecture and installed to /usr/local.
#
# Usage: build-re2c.sh [VERSION] [PREFIX]
#   VERSION  re2c release (default 3.1)
#   PREFIX   install prefix (default /usr/local)
set -euo pipefail

VERSION="${1:-3.1}"
PREFIX="${2:-/usr/local}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

curl -fsSL "https://github.com/skvadrik/re2c/releases/download/${VERSION}/re2c-${VERSION}.tar.xz" -o re2c.tar.xz
tar xf re2c.tar.xz
cd "re2c-${VERSION}"

./configure --prefix="$PREFIX"
make -j"$(nproc)"
make install
echo "re2c ${VERSION} installed to ${PREFIX}"
