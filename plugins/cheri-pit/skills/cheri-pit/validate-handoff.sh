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

# validate-handoff.sh — validate a structured cross-agent handoff file against its schema.
# The supervisor calls this after an agent returns, then READS the validated JSON instead of
# parsing the agent's chat output. Single logic source: scripts/ci/validate_port.py.
#
# Usage: validate-handoff.sh <schema-name> <path>
#   schema-name ∈ {plan, triage-partition, errors-by-file, preflight, ap-sites}
# Exit: 0 = valid, 1 = invalid/missing, 2 = usage/environment error.

set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: validate-handoff.sh <plan|triage-partition|errors-by-file|preflight|ap-sites> <path>" >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/require-py-deps.sh" || exit $?    # exit 3 = deps missing, never "artifact invalid"

REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
VALIDATOR="$REPO/scripts/ci/validate_port.py"

if [ ! -f "$VALIDATOR" ]; then
    echo "ERROR: validator not found at $VALIDATOR (is CLAUDE_PROJECT_DIR set to the repo root?)" >&2
    exit 2
fi

exec python3 "$VALIDATOR" --handoff "$1" "$2"
