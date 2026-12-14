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
"""Tests for --resume: resume-state.sh and the assessor that runs it.

`--resume` was broken end to end. It skips Phase 0, whose output is the only source of the
standard dispatch context, and the assessor never emitted `pinned_ref`, so no resumed agent had a
pin. The assessor re-derived state by re-running builds with hand-rolled checks. It read
`baseline_commit`, a renamed field, and keyed its decision on a "prepare script" that no longer
exists. And it answered in prose the supervisor had to scrape. It had never run: two ports
resumed by bypassing it.

Run:  python3 -m unittest discover -s tests -v
"""
import os
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
PLUGIN = os.path.join(REPO, "plugins", "cheri-pit")
STATE = os.path.join(PLUGIN, "skills", "cheri-pit", "resume-state.sh")

RECIPE = ("project.yaml", "Dockerfile", "cherilinux.patch", "build.sh", "test.sh", "PATCHES.md")


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def git(cwd, *args):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True,
                          text=True).stdout.strip()


class TestResumeState(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        self.proj = os.path.join(self.root, "projects", "demo")
        self.tree = os.path.join(self.root, "_work", "demo")
        os.makedirs(self.proj)
        os.makedirs(self.tree)
        git(self.tree, "init", "-q", ".")
        git(self.tree, "config", "user.email", "t@t")
        git(self.tree, "config", "user.name", "t")
        self.put(os.path.join(self.tree, "src.c"), "int x;\n")
        git(self.tree, "add", "-A")
        git(self.tree, "commit", "-qm", "upstream")
        self.ref = git(self.tree, "rev-parse", "HEAD")
        self.put(os.path.join(self.proj, "build.sh"), "#!/bin/bash\n")

    def put(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(text)

    def header(self, phase="Phase 4 (Build)", status="in-progress", build="in-progress",
               test="not-started", cc=False, extra=""):
        self.put(os.path.join(self.proj, "port-notes.md"),
                 f'---\nphase: "{phase}"\nstatus: "{status}"\nbuild_status: "{build}"\n'
                 f'test_status: "{test}"\npinned_ref: "{self.ref}"\nversion: "v1.0"\n'
                 f'cross_compile: {str(cc).lower()}\nlast_agent: "build-fixer"\n'
                 f"build_fixer_dispatches: 2\ntest_fixer_dispatches: 0\n"
                 f"finalizer_dispatches: 0\n{extra}---\n\n# notes\n")

    def state(self, *extra):
        r = subprocess.run(["bash", STATE, "demo", *extra], cwd=self.root,
                           capture_output=True, text=True)
        out = {}
        for line in r.stdout.splitlines():
            k, _, v = line.partition(": ")
            out.setdefault(k, []).append(v)
        return r, out

    def one(self, out, key):
        return out.get(key, [None])[0]

    def test_the_standard_context_comes_from_the_header(self):
        """The missing piece: a resumed run had no pinned ref to give any agent."""
        self.header()
        r, out = self.state()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.one(out, "PINNED_REF"), self.ref)
        self.assertEqual(self.one(out, "TARGET_DIR"), "_work/demo")
        self.assertEqual(self.one(out, "PORT_NOTES"), "projects/demo/port-notes.md")
        self.assertEqual(self.one(out, "VERSION"), "v1.0")
        self.assertEqual(self.one(out, "CROSS_COMPILE"), "false")

    def test_a_clean_build_phase_resumes_there(self):
        self.header()
        _, out = self.state()
        self.assertNotIn("ANOMALY", out)
        self.assertEqual(self.one(out, "RESUME_ACTION"), "resume")
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 4 (Build)")
        self.assertIn("TRIAGE_FIRST", out, "no errors-by-file.json: triage must run first")
        self.assertEqual(self.one(out, "RESUME_AGENT"), "cheri-triage")
        for f in ("errors-by-file.json", "triage-partition.json"):
            self.put(os.path.join(self.tree, f), "{}\n")
        git(self.tree, "status")                       # the handoffs are untracked, not dirty
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_AGENT"), "cheri-build-fixer")

    def test_a_phase_its_prerequisites_do_not_support_is_pulled_back(self):
        self.header(phase="Phase 6 (Finalize)", build="failed")
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 4 (Build)")
        self.assertIn("build_status is failed", self.one(out, "PULLED_BACK"))

    def test_failed_tests_pull_a_native_port_back_to_phase_5(self):
        self.header(phase="Phase 6 (Finalize)", build="success", test="failed")
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 5 (Test)")
        self.assertEqual(self.one(out, "RESUME_AGENT"), "cheri-test-fixer")

    def test_cross_compile_skips_the_test_phase(self):
        self.header(phase="Phase 5 (Test)", build="success", test="skipped", cc=True)
        _, out = self.state("--cross-compile")
        self.assertEqual(self.one(out, "RESUME_ACTION"), "resume")
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 6 (Finalize)")

    def test_a_cross_compile_mismatch_is_an_anomaly(self):
        """The micropython resume: the flag and the recorded mode disagreed."""
        self.header(phase="Phase 5 (Test)", build="success", test="skipped", cc=True)
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_ACTION"), "ask-user")
        self.assertTrue(any("cross_compile" in a for a in out["ANOMALY"]))

    def test_validation_needs_the_recipe(self):
        self.header(phase="Phase 7 (Validate)", build="success", test="success")
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 6 (Finalize)")
        for f in RECIPE:
            self.put(os.path.join(self.proj, f), "x\n")
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 7 (Validate)")
        self.assertEqual(self.one(out, "RESUME_AGENT"), "cheri-validator")

    def test_status_routes_before_phase(self):
        cases = (("completed", "Phase 8 (Complete)", "", "done"),
                 ("blocked", "Phase 4 (Build)",
                  "escalation:\n  reason: \"r\"\n  trigger: \"replans-exhausted\"\n", "escalate"),
                 ("in-progress", "Phase 4 (Build)",
                  "escalation:\n  reason: \"r\"\n  trigger: \"replans-exhausted\"\n"
                  "  resolution: \"pending\"\n", "escalate"),
                 ("failed", "Phase 4 (Build)", "", "ask-user"))
        for status, phase, extra, action in cases:
            with self.subTest(status=status):
                self.header(phase=phase, status=status, build="success", test="success",
                            extra=extra)
                _, out = self.state()
                self.assertEqual(self.one(out, "RESUME_ACTION"), action, out)

    def test_an_interrupted_agents_edits_are_an_anomaly(self):
        self.header()
        self.put(os.path.join(self.tree, "src.c"), "int y;\n")
        _, out = self.state()
        self.assertEqual(self.one(out, "RESUME_ACTION"), "ask-user")
        self.assertTrue(any("uncommitted" in a for a in out["ANOMALY"]))
        self.assertEqual(self.one(out, "RESUME_PHASE"), "Phase 4 (Build)",
                         "the computed phase is still shown")

    def test_an_interrupted_fan_out_is_an_anomaly(self):
        self.header()
        os.makedirs(os.path.join(self.root, "_work", "demo-fixer-0"))
        _, out = self.state()
        self.assertTrue(any("fan-out" in a for a in out["ANOMALY"]))

    def test_a_scratch_tree_off_the_pin_is_an_anomaly(self):
        self.header()
        git(self.tree, "checkout", "-q", "--orphan", "other")
        git(self.tree, "commit", "-qm", "unrelated")
        _, out = self.state()
        self.assertTrue(any("not a descendant" in a for a in out["ANOMALY"]))

    def test_a_missing_scratch_tree_points_at_phase_0(self):
        self.header()
        subprocess.run(["rm", "-rf", self.tree], check=True)
        _, out = self.state()
        self.assertTrue(any("re-run Phase 0" in a for a in out["ANOMALY"]))

    def test_no_port_notes_means_start_fresh(self):
        r, _ = self.state()
        self.assertEqual(r.returncode, 2)
        self.assertIn("fresh port", r.stderr)


class TestAssessorPrompt(unittest.TestCase):

    def test_the_assessor_runs_the_script_and_no_builds(self):
        text = read_text(os.path.join(PLUGIN, "agents", "cheri-assessor.md"))
        self.assertIn("resume-state.sh", text)
        for gone in ("baseline_commit", "build.sh\" 2>/dev/null", "morello_elf", "git apply --check",
                     "ASSESSMENT_START", "RECOMMENDED_PHASE"):
            self.assertNotIn(gone, text)

    def test_the_assessor_can_honour_the_port_notes_contract(self):
        fm = read_text(os.path.join(PLUGIN, "agents", "cheri-assessor.md")).split("---")[1]
        tools = next(l for l in fm.splitlines() if l.startswith("tools:"))
        self.assertIn("Edit", tools)
        self.assertNotIn("Write", tools)

    def test_the_supervisor_routes_on_the_script(self):
        skill = read_text(os.path.join(PLUGIN, "skills", "cheri-pit", "SKILL.md"))
        path = skill[skill.index("## Resume Path"):]
        self.assertLess(path.index("resume-state.sh"), path.index("cheri-assessor"),
                        "the context must exist before the assessor is dispatched")
        for action in ("`resume`", "`done`", "`escalate`", "`ask-user`"):
            self.assertIn(action, path)


if __name__ == "__main__":
    unittest.main()
