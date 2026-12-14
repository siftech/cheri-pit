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

# triage.sh — Phase 4 triage in one command: build, inventory, partition, check, validate.
#
# The triage agent used to do this in about eight hand-typed steps: build, grep, a retyped
# inventory heredoc, partition.sh, two validations. It had maxTurns: 8 and spent its first turns
# reading the AP table and all of port-notes. Two runs hit the limit before writing any handoff
# file, and a third wrote the inventory but never partitioned it. Now the first command writes
# both handoff files. Categorizing is the agent's only remaining work, and a re-run with
# --reuse-log folds its ap-categories.json in.
#
# Usage: triage.sh <target-name> [--reuse-log]        (run from the repo root)
#   Builds from the source root, as the Dockerfile does, into <target-name>-build.log.
#   --reuse-log skips the build and re-reads that log. Use it after writing
#   _work/<target-name>/ap-categories.json.
# Writes _work/<target-name>/errors-by-file.json and _work/<target-name>/triage-partition.json.
# Prints BUILD_EXIT, the inventory summary, STRATEGY / PARALLELISM, and TRIAGE: ok|invalid.
# Exit: 0 = both handoffs written and valid, 1 = a handoff failed validation or the partition
#       invariant, 2 = usage/environment error. A failing build is expected and is not an error.

set -uo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || { [ "$#" -eq 2 ] && [ "$2" != "--reuse-log" ]; }; then
    echo "Usage: triage.sh <target-name> [--reuse-log]" >&2
    exit 2
fi
NAME="$1"
REUSE="${2:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TREE="_work/$NAME"
LOG="${NAME}-build.log"
INV="$TREE/errors-by-file.json"
PART="$TREE/triage-partition.json"

[ -d "$TREE" ] || { echo "ERROR: scratch tree $TREE not found (run from the repo root)" >&2; exit 2; }
[ -f "projects/$NAME/build.sh" ] || { echo "ERROR: projects/$NAME/build.sh not found" >&2; exit 2; }
"$HERE/require-py-deps.sh" || exit 2

if [ -n "$REUSE" ]; then
    [ -f "$LOG" ] || { echo "ERROR: --reuse-log but $LOG does not exist" >&2; exit 2; }
    echo "BUILD_EXIT: reused $LOG"
else
    ( cd "$TREE" && bash "$OLDPWD/projects/$NAME/build.sh" ) > "$LOG" 2>&1
    echo "BUILD_EXIT: $? (log: $LOG)"
fi

python3 "$HERE/triage-inventory.py" "$NAME" "$LOG" "$INV" || exit 2
bash "$HERE/partition.sh" "$INV" "$PART" >/dev/null || { echo "ERROR: partition.sh failed" >&2; exit 2; }
python3 -c '
import json,sys
d=json.load(open(sys.argv[1]))
print("STRATEGY: %s  PARALLELISM: %s  SHARED_HEADERS: %d" % (d["recommended_strategy"],
      d["recommended_parallelism"], len(d["shared_headers"])))
' "$PART"

RC=0
bash "$HERE/validate-handoff.sh" errors-by-file "$INV" || RC=1
bash "$HERE/validate-handoff.sh" triage-partition "$PART" || RC=1
bash "$HERE/check-partition.sh" "$INV" "$PART" || RC=1
echo "ERRORS_BY_FILE: $INV"
echo "TRIAGE_PARTITION: $PART"
if [ "$RC" -eq 0 ]; then echo "TRIAGE: ok"; else echo "TRIAGE: invalid"; fi
exit "$RC"
