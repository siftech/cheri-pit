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

# resolve-port-notes.sh — resolve the port-notes path out of a sub-agent dispatch prompt.
#
# Shared by the two Agent-matcher hooks. Replaces two independently broken implementations:
#
#   * enforce-replan-checkpoint.sh extracted with `grep -oP '/[^\s]+port-notes\.md'`, which
#     requires a LEADING SLASH. SKILL.md passes relative paths ("projects/<name>/port-notes.md"),
#     so on "projects/nginx/port-notes.md" that pattern returned "/nginx/port-notes.md" — not a
#     file — and every invocation fell through to `find /workspace ... | head -1`, picking an
#     ARBITRARY one of 30 ports. A convergence backstop gated on another project's series.
#
#   * validate-dispatch-count.sh guarded on one pattern and extracted with a different one, then
#     fell back to `find -name '*-port-notes.md'` — a pre-`projects/` filename with zero matches
#     anywhere in the repo. That hook has been dead since the layout rename.
#
# Rules here: accept absolute OR relative; resolve relative against the repo root; and if the
# prompt carries no usable path, FAIL rather than guess. Guessing is what made the old fallback
# worse than no fallback at all. Uses grep -E (POSIX) rather than -P, which is GNU-only.
#
# Usage:  resolve-port-notes.sh "<prompt text>"
# stdout: absolute path to port-notes.md
# Exit 0 = resolved, 1 = no usable path found (caller should not interfere), 2 = usage error.

set -uo pipefail

if [ "$#" -ne 1 ]; then
    echo "Usage: resolve-port-notes.sh \"<prompt text>\"" >&2
    exit 2
fi

PROMPT="$1"
REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"

# Maximal path-shaped token ending in port-notes.md (absolute or relative).
CANDIDATE=$(printf '%s' "$PROMPT" | grep -oE '[A-Za-z0-9_./~-]*port-notes\.md' | head -1)
[ -n "$CANDIDATE" ] || exit 1

case "$CANDIDATE" in
    /*) RESOLVED="$CANDIDATE" ;;
    *)  RESOLVED="$REPO/$CANDIDATE" ;;
esac

if [ ! -f "$RESOLVED" ]; then
    # One narrow retry: the prompt may name only "<port>/port-notes.md".
    BASE="$(basename "$(dirname "$CANDIDATE")")"
    if [ -n "$BASE" ] && [ -f "$REPO/projects/$BASE/port-notes.md" ]; then
        RESOLVED="$REPO/projects/$BASE/port-notes.md"
    else
        exit 1
    fi
fi

printf '%s\n' "$RESOLVED"
exit 0
