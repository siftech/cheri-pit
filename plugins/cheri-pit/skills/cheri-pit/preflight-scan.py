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

"""Deterministic pre-flight anti-pattern scan.

Runs the guide's "First Things to Grep For" patterns (guide/src/index.md) over a source tree
and emits a reproducible AP-candidate inventory (preflight.json, validated against
preflight.schema.json). The scout runs this at Phase 1 to seed its anti-pattern scan; triage and
the fixers consume it to apply canonical fixes proactively instead of re-discovering the same
patterns from compiler output. Same source at the same ref => identical output.

Patterns are sourced verbatim from the guide so this scan and the guide never drift. Extend by
adding a (regex, ap) pair here AND the corresponding guidance in the guide.

Usage: preflight-scan.py <src-root> <pinned-ref-40hex> [out.json]
"""
import json
import os
import re
import sys

# (compiled-regex, AP id) — mirrors guide/src/index.md "First Things to Grep For".
PATTERNS = [
    (re.compile(r"union.*void\s*\*"),                 "AP02"),   # union type-punning
    (re.compile(r"\(\s*void\s*\*\s*\)\s*\(?\s*uint64_t"), "AP01"),  # integer-to-pointer cast
    (re.compile(r"\bdl(open|sym)\b"),                 "AP08"),   # dynamic loading
    (re.compile(r"#define.*ALIGN.*\b8\b"),            "AP12"),   # alignment constants
    (re.compile(r"\bmq_(send|receive)\b"),            "AP05"),   # kernel IPC
    (re.compile(r"\bcontainer_of\b"),                 "AP18"),   # container_of
    (re.compile(r"sizeof\(\s*void\s*\*\s*\)"),        "AP11"),   # pointer size assumptions
]

SRC_EXT = (".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".hh", ".hxx", ".inc")
SKIP_DIRS = {".git", "_work", "build", "node_modules", ".svn"}
CAP_PER_AP = 500  # bound the candidate list; `summary` always holds the TRUE (uncapped) count


def scan(root: str, ref: str) -> dict:
    candidates = []
    summary = {}
    capped = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for fn in sorted(filenames):
            if not fn.endswith(SRC_EXT):
                continue
            path = os.path.join(dirpath, fn)
            rel = os.path.relpath(path, root)
            try:
                with open(path, errors="ignore") as fh:
                    for lineno, line in enumerate(fh, 1):
                        for rx, ap in PATTERNS:
                            if rx.search(line):
                                summary[ap] = summary.get(ap, 0) + 1
                                if summary[ap] <= CAP_PER_AP:
                                    candidates.append({"ap": ap, "pattern": rx.pattern,
                                                       "file": rel, "line": lineno})
                                else:
                                    capped[ap] = True
            except OSError:
                continue
    candidates.sort(key=lambda c: (c["ap"], c["file"], c["line"]))
    if capped:
        # No silent truncation: make the cap visible to whoever reads the scan.
        sys.stderr.write("preflight-scan: candidate list capped at %d for: %s "
                         "(summary counts are exact)\n" % (CAP_PER_AP, ", ".join(sorted(capped))))
    return {"target": os.path.basename(os.path.abspath(root)),
            "scanned_at_ref": ref, "candidates": candidates,
            "summary": dict(sorted(summary.items()))}


def main(argv) -> int:
    if len(argv) < 3:
        print(__doc__)
        return 2
    root, ref = argv[1], argv[2]
    if not re.fullmatch(r"[0-9a-f]{40}", ref):
        print(f"ERROR: pinned-ref must be a 40-char SHA, got '{ref}'", file=sys.stderr)
        return 2
    out = scan(root, ref)
    text = json.dumps(out, indent=2) + "\n"
    if len(argv) >= 4:
        open(argv[3], "w").write(text)
        print(f"wrote {argv[3]}: {len(out['candidates'])} candidate(s) across {len(out['summary'])} AP(s) — {out['summary']}")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
