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

# test.sh — run the project's own test suite on CHERI purecap (Morello hardware).
# Run from the built source root. Must NOT reduce scope, skip tests, or append `|| true`.
# A valid port has ZERO CHERI faults (no SIGPROT si_code 0xa/0xc/0xd).
set -euo pipefail

# --- Replace with the project's real test invocation ----------------------------------------
#   make check
#   ./run-tests.sh
#   ctest --test-dir build
echo "EXAMPLE: replace test.sh with the real test commands for this project." >&2
exit 1
