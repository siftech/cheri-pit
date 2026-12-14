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
"""Tests for the four advisory PostToolUse:Bash hooks.

All four were dead, for three independent reasons, each of which alone was enough:

  scope   -- registered only in SKILL.md frontmatter, which is skill-scoped and never fires
             inside a sub-agent (probe: 0 of ~210 records). The fixers, where the builds and the
             crashing tests run, were never covered. hooks/hooks.json is global and does fire
             there (probe: ~540 tool calls carrying a cheri-pit:* agent_type).
  input   -- they read .tool_output / .tool_result. The field is tool_response (478/478), so
             every one of them saw '' and exited 0.
  output  -- they printed {"reason": ...} with no decision, which is not a documented channel
             for a non-blocking hook. hookSpecificOutput.additionalContext is.

The payloads below are shaped like the real probe records, not like the docs.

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
PLUGIN = os.path.join(REPO, "plugins", "cheri-pit")
HOOKS = os.path.join(PLUGIN, "hooks")
ADVISORY = ("crash-guidance.sh", "large-output-warning.sh", "build-warning-guidance.sh",
            "verify-elf-on-build.sh")
FIXERS = ("cheri-build-fixer", "cheri-test-fixer", "cheri-validator")


def setUpModule():
    # Without jq every hook parses '' and exits 0 silently -- the very failure mode under test --
    # so every assertion below would fail with an opaque JSONDecodeError instead of this.
    if not shutil.which("jq"):
        raise RuntimeError("jq is not installed; the hooks cannot parse their payload. "
                           "It is in infra/base (see test_deps); apt-get install jq locally.")


def _read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def payload(command, stdout="", stderr="", agent_type=None, interrupted=False):
    """A PostToolUse:Bash input as the runtime actually delivers it."""
    p = {"session_id": "s", "hook_event_name": "PostToolUse", "tool_name": "Bash",
         "tool_input": {"command": command, "description": "d"},
         "tool_response": {"stdout": stdout, "stderr": stderr, "interrupted": interrupted,
                           "isImage": False, "noOutputExpected": False},
         "tool_use_id": "toolu_x"}
    if agent_type is not None:
        p["agent_id"] = "a1"
        p["agent_type"] = agent_type
    return p


def hook(name, data, scope):
    r = subprocess.run(["bash", os.path.join(HOOKS, name), "--scope", scope],
                       input=json.dumps(data), capture_output=True, text=True)
    assert r.returncode == 0, (name, r.stderr)
    return r.stdout.strip()


def context(out):
    """The advisory text, asserting it is in the documented channel."""
    doc = json.loads(out)
    hso = doc["hookSpecificOutput"]
    assert hso["hookEventName"] == "PostToolUse", doc
    return hso["additionalContext"]


CRASH = "Program received signal SIGPROT, CHERI protection violation\nsi_code=0xa\n"
WARN = "foo.c:3:5: warning: cast from provenance-free integer [-Wcheri-provenance]\n"
BUILD_OK = "clang -o foo foo.o\n"


class TestScope(unittest.TestCase):
    """Each hook is registered twice; exactly one registration may act on a given call."""

    def test_subagent_scope_acts_for_a_qualified_fixer(self):
        out = hook("crash-guidance.sh", payload("./t", CRASH, agent_type="cheri-pit:cheri-test-fixer"),
                   "subagent")
        self.assertIn("CHERITAG", context(out))

    def test_subagent_scope_is_inert_for_the_supervisor(self):
        # hooks.json also fires for supervisor calls; the SKILL.md registration handles those.
        for h in ADVISORY:
            self.assertEqual(hook(h, payload("make", CRASH + WARN + "\n" * 60), "subagent"), "", h)

    def test_subagent_scope_is_inert_outside_cheri_pit(self):
        # hooks.json is global: it fires in every session with the plugin enabled.
        for at in ("", "general-purpose", "other-plugin:cheri-build-fixer"):
            for h in ADVISORY:
                self.assertEqual(hook(h, payload("make", CRASH + WARN, agent_type=at), "subagent"),
                                 "", (h, at))

    def test_supervisor_scope_ignores_subagent_calls(self):
        # Otherwise a sub-agent call would be handled twice if skill hooks ever started firing.
        for h in ADVISORY:
            self.assertEqual(hook(h, payload("make", CRASH + WARN,
                                             agent_type="cheri-pit:cheri-build-fixer"),
                                  "supervisor"), "", h)

    def test_supervisor_scope_acts_for_the_supervisor(self):
        self.assertIn("Re-dispatch", context(hook("crash-guidance.sh", payload("./t", CRASH),
                                                  "supervisor")))

    def test_missing_scope_defaults_to_supervisor(self):
        r = subprocess.run(["bash", os.path.join(HOOKS, "crash-guidance.sh")],
                           input=json.dumps(payload("./t", CRASH)), capture_output=True, text=True)
        self.assertIn("Re-dispatch", context(r.stdout))

    def test_fault_hooks_route_only_to_agents_that_build_or_run(self):
        for h in ("crash-guidance.sh", "build-warning-guidance.sh", "verify-elf-on-build.sh"):
            for a in FIXERS:
                data = payload("make && ./t", CRASH + WARN, agent_type="cheri-pit:" + a)
                self.assertTrue(hook(h, data, "subagent") or h == "verify-elf-on-build.sh", (h, a))
            for a in ("cheri-scout", "cheri-scribe", "cheri-guide-updater"):
                data = payload("make && ./t", CRASH + WARN, agent_type="cheri-pit:" + a)
                self.assertEqual(hook(h, data, "subagent"), "", (h, a))

    def test_large_output_covers_every_cheri_pit_agent(self):
        data = payload("bash build.sh", "x\n" * 80, agent_type="cheri-pit:cheri-scout")
        self.assertIn("redirect", context(hook("large-output-warning.sh", data, "subagent")))


class TestAudience(unittest.TestCase):
    """The supervisor must not debug; a fixer must. Telling a fixer 'do NOT investigate —
    re-dispatch the fixer' would be telling it to give up."""

    def test_fixer_gets_diagnosis_not_redispatch(self):
        text = context(hook("crash-guidance.sh",
                            payload("./t", CRASH, agent_type="cheri-pit:cheri-test-fixer"),
                            "subagent"))
        self.assertNotIn("Do NOT investigate", text)
        self.assertNotIn("Re-dispatch", text)
        self.assertIn("ap-sites.json", text)
        self.assertIn("kb-query.sh --pattern", text)
        self.assertNotIn("${CLAUDE_PLUGIN_ROOT}", text, "unexpanded: may be unset in the fixer shell")

    def test_supervisor_is_told_not_to_investigate(self):
        text = context(hook("crash-guidance.sh", payload("./t", CRASH), "supervisor"))
        self.assertIn("Do NOT investigate", text)


