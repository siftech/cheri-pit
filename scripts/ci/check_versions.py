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

"""Check that the tool's version is recorded consistently.

The version lives in two hand-maintained places, and the tool is tagged `vX.Y.Z`:
  - plugins/cheri-pit/.plugin/plugin.json      `version`
  - .plugin/marketplace.json                   `metadata.version`
They must be equal, and must not be behind the latest `v*` tag. With no `v*` tags available
(a shallow clone, or no git in the image) the tag comparison is skipped with a notice.

Usage: python3 scripts/ci/check_versions.py [--root DIR]    (exit 0 = ok, 1 = problem)
"""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

SEMVER = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


def parse(v):
    m = SEMVER.match(v or "")
    return tuple(int(x) for x in m.groups()) if m else None


def latest_tag(root):
    try:
        out = subprocess.run(["git", "-C", str(root), "tag", "-l", "v*"],
                             capture_output=True, text=True).stdout.split()
    except FileNotFoundError:          # no git in the image: same as no tags
        return None
    versions = [p for p in (parse(t[1:]) for t in out) if p]
    return max(versions) if versions else None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    root = Path(ap.parse_args().root)

    plugin = json.loads((root / "plugins/cheri-pit/.plugin/plugin.json").read_text())
    market = json.loads((root / ".plugin/marketplace.json").read_text())
    pv = plugin.get("version")
    mv = (market.get("metadata") or {}).get("version")
    errors = []

    if parse(pv) is None:
        errors.append(f"plugin.json version {pv!r} is not MAJOR.MINOR.PATCH")
    if mv != pv:
        errors.append(f"marketplace.json metadata.version {mv!r} != plugin.json version {pv!r}")

    tag = latest_tag(root)
    if tag is None:
        print("notice: no v* tags found; skipping the tag comparison")
    elif parse(pv) is not None and parse(pv) < tag:
        errors.append(f"plugin.json version {pv} is behind the latest tag "
                      f"v{'.'.join(map(str, tag))}")

    for e in errors:
        print(f"ERROR: {e}", file=sys.stderr)
    if not errors:
        print(f"versions OK: {pv}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
