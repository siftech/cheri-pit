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

# PreToolUse hook (Bash): Block supervisor from running debugging tools
INPUT=$(cat)
CMD=$(echo "$INPUT" | jq -r '.tool_input.command // ""')
if echo "$CMD" | grep -qE '\bgdb\b|\bstrace\b|/morello/gdb/'; then
  echo "BLOCKED: The supervisor must NEVER run GDB or strace. Re-dispatch the Test-Fixer or Build-Fixer sub-agent to diagnose this issue." >&2
  exit 2
fi
exit 0
