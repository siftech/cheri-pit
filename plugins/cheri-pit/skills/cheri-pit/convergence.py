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

"""Single source of the fix-loop convergence decision.

Given the port-notes convergence ledger for a phase, decide whether the current approach is
converging. This drives escalate-AND-RE-PLAN, never an attempt cap — the number of dispatches
is irrelevant; only whether the goal metric is trending down matters.

Decision (from the goal-metric series, deterministic):
  CONTINUE                    - improving, or the current approach hasn't had its K cycles yet
  REPLAN                      - stalled >= K cycles since the last re-plan; re-plan and resume
  ESCALATE:replans-exhausted  - stalled after the re-plan bound; hand to the user (not an exit)

"Stalled" = no NEW BEST in the last K cycles of the current approach. Progress is a new low in
the goal metric, not merely a lower endpoint: [10, 9, 10, 9, 10, 9] reached its best (9) at cycle
2 and has made no progress since, even though every second step goes down. The previous
endpoints-only test (series[-K] > series[-1]) read that oscillation as "improving" forever, which
contradicted SKILL.md's own rule that a fault fixed is not progress if the goal metric is flat.
K is difficulty-scaled. There is NO cap on total cycles: a port whose metric keeps dropping
returns CONTINUE forever.

The re-plan bound defaults to REPLAN_BOUND and is overridable per phase via
convergence.<phase>.replan_bound. That override is what makes the user's "continue - raise the
bound" answer to a replans-exhausted escalation implementable: without it, replans stayed >= 2,
decide() re-escalated immediately and the enforce-replan-checkpoint hook re-blocked the dispatch,
so choosing "continue" livelocked.

A corrupt ledger never silently disarms the backstop. Unusable values -- a last_replan_cycle past
the end of the series, a non-integer count, a non-integer series entry -- are reported on stderr
and fall back to the safe reading instead of being swallowed into a bare CONTINUE.

Systemic recurrence (same AP at >= N sites) is NOT decided here — it needs semantic per-AP
site counts from the fixer's report, so the supervisor evaluates it (SKILL.md). This module
owns only the deterministic goal-stall path.

Usage: convergence.py <port-notes.md> <build|test>
       prints the decision token on stdout (exit 0); detail on stderr.
"""
import re
import sys

import yaml

# Goal-stall window K by difficulty. No entry is a dispatch cap — only how many flat cycles of
# the CURRENT approach we tolerate before re-planning.
K_BY_DIFFICULTY = {"trivial": 2, "low": 2, "medium": 2, "high": 3, "very-high": 3, "extreme": 4}
REPLAN_BOUND = 2  # DEFAULT re-plan bound; convergence.<phase>.replan_bound overrides it per phase

_FRONT = re.compile(r"\A---\r?\n(.*?)\r?\n---\r?\n", re.DOTALL)


def parse_header(path):
    m = _FRONT.match(open(path, errors="ignore").read())
    if not m:
        return None
    try:
        return yaml.safe_load(m.group(1))
    except yaml.YAMLError:
        return None


def _int_field(conv, key, default, warns, where):
    """Read a non-negative integer ledger field, warning loudly on anything unusable.

    Silently substituting a default is how this module used to fail: a garbage value read as 0
    (or, worse, a negative `since`) just disabled the goal-stall backstop for that phase with no
    signal anywhere. Every fallback taken here says so on stderr.
    """
    if key not in conv:
        return default
    raw = conv[key]
    if isinstance(raw, bool) or not isinstance(raw, int):
        try:
            value = int(str(raw).strip())
        except (TypeError, ValueError):
            warns.append(f"WARNING: {where}.{key}={raw!r} is not an integer - using {default}")
            return default
    else:
        value = raw
    if value < 0:
        warns.append(f"WARNING: {where}.{key}={value} is negative - using {default}")
        return default
    return value


