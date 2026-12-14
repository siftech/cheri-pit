# tests

The first automated tests in this repository. Scope is deliberately narrow: the deterministic
Python and shell helpers that the agent workflow depends on. The agent prompts themselves
(`SKILL.md` plus 11 sub-agent files, ~2,200 lines) are the actual product and are **not**
unit-testable — the only genuine regression test for those is an end-to-end port run.

## Running

```bash
python3 -m unittest discover -s tests -v
```

No third-party dependencies. `test_convergence.py` stubs `yaml` if it is absent, because
`convergence.decide()` is a pure function that must be testable without the validation deps.

## What is covered

| File | Covers |
|---|---|
| `test_convergence.py` | `convergence.decide()` — the CONTINUE / REPLAN / ESCALATE routing that the supervisor and the `enforce-replan-checkpoint` hook both act on, including the goal-stall window, the per-phase re-plan bound, and every corrupt-ledger fallback |
| `test_scripts.py` | `resolve-port-notes.sh`, `require-py-deps.sh`, and other shell helpers |
| `test_triage.py` | `triage.sh` / `triage-inventory.py` (one-command handoffs, make-relative path resolution, category fold-in) and the triage prompt's turn budget and ordering |
| `test_resume.py` | `--resume`: `resume-state.sh` routing (status, phase pull-back, anomalies), the standard context it recovers, and the assessor and SKILL.md wiring around it |
| `test_parallel.py` | The Parallel Fix Protocol: `partition.py` group splitting and `shared_headers`, `check-partition.sh`, `fan-out.sh` + `apply-partitions.sh` on real git worktrees, and the SKILL.md systemic check across cycles |

## Tests that pinned known gaps — now closed

This section used to list two tests asserting **current** behaviour that was known to be wrong,
so that fixing it would flip a test rather than silently change semantics. Both have been fixed
and the tests flipped:

- **Sawtooth blind spot.** `decide()` compared only the window endpoints
  (`series[-K] > series[-1]`), so a one-step oscillation returned CONTINUE forever. Progress is
  now a **new best** in the current approach, not a lower endpoint; `test_sawtooth_is_a_stall`
  asserts REPLAN. `test_new_best_semantics_generalise_the_old_endpoint_check` locks in every
  verdict the endpoint check got right, so the new rule stays a strict generalisation.
- **Re-plan bound livelock.** `REPLAN_BOUND` was a module constant referenced nowhere else, so
  the user-facing "continue / raise the re-plan bound" escalation option could not actually raise
  it. The bound is now readable from `convergence.<phase>.replan_bound` with the constant as
  fallback; `test_raised_replan_bound_resumes_replanning` asserts that answering "continue"
  resumes work instead of re-escalating.

A third gap was found and closed at the same time: a corrupt `last_replan_cycle` (past the end of
the series) made the stall window negative, which read as CONTINUE and permanently disarmed the
backstop for that phase with no signal. It is now ignored — fail **closed**, backstop armed — and
reported on stderr. So is a non-integer series entry, which used to raise `TypeError` into the
hook's `2>/dev/null`, leaving an empty decision that the hook's catch-all read as CONTINUE.

**The pattern worth keeping:** anything that failed silently gets a test that fails loudly. The
`detail()` assertions in `test_convergence.py` exist so a fallback cannot be taken quietly.

## Why these two scripts exist

Both replace inline logic that failed silently in production:

- `apply-partitions.sh` — `SKILL.md` used `seq 0 $((PARTS-1))` with `PARTS` never assigned
  anywhere in the file, so the loop body never ran and every parallel fixer's patch was discarded
  while the failure presented as ordinary non-convergence.
- `resolve-port-notes.sh` — both Agent-matcher hooks extracted port-notes paths with a pattern
  anchored on a leading slash while `SKILL.md` emits relative paths, so both fell through to
  `find … | head -1` and gated on an arbitrary one of 30 projects.
