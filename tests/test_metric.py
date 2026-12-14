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
"""Tests for the fix-loop goal metric and the convergence ledger writer.

Background: SKILL.md called the convergence series "the sole basis for the convergence decision",
but verify-build.sh never computed an error count, verify-test.sh never computed pass/total, and
neither printed its numbers on the success path. The supervisor was asked in prose to append a
number it had no way to read, so all seven committed ledgers are hand-written -- two of them
recording re-plans convergence.py provably never asked for. These tests pin the mechanical
replacement.

Run:  python3 -m unittest discover -s tests -v
"""
import io
import os
import re
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SKILLS = os.path.join(REPO, "plugins", "cheri-pit", "skills", "cheri-pit")
RECORD = os.path.join(SKILLS, "record-metric.py")

HAVE_YAML = True
try:
    import yaml
except ImportError:                                            # pragma: no cover
    HAVE_YAML = False

FM = re.compile(r"\A---\r?\n(.*?)\r?\n---\r?\n", re.DOTALL)

MINIMAL = """---
phase: "Phase 4 (Build)"
status: "in-progress"
build_status: "in-progress"
test_status: "not-started"
pinned_ref: "{sha}"
cross_compile: false
last_agent: "build-fixer"
build_fixer_dispatches: 1
test_fixer_dispatches: 0
finalizer_dispatches: 0
build: {{ errors: 0, cheri_warnings: 0 }}
---

# notes

Some prose that must survive untouched.
""".format(sha="a" * 40)


def _read(path):
    with io.open(path, encoding="utf-8") as fh:
        return fh.read()


def run(*args):
    return subprocess.run(["python3", RECORD, *args], capture_output=True, text=True, cwd=REPO)


def header_of(path):
    t = _read(path)
    return yaml.safe_load(FM.match(t).group(1))


def metric(out, key):
    m = re.search(rf"^{key}: (\S+)", out, re.M)
    return m.group(1) if m else None


@unittest.skipUnless(HAVE_YAML, "PyYAML not installed")
class TestGoalMetric(unittest.TestCase):
    """Arithmetic. The build half never existed before; the test half was ACTIVITY, a grep
    count of anything test-shaped, which is a liveness signal rather than a pass count."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.p = os.path.join(self.tmp.name, "port-notes.md")
        io.open(self.p, "w", encoding="utf-8").write(MINIMAL)

    def tearDown(self):
        self.tmp.cleanup()

    def test_build_goal_is_errors_plus_warnings(self):
        r = run(self.p, "build", "errors=3", "cheri_warnings=5")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_GOAL"), "8")

    def test_build_goal_printed_on_the_clean_path_too(self):
        """The regression this fixes: counts used to appear only inside a FAIL detail string."""
        r = run(self.p, "build", "errors=0", "cheri_warnings=0")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_GOAL"), "0")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_ERRORS"), "0")

    def test_test_goal_is_failing_plus_faults(self):
        r = run(self.p, "test", "passing=930", "total=934", "faults=2")
        self.assertEqual(metric(r.stdout, "METRIC_TEST_FAILING"), "4")
        self.assertEqual(metric(r.stdout, "METRIC_TEST_GOAL"), "6")

    def test_unknown_counts_never_invent_a_number(self):
        ok = run(self.p, "test", "counts=unknown", "faults=0", "exit_code=0")
        self.assertEqual(metric(ok.stdout, "METRIC_TEST_COUNTS"), "unknown")
        self.assertEqual(metric(ok.stdout, "METRIC_TEST_GOAL"), "0")
        bad = run(self.p, "test", "counts=unknown", "faults=0", "exit_code=1")
        self.assertEqual(metric(bad.stdout, "METRIC_TEST_GOAL"), "1")

    def test_faults_count_even_when_all_tests_pass(self):
        r = run(self.p, "test", "passing=10", "total=10", "faults=3")
        self.assertEqual(metric(r.stdout, "METRIC_TEST_GOAL"), "3")

    def test_bad_input_is_rejected_not_guessed(self):
        self.assertEqual(run(self.p, "build", "errors=x", "cheri_warnings=0").returncode, 2)
        self.assertEqual(run(self.p, "build", "cheri_warnings=0").returncode, 2)
        self.assertEqual(run(self.p, "sideways", "errors=0").returncode, 2)


@unittest.skipUnless(HAVE_YAML, "PyYAML not installed")
class TestAcceptedResidual(unittest.TestCase):
    """micropython's 98 -Wcheri-provenance warnings are documented as inherent to its object
    representation and must not be fixed. Without a way to declare that, a mechanical ledger
    would sit at 98 forever and the backstop would demand a re-plan on every cycle."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.p = os.path.join(self.tmp.name, "port-notes.md")
        text = MINIMAL.replace(
            "build: { errors: 0, cheri_warnings: 0 }",
            "build:\n"
            "  errors: 0\n"
            "  cheri_warnings: 98\n"
            "  accepted_residual:\n"
            "    cheri_warnings: 98\n"
            '    reason: "inherent to the tagged-pointer object representation"')
        io.open(self.p, "w", encoding="utf-8").write(text)

    def tearDown(self):
        self.tmp.cleanup()

    def test_declared_residual_is_subtracted(self):
        r = run(self.p, "build", "errors=0", "cheri_warnings=98")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_GOAL"), "0")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_ACCEPTED_RESIDUAL"), "98")

    def test_raw_count_is_still_reported(self):
        """Subtracting must not hide the real number."""
        r = run(self.p, "build", "errors=0", "cheri_warnings=98")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_CHERI_WARNINGS"), "98")

    def test_regression_above_the_residual_is_still_caught(self):
        r = run(self.p, "build", "errors=0", "cheri_warnings=101")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_GOAL"), "3")

    def test_errors_are_never_excused_by_the_residual(self):
        r = run(self.p, "build", "errors=2", "cheri_warnings=98")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_GOAL"), "2")

    def test_residual_larger_than_actual_does_not_go_negative(self):
        r = run(self.p, "build", "errors=0", "cheri_warnings=10")
        self.assertEqual(metric(r.stdout, "METRIC_BUILD_GOAL"), "0")


