---
description: Rules for the port-notes shared state bus used by all cheri-pit agents
globs: "**/*-port-notes.md"
---

# Port-Notes Contract

`projects/{target}/port-notes.md` is the shared state bus for cheri-pit workflows. All agents and the supervisor depend on its integrity.

## Read/Write Rules

- Every agent MUST read port-notes before starting work.
- Every agent MUST update the YAML header before returning, using
  `skills/cheri-pit/set-header.sh <port-notes> key=value ...` (edits in place, preserving
  permissions; don't use `sed -i`).
- The supervisor (not sub-agents) owns dispatch count fields — sub-agents must not modify `*_dispatches` counters.
- Never delete content from port-notes — only append or consolidate (scribe's job).

## YAML Header — schema-validated

The header is the machine-read state bus and is validated against
`projects/schema/port-notes.schema.json` at write time (the `validate-port-artifact` hook), at
finalize, and in CI. Enums are **hyphenated**. Required fields:

```yaml
phase: "Phase N (Name)"                       # ^Phase [0-8] \(.+\)$
status: "not-started|in-progress|blocked|completed|failed"
build_status: "not-started|in-progress|success|failed"
test_status: "not-started|in-progress|success|failed|skipped"
pinned_ref: <40-char-SHA>                     # resolved SHA; MUST equal project.yaml upstream.ref
cross_compile: true | false
last_agent: <agent-name>
build_fixer_dispatches: <int>
test_fixer_dispatches: <int>
finalizer_dispatches: <int>
```

Optional (added as the port progresses): `version` (human tag/branch, provenance only),
`upstream_repo`, `difficulty` (drives the fix-loop goal-stall window K, not any cap), and the structured result objects
`build: {errors, cheri_warnings, binaries_verified, purecap_verified}` and
`test: {passing, total, faults}` — both authoritative from `verify-*.sh`, never agent
self-report. When a loop is stopped, `escalation: {reason, trigger, ...}` records why.

**Machine state lives ONLY in this header and the `*.json` handoff files** — never parse the
prose narrative for it. The finalizer copies `test.{passing,total,faults}` verbatim into
project.yaml `metrics`.

## Handoff files (schema-validated, written to `_work/<name>/`)

Structured cross-agent handoffs go in validated JSON files, read by the supervisor directly —
never scraped from an agent's chat output:

| File | Written by | Schema |
|------|-----------|--------|
| `preflight.json` | scout | `preflight.schema.json` |
| `plan.json` | planner | `plan.schema.json` |
| `errors-by-file.json` | triage | `errors-by-file.schema.json` |
| `triage-partition.json` | triage (`partition.sh`) | `triage-partition.schema.json` |
| `ap-sites.json` | build-fixer / test-fixer | `ap-sites.schema.json` |

## Dispatch Count Protocol

The supervisor increments dispatch counts BEFORE dispatching the sub-agent:
1. Read current count from YAML header
2. Increment by 1
3. Write updated count to port-notes
4. THEN dispatch the sub-agent

If counts in port-notes don't match after an agent returns, the supervisor restores its known values.

## Session Log

Each agent appends a timestamped entry to the session log section at the bottom of port-notes. Format:
```
### [YYYY-MM-DD HH:MM] Agent-Name — Phase N
- What was done
- Key findings or changes
```
