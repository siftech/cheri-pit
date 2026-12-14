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

# PostToolUse hook (Write|Edit|Bash): write-time schema check for port deliverables.
# When a projects/<name>/project.yaml or port-notes.md is written/edited, validate just that
# artifact's schema and surface any drift immediately (advisory — never blocks). Full
# completeness/xref/pinned_ref checks run at finalize (validate-port.sh <target>) and in CI.
#
# Registered in SKILL.md (--scope supervisor) and hooks/hooks.json (--scope subagent);
# see emit-context.sh.
#
# Bash is matched too, since agents often write these files from the shell. A Bash call is
# checked only for the artifacts it names AND modified during the call, so reads never trigger it.

. "$(dirname "${BASH_SOURCE[0]}")/emit-context.sh"
INPUT=$(cat)
[ -n "$(hook_scope_agent "$INPUT" "$(hook_scope "$@")")" ] || exit 0

ARTIFACT_RE='[A-Za-z0-9_./+-]*projects/[A-Za-z0-9_.+-]+/(project\.yaml|port-notes\.md)'
REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
CWD=$(echo "$INPUT" | jq -r '.cwd // ""' 2>/dev/null)

case "$(echo "$INPUT" | jq -r '.tool_name // ""' 2>/dev/null)" in
    Bash)
        # Written during this call: mtime no older than the call's duration, plus slack for
        # clock granularity. duration_ms is absent on some payloads; fall back to 5 s.
        DURATION_MS=$(echo "$INPUT" | jq -r '.duration_ms // 5000' 2>/dev/null)
        SINCE=$(( $(date +%s) - ${DURATION_MS%.*} / 1000 - 2 ))
        CANDIDATES=""
        for p in $(echo "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null \
                   | grep -oE "$ARTIFACT_RE" | sort -u); do
            case "$p" in
                /*) CANDIDATES="$CANDIDATES $p" ;;
                *) CANDIDATES="$CANDIDATES ${CWD:+$CWD/$p} $REPO/$p" ;;
            esac
        done
        FILES=""
        for f in $CANDIDATES; do
            [ -f "$f" ] && [ "$(stat -c %Y "$f")" -ge "$SINCE" ] && FILES="$FILES $f"
        done
        ;;
    *)
        FILES=$(echo "$INPUT" | jq -r '.tool_input.file_path // ""' 2>/dev/null)
        ;;
esac

# Only the two validated artifacts under projects/<name>/, never the annotated template, and
# each real file once (a relative path can resolve against both cwd and the repo).
FILES=$(for f in $FILES; do
    echo "$f" | grep -qE "(^|/)${ARTIFACT_RE}\$" || continue
    case "$f" in */projects/EXAMPLE/*|projects/EXAMPLE/*) continue ;; esac
    [ -f "$f" ] && realpath "$f"
done | sort -u)
[ -n "$FILES" ] || exit 0

# Every agent must be able to write these files. Report a write that left one without
# owner-write. Needs no Python, so it is reported even when schema validation is unavailable.
LOCKED=""
for FILE in $FILES; do
    M=$(stat -c %a "$FILE" 2>/dev/null) || continue
    [ $(( 8#$M & 8#200 )) -eq 0 ] && LOCKED="${LOCKED}${FILE} is now mode ${M}; "
done
if [ -n "$LOCKED" ]; then
    LOCKED="WRITE PERMISSION LOST — ${LOCKED}later writes to it will fail. Restore it with chmod 644. Edit port-notes headers with skills/cheri-pit/set-header.sh, which writes in place and keeps permissions; tools that replace the file (e.g. \`sed -i\`) may not. "
fi

VALIDATOR="$REPO/scripts/ci/validate_port.py"
if [ ! -f "$VALIDATOR" ]; then
    [ -n "$LOCKED" ] && emit_context PostToolUse "$LOCKED"
    exit 0
fi

# Preflight the Python deps FIRST. Without this an ImportError exits 1 and is indistinguishable
# from a schema violation, so this hook used to report a fake "schema drift" containing a Python
# traceback. Surface the real cause instead, and stay advisory (exit 0 either way).
PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DEPS="$PLUGIN_DIR/skills/cheri-pit/require-py-deps.sh"
if [ -x "$DEPS" ] && ! "$DEPS" 2>/dev/null; then
    emit_context PostToolUse "${LOCKED}cheri-pit artifact validation is UNAVAILABLE: PyYAML/jsonschema are missing from this environment. This is NOT a problem with the file you just wrote — the schema was not checked at all. Rebuild the base image (docker compose build cheri-linux) or pip3 install pyyaml jsonschema."
    exit 0
fi

REASONS=""
for FILE in $FILES; do
    RESULT=$(python3 "$VALIDATOR" --file "$FILE" 2>&1)
    if [ $? -eq 1 ]; then
        # No quote escaping: emit_context builds the JSON with jq. The old sed escaped '"' but
        # not backslashes, so a validator message containing one produced invalid JSON.
        REASONS="${REASONS}$(echo "$RESULT" | tr '\n' ' ') "
    fi
done

if [ -n "$REASONS" ]; then
    emit_context PostToolUse "${LOCKED}Schema drift in the artifact you just wrote — fix before continuing. ${REASONS}(schema: projects/schema/, enforced identically at finalize and in CI)."
elif [ -n "$LOCKED" ]; then
    emit_context PostToolUse "$LOCKED"
fi

exit 0
