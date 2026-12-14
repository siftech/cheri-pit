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
# provenance.sh — print the provenance lines the finalizer copies verbatim into project.yaml:
#
#   ported_with: cheri-pit@<X.Y.Z>    from the port-notes header `plugin_version` (set at setup)
#   guide_version: "<X.Y.Z>"          from the port-notes header `guide_version` (set at setup)
#   model_versions: [<model>, ...]    from _work/.models-<name>.json (written by record-models.sh)
#
# `ported_with` and `guide_version` are omitted if the header has none. `model_versions` is
# `[unknown]` when no model was recorded — never a guess.
#
# Usage: provenance.sh <target-name>
# Exit: 0 = printed, 2 = usage or environment error, 3 = Python deps missing.

set -uo pipefail

if [ "$#" -ne 1 ]; then
    echo "Usage: provenance.sh <target-name>" >&2
    exit 2
fi
NAME="$1"
REPO="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
NOTES="$REPO/projects/$NAME/port-notes.md"
[ -f "$NOTES" ] || { echo "ERROR: $NOTES not found" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$HERE/require-py-deps.sh" || exit $?

python3 - "$NOTES" "$REPO/_work/.models-$NAME.json" <<'PY'
import json, sys
import yaml

notes, models_file = sys.argv[1], sys.argv[2]
text = open(notes, encoding="utf-8").read()
header = {}
if text.startswith("---"):
    try:
        header = yaml.safe_load(text.split("---", 2)[1]) or {}
    except yaml.YAMLError:
        header = {}
if not isinstance(header, dict):
    header = {}
pv = header.get("plugin_version")
if pv:
    print(f"ported_with: cheri-pit@{pv}")
gv = header.get("guide_version")
if gv:
    print(f'guide_version: "{gv}"')

try:
    models = [m for m in json.load(open(models_file)).get("models", []) if isinstance(m, str) and m]
except (OSError, ValueError, AttributeError):
    models = []
print(f"model_versions: [{', '.join(models) if models else 'unknown'}]")
PY
