---
phase: "Phase 0 (Setup)"
status: "in-progress"
build_status: "not-started"
test_status: "not-started"
pinned_ref: "{PINNED_SHA}"
version: "{UPSTREAM_VERSION}"
upstream_repo: "{UPSTREAM_REPO}"
guide_version: "{GUIDE_VERSION}"
difficulty: "medium"
cross_compile: false
last_agent: "supervisor"
build_fixer_dispatches: 0
test_fixer_dispatches: 0
finalizer_dispatches: 0
---
<!--
  This YAML header is the machine-read state bus. It is validated against
  projects/schema/port-notes.schema.json at write time (hook), at finalize, and in CI.
  Enums are hyphenated: status {not-started,in-progress,blocked,completed,failed};
  build_status/test_status {not-started,in-progress,success,failed[,skipped]}.
  `pinned_ref` is the fully-resolved 40-char SHA and MUST equal project.yaml upstream.ref.
  `version` is the human tag/branch (provenance only). `guide_version` is guide/VERSION at
  setup, copied to project.yaml. Prose below is for humans; agents and
  the supervisor read structured state from this header and from the *.json handoff files,
  never by parsing the prose.
-->

<!--
  Structured build/test results (authoritative, from verify-*.sh — not agent self-report) are
  added to the header by the supervisor as the port progresses, e.g.:
    build: { errors: 0, cheri_warnings: 0, binaries_verified: 1, purecap_verified: true }
    test:  { passing: 44, total: 44, faults: 0 }
  The finalizer copies test.{passing,total,faults} straight into project.yaml metrics.
-->


# {TARGET_NAME} CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: (filled by setup)
- **Pinned ref / version**: (filled by setup — the SHA cherilinux.patch applies to)
- **Build system**: (filled by scout)
- **Test suite**: (filled by scout)
- **Test framework**: (filled by scout)
- **Test runner command**: (filled by scout)
- **Binary path**: (filled by scout)
- **Dependencies**: (filled by scout)
- **Difficulty**: (filled by scout)
- **Existing CHERI patches**: (filled by scout)

## Dependency Assessment
<!-- Filled by scout -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|

## Recommended Configure Flags
<!-- Filled by scout -->

## Anti-Pattern Scan Results
<!-- Filled by scout — files likely to need CHERI changes -->
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: {specific anti-patterns or files for this dispatch}
Reference chapters to read: {list of specific guide/src chapter files}

## Architectural Decisions
<!-- Record every decision and why -->

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|

## Blockers / Open Questions
<!-- Updated at every phase -->

## Test Results
<!-- Updated by test-fixer -->
- Total tests:
- Passing:
- Failing:
- Failure categories:
- CHERI faults (must be 0):

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|

## Session Log
<!-- Append-only log of major events -->