@unittest.skipUnless(HAVE_YAML, "PyYAML not installed")
class TestLedgerWriting(unittest.TestCase):
    """The splice must survive every shape already in the corpus. Seven ports carry a ledger in
    four different shapes; a safe_load/safe_dump round trip would reformat the whole header and
    destroy hand-written comments (projects/postgres/port-notes.md has several)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, text):
        p = os.path.join(self.tmp.name, "port-notes.md")
        io.open(p, "w", encoding="utf-8").write(text)
        return p

    def test_creates_the_key_when_absent(self):
        """The normal path for a new port -- the template has no convergence key."""
        p = self.write(MINIMAL)
        self.assertEqual(run(p, "build", "errors=0", "cheri_warnings=1").returncode, 0)
        self.assertEqual(header_of(p)["convergence"]["build"]["series"], [1])

    def dispatch(self, p, n, field="build_fixer_dispatches"):
        text = re.sub(rf"^{field}: \d+$", f"{field}: {n}", _read(p), flags=re.M)
        io.open(p, "w", encoding="utf-8").write(text)

    def test_appends_across_cycles(self):
        p = self.write(MINIMAL)
        for n, w in ((1, 5), (2, 3), (3, 1)):
            self.dispatch(p, n)
            run(p, "build", "errors=0", f"cheri_warnings={w}")
        self.assertEqual(header_of(p)["convergence"]["build"]["series"], [5, 3, 1])

    def test_a_re_measure_in_the_same_dispatch_replaces_its_sample(self):
        """The micropython re-port recorded one build-fixer cycle twice ([95, 0, 0, 0] for
        three cycles): the fixer ran verify-build.sh itself, then the supervisor did."""
        p = self.write(MINIMAL)
        run(p, "build", "errors=0", "cheri_warnings=5")
        r = run(p, "build", "errors=0", "cheri_warnings=3")
        self.assertIn("replaced dispatch 1's sample with 3", r.stdout)
        b = header_of(p)["convergence"]["build"]
        self.assertEqual((b["series"], b["last_dispatch"]), ([3], 1))
        self.dispatch(p, 2)
        run(p, "build", "errors=0", "cheri_warnings=2")
        self.assertEqual(header_of(p)["convergence"]["build"]["series"], [3, 2])

    def test_a_double_measured_cycle_is_not_a_stall(self):
        """At K=2, [40, 30, 30] is REPLAN after ONE improving cycle. One sample per dispatch
        keeps it [40, 30], which is still converging."""
        p = self.write(MINIMAL)
        run(p, "build", "errors=0", "cheri_warnings=40")
        self.dispatch(p, 2)
        run(p, "build", "errors=0", "cheri_warnings=30")       # the fixer's own check
        run(p, "build", "errors=0", "cheri_warnings=30")       # the supervisor's
        r = subprocess.run(["bash", os.path.join(SKILLS, "convergence.sh"), p, "build"],
                           capture_output=True, text=True)
        self.assertIn("CONTINUE", r.stdout, r.stdout + r.stderr)

    def test_the_phases_own_counter_keys_the_sample(self):
        p = self.write(MINIMAL)
        run(p, "test", "passing=1", "total=4", "faults=0")
        self.dispatch(p, 5)                                     # build count moves, test's does not
        run(p, "test", "passing=2", "total=4", "faults=0")
        t = header_of(p)["convergence"]["test"]
        self.assertEqual((t["series"], t["last_dispatch"]), ([2], 0))

    def test_a_ledger_without_last_dispatch_still_appends(self):
        """Ledgers written before last_dispatch existed: the first record appends, then keys."""
        p = self.write(MINIMAL.replace(
            "build: { errors: 0, cheri_warnings: 0 }",
            "convergence:\n  build:\n    series: [9]\n"
            "build: { errors: 0, cheri_warnings: 0 }"))
        run(p, "build", "errors=0", "cheri_warnings=4")
        b = header_of(p)["convergence"]["build"]
        self.assertEqual((b["series"], b["last_dispatch"]), ([9, 4], 1))

    def test_phases_are_independent(self):
        p = self.write(MINIMAL)
        run(p, "build", "errors=1", "cheri_warnings=0")
        run(p, "test", "passing=1", "total=2", "faults=0")
        h = header_of(p)
        self.assertEqual(h["convergence"]["build"]["series"], [1])
        self.assertEqual(h["convergence"]["test"]["series"], [1])

    def test_flow_style_ledger_is_handled(self):
        """projects/postgres/port-notes.md keeps the whole mapping on one line."""
        p = self.write(MINIMAL.replace(
            "build: { errors: 0, cheri_warnings: 0 }",
            "convergence: { build: { series: [0] }, test: { series: [4, 2] } }\n"
            "build: { errors: 0, cheri_warnings: 0 }"))
        self.assertEqual(run(p, "build", "errors=0", "cheri_warnings=7").returncode, 0)
        h = header_of(p)
        self.assertEqual(h["convergence"]["build"]["series"], [0, 7])
        self.assertEqual(h["convergence"]["test"]["series"], [4, 2])

    def test_reordered_phases_are_handled(self):
        """projects/micropython/port-notes.md orders test: before build:."""
        p = self.write(MINIMAL.replace(
            "build: { errors: 0, cheri_warnings: 0 }",
            "convergence:\n"
            "  test:\n    series: [9]\n    replans: 1\n    last_replan_cycle: 1\n"
            "  build:\n    series: [3]\n"
            "build: { errors: 0, cheri_warnings: 0 }"))
        self.assertEqual(run(p, "test", "passing=8", "total=10", "faults=0").returncode, 0)
        h = header_of(p)
        self.assertEqual(h["convergence"]["test"]["series"], [9, 2])
        self.assertEqual(h["convergence"]["build"]["series"], [3])

    def test_replan_bookkeeping_survives_an_append(self):
        p = self.write(MINIMAL.replace(
            "build: { errors: 0, cheri_warnings: 0 }",
            "convergence:\n  build:\n    series: [9]\n    replans: 2\n    last_replan_cycle: 1\n"
            "build: { errors: 0, cheri_warnings: 0 }"))
        run(p, "build", "errors=0", "cheri_warnings=4")
        b = header_of(p)["convergence"]["build"]
        self.assertEqual(b["series"], [9, 4])
        self.assertEqual(b["replans"], 2)
        self.assertEqual(b["last_replan_cycle"], 1)

    def test_prose_and_comments_survive(self):
        p = self.write(MINIMAL.replace(
            "build: { errors: 0, cheri_warnings: 0 }",
            "# a hand-written note the writer must not eat\n"
            "build: { errors: 0, cheri_warnings: 0 }"))
        run(p, "build", "errors=0", "cheri_warnings=0")
        t = _read(p)
        self.assertIn("# a hand-written note the writer must not eat", t)
        self.assertIn("Some prose that must survive untouched.", t)

    def test_untouched_header_fields_are_byte_identical(self):
        p = self.write(MINIMAL)
        before = _read(p).splitlines()
        run(p, "build", "errors=0", "cheri_warnings=0")
        after = _read(p).splitlines()
        added = [l for l in after if l not in before]
        self.assertTrue(all("convergence" in l or "series" in l or "last_dispatch" in l
                            or l.strip() == "build:"
                            for l in added), f"unexpected lines added: {added}")

    def test_result_still_validates_against_the_schema(self):
        try:
            import jsonschema
            import json
        except ImportError:
            self.skipTest("jsonschema not installed")
        schema = json.load(open(os.path.join(REPO, "projects", "schema",
                                             "port-notes.schema.json"), encoding="utf-8"))
        p = self.write(MINIMAL)
        run(p, "build", "errors=0", "cheri_warnings=2")
        run(p, "test", "passing=1", "total=1", "faults=0")
        jsonschema.validate(header_of(p), schema)

    def test_missing_front_matter_is_an_error_not_a_silent_pass(self):
        p = self.write("no front matter here\n")
        r = run(p, "build", "errors=0", "cheri_warnings=0")
        self.assertEqual(r.returncode, 2)
        self.assertIn("front matter", r.stderr.lower())


class TestVerifyScriptParsing(unittest.TestCase):
    """The greps that produce the raw counts. The error pattern is read out of verify-build.sh
    itself: a copy here could keep passing after the script's pattern changed."""

    ERR_RE = re.search(r"BUILD_ERRORS=\$\(grep -cE '([^']+)'",
                       _read(os.path.join(SKILLS, "verify-build.sh"))).group(1)

    def count_errors(self, log):
        with tempfile.NamedTemporaryFile("w", suffix=".log", delete=False) as fh:
            fh.write(log)
            path = fh.name
        try:
            r = subprocess.run(["grep", "-cE", self.ERR_RE, path],
                               capture_output=True, text=True)
            return int(r.stdout.strip() or 0)
        finally:
            os.unlink(path)

    def test_counts_real_compiler_and_linker_diagnostics(self):
        self.assertEqual(self.count_errors(
            "foo.c:12:5: error: bad\nbar.c:3:1: error: worse\nld: error: undefined symbol: baz\n"), 3)

    def test_a_fatal_error_is_an_error(self):
        """micropython's first build died on `db.h:40:10: fatal error: 'sys/cdefs.h' file not
        found` and recorded errors=0 while the build exited 2."""
        self.assertEqual(self.count_errors(
            "../../lib/db.h:40:10: fatal error: 'sys/cdefs.h' file not found\n"), 1)

    def test_ignores_decoys_a_naive_grep_would_catch(self):
        """Script banners, make's tally and source lines are not fixable diagnostics."""
        self.assertEqual(self.count_errors(
            'ERROR: tee\'d script banner\n'
            'make: *** [Makefile:7: all] Error 2\n'
            '    printf("error: %s\\n", msg);\n'
            'echo "no errors found"\n'), 0)

    def test_clean_log_counts_zero(self):
        # grep -c prints 0 AND exits 1; the scripts guard with `|| true` + :-0.
        self.assertEqual(self.count_errors("all good\n"), 0)

    def contract(self, line):
        script = (
            'if [[ "$1" =~ ^CHERI_PIT_TESTS:[[:space:]]*([0-9]+)/([0-9]+)[[:space:]]*$ ]]; then\n'
            '  echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"\n'
            'elif [ -n "$1" ]; then echo "nonnumeric"; else echo "absent"; fi\n')
        return subprocess.run(["bash", "-c", script, "_", line],
                              capture_output=True, text=True).stdout.strip()

    def test_contract_line_parsing(self):
        self.assertEqual(self.contract("CHERI_PIT_TESTS: 930/934"), "930 934")
        self.assertEqual(self.contract("CHERI_PIT_TESTS: 0/0"), "0 0")
        self.assertEqual(self.contract("CHERI_PIT_TESTS: unknown"), "nonnumeric")
        self.assertEqual(self.contract("CHERI_PIT_TESTS: 12 / 20"), "nonnumeric")
        self.assertEqual(self.contract(""), "absent")

    def test_backfilled_recipes_emit_the_contract_line(self):
        for name in ("zlib", "micropython", "postgres"):
            p = os.path.join(REPO, "projects", name, "test.sh")
            self.assertIn("CHERI_PIT_TESTS:", _read(p),
                          f"{name}/test.sh lost its contract line")

    def test_template_carries_the_contract_line(self):
        p = os.path.join(SKILLS, "templates", "test.sh.tmpl")
        self.assertIn("CHERI_PIT_TESTS:", _read(p))


