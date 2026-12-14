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
"""Tests for the Parallel Fix Protocol: partition -> check -> fan-out -> fix -> merge.

Nothing in this path had ever demonstrably run. Each class pins one way it failed silently:

  partition.py         -- unioned every file sharing a header, so one ubiquitous header glued the
                          whole inventory into one group. shared_headers was empty BY
                          CONSTRUCTION, and "parallel" meant one fixer with all the work (the
                          micropython inventory: 32 errors in one partition, 0 in the other).
  check-partition.sh   -- the invariant lived as a heredoc in SKILL.md and did not check the
                          0..P-1 ids that fan-out and apply iterate over.
  apply-partitions.sh  -- fixers wrote their patch inside the worktree, one level below where the
                          merge looked, and `git diff` dropped anything they had committed.
  SKILL.md ap-sites    -- the systemic check aborted on the first stale ap-sites*.json, so the
                          files a fan-out leaves behind disabled it for every later cycle.

Run:  python3 -m unittest discover -s tests -v
"""
import itertools
import json
import os
import random
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SKILLS = os.path.join(REPO, "plugins", "cheri-pit", "skills", "cheri-pit")
AGENTS = os.path.join(REPO, "plugins", "cheri-pit", "agents")
PARTITION = os.path.join(SKILLS, "partition.sh")
CHECK = os.path.join(SKILLS, "check-partition.sh")
FAN_OUT = os.path.join(SKILLS, "fan-out.sh")
APPLIER = os.path.join(SKILLS, "apply-partitions.sh")

sys.path.insert(0, SKILLS)
import partition as partition_py  # noqa: E402


def run(script, *args, cwd=None):
    return subprocess.run(["bash", script, *args], cwd=cwd or REPO,
                          capture_output=True, text=True)


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def write_json(path, doc):
    with open(path, "w") as fh:
        json.dump(doc, fh)


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def inventory(files):
    """files: [(path, errors, warnings, includes)]"""
    fs = [{"path": p, "errors": e, "warnings": w, "ap_categories": [], "includes": inc}
          for p, e, w, inc in files]
    return {"target": "demo", "generated_from": "demo-build.log",
            "total_errors": sum(f["errors"] for f in fs),
            "total_warnings": sum(f["warnings"] for f in fs), "files": fs}


def work(inv, part):
    by = {f["path"]: f for f in inv["files"]}
    return sum(by[p]["errors"] + by[p]["warnings"] for p in part["files"])


