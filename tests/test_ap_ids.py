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
"""Anti-pattern id integrity across the prompt surface.

Five of the six categories in cheri-triage.md cited the wrong AP ids, and both
rules/cheri-type-safety.md and rules/cheri-debugging.md had the same class of error. That is
load-bearing rather than cosmetic: cheri-build-fixer.md tells a constrained fixer to fix ONLY its
assigned AP categories and skip everything else, so a wrong id silently drops real errors.

Nothing caught it because the handoff schemas constrain only the SHAPE of an id
(`^AP[0-9]{2,}$`) -- `AP99` validated cleanly -- while the identical id in project.yaml was
rejected by a guide cross-check. These tests close that gap from the other side.

Run:  python3 -m unittest discover -s tests -v
"""
import io
import json
import os
import re
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
GUIDE = os.path.join(REPO, "guide", "src")
PLUGIN = os.path.join(REPO, "plugins", "cheri-pit")
VALIDATOR = os.path.join(REPO, "scripts", "ci", "validate_port.py")

# THE TRAP: eight-plus rows of ap-table.md carry backslash-escaped pipes inside a grep DETECT
# cell -- AP05, AP20, AP21, AP45, AP48, AP50, AP54, AP56. A naive line.split("|") shifts every
# later column on those rows, which silently mis-reads the SIGNAL column. Split on UNESCAPED
# pipes only. This is very likely how the original mapping got corrupted in the first place.
UNESCAPED_PIPE = re.compile(r"(?<!\\)\|")


def ap_table_rows():
    """{id: [cells]} from guide/src/ap-table.md, parsed escape-aware."""
    rows = {}
    for line in io.open(os.path.join(GUIDE, "ap-table.md"), encoding="utf-8"):
        s = line.strip()
        if not s.startswith("| AP"):
            continue
        cells = [c.strip() for c in UNESCAPED_PIPE.split(s) if c.strip()]
        if re.fullmatch(r"AP\d+", cells[0]):
            rows[cells[0]] = cells
    return rows


def guide_ids(chapter="*"):
    ids = set()
    for name in os.listdir(GUIDE):
        if not name.startswith("anti-patterns-") or not name.endswith(".md"):
            continue
        if chapter != "*" and name != f"anti-patterns-{chapter}.md":
            continue
        text = io.open(os.path.join(GUIDE, name), encoding="utf-8").read()
        ids |= set(re.findall(r"^## (AP\d+):", text, re.M))
    return ids


def prompt_files():
    out = []
    for root, _, files in os.walk(PLUGIN):
        for f in files:
            if f.endswith(".md"):
                out.append(os.path.join(root, f))
    return out


class TestParser(unittest.TestCase):
    """Pin the escape-aware parser itself -- the naive version is the bug."""

    def test_naive_split_would_mis_parse_escaped_pipes(self):
        line = r"| AP05 | Kernel data paths | grep `a\|b` | CHERITAG(0xa) | fix | ref |"
        self.assertNotEqual(len(line.strip().split("|")),
                            len(UNESCAPED_PIPE.split(line.strip())),
                            "if these ever agree the trap is gone and this guard is obsolete")

    def test_every_table_row_parses(self):
        rows = ap_table_rows()
        self.assertGreater(len(rows), 70)
        self.assertEqual(set(rows), guide_ids(),
                         "ap-table.md row set must equal the chapter heading set")


class TestCitedIdsExist(unittest.TestCase):
    """Every AP id named anywhere in the prompt surface must be a real registry entry."""

    def test_no_prompt_cites_a_nonexistent_ap(self):
        known = guide_ids()
        bad = {}
        for p in prompt_files():
            text = io.open(p, encoding="utf-8").read()
            # skip placeholder forms like APNN / AP{N} / APMM
            for ap in set(re.findall(r"\bAP\d{2,}\b", text)):
                if ap not in known:
                    bad.setdefault(os.path.relpath(p, REPO), []).append(ap)
        self.assertEqual(bad, {}, f"prompts cite ids not in the guide: {bad}")


