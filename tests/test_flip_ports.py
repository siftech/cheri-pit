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
"""End-to-end test of scripts/ci/flip_ports.sh, run off-server.

A copy of the working tree becomes a throwaway git repo whose `main` is pushed to a bare repo
(FLIP_PUSH_URL), and a hand-written validated.txt names one port. The fixture demotes that port
to wip in the copy (CI's own flip job promotes real ports, so none is guaranteed to stay wip).
The flip must record that port as ported, pass the corpus gate, and push one commit — and the
provenance it publishes (validation.runner, the commit message) must be opaque ids, never CI URLs.

Run:  python3 -m unittest discover -s tests -v
"""
import os
import shutil
import subprocess
import tempfile
import unittest

import yaml

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
PORT = "zlib"     # any committed port works; setUp demotes it to wip in the copy


def git(cwd, *args):
    return subprocess.run(["git", "-C", cwd, *args], check=True, capture_output=True,
                          text=True).stdout.strip()


class TestFlipPorts(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.work = os.path.join(self.tmp, "work")
        shutil.copytree(REPO, self.work, symlinks=True, ignore=shutil.ignore_patterns(
            ".git", "_work", "test-results", "__pycache__", "book", ".claude", ".claude-plugin"))
        self.demote_to_wip(os.path.join(self.work, "projects", PORT, "project.yaml"))
        git(self.work, "init", "-q", "-b", "main")
        git(self.work, "config", "user.email", "test@example.com")
        git(self.work, "config", "user.name", "test")
        git(self.work, "add", "-A")
        git(self.work, "commit", "-q", "-m", "fixture")
        self.bare = os.path.join(self.tmp, "remote.git")
        subprocess.run(["git", "clone", "-q", "--bare", self.work, self.bare], check=True)
        with open(os.path.join(self.work, "validated.txt"), "w") as fh:
            fh.write(f"{PORT} sha256:{'0' * 64}\n")
        # flip_ports.sh refuses to flip unless a validated.meta sits beside validated.txt and its
        # CI_PIPELINE_ID matches the flip's pipeline (the F3 provenance gate added after this test
        # was first written). validate_port.sh writes this file on its normal path; model it here,
        # with CI_PIPELINE_ID matching flip()'s CI_PIPELINE_ID=555 — else the flip exits 0 having
        # recorded nothing and the port stays wip.
        with open(os.path.join(self.work, "validated.meta"), "w") as fh:
            fh.write("CI_PIPELINE_ID=555\nCI_JOB_ID=777\n")

    @staticmethod
    def demote_to_wip(path):
        with open(path) as fh:
            doc = yaml.safe_load(fh)
        doc["status"] = "wip"
        doc.pop("validation", None)
        with open(path, "w") as fh:
            yaml.safe_dump(doc, fh, sort_keys=False)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def flip(self):
        env = dict(os.environ, FLIP_PUSH_URL=self.bare, CI_DEFAULT_BRANCH="main",
                   CI_COMMIT_SHA=git(self.work, "rev-parse", "HEAD"),
                   CI_JOB_ID="777", CI_PIPELINE_ID="555",
                   CI_JOB_URL="https://ci.example.invalid/-/jobs/777",
                   CI_PIPELINE_URL="https://ci.example.invalid/-/pipelines/555")
        return subprocess.run(["bash", os.path.join(self.work, "scripts", "ci", "flip_ports.sh")],
                              cwd=self.work, env=env, capture_output=True, text=True)

    def test_flip_records_the_port_and_publishes_only_opaque_ids(self):
        with open(os.path.join(self.work, "projects", PORT, "project.yaml")) as fh:
            before = yaml.safe_load(fh)
        self.assertEqual(before["status"], "wip", "fixture port must start as wip")

        r = self.flip()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

        pushed = git(self.bare, "show", f"main:projects/{PORT}/project.yaml")
        doc = yaml.safe_load(pushed)
        self.assertEqual(doc["status"], "ported")
        self.assertEqual(doc["validation"]["runner"], "gitlab-ci:job/777")

        message = git(self.bare, "log", "-1", "--format=%B", "main")
        self.assertIn("pipeline 555", message)
        for published in (message, pushed):
            self.assertNotIn("ci.example.invalid", published)


if __name__ == "__main__":
    unittest.main()
