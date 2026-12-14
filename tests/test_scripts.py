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
"""Tests for the plugin's shell helpers.

Covers scripts introduced to replace silently-broken inline logic, e.g.:

  resolve-port-notes.sh  -- the hooks previously extracted with a leading-slash-anchored pattern
                            while SKILL.md emits relative paths, so both Agent-matcher hooks fell
                            through to `find | head -1` and gated on an arbitrary project.

The parallel-fixing scripts (partition, check-partition, fan-out, apply-partitions) are covered
in test_parallel.py.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SKILLS = os.path.join(REPO, "plugins", "cheri-pit", "skills", "cheri-pit")
RESOLVER = os.path.join(SKILLS, "resolve-port-notes.sh")
DEPS = os.path.join(SKILLS, "require-py-deps.sh")


def run(script, *args, cwd=None, env=None):
    e = dict(os.environ)
    e.setdefault("CLAUDE_PROJECT_DIR", REPO)
    if env:
        e.update(env)
    return subprocess.run(["bash", script, *args], cwd=cwd or REPO, env=e,
                          capture_output=True, text=True)


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class TestResolvePortNotes(unittest.TestCase):
    """A real port directory is used as the fixture; any committed port works."""

    @classmethod
    def setUpClass(cls):
        candidates = sorted(d for d in os.listdir(os.path.join(REPO, "projects"))
                            if os.path.isfile(os.path.join(REPO, "projects", d, "port-notes.md")))
        if not candidates:
            raise unittest.SkipTest("no committed port-notes.md to resolve against")
        cls.port = candidates[0]
        cls.abs_path = os.path.join(REPO, "projects", cls.port, "port-notes.md")

    def test_relative_path_resolves(self):
        """The exact case that was broken: SKILL.md emits relative paths."""
        r = run(RESOLVER, f"Port-notes: projects/{self.port}/port-notes.md")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), self.abs_path)

    def test_absolute_path_resolves(self):
        r = run(RESOLVER, f"see {self.abs_path} for state")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), self.abs_path)

    def test_bare_port_dir_resolves(self):
        r = run(RESOLVER, f"notes at {self.port}/port-notes.md")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), self.abs_path)

    def test_no_path_refuses_rather_than_guessing(self):
        """The old fallback picked an arbitrary port out of 30. Refusing is strictly better."""
        r = run(RESOLVER, "dispatch the build fixer please")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stdout.strip(), "")

    def test_unknown_port_refuses(self):
        r = run(RESOLVER, "projects/definitely-not-a-real-port/port-notes.md")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stdout.strip(), "")

    def test_usage_error_is_exit_2(self):
        r = run(RESOLVER)
        self.assertEqual(r.returncode, 2)

    def test_picks_the_named_port_not_just_any(self):
        """Guards the specific regression: resolving to some *other* project's notes."""
        ports = sorted(d for d in os.listdir(os.path.join(REPO, "projects"))
                       if os.path.isfile(os.path.join(REPO, "projects", d, "port-notes.md")))
        if len(ports) < 2:
            self.skipTest("needs >= 2 ports")
        target = ports[-1]
        r = run(RESOLVER, f"Port-notes: projects/{target}/port-notes.md")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(),
                         os.path.join(REPO, "projects", target, "port-notes.md"))


