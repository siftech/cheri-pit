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

# build-dep.sh — GENERIC dependency provider for previously-ported CHERI libraries.
#
#   /opt/cheri-deps/build-dep.sh <name> [PREFIX]
#
# Builds the port <name> from its baked recipe and installs it into the purecap sysroot so a
# dependent port can link it. Single source of truth = the committed port recipe, baked into the
# base at /opt/cheri-deps/recipes/<name>/ (repo + ref + cherilinux.patch + build.sh + install.sh).
#
# This ONE script serves every library — a newly-ported library self-registers just by shipping a
# projects/<name>/install.sh (which is what causes the base to bake its recipe); no per-lib script
# and no infra/ edit are ever needed. See docs + infra/README.md.
#
# Consumers call it from their Dockerfile, e.g.:  RUN /opt/cheri-deps/build-dep.sh zlib
set -euo pipefail

NAME="${1:?usage: build-dep.sh <name> [PREFIX]}"
PREFIX="${2:-/morello/musl}"
RECIPE="${CHERI_RECIPES_DIR:-/opt/cheri-deps/recipes}/$NAME"

[ -d "$RECIPE" ] || {
    echo "ERROR: no baked recipe for '$NAME' at $RECIPE." >&2
    echo "       It must be a library port (projects/$NAME with an install.sh) and the base image" >&2
    echo "       must have been rebuilt since that port landed." >&2
    exit 1
}
[ -f "$RECIPE/install.sh" ] || {
    echo "ERROR: recipe '$NAME' has no install.sh — it is not a provider/library." >&2
    exit 1
}

# repo + pinned ref from the baked recipe (sed — the base has no PyYAML).
REPO=$(sed -n 's/^[[:space:]]*repo:[[:space:]]*//p' "$RECIPE/project.yaml" | head -1 | tr -d '"' | tr -d '[:space:]')
REF=$( sed -n 's/^[[:space:]]*ref:[[:space:]]*//p'  "$RECIPE/project.yaml" | head -1 | tr -d '"' | tr -d '[:space:]')
[ -n "$REPO" ] && [ -n "$REF" ] || { echo "ERROR: could not read repo/ref from $RECIPE/project.yaml" >&2; exit 1; }

echo "=== build-dep: $NAME @ ${REF:0:12} -> $PREFIX ==="
src="$(mktemp -d)"
trap 'rm -rf "$src"' EXIT

git clone "$REPO" "$src/$NAME"
git -C "$src/$NAME" checkout --quiet "$REF"
if [ -s "$RECIPE/cherilinux.patch" ]; then
    git -C "$src/$NAME" apply "$RECIPE/cherilinux.patch"
    echo "build-dep: applied $NAME cherilinux.patch"
fi

cd "$src/$NAME"
# Build with the port's OWN recipe (the exact validated build), then install to the sysroot.
bash "$RECIPE/build.sh"
bash "$RECIPE/install.sh" "$PREFIX"
echo "=== build-dep: $NAME installed to $PREFIX ==="
