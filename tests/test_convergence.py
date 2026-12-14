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
"""Table-driven tests for the fix-loop convergence decision.

convergence.decide() is the single source of the CONTINUE / REPLAN / ESCALATE routing that both
the supervisor and the enforce-replan-checkpoint hook act on. It is a pure function of
(header, phase), so it is cheap to pin exhaustively -- which matters, because v0.3.4's commit
message asserted "Verified: convergence.py decisions (...)" and left no artifact behind.

Run:  python3 -m unittest discover -s tests -v
"""
import os
import sys
import types
import unittest

_PLUGIN = os.path.join(os.path.dirname(__file__), os.pardir,
                       "plugins", "cheri-pit", "skills", "cheri-pit")
sys.path.insert(0, os.path.abspath(_PLUGIN))

# convergence.py imports yaml at module scope for parse_header(). decide() never touches it, so
# stub it if absent -- the pure decision logic must be testable without the validation deps.
try:
    import yaml  # noqa: F401
except ImportError:                                            # pragma: no cover
    sys.modules["yaml"] = types.SimpleNamespace(safe_load=lambda *_: None, YAMLError=Exception)

import convergence  # noqa: E402


def hdr(series, difficulty="medium", replans=0, last_replan_cycle=0, phase="build",
        replan_bound=None):
    entry = {"series": list(series), "replans": replans,
             "last_replan_cycle": last_replan_cycle}
    if replan_bound is not None:
        entry["replan_bound"] = replan_bound
    return {"difficulty": difficulty, "convergence": {phase: entry}}


