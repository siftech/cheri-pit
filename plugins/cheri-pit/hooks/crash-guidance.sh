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

# PostToolUse hook (Bash): Inject targeted anti-pattern references when crash output is detected.
# Enhanced with si_code-specific guidance for efficient agent dispatch.
#
# Registered in SKILL.md (--scope supervisor) and hooks/hooks.json (--scope subagent);
# see emit-context.sh.
#
# Each si_code branch lists only APs from that code's row of rules/cheri-debugging.md, as
# comma lists (tests/test_hooks.py enforces it).
. "$(dirname "${BASH_SOURCE[0]}")/emit-context.sh"
INPUT=$(cat)
AGENT=$(hook_scope_agent "$INPUT" "$(hook_scope "$@")")
case "$AGENT" in
    supervisor|cheri-build-fixer|cheri-test-fixer|cheri-validator) ;;
    *) exit 0 ;;
esac
OUTPUT=$(hook_output "$INPUT")

# Only fault REPORTS count (strace, shell, gdb), not signal names in source, docs or scripts.
FAULT_RE='si_signo=SIG[A-Z]+|killed by SIG[A-Z]+|Segmentation fault|Bus error|Illegal instruction|In-address space security exception|Program (received|terminated with) signal SIG[A-Z]+|\(core dumped\)'
if echo "$OUTPUT" | grep -qE "$FAULT_RE"; then
    if [ "$AGENT" = "supervisor" ]; then
        GUIDANCE="CRASH DETECTED in command output. Do NOT investigate this yourself — do NOT read source files, do NOT run GDB, do NOT analyze addresses."
    else
        GUIDANCE="CRASH DETECTED in command output. Classify it by si_code before changing code, and record each fix site in ap-sites.json with its AP ID."
    fi

    if echo "$OUTPUT" | grep -q 'si_code=0xa'; then
        GUIDANCE="${GUIDANCE} CHERITAG fault (si_code=0xa): pointer lost its tag. Most common causes: AP01 (ptr-int cast), AP02 (union type-pun), AP05 (kernel IPC), AP12 (8-byte alignment), AP16 (byte-copy), AP22 (ptr arithmetic), AP38 (XOR encoding). Read: guide/src/anti-patterns-runtime.md"
    elif echo "$OUTPUT" | grep -q 'si_code=0xb'; then
        GUIDANCE="${GUIDANCE} CHERISEAL fault (si_code=0xb): sealed capability dereferenced or altered. Common cause: AP75 (reading your own sealed code segment as data). Read: guide/src/anti-patterns-runtime.md"
    elif echo "$OUTPUT" | grep -q 'si_code=0xc'; then
        GUIDANCE="${GUIDANCE} CHERIBNDERR fault (si_code=0xc): access outside capability bounds. Common causes: AP06 (symbol sub-object bounds), AP17 (one-past-end), AP18 (container_of), AP23, AP24, AP25, AP26, AP27 (subobject-safe), AP29 (void* write size). Read: guide/src/anti-patterns-subobject.md"
    elif echo "$OUTPUT" | grep -q 'si_code=0xd'; then
        GUIDANCE="${GUIDANCE} CHERIPERM fault (si_code=0xd): capability lacks permission. Common cause: AP40 (ptrs in MAP_SHARED memory lacks PERM_STORE_CAP). Read: guide/src/anti-patterns-runtime.md"
    elif echo "$OUTPUT" | grep -q 'SIGBUS\|BUS_ADRALN'; then
        GUIDANCE="${GUIDANCE} Bus error / alignment fault. Common causes: AP12 (allocator alignment < 16), AP36 (arena alignment), AP37 (inline header alignment). Read: guide/src/anti-patterns-runtime.md"
    fi

    if [ "$AGENT" = "supervisor" ]; then
        GUIDANCE="${GUIDANCE} Re-dispatch the appropriate sub-agent (Build-Fixer or Test-Fixer) with this crash output included in the dispatch prompt."
    else
        PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
        GUIDANCE="${GUIDANCE} Canonical fix: bash ${PLUGIN_DIR}/skills/cheri-pit/kb-query.sh --pattern APNN."
    fi

    emit_context PostToolUse "$GUIDANCE"
    exit 0
fi
exit 0
