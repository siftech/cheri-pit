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

# PreToolUse hook (Agent): re-plan-checkpoint enforcer for the fix loops.
#
# This is a CONVERGENCE backstop, NOT an attempt cap. It never exits the run and never marks a
# port failed. It blocks the next build/test-fixer dispatch ONLY while the goal metric has
# stalled for K cycles under the current approach with no re-plan since — forcing the supervisor
# to run the re-plan checkpoint (or, after the re-plan bound, escalate to the user) instead of
# grinding the same doomed approach. A port whose goal metric keeps dropping is never blocked,
# however many dispatches that takes. Decision logic lives in convergence.py (single source).

INPUT=$(cat)
AGENT=$(echo "$INPUT" | jq -r '.tool_input.subagent_type // ""' 2>/dev/null)
# subagent_type arrives PLUGIN-QUALIFIED at runtime -- "cheri-pit:cheri-build-fixer", never the
# bare name. Verified against a 541-record hook probe: all 48 observed dispatches were qualified.
# Every matcher below was written against bare names, so without this every dispatch fell through
# to the default branch and this hook did nothing. Strip any prefix; bare names pass through
# unchanged, so both forms work.
AGENT="${AGENT##*:}"

case "$AGENT" in
    cheri-build-fixer) PHASE="build" ;;
    cheri-test-fixer)  PHASE="test"  ;;
    *) exit 0 ;;
esac

# Locate port-notes via the shared resolver (see resolve-port-notes.sh for why the previous
# inline discovery was wrong in every layout). If it cannot resolve, do not interfere — but never
# fall back to an arbitrary pick from a multi-candidate find, which is what it used to do.
PROMPT=$(echo "$INPUT" | jq -r '.tool_input.prompt // ""' 2>/dev/null)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESOLVER="$HERE/../skills/cheri-pit/resolve-port-notes.sh"
[ -x "$RESOLVER" ] || exit 0
PORT_NOTES=$("$RESOLVER" "$PROMPT" 2>/dev/null) || exit 0
[ -n "$PORT_NOTES" ] && [ -f "$PORT_NOTES" ] || exit 0
CONV="$HERE/../skills/cheri-pit/convergence.py"
[ -f "$CONV" ] || exit 0

# This hook is the convergence backstop, so a silent failure here is invisible by construction:
# a stalled port just keeps grinding. Missing Python deps used to be swallowed by 2>/dev/null and
# fall through to CONTINUE. Say so on stderr instead of pretending the loop is converging.
DEPS="$HERE/../skills/cheri-pit/require-py-deps.sh"
# Block (exit 2): a PreToolUse warning is only seen by the model when it blocks.
if [ -x "$DEPS" ] && ! "$DEPS" 2>/dev/null; then
    echo "BLOCKED: re-plan checkpoint cannot run — PyYAML is missing, so convergence cannot be evaluated and the ${PHASE} fix loop would run with no goal-stall backstop. This is an ENVIRONMENT problem, not a port problem: rebuild the base image (docker compose build cheri-linux) or pip3 install pyyaml, then re-dispatch." >&2
    exit 2
fi

DECISION=$(python3 "$CONV" "$PORT_NOTES" "$PHASE" 2>/dev/null | head -1)

case "$DECISION" in
    REPLAN)
        echo "BLOCKED: the ${PHASE} goal metric has stalled under the current approach. Do NOT re-dispatch the same approach and do NOT mark the port failed. Run the re-plan checkpoint first: dispatch cheri-planner MODE:replan with the convergence evidence, record the re-plan in the port-notes convergence ledger (replans += 1, last_replan_cycle = current), then resume fixing under the revised plan.json." >&2
        exit 2 ;;
    ESCALATE:*)
        echo "BLOCKED: the ${PHASE} goal metric is still stalled after the re-plan bound. This is a user checkpoint, NOT an automatic failure. Set status: blocked, fill the escalation object (trigger: replans-exhausted, resolution: pending) with the full history, and use AskUserQuestion (continue / redirect approach / abandon). Record the answer in escalation.resolution + resolution_note. If the user chooses continue, set convergence.${PHASE}.replan_bound ABOVE the current replans count — otherwise the next dispatch re-blocks here immediately. Only the user may set status: failed." >&2
        exit 2 ;;
    *)
        exit 0 ;;   # CONTINUE (converging, or too early to judge) — never blocked on count
esac
