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

# kb-query.sh — Extract content from the CHERI Porting Guide by anti-pattern ID,
# project name, or keyword. Works against the multi-file mdBook source under guide/src/.
#
# Usage:
#   kb-query.sh --pattern AP07        # one anti-pattern's full section (matches "## AP07:")
#   kb-query.sh --project nginx       # a project's lessons section from project-notes
#   kb-query.sh --keyword alignment   # keyword search across all chapters
#
# Guide location is resolved in this order:
#   1. $CHERI_GUIDE_DIR                              (explicit override)
#   2. $CLAUDE_PROJECT_DIR/guide/src                 (working inside the repo)
#   3. <script>/../../../../guide/src                (repo layout, no env var)
#   4. $CLAUDE_PLUGIN_ROOT/guide/src                 (standalone plugin install w/ bundled guide)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

resolve_guide() {
    local candidates=()
    [ -n "${CHERI_GUIDE_DIR:-}" ]    && candidates+=("$CHERI_GUIDE_DIR")
    [ -n "${CLAUDE_PROJECT_DIR:-}" ] && candidates+=("$CLAUDE_PROJECT_DIR/guide/src")
    candidates+=("$SCRIPT_DIR/../../../../guide/src")
    [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && candidates+=("$CLAUDE_PLUGIN_ROOT/guide/src")
    for c in "${candidates[@]}"; do
        if [ -d "$c" ] && [ -f "$c/ap-table.md" ]; then
            ( cd "$c" && pwd )
            return 0
        fi
    done
    return 1
}

if ! GUIDE_DIR="$(resolve_guide)"; then
    echo "ERROR: CHERI Porting Guide not found. Set CHERI_GUIDE_DIR to the guide/src directory." >&2
    exit 1
fi

PROJECT_NOTES="$GUIDE_DIR/project-notes.md"

usage() {
    echo "Usage: $0 --pattern AP<NN> | --project <name> | --keyword <term>" >&2
    exit 1
}

[ $# -lt 2 ] && usage
MODE="$1"
QUERY="$2"

case "$MODE" in
    --pattern)
        # Normalize AP7 / AP07 -> AP07 (two digits)
        AP_ID="$(echo "$QUERY" | sed -E 's/^[Aa][Pp]0*([0-9]+)$/\1/')"
        if ! [[ "$AP_ID" =~ ^[0-9]+$ ]]; then
            echo "ERROR: Invalid pattern ID '$QUERY'. Use e.g. AP07." >&2
            exit 1
        fi
        AP_ID="$(printf 'AP%02d' "$AP_ID")"
        # Find the chapter file containing "## AP07:" and print that section
        # (from the heading to the next "## " heading or EOF).
        found=0
        for f in "$GUIDE_DIR"/anti-patterns-compile.md "$GUIDE_DIR"/anti-patterns-runtime.md \
                 "$GUIDE_DIR"/anti-patterns-subobject.md; do
            [ -f "$f" ] || continue
            if grep -qE "^## ${AP_ID}:" "$f"; then
                awk -v ap="^## ${AP_ID}:" '
                    $0 ~ ap { printing=1; print; next }
                    /^## / && printing { exit }
                    printing { print }
                ' "$f"
                found=1
                break
            fi
        done
        if [ "$found" -eq 0 ]; then
            echo "No section found for ${AP_ID}. Quick-reference row:" >&2
            grep -E "^\| ${AP_ID} " "$GUIDE_DIR/ap-table.md" || \
                echo "(${AP_ID} not in the quick-reference table either)" >&2
            exit 1
        fi
        ;;
    --project)
        # Match "### <project-name>" section in project-notes.md (case-insensitive substring)
        awk -v proj="$QUERY" '
            BEGIN { IGNORECASE=1 }
            /^### / {
                if (printing) exit
                if (index(tolower($0), tolower(proj)) > 0) { printing=1; print; next }
            }
            /^## [^#]/ && printing { exit }
            printing { print }
        ' "$PROJECT_NOTES"
        ;;
    --keyword)
        # Search all chapters; print "file > section" headers + matching lines.
        for f in "$GUIDE_DIR"/*.md; do
            base="$(basename "$f")"
            awk -v kw="$QUERY" -v file="$base" '
                BEGIN { IGNORECASE=1 }
                /^#{2,3} / { section=$0; printed=0 }
                index(tolower($0), tolower(kw)) > 0 {
                    if (!printed && section != "") { print "\n[" file "] " section; printed=1 }
                    print $0
                }
            ' "$f"
        done
        ;;
    *)
        usage
        ;;
esac
