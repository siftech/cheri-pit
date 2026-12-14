# Completion Gating: how a port earns `status: ported`

> **Invariant V2 — `ported` implies validated.** The gate declares a port done, not the finalizer.

## The flow

1. **Finalizer (Phase 6)** assembles `projects/<name>/` and writes **`status: wip`**. It never
   writes `ported` and never writes a `validation` block.
2. **Local validation (Phase 7, advisory)** — the `cheri-validator` agent `docker build`s the
   committed `Dockerfile` on the lean `cheri-linux` base (via `scripts/lib/port-docker.sh`) and
   runs the tests. A local SUCCESS means "ready to open the PR," not "done." It does **not** change
   `status`.
3. **Authoritative gate (CI)** — the GitLab pipeline (`.gitlab-ci.yml`) on a Morello runner.
   On a merge request, `validate-port` rebuilds and retests the changed port(s) and blocks the
   merge on a failure. After the merge, `validate-port` runs again on the default branch and
   `flip-ports` (`scripts/ci/flip_ports.sh`) records the tamper-evident `validation` block for
   each port that built and passed its tests, flips **`wip → ported`**
   (`scripts/ci/record_validation.py`), and pushes that commit to the default branch.

Because the flip happens in a context the agent cannot forge, `ported` is trustworthy.

## Tamper-evidence: the `validation` block

`project.yaml` gains an optional block, written **only** by the gate:

```yaml
validation:
  verdict: success
  recipe_hash: <sha256>            # over upstream.ref + Dockerfile + cherilinux.patch + build.sh + test.sh
  base_image_digest: <optional>    # provenance
  validated_at: <ISO-8601>
  runner: <opaque CI job id>      # e.g. gitlab-ci:job/104746
```

The corpus gate (`scripts/ci/validate_projects.py` → `validate_port.py`) enforces:

> `status: ported` **requires** a `validation` block with `verdict: success` whose `recipe_hash`
> **recomputes** (`compute_recipe_hash`). A stale hash means the shipped recipe changed after
> validation, so the `ported` claim is rejected.

`recipe_hash` deliberately covers only the files that define what ships (upstream ref + Dockerfile +
patch + build/test scripts) and **excludes** `project.yaml` itself (which carries `status` and the
block), so it is stable across the `wip → ported` flip but breaks on any real recipe change.

## Operator setup (required for the flip)

1. **A GitLab runner tagged `morello`** on Morello hardware. Both `validate-port` and
   `flip-ports` run only there.
2. **CI/CD variable `CHERI_PIT_FLIP_TOKEN`** (protected, masked): a token allowed to push to the
   default branch. `flip-ports` fails loudly without it.
3. **Branch protection** on the default branch, restricting who may push — so a flip commit
   cannot be forged.

Without the token, CI still **validates** every changed port (a failed build/test fails the
merge request); it just cannot push the flip. A maintainer can then run
`python3 scripts/ci/record_validation.py <name>` and commit the result.

## Rollout note (existing corpus)

Ports committed **before** this gate carry `status: ported` with **no** `validation` block, so the
corpus gate will now flag them until each is re-validated (which writes a fresh block). Migrate by
either:

- running the CI gate / `record_validation.py` on each port that genuinely rebuilds+passes, or
- setting `status: wip` on ports pending remediation (the FB-E backlog).

This is expected: the gate is surfacing that pre-gate `ported` claims were never validated the way
the port actually ships.
