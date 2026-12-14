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

# PreToolUse hook (Bash): Block reading full log files via any method
INPUT=$(cat)
CMD=$(echo "$INPUT" | jq -r '.tool_input.command // ""')
# Block cat/head/tail/less/more/sed/awk on .log files, and also bare 'grep' without -c/-l that dumps full content
if echo "$CMD" | grep -qE '(cat|head|tail|less|more|sed|awk)\s+.*\.log(\s|$|")'; then
  echo "BLOCKED: Do not read full log files. Use 'grep -c' for counts or 'grep -E pattern | head' for summaries. If you need to diagnose log contents, re-dispatch the appropriate sub-agent." >&2
  exit 2
fi
exit 0
