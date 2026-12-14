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

# PostToolUse hook (Bash): Warn when build/test script output is large (context exhaustion risk)
#
# Registered in SKILL.md (--scope supervisor) and hooks/hooks.json (--scope subagent);
# see emit-context.sh.
. "$(dirname "${BASH_SOURCE[0]}")/emit-context.sh"
INPUT=$(cat)
AGENT=$(hook_scope_agent "$INPUT" "$(hook_scope "$@")")
[ -n "$AGENT" ] || exit 0
CMD=$(echo "$INPUT" | jq -r '.tool_input.command // ""')
OUTPUT=$(hook_output "$INPUT")
LINE_COUNT=$(echo "$OUTPUT" | wc -l)
if cmd_runs "$CMD" '(build|test|prepare)\.sh' && [ "$LINE_COUNT" -gt 50 ]; then
  emit_context PostToolUse "Large output detected from a build/test script (over 50 lines dumped into context). Always redirect script output to a log file: 'bash script.sh > logfile.log 2>&1' — then use grep for summaries. This prevents context window exhaustion."
  exit 0
fi
exit 0
