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
"""Tests for triage.sh / triage-inventory.py and the triage agent around them.

The triage agent had maxTurns: 8. It spent its first turns reading the AP table and all of
port-notes, then built from the repo root and retyped an inventory heredoc. Two runs ended with no
handoff file, and a third wrote the inventory but never partitioned it. The heredoc also opened
log paths relative to the repo root; make reports them relative to where it ran
(`../../extmod/x.c`), so every `includes` list came out empty.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import os
import re
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
PLUGIN = os.path.join(REPO, "plugins", "cheri-pit")
TRIAGE = os.path.join(PLUGIN, "skills", "cheri-pit", "triage.sh")


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)


class TestTriageScript(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        self.proj = os.path.join(self.root, "projects", "demo")
        self.tree = os.path.join(self.root, "_work", "demo")
        os.makedirs(self.proj)
        os.makedirs(os.path.join(self.tree, "ports", "unix"))
        self.put(os.path.join(self.tree, "py", "a.c"), '#include "a.h"\nint a;\n')
        self.put(os.path.join(self.tree, "py", "b.c"), '#include "a.h"\n#include <stdio.h>\n')
        self.put(os.path.join(self.tree, "py", "a.h"), "int x;\n")
        git(self.tree, "init", "-q", ".")
        git(self.tree, "add", "-A")
        git(self.tree, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "up")

    def put(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(text)

    def recipe(self, *diagnostics):
        """A build.sh that, like micropython's, runs make in a subdirectory of the source root."""
        body = "".join(f"echo '{d}'\n" for d in diagnostics)
        self.put(os.path.join(self.proj, "build.sh"),
                 "#!/bin/bash\n[ -d ports/unix ] || exit 127\necho built >> ../demo-built\n"
                 f"cd ports/unix\n{body}exit 1\n")

    def triage(self, *args):
        # CLAUDE_PROJECT_DIR is set in every real run; validate-handoff.sh finds its validator there.
        r = subprocess.run(["bash", TRIAGE, "demo", *args], cwd=self.root, capture_output=True,
                           text=True, env=dict(os.environ, CLAUDE_PROJECT_DIR=REPO))
        return r

    def inventory(self):
        with open(os.path.join(self.tree, "errors-by-file.json")) as fh:
            return {f["path"]: f for f in json.load(fh)["files"]}

    WARN = "../../py/a.c:2:1: warning: binary expression on capability types [-Wcheri-provenance]"
    ERR = "../../py/b.c:1:10: error: unknown type name 'foo'"

    def test_one_command_writes_both_valid_handoffs(self):
        self.recipe(self.WARN, self.ERR)
        r = self.triage()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("TRIAGE: ok", r.stdout)
        self.assertTrue(os.path.isfile(os.path.join(self.tree, "triage-partition.json")))
        self.assertIn("BUILD_EXIT: 1", r.stdout, "a failing build is expected, not an error")
        self.assertTrue(os.path.isfile(os.path.join(self.root, "_work", "demo-built")),
                        "the recipe must run from the source root")

    def test_make_relative_paths_resolve_and_carry_their_includes(self):
        self.recipe(self.WARN, self.ERR)
        self.triage()
        inv = self.inventory()
        self.assertEqual(sorted(inv), ["py/a.c", "py/b.c"])
        self.assertEqual(inv["py/a.c"]["includes"], ["a.h"])
        self.assertEqual((inv["py/a.c"]["warnings"], inv["py/b.c"]["errors"]), (1, 1))

    def test_an_unresolvable_path_is_reported(self):
        self.recipe("../../gen/missing.c:1:1: error: boom")
        r = self.triage()
        self.assertIn("UNRESOLVED_PATHS: 1", r.stdout)
        self.assertIn("path not found in the scratch tree", r.stdout)

    def test_categories_fold_in_without_rebuilding(self):
        self.recipe(self.WARN, self.ERR)
        self.triage()
        self.put(os.path.join(self.tree, "ap-categories.json"), json.dumps({"py/a.c": ["AP50"]}))
        r = self.triage("--reuse-log")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("CATEGORIZED: 1/2", r.stdout)
        self.assertEqual(self.inventory()["py/a.c"]["ap_categories"], ["AP50"])
        self.assertEqual(read_text(os.path.join(self.root, "_work", "demo-built")).count("built"), 1)
        with open(os.path.join(self.tree, "triage-partition.json")) as fh:
            self.assertIn("AP50", json.dumps(json.load(fh)))

    def test_a_bad_ap_id_is_refused(self):
        self.recipe(self.WARN)
        self.triage()
        self.put(os.path.join(self.tree, "ap-categories.json"), json.dumps({"py/a.c": ["pointer"]}))
        self.assertEqual(self.triage("--reuse-log").returncode, 2)

    def test_a_clean_build_is_sequential_and_valid(self):
        self.recipe()
        r = self.triage()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("STRATEGY: sequential", r.stdout)

    def test_environment_errors_are_exit_2(self):
        self.assertEqual(self.triage().returncode, 2, "no build.sh")
        self.recipe()
        self.assertEqual(self.triage("--reuse-log").returncode, 2, "no log to reuse")
        self.assertEqual(self.triage("--bogus").returncode, 2)


class TestTriagePrompt(unittest.TestCase):

    def setUp(self):
        self.text = read_text(os.path.join(PLUGIN, "agents", "cheri-triage.md"))

    def test_the_script_runs_before_any_reading(self):
        first = self.text.index("triage.sh")
        self.assertLess(first, self.text.index("## Categorize"))
        self.assertNotRegex(self.text[:first], r"\*\*Read the AP table\*\*|Read `projects/")

    def test_no_inline_pipeline_or_repo_root_build(self):
        self.assertNotIn("<<'PY'", self.text)
        self.assertNotRegex(self.text, r"(?m)^bash projects/\{target-name\}/build\.sh")
        self.assertIn("--reuse-log", self.text)

    def test_the_turn_budget_fits_the_workflow(self):
        turns = int(re.search(r"(?m)^maxTurns:\s*(\d+)", self.text).group(1))
        self.assertGreaterEqual(turns, 15)

    def test_the_supervisor_can_finish_triage_itself(self):
        skill = read_text(os.path.join(PLUGIN, "skills", "cheri-pit", "SKILL.md"))
        step = skill[skill.index("### Step 1: Triage"):skill.index("### Step 2")]
        self.assertIn("triage.sh", step)


if __name__ == "__main__":
    unittest.main()
