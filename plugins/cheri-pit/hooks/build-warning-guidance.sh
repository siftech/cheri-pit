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

# PostToolUse hook (Bash): Inject targeted anti-pattern references when CHERI build warnings are detected.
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
OUTPUT=$(hook_output "$INPUT")

# Only compiler diagnostics count ("file:line:col: warning: ..."), not the same words appearing in
# source or scripts being read.
OUTPUT=$(echo "$OUTPUT" | grep -E '^[^[:space:]:]+:[0-9]+:[0-9]+: warning: ')
if ! echo "$OUTPUT" | grep -qE 'warning:.*(cheri|capability|provenance)'; then
    exit 0
fi

# Categorize warnings and inject relevant AP IDs
GUIDANCE=""

if echo "$OUTPUT" | grep -q 'warning:.*cheri-capability-misuse'; then
    GUIDANCE="${GUIDANCE}CHERI capability-misuse warnings detected. Key patterns: AP01 (ptr-int cast), AP02 (union type-pun), AP09 (NULL cast), AP15 (bit-tagging), AP33 (ptr-type-tagging), AP34 (serialized offsets), AP39 (fundamental type). "
fi

if echo "$OUTPUT" | grep -q 'warning:.*cheri-provenance'; then
    GUIDANCE="${GUIDANCE}CHERI provenance warnings detected. Key patterns: AP03 (alignment via int cast), AP04 (const-strip roundtrip). Use __builtin_align_up/down and derive from mutable source. "
fi

if echo "$OUTPUT" | grep -q 'warning:.*cheri[^-]'; then
    GUIDANCE="${GUIDANCE}General CHERI warnings detected. Check AP table at guide/src/ap-table.md for specific patterns. "
fi

if echo "$OUTPUT" | grep -q 'warning:.*format'; then
    GUIDANCE="${GUIDANCE}Format warnings with pointer types. See AP07: use %p for pointers, %tx for ptrdiff_t. "
fi

if [ -n "$GUIDANCE" ]; then
    emit_context PostToolUse "${GUIDANCE}Read: guide/src/anti-patterns-compile.md for detailed fixes."
fi

exit 0