class TestQualifiedAgentNames(unittest.TestCase):
    """The probe showed subagent_type arrives as 'cheri-pit:cheri-build-fixer'. All three
    routing hooks matched bare names and fell through to their default branch, so none of the
    48 observed dispatches was acted on."""

    HOOKS = os.path.join(REPO, "plugins", "cheri-pit", "hooks")

    def normalize(self, value):
        return subprocess.run(
            ["bash", "-c", 'A="$1"; echo "${A##*:}"', "_", value],
            capture_output=True, text=True).stdout.strip()

    def test_qualified_names_normalize_to_bare(self):
        self.assertEqual(self.normalize("cheri-pit:cheri-build-fixer"), "cheri-build-fixer")
        self.assertEqual(self.normalize("cheri-pit:cheri-validator"), "cheri-validator")

    def test_bare_names_pass_through(self):
        self.assertEqual(self.normalize("cheri-build-fixer"), "cheri-build-fixer")

    def test_empty_stays_empty(self):
        self.assertEqual(self.normalize(""), "")

    def test_all_three_routing_hooks_normalize(self):
        for h in ("enforce-replan-checkpoint.sh", "validate-dispatch-count.sh",
                  "post-agent-continue.sh"):
            src = _read(os.path.join(self.HOOKS, h))
            self.assertIn('AGENT="${AGENT##*:}"', src,
                          f"{h} would ignore plugin-qualified subagent_type")


if __name__ == "__main__":
    unittest.main()
