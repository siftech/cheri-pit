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

# apply-partitions.sh — merge the parallel build-fixers' work into the scratch tree, in ascending
# partition-id order.
#
# Each fixer works in the worktree fan-out.sh created, <scratch-tree>-fixer-N. This script
# derives fixer N's patch itself, as `git diff <base>` of that worktree, where <base> is the
# commit the worktree was created at. The diff covers both committed and uncommitted edits. It
# saves the patch as <scratch-tree>-fixer-N.patch, then applies it. The fixers used to write
# their own patch with `cd <worktree> && git diff > <name>-fixer-N.patch`, which put the file
# inside the worktree, one level below where this script looked, and dropped anything the fixer
# had committed.
#
# The partition count is derived from triage-partition.json, the authoritative, schema-validated
# source. (An inline loop in SKILL.md once used an unset $PARTS, so every patch was discarded.)
#
# Usage: apply-partitions.sh <scratch-tree> <triage-partition.json>
#
# Prints PARTITIONS:, one line per partition (MERGED:/EMPTY:/CONFLICT:), APPLIED: n/total and
# FIRST_CONFLICT: (an id, or none). WARNING: lines name edits outside a partition's assigned files
# (still applied) and untracked files (NOT carried by the patch).
#
# Exit 0  — every partition merged (an EMPTY partition made no changes and is reported as such).
# Exit 1  — a partition failed to apply, or its worktree is missing; FIRST_CONFLICT names it.
#           Patches 0..N-1 are applied and left in the tree; per the conflict-recovery protocol
#           the caller commits those and re-fixes partition N onward sequentially. Nothing is
#           skipped.
# Exit 2  — usage/environment error (bad args, missing tree, unreadable partition file).

set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: apply-partitions.sh <scratch-tree> <triage-partition.json>" >&2
    exit 2
fi

TREE="$1"
PARTITION_JSON="$2"

[ -d "$TREE" ]            || { echo "ERROR: scratch tree not found: $TREE" >&2; exit 2; }
[ -f "$PARTITION_JSON" ]  || { echo "ERROR: partition file not found: $PARTITION_JSON" >&2; exit 2; }

# stdlib json only — no third-party imports, so this works even where the validation deps do not.
PARTS=$(python3 -c '
import json,sys
try:
    d = json.load(open(sys.argv[1]))
except Exception as e:
    print("ERR", e, file=sys.stderr); sys.exit(2)
print(len(d.get("partitions") or []))
' "$PARTITION_JSON") || { echo "ERROR: could not read partitions from $PARTITION_JSON" >&2; exit 2; }

if [ "$PARTS" -lt 1 ]; then
    echo "ERROR: triage-partition.json declares $PARTS partitions — nothing to apply." >&2
    echo "       A parallel fan-out with no partitions is a bug upstream, not a no-op." >&2
    exit 2
fi

TREE_ABS="$(cd "$TREE" && pwd)"
PARENT="$(dirname "$TREE_ABS")"
NAME="$(basename "$TREE_ABS")"
HEAD=$(git -C "$TREE_ABS" rev-parse HEAD 2>/dev/null) \
    || { echo "ERROR: not a git work tree: $TREE" >&2; exit 2; }
echo "PARTITIONS: $PARTS"

FIRST_CONFLICT=""
APPLIED=0
for ((N=0; N<PARTS; N++)); do
    WT="$PARENT/${NAME}-fixer-${N}"
    PATCH="$PARENT/${NAME}-fixer-${N}.patch"
    WT_HEAD=$(git -C "$WT" rev-parse HEAD 2>/dev/null)
    if [ ! -d "$WT" ] || [ -z "$WT_HEAD" ]; then
        echo "CONFLICT: fixer-${N} (worktree missing: $WT)" >&2
        FIRST_CONFLICT="$N"
        break
    fi
    if ! BASE=$(git -C "$TREE_ABS" merge-base "$HEAD" "$WT_HEAD"); then
        echo "CONFLICT: fixer-${N} (worktree shares no history with $TREE)" >&2
        FIRST_CONFLICT="$N"
        break
    fi
    if ! git -C "$WT" diff --binary "$BASE" > "$PATCH"; then
        echo "CONFLICT: fixer-${N} (could not diff $WT)" >&2
        FIRST_CONFLICT="$N"
        break
    fi

    ASSIGNED=$(python3 -c '
import json,sys
print("\n".join(json.load(open(sys.argv[1]))["partitions"][int(sys.argv[2])]["files"]))
' "$PARTITION_JSON" "$N")
    CHANGED=$(git -C "$WT" diff --name-only "$BASE")
    OUTSIDE=$(grep -vxF -f <(printf '%s\n' "$ASSIGNED") <<< "$CHANGED" | tr '\n' ' ')
    [ -z "${OUTSIDE// /}" ] || echo "WARNING: fixer-${N} edited files outside its partition (applied anyway): $OUTSIDE"
    UNTRACKED=$(git -C "$WT" ls-files --others --exclude-standard | head -20 | tr '\n' ' ')
    [ -z "$UNTRACKED" ] || echo "WARNING: fixer-${N} left untracked files, NOT in its patch: $UNTRACKED"

    if [ ! -s "$PATCH" ]; then
        echo "EMPTY: fixer-${N} (no changes in $WT)"
        APPLIED=$((APPLIED + 1))
    elif git -C "$TREE_ABS" apply --binary "$PATCH"; then
        echo "MERGED: fixer-${N} ($(grep -c . <<< "$CHANGED") file(s), $PATCH)"
        APPLIED=$((APPLIED + 1))
    else
        echo "CONFLICT: fixer-${N} ($PATCH)" >&2
        FIRST_CONFLICT="$N"
        break
    fi
done

echo "APPLIED: $APPLIED/$PARTS"
if [ -n "$FIRST_CONFLICT" ]; then
    echo "FIRST_CONFLICT: $FIRST_CONFLICT"
    exit 1
fi
echo "FIRST_CONFLICT: none"
exit 0
