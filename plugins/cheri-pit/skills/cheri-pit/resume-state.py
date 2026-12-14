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

"""Deterministic --resume state for cheri-pit: where to re-enter, and with what context.

`--resume` skips Phase 0, whose output (TARGET_DIR, PINNED_REF, ...) is the only source of the
standard dispatch context, so a resumed run had no pinned ref to give any agent. The assessor
was meant to fill the gap but never emitted one. It also re-derived state by re-running builds
with hand-rolled checks, and keyed its decision on things that no longer exist (a "prepare
script", `baseline_commit`). This reads the machine state the port-notes header already holds.

Decision:
  1. status completed -> done. status failed -> ask-user (a human abandoned it).
     status blocked, or an escalation still pending -> escalate (put it back to the user).
  2. Otherwise re-enter the header's phase, pulled back to the earliest phase whose
     prerequisites are missing: a build script for Phase 4+, build_status success for 5+,
     tests passed (or skipped when cross-compiling) for 6+, the recipe files for 7+.
  3. Any ANOMALY (scratch tree missing, pin not an ancestor of HEAD, uncommitted tracked
     changes, leftover fan-out worktrees, cross-compile mismatch, invalid header) turns the
     action into ask-user. The computed phase is still printed.

Usage: resume-state.py <target-name> [--cross-compile]     (run from the repo root)
Exit 0 = state printed, 2 = usage error or no port-notes (start a fresh port instead).
"""
import glob
import json
import os
import re
import subprocess
import sys

import yaml

PHASES = ["Phase 0 (Setup)", "Phase 1 (Explore)", "Phase 2 (Plan)", "Phase 3 (Scripts)",
          "Phase 4 (Build)", "Phase 5 (Test)", "Phase 6 (Finalize)", "Phase 7 (Validate)",
          "Phase 8 (Guide Update)"]
AGENTS = ["cheri-setup", "cheri-scout", "cheri-planner", "cheri-planner", "cheri-build-fixer",
          "cheri-test-fixer", "cheri-finalizer", "cheri-validator", "cheri-guide-updater"]
RECIPE = ("project.yaml", "Dockerfile", "cherilinux.patch", "build.sh", "test.sh", "PATCHES.md",
          "port-notes.md")
FM = re.compile(r"\A---\r?\n(.*?)\r?\n---\r?\n", re.DOTALL)


def git(tree, *args):
    return subprocess.run(["git", "-C", tree, *args], capture_output=True, text=True)


def header_anomalies(header):
    try:
        import jsonschema
    except ImportError:
        return []
    here = os.path.dirname(os.path.abspath(__file__))
    for path in ("projects/schema/port-notes.schema.json",
                 os.path.join(here, "..", "..", "..", "..", "projects", "schema",
                              "port-notes.schema.json")):
        if os.path.isfile(path):
            schema = json.load(open(path, encoding="utf-8"))
            break
    else:
        return []
    v = jsonschema.Draft202012Validator(schema)
    return [f"header invalid: {e.message} (at {'/'.join(map(str, e.path)) or 'top level'})"
            for e in v.iter_errors(header)]