class TestCheckPatch(unittest.TestCase):
    """Phase 6 patch gate. The inline SKILL.md version ran `git apply --check` unconditionally,
    which exits 128 on an empty patch, so zlib -- a port that needs no source changes -- failed
    its own gate and the supervisor had to hand-verify and override it."""

    CHECK = os.path.join(SKILLS, "check-patch.sh")

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        self.scratch = os.path.join(self.root, "_work", "demo")
        os.makedirs(self.scratch)
        os.makedirs(os.path.join(self.root, "projects", "demo"))
        git(self.scratch, "init", "-q")
        git(self.scratch, "config", "user.email", "t@example.com")
        git(self.scratch, "config", "user.name", "t")
        self.write(os.path.join(self.scratch, "a.c"), "int a;\n")
        git(self.scratch, "add", "a.c")
        git(self.scratch, "commit", "-q", "-m", "base")
        self.ref = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.scratch,
                                  capture_output=True, text=True).stdout.strip()
        self.patch = os.path.join(self.root, "projects", "demo", "cherilinux.patch")

    def write(self, path, text):
        with open(path, "w") as fh:
            fh.write(text)

    def check(self):
        r = run(self.CHECK, "demo", self.ref, cwd=self.root)
        self.assertEqual(r.stdout.strip().splitlines()[-1], f"PATCH_CHECK: {r.returncode}", r.stdout)
        return r

    def test_empty_patch_passes_when_the_port_needed_no_changes(self):
        self.write(self.patch, "")
        self.assertEqual(self.check().returncode, 0)

    def test_empty_patch_over_a_modified_tree_fails(self):
        # Not "empty is fine": here the finalizer lost the diff.
        self.write(self.patch, "")
        self.write(os.path.join(self.scratch, "a.c"), "int a; /* CHERI */\n")
        git(self.scratch, "commit", "-q", "-am", "CHERI-WIP")
        r = self.check()
        self.assertEqual(r.returncode, 1)
        self.assertIn("lost changes", r.stdout)

    def test_real_patch_that_applies_passes(self):
        self.write(os.path.join(self.scratch, "a.c"), "int a; /* CHERI */\n")
        git(self.scratch, "commit", "-q", "-am", "CHERI-WIP")
        diff = subprocess.run(["git", "diff", f"{self.ref}..HEAD"], cwd=self.scratch,
                              capture_output=True, text=True).stdout
        self.write(self.patch, diff)
        self.assertEqual(self.check().returncode, 0)

    def test_patch_that_does_not_apply_fails(self):
        self.write(self.patch, "--- a/a.c\n+++ b/a.c\n@@ -1 +1 @@\n-int nope;\n+int b;\n")
        self.assertEqual(self.check().returncode, 1)

    def test_missing_patch_fails(self):
        self.assertEqual(self.check().returncode, 1)

    def test_new_untracked_source_is_flagged(self):
        # `git add -u` in the finalizer never stages new files.
        self.write(self.patch, "")
        self.write(os.path.join(self.scratch, "cheri_compat.h"), "#pragma once\n")
        self.assertIn("cheri_compat.h", self.check().stdout)

    def test_scratch_tree_is_left_untouched(self):
        self.write(self.patch, "--- a/a.c\n+++ b/a.c\n@@ -1 +1 @@\n-int a;\n+int b;\n")
        self.check()
        self.assertEqual(read_text(os.path.join(self.scratch, "a.c")), "int a;\n")
        wt = subprocess.run(["git", "worktree", "list"], cwd=self.scratch,
                            capture_output=True, text=True).stdout
        self.assertEqual(len(wt.strip().splitlines()), 1, wt)

    def test_usage_and_bad_ref_are_exit_2(self):
        self.assertEqual(run(self.CHECK, cwd=self.root).returncode, 2)
        self.assertEqual(run(self.CHECK, "demo", "0" * 40, cwd=self.root).returncode, 2)

    def test_skill_uses_the_script_not_an_inline_apply(self):
        skill = read_text(os.path.join(SKILLS, "SKILL.md"))
        self.assertIn("check-patch.sh", skill)
        self.assertNotIn("apply --check", skill)


class TestCleanBuildPartition(unittest.TestCase):
    """partition.py emits partitions: [] for a clean build (no error files), and the schema's
    minItems: 1 rejected it, so a SUCCESSFUL first build escalated to the user (zlib, Tier 3)."""

    VALIDATE = os.path.join(SKILLS, "validate-handoff.sh")
    PARTITION = os.path.join(SKILLS, "partition.sh")

    def validate(self, doc):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "triage-partition.json")
            with open(p, "w") as fh:
                json.dump(doc, fh)
            return run(self.VALIDATE, "triage-partition", p).returncode

    def test_clean_build_output_of_the_real_partitioner_is_valid(self):
        with tempfile.TemporaryDirectory() as tmp:
            inv, out = os.path.join(tmp, "errors-by-file.json"), os.path.join(tmp, "tp.json")
            with open(inv, "w") as fh:
                json.dump({"target": "zlib", "total_errors": 0, "files": []}, fh)
            r = run(self.PARTITION, inv, out)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            doc = json.load(open(out))
        self.assertEqual((doc["recommended_strategy"], doc["partitions"]), ("sequential", []))
        self.assertEqual(self.validate(doc), 0)

    def test_parallel_still_requires_a_partition(self):
        doc = {"target": "t", "recommended_strategy": "parallel", "recommended_parallelism": 2,
               "shared_headers": [], "partitions": []}
        self.assertEqual(self.validate(doc), 1)


