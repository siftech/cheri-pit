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

"""Corpus gate: validate every projects/<name>/ against the same per-port rules the
finalizer and the write-time hook enforce. All validation logic lives in validate_port.py
so the three call sites cannot drift.

Usage: python3 scripts/ci/validate_projects.py
Exits non-zero on any failure.
"""
import sys

from validate_port import (
    PROJECTS,
    guide_ap_ids,
    load_schema,
    validate_one,
)


def main() -> int:
    known_aps = guide_ap_ids()
    if not known_aps:
        print("ERROR: no anti-pattern ids found in guide/src/anti-patterns-*.md", file=sys.stderr)
        return 1

    project_schema = load_schema("project.schema.json")
    portnotes_schema = load_schema("port-notes.schema.json")

    entries = sorted(p for p in PROJECTS.iterdir()
                     if p.is_dir() and p.name != "schema" and (p / "project.yaml").exists())
    if not entries:
        print("No project.yaml files yet (empty projects/) — nothing to validate.")
        return 0

    all_errors = []
    for entry in entries:
        errors = validate_one(entry, known_aps, project_schema, portnotes_schema)
        if errors:
            all_errors.extend(errors)
        else:
            print(f"checked: {entry.name}")

    if all_errors:
        print("\nVALIDATION FAILED:", file=sys.stderr)
        for e in all_errors:
            print(f"  - {e}", file=sys.stderr)
        return 1
    print(f"\nAll {len(entries)} project(s) valid.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
