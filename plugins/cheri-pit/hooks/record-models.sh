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
# record-models.sh — PostToolUse:Agent hook (supervisor scope). After each sub-agent returns,
# record the models used so far in the port: collect-models.py reads the session transcript and
# its sub-agent transcripts into _work/.models-<name>.json. The finalizer copies that into
# project.yaml `model_versions` (via provenance.sh).
#
# Best-effort by design: the transcript format is internal to the agent runtime. Never blocks, never
# warns; if it cannot read anything, the file stays empty and the port records `unknown`.

INPUT=$(cat)
PROMPT=$(echo "$INPUT" | jq -r '.tool_input.prompt // ""' 2>/dev/null)
TRANSCRIPT=$(echo "$INPUT" | jq -r '.transcript_path // ""' 2>/dev/null)
[ -n "$TRANSCRIPT" ] || exit 0

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL="$HERE/../skills/cheri-pit"
PORT_NOTES=$("$SKILL/resolve-port-notes.sh" "$PROMPT" 2>/dev/null) || exit 0
[ -n "$PORT_NOTES" ] && [ -f "$PORT_NOTES" ] || exit 0

NAME=$(basename "$(dirname "$PORT_NOTES")")
REPO="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$PORT_NOTES")/../.." && pwd)}"
[ -d "$REPO/_work" ] || exit 0     # no scratch area: not a live port

# Beside the scratch tree, not in it: _work/<name>/ is the upstream checkout.
python3 "$SKILL/collect-models.py" --transcript "$TRANSCRIPT" \
    --out "$REPO/_work/.models-$NAME.json" >/dev/null 2>&1 || true
exit 0