class TestVerifyScriptsRunFromScratch(unittest.TestCase):
    """verify-build.sh / verify-test.sh ran the recipe from the REPO ROOT, while the template and
    the Dockerfile run it from the upstream source root. A template-conforming build.sh failed
    (ncurses: ./configure not found, 127). Both git-diff gates also ran from the repo root, where
    the upstream pinned ref does not exist, so they measured nothing; and the deletion-ratio
    compare used bc, which the base image lacks. All three failed silently."""

    VB = os.path.join(SKILLS, "verify-build.sh")
    VT = os.path.join(SKILLS, "verify-test.sh")

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        self.proj = os.path.join(self.root, "projects", "demo")
        self.scratch = os.path.join(self.root, "_work", "demo")
        os.makedirs(self.proj)
        os.makedirs(self.scratch)
        git(self.scratch, "init", "-q")
        git(self.scratch, "config", "user.email", "t@example.com")
        git(self.scratch, "config", "user.name", "t")
        self.put(os.path.join(self.scratch, "configure"), "#!/bin/sh\n")
        self.put(os.path.join(self.scratch, "src.c"), "".join(f"int v{i};\n" for i in range(20)))
        git(self.scratch, "add", ".")
        git(self.scratch, "commit", "-q", "-m", "upstream")
        self.ref = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.scratch,
                                  capture_output=True, text=True).stdout.strip()

    def put(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write(text)

    # A recipe that ASSUMES the source root, as templates/build.sh.tmpl says it may.
    SRC_ROOT_BUILD = "#!/bin/bash\n# -Wcheri\nset -e\n[ -f configure ] || exit 127\ntouch prog\n"
    # The guard style of the 10 committed recipes that cd themselves (sqlite, curl, lz4, ...).
    GUARDED_BUILD = ('#!/bin/bash\n# -Wcheri\nset -e\nif [ ! -f configure ] && [ -d "_work/demo" ]; '
                     'then\n    cd "_work/demo"\nfi\n[ -f configure ] || exit 127\ntouch prog\n')

    def vb(self):
        return run(self.VB, "demo", "_work/demo/prog", self.ref, cwd=self.root).stdout

    def test_source_root_recipe_builds(self):
        self.put(os.path.join(self.proj, "build.sh"), self.SRC_ROOT_BUILD)
        out = self.vb()
        self.assertIn("PASS: build exits 0", out)
        self.assertIn("PASS: binary exists", out, "binary path is still relative to the repo root")
        self.assertTrue(os.path.isfile(os.path.join(self.root, "demo-verify-build.log")),
                        "the log must stay where callers look for it")

    def test_guarded_cd_recipes_still_build(self):
        # Compatibility with the committed corpus: the guard is a no-op from the scratch tree.
        self.put(os.path.join(self.proj, "build.sh"), self.GUARDED_BUILD)
        self.assertIn("PASS: build exits 0", self.vb())

    def test_missing_scratch_tree_warns_and_falls_back(self):
        self.put(os.path.join(self.proj, "build.sh"), self.GUARDED_BUILD)
        shutil.rmtree(self.scratch)
        out = run(self.VB, "demo", "prog", self.ref, cwd=self.root).stdout
        self.assertIn("WARN: scratch tree present", out)

    def test_deletion_ratio_is_measured_in_the_scratch_tree(self):
        self.put(os.path.join(self.proj, "build.sh"), self.SRC_ROOT_BUILD)
        self.put(os.path.join(self.scratch, "src.c"), "int v0;\n")      # -19 +0 lines
        self.assertIn("FAIL: deletion ratio < 3:1", self.vb())

    def test_small_diff_passes_the_ratio(self):
        self.put(os.path.join(self.proj, "build.sh"), self.SRC_ROOT_BUILD)
        with open(os.path.join(self.scratch, "src.c"), "a") as fh:
            fh.write("int extra;\n")
        self.assertIn("PASS: deletion ratio < 3:1", self.vb())

    def test_unmeasurable_diff_is_reported_not_zero(self):
        self.put(os.path.join(self.proj, "build.sh"), self.SRC_ROOT_BUILD)
        out = run(self.VB, "demo", "_work/demo/prog", "0" * 40, cwd=self.root).stdout
        self.assertIn("WARN: deletion ratio measurable", out)

    def warn_build(self, n):
        """A recipe that emits n CHERI warnings, in clang's diagnostic shape."""
        lines = "".join(f"echo 'src.c:{i}:1: warning: cast drops provenance [-Wcheri-provenance]'\n"
                        for i in range(1, n + 1))
        self.put(os.path.join(self.proj, "build.sh"),
                 "#!/bin/bash\n# -Wcheri\n" + lines + "touch prog\n")

    def notes(self, residual):
        ar = (f"  accepted_residual:\n    cheri_warnings: {residual}\n    reason: \"inherent\"\n"
              if residual is not None else "")
        self.put(os.path.join(self.proj, "port-notes.md"),
                 f"---\nphase: \"Phase 4 (Build)\"\nbuild:\n  errors: 0\n{ar}---\n\nbody\n")

    def test_warnings_within_the_accepted_residual_pass(self):
        # The goal metric already subtracts accepted_residual; the verdict must agree with it.
        self.warn_build(2)
        self.notes(2)
        out = self.vb()
        self.assertIn("PASS: zero CHERI warnings — 2 present, all within the accepted residual of 2", out)
        self.assertIn("METRIC_BUILD_GOAL: 0", out)

    def test_warnings_beyond_the_residual_fail(self):
        self.warn_build(3)
        self.notes(2)
        self.assertIn("FAIL: zero CHERI warnings — 3 CHERI warnings remain (2 accepted)", self.vb())

    def test_no_residual_means_zero_tolerance(self):
        self.warn_build(1)
        self.notes(None)
        self.assertIn("FAIL: zero CHERI warnings", self.vb())

    def worktree(self):
        wt = os.path.join(self.root, "_work", "demo-fixer-0")
        git(self.scratch, "worktree", "add", "-q", "--detach", wt, "HEAD")
        return wt

    def test_tree_builds_and_measures_the_worktree_without_recording(self):
        """A constrained fixer verifies its own worktree; its count is not the cycle's."""
        self.put(os.path.join(self.proj, "build.sh"),
                 "#!/bin/bash\n# -Wcheri\n[ -f configure ] || exit 127\npwd > built-here\ntouch prog\n")
        self.notes(None)
        wt = self.worktree()
        out = run(self.VB, "--tree", "_work/demo-fixer-0", "demo", "prog", self.ref,
                  cwd=self.root).stdout
        self.assertIn("PASS: build exits 0", out)
        self.assertTrue(os.path.isfile(os.path.join(wt, "built-here")))
        self.assertFalse(os.path.exists(os.path.join(self.scratch, "built-here")))
        self.assertTrue(os.path.isfile(os.path.join(self.root, "demo-fixer-0-verify-build.log")),
                        "parallel fixers must not share one log")
        self.assertIn("LEDGER: not recorded", out)
        self.assertNotIn("convergence", read_text(os.path.join(self.proj, "port-notes.md")))

    def test_tree_prefers_its_own_binary(self):
        self.put(os.path.join(self.proj, "build.sh"), self.SRC_ROOT_BUILD)
        wt = self.worktree()
        self.put(os.path.join(self.root, "prog"), "stale\n")     # a repo-root path that exists
        run(self.VB, "--tree", "_work/demo-fixer-0", "demo", "prog", self.ref, cwd=self.root)
        out = run(self.VB, "--tree", "_work/demo-fixer-0", "demo", "prog", self.ref,
                  cwd=self.root).stdout
        self.assertIn("PASS: binary exists", out)
        self.assertTrue(os.path.isfile(os.path.join(wt, "prog")))

    def test_smoke_command_keeps_its_quoting(self):
        """verify-test.sh ran `strace ... $SMOKE_CMD`: word splitting passed `"print(1)"` with
        its quotes as the argument. A stand-in strace just runs the command it was given."""
        shim = os.path.join(self.root, "bin")
        self.put(os.path.join(shim, "strace"),
                 '#!/bin/bash\nwhile [ $# -gt 0 ]; do case "$1" in -f) shift ;; -e) shift 2 ;;'
                 ' *) break ;; esac; done\nexec "$@"\n')
        os.chmod(os.path.join(shim, "strace"), 0o755)
        self.put(os.path.join(self.proj, "test.sh"), "#!/bin/bash\necho 'CHERI_PIT_TESTS: 1/1'\n")
        self.put(os.path.join(self.scratch, "prog"), "")
        self.notes(None)
        smoke = "printf '%s\\n' \"two words\" > smoke.out"
        r = run(self.VT, "demo", "_work/demo/prog", self.ref, smoke, cwd=self.root,
                env={"PATH": shim + os.pathsep + os.environ["PATH"]})
        self.assertEqual(read_text(os.path.join(self.root, "smoke.out")), "two words\n",
                         r.stdout + r.stderr)

    def test_binary_relative_to_the_scratch_tree_is_accepted(self):
        self.put(os.path.join(self.proj, "build.sh"), self.SRC_ROOT_BUILD)
        out = run(self.VB, "demo", "prog", self.ref, cwd=self.root).stdout
        self.assertIn("PASS: binary exists", out)

    def test_verify_test_runs_from_scratch_and_sees_tampering(self):
        self.put(os.path.join(self.proj, "test.sh"),
                 "#!/bin/bash\n" + "# padding\n" * 10 + "[ -f configure ] || exit 127\n"
                 "echo 'Test 1 PASS'\necho 'CHERI_PIT_TESTS: 1/1'\n")
        self.put(os.path.join(self.scratch, "prog"), "")
        self.put(os.path.join(self.scratch, "tests", "test_basic.c"), "int t;\n")
        git(self.scratch, "add", "tests/test_basic.c")   # tracked, so the diff sees it
        out = run(self.VT, "demo", "prog", self.ref, "true", cwd=self.root).stdout
        self.assertIn("PASS: binary exists", out, "scratch-relative binary path")
        self.assertIn("INFO: test exit code = 0", out)
        self.assertIn("WARN: no test tampering", out)
        self.assertIn("tests/test_basic.c", out)


class TestResidualQuery(unittest.TestCase):
    """verify-build.sh reads accepted_residual through record-metric.sh, the one reader of it."""

    RM = os.path.join(SKILLS, "record-metric.sh")

    def test_every_committed_port_header_answers(self):
        for d in sorted(os.listdir(os.path.join(REPO, "projects"))):
            p = os.path.join(REPO, "projects", d, "port-notes.md")
            if d == "EXAMPLE" or not os.path.isfile(p):
                continue
            r = run(self.RM, p, "residual")
            self.assertEqual(r.returncode, 0, f"{d}: {r.stderr}")
            self.assertRegex(r.stdout.strip(), r"^[0-9]+$", d)

    def test_query_does_not_write(self):
        p = os.path.join(REPO, "projects", "zlib", "port-notes.md")
        before = read_text(p)
        run(self.RM, p, "residual")
        self.assertEqual(read_text(p), before)


class TestRecipeCdGuards(unittest.TestCase):
    """The verify scripts now run recipes from _work/<name>/. A recipe with an UNGUARDED
    `cd _work/<name>` would then fail (that path does not exist from inside the scratch tree),
    and would already fail in the Dockerfile. Every committed one is guarded; keep it that way."""

    def test_every_scratch_cd_in_a_recipe_is_guarded(self):
        bad = []
        for d in sorted(os.listdir(os.path.join(REPO, "projects"))):
            for s in ("build.sh", "test.sh"):
                p = os.path.join(REPO, "projects", d, s)
                if not os.path.isfile(p):
                    continue
                lines = read_text(p).splitlines()
                for i, l in enumerate(lines):
                    if re.match(r'^\s*cd\s+"?_work/', l):
                        window = " ".join(lines[max(0, i - 3):i])
                        if not re.search(r'\bif\b.*_work/', window):
                            bad.append(f"{d}/{s}:{i + 1}")
        self.assertEqual(bad, [], "unguarded cd into the scratch tree")


class TestSetHeader(unittest.TestCase):
    """Header edits by `sed -i` left ncurses' port-notes.md mode 0400 on a macOS Docker mount
    (sed -i renames a temp file over the original). set-header writes in place."""

    SH = os.path.join(SKILLS, "set-header.sh")
    NOTES = ('---\nphase: "Phase 3 (Plan & Scripts)"\n# a hand-written comment\n'
             'build_fixer_dispatches: 2\nlast_agent: "planner"\nbuild:\n  errors: 0\n---\n\n'
             '# Body\nprose line: not a header key\n')

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.p = os.path.join(self.tmp.name, "port-notes.md")
        with open(self.p, "w") as fh:
            fh.write(self.NOTES)
        os.chmod(self.p, 0o640)

    def test_sets_and_increments_preserving_everything_else(self):
        r = run(self.SH, self.p, 'phase=Phase 4 (Build)', "build_fixer_dispatches+=1",
                "last_agent=build-fixer")
        self.assertEqual(r.returncode, 0, r.stderr)
        expected = (self.NOTES.replace('phase: "Phase 3 (Plan & Scripts)"', 'phase: "Phase 4 (Build)"')
                    .replace("build_fixer_dispatches: 2", "build_fixer_dispatches: 3")
                    .replace('last_agent: "planner"', 'last_agent: "build-fixer"'))
        self.assertEqual(read_text(self.p), expected)

    def test_mode_and_inode_are_kept(self):
        ino = os.stat(self.p).st_ino
        run(self.SH, self.p, "last_agent=x")
        st = os.stat(self.p)
        self.assertEqual((st.st_mode & 0o777, st.st_ino), (0o640, ino))

    def test_unwritable_file_is_refused_with_the_fix(self):
        os.chmod(self.p, 0o400)
        r = run(self.SH, self.p, "last_agent=x")
        self.assertEqual(r.returncode, 1)
        self.assertIn("chmod 644", r.stderr)

    def test_new_key_is_added_inside_the_header(self):
        run(self.SH, self.p, "test_fixer_dispatches+=1")
        head = read_text(self.p).split("---\n")[1]
        self.assertIn("test_fixer_dispatches: 1", head)

    def test_mapping_keys_and_bad_increments_are_refused(self):
        self.assertEqual(run(self.SH, self.p, "build=1").returncode, 2)
        self.assertEqual(run(self.SH, self.p, "phase+=1").returncode, 2)
        self.assertEqual(read_text(self.p), self.NOTES, "a refused edit must not write")

    def test_skill_tells_the_supervisor_to_use_it(self):
        skill = read_text(os.path.join(SKILLS, "SKILL.md"))
        self.assertIn("set-header.sh", skill)
        self.assertIn("Don't use `sed -i`", skill)

    def header(self):
        import yaml
        return yaml.safe_load(read_text(self.p).split("---\n")[1])

    def test_dotted_keys_write_an_escalation(self):
        """The supervisor had to hand-edit the escalation block: this helper was scalars-only."""
        r = run(self.SH, self.p, "status=blocked", "escalation.reason=AP50 at 54 sites",
                "escalation.trigger=systemic-recurrence", "escalation.systemic_sites=54")
        self.assertEqual(r.returncode, 0, r.stderr)
        h = self.header()
        self.assertEqual(h["escalation"], {"reason": "AP50 at 54 sites",
                                           "trigger": "systemic-recurrence",
                                           "systemic_sites": 54})
        self.assertEqual(h["build"], {"errors": 0}, "the neighbouring mapping is untouched")
        self.assertIn("# a hand-written comment", read_text(self.p))

    def test_a_dotted_key_updates_one_field_in_place(self):
        run(self.SH, self.p, "escalation.reason=r", "escalation.trigger=replans-exhausted",
            "escalation.resolution=pending")
        run(self.SH, self.p, "escalation.resolution=continue", "build.errors+=2")
        h = self.header()
        self.assertEqual(list(h["escalation"]), ["reason", "trigger", "resolution"])
        self.assertEqual(h["escalation"]["resolution"], "continue")
        self.assertEqual(h["build"]["errors"], 2)
        self.assertEqual(read_text(self.p).count("escalation:"), 1)

    def test_a_dotted_key_through_a_scalar_is_refused(self):
        self.assertEqual(run(self.SH, self.p, "phase.x=1").returncode, 2)
        self.assertEqual(run(self.SH, self.p, "build.errors.x=1").returncode, 2)
        self.assertEqual(read_text(self.p), self.NOTES)

    def test_the_replan_bound_the_escalation_protocol_asks_for(self):
        """SKILL.md's 'continue' answer sets convergence.<phase>.replan_bound, two levels down,
        and the ledger that record-metric.py wrote must survive it."""
        with open(self.p, "w") as fh:
            fh.write(self.NOTES.replace("build:\n", "convergence:\n  build:\n    series: [9, 4]\n"
                                                    "    replans: 2\nbuild:\n"))
        r = run(self.SH, self.p, "convergence.build.replan_bound=4")
        self.assertEqual(r.returncode, 0, r.stderr)
        h = self.header()
        self.assertEqual(h["convergence"]["build"],
                         {"series": [9, 4], "replans": 2, "replan_bound": 4})
        self.assertEqual(h["build"], {"errors": 0})
        self.assertIn("    series: [9, 4]", read_text(self.p))


class TestRequirePyDeps(unittest.TestCase):

    def test_exit_code_is_zero_or_three(self):
        r = run(DEPS)
        self.assertIn(r.returncode, (0, 3), r.stderr)

    def test_missing_deps_explain_themselves(self):
        """A missing dependency must never be phrased as an artifact problem.

        The whole point of the distinct exit code is that callers stopped reporting
        ModuleNotFoundError as "Schema drift in the artifact you just wrote".
        """
        r = run(DEPS)
        if r.returncode == 3:
            self.assertIn("DEPENDENCY problem", r.stderr)
            self.assertNotIn("schema drift", r.stderr.lower())
            self.assertIn("pyyaml", r.stderr.lower())


class TestBumpVersion(unittest.TestCase):
    """The guide-updater's inline `PATCH + 1` ignored tags: the micropython port bumped to
    1.0.40 while ports-v/guide-v 1.0.40 and 1.0.41 sat on unmerged zlib branches, and
    commit-deliverables.sh refused to tag. It also bumped the working file, so a re-dispatch
    bumped twice."""

    BUMP = os.path.join(SKILLS, "bump-version.sh")

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = self.tmp.name
        git(self.repo, "init", "-q", ".")
        git(self.repo, "config", "user.email", "t@t")
        git(self.repo, "config", "user.name", "t")
        os.makedirs(os.path.join(self.repo, "guide"))
        self.set_version("1.0.39")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "base")

    def set_version(self, v):
        with open(os.path.join(self.repo, "guide", "VERSION"), "w") as fh:
            fh.write(v + "\n")

    def bump(self):
        return run(self.BUMP, env={"CLAUDE_PROJECT_DIR": self.repo})

    def version(self):
        return read_text(os.path.join(self.repo, "guide", "VERSION")).strip()

    def test_bumps_the_patch_version(self):
        r = self.bump()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("VERSION_BUMPED: 1.0.39 → 1.0.40", r.stdout)
        self.assertEqual(self.version(), "1.0.40")

    def test_skips_versions_whose_tags_exist(self):
        git(self.repo, "tag", "ports-v1.0.40")
        git(self.repo, "tag", "guide-v1.0.41")
        r = self.bump()
        self.assertIn("SKIPPED: 1.0.40 (ports-v1.0.40 exists)", r.stdout)
        self.assertIn("SKIPPED: 1.0.41 (guide-v1.0.41 exists)", r.stdout)
        self.assertEqual(self.version(), "1.0.42")

    def test_a_re_run_does_not_bump_twice(self):
        self.bump()
        r = self.bump()
        self.assertIn("VERSION_BUMPED: 1.0.39 → 1.0.40", r.stdout)
        self.assertEqual(self.version(), "1.0.40")

    def test_a_malformed_version_is_exit_2(self):
        self.set_version("v1.0")
        git(self.repo, "commit", "-qam", "bad")
        self.assertEqual(self.bump().returncode, 2)
        self.assertEqual(self.version(), "v1.0")

    def test_the_guide_updater_calls_it_instead_of_computing(self):
        text = read_text(os.path.join(REPO, "plugins", "cheri-pit", "agents",
                                      "cheri-guide-updater.md"))
        self.assertIn("bump-version.sh", text)
        self.assertNotIn("PATCH + 1", text)
        self.assertNotRegex(text, r">\s*guide/VERSION")


