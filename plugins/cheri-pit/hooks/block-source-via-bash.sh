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

# PreToolUse hook (Bash): Block supervisor from reading source code via shell commands
INPUT=$(cat)
CMD=$(echo "$INPUT" | jq -r '.tool_input.command // ""')
if echo "$CMD" | grep -qE '(cat|head|tail|less|more)\s+\S+\.(c|h|cpp|hpp|cc|cxx|C|H|S|s|asm)\b'; then
  echo "BLOCKED: The supervisor must not read source code files via shell commands. Re-dispatch the Build-Fixer or Test-Fixer sub-agent." >&2
  exit 2
fi
exit 0
