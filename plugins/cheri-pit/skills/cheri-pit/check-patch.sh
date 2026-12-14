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

# check-patch.sh — Phase 6 gate: does projects/<name>/cherilinux.patch reproduce the scratch
# tree's source changes against the pinned ref?
#
# An empty patch passes only when the scratch tree has no source changes (a port that needed
# none); over a modified tree it means the diff was lost, and fails. A non-empty patch must
# apply cleanly at the pinned ref.
#
# Usage: check-patch.sh <target-name> <pinned-ref>     (run from the repo root)
# Prints PATCH_CHECK: <rc> as its last line. Exit: 0 = pass, 1 = fail, 2 = usage/environment.

set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: check-patch.sh <target-name> <pinned-ref>" >&2
    exit 2
fi
NAME="$1"; REF="$2"
PATCH="$PWD/projects/$NAME/cherilinux.patch"
SCRATCH="_work/$NAME"

result() { echo "PATCH_CHECK: $1"; exit "$1"; }

[ -d "$SCRATCH/.git" ] || [ -f "$SCRATCH/.git" ] || { echo "ERROR: no scratch tree at $SCRATCH" >&2; exit 2; }
git -C "$SCRATCH" rev-parse --verify --quiet "$REF^{commit}" >/dev/null \
    || { echo "ERROR: pinned ref $REF not found in $SCRATCH" >&2; exit 2; }
[ -f "$PATCH" ] || { echo "FAIL: $PATCH does not exist"; result 1; }

# New files are only in the patch if they were `git add`ed. Warn (build artifacts look the same).
UNTRACKED=$(git -C "$SCRATCH" ls-files --others --exclude-standard | head -20)
if [ -n "$UNTRACKED" ]; then
    echo "WARNING: untracked, non-ignored files in $SCRATCH are NOT in the patch:"
    echo "$UNTRACKED" | sed 's/^/  /'
fi

if [ ! -s "$PATCH" ]; then
    if git -C "$SCRATCH" diff --quiet "$REF" --; then
        echo "OK: empty patch, and $SCRATCH has no source changes vs $REF (a port that needed none)."
        result 0
    fi
    echo "FAIL: cherilinux.patch is EMPTY but $SCRATCH differs from $REF — the patch lost changes:"
    git -C "$SCRATCH" diff --stat "$REF" -- | tail -5 | sed 's/^/  /'
    result 1
fi

# Apply in a disposable worktree; never touches the scratch tree.
WTDIR=$(mktemp -d)
git -C "$SCRATCH" worktree add --detach "$WTDIR" "$REF" >/dev/null 2>&1 \
    || { rm -rf "$WTDIR"; echo "ERROR: could not create a worktree at $REF" >&2; exit 2; }
git -C "$WTDIR" apply --check "$PATCH" 2>&1
RC=$?
git -C "$SCRATCH" worktree remove --force "$WTDIR" >/dev/null 2>&1
rm -rf "$WTDIR"
[ "$RC" -eq 0 ] && result 0
echo "FAIL: cherilinux.patch does not apply cleanly at $REF (git apply rc=$RC)."
result 1