class TestSmokeCheck(unittest.TestCase):
    """The fault gate traced SIGSEGV only and counted any `si_code=0x`. A binary dying of SIGBUS
    BUS_ADRALN, a capability misalignment (AP36, AP37, AP52, AP67), read as zero CHERI faults.
    That is how the micropython cross-compile port's binary dies on startup. A stand-in strace
    prints the signal line a real one would, then runs the command."""

    SMOKE = os.path.join(SKILLS, "smoke-check.sh")
    VT = os.path.join(SKILLS, "verify-test.sh")

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        shim = os.path.join(self.root, "bin")
        os.makedirs(shim)
        with open(os.path.join(shim, "strace"), "w") as fh:
            fh.write('#!/bin/bash\nwhile [ $# -gt 0 ]; do case "$1" in -f) shift ;; -e) shift 2 ;;'
                     ' *) break ;; esac; done\n[ -n "${FAKE_STRACE_LINE:-}" ] && '
                     'echo "$FAKE_STRACE_LINE" >&2\nexec "$@"\n')
        os.chmod(os.path.join(shim, "strace"), 0o755)
        self.path = shim + os.pathsep + os.environ["PATH"]

    def smoke(self, cmd, line=""):
        return run(self.SMOKE, "demo", cmd, cwd=self.root,
                   env={"PATH": self.path, "FAKE_STRACE_LINE": line})

    def test_capability_misalignment_is_a_cheri_fault(self):
        r = self.smoke("exit 135", "--- SIGBUS {si_signo=SIGBUS, si_code=BUS_ADRALN, si_addr=0x4} ---")
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("CHERI_FAULTS: 1", r.stdout)
        self.assertIn("SMOKE: fail", r.stdout)

    def test_the_four_cheri_si_codes_count(self):
        for code in "abcd":
            with self.subTest(si_code=code):
                r = self.smoke("exit 139", f"[pid 7] --- SIGSEGV {{si_signo=SIGSEGV, si_code=0x{code}, si_addr=0x0}} ---")
                self.assertIn("CHERI_FAULTS: 1", r.stdout)

    def test_other_faults_are_not_cheri_faults_but_still_fail(self):
        for line in ("--- SIGSEGV {si_signo=SIGSEGV, si_code=SEGV_MAPERR, si_addr=0x0} ---",
                     "--- SIGBUS {si_signo=SIGBUS, si_code=BUS_ADRERR, si_addr=0x0} ---"):
            with self.subTest(line=line):
                r = self.smoke("exit 139", line)
                self.assertIn("CHERI_FAULTS: 0", r.stdout)
                self.assertEqual(r.returncode, 1)

    def test_a_clean_run_passes(self):
        r = self.smoke("true")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("SMOKE: pass", r.stdout)
        self.assertTrue(os.path.isfile(os.path.join(self.root, "demo-smoke.log")))

    def test_verify_test_fails_a_misaligned_binary(self):
        proj = os.path.join(self.root, "projects", "demo")
        scratch = os.path.join(self.root, "_work", "demo")
        os.makedirs(proj)
        os.makedirs(scratch)
        git(scratch, "init", "-q", ".")
        git(scratch, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
            "--allow-empty", "-m", "up")
        ref = subprocess.run(["git", "rev-parse", "HEAD"], cwd=scratch, capture_output=True,
                             text=True).stdout.strip()
        with open(os.path.join(proj, "test.sh"), "w") as fh:
            fh.write("#!/bin/bash\necho 'CHERI_PIT_TESTS: 1/1'\n")
        with open(os.path.join(scratch, "prog"), "w") as fh:
            fh.write("")
        r = run(self.VT, "demo", "_work/demo/prog", ref, "exit 135", cwd=self.root,
                env={"PATH": self.path,
                     "FAKE_STRACE_LINE": "--- SIGBUS {si_signo=SIGBUS, si_code=BUS_ADRALN} ---"})
        self.assertIn("FAIL: zero CHERI faults (strace)", r.stdout)
        self.assertIn("VERDICT: FAIL", r.stdout)

    def test_the_template_uses_the_same_definition(self):
        tmpl = read_text(os.path.join(SKILLS, "templates", "test.sh.tmpl"))
        self.assertIn("signal=sigsegv,sigbus", tmpl)
        self.assertIn("BUS_ADRALN", tmpl)

    def test_cross_compile_mode_does_not_run_the_binary(self):
        """Cross-compile hosts are not Morello. A purecap ELF still loads on a non-Morello
        aarch64 host and then dies, which an exit code cannot tell from a real crash: the run
        saw SMOKE: fail where the answer was 'cannot run here'."""
        skill = read_text(os.path.join(SKILLS, "SKILL.md"))
        cc = skill[skill.index("### Cross-compile mode"):skill.index("### Native mode")]
        self.assertNotIn("smoke-check.sh", cc)


