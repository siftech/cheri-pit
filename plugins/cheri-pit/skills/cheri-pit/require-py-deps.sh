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

# require-py-deps.sh — preflight for the Python validation substrate.
#
# scripts/ci/validate_port.py needs PyYAML + jsonschema; convergence.py needs PyYAML. When they
# are absent, python3 exits non-zero on ImportError, which callers used to read as "the artifact
# is invalid" or (worse) swallowed entirely. This gives that case its OWN exit code so a missing
# dependency can never masquerade as a schema violation.
#
# Exit codes:  0 = deps present   3 = deps missing
# (1 = invalid artifact and 2 = usage/env error belong to the callers; 3 is reserved here.)

set -uo pipefail

MISSING=""
python3 -c 'import yaml'       2>/dev/null || MISSING="python3-yaml"
python3 -c 'import jsonschema' 2>/dev/null || MISSING="${MISSING:+$MISSING }python3-jsonschema"

if [ -n "$MISSING" ]; then
    {
        echo "ERROR: cheri-pit validation is unavailable — missing Python module(s): $MISSING"
        echo "       This is a DEPENDENCY problem, not a problem with the artifact being checked."
        echo "       In the dev container these ship in the base image; rebuild it:"
        echo "         docker compose build cheri-linux && docker compose build dev"
        echo "       Elsewhere:  pip3 install pyyaml jsonschema"
    } >&2
    exit 3
fi

exit 0
