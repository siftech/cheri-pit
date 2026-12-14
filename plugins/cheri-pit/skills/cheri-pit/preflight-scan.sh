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

# preflight-scan.sh — deterministic pre-flight anti-pattern scan (wraps preflight-scan.py).
# The scout runs this at Phase 1 over the scratch source tree to seed its anti-pattern scan;
# triage and the fixers read the result to apply canonical fixes proactively. Same source at
# the same ref => identical output.
#
# Usage: preflight-scan.sh <src-root> <pinned-ref-40hex> <out preflight.json>

set -uo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: preflight-scan.sh <src-root> <pinned-ref-40hex> <out preflight.json>" >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$HERE/preflight-scan.py" "$1" "$2" "$3"
