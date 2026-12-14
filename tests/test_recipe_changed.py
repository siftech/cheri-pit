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
"""Tests for scripts/ci/recipe_changed.py: which project.yaml changes re-trigger validate-port.

A change to only the flip keys (status, validation) or the provenance keys (guide_version,
model_versions) must not select a port; any other field must.

Run:  python3 -m unittest discover -s tests -v
"""
import os
import subprocess
import sys
import tempfile
import unittest

import yaml

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SCRIPT = os.path.join(REPO, "scripts", "ci", "recipe_changed.py")

BASE = {
    "name": "demo",
    "upstream": {"repo": "https://example.invalid/demo.git", "ref": "0" * 40},
    "status": "wip",
    "cross_compile": False,
    "metrics": {"tests_passing": 2, "tests_total": 2, "cheri_faults": 0},
}


class TestRecipeChanged(unittest.TestCase):

    def changed(self, head):
        """Exit code of recipe_changed.py for BASE -> head: 0 = recipe change, 1 = not."""
        with tempfile.TemporaryDirectory() as tmp:
            paths = []
            for name, doc in (("base.yaml", BASE), ("head.yaml", head)):
                path = os.path.join(tmp, name)
                with open(path, "w") as fh:
                    yaml.safe_dump(doc, fh)
                paths.append(path)
            return subprocess.run([sys.executable, SCRIPT, *paths]).returncode

    def test_flip_keys_do_not_select(self):
        head = dict(BASE, status="ported", validation={"verdict": "success"})
        self.assertEqual(self.changed(head), 1)

    def test_provenance_keys_do_not_select(self):
        head = dict(BASE, guide_version="1.0.4", model_versions=["unknown"])
        self.assertEqual(self.changed(head), 1)

    def test_recipe_fields_still_select(self):
        head = dict(BASE, guide_version="1.0.4", cross_compile=True)
        self.assertEqual(self.changed(head), 0)
        head = dict(BASE, upstream=dict(BASE["upstream"], ref="1" * 40))
        self.assertEqual(self.changed(head), 0)


if __name__ == "__main__":
    unittest.main()