class TestPayloadFields(unittest.TestCase):

    def test_output_is_read_from_tool_response_stderr_too(self):
        # Sanitizer / signal reports usually land on stderr.
        data = payload("./t", stderr=CRASH, agent_type="cheri-pit:cheri-test-fixer")
        self.assertIn("CHERITAG", context(hook("crash-guidance.sh", data, "subagent")))

    def test_build_warnings_detected(self):
        data = payload("make", stderr=WARN, agent_type="cheri-pit:cheri-build-fixer")
        self.assertIn("AP03", context(hook("build-warning-guidance.sh", data, "subagent")))

    def test_no_hook_reads_a_field_that_does_not_exist(self):
        for h in os.listdir(HOOKS):
            if h.endswith(".sh"):
                src = _read(os.path.join(HOOKS, h))
                for dead in (".tool_output", ".tool_result"):
                    self.assertNotIn(dead, src, f"{h} reads {dead}; the field is tool_response")


class TestVerifyElf(unittest.TestCase):
    A = "cheri-pit:cheri-build-fixer"

    def run_hook(self, cmd, out="", err="", interrupted=False):
        return hook("verify-elf-on-build.sh",
                    payload(cmd, out, err, agent_type=self.A, interrupted=interrupted), "subagent")

    def test_reminds_after_a_clean_build(self):
        self.assertIn("morello_elf", context(self.run_hook("make -j8", BUILD_OK)))

    def test_silent_when_the_build_failed(self):
        # There is no exit code in the payload; the old gate read one that never existed.
        self.assertEqual(self.run_hook("make", err="foo.c:1:1: error: expected ';'\n"), "")
        self.assertEqual(self.run_hook("make", err="make: *** [Makefile:3: all] Error 2\n"), "")

    def test_silent_when_interrupted(self):
        self.assertEqual(self.run_hook("make", BUILD_OK, interrupted=True), "")

    def test_silent_when_already_verified(self):
        self.assertEqual(self.run_hook("bash build.sh", "Flags: EF_AARCH64_CHERI_PURECAP\n"), "")
        self.assertEqual(self.run_hook("make && /morello/bin/morello_elf foo", BUILD_OK), "")

    def test_silent_for_non_build_commands(self):
        self.assertEqual(self.run_hook("ls -la", BUILD_OK), "")


