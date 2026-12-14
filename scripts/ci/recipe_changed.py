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

"""Decide whether two project.yaml versions differ in anything OTHER than the keys that
cannot change a build or test result: `status`, `validation`, `guide_version`,
`model_versions`, `ported_with` and `maintainer`.

`status` and `validation` are the ONLY fields a wip->ported flip (scripts/ci/record_validation.py)
writes. So a change that touches only them is a FLIP commit, not a recipe change, and must
NOT re-trigger validate-port — otherwise every flip the CI pushes would start another
Morello validation of a recipe that did not change. `guide_version`, `model_versions` and
`ported_with` are provenance: they record how the port was made (which guide, which models,
which plugin version), no recipe file reads them, and recipe_hash leaves them out (it excludes
project.yaml entirely), so adding or correcting them does not warrant re-validation either.
`maintainer` is a contact field; nothing in a build or test reads it.
Every other field (upstream.ref, deps, cross_compile, metrics, kind, ...) is recipe-relevant
and DOES warrant re-validation.

Usage:
  recipe_changed.py <base-project.yaml> <head-project.yaml>

Exit codes:
  0  the two differ in some key other than the ignored ones (or one is unreadable) —
     a recipe-relevant change: the caller SHOULD select the port for validation.
  1  identical once the ignored keys are removed — a flip or provenance-only change:
     the caller should NOT select the port.

On any read/parse error it exits 0 (conservative: validate rather than silently skip).
"""
import sys

import yaml


# Written by a flip (status, validation), provenance only (guide_version, model_versions,
# ported_with), or contact metadata (maintainer).
IGNORED_KEYS = ("status", "validation", "guide_version", "model_versions", "ported_with",
                "maintainer")


def _strip(doc):
    """Return the mapping without the ignored keys; pass non-mappings through."""
    if isinstance(doc, dict):
        return {k: v for k, v in doc.items() if k not in IGNORED_KEYS}
    return doc


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: recipe_changed.py <base-project.yaml> <head-project.yaml>", file=sys.stderr)
        return 0  # conservative: treat as changed
    try:
        base = yaml.safe_load(open(sys.argv[1]).read())
        head = yaml.safe_load(open(sys.argv[2]).read())
    except (OSError, yaml.YAMLError) as e:
        print(f"recipe_changed: cannot compare ({e}) — treating as a recipe change", file=sys.stderr)
        return 0
    return 1 if _strip(base) == _strip(head) else 0


if __name__ == "__main__":
    sys.exit(main())