class TestPhaseVocabulary(unittest.TestCase):
    """`phase` was a free-text pattern. 30 ports carried 11 spellings of Phase 8, and cpython
    read `Phase 6 (Finalize)` while claiming `status: completed` (it never reached Phase 7)."""

    SCHEMA = os.path.join(REPO, "projects", "schema", "port-notes.schema.json")

    @classmethod
    def setUpClass(cls):
        with open(cls.SCHEMA, encoding="utf-8") as fh:
            cls.schema = json.load(fh)
        cls.enum = cls.schema["properties"]["phase"]["enum"]
        cls.plugin = os.path.join(REPO, "plugins", "cheri-pit")
        cls.skill = read_text(os.path.join(SKILLS, "SKILL.md"))

    def test_enum_matches_the_skill_headings(self):
        headings = set()
        for n, name in re.findall(r"(?m)^## Phase ([0-8](?:-[0-8])?): ([^→\n]+?) →", self.skill):
            names = name.split(" & ")
            for i, num in enumerate(n.split("-")):
                headings.add(f"Phase {num} ({names[min(i, len(names) - 1)].strip()})")
        self.assertEqual(set(self.enum) - {"Phase 8 (Complete)"}, headings)

    def test_skill_states_the_same_list(self):
        for v in self.enum:
            self.assertIn(f"`{v}`", self.skill)

    def test_every_phase_a_prompt_sets_is_valid(self):
        for dirpath, _, files in os.walk(self.plugin):
            for f in files:
                if not f.endswith((".md", ".sh", ".py", ".tmpl")):
                    continue
                text = read_text(os.path.join(dirpath, f))
                for v in re.findall(r"phase[=:] ?['\"]?(Phase [0-8] \([^)]*\))", text):
                    with self.subTest(file=f, phase=v):
                        self.assertIn(v, self.enum)

    def test_completed_requires_the_terminal_phase(self):
        try:
            import jsonschema
        except ImportError:
            self.skipTest("jsonschema not installed")
        base = {"phase": "Phase 8 (Complete)", "status": "completed", "build_status": "success",
                "test_status": "success", "pinned_ref": "a" * 40, "cross_compile": False,
                "last_agent": "scribe", "build_fixer_dispatches": 1, "test_fixer_dispatches": 1,
                "finalizer_dispatches": 1}
        jsonschema.validate(base, self.schema)
        for bad in ({"phase": "Phase 6 (Finalize)"}, {"phase": "Phase 8 (Final)"}):
            with self.subTest(**bad):
                with self.assertRaises(jsonschema.ValidationError):
                    jsonschema.validate(dict(base, **bad), self.schema)
        jsonschema.validate(dict(base, phase="Phase 6 (Finalize)", status="in-progress"),
                            self.schema)