class TestOutputChannel(unittest.TestCase):

    def test_quotes_and_newlines_cannot_break_the_json(self):
        # The old hooks built JSON by string interpolation.
        out = hook("large-output-warning.sh",
                   payload('bash test.sh "a"', '"quoted"\\\n' * 80, agent_type="cheri-pit:cheri-test-fixer"),
                   "subagent")
        context(out)

    def test_no_hook_uses_the_bare_reason_shape(self):
        # Every hook, not a list: the last holdout (validate-dispatch-count) was the one a
        # hand-maintained list had left out.
        for h in sorted(os.listdir(HOOKS)):
            if h.endswith(".sh"):
                code = [l for l in _read(os.path.join(HOOKS, h)).splitlines()
                        if not l.lstrip().startswith("#")]
                self.assertFalse([l for l in code if '{"reason"' in l], h)

    def test_post_agent_continue_reaches_the_supervisor(self):
        data = {"hook_event_name": "PostToolUse", "tool_name": "Agent",
                "tool_input": {"subagent_type": "cheri-pit:cheri-build-fixer", "prompt": "p"},
                "tool_response": {}}
        r = subprocess.run(["bash", os.path.join(HOOKS, "post-agent-continue.sh")],
                           input=json.dumps(data), capture_output=True, text=True)
        self.assertIn("verify-build.sh", context(r.stdout))

    def agent_return(self, tool_response):
        data = {"hook_event_name": "PostToolUse", "tool_name": "Agent",
                "tool_input": {"subagent_type": "cheri-pit:cheri-build-fixer", "prompt": "p",
                               "description": "d"},
                "tool_response": tool_response}
        r = subprocess.run(["bash", os.path.join(HOOKS, "post-agent-continue.sh")],
                           input=json.dumps(data), capture_output=True, text=True)
        return context(r.stdout)

    def test_async_launch_is_not_reported_as_a_return(self):
        # The exact shape of all 15 dispatches in the Tier 3 zlib run.
        text = self.agent_return({"isAsync": True, "status": "async_launched",
                                  "agentId": "a5138def0510c2dcb", "description": "d"})
        self.assertIn("LAUNCHED", text)
        self.assertNotIn("has returned", text)
        self.assertIn("verify-build.sh", text, "the per-agent hint must survive for the return")

    def test_synchronous_return_still_mandates_verification(self):
        text = self.agent_return({"status": "completed", "content": [{"type": "text", "text": "done"}]})
        self.assertIn("has returned", text)
        self.assertIn("verify-build.sh", text)

    def test_schema_drift_report_is_valid_json(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "projects", "demo", "project.yaml")
            os.makedirs(os.path.dirname(f))
            with open(f, "w") as fh:
                fh.write('name: "a \\\\ \\"quoted\\" name"\nstatus: bogus\n')
            data = {"hook_event_name": "PostToolUse", "tool_name": "Write",
                    "tool_input": {"file_path": f}, "tool_response": {}}
            r = subprocess.run(["bash", os.path.join(HOOKS, "validate-port-artifact.sh")],
                               input=json.dumps(data), capture_output=True, text=True,
                               env=dict(os.environ, CLAUDE_PROJECT_DIR=REPO))
            self.assertIn("Schema drift", context(r.stdout))


