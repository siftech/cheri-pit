#!/usr/bin/env python3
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
"""Record which models a port used.

Reads an agent session transcript and its sub-agent transcripts
(`<session>.jsonl` and `<session>/subagents/*.jsonl`), collects the distinct `message.model`
of assistant entries, merges them with any models already in OUT, and writes
`{"models": [...]}` (sorted) to OUT.

The transcript format is internal to the agent runtime and may change. Lines that do not parse, or
entries without a model, are skipped; values that are not plain ids (placeholders such as
`<synthetic>`, anything with spaces or brackets) are ignored. If
nothing is found, OUT keeps what it had (or gets an empty list) — the caller treats an empty
list as unknown and must never guess.

Usage: collect-models.py --transcript PATH --out PATH     (always exits 0 unless misused)
"""
import argparse
import json
import re
import sys
from pathlib import Path

# The id shape project.schema.json accepts for model_versions; anything else is not recorded.
MODEL_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:@/-]*$")


def models_in(path):
    found = set()
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                try:
                    entry = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(entry, dict) or entry.get("type") != "assistant":
                    continue
                message = entry.get("message")
                model = message.get("model") if isinstance(message, dict) else None
                if isinstance(model, str) and MODEL_ID.match(model):
                    found.add(model)
    except OSError:
        pass
    return found


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--transcript", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    transcript = Path(args.transcript)
    sources = [transcript]
    session_dir = transcript.with_suffix("")
    sources += sorted((session_dir / "subagents").glob("*.jsonl"))

    models = set()
    for src in sources:
        models |= models_in(src)

    out = Path(args.out)
    try:
        previous = json.loads(out.read_text()).get("models", [])
        models |= {m for m in previous if isinstance(m, str) and MODEL_ID.match(m)}
    except (OSError, ValueError, AttributeError):
        pass

    out.write_text(json.dumps({"models": sorted(models)}) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
