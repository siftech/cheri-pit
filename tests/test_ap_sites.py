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
"""Tests for the ap-sites handoff contract.

`_work/<name>/ap-sites.json` is the structured input to the supervisor's >=5-distinct-site
`systemic-recurrence` escalation. Before it existed, that half of the escalation vocabulary was
UNREACHABLE: SKILL.md routed on a per-AP site count taken from the port-notes "Active
Anti-Patterns" prose table -- a string neither fixer ever emitted, in a table with no site-count
column, refreshed by the scribe only after a SUCCESSFUL verification (i.e. never at the moment
the check runs). No port in the corpus has an `escalation:` block.

Two properties are pinned here beyond ordinary schema coverage:

  * the schema stores NO count -- the count is DERIVED from a `uniqueItems` enumeration, so no
    agent-narrated integer can drift from the sites actually reported;
  * both fixer prompts really do reference the file. That grep is the exact check that would
    have caught the original bug.

Validation goes through `jsonschema` directly rather than `validate-handoff.sh`, so these tests
pass independently of the `HANDOFF_SCHEMAS` registration in scripts/ci/validate_port.py.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import os
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SCHEMA_PATH = os.path.join(REPO, "projects", "schema", "ap-sites.schema.json")
AGENTS = os.path.join(REPO, "plugins", "cheri-pit", "agents")
FIXERS = ("cheri-build-fixer.md", "cheri-test-fixer.md")

SYSTEMIC_THRESHOLD = 5


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def doc(**over):
    """A minimal valid inventory, overridable per test."""
    d = {
        "target": "zlib",
        "phase": "build",
        "cycle": 3,
        "sites": [
            {"ap": "AP01", "file": "src/hash.c", "line": 214},
            {"ap": "AP01", "file": "src/hash.c", "line": 351},
        ],
    }
    d.update(over)
    return d


def site(ap, path, line):
    return {"ap": ap, "file": path, "line": line}


def distinct_sites_per_ap(inventory):
    """The supervisor's derivation, pinned. Counts DISTINCT (file, line) per AP -- never a
    number the fixer reported, because the schema has nowhere to report one."""
    counts = {}
    for s in inventory["sites"]:
        counts.setdefault(s["ap"], set()).add((s["file"], s["line"]))
    return {ap: len(v) for ap, v in counts.items()}


class SchemaCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        try:
            import jsonschema
        except ImportError:
            raise unittest.SkipTest("jsonschema not installed")
        cls.jsonschema = jsonschema
        cls.schema = json.loads(read_text(SCHEMA_PATH))
        cls.validator = jsonschema.Draft202012Validator(cls.schema)

    def assertValid(self, d):
        self.validator.validate(d)

    def assertInvalid(self, d):
        with self.assertRaises(self.jsonschema.ValidationError):
            self.validator.validate(d)


class TestSchemaShape(SchemaCase):
    def test_schema_is_a_valid_2020_12_schema(self):
        self.jsonschema.Draft202012Validator.check_schema(self.schema)

    def test_matches_sibling_house_style(self):
        self.assertEqual(self.schema["$schema"],
                         "https://json-schema.org/draft/2020-12/schema")
        self.assertEqual(
            self.schema["$id"],
            "https://github.com/siftech/cheri-pit/projects/schema/ap-sites.schema.json")
        self.assertTrue(self.schema["title"].startswith("cheri-pit "))
        self.assertIn("_work/<name>/ap-sites.json", self.schema["description"])
        self.assertFalse(self.schema["additionalProperties"])
        self.assertEqual(next(iter(self.schema["properties"])), "target")

    def test_schema_stores_no_count(self):
        """The design guarantee: there is no field an agent could narrate a number into.

        preflight.schema.json DOES carry a per-AP `summary` count map, but that file is written
        by a deterministic script (preflight-scan.py). This one is agent-authored, so a stored
        count would be exactly the failure mode this repo keeps hitting."""
        names = set(self.schema["properties"])
        names |= set(self.schema["properties"]["sites"]["items"]["properties"])
        for banned in ("summary", "count", "counts", "site_count", "sites_count",
                       "distinct_sites", "systemic_sites", "total"):
            self.assertNotIn(banned, names)

    def test_sites_are_unique_items(self):
        """uniqueItems is load-bearing: it is what makes "number of matching elements" equal
        "number of distinct sites"."""
        self.assertTrue(self.schema["properties"]["sites"]["uniqueItems"])


class TestAccepts(SchemaCase):
    def test_minimal_document(self):
        self.assertValid(doc())

    def test_full_document(self):
        self.assertValid(doc(phase="test", cycle=12,
                             unresolved=["AP01", "AP39"],
                             notes="Recurs at every manual sub-alloc site; needs an "
                                   "aligned-size macro, not per-site casts."))

    def test_empty_site_list(self):
        """A cycle that touched nothing is a truthful report, not a schema error."""
        self.assertValid(doc(sites=[]))

    def test_three_digit_ap_ids(self):
        self.assertValid(doc(sites=[site("AP101", "a.c", 1)]))


class TestRejects(SchemaCase):
    def test_missing_required_field(self):
        for field in ("target", "phase", "cycle", "sites"):
            with self.subTest(field=field):
                d = doc()
                del d[field]
                self.assertInvalid(d)

    def test_missing_required_site_field(self):
        for field in ("ap", "file", "line"):
            with self.subTest(field=field):
                s = site("AP01", "a.c", 1)
                del s[field]
                self.assertInvalid(doc(sites=[s]))

    def test_unknown_ap_id_shapes(self):
        for bad in ("AP1", "ap01", "AP", "APXX", "AP01a", " AP01", "AP-01", "01", ""):
            with self.subTest(ap=bad):
                self.assertInvalid(doc(sites=[site(bad, "a.c", 1)]))
        for bad in ("AP1", "ap01", "APXX"):
            with self.subTest(unresolved=bad):
                self.assertInvalid(doc(unresolved=[bad]))

    def test_negative_and_zero_counts(self):
        for line in (-1, 0):
            with self.subTest(line=line):
                self.assertInvalid(doc(sites=[site("AP01", "a.c", line)]))
        for cycle in (-1, 0):
            with self.subTest(cycle=cycle):
                self.assertInvalid(doc(cycle=cycle))

    def test_non_integer_line_or_cycle(self):
        self.assertInvalid(doc(sites=[site("AP01", "a.c", "214")]))
        self.assertInvalid(doc(sites=[site("AP01", "a.c", 214.5)]))
        self.assertInvalid(doc(cycle="3"))

    def test_additional_properties(self):
        self.assertInvalid(doc(systemic_sites=9))
        self.assertInvalid(doc(summary={"AP01": 9}))
        d = doc()
        d["sites"][0]["severity"] = "high"
        self.assertInvalid(d)

    def test_bad_phase(self):
        for bad in ("Build", "compile", "runtime", ""):
            with self.subTest(phase=bad):
                self.assertInvalid(doc(phase=bad))

    def test_duplicate_sites(self):
        """A duplicate is the only way a derived count could be inflated. Reject it."""
        s = site("AP01", "src/hash.c", 214)
        self.assertInvalid(doc(sites=[s, dict(s)]))


class TestDerivation(SchemaCase):
    """The routing arithmetic the supervisor runs, pinned against the threshold."""

    def test_four_sites_is_not_systemic(self):
        d = doc(sites=[site("AP01", "f%d.c" % i, 10 + i) for i in range(4)])
        self.assertValid(d)
        counts = distinct_sites_per_ap(d)
        self.assertEqual(counts, {"AP01": 4})
        self.assertFalse(any(n >= SYSTEMIC_THRESHOLD for n in counts.values()))

    def test_five_sites_is_systemic(self):
        d = doc(sites=[site("AP01", "f%d.c" % i, 10 + i) for i in range(5)])
        self.assertValid(d)
        counts = distinct_sites_per_ap(d)
        self.assertEqual(counts, {"AP01": 5})
        self.assertTrue(any(n >= SYSTEMIC_THRESHOLD for n in counts.values()))

    def test_counts_are_per_ap_not_total(self):
        """Four APs at 3 sites each is 12 sites but NOT systemic."""
        d = doc(sites=[site("AP0%d" % ap, "f%d.c" % i, 1) for ap in range(1, 5)
                       for i in range(3)])
        self.assertValid(d)
        self.assertEqual(distinct_sites_per_ap(d),
                         {"AP01": 3, "AP02": 3, "AP03": 3, "AP04": 3})

    def test_same_file_different_lines_are_distinct_sites(self):
        d = doc(sites=[site("AP01", "src/hash.c", ln) for ln in (10, 20, 30, 40, 50)])
        self.assertValid(d)
        self.assertEqual(distinct_sites_per_ap(d), {"AP01": 5})


class TestFixerPromptsWriteIt(unittest.TestCase):
    """Needs no jsonschema. This grep is the check that would have caught the original bug:
    SKILL.md routed on an "Active Anti-Patterns" report that neither fixer ever emitted."""

    def test_both_fixers_reference_the_handoff_file(self):
        for name in FIXERS:
            with self.subTest(agent=name):
                text = read_text(os.path.join(AGENTS, name))
                self.assertIn("ap-sites.json", text)
                self.assertIn("validate-handoff.sh", text)

    def test_fixers_declare_the_right_phase(self):
        self.assertIn('"phase": "build"',
                      read_text(os.path.join(AGENTS, "cheri-build-fixer.md")))
        self.assertIn('"phase": "test"',
                      read_text(os.path.join(AGENTS, "cheri-test-fixer.md")))


if __name__ == "__main__":
    unittest.main()