class TestFixersDelegateToVerify(unittest.TestCase):
    """The fixers' exit criteria re-implemented verify-*.sh by hand, and got it wrong. They ran
    the recipe from the repo root, not the source root that ships. The build count was a bare
    grep that ignored accepted_residual. The test fixer straced the literal placeholder
    "minimal_smoke_test"."""

    AGENTS = os.path.join(REPO, "plugins", "cheri-pit", "agents")

    def exit_block(self, name):
        text = read_text(os.path.join(self.AGENTS, name))
        return text, text[text.index("## Exit Criteria"):text.index("\n## ", text.index("## Exit Criteria") + 1)]

    def test_exit_criteria_run_the_verify_scripts(self):
        for name, script in (("cheri-build-fixer.md", "verify-build.sh"),
                             ("cheri-test-fixer.md", "verify-test.sh")):
            with self.subTest(agent=name):
                _, block = self.exit_block(name)
                self.assertIn(script, block)
                self.assertNotIn("minimal_smoke_test", block)
                self.assertNotRegex(block, r"grep -c 'warning:")

    def test_no_recipe_is_run_from_the_repo_root(self):
        for name in ("cheri-build-fixer.md", "cheri-test-fixer.md"):
            with self.subTest(agent=name):
                text, _ = self.exit_block(name)
                self.assertNotRegex(text, r"(?m)^[^(`]*`?bash projects/\{target-name\}/(build|test)\.sh")
                self.assertNotIn("bash {target-name}-test.sh", text)


