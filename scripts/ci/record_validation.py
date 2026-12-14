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

"""Record a passing validation and flip `status: wip` -> `ported` (V2: the gate declares done).

Run by the AUTHORITATIVE CI gate (scripts/ci/flip_ports.sh) after a port's `docker build` +
tests pass on the lean base — never by the finalizer, which only ever writes `wip`. Writes the
tamper-evidence `validation` block into projects/<name>/project.yaml using the SAME recipe hash
the corpus gate checks (compute_recipe_hash), so the written and verified hashes cannot drift.

The write is a SURGICAL TEXT EDIT, not a YAML round-trip: it replaces only the value on the
top-level `status:` line (keeping any trailing comment) and re-writes the top-level `validation:`
block (removing an existing one, appending the fresh one at end of file). Every other byte — the
copyright/SPDX header, all comments, blank lines and formatting — is left untouched. PyYAML is
used only to FORMAT the appended block (so its key/value formats are identical to before) and to
VERIFY, after writing, that the resulting data equals what a whole-file dump would have produced;
on any mismatch the original file is restored and the tool fails.

Usage:
  python3 scripts/ci/record_validation.py <name> [--base-digest DIGEST] [--runner STR]
  (exit 0 = recorded/ok, 1 = error)

Only a passing verdict is ever recorded here (CI calls this only after the build+tests pass); a
failing validation leaves status at `wip`, which is the whole point of the gate.
"""
import argparse
import datetime
import re
import sys
from pathlib import Path

import yaml

from validate_port import PROJECTS, compute_recipe_hash

# A top-level `status:` / `validation:` line starts at column 0 (optional space before the colon).
_STATUS_RE = re.compile(r"^(status[ \t]*:)([ \t]*)(.*)$")
_VALIDATION_RE = re.compile(r"^validation[ \t]*:")


def _split_eol(raw: str):
    """Split a raw line into (content, line-ending), preserving \\n / \\r\\n / \\r / none."""
    for eol in ("\r\n", "\n", "\r"):
        if raw.endswith(eol):
            return raw[: -len(eol)], eol
    return raw, ""


def _is_top_level(content: str) -> bool:
    """A line that ends an indented block: non-blank and not indented (a key, comment, or ---)."""
    return content != "" and content[0] not in " \t"


def _replace_status_value(lines):
    """Replace the value on the first top-level `status:` line with `ported`, keeping its trailing
    comment. Returns True if a status line was found and rewritten, False if none exists."""
    for i, raw in enumerate(lines):
        content, eol = _split_eol(raw)
        m = _STATUS_RE.match(content)
        if not m:
            continue
        key, ws, rest = m.groups()
        vm = re.match(r"^(\S+)(.*)$", rest)       # value token + trailer (e.g. "  # note")
        trailer = vm.group(2) if vm else rest     # no value token -> keep whatever was there
        lines[i] = f"{key}{ws}ported{trailer}{eol}"
        return True
    return False


def _remove_validation_block(lines):
    """Remove the first top-level `validation:` block in place: that line through the line before
    the next top-level key/comment (or EOF). Blank and indented lines belong to the block."""
    start = None
    for i, raw in enumerate(lines):
        content, _ = _split_eol(raw)
        if _VALIDATION_RE.match(content):
            start = i
            break
    if start is None:
        return
    end = len(lines)
    for j in range(start + 1, len(lines)):
        content, _ = _split_eol(lines[j])
        if _is_top_level(content):
            end = j
            break
    del lines[start:end]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("name")
    ap.add_argument("--base-digest", default=None)
    ap.add_argument("--runner", default=None)
    args = ap.parse_args()

    entry = PROJECTS / args.name
    pyaml = entry / "project.yaml"
    if not pyaml.is_file():
        print(f"ERROR: {pyaml} not found", file=sys.stderr)
        return 1

    original_text = pyaml.read_text()
    try:
        doc = yaml.safe_load(original_text)
    except yaml.YAMLError as e:
        print(f"ERROR: {pyaml} is not valid YAML: {e}", file=sys.stderr)
        return 1
    if not isinstance(doc, dict):
        print(f"ERROR: {pyaml} is not a mapping", file=sys.stderr)
        return 1

    # The validation block — identical keys/values/order to what the old whole-file dump wrote.
    validation = {
        "verdict": "success",
        "recipe_hash": compute_recipe_hash(entry),
        # UTC, whole seconds — a stable, human-readable stamp.
        "validated_at": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat(),
    }
    if args.base_digest:
        validation["base_image_digest"] = args.base_digest
    if args.runner:
        validation["runner"] = args.runner

    # What a whole-file PyYAML dump WOULD have produced (data only) — the verification target.
    expected = dict(doc)
    expected["status"] = "ported"
    expected["validation"] = validation

    # --- surgical text edit -------------------------------------------------------------------
    lines = original_text.splitlines(keepends=True)
    if not _replace_status_value(lines):
        print(f"ERROR: {pyaml} has no top-level 'status:' line — refusing to change anything.",
              file=sys.stderr)
        return 1
    _remove_validation_block(lines)

    body = "".join(lines)
    if body and not body.endswith("\n"):
        body += "\n"
    # PyYAML formats ONLY the appended block, so verdict/recipe_hash/validated_at/... render
    # exactly as before (e.g. the single-quoted ISO timestamp).
    block = yaml.safe_dump({"validation": validation}, sort_keys=False,
                           default_flow_style=False, allow_unicode=True)
    new_text = body + block

    # --- write, then verify the data matches the whole-file-dump result; else restore ---------
    pyaml.write_text(new_text)
    try:
        new_doc = yaml.safe_load(pyaml.read_text())
    except yaml.YAMLError as e:
        pyaml.write_text(original_text)
        print(f"ERROR: surgical edit produced invalid YAML ({e}); restored {pyaml} unchanged.",
              file=sys.stderr)
        return 1
    if new_doc != expected:
        pyaml.write_text(original_text)
        print(f"ERROR: surgical edit changed data beyond status/validation; restored {pyaml} "
              f"unchanged.", file=sys.stderr)
        return 1

    print(f"recorded validation for {args.name}: status=ported recipe_hash={validation['recipe_hash'][:12]}…")
    return 0


if __name__ == "__main__":
    sys.exit(main())
