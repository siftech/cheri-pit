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

# commit-deliverables.sh — commit and tag a port's deliverables with the canonical identity.
#
# Usage:
#   commit-deliverables.sh recipe <target-name>
#   commit-deliverables.sh guide  <target-name>
#
# Exit 0 = committed and tagged, 1 = nothing staged / git refused, 2 = usage or environment error.

set -uo pipefail

AUTHOR="CHERI-PIT <noreply@sift.net>"

if [ "$#" -ne 2 ] || { [ "$1" != "recipe" ] && [ "$1" != "guide" ]; }; then
    echo "Usage: commit-deliverables.sh <recipe|guide> <target-name>" >&2
    exit 2
fi
MODE="$1"
TARGET="$2"

REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$REPO" || { echo "ERROR: cannot cd to repo root: $REPO" >&2; exit 2; }

[ -f guide/VERSION ] || { echo "ERROR: guide/VERSION not found under $REPO" >&2; exit 2; }
GUIDE_VERSION="$(tr -d '[:space:]' < guide/VERSION)"
[ -n "$GUIDE_VERSION" ] || { echo "ERROR: guide/VERSION is empty" >&2; exit 2; }

if [ "$MODE" = "recipe" ]; then
    [ -d "projects/$TARGET" ] || { echo "ERROR: projects/$TARGET does not exist" >&2; exit 2; }
    git add "projects/$TARGET/" || exit 1
    PATHSPEC="projects/$TARGET/"
    TAG="ports-v${GUIDE_VERSION}"
    TAG_MSG="Port: ${TARGET}"
    SUBJECT="Add CHERI purecap port: ${TARGET}"
    BODY="project.yaml, Dockerfile, cherilinux.patch, build/test scripts, and PATCHES.md for the
CHERI purecap port. Reproducible via: docker build projects/${TARGET}/.
See PATCHES.md for per-file change documentation."
else
    git add guide/ || exit 1
    PATHSPEC="guide/"
    TAG="guide-v${GUIDE_VERSION}"
    TAG_MSG="Guide v${GUIDE_VERSION} — ${TARGET} port"
    SUBJECT="Update CHERI porting guide to v${GUIDE_VERSION}"
    BODY="Anti-patterns, corrections, and project notes from the ${TARGET} port.
See guide/src/ chapter diffs for details."
fi

if git diff --cached --quiet -- "$PATHSPEC"; then
    echo "ERROR: nothing staged under $PATHSPEC — refusing to create an empty commit." >&2
    exit 1
fi

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "ERROR: tag $TAG already exists. Run bump-version.sh (it skips taken versions), then re-run." >&2
    exit 1
fi

git commit -s --author="$AUTHOR" -m "$SUBJECT" -m "$BODY" || exit 1
git tag -a "$TAG" -m "$TAG_MSG" || exit 1

echo "COMMITTED: $(git rev-parse --short HEAD) as \"$AUTHOR\" (DCO signed)"
echo "TAGGED: $TAG"
exit 0