class TestBuildPort(unittest.TestCase):
    """scripts/build-port.sh is the documented way to reproduce a port. It must drive the shared
    port-docker.sh commands (base, port build, test run) rather than its own."""

    SCRIPT = os.path.join(REPO, "scripts", "build-port.sh")
    DRY = {"PD_DRY_RUN": "true"}

    def test_dry_run_builds_base_then_port_then_tests(self):
        r = run(self.SCRIPT, "zlib", env=self.DRY)
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = [l for l in r.stdout.splitlines() if l.startswith("[DRY RUN]")]
        self.assertEqual(len(lines), 3, r.stdout)
        self.assertIn("infra/base/Dockerfile", lines[0])
        self.assertIn("--network=host -t cheri-port-zlib", lines[1])
        self.assertIn("CHERI_LINUX_IMAGE=", lines[1])
        self.assertIn("docker run --rm --network=host cheri-port-zlib bash /tmp/test.sh", lines[2])

    def test_no_test_stops_after_the_build(self):
        r = run(self.SCRIPT, "zlib", "--no-test", env=self.DRY)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("docker run", r.stdout)
        self.assertIn("BUILT: zlib", r.stdout)

    def test_unknown_port_and_bad_usage_are_exit_2(self):
        for args in (("no-such-port",), (), ("zlib", "--bogus"), ("zlib", "lz4")):
            with self.subTest(args=args):
                self.assertEqual(run(self.SCRIPT, *args, env=self.DRY).returncode, 2)


