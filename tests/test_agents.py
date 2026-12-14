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
"""Tests for the sub-agents' tool declarations.

The 11 agents used three conventions: `tools:` + `disallowedTools:` (x6), the non-standard
`allowedTools:` (cheri-scribe, cheri-validator), and nothing at all (cheri-build-fixer,
cheri-test-fixer, cheri-finalizer -- the three that mutate source). Both of the latter mean
"every tool". `allowedTools:` is silently ignored: in probe round 2 cheri-scribe, which listed
no Write, made a Write to projects/zlib/port-notes.md. So cheri-validator, which promises it
"never fixes anything", could Write and Edit.

Run:  python3 -m unittest discover -s tests -v
"""
import glob
import os
import unittest

import yaml

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
AGENTS = os.path.join(REPO, "plugins", "cheri-pit", "agents")
KNOWN = {"Read", "Edit", "Write", "Grep", "Glob", "Bash", "WebSearch", "WebFetch", "NotebookEdit"}


def frontmatter(path):
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    assert text.startswith("---\n"), path
    return yaml.safe_load(text.split("---\n", 2)[1])


def tool_list(value):
    if value is None:
        return set()
    return {t.strip() for t in value.split(",")} if isinstance(value, str) else set(value)


AGENT_FILES = sorted(glob.glob(os.path.join(AGENTS, "*.md")))
FM = {os.path.basename(p)[:-3]: frontmatter(p) for p in AGENT_FILES}


class TestToolDeclarations(unittest.TestCase):

    def test_all_eleven_agents_are_checked(self):
        self.assertEqual(len(FM), 11, sorted(FM))

    def test_every_agent_declares_tools(self):
        # A missing `tools:` grants every tool, silently.
        for name, fm in FM.items():
            self.assertIn("tools", fm, f"{name} declares no tools: it gets all of them")

    def test_no_agent_uses_a_key_the_runtime_ignores(self):
        for name, fm in FM.items():
            self.assertNotIn("allowedTools", fm, f"{name}: allowedTools is ignored (probe Q3)")

    def test_names_are_real_and_lists_disjoint(self):
        for name, fm in FM.items():
            allow, deny = tool_list(fm.get("tools")), tool_list(fm.get("disallowedTools"))
            self.assertLessEqual(allow | deny, KNOWN, f"{name}: unknown tool {sorted((allow | deny) - KNOWN)}")
            self.assertFalse(allow & deny, f"{name}: both allowed and disallowed: {sorted(allow & deny)}")


class TestPromisesMatchTools(unittest.TestCase):
    """A description that promises an agent cannot change files must be backed by its tools."""

    def tools(self, name):
        # Absent `tools:` means ALL tools, not none -- never let it read as an empty set, or
        # "cannot Edit" passes vacuously for an agent that can do anything.
        self.assertIn("tools", FM[name], f"{name} declares no tools: it gets all of them")
        return tool_list(FM[name]["tools"])

    def test_validator_cannot_modify_files(self):
        self.assertIn("never fixes anything", FM["cheri-validator"]["description"])
        self.assertFalse(self.tools("cheri-validator") & {"Edit", "Write", "NotebookEdit"})

    def test_triage_cannot_edit_source(self):
        # It Writes its two handoff JSON files; it must not Edit source.
        self.assertIn("never edits source code", FM["cheri-triage"]["description"])
        self.assertNotIn("Edit", self.tools("cheri-triage"))

    def test_scribe_edits_but_never_rewrites_port_notes(self):
        # Its contract: "NEVER delete information from port-notes -- consolidate and merge".
        # A whole-file Write is the one way to break that; Edit is how it consolidates.
        self.assertIn("Edit", self.tools("cheri-scribe"))
        self.assertNotIn("Write", self.tools("cheri-scribe"))

    def test_the_agents_that_change_source_can_do_so(self):
        # These three had no declaration at all; an allowlist must not starve them.
        for name in ("cheri-build-fixer", "cheri-test-fixer", "cheri-finalizer"):
            self.assertLessEqual({"Read", "Edit", "Write", "Bash", "Grep", "Glob"}, self.tools(name), name)

    def test_only_the_scout_reaches_the_web(self):
        web = {n for n in FM if self.tools(n) & {"WebSearch", "WebFetch"}}
        self.assertEqual(web, {"cheri-scout"})


class TestScribeTurnBudget(unittest.TestCase):
    """The scribe had maxTurns: 8 and began by reading all of port-notes (463 lines by the end of
    the micropython re-port). It hit the limit mid-cleanup, and the supervisor had to prod it to
    finish."""

    def test_the_budget_fits_the_workflow(self):
        self.assertGreaterEqual(FM["cheri-scribe"]["maxTurns"], 15)

    def test_port_notes_is_read_in_pieces(self):
        with open(os.path.join(AGENTS, "cheri-scribe.md"), encoding="utf-8") as fh:
            text = fh.read()
        first = text[text.index("## First Actions"):text.index("## Tasks by Phase")]
        self.assertNotIn("**Read `projects/{target-name}/port-notes.md`**", first)
        self.assertIn("grep -n '^## '", first)


class TestScoutTurnBudget(unittest.TestCase):
    """The scout had maxTurns: 15 for a seven-item checklist plus three guide reads, and its
    output file is written last. A focused anti-pattern scout spent its budget on analysis and
    stopped at a tool-call boundary with nothing written."""

    def test_the_budget_fits_the_checklist(self):
        self.assertGreaterEqual(FM["cheri-scout"]["maxTurns"], 25)

    def test_it_writes_what_it_has_when_turns_run_low(self):
        with open(os.path.join(AGENTS, "cheri-scout.md"), encoding="utf-8") as fh:
            text = fh.read()
        self.assertIn("running low on turns", text[text.index("## Output"):])


if __name__ == "__main__":
    unittest.main()
