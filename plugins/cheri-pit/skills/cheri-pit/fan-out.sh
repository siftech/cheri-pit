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

# fan-out.sh — create (or remove) one git worktree per partition for parallel build-fixers.
#
# Worktree N is <scratch-tree>-fixer-N (a sibling of the scratch tree, e.g. _work/zlib-fixer-0),
# checked out detached at the scratch tree's HEAD. That HEAD is the base apply-partitions.sh diffs
# each worktree against, so the scratch tree must have no uncommitted tracked changes: a fixer
# would not see them, and the merged result would silently mix two bases.
#
# Usage: fan-out.sh <scratch-tree> <triage-partition.json>            create the worktrees
#        fan-out.sh --remove <scratch-tree> <triage-partition.json>   remove them (after
#                                                                     apply-partitions.sh has
#                                                                     saved each patch)
# Prints BASE: <sha> and one WORKTREE: <id> <path> per partition (REMOVED: on --remove).
# Exit: 0 = done, 1 = refused (dirty scratch tree, or a worktree already exists),
#       2 = usage/environment error.

set -uo pipefail

REMOVE=0
if [ "${1:-}" = "--remove" ]; then REMOVE=1; shift; fi
if [ "$#" -ne 2 ]; then
    echo "Usage: fan-out.sh [--remove] <scratch-tree> <triage-partition.json>" >&2
    exit 2
fi
TREE="$1"
PARTITION_JSON="$2"

git -C "$TREE" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || { echo "ERROR: not a git work tree: $TREE" >&2; exit 2; }
[ -f "$PARTITION_JSON" ] || { echo "ERROR: partition file not found: $PARTITION_JSON" >&2; exit 2; }

PARTS=$(python3 -c '
import json,sys
print(len(json.load(open(sys.argv[1])).get("partitions") or []))
' "$PARTITION_JSON" 2>/dev/null) || { echo "ERROR: could not read partitions from $PARTITION_JSON" >&2; exit 2; }
if [ "$PARTS" -lt 1 ]; then
    echo "ERROR: $PARTITION_JSON declares no partitions; there is nothing to fan out." >&2
    exit 2
fi

TREE_ABS="$(cd "$TREE" && pwd)"
PARENT="$(dirname "$TREE_ABS")"
NAME="$(basename "$TREE_ABS")"

if [ "$REMOVE" -eq 1 ]; then
    for ((N=0; N<PARTS; N++)); do
        WT="$PARENT/${NAME}-fixer-${N}"
        [ -e "$WT" ] || continue
        # --force: the fixer's edits are still uncommitted there; apply-partitions.sh has
        # already saved them as ${NAME}-fixer-${N}.patch.
        git -C "$TREE_ABS" worktree remove --force "$WT" \
            || { echo "ERROR: could not remove worktree $WT" >&2; exit 2; }
        echo "REMOVED: $N $WT"
    done
    git -C "$TREE_ABS" worktree prune
    exit 0
fi

DIRTY=$(git -C "$TREE_ABS" status --porcelain --untracked-files=no)
if [ -n "$DIRTY" ]; then
    echo "REFUSED: $TREE has uncommitted tracked changes; the fixers' worktrees would not include them:"
    echo "$DIRTY" | head -20 | sed 's/^/  /'
    echo "Commit them first (git -C $TREE add -u && git -C $TREE commit -m \"CHERI-WIP: ...\")."
    exit 1
fi
for ((N=0; N<PARTS; N++)); do
    WT="$PARENT/${NAME}-fixer-${N}"
    if [ -e "$WT" ]; then
        echo "REFUSED: $WT already exists (a previous fan-out was not cleaned up)."
        echo "Run: bash fan-out.sh --remove $TREE $PARTITION_JSON"
        exit 1
    fi
done

BASE=$(git -C "$TREE_ABS" rev-parse HEAD)
echo "BASE: $BASE"
for ((N=0; N<PARTS; N++)); do
    WT="$PARENT/${NAME}-fixer-${N}"
    git -C "$TREE_ABS" worktree add --quiet --detach "$WT" "$BASE" \
        || { echo "ERROR: could not create worktree $WT" >&2; exit 2; }
    echo "WORKTREE: $N $WT"
done
exit 0