class TestBatchTesterMetadata(unittest.TestCase):
    """test-all-ports.sh used to treat unreadable cross_compile metadata as cross-compile: tests
    skipped, port reported PASS. It must report the port as failed instead."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.tmp, "scripts", "lib"))
        for rel in ("scripts/test-all-ports.sh", "scripts/lib/port-docker.sh"):
            shutil.copy(os.path.join(REPO, rel), os.path.join(self.tmp, rel))
        self.port("good", "status: ported\ncross_compile: false\n")
        # Parses, but cross_compile is absent and `build` is not a mapping.
        self.port("broken", "status: ported\nbuild: not-a-mapping\n")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def port(self, name, yaml_text):
        d = os.path.join(self.tmp, "projects", name)
        os.makedirs(d)
        with open(os.path.join(d, "project.yaml"), "w") as fh:
            fh.write(yaml_text)
        with open(os.path.join(d, "Dockerfile"), "w") as fh:
            fh.write("ARG CHERI_LINUX_IMAGE=cheri-linux:latest\nFROM ${CHERI_LINUX_IMAGE}\n")

    def test_unreadable_cross_compile_fails_instead_of_passing(self):
        r = subprocess.run(["bash", os.path.join(self.tmp, "scripts", "test-all-ports.sh"),
                            "--dry-run"], cwd=self.tmp, capture_output=True, text=True)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertRegex(r.stdout, r"broken\s+METADATA_FAIL")
        self.assertRegex(r.stdout, r"good\s+DRY_RUN")
        self.assertIn("Failed: 1", r.stdout)


if __name__ == "__main__":
    unittest.main()
