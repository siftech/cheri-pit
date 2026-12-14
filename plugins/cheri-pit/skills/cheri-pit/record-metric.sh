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

# record-metric.sh — compute the fix-loop goal metric and append it to the convergence ledger.
#
# Wraps record-metric.py. Called by verify-build.sh / verify-test.sh so the ledger becomes a
# by-product of verification rather than something an LLM is asked to narrate in prose.
#
# Usage:
#   record-metric.sh <port-notes> build errors=<n> cheri_warnings=<n>
#   record-metric.sh <port-notes> test  passing=<n> total=<n> faults=<n>
#   record-metric.sh <port-notes> test  counts=unknown faults=<n> exit_code=<n>
#   record-metric.sh <port-notes> residual     (prints the accepted CHERI-warning residual)
#
# Exit 0 = recorded, 2 = usage/parse error, 3 = Python deps missing (never "metric is zero").

set -uo pipefail

if [ "$#" -lt 3 ] && ! { [ "$#" -eq 2 ] && [ "$2" = "residual" ]; }; then
    echo "Usage: record-metric.sh <port-notes> <build|test> key=value ..." >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/require-py-deps.sh" || exit $?

exec python3 "$HERE/record-metric.py" "$@"