class TestTriggerPrecision(unittest.TestCase):
    """The advisory hooks matched a script name anywhere in the command and warning/crash words
    anywhere in the output, so reading a script or grepping source set them off. False positives
    below are the shapes seen on a real port; each must stay silent, and the real ones must fire."""

    A = "cheri-pit:cheri-build-fixer"

    def fires(self, hook_name, command, out="", err=""):
        return bool(hook(hook_name, payload(command, out, err, agent_type=self.A), "subagent"))

    def test_reading_a_script_is_not_running_it(self):
        big = "x\n" * 80
        for cmd in ("sed -n 1,60p test.sh; grep -n exclude test.sh", "cat projects/demo/build.sh",
                    "grep -n LOG plugins/cheri-pit/skills/cheri-pit/verify-build.sh"):
            self.assertFalse(self.fires("large-output-warning.sh", cmd, big), cmd)

    def test_running_a_script_with_large_output_warns(self):
        for cmd in ("bash projects/demo/build.sh", "cd _work/demo && bash -x ../../projects/demo/test.sh",
                    "./build.sh", "timeout 600 bash build.sh"):
            self.assertTrue(self.fires("large-output-warning.sh", cmd, "x\n" * 80), cmd)

    def test_elf_reminder_needs_a_build_that_ran(self):
        heredoc = "cd _work/demo; python3 - <<'EOF'\np = 'py/stream.h'  # rebuilt by build.sh\nEOF"
        for cmd in (heredoc, "cat build.sh", "grep -rn make Makefile", "echo make"):
            self.assertFalse(self.fires("verify-elf-on-build.sh", cmd, "ok\n"), cmd)
        for cmd in ("cd _work/demo && make -j8", "bash projects/demo/build.sh > b.log 2>&1",
                    "cmake --build build", "/morello/llvm/bin/clang -o prog a.c"):
            self.assertTrue(self.fires("verify-elf-on-build.sh", cmd, "ok\n"), cmd)

    def test_warning_words_in_source_are_not_diagnostics(self):
        grep_of_script = ("97:CHERI_WARNS=$(grep -c 'warning:.*cheri\\|warning:.*capability' log)\n"
                          "src/x.c:12:    /* warning: cheri provenance is lost here */\n")
        self.assertFalse(self.fires("build-warning-guidance.sh", "grep -n cheri verify-build.sh",
                                    grep_of_script))
        self.assertTrue(self.fires("build-warning-guidance.sh", "make", err=WARN))

    def test_signal_names_in_source_are_not_crashes(self):
        grep_of_source = ("ports/unix/main.c:88:    signal(SIGSEGV, sighandler);\n"
                          "rules/cheri-debugging.md:9:CHERI faults appear as SIGPROT with si_code=0xa\n")
        self.assertFalse(self.fires("crash-guidance.sh", "grep -rn SIGSEGV ports", grep_of_source))

    def test_real_fault_reports_are_crashes(self):
        for report in ("--- SIGPROT {si_signo=SIGPROT, si_code=0xa, si_addr=0x0} ---\n",
                       "+++ killed by SIGSEGV (core dumped) +++\n",
                       "./run.sh: line 3:  4242 Segmentation fault      ./prog\n",
                       "Program received signal SIGPROT, CHERI protection violation.\n"):
            self.assertTrue(self.fires("crash-guidance.sh", "./prog", report), report)


