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
"""Tests for scripts/ci/changed_projects.sh change-detection, focused on the infra/ guard
(exit 5) and its documentation-only exception.

A docs-only infra/ change (only *.md) must NOT trip the guard; any non-.md infra/ change must
(including a .md committed alongside a non-.md file). The scripts run against a throwaway git
repo, with a subprocess env scrubbed of inherited CI_*/GITLAB_*/VALIDATE_* so the test is
independent of the surrounding CI environment (the range base comes only from the vars we set).

Run:  python3 -m unittest discover -s tests -v
"""
import os
import shutil
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SCRIPT_REL = os.path.join("scripts", "ci", "changed_projects.sh")


def git(cwd, *args):
    return subprocess.run(["git", "-C", cwd, *args], check=True,
                          capture_output=True, text=True).stdout.strip()


class TestInfraGuard(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, "r")
        for d in ("scripts/ci", "infra/base", "infra/deps", "projects/demo"):
            os.makedirs(os.path.join(self.repo, d))
        # The real scripts under test (changed_projects.sh calls recipe_changed.py).
        for rel in (SCRIPT_REL, os.path.join("scripts", "ci", "recipe_changed.py")):
            shutil.copy(os.path.join(REPO, rel), os.path.join(self.repo, rel))
        self.write("infra/base/Dockerfile", "FROM scratch\n")
        self.write("infra/README.md", "# infra docs\n")
        self.write("projects/demo/project.yaml", "name: demo\n")
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "config", "user.email", "t@example.com")
        git(self.repo, "config", "user.name", "t")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "base")
        self.base = git(self.repo, "rev-parse", "HEAD")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def write(self, rel, content):
        path = os.path.join(self.repo, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(content)

    def detect(self):
        """Commit the staged changes, run changed_projects.sh over base..HEAD, return the result.
        The env is scrubbed of inherited CI_*/GITLAB_*/VALIDATE_* so only our range vars apply."""
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "change")
        head = git(self.repo, "rev-parse", "HEAD")
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("CI_", "GITLAB_", "VALIDATE_"))}
        env["CI_COMMIT_BEFORE_SHA"] = self.base
        env["CI_COMMIT_SHA"] = head
        return subprocess.run(["bash", os.path.join(self.repo, SCRIPT_REL)],
                              cwd=self.repo, env=env, capture_output=True, text=True)

    def test_infra_md_only_does_not_trip_the_guard(self):
        self.write("infra/README.md", "# infra docs, edited\n")
        r = self.detect()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)   # not exit 5
        self.assertEqual(r.stdout.strip(), "", "docs-only infra change must select no ports")

    def test_infra_md_plus_dockerfile_trips_the_guard(self):
        self.write("infra/README.md", "# edited\n")
        self.write("infra/base/Dockerfile", "FROM scratch\nRUN true\n")
        r = self.detect()
        self.assertEqual(r.returncode, 5, r.stdout + r.stderr)

    def test_infra_script_trips_the_guard(self):
        self.write("infra/deps/x.sh", "#!/bin/sh\necho hi\n")
        r = self.detect()
        self.assertEqual(r.returncode, 5, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
