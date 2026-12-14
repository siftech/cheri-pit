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

# Sourced helpers for the advisory hooks. Not a hook itself.

# emit_context <HookEvent> <text>: advisory text for the model, in the documented non-blocking
# channel (hookSpecificOutput.additionalContext). Built with jq so any text yields valid JSON.
emit_context() {
    jq -cn --arg ev "$1" --arg ctx "$2" \
        '{hookSpecificOutput: {hookEventName: $ev, additionalContext: $ctx}}'
}

# hook_output <input-json>: a Bash call's stdout and stderr, from tool_response (which carries
# no exit code).
hook_output() {
    echo "$1" | jq -r '(.tool_response.stdout // "") + "\n" + (.tool_response.stderr // "")' 2>/dev/null
}

# cmd_runs <command-text> <program-ERE>: true if the program is RUN in the command -- as a command
# word or as the script given to bash/sh -- not merely named (cat build.sh, sed -n 1,60p test.sh).
cmd_runs() {
    printf '%s\n' "$1" | grep -qE "(^|[;&|({]|\bthen|\bdo|\belse)[[:space:]]*((sudo|env|time|nice|timeout[[:space:]]+[0-9]+[a-z]?)[[:space:]]+)*((bash|sh)[[:space:]]+(-[a-zA-Z]+[[:space:]]+)*)?([^[:space:];&|()]*/)?($2)([[:space:];&|)<>]|\$)"
}

# hook_scope_agent <input-json> <scope>: prints the bare agent name the hook should act for, or
# nothing if this invocation is out of scope and the hook should exit 0.
#
#   subagent   -- registration in hooks/hooks.json. Plugin hooks are global and also fire inside
#                 sub-agents, so act only for cheri-pit's own (agent_type cheri-pit:*).
#   supervisor -- registration in SKILL.md frontmatter, which is skill-scoped and does not see
#                 sub-agent calls. Act only when agent_type is absent. Prints "supervisor".
hook_scope_agent() {
    local agent
    agent=$(echo "$1" | jq -r '.agent_type // ""' 2>/dev/null)
    case "$2" in
        subagent)
            case "$agent" in
                cheri-pit:*) echo "${agent##*:}" ;;
            esac
            ;;
        supervisor)
            [ -z "$agent" ] && echo "supervisor"
            ;;
    esac
}

# hook_scope <args...>: the value of --scope, defaulting to supervisor.
hook_scope() {
    while [ $# -gt 0 ]; do
        if [ "$1" = "--scope" ] && [ -n "${2:-}" ]; then
            echo "$2"
            return
        fi
        shift
    done
    echo "supervisor"
}