class TestArtifactValidation(unittest.TestCase):
    """validate-port-artifact was registered only in SKILL.md, so it saw supervisor writes only,
    and missed the two artifacts it exists for: setup seeding port-notes.md and the finalizer
    writing project.yaml. And it matched Write|Edit only, while the probe shows most writes to
    these files are Bash (sed -i, cat >>, python heredocs), by supervisor and sub-agents alike."""

    HOOK = "validate-port-artifact.sh"
    BAD = 'name: demo\nstatus: bogus\n'

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = self.tmp.name

    def artifact(self, rel, text=BAD, age=0):
        f = os.path.join(self.d, rel)
        os.makedirs(os.path.dirname(f), exist_ok=True)
        with open(f, "w") as fh:
            fh.write(text)
        if age:
            t = os.path.getmtime(f) - age
            os.utime(f, (t, t))
        return f

    def run_hook(self, data, scope):
        r = subprocess.run(["bash", os.path.join(HOOKS, self.HOOK), "--scope", scope],
                           input=json.dumps(data), capture_output=True, text=True,
                           env=dict(os.environ, CLAUDE_PROJECT_DIR=REPO))
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def write(self, f, agent_type=None):
        p = {"hook_event_name": "PostToolUse", "tool_name": "Write", "cwd": self.d,
             "tool_input": {"file_path": f}, "tool_response": {}}
        if agent_type:
            p["agent_type"] = agent_type
        return p

    def bash(self, command, agent_type=None, duration_ms=40):
        p = payload(command, agent_type=agent_type)
        p["cwd"] = self.d
        p["duration_ms"] = duration_ms
        return p

    def test_finalizer_write_is_validated(self):
        f = self.artifact("projects/demo/project.yaml")
        out = self.run_hook(self.write(f, "cheri-pit:cheri-finalizer"), "subagent")
        self.assertIn("Schema drift", context(out))

    def test_each_write_is_validated_exactly_once(self):
        f = self.artifact("projects/demo/project.yaml")
        self.assertEqual(self.run_hook(self.write(f, "cheri-pit:cheri-finalizer"), "supervisor"), "")
        self.assertEqual(self.run_hook(self.write(f), "subagent"), "")
        self.assertIn("Schema drift", context(self.run_hook(self.write(f), "supervisor")))

    def test_bash_write_resolved_against_cwd_is_validated(self):
        self.artifact("projects/demo/port-notes.md", "---\nphase: nope\n---\n")
        data = self.bash("sed -i 's/a/b/' projects/demo/port-notes.md", "cheri-pit:cheri-setup")
        self.assertIn("Schema drift", context(self.run_hook(data, "subagent")))

    def test_bash_read_of_an_untouched_artifact_is_silent(self):
        # Otherwise every `cat`/`grep` of a drifted file would re-report it.
        self.artifact("projects/demo/project.yaml", age=3600)
        data = self.bash("cat projects/demo/project.yaml", "cheri-pit:cheri-scout")
        self.assertEqual(self.run_hook(data, "subagent"), "")

    def test_bash_write_by_the_supervisor_is_validated(self):
        f = self.artifact("projects/demo/project.yaml")
        self.assertIn("Schema drift", context(self.run_hook(self.bash(f"python3 fix.py {f}"),
                                                            "supervisor")))

    def test_valid_artifact_is_silent(self):
        text = _read(os.path.join(REPO, "projects", "zlib", "project.yaml"))
        f = self.artifact("projects/zlib/project.yaml", text)
        self.assertEqual(self.run_hook(self.write(f, "cheri-pit:cheri-finalizer"), "subagent"), "")

    def test_template_and_unrelated_files_are_ignored(self):
        f = self.artifact("projects/EXAMPLE/project.yaml")
        self.assertEqual(self.run_hook(self.write(f, "cheri-pit:cheri-finalizer"), "subagent"), "")
        g = self.artifact("projects/demo/build.sh")
        self.assertEqual(self.run_hook(self.write(g, "cheri-pit:cheri-finalizer"), "subagent"), "")

    def test_lost_write_permission_is_reported(self):
        # ncurses: a supervisor `sed -i` left port-notes.md mode 0400 and every later write failed.
        text = open(os.path.join(REPO, "projects", "zlib", "project.yaml")).read()
        f = self.artifact("projects/zlib/project.yaml", text)
        os.chmod(f, 0o400)
        msg = context(self.run_hook(self.write(f, "cheri-pit:cheri-finalizer"), "subagent"))
        self.assertIn("WRITE PERMISSION LOST", msg)
        self.assertIn("set-header.sh", msg)
        self.assertNotIn("Schema drift", msg, "a valid file must not be reported as drift")

    def test_lost_permission_and_drift_arrive_as_one_message(self):
        f = self.artifact("projects/demo/port-notes.md", "---\nphase: nope\n---\n")
        os.chmod(f, 0o400)
        data = self.bash("sed -i 's/a/b/' projects/demo/port-notes.md")
        msg = context(self.run_hook(data, "supervisor"))   # json.loads: one object, not two
        self.assertIn("WRITE PERMISSION LOST", msg)
        self.assertIn("Schema drift", msg)

    def test_writable_artifact_gets_no_permission_warning(self):
        f = self.artifact("projects/demo/project.yaml")
        self.assertNotIn("PERMISSION", context(self.run_hook(self.write(f), "supervisor")))

    def test_registered_for_both_scopes_and_all_three_tools(self):
        doc = json.loads(_read(os.path.join(HOOKS, "hooks.json")))
        matchers = {m["matcher"] for m in doc["hooks"]["PostToolUse"]
                    for h in m["hooks"] if f"/hooks/{self.HOOK}\" --scope subagent" in h["command"]}
        self.assertEqual(matchers, {"Bash", "Write|Edit"})
        skill = _read(os.path.join(PLUGIN, "skills", "cheri-pit", "SKILL.md"))
        self.assertEqual(skill.count(f'hooks/{self.HOOK}\\" --scope supervisor"'), 3)
        self.assertNotIn(f'hooks/{self.HOOK}\\""', skill, "unscoped registration left behind")