def _series(conv, warns, where):
    """Return the goal-metric series as ints, or None if it cannot be trusted.

    A non-integer entry used to raise TypeError out of decide(). The hook runs this module with
    2>/dev/null, so the traceback vanished, DECISION came back empty, and the hook's catch-all
    branch exited 0 -- meaning a CRASH here was indistinguishable from "converging, carry on".
    """
    raw = conv.get("series") or []
    if not isinstance(raw, list):
        warns.append(f"WARNING: {where}.series is {type(raw).__name__}, not a list")
        return None
    out = []
    for v in raw:
        if isinstance(v, bool) or not isinstance(v, int):
            warns.append(f"WARNING: {where}.series contains a non-integer entry {v!r}")
            return None
        out.append(v)
    return out


def decide(header, phase):
    """Return (token, detail)."""
    warns = []

    def detail(msg):
        return " | ".join(warns + [msg]) if warns else msg

    K = K_BY_DIFFICULTY.get(str(header.get("difficulty", "medium")), 2)
    where = f"convergence.{phase}"

    conv_all = header.get("convergence") or {}
    if not isinstance(conv_all, dict):
        return "CONTINUE", "WARNING: convergence: is not a mapping - goal-stall backstop INACTIVE"
    conv = conv_all.get(phase) or {}
    if not isinstance(conv, dict):
        return "CONTINUE", f"WARNING: {where} is not a mapping - goal-stall backstop INACTIVE"

    series = _series(conv, warns, where)
    if series is None:
        return "CONTINUE", detail(f"{phase}: goal-stall backstop INACTIVE this cycle")

    replans = _int_field(conv, "replans", 0, warns, where)
    bound = _int_field(conv, "replan_bound", REPLAN_BOUND, warns, where)
    lrc = _int_field(conv, "last_replan_cycle", 0, warns, where)

    n = len(series)
    if lrc > n:
        # Not evidence that a re-plan just happened -- evidence the field is garbage. Distrust it
        # and judge the whole series, so the backstop stays ARMED. The old arithmetic made `since`
        # negative here, which is < K, which returned CONTINUE forever for that phase.
        warns.append(f"WARNING: {where}.last_replan_cycle={lrc} is past the end of a {n}-entry "
                     "series - ledger is corrupt; ignoring it and judging the whole series")
        lrc = 0

    window = series[lrc:]               # cycles recorded under the current approach
    since = len(window)
    if since < K:
        return "CONTINUE", detail(f"{phase}: {since}/{K} cycles since last re-plan - "
                                  "too early to judge")

    # Progress is a NEW BEST, not a lower endpoint. best_i is the first cycle of the current
    # approach that reached the running minimum, so stalled_for counts the cycles since the
    # metric last actually got better than it had ever been under this approach.
    best = min(window)
    best_i = window.index(best)
    stalled_for = (since - 1) - best_i
    # K counts SAMPLES, so the threshold in steps is K - 1 -- identical to the span the old
    # series[-K] vs series[-1] comparison covered. No previously-correct verdict moves.
    if stalled_for < K - 1:
        return "CONTINUE", detail(f"{phase}: goal metric improving (new best {best} "
                                  f"{stalled_for} cycle(s) ago, K={K})")

    if replans >= bound:
        return ("ESCALATE:replans-exhausted",
                detail(f"{phase}: stalled at {window[-1]} - no new best below {best} for "
                       f"{stalled_for} cycle(s), after {replans} re-plan(s) with bound {bound} "
                       "- escalate to user"))
    return "REPLAN", detail(f"{phase}: goal metric stalled - no new best below {best} in the last "
                            f"{stalled_for + 1} cycles (K={K}, {replans}/{bound} re-plans) "
                            "- re-plan")


def main(argv):
    if len(argv) != 3 or argv[2] not in ("build", "test"):
        print(__doc__)
        return 2
    header = parse_header(argv[1])
    if header is None:
        # No parseable header -> don't interfere with the loop.
        print("CONTINUE")
        print("no parseable port-notes header", file=sys.stderr)
        return 0
    token, detail = decide(header, argv[2])
    print(token)
    print(detail, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
