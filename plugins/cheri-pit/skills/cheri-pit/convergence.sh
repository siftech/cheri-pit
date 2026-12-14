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

# convergence.sh — wrapper over convergence.py. Prints the fix-loop convergence decision for a
# phase (CONTINUE / REPLAN / ESCALATE:replans-exhausted) on stdout, with detail on stderr. The
# supervisor calls this each FAIL cycle to decide continue-vs-re-plan-vs-escalate; the
# enforce-replan-checkpoint hook runs the same logic as a backstop. It is NOT an attempt cap.
#
# Usage: convergence.sh <port-notes.md> <build|test>

set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: convergence.sh <port-notes.md> <build|test>" >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/require-py-deps.sh" || exit $?    # exit 3 = deps missing, never a convergence verdict

exec python3 "$HERE/convergence.py" "$1" "$2"