class TestDispatchCount(unittest.TestCase):
    """validate-dispatch-count was a PreToolUse hook printing {"reason"}: PreToolUse has no
    documented non-blocking channel, so its warning reached nobody. And it judged "incremented"
    by port-notes mtime < 30 s, which any unrelated edit satisfies and a slow supervisor fails."""

    HOOK = os.path.join(HOOKS, "validate-dispatch-count.sh")

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        os.makedirs(os.path.join(self.root, "projects", "demo"))
        os.makedirs(os.path.join(self.root, "_work", "demo"))

    def header(self, n):
        with open(os.path.join(self.root, "projects", "demo", "port-notes.md"), "w") as fh:
            fh.write(f'---\nphase: "Phase 4 (Build)"\nbuild_fixer_dispatches: {n}\n---\n')

    def dispatch(self, agent="cheri-pit:cheri-build-fixer", fixer=None):
        prompt = "Port-notes: projects/demo/port-notes.md"
        if fixer is not None:
            prompt += (f"\nCONSTRAINED:\n  Worktree: _work/demo-fixer-{fixer}\n"
                       f"  Assigned files: [f{fixer}.c]\n")
        data = {"hook_event_name": "PostToolUse", "tool_name": "Agent",
                "tool_input": {"subagent_type": agent, "description": "d", "prompt": prompt},
                "tool_response": {"isAsync": True, "status": "async_launched"}}
        r = subprocess.run(["bash", self.HOOK], input=json.dumps(data), capture_output=True,
                           text=True, env=dict(os.environ, CLAUDE_PROJECT_DIR=self.root))
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_incremented_dispatches_are_silent(self):
        for n in (1, 2, 3):
            self.header(n)
            self.assertEqual(self.dispatch(), "", n)

    def test_a_missed_increment_is_reported_to_the_model(self):
        self.header(1)
        self.dispatch()
        text = context(self.dispatch())      # same value again
        self.assertIn("NOT incremented", text)
        self.assertIn("set it to 2", text)

    def test_first_dispatch_with_zero_is_a_missed_increment(self):
        self.header(0)
        self.assertIn("NOT incremented", context(self.dispatch()))

    def test_a_fan_out_is_one_increment(self):
        """The Parallel Fix Protocol increments once for N constrained fixers. Checking each of
        them warned on fixers 1..N-1; recording theirs let a late fixer-0 warn too."""
        self.header(1)
        self.assertEqual(self.dispatch(), "")                 # a sequential cycle
        self.header(2)
        for fixer in (2, 0, 1):                               # async: any arrival order
            self.assertEqual(self.dispatch(fixer=fixer), "", fixer)
        for fixer in (1, 0):                                  # next fan-out, not incremented
            out = self.dispatch(fixer=fixer)
        self.assertIn("NOT incremented", context(out))

    def test_its_state_stays_out_of_the_scratch_tree(self):
        """The scratch tree is the upstream checkout. The state file showed up there as
        untracked (`?? .dispatch-seen-build_fixer_dispatches`) in the micropython run."""
        tree = os.path.join(self.root, "_work", "demo")
        legacy = os.path.join(tree, ".dispatch-seen-build_fixer_dispatches")
        with open(legacy, "w") as fh:
            fh.write("1\n")
        self.header(1)
        self.dispatch()
        self.assertEqual(os.listdir(tree), [], "nothing may be left in the scratch tree")
        self.assertTrue(os.path.isfile(os.path.join(
            self.root, "_work", ".dispatch-seen-demo-build_fixer_dispatches")))

    def test_untracked_agents_and_missing_scratch_tree_are_ignored(self):
        self.header(0)
        self.assertEqual(self.dispatch("cheri-pit:cheri-scout"), "")
        os.rmdir(os.path.join(self.root, "_work", "demo"))
        self.assertEqual(self.dispatch(), "")

    def test_registered_after_the_dispatch_not_before(self):
        skill = _read(os.path.join(PLUGIN, "skills", "cheri-pit", "SKILL.md"))
        pre, post = skill.split("  PostToolUse:", 1)
        self.assertNotIn("validate-dispatch-count.sh", pre)
        self.assertIn("validate-dispatch-count.sh", post)


