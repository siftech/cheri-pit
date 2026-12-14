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

# bump-version.sh — Phase 8: set guide/VERSION to the next patch version whose tags are free.
#
# Replaces an inline `cut -d. -f3` / `PATCH + 1` block in cheri-guide-updater.md, which had two
# silent failure modes:
#   - It ignored existing tags. Port branches are tagged ports-v<V>/guide-v<V> before they merge,
#     so the next port on another branch computed a version that was already taken.
#     commit-deliverables.sh then refused to tag it (micropython: 1.0.40 and 1.0.41 were on
#     unmerged zlib branches).
#   - It incremented the working file, so a re-dispatched guide-updater bumped twice.
# This script counts from the COMMITTED guide/VERSION at HEAD, so re-running it gives the same
# answer. It skips every version whose ports-v or guide-v tag exists in the local repository.
# Only local tags are consulted: a tag that exists only on a remote is caught by
# commit-deliverables.sh at tag time.
#
# Usage: bump-version.sh        (in the repo, or with CLAUDE_PROJECT_DIR set)
# Prints SKIPPED: <v> (<tag> exists) for each taken version, then VERSION_BUMPED: <old> → <new>.
# Exit 0 = guide/VERSION written, 2 = usage or environment error.

set -uo pipefail

if [ "$#" -ne 0 ]; then
    echo "Usage: bump-version.sh" >&2
    exit 2
fi

REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$REPO" || { echo "ERROR: cannot cd to repo root: $REPO" >&2; exit 2; }
[ -f guide/VERSION ] || { echo "ERROR: guide/VERSION not found under $REPO" >&2; exit 2; }

if BASE=$(git show HEAD:guide/VERSION 2>/dev/null); then
    BASE=$(printf '%s' "$BASE" | tr -d '[:space:]')
else
    BASE=$(tr -d '[:space:]' < guide/VERSION)      # not committed yet: the file is the base
fi
if ! [[ "$BASE" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    echo "ERROR: guide/VERSION base '$BASE' is not MAJOR.MINOR.PATCH" >&2
    exit 2
fi
MAJOR="${BASH_REMATCH[1]}"; MINOR="${BASH_REMATCH[2]}"; PATCH="${BASH_REMATCH[3]}"

taken() {
    local t
    for t in "ports-v$1" "guide-v$1"; do
        if git rev-parse -q --verify "refs/tags/$t" >/dev/null; then
            echo "$t"
            return 0
        fi
    done
    return 1
}

while :; do
    PATCH=$((PATCH + 1))
    NEW="${MAJOR}.${MINOR}.${PATCH}"
    if TAG=$(taken "$NEW"); then
        echo "SKIPPED: $NEW ($TAG exists)"
        continue
    fi
    break
done

printf '%s\n' "$NEW" > guide/VERSION
echo "VERSION_BUMPED: $BASE → $NEW"
exit 0
