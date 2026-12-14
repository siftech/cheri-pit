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

# PostToolUse hook (Bash): After build commands that likely produce binaries,
# check for morello_elf verification and inject a reminder if it wasn't done.
#
# Triggers on: make, cmake --build, clang (with -o flag), build.sh
# Does NOT block — only injects guidance.
#
# Registered in SKILL.md (--scope supervisor) and hooks/hooks.json (--scope subagent);
# see emit-context.sh.

. "$(dirname "${BASH_SOURCE[0]}")/emit-context.sh"
INPUT=$(cat)
AGENT=$(hook_scope_agent "$INPUT" "$(hook_scope "$@")")
case "$AGENT" in
    supervisor|cheri-build-fixer|cheri-test-fixer|cheri-validator) ;;
    *) exit 0 ;;
esac
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null)
OUTPUT=$(hook_output "$INPUT")

# Only check successful builds. The payload has no exit code, so judge from the output.
if [ "$(echo "$INPUT" | jq -r '.tool_response.interrupted // false' 2>/dev/null)" = "true" ] \
   || echo "$OUTPUT" | grep -qE 'error:|\*\*\* .*Error [0-9]+'; then
    exit 0
fi

# Detect a build actually being run (not a command that merely names one)
IS_BUILD=false
if cmd_runs "$COMMAND" 'make|gmake|ninja|build\.sh' || cmd_runs "$COMMAND" 'cmake[[:space:]]+--build'; then
    IS_BUILD=true
elif cmd_runs "$COMMAND" 'clang|clang\+\+' && echo "$COMMAND" | grep -q -- '-o '; then
    # Only if it has -o flag (producing a binary, not just compiling)
    IS_BUILD=true
fi

if [ "$IS_BUILD" != "true" ]; then
    exit 0
fi

# Check if the output already contains morello_elf verification
if echo "$OUTPUT" | grep -q 'EF_AARCH64_CHERI_PURECAP'; then
    exit 0
fi

# Check if morello_elf was part of the command itself
if echo "$COMMAND" | grep -q 'morello_elf'; then
    exit 0
fi

emit_context PostToolUse "Build command completed successfully. REMINDER: Verify the output binary is purecap with '/morello/bin/morello_elf <binary>'. It must show EF_AARCH64_CHERI_PURECAP. A binary that compiles without errors but lacks purecap flags is NOT a valid CHERI port."
exit 0