class TestReplanDepsMissing(unittest.TestCase):
    """The convergence backstop's own failure warning was stderr + exit 0, which no model sees."""

    def test_missing_pyyaml_blocks_a_fixer_dispatch_loudly(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "projects", "demo"))
            with open(os.path.join(d, "projects", "demo", "port-notes.md"), "w") as fh:
                fh.write('---\nphase: "Phase 4 (Build)"\n---\n')
            shim = os.path.join(d, "shim")
            os.makedirs(shim)
            with open(os.path.join(shim, "yaml.py"), "w") as fh:
                fh.write("raise ImportError('simulated: PyYAML not installed')\n")
            data = {"hook_event_name": "PreToolUse", "tool_name": "Agent",
                    "tool_input": {"subagent_type": "cheri-pit:cheri-build-fixer",
                                   "prompt": "Port-notes: projects/demo/port-notes.md"}}
            r = subprocess.run(["bash", os.path.join(HOOKS, "enforce-replan-checkpoint.sh")],
                               input=json.dumps(data), capture_output=True, text=True,
                               env=dict(os.environ, CLAUDE_PROJECT_DIR=d, PYTHONPATH=shim))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("ENVIRONMENT problem", r.stderr)


class TestCrashApMapping(unittest.TestCase):
    """Each si_code branch may only name APs from that code's row of the rules table. The hook
    listed AP40 (CHERIPERM) under CHERITAG, AP22 (CHERITAG) under CHERIBNDERR, and a range
    AP23-AP30 that swept in AP28 and AP30; and had no CHERISEAL branch at all."""

    RULES = os.path.join(PLUGIN, "rules", "cheri-debugging.md")
    CODES = {"a": "CHERITAG", "b": "CHERISEAL", "c": "CHERIBNDERR", "d": "CHERIPERM"}

    def table(self):
        rows = {}
        for code in self.CODES:
            m = re.search(r"^\| `0x%s` \|.*$" % code, _read(self.RULES), re.M)
            self.assertIsNotNone(m, f"rules table lost its 0x{code} row")
            rows[code] = set(re.findall(r"AP\d+", m.group(0)))
        return rows

    def branches(self):
        src = _read(os.path.join(HOOKS, "crash-guidance.sh"))
        out = {}
        for code, name in self.CODES.items():
            lines = [l for l in src.splitlines() if f"{name} fault (si_code=0x{code})" in l]
            self.assertEqual(len(lines), 1, f"crash-guidance has no single {name} branch")
            out[code] = lines[0]
        return out

    def test_every_listed_ap_is_in_its_si_code_row(self):
        rows = self.table()
        for code, line in self.branches().items():
            extra = set(re.findall(r"AP\d+", line)) - rows[code]
            self.assertFalse(extra, f"0x{code} branch names {sorted(extra)}, not in that table row")

    def test_no_ap_ranges(self):
        for line in self.branches().values():
            self.assertNotRegex(line, r"AP\d+-AP\d+")

    def test_every_si_code_branch_fires(self):
        for code, name in self.CODES.items():
            report = f"--- SIGPROT {{si_signo=SIGPROT, si_code=0x{code}, si_addr=0x0}} ---\n"
            data = payload("./t", report, agent_type="cheri-pit:cheri-test-fixer")
            self.assertIn(name, context(hook("crash-guidance.sh", data, "subagent")), code)


class TestRegistration(unittest.TestCase):

    def test_plugin_hooks_json_registers_all_four_for_subagents(self):
        doc = json.loads(_read(os.path.join(HOOKS, "hooks.json")))
        bash = [m for m in doc["hooks"]["PostToolUse"] if m["matcher"] == "Bash"]
        cmds = [h["command"] for m in bash for h in m["hooks"]]
        for h in ADVISORY:
            match = [c for c in cmds if f"/hooks/{h}" in c]
            self.assertEqual(len(match), 1, h)
            self.assertTrue(match[0].endswith("--scope subagent"), match[0])

    def test_skill_registers_all_four_for_the_supervisor(self):
        skill = _read(os.path.join(PLUGIN, "skills", "cheri-pit", "SKILL.md"))
        for h in ADVISORY:
            self.assertIn(f'hooks/{h}\\" --scope supervisor"', skill, h)

    def test_every_registered_command_exists(self):
        doc = json.loads(_read(os.path.join(HOOKS, "hooks.json")))
        for evs in doc["hooks"].values():
            for m in evs:
                for h in m["hooks"]:
                    rel = re.search(r"\$\{CLAUDE_PLUGIN_ROOT\}/([^\"]+)", h["command"]).group(1)
                    self.assertTrue(os.path.isfile(os.path.join(PLUGIN, rel)), rel)


if __name__ == "__main__":
    unittest.main()
