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
"""Compute the fix-loop goal metric and append it to the port-notes convergence ledger.

Why this exists: SKILL.md called the convergence series "the sole basis for the convergence
decision", but no code ever wrote it -- the supervisor was asked in prose to append a number that
verify-*.sh did not actually compute or print. All seven committed ledgers are consequently hand
written, and two of them record re-plans that convergence.py provably never asked for. This makes
the ledger a mechanical by-product of verification instead of a narration of it.

Writing strategy: parse the YAML front matter to READ, but write back by replacing only the
`convergence:` region's TEXT. A safe_load/safe_dump round trip would reformat the whole header and
destroy hand-written comments (projects/postgres/port-notes.md has several). Everything outside
the convergence region is preserved byte for byte.

Usage:
  record-metric.py <port-notes> build errors=<n> cheri_warnings=<n>
  record-metric.py <port-notes> test  passing=<n> total=<n> faults=<n>
  record-metric.py <port-notes> test  counts=unknown faults=<n> exit_code=<n>
  record-metric.py <port-notes> residual     (prints build.accepted_residual.cheri_warnings; no write)

Prints METRIC_* lines on stdout. Exit 0 = recorded, 2 = usage/parse error.
(Exit 3 = missing deps is owned by the require-py-deps.sh preflight in the shell wrapper.)
"""
import io
import json
import re
import sys

import yaml

FM = re.compile(r"\A(---\r?\n)(.*?)(\r?\n---\r?\n)", re.DOTALL)


def die(msg):
    print(f"ERROR: {msg}", file=sys.stderr)
    raise SystemExit(2)


def split_front_matter(text):
    m = FM.match(text)
    if not m:
        die("no YAML front matter found -- is this a port-notes.md?")
    return m.group(1), m.group(2), m.group(3), text[m.end():]


def find_region(lines, key):
    """Return (start, end) line indices of a top-level `key:` block, or None.

    Handles both block style (continuation lines are indented) and flow style
    (the whole mapping sits on the key's own line).
    """
    for i, line in enumerate(lines):
        if re.match(rf"^{re.escape(key)}\s*:", line):
            j = i + 1
            while j < len(lines) and (lines[j].startswith((" ", "\t")) or not lines[j].strip()):
                j += 1
            return i, j
    return None


# Keys this renderer formats specially. Everything else is preserved verbatim -- see render().
_ORDERED = ("series", "replans", "last_replan_cycle")


def _scalar(v):
    """Render a value as YAML. JSON is a YAML subset for scalars, lists and flat mappings."""
    return json.dumps(v)


def render(conv):
    """Render the convergence mapping as block-style YAML, phases in a stable order.

    Preserves keys it does not recognise. The first version of this function emitted only an
    allow-list of ("series", "replans", "last_replan_cycle"), which meant any OTHER key under
    convergence -- at phase level or top level -- was silently deleted on the next verify run.
    That is the same silent-data-loss shape this whole subsystem keeps producing, and it would
    have quietly disarmed any future per-phase setting (a configurable re-plan bound, for one)
    exactly one cycle after it was written.
    """
    out = ["convergence:"]
    for phase in ("build", "test"):
        if phase not in conv:
            continue
        p = conv[phase] or {}
        out.append(f"  {phase}:")
        series = ", ".join(str(int(v)) for v in (p.get("series") or []))
        out.append(f"    series: [{series}]")
        for k in ("replans", "last_replan_cycle"):
            if k in p:
                out.append(f"    {k}: {int(p[k])}")
        for k in sorted(p):
            if k not in _ORDERED:
                out.append(f"    {k}: {_scalar(p[k])}")
    # Top-level keys under convergence: that are not phases (unknown today, but do not eat them).
    for k in sorted(conv):
        if k not in ("build", "test"):
            out.append(f"  {k}: {_scalar(conv[k])}")
    return out


def accepted_residual(header):
    """build.accepted_residual.cheri_warnings, or 0. The one place this is read."""
    ar = ((header.get("build") or {}).get("accepted_residual") or {})
    return int(ar.get("cheri_warnings", 0)) if ar else 0


def read_header(path):
    try:
        text = io.open(path, encoding="utf-8").read()
    except OSError as e:
        die(f"cannot read {path}: {e}")
    open_d, fm_text, close_d, body = split_front_matter(text)
    try:
        header = yaml.safe_load(fm_text) or {}
    except yaml.YAMLError as e:
        die(f"front matter is not valid YAML: {e}")
    if not isinstance(header, dict):
        die("front matter is not a mapping")
    return open_d, fm_text, close_d, body, header