class TestPartitioner(unittest.TestCase):

    def hub_inventory(self):
        """Twelve files that all include config.h, in three clusters of four sharing a header."""
        files = []
        for c, i in itertools.product(range(3), range(4)):
            files.append((f"src/m{c}_{i}.c", 5, 0, ["config.h", f"mod{c}.h"]))
        return inventory(files)

    def test_one_ubiquitous_header_no_longer_collapses_the_fan_out(self):
        inv = self.hub_inventory()
        out = partition_py.partition(inv)
        self.assertEqual(out["recommended_strategy"], "parallel")
        self.assertEqual(out["recommended_parallelism"], 3)
        self.assertEqual(sorted(work(inv, p) for p in out["partitions"]), [20, 20, 20])
        self.assertIn("config.h", out["shared_headers"])

    def test_the_split_cuts_the_hub_before_the_clusters(self):
        """Headers below the hub keep their files together where the balance allows it."""
        out = partition_py.partition(self.hub_inventory())
        for c in range(3):
            homes = {p["id"] for p in out["partitions"]
                     for f in p["files"] if f.startswith(f"src/m{c}_")}
            self.assertEqual(len(homes), 1, f"cluster {c} was split: {out}")
        self.assertEqual(out["shared_headers"], ["config.h"])

    def test_a_header_with_errors_groups_with_its_includers(self):
        inv = inventory([("include/obj.h", 3, 0, []), ("a.c", 1, 0, ["obj.h"]),
                         ("b.c", 1, 0, ["obj.h"])])
        out = partition_py.partition(inv)
        self.assertEqual([p["files"] for p in out["partitions"]],
                         [["a.c", "b.c", "include/obj.h"]])

    def test_warnings_are_work(self):
        """CHERI warnings count toward the build goal metric, so they drive the fan-out too."""
        inv = inventory([(f"f{i}.c", 0, 10, []) for i in range(9)])
        out = partition_py.partition(inv)
        self.assertEqual(out["recommended_parallelism"], 3)
        self.assertEqual(sorted(work(inv, p) for p in out["partitions"]), [30, 30, 30])

    def test_output_is_independent_of_input_order(self):
        inv = self.hub_inventory()
        shuffled = dict(inv, files=list(reversed(inv["files"])))
        self.assertEqual(json.dumps(partition_py.partition(inv), sort_keys=True),
                         json.dumps(partition_py.partition(shuffled), sort_keys=True))

    def test_randomized_invariants(self):
        """The handoff's 20,000-inventory experiment found shared_headers always empty. Now it
        is reachable, and every partition still passes the invariant and a balance bound."""
        rng = random.Random(6)
        headers = [f"h{i}.h" for i in range(8)]
        shared_seen = 0
        for _ in range(2000):
            n = rng.randint(1, 30)
            files = [(f"f{i:02d}.c", rng.randint(0, 12), rng.randint(0, 6),
                      rng.sample(headers, rng.randint(0, 3))) for i in range(n)]
            inv = inventory(files)
            out = partition_py.partition(inv)
            parts = out["partitions"]
            allf = [f for p in parts for f in p["files"]]
            self.assertEqual(sorted(allf), sorted(f[0] for f in files))
            self.assertEqual(len(allf), len(set(allf)))
            self.assertEqual([p["id"] for p in parts], list(range(len(parts))))
            self.assertEqual(out["recommended_parallelism"], max(1, len(parts)))
            where = {f: p["id"] for p in parts for f in p["files"]}
            spanned = sorted(h for h in headers
                             if len({where[f[0]] for f in files if h in f[3]}) > 1)
            self.assertEqual(out["shared_headers"], spanned)
            if len(parts) > 1:
                total = sum(e + w for _, e, w, _ in files)
                cap = -(-total // len(parts))
                biggest = max(e + w for _, e, w, _ in files)
                self.assertLessEqual(max(work(inv, p) for p in parts), cap + max(cap, biggest))
            shared_seen += bool(spanned)
        self.assertGreater(shared_seen, 100)

    def test_the_script_writes_what_the_module_computes(self):
        with tempfile.TemporaryDirectory() as tmp:
            inv, out = os.path.join(tmp, "inv.json"), os.path.join(tmp, "tp.json")
            write_json(inv, self.hub_inventory())
            r = run(PARTITION, inv, out)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("3 partition(s), strategy=parallel", r.stdout)
            self.assertEqual(json.load(open(out)), partition_py.partition(self.hub_inventory()))


class TestCheckPartition(unittest.TestCase):

    def check(self, inv, par):
        with tempfile.TemporaryDirectory() as tmp:
            a, b = os.path.join(tmp, "inv.json"), os.path.join(tmp, "tp.json")
            write_json(a, inv)
            write_json(b, par)
            return run(CHECK, a, b)

    def par(self, *file_lists, ids=None):
        ids = ids or list(range(len(file_lists)))
        return {"target": "demo", "recommended_strategy": "parallel",
                "recommended_parallelism": len(file_lists), "shared_headers": [],
                "partitions": [{"id": i, "files": fs, "est_errors": 1}
                               for i, fs in zip(ids, file_lists)]}

    INV = inventory([("a.c", 1, 0, []), ("b.c", 1, 0, []), ("c.c", 1, 0, [])])

    def test_the_partitioners_own_output_passes(self):
        r = self.check(self.INV, partition_py.partition(self.INV))
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("PARTITION_OK", r.stdout)

    def test_overlap_is_bad(self):
        r = self.check(self.INV, self.par(["a.c", "b.c"], ["b.c", "c.c"]))
        self.assertEqual(r.returncode, 1)
        self.assertIn("disjoint=False", r.stdout)

    def test_a_dropped_file_is_bad_and_named(self):
        r = self.check(self.INV, self.par(["a.c"], ["b.c"]))
        self.assertEqual(r.returncode, 1)
        self.assertIn("unassigned: c.c", r.stdout)

    def test_ids_must_be_the_iteration_order(self):
        r = self.check(self.INV, self.par(["a.c"], ["b.c", "c.c"], ids=[0, 2]))
        self.assertEqual(r.returncode, 1)
        self.assertIn("ids=False", r.stdout)

    def test_parallelism_must_match(self):
        par = self.par(["a.c"], ["b.c", "c.c"])
        par["recommended_parallelism"] = 3
        self.assertIn("count=False", self.check(self.INV, par).stdout)

    def test_unreadable_input_is_exit_2(self):
        self.assertEqual(run(CHECK).returncode, 2)
        self.assertEqual(run(CHECK, "/nonexistent/a", "/nonexistent/b").returncode, 2)


class TestFanOutAndMerge(unittest.TestCase):
    """End to end with real git worktrees: fan out, let fixers edit, merge, clean up."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.work = os.path.join(self.tmp.name, "_work")
        self.tree = os.path.join(self.work, "demo")
        os.makedirs(self.tree)
        git(self.tree, "init", "-q", ".")
        git(self.tree, "config", "user.email", "t@t")
        git(self.tree, "config", "user.name", "t")
        for i in range(3):
            self.put(self.tree, f"f{i}.c", f"int v{i}=1;\n")
        git(self.tree, "add", "-A")
        git(self.tree, "commit", "-qm", "base")
        self.pj = os.path.join(self.tree, "triage-partition.json")
        write_json(self.pj, {"target": "demo", "recommended_strategy": "parallel",
                             "recommended_parallelism": 3, "shared_headers": [],
                             "partitions": [{"id": i, "files": [f"f{i}.c"], "est_errors": 1}
                                            for i in range(3)]})
        with open(os.path.join(self.tree, ".git", "info", "exclude"), "a") as fh:
            fh.write("triage-partition.json\n")

    def put(self, d, name, text):
        with open(os.path.join(d, name), "w") as fh:
            fh.write(text)

    def wt(self, n):
        return os.path.join(self.work, f"demo-fixer-{n}")

    def fan_out(self):
        r = run(FAN_OUT, self.tree, self.pj)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    def test_committed_uncommitted_and_empty_fixers_all_merge(self):
        r = self.fan_out()
        self.assertIn("BASE: ", r.stdout)
        self.assertEqual(len(re.findall(r"^WORKTREE: \d ", r.stdout, re.M)), 3)
        self.put(self.wt(0), "f0.c", "int v0=2;\n")              # left uncommitted
        self.put(self.wt(1), "f1.c", "int v1=2;\n")              # committed (CHERI-WIP style)
        git(self.wt(1), "commit", "-qam", "CHERI-WIP: fixer 1")
        # fixer 2 changes nothing
        r = run(APPLIER, self.tree, self.pj)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("MERGED: fixer-0", r.stdout)
        self.assertIn("MERGED: fixer-1", r.stdout)
        self.assertIn("EMPTY: fixer-2", r.stdout)
        self.assertIn("APPLIED: 3/3", r.stdout)
        self.assertIn("FIRST_CONFLICT: none", r.stdout)
        self.assertEqual(read_text(os.path.join(self.tree, "f0.c")), "int v0=2;\n")
        self.assertEqual(read_text(os.path.join(self.tree, "f1.c")), "int v1=2;\n",
                         "a fixer's committed work was dropped")
        self.assertEqual(read_text(os.path.join(self.tree, "f2.c")), "int v2=1;\n")
        for n in range(3):
            self.assertTrue(os.path.isfile(os.path.join(self.work, f"demo-fixer-{n}.patch")))

    def test_remove_cleans_up_worktrees_with_uncommitted_edits(self):
        self.fan_out()
        self.put(self.wt(0), "f0.c", "int v0=2;\n")
        run(APPLIER, self.tree, self.pj)
        r = run(FAN_OUT, "--remove", self.tree, self.pj)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.count("REMOVED:"), 3)
        for n in range(3):
            self.assertFalse(os.path.exists(self.wt(n)))
        git(self.tree, "commit", "-qam", "CHERI-WIP: parallel build fixes")   # step h
        self.fan_out()                                          # the next cycle can fan out again

    def test_conflict_stops_at_the_partition_and_keeps_earlier_ones(self):
        self.fan_out()
        self.put(self.wt(0), "f0.c", "int v0=2;\n")
        self.put(self.wt(1), "f0.c", "int v0=3;\n")             # out of scope, collides with 0
        self.put(self.wt(2), "f2.c", "int v2=2;\n")
        r = run(APPLIER, self.tree, self.pj)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("WARNING: fixer-1 edited files outside its partition", r.stdout)
        self.assertIn("FIRST_CONFLICT: 1", r.stdout)
        self.assertEqual(read_text(os.path.join(self.tree, "f0.c")), "int v0=2;\n")
        self.assertEqual(read_text(os.path.join(self.tree, "f2.c")), "int v2=1;\n",
                         "applied past the conflict")

    def test_a_missing_worktree_is_a_conflict_not_a_skip(self):
        self.fan_out()
        git(self.tree, "worktree", "remove", "--force", self.wt(0))
        r = run(APPLIER, self.tree, self.pj)
        self.assertEqual(r.returncode, 1)
        self.assertIn("FIRST_CONFLICT: 0", r.stdout)

    def test_untracked_files_are_reported(self):
        self.fan_out()
        self.put(self.wt(2), "compat.h", "#pragma once\n")
        r = run(APPLIER, self.tree, self.pj)
        self.assertIn("WARNING: fixer-2 left untracked files, NOT in its patch: compat.h", r.stdout)

    def test_fan_out_refuses_a_dirty_scratch_tree(self):
        self.put(self.tree, "f0.c", "int v0=9;\n")
        r = run(FAN_OUT, self.tree, self.pj)
        self.assertEqual(r.returncode, 1)
        self.assertIn("REFUSED", r.stdout)
        self.assertFalse(os.path.exists(self.wt(0)))

    def test_fan_out_refuses_a_leftover_worktree(self):
        self.fan_out()
        r = run(FAN_OUT, self.tree, self.pj)
        self.assertEqual(r.returncode, 1)
        self.assertIn("--remove", r.stdout)

    def test_empty_partition_list_and_usage_are_exit_2(self):
        write_json(self.pj, {"target": "demo", "partitions": []})
        self.assertEqual(run(APPLIER, self.tree, self.pj).returncode, 2)
        self.assertEqual(run(FAN_OUT, self.tree, self.pj).returncode, 2)
        self.assertEqual(run(APPLIER).returncode, 2)
        self.assertEqual(run(FAN_OUT).returncode, 2)


class TestPromptsMatchTheScripts(unittest.TestCase):

    def test_constrained_fixers_no_longer_write_their_own_patch(self):
        text = read_text(os.path.join(AGENTS, "cheri-build-fixer.md"))
        block = text[text.index("## Constrained Mode"):]
        self.assertNotRegex(block, r"git diff\s*>")
        self.assertNotIn("Patch file:", block)
        self.assertIn("Worktree: _work/{target-name}-fixer-{N}", block)

    def test_skill_uses_the_scripts_not_inline_logic(self):
        text = read_text(os.path.join(SKILLS, "SKILL.md"))
        proto = text[text.index("## Parallel Fix Protocol"):text.index("## Scribe Protocol")]
        for script in ("check-partition.sh", "fan-out.sh", "apply-partitions.sh"):
            self.assertIn(script, proto)
        self.assertNotIn("<<'PY'", proto)
        self.assertNotIn("worktree add", proto)


class TestSystemicCheckAcrossCycles(unittest.TestCase):
    """Runs the SKILL.md derivation itself. It used to stop at the first stale ap-sites*.json,
    and a fan-out leaves one ap-sites-fixer-N.json per fixer behind for every later cycle."""

    @classmethod
    def setUpClass(cls):
        text = read_text(os.path.join(SKILLS, "SKILL.md"))
        m = re.search(r"python3 - _work/\{target-name\} \{build\|test\}[^\n]*<<'PY'\n(.*?)\n\s*PY\n",
                      text, re.S)
        cls.code = textwrap.dedent(m.group(1))

    def derive(self, root, cycle):
        return subprocess.run([sys.executable, "-", root, "build", str(cycle)], input=self.code,
                              capture_output=True, text=True).stdout

    def sites(self, root, name, cycle, lines):
        write_json(os.path.join(root, name),
                   {"target": "demo", "phase": "build", "cycle": cycle,
                    "sites": [{"ap": "AP01", "file": "a.c", "line": ln} for ln in lines]})

    def test_a_fan_out_counts_every_fixer_and_ignores_stale_files(self):
        with tempfile.TemporaryDirectory() as root:
            self.sites(root, "ap-sites.json", 3, [1])                # a previous cycle
            self.sites(root, "ap-sites-fixer-0.json", 4, [10, 11, 12])
            self.sites(root, "ap-sites-fixer-1.json", 4, [20, 21])
            out = self.derive(root, 4)
        self.assertIn("SYSTEMIC AP01 5", out)
        self.assertIn("AP_SITES_STALE", out)

    def test_leftover_fixer_files_do_not_block_a_later_sequential_cycle(self):
        with tempfile.TemporaryDirectory() as root:
            self.sites(root, "ap-sites-fixer-0.json", 4, [10])
            self.sites(root, "ap-sites.json", 5, [1, 2, 3, 4, 5])
            out = self.derive(root, 5)
        self.assertIn("SYSTEMIC AP01 5", out)


if __name__ == "__main__":
    unittest.main()
