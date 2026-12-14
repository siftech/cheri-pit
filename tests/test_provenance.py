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
"""Tests for port provenance: model_versions and guide_version.

  collect-models.py   distinct message.model from a session transcript + its sub-agent
                      transcripts; tolerant of anything it cannot parse
  record-models.sh    the PostToolUse:Agent hook that runs it for the live port
  provenance.sh       the lines the finalizer copies into project.yaml; [unknown], never a guess
  validate_port.py    guide_version must agree between port-notes and project.yaml

Transcript lines are shaped like real ones (`type`, `message.model`); the format is internal to
the agent runtime, which is why every reader here must degrade rather than fail.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SKILL = REPO / "plugins" / "cheri-pit" / "skills" / "cheri-pit"
COLLECT = SKILL / "collect-models.py"
PROVENANCE = SKILL / "provenance.sh"
HOOK = REPO / "plugins" / "cheri-pit" / "hooks" / "record-models.sh"

sys.path.insert(0, str(REPO / "scripts" / "ci"))
import validate_port  # noqa: E402


def assistant(model):
    return json.dumps({"type": "assistant", "message": {"model": model, "role": "assistant"}})


class Fixture(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.session = self.root / "session.jsonl"
        (self.root / "session" / "subagents").mkdir(parents=True)
        self.session.write_text("\n".join([
            json.dumps({"type": "user", "message": {"content": "hi"}}),
            assistant("claude-opus-5-5"),
            "not json at all",
            assistant("<synthetic>"),
            assistant("claude-opus-5-5"),
        ]) + "\n")
        (self.root / "session" / "subagents" / "agent-1.jsonl").write_text(
            assistant("claude-sonnet-5-5") + "\n{\"type\": \"assistant\"}\n")

    def collect(self, out):
        return subprocess.run(["python3", str(COLLECT), "--transcript", str(self.session),
                               "--out", str(out)], capture_output=True, text=True)


class TestCollectModels(Fixture):

    def test_main_and_subagent_models_are_collected_once_each(self):
        out = self.root / "models.json"
        self.assertEqual(self.collect(out).returncode, 0)
        self.assertEqual(json.loads(out.read_text()),
                         {"models": ["claude-opus-5-5", "claude-sonnet-5-5"]})

    def test_models_already_recorded_are_kept(self):
        out = self.root / "models.json"
        out.write_text(json.dumps({"models": ["claude-haiku-4-5-20251001"]}))
        self.collect(out)
        self.assertIn("claude-haiku-4-5-20251001", json.loads(out.read_text())["models"])

    def test_values_that_are_not_plain_ids_are_not_recorded(self):
        """provenance.sh prints the list unquoted, so a space or bracket would be bad YAML."""
        self.session.write_text("\n".join(assistant(m) for m in (
            "claude opus", "[x]", "a,b", "anthropic.claude-opus-5-5@v1:0")) + "\n")
        (self.root / "session" / "subagents" / "agent-1.jsonl").unlink()
        out = self.root / "models.json"
        self.collect(out)
        self.assertEqual(json.loads(out.read_text())["models"], ["anthropic.claude-opus-5-5@v1:0"])

    def test_unreadable_transcript_yields_an_empty_list_not_a_guess(self):
        self.session.write_text("garbage\n{\"type\": \"assistant\", \"message\": 3}\n")
        (self.root / "session" / "subagents" / "agent-1.jsonl").unlink()
        out = self.root / "models.json"
        self.assertEqual(self.collect(out).returncode, 0)
        self.assertEqual(json.loads(out.read_text()), {"models": []})


class TestRecordModelsHook(Fixture):

    def setUp(self):
        super().setUp()
        (self.root / "projects" / "demo").mkdir(parents=True)
        (self.root / "projects" / "demo" / "port-notes.md").write_text('---\nphase: "x"\n---\n')
        (self.root / "_work" / "demo").mkdir(parents=True)

    def run_hook(self, transcript):
        data = {"hook_event_name": "PostToolUse", "tool_name": "Agent",
                "transcript_path": str(transcript),
                "tool_input": {"subagent_type": "cheri-pit:cheri-build-fixer",
                               "prompt": "Port-notes: projects/demo/port-notes.md"},
                "tool_response": {"status": "completed"}}
        return subprocess.run(["bash", str(HOOK)], input=json.dumps(data), capture_output=True,
                              text=True, env=dict(os.environ, CLAUDE_PROJECT_DIR=str(self.root)))

    def test_hook_records_models_beside_the_scratch_tree(self):
        r = self.run_hook(self.session)
        self.assertEqual((r.returncode, r.stdout), (0, ""))
        out = self.root / "_work" / ".models-demo.json"
        self.assertEqual(json.loads(out.read_text())["models"],
                         ["claude-opus-5-5", "claude-sonnet-5-5"])
        self.assertEqual(os.listdir(self.root / "_work" / "demo"), [])

    def test_hook_never_fails_on_a_missing_transcript(self):
        r = self.run_hook(self.root / "missing.jsonl")
        self.assertEqual((r.returncode, r.stdout), (0, ""))


class TestProvenance(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "projects" / "demo").mkdir(parents=True)
        (self.root / "_work").mkdir()

    def provenance(self, header):
        (self.root / "projects" / "demo" / "port-notes.md").write_text(f"---\n{header}---\nbody\n")
        return subprocess.run(["bash", str(PROVENANCE), "demo"], capture_output=True, text=True,
                              env=dict(os.environ, CLAUDE_PROJECT_DIR=str(self.root)))

    def test_prints_guide_version_and_recorded_models(self):
        (self.root / "_work" / ".models-demo.json").write_text(
            json.dumps({"models": ["claude-opus-5-5"]}))
        r = self.provenance('guide_version: "1.0.44"\n')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.splitlines(),
                         ['guide_version: "1.0.44"', "model_versions: [claude-opus-5-5]"])

    def test_no_record_means_unknown_and_no_guide_line(self):
        r = self.provenance('phase: "x"\n')
        self.assertEqual(r.stdout.splitlines(), ["model_versions: [unknown]"])

    def test_a_header_that_is_not_a_mapping_is_treated_as_empty(self):
        r = self.provenance("just a string\n")
        self.assertEqual((r.returncode, r.stdout.splitlines()), (0, ["model_versions: [unknown]"]))

    def test_output_is_valid_against_the_project_schema(self):
        import jsonschema
        import yaml
        schema = json.loads((REPO / "projects" / "schema" / "project.schema.json").read_text())
        props = {k: schema["properties"][k] for k in ("guide_version", "model_versions")}
        (self.root / "_work" / ".models-demo.json").write_text(
            json.dumps({"models": ["claude-opus-5-5", "claude-sonnet-5-5"]}))
        for header in ('guide_version: "1.0.44"\n', 'phase: "x"\n'):
            doc = yaml.safe_load(self.provenance(header).stdout)
            jsonschema.validate(doc, {"type": "object", "properties": props})


class TestGuideVersionAgreement(unittest.TestCase):
    """A real port is copied so every other check passes; only guide_version is varied."""

    def check(self, yaml_gv, header_gv):
        import shutil
        with tempfile.TemporaryDirectory() as tmp:
            entry = Path(tmp) / "lz4"
            shutil.copytree(REPO / "projects" / "lz4", entry)
            y = entry / "project.yaml"
            if yaml_gv:
                y.write_text(y.read_text() + f'guide_version: "{yaml_gv}"\n')
            notes = entry / "port-notes.md"
            text = notes.read_text()
            if header_gv:
                text = text.replace("\n---", f'\nguide_version: "{header_gv}"\n---', 1)
            notes.write_text(text)
            schemas = (json.loads((REPO / "projects/schema/project.schema.json").read_text()),
                       json.loads((REPO / "projects/schema/port-notes.schema.json").read_text()))
            known = {f"AP{i:02d}" for i in range(1, 200)}
            return [e for e in validate_port.validate_one(entry, known, *schemas)
                    if "guide_version" in e]

    def test_matching_values_pass(self):
        self.assertEqual(self.check("1.0.10", "1.0.10"), [])

    def test_mismatch_is_reported(self):
        self.assertEqual(len(self.check("1.0.10", "1.0.11")), 1)

    def test_one_side_absent_is_not_a_mismatch(self):
        self.assertEqual(self.check("1.0.10", None), [])


if __name__ == "__main__":
    unittest.main()
