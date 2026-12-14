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

# resume-state.sh — where a --resume run re-enters, and the standard dispatch context it needs.
# Wraps resume-state.py, which documents the decision. Run from the repo root.
#
# Usage: resume-state.sh <target-name> [--cross-compile]
# Prints TARGET_DIR/PROJECT_DIR/PORT_NOTES/PINNED_REF/VERSION/CROSS_COMPILE, one ANOMALY: line per
# inconsistency, then RESUME_ACTION (resume|done|escalate|ask-user), RESUME_PHASE, RESUME_AGENT.
# Exit 0 = state printed, 2 = usage error or no port-notes, 3 = Python deps missing.

set -uo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "Usage: resume-state.sh <target-name> [--cross-compile]" >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/require-py-deps.sh" || exit $?

exec python3 "$HERE/resume-state.py" "$@"
