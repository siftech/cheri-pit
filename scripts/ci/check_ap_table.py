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

"""Integrity check for the anti-pattern registry (guide/src/ap-table.md + chapters).

Anti-pattern ids are append-only and allocated atomically by reserve-ap.sh. This guards that
invariant so a hand-edit, a merge, or an abandoned reservation cannot corrupt it:
  - no duplicate ids in the table
  - ids are contiguous AP01..APmax (append-only => no gaps)
  - the table id-set equals the chapter id-set (`## APNN:` headings)
  - no leftover `(reserved` placeholder rows from a crashed reservation

Usage: python3 scripts/ci/check_ap_table.py    (exit 0 = ok, 1 = problem)
"""
import collections
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GUIDE = ROOT / "guide" / "src"
TABLE = GUIDE / "ap-table.md"

ROW = re.compile(r"^\|\s*(AP\d{2,})\b", re.MULTILINE)
HEAD = re.compile(r"^##\s+(AP\d{2,}):", re.MULTILINE)


def main() -> int:
    table_text = TABLE.read_text()
    rows = ROW.findall(table_text)
    errors = []

    dups = sorted(k for k, v in collections.Counter(rows).items() if v > 1)
    if dups:
        errors.append(f"duplicate ids in ap-table.md: {', '.join(dups)}")

    if "(reserved" in table_text or "(reserving" in table_text:
        errors.append("ap-table.md has a leftover reservation placeholder row — a reserve-ap.sh "
                      "allocation was never filled in")

    table_ids = set(rows)
    chapter_ids = set()
    for chap in GUIDE.glob("anti-patterns-*.md"):
        chapter_ids |= set(HEAD.findall(chap.read_text()))

    only_table = sorted(table_ids - chapter_ids)
    only_chap = sorted(chapter_ids - table_ids)
    if only_table:
        errors.append(f"in ap-table.md but no chapter `## {{id}}:` section: {', '.join(only_table)}")
    if only_chap:
        errors.append(f"has a chapter section but no ap-table.md row: {', '.join(only_chap)}")

    if table_ids:
        nums = sorted(int(x[2:]) for x in table_ids)
        gaps = [f"AP{n:02d}" for n in range(1, nums[-1] + 1) if n not in nums]
        if gaps:
            errors.append(f"non-contiguous ids (append-only => no gaps): missing {', '.join(gaps)}")

    if errors:
        print("AP TABLE CHECK FAILED:", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1
    print(f"AP table OK: {len(table_ids)} anti-patterns, contiguous AP01..AP{max(int(x[2:]) for x in table_ids):02d}, table == chapters.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
