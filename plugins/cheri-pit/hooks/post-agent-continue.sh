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

# PostToolUse hook (Agent): Inject continuation guidance after every sub-agent return.
# Prevents the supervisor from stopping mid-workflow after a sub-agent completes.
# Enhanced: mentions verification scripts when available.
. "$(dirname "${BASH_SOURCE[0]}")/emit-context.sh"
INPUT=$(cat)
AGENT=$(echo "$INPUT" | jq -r '.tool_input.subagent_type // ""' 2>/dev/null)
# subagent_type arrives PLUGIN-QUALIFIED at runtime -- "cheri-pit:cheri-build-fixer", never the
# bare name. Verified against a 541-record hook probe: all 48 observed dispatches were qualified.
# Every matcher below was written against bare names, so without this every dispatch fell through
# to the default branch and this hook did nothing. Strip any prefix; bare names pass through
# unchanged, so both forms work.
AGENT="${AGENT##*:}"

VERIFY_HINT=""
case "$AGENT" in
    cheri-triage)
        VERIFY_HINT=" Read the schema-validated handoff files _work/<name>/errors-by-file.json and _work/<name>/triage-partition.json -- NOT the agent's chat output. If recommended_strategy is 'parallel', follow the Parallel Fix Protocol. If 'sequential', use the standard Fix-Loop Protocol."
        ;;
    cheri-build-fixer)
        VERIFY_HINT=" Run verify-build.sh for structured verification: bash \${CLAUDE_PLUGIN_ROOT}/skills/cheri-pit/verify-build.sh {target-name} {binary} {pinned-ref}"
        ;;
    cheri-test-fixer)
        VERIFY_HINT=" Run verify-test.sh for structured verification: bash \${CLAUDE_PLUGIN_ROOT}/skills/cheri-pit/verify-test.sh {target-name} {binary} {pinned-ref} '{smoke-test-cmd}'"
        ;;
    cheri-validator)
        VERIFY_HINT=" Parse the VALIDATION_VERDICT from the validator's output. Route failures to the appropriate agent based on FAILED_STEP."
        ;;
    cheri-scribe)
        VERIFY_HINT=" The scribe has finished documentation cleanup. Review its SCRIBE_START/SCRIBE_END output and proceed to the next phase."
        ;;
esac

# PostToolUse:Agent fires when the Agent call returns. For an async (background) dispatch that
# is the launch, not the sub-agent's completion, which arrives later as a task notification.
if [ "$(echo "$INPUT" | jq -r '.tool_response.isAsync // false' 2>/dev/null)" = "true" ] \
   || [ "$(echo "$INPUT" | jq -r '.tool_response.status // ""' 2>/dev/null)" = "async_launched" ]; then
    emit_context PostToolUse "Sub-agent ${AGENT:-?} was LAUNCHED in the background; it has NOT returned. Do not run verification, read its handoff files, or advance the phase yet — its completion arrives as a task notification. When it does:${VERIFY_HINT:- run the verification script for this phase and evaluate the VERDICT.}"
    exit 0
fi

emit_context PostToolUse "Sub-agent has returned. MANDATORY: You must continue the workflow. Run the verification script for this phase, evaluate the VERDICT, and then either proceed to the next phase, re-dispatch the sub-agent, or use AskUserQuestion to escalate.${VERIFY_HINT} Do NOT end your response here — the workflow must continue until Phase 8 completes or the user approves an exit."
exit 0
