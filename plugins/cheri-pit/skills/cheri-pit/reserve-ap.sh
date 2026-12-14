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

# reserve-ap.sh — atomically allocate the next N append-only anti-pattern ids.
# Under an flock on the AP table it reads the current max id, appends one placeholder row per
# new id (claiming the id immediately), and prints the reserved ids. The guide-updater then
# fills each placeholder row in with the real DETECT/SIGNAL/FIX/GUARD content and adds the
# matching `## APNN:` chapter section. Because the claiming write happens inside the lock, two
# concurrent guide-updaters can never receive the same id. check_ap_table.py fails if a
# placeholder is ever left unfilled.
#
# Usage: reserve-ap.sh [count]   (default 1)  ->  prints the reserved ids, one per line

set -euo pipefail

COUNT="${1:-1}"
REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
TABLE="$REPO/guide/src/ap-table.md"
LOCK="$REPO/guide/src/.ap-table.lock"

[ -f "$TABLE" ] || { echo "ERROR: ap-table not found at $TABLE" >&2; exit 2; }

exec 9>"$LOCK"
flock 9   # released when the fd closes on exit

MAX=$(grep -oE '^\| *AP[0-9]{2,}' "$TABLE" | grep -oE '[0-9]+' | sort -n | tail -1)
MAX=${MAX:-0}

for i in $(seq 1 "$COUNT"); do
    N=$(( 10#$MAX + i ))
    ID=$(printf 'AP%02d' "$N")
    printf '| %s | (reserved — guide-updater to fill) | | | | |\n' "$ID" >> "$TABLE"
    echo "$ID"
done
