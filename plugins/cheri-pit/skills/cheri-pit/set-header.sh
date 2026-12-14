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

# set-header.sh — set top-level scalar fields in a port-notes YAML header, in place.
#
# Wraps set-header.py. Use this for every header edit; it writes in place, preserving the
# file's permissions.
#
# Usage:
#   set-header.sh <port-notes> key=value [key=value ...]
#   set-header.sh projects/<name>/port-notes.md build_fixer_dispatches+=1 last_agent=build-fixer
#
# Exit 0 = written, 1 = file not writable, 2 = usage/parse error, 3 = Python deps missing.

set -uo pipefail

if [ "$#" -lt 2 ]; then
    echo "Usage: set-header.sh <port-notes> key=value [key+=N ...]" >&2
    exit 2
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/require-py-deps.sh" || exit $?

exec python3 "$HERE/set-header.py" "$@"