def main(argv):
    if len(argv) == 3 and argv[2] == "residual":
        print(accepted_residual(read_header(argv[1])[4]))
        return 0
    if len(argv) < 4 or argv[2] not in ("build", "test"):
        die("usage: record-metric.py <port-notes> <build|test> key=value ...")
    path, phase = argv[1], argv[2]
    kv = {}
    for a in argv[3:]:
        if "=" not in a:
            die(f"expected key=value, got {a!r}")
        k, v = a.split("=", 1)
        kv[k] = v

    def num(k, default=None):
        if k not in kv:
            if default is None:
                die(f"missing required {k}=")
            return default
        try:
            return int(kv[k])
        except ValueError:
            die(f"{k} must be an integer, got {kv[k]!r}")

    open_d, fm_text, close_d, body, header = read_header(path)

    # --- compute the goal metric -----------------------------------------------------------
    if phase == "build":
        errors, warns = num("errors"), num("cheri_warnings")
        residual = accepted_residual(header)
        countable = max(0, warns - residual)
        goal = errors + countable
        print(f"METRIC_BUILD_ERRORS: {errors}")
        print(f"METRIC_BUILD_CHERI_WARNINGS: {warns}")
        print(f"METRIC_BUILD_ACCEPTED_RESIDUAL: {residual}")
        print(f"METRIC_BUILD_GOAL: {goal}")
    else:
        faults = num("faults")
        if kv.get("counts") == "unknown":
            # Never invent a number. Fall back to the suite's own exit status and say so.
            failing = 0 if num("exit_code", 1) == 0 else 1
            print("METRIC_TEST_COUNTS: unknown")
            print(f"METRIC_TEST_FAILING: {failing} (from exit code; suite reported no counts)")
        else:
            passing, total = num("passing"), num("total")
            failing = max(0, total - passing)
            print("METRIC_TEST_COUNTS: reported")
            print(f"METRIC_TEST_PASSING: {passing}")
            print(f"METRIC_TEST_TOTAL: {total}")
            print(f"METRIC_TEST_FAILING: {failing}")
        goal = failing + faults
        print(f"METRIC_TEST_FAULTS: {faults}")
        print(f"METRIC_TEST_GOAL: {goal}")

    # --- append to the ledger ---------------------------------------------------------------
    conv = header.get("convergence") or {}
    if not isinstance(conv, dict):
        die("convergence: is not a mapping")
    entry = conv.setdefault(phase, {}) or {}
    if not isinstance(entry, dict):
        die(f"convergence.{phase} is not a mapping")
    # One sample per fix cycle. convergence.py counts SAMPLES as cycles, so when a fixer runs
    # verify-*.sh itself and the supervisor then re-runs it, a plain append records the cycle
    # twice -- at K=2, [40, 30, 30] reads as stalled after ONE improving cycle. A re-measure in
    # the same dispatch replaces that dispatch's sample; the latest measurement wins.
    series = list(entry.get("series") or [])
    dispatch = header.get(f"{phase}_fixer_dispatches")
    dispatch = dispatch if isinstance(dispatch, int) and not isinstance(dispatch, bool) else None
    replaced = (series and dispatch is not None and entry.get("last_dispatch") == dispatch)
    if replaced:
        series[-1] = goal
    else:
        series.append(goal)
    entry["series"] = series
    if dispatch is not None:
        entry["last_dispatch"] = dispatch
    conv[phase] = entry

    lines = fm_text.split("\n")
    new_block = render(conv)
    region = find_region(lines, "convergence")
    if region:
        lines[region[0]:region[1]] = new_block
    else:
        # No ledger yet (the normal path for a new port -- the template has no key).
        # Insert before `build:` if present so related result state stays together.
        anchor = find_region(lines, "build")
        at = anchor[0] if anchor else len(lines)
        lines[at:at] = new_block

    io.open(path, "w", encoding="utf-8").write(
        open_d + "\n".join(lines) + close_d + body)
    print(f"LEDGER: convergence.{phase}.series now has {len(series)} entr"
          f"{'y' if len(series) == 1 else 'ies'} "
          + (f"(replaced dispatch {dispatch}'s sample with {goal})" if replaced
             else f"(appended {goal})"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
