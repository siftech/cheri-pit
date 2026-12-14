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

# partition.sh — deterministic build-fixer partitioner. Wraps partition.py: reads a triage
# error inventory and writes a file-disjoint partition. Same input => byte-identical output.
# The triage agent runs this after emitting errors-by-file.json; the supervisor then reads
# the validated triage-partition.json (never the agent's chat output).
#
# Usage: partition.sh <errors-by-file.json> <out triage-partition.json>

set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: partition.sh <errors-by-file.json> <out triage-partition.json>" >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$HERE/partition.py" "$1" "$2"
