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
"""Tests for scripts/ci/check_versions.py.

marketplace.json carried 0.1.0 long after plugin.json moved on, and plugin.json itself sat at
0.1.0 through several tool tags. The check must catch both.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
CHECK = os.path.join(REPO, "scripts", "ci", "check_versions.py")


class TestCheckVersions(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.git("init", "-q")
        self.git("config", "user.email", "test@example.com")
        self.git("config", "user.name", "test")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def git(self, *args):
        subprocess.run(["git", "-C", self.tmp, *args], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def manifests(self, plugin, market):
        for rel, doc in (("plugins/cheri-pit/.plugin/plugin.json", {"version": plugin}),
                         (".plugin/marketplace.json", {"metadata": {"version": market}})):
            path = os.path.join(self.tmp, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as fh:
                json.dump(doc, fh)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "manifests", "--allow-empty")

    def check(self):
        return subprocess.run(["python3", CHECK, "--root", self.tmp],
                              capture_output=True, text=True)

    def test_matching_versions_at_the_latest_tag_pass(self):
        self.manifests("0.3.12", "0.3.12")
        self.git("tag", "v0.3.12")
        r = self.check()
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_marketplace_mismatch_fails(self):
        self.manifests("0.3.12", "0.1.0")
        r = self.check()
        self.assertEqual(r.returncode, 1)
        self.assertIn("marketplace.json", r.stderr)

    def test_version_behind_latest_tag_fails(self):
        self.manifests("0.1.0", "0.1.0")
        self.git("tag", "v0.3.4")
        r = self.check()
        self.assertEqual(r.returncode, 1)
        self.assertIn("behind the latest tag v0.3.4", r.stderr)

    def test_tags_compare_numerically_not_alphabetically(self):
        self.manifests("0.3.10", "0.3.10")
        self.git("tag", "v0.3.9")
        self.git("tag", "v0.3.10")
        self.assertEqual(self.check().returncode, 0)

    def test_no_tags_skips_the_tag_comparison(self):
        self.manifests("0.3.12", "0.3.12")
        r = self.check()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("no v* tags", r.stdout)

    def test_non_semver_plugin_version_fails(self):
        self.manifests("latest", "latest")
        self.assertEqual(self.check().returncode, 1)


if __name__ == "__main__":
    unittest.main()