class TestTriageMapping(unittest.TestCase):
    """Triage reads a BUILD LOG, so every id it may assign must be observable in one.

    Two invariants, because either alone is insufficient: AP06 lives in the compile chapter but
    has DETECT `-` and signal CHERIBNDERR, i.e. it is only observable at runtime. (a) alone would
    let it through; (b) excludes it.
    """

    def triage_ids(self):
        """Ids triage may ASSIGN -- i.e. those in the category bullets.

        Deliberately NOT every id in the section: the preamble also names ids that must never be
        assigned (compile-chapter patterns that emit no diagnostic at all, e.g. AP55/AP68). Those
        are a warning list, not a mapping, and scooping them up here would make this test fail on
        prose that is doing its job.
        """
        text = io.open(os.path.join(PLUGIN, "agents", "cheri-triage.md"), encoding="utf-8").read()
        start = text.index("For each file with errors, categorize by AP id")
        end = text.index("### Record the categories", start)
        ids = set()
        for line in text[start:end].split("\n"):
            m = re.match(r"- \*\*.+?\*\* \(((?:AP\d{2}(?:, )?)+)\)", line.strip())
            if m:
                ids |= set(re.findall(r"AP\d{2}", m.group(1)))
        assert ids, "no category bullets parsed -- has the format changed?"
        return ids

    def test_a_every_triage_id_is_a_compile_chapter_pattern(self):
        runtime = guide_ids("runtime") | guide_ids("subobject")
        offenders = sorted(self.triage_ids() & runtime)
        self.assertEqual(offenders, [],
                         f"triage may assign runtime-only ids it cannot observe: {offenders}")

    def test_b_every_triage_id_has_a_build_diagnostic(self):
        rows = ap_table_rows()
        bad = []
        for ap in sorted(self.triage_ids()):
            detect = rows[ap][2] if len(rows[ap]) > 2 else ""
            if not re.search(r"-W|error|failure", detect):
                bad.append((ap, detect))
        self.assertEqual(bad, [], f"triage ids with no build-log diagnostic: {bad}")

    def test_the_specific_ids_that_were_wrong_are_gone(self):
        """Regression guard naming the exact previous corruption."""
        ids = self.triage_ids()
        for ap, why in [("AP05", "kernel data paths destroy tags (runtime)"),
                        ("AP06", "sub-object bounds on symbol addr (runtime)"),
                        ("AP16", "byte-by-byte struct copy (runtime); format strings is AP07"),
                        ("AP38", "XOR free-list ptrs (runtime)"),
                        ("AP40", "ptrs in MAP_SHARED (runtime)")]:
            self.assertNotIn(ap, ids, f"{ap} is back in triage: {why}")

    def test_the_correct_replacements_are_present(self):
        ids = self.triage_ids()
        for ap, why in [("AP07", "format strings for pointers"),
                        ("AP08", "the only link-error AP"),
                        ("AP11", "the real pointer-size AP"),
                        ("AP02", "the real union type-punning AP")]:
            self.assertIn(ap, ids, f"{ap} missing from triage: {why}")


class TestSiCodeTable(unittest.TestCase):
    """rules/cheri-debugging.md maps si_codes to ids. Written as comma lists, not ranges,
    precisely so this test can check them -- a range cannot be machine-verified."""

    ROW = re.compile(r"\|\s*`0x([abcd])`\s*\|\s*(CHERI\w+)\s*\|[^|]*\|\s*([^|]+)\|")

    def rows(self):
        text = io.open(os.path.join(PLUGIN, "rules", "cheri-debugging.md"),
                       encoding="utf-8").read()
        return {m.group(2): set(re.findall(r"AP\d+", m.group(3)))
                for m in self.ROW.finditer(text)}

    def signals(self):
        out = {}
        for ap, cells in ap_table_rows().items():
            out[ap] = next((c for c in cells if "CHERI" in c and "0x" in c), "")
        return out

    def test_each_row_is_exact_in_both_directions(self):
        sig = self.signals()
        for name, listed in self.rows().items():
            actual = {a for a, s in sig.items() if name in s}
            self.assertEqual(listed, actual,
                             f"{name}: extra={sorted(listed - actual)} "
                             f"missing={sorted(actual - listed)}")

    def test_the_alignment_row_is_exact(self):
        """SIGBUS BUS_ADRALN is not a CHERI si_code, so the rows above cannot hold it."""
        text = io.open(os.path.join(PLUGIN, "rules", "cheri-debugging.md"),
                       encoding="utf-8").read()
        m = re.search(r"\|\s*SIGBUS `BUS_ADRALN`\s*\|[^|]*\|[^|]*\|\s*([^|]+)\|", text)
        self.assertIsNotNone(m, "no BUS_ADRALN row")
        listed = set(re.findall(r"AP\d+", m.group(1)))
        actual = {ap for ap, cells in ap_table_rows().items()
                  if any("BUS_ADRALN" in c for c in cells[3:4])}
        self.assertEqual(listed, actual)

    def test_all_four_si_codes_are_covered(self):
        self.assertEqual(set(self.rows()),
                         {"CHERITAG", "CHERISEAL", "CHERIBNDERR", "CHERIPERM"})

    def test_the_strace_grep_matches_every_si_code(self):
        """It was 0x[acd] -- silently missing every CHERISEAL fault, so a port whose only faults
        were sealing faults read as zero-faults and passed the gate."""
        text = io.open(os.path.join(PLUGIN, "rules", "cheri-debugging.md"),
                       encoding="utf-8").read()
        self.assertIn("si_code=0x[abcd]", text)
        self.assertNotIn("si_code=0x[acd]", text)


class TestHandoffExistenceCheck(unittest.TestCase):
    """--handoff used to validate id SHAPE only, so AP99 passed."""

    DOC = {"target": "demo", "generated_from": "demo-build.log",
           "total_errors": 1, "total_warnings": 0,
           "files": [{"path": "a.c", "errors": 1, "warnings": 0, "ap_categories": ["AP01"]}]}

    def run_on(self, doc):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as fh:
            json.dump(doc, fh)
            path = fh.name
        try:
            return subprocess.run(["python3", VALIDATOR, "--handoff", "errors-by-file", path],
                                  capture_output=True, text=True, cwd=REPO)
        finally:
            os.unlink(path)

    def test_real_id_is_accepted(self):
        self.assertEqual(self.run_on(self.DOC).returncode, 0)

    def test_nonexistent_id_is_rejected(self):
        doc = json.loads(json.dumps(self.DOC))
        doc["files"][0]["ap_categories"] = ["AP99"]
        r = self.run_on(doc)
        self.assertEqual(r.returncode, 1)
        self.assertIn("AP99", r.stderr)

    def test_empty_categories_are_fine(self):
        """The 'Other (musl)' bucket has no registry entry by design."""
        doc = json.loads(json.dumps(self.DOC))
        doc["files"][0]["ap_categories"] = []
        self.assertEqual(self.run_on(doc).returncode, 0)


if __name__ == "__main__":
    unittest.main()