def main(argv):
    args = [a for a in argv[1:] if a != "--cross-compile"]
    flag_cc = "--cross-compile" in argv[1:]
    if len(args) != 1:
        print("Usage: resume-state.py <target-name> [--cross-compile]", file=sys.stderr)
        return 2
    name = args[0]
    project, tree = f"projects/{name}", f"_work/{name}"
    notes = f"{project}/port-notes.md"
    if not os.path.isfile(notes):
        print(f"ERROR: {notes} not found; there is nothing to resume. Start a fresh port.",
              file=sys.stderr)
        return 2
    m = FM.match(open(notes, encoding="utf-8").read())
    header = (yaml.safe_load(m.group(1)) if m else None) or {}
    if not isinstance(header, dict):
        header = {}

    anomalies = [] if m else ["port-notes has no YAML front matter"]
    anomalies += header_anomalies(header) if m else []
    ref = str(header.get("pinned_ref") or "")
    cc = header.get("cross_compile") is True

    # --- the scratch tree -------------------------------------------------------------------
    if not os.path.isdir(tree) or git(tree, "rev-parse", "--is-inside-work-tree").returncode:
        anomalies.append(f"scratch tree {tree} is missing; re-run Phase 0 setup at pinned_ref "
                         f"{ref or '(unset)'} to re-clone it, then resume")
    elif not re.fullmatch(r"[0-9a-f]{40}", ref):
        anomalies.append(f"pinned_ref '{ref}' is not a 40-char SHA")
    elif git(tree, "cat-file", "-e", f"{ref}^{{commit}}").returncode:
        anomalies.append(f"pinned_ref {ref} does not exist in {tree}")
    elif git(tree, "merge-base", "--is-ancestor", ref, "HEAD").returncode:
        anomalies.append(f"{tree} HEAD is not a descendant of pinned_ref {ref[:12]}: the scratch "
                         f"tree is on other upstream history than the patch applies to")
    if os.path.isdir(tree):
        dirty = git(tree, "status", "--porcelain", "--untracked-files=no").stdout.strip()
        if dirty:
            n = len(dirty.splitlines())
            anomalies.append(f"{tree} has {n} uncommitted tracked change(s), likely from an "
                             f"interrupted agent: commit them as CHERI-WIP or discard them")
    leftovers = sorted(glob.glob(f"_work/{name}-fixer-[0-9]*"))
    leftovers = [p for p in leftovers if os.path.isdir(p)]
    if leftovers:
        anomalies.append(f"a parallel fan-out was interrupted: {', '.join(leftovers)} still exist "
                         f"(merge with apply-partitions.sh, or discard with fan-out.sh --remove)")
    if flag_cc != cc:
        anomalies.append(f"--cross-compile was {'' if flag_cc else 'not '}passed, but the header "
                         f"says cross_compile: {str(cc).lower()}")

    # --- where to re-enter ------------------------------------------------------------------
    status, phase = header.get("status"), header.get("phase")
    esc = header.get("escalation") or {}
    agent = None
    if status == "completed":
        action, idx = "done", None
    elif status == "failed":
        action, idx = "ask-user", None
        anomalies.append("status is failed: a human abandoned this port; resuming needs their say")
    elif status == "blocked" or (isinstance(esc, dict) and esc.get("resolution") == "pending"):
        action, idx = "escalate", None
    else:
        action = "resume"
        if phase in PHASES:
            idx = PHASES.index(phase)
        else:
            idx = 0
            anomalies.append(f"phase '{phase}' is not a known phase; resuming from Phase 0")
        pulled = []
        if idx >= 4 and not os.path.isfile(f"{project}/build.sh"):
            idx = 3
            pulled.append("no build.sh")
        if idx >= 5 and header.get("build_status") != "success":
            idx = 4
            pulled.append(f"build_status is {header.get('build_status')}")
        if idx >= 5 and cc:
            idx = max(idx, 6)
        if idx >= 6 and not cc and header.get("test_status") not in ("success", "skipped"):
            idx = 5
            pulled.append(f"test_status is {header.get('test_status')}")
        missing = [f for f in RECIPE if not os.path.isfile(f"{project}/{f}")]
        if idx >= 7 and missing:
            idx = 6
            pulled.append(f"recipe files missing: {', '.join(missing)}")
        if pulled:
            print(f"PULLED_BACK: from {phase} to {PHASES[idx]} ({'; '.join(pulled)})")
        if idx == 4:
            handoffs = [f for f in ("errors-by-file.json", "triage-partition.json")
                        if not os.path.isfile(f"{tree}/{f}")]
            if handoffs:
                print(f"TRIAGE_FIRST: {', '.join(handoffs)} missing; dispatch cheri-triage first")
                agent = "cheri-triage"

    if anomalies and action in ("resume", "done"):
        action = "ask-user"

    print(f"TARGET_DIR: {tree}")
    print(f"PROJECT_DIR: {project}")
    print(f"PORT_NOTES: {notes}")
    print(f"PINNED_REF: {ref}")
    print(f"VERSION: {header.get('version', '')}")
    print(f"CROSS_COMPILE: {str(cc).lower()}")
    print(f"HEADER: phase={phase} status={status} build_status={header.get('build_status')} "
          f"test_status={header.get('test_status')}")
    for a in anomalies:
        print(f"ANOMALY: {a}")
    print(f"RESUME_ACTION: {action}")
    print(f"RESUME_PHASE: {PHASES[idx] if idx is not None else 'none'}")
    print(f"RESUME_AGENT: {agent or (AGENTS[idx] if idx is not None else 'none')}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
