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

# PostToolUse hook (Agent): Validate that the supervisor incremented the dispatch
# count in port-notes BEFORE dispatching a sub-agent.
#
# Only checks for fixer/finalizer agents that have tracked dispatch counts.
# Emits a warning (not a block) if the count wasn't incremented.
#
# Runs after the dispatch because PreToolUse has no non-blocking channel to the model.
# "Incremented" means the count is higher than at this agent's previous dispatch, which is
# remembered in _work/<name>/.

. "$(dirname "${BASH_SOURCE[0]}")/emit-context.sh"
INPUT=$(cat)
AGENT=$(echo "$INPUT" | jq -r '.tool_input.subagent_type // ""' 2>/dev/null)
# subagent_type arrives PLUGIN-QUALIFIED at runtime -- "cheri-pit:cheri-build-fixer", never the
# bare name. Verified against a 541-record hook probe: all 48 observed dispatches were qualified.
# Every matcher below was written against bare names, so without this every dispatch fell through
# to the default branch and this hook did nothing. Strip any prefix; bare names pass through
# unchanged, so both forms work.
AGENT="${AGENT##*:}"

# Only validate agents with tracked dispatch counts
case "$AGENT" in
    cheri-build-fixer|cheri-test-fixer|cheri-finalizer) ;;
    *) exit 0 ;;
esac

# Determine the YAML field name for this agent
case "$AGENT" in
    cheri-build-fixer) FIELD="build_fixer_dispatches" ;;
    cheri-test-fixer)  FIELD="test_fixer_dispatches" ;;
    cheri-finalizer)   FIELD="finalizer_dispatches" ;;
esac

# Find port-notes via the shared resolver. The previous implementation guarded on one pattern
# and extracted with another, then fell back to a `*-port-notes.md` glob that has matched nothing
# since the projects/ layout rename — so this hook was dead in every configuration.
PROMPT=$(echo "$INPUT" | jq -r '.tool_input.prompt // ""' 2>/dev/null)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOLVER="$HERE/../skills/cheri-pit/resolve-port-notes.sh"
[ -x "$RESOLVER" ] || exit 0
PORT_NOTES=$("$RESOLVER" "$PROMPT" 2>/dev/null) || exit 0
[ -n "$PORT_NOTES" ] && [ -f "$PORT_NOTES" ] || exit 0

# Read the current dispatch count from YAML header
CURRENT=$(head -20 "$PORT_NOTES" | grep "^${FIELD}:" | grep -oE '[0-9]+' | head -1)
if [ -z "$CURRENT" ]; then
    CURRENT=0
fi

# A parallel fan-out is one fix cycle with one increment (SKILL.md Parallel Fix Protocol), so
# only its fixer-0 is checked. The others share fixer-0's count, and they leave the remembered
# value alone: their PostToolUse can arrive before fixer-0's.
if [ "$AGENT" = "cheri-build-fixer" ] && printf '%s' "$PROMPT" | grep -q '^[[:space:]]*CONSTRAINED:'; then
    FIXER_ID=$(printf '%s' "$PROMPT" | grep -oE 'Worktree:[[:space:]]*[^[:space:]]*-fixer-[0-9]+' | grep -oE '[0-9]+$' | head -1)
    [ "${FIXER_ID:-0}" = "0" ] || exit 0
fi

# Compare with the value seen at this agent's previous dispatch (0 before the first).
NAME=$(basename "$(dirname "$PORT_NOTES")")
REPO="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$PORT_NOTES")/../.." && pwd)}"
STATE_DIR="$REPO/_work/$NAME"
[ -d "$STATE_DIR" ] || exit 0     # no scratch tree: not a live port, nothing to compare against
# Beside the scratch tree, not in it. _work/<name>/ is the upstream checkout, where this file
# showed up as untracked (and in check-patch.sh's warnings). Remove any copy left there.
STATE="$REPO/_work/.dispatch-seen-$NAME-$FIELD"
rm -f "$STATE_DIR/.dispatch-seen-$FIELD"
LAST=$(cat "$STATE" 2>/dev/null | grep -oE '^[0-9]+$' || echo 0)
[ -n "$LAST" ] || LAST=0
echo "$CURRENT" > "$STATE"

if [ "$CURRENT" -le "$LAST" ]; then
    emit_context PostToolUse "WARNING: ${AGENT} was dispatched but '${FIELD}' in ${PORT_NOTES} was NOT incremented first: it is ${CURRENT}, the same as at the previous ${AGENT} dispatch (${LAST}). Per the Dispatch Count Protocol, increment it BEFORE every dispatch. Correct the header now (set it to $((LAST + 1)))."
fi

exit 0