class TestDecide(unittest.TestCase):

    def token(self, header, phase="build"):
        return convergence.decide(header, phase)[0]

    def detail(self, header, phase="build"):
        return convergence.decide(header, phase)[1]

    # --- window not yet full -------------------------------------------------------------
    def test_no_convergence_block_is_continue(self):
        self.assertEqual(self.token({"difficulty": "medium"}), "CONTINUE")

    def test_empty_series_is_continue(self):
        self.assertEqual(self.token(hdr([])), "CONTINUE")

    def test_shorter_than_K_is_continue(self):
        self.assertEqual(self.token(hdr([9])), "CONTINUE")

    # --- improving -----------------------------------------------------------------------
    def test_strictly_improving_continues(self):
        self.assertEqual(self.token(hdr([10, 5])), "CONTINUE")

    def test_reaching_zero_continues(self):
        # Goal met is the supervisor's SUCCESS branch, not a stall.
        self.assertEqual(self.token(hdr([5, 0])), "CONTINUE")

    def test_one_per_cycle_continues_indefinitely(self):
        # Documents that there is NO rate bound: a metric dropping by 1 per dispatch never
        # trips a re-plan, however long it runs.
        self.assertEqual(self.token(hdr(list(range(200, 0, -1)))), "CONTINUE")

    # --- stalled -------------------------------------------------------------------------
    def test_flat_window_replans(self):
        self.assertEqual(self.token(hdr([5, 5])), "REPLAN")

    def test_regression_replans(self):
        self.assertEqual(self.token(hdr([5, 9])), "REPLAN")

    # --- escalation ----------------------------------------------------------------------
    def test_stalled_at_replan_bound_escalates(self):
        self.assertEqual(self.token(hdr([5, 5], replans=2)), "ESCALATE:replans-exhausted")

    def test_escalation_is_sticky_at_the_default_bound(self):
        # With no replan_bound in the ledger the default (2) still applies, so this stays
        # ESCALATE -- that is now CORRECT behaviour, not the pinned livelock it used to be.
        self.assertEqual(self.token(hdr([5, 5], replans=7)), "ESCALATE:replans-exhausted")

    def test_replan_bound_defaults_to_the_module_constant(self):
        self.assertEqual(convergence.REPLAN_BOUND, 2)
        self.assertEqual(self.token(hdr([5, 5], replans=1)), "REPLAN")
        self.assertEqual(self.token(hdr([5, 5], replans=2)), "ESCALATE:replans-exhausted")

    def test_raised_replan_bound_resumes_replanning(self):
        """The user's 'continue -- raise the bound' answer must actually take effect.

        Before convergence.<phase>.replan_bound existed this livelocked: the series was still
        stalled, replans was still >= 2, decide() re-escalated and the enforce-replan-checkpoint
        hook exited 2 and re-blocked the dispatch, so 'continue' could never continue.
        """
        self.assertEqual(self.token(hdr([5, 5], replans=7, replan_bound=8)), "REPLAN")

    def test_lowered_replan_bound_escalates_earlier(self):
        self.assertEqual(self.token(hdr([5, 5], replans=1, replan_bound=1)),
                         "ESCALATE:replans-exhausted")

    def test_replan_bound_is_per_phase(self):
        # Build's raised bound must not disarm test's backstop, and vice versa.
        h = hdr([5, 5], replans=7, replan_bound=9, phase="build")
        h["convergence"]["test"] = {"series": [5, 5], "replans": 7, "last_replan_cycle": 0}
        self.assertEqual(self.token(h, "build"), "REPLAN")
        self.assertEqual(self.token(h, "test"), "ESCALATE:replans-exhausted")

    # --- difficulty-scaled window --------------------------------------------------------
    def test_high_difficulty_widens_the_window(self):
        # K=3, so a 2-cycle stall is still too early to judge.
        self.assertEqual(self.token(hdr([5, 5], difficulty="high")), "CONTINUE")
        self.assertEqual(self.token(hdr([5, 5, 5], difficulty="high")), "REPLAN")

    def test_unknown_difficulty_falls_back_to_two(self):
        self.assertEqual(self.token(hdr([5, 5], difficulty="not-a-real-value")), "REPLAN")

    def test_every_schema_difficulty_has_a_window(self):
        for d in ("trivial", "low", "medium", "high", "very-high", "extreme"):
            self.assertIn(d, convergence.K_BY_DIFFICULTY, f"{d} missing from K_BY_DIFFICULTY")

    # --- the re-plan ledger resets the window --------------------------------------------
    def test_last_replan_cycle_resets_the_window(self):
        # 4 recorded cycles but the last re-plan was at cycle 3 -> only 1 cycle of the current
        # approach, so it is too early to judge even though the raw series looks flat.
        self.assertEqual(self.token(hdr([9, 9, 9, 9], last_replan_cycle=3)), "CONTINUE")

    def test_corrupt_ledger_arms_the_backstop_and_warns(self):
        """A last_replan_cycle past the end of the series is garbage, not a fresh re-plan.

        It used to make `since` negative, which is < K, which returned CONTINUE forever --
        permanently disabling the goal-stall backstop for that phase with no signal anywhere.
        The corrupt marker is now ignored (fail CLOSED, backstop stays armed) and said out loud.
        """
        h = hdr([9, 9], last_replan_cycle=99)
        self.assertEqual(self.token(h), "REPLAN")
        self.assertIn("last_replan_cycle=99", self.detail(h))
        self.assertIn("corrupt", self.detail(h))

    # --- phases are independent ----------------------------------------------------------
    def test_phases_do_not_leak(self):
        h = hdr([5, 5], phase="build")
        self.assertEqual(self.token(h, "build"), "REPLAN")
        self.assertEqual(self.token(h, "test"), "CONTINUE")

    # --- progress is a NEW BEST, not a lower endpoint -------------------------------------
    def test_sawtooth_is_a_stall(self):
        """A one-step oscillation makes no progress and must re-plan.

        The old test was series[-K] > series[-1] -- window ENDPOINTS only -- so this returned
        CONTINUE forever. Widening K does not help: at K=2 the window is two samples, and
        [..., 10, 9] always looks like improvement. Progress has to be measured against the
        running BEST of the current approach, which this series last beat at cycle 2.
        """
        self.assertEqual(self.token(hdr([10, 9, 10, 9, 10, 9])), "REPLAN")

    def test_sawtooth_is_a_stall_at_a_wider_window(self):
        self.assertEqual(self.token(hdr([10, 9, 10, 9, 10, 9], difficulty="high")), "REPLAN")

    def test_plateau_after_real_progress_replans(self):
        # Genuine early progress does not buy indefinite credit once the metric flattens.
        self.assertEqual(self.token(hdr([10, 5, 5, 5])), "REPLAN")

    def test_regression_then_a_new_best_continues(self):
        # Recovering past the previous best IS progress, even though the series went up first.
        self.assertEqual(self.token(hdr([20, 10, 9])), "CONTINUE")

    def test_new_best_semantics_generalise_the_old_endpoint_check(self):
        """Regression lock: every verdict the endpoint check got RIGHT must be unchanged.

        The new rule is a strict generalisation -- identical on monotone series, strictly
        stronger on oscillating ones. These cases were hand-checked against the old
        series[-K] > series[-1] implementation before it was replaced.
        """
        cases = [
            ("CONTINUE", hdr([9])),                                    # window not yet full
            ("CONTINUE", hdr([10, 5])),                                # strictly improving
            ("CONTINUE", hdr([5, 0])),                                 # reaching zero
            ("CONTINUE", hdr(list(range(200, 0, -1)))),                # no rate bound
            ("REPLAN",   hdr([5, 5])),                                 # flat window
            ("REPLAN",   hdr([5, 9])),                                 # regression
            ("CONTINUE", hdr([5, 5], difficulty="high")),              # K=3, too early
            ("REPLAN",   hdr([5, 5, 5], difficulty="high")),           # K=3, flat
            ("CONTINUE", hdr([9, 9, 9, 9], last_replan_cycle=3)),      # window reset
        ]
        for expected, header in cases:
            with self.subTest(series=header["convergence"]["build"]["series"]):
                self.assertEqual(self.token(header), expected)

    # --- a corrupt ledger fails LOUDLY, never into a bare CONTINUE ------------------------
    def test_non_integer_series_entry_warns_instead_of_raising(self):
        """This used to raise TypeError out of decide().

        The hook runs convergence.py with 2>/dev/null, so the traceback vanished, DECISION came
        back empty and the hook's catch-all branch exited 0 -- making a CRASH indistinguishable
        from "converging, carry on".
        """
        h = hdr([5, 5])
        h["convergence"]["build"]["series"] = [5, "n/a"]
        self.assertEqual(self.token(h), "CONTINUE")
        self.assertIn("non-integer", self.detail(h))
        self.assertIn("INACTIVE", self.detail(h))

    def test_garbage_replan_bound_falls_back_and_warns(self):
        h = hdr([5, 5], replans=2, replan_bound="lots")
        self.assertEqual(self.token(h), "ESCALATE:replans-exhausted")
        self.assertIn("replan_bound", self.detail(h))
        self.assertIn("not an integer", self.detail(h))

    def test_negative_last_replan_cycle_falls_back_and_warns(self):
        h = hdr([5, 5], last_replan_cycle=-4)
        self.assertEqual(self.token(h), "REPLAN")
        self.assertIn("negative", self.detail(h))

    def test_convergence_phase_that_is_not_a_mapping_warns(self):
        h = {"difficulty": "medium", "convergence": {"build": "stalled, I think"}}
        self.assertEqual(self.token(h), "CONTINUE")
        self.assertIn("INACTIVE", self.detail(h))


if __name__ == "__main__":
    unittest.main()
