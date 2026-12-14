#!/usr/bin/env bash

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

# Print, one per line, the names of port directories under projects/ that a pipeline
# should validate on the Morello runner. Kept out of .gitlab-ci.yml so it can be tested
# off-hardware (see the range tests in the CI-porting notes). Two modes:
#
#   1. EXPLICIT LIST  — $VALIDATE_PROJECTS (comma- or space-separated). Used for a
#      web/API manual trigger, where there is no diff to derive a set from. Fails LOUDLY
#      (non-zero) on an empty list or a name with no projects/<name>/ — never falls back
#      to a default. This is the anti-pattern the old draft had (it always validated the
#      hardcoded "dtc"); a silent default reports readiness for ports it never built.
#      The reserved value "all" expands to every projects/<name>/ with a project.yaml
#      (except EXAMPLE and schema) — the escape hatch after an infra/ change. An explicit
#      list ALWAYS wins: the infra/ guard in mode 2 does not apply when one is given.
#
#   2. CHANGE DETECTION — diff the projects/ tree between a base and head SHA taken from
#      GitLab predefined variables (CI_MERGE_REQUEST_DIFF_BASE_SHA on MR pipelines;
#      CI_COMMIT_BEFORE_SHA..CI_COMMIT_SHA on branch pipelines). A project is emitted iff a
#      RECIPE file under projects/<name>/ changed — a changed path whose name does NOT end in
#      `.md` — AND the port still exists at head. A docs-only change (only *.md, e.g.
#      port-notes.md / PATCHES.md) selects NOTHING: no port Dockerfile/build.sh/test.sh
#      copies or reads a `.md`, so a notes edit cannot change any build or test result and
#      must not trigger a Morello rebuild. A DELETED port is never emitted (nothing to build).
#      A project.yaml change is a recipe change EXCEPT when its ONLY differences are the
#      `status` and `validation` keys — what a wip->ported flip (record_validation.py) writes.
#      A status-only flip does NOT select the port (scripts/ci/recipe_changed.py decides), so a
#      CI flip commit does not re-trigger validation. Nor does a change to the provenance keys
#      `guide_version` / `model_versions` / `ported_with`, which no recipe file reads. Any other
#      project.yaml field (upstream.ref, deps, cross_compile, metrics, ...) still selects it.
#
# EXAMPLE (the template) and schema (the JSON schema dir) are never ports and never emitted.
#
# Exit codes:
#   0  ok. In change-detection mode the list MAY be empty (print nothing) — the caller
#      must treat "empty" as "nothing to validate", not as success for any port.
#   2  explicit list was set but empty / whitespace-only.
#   3  explicit list named EXAMPLE/schema or a project with no projects/<name>/ dir.
#   4  change-detection range is undeterminable (no MR base, and CI_COMMIT_BEFORE_SHA is
#      unset or the all-zero SHA of a brand-new branch's first push). The caller must fail
#      loudly and ask for an explicit VALIDATE_PROJECTS rather than guess.
#   5  change-detection range touches a NON-`.md` file under infra/ — a base-image change can
#      affect every port, so validating only the changed projects/<name>/ would silently
#      under-validate. The caller must fail loudly; rerun with an explicit VALIDATE_PROJECTS (or
#      "all"). A docs-only infra/ change (only `*.md`, e.g. infra/README.md) does NOT trip this.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

ALL_ZERO="0000000000000000000000000000000000000000"

# --- Mode 1: explicit list -------------------------------------------------
if [ -n "${VALIDATE_PROJECTS:-}" ]; then
    # Reserved value "all": every port with a project.yaml, except EXAMPLE and schema.
    if [ "$VALIDATE_PROJECTS" = "all" ]; then
        for d in projects/*/project.yaml; do
            n="$(basename "$(dirname "$d")")"
            case "$n" in
                EXAMPLE|schema) continue ;;
            esac
            printf '%s\n' "$n"
        done | sort -u
        exit 0
    fi
    # Split on commas and any whitespace.
    read -r -a names <<< "$(printf '%s' "$VALIDATE_PROJECTS" | tr ',' ' ')"
    if [ "${#names[@]}" -eq 0 ]; then
        echo "ERROR: VALIDATE_PROJECTS is set but empty — refusing to guess a default." >&2
        exit 2
    fi
    missing=()
    for n in "${names[@]}"; do
        if [ "$n" = "EXAMPLE" ] || [ "$n" = "schema" ]; then
            echo "ERROR: '$n' is not a validatable port." >&2
            exit 3
        fi
        if [ ! -f "projects/$n/project.yaml" ]; then
            missing+=("$n")
        fi
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "ERROR: no such port(s): ${missing[*]}" >&2
        exit 3
    fi
    printf '%s\n' "${names[@]}"
    exit 0
fi

# --- Mode 2: change detection ---------------------------------------------
head="${CI_COMMIT_SHA:-HEAD}"
base=""
if [ -n "${CI_MERGE_REQUEST_DIFF_BASE_SHA:-}" ]; then
    base="$CI_MERGE_REQUEST_DIFF_BASE_SHA"
elif [ -n "${CI_COMMIT_BEFORE_SHA:-}" ] && [ "${CI_COMMIT_BEFORE_SHA}" != "$ALL_ZERO" ]; then
    base="$CI_COMMIT_BEFORE_SHA"
fi

if [ -z "$base" ]; then
    echo "ERROR: cannot determine a diff base — no CI_MERGE_REQUEST_DIFF_BASE_SHA, and" \
         "CI_COMMIT_BEFORE_SHA is unset or all-zero (a new branch's first push). Trigger" \
         "with an explicit VALIDATE_PROJECTS to validate specific ports." >&2
    exit 4
fi

# An infra/ change can rebuild the base image every port is FROM, so validating only the
# ports whose projects/<name>/ changed would silently under-validate. Refuse the diff-derived
# set entirely (exit 5) — including when the range ALSO touches projects/ — and make the
# caller pick ports explicitly. An explicit VALIDATE_PROJECTS never reaches here (mode 1
# returns above), so it always wins over this guard.
#
# Documentation-only edits under infra/ do NOT trip the guard: drop paths whose name ends in
# `.md` (e.g. infra/README.md) with the SAME `/\.md$/d` rule the per-port detection below uses.
# No infra Dockerfile or build script COPYs or reads a `.md`, so a notes edit cannot change the
# base image or any build. Only `.md` basenames are dropped: a Dockerfile, a `.sh`, a `.pin`, or
# any other non-`.md` infra/ file is kept and still trips the guard — including a `.md` committed
# ALONGSIDE such a file, because that non-`.md` path survives the filter.
infra_changed="$(git diff --name-only "$base" "$head" -- infra/ | sed '/\.md$/d')"
if [ -n "$infra_changed" ]; then
    {
        echo "ERROR: infra/ changed in this range — the base image every port builds on may be"
        echo "affected, so validating only the ports whose projects/<name>/ changed would"
        echo "under-validate. Changed infra/ paths:"
        while IFS= read -r ip; do
            echo "  $ip"
        done <<< "$infra_changed"
        echo "Re-run validate-port with an explicit VALIDATE_PROJECTS naming the ports to check,"
        echo "or VALIDATE_PROJECTS=all to check every port (mind the job timeout — the project/runner"
        echo "setting, observed as 86400s/24h on the Morello CI host on 2026-10-12)."
    } >&2
    exit 5
fi

# Candidate ports: any port with a changed NON-.md file in the range (docs-only .md edits
# select nothing; see the header). Computed into a variable so an EMPTY set is a clean success
# (exit 0, no output) — the "nothing to validate" outcome — never confused with the
# undeterminable-range failure (exit 4 above). The sed drops `.md` paths (`/\.md$/d`) then
# extracts the port name; sed exits 0 even when nothing matches, so `set -o pipefail` does not
# abort on a docs-only range (a no-match grep, which exits 1, would).
candidates="$(git diff --name-only "$base" "$head" -- projects/ \
    | sed -nE '/\.md$/d; s#^projects/([^/]+)/.*#\1#p' \
    | sort -u)"

[ -n "$candidates" ] || exit 0

while IFS= read -r n; do
    [ -n "$n" ] || continue
    case "$n" in
        EXAMPLE|schema) continue ;;          # template + schema dir, never ports
    esac
    # A DELETED port drops out — nothing to build (nor to flip).
    git cat-file -e "$head:projects/$n/project.yaml" 2>/dev/null || continue

    # The port's changed NON-.md files in this range...
    nonmd="$(git diff --name-only "$base" "$head" -- "projects/$n/" | sed '/\.md$/d')"
    # ...with project.yaml removed: a changed recipe file OTHER than project.yaml always selects.
    other="$(printf '%s\n' "$nonmd" | sed -e "\#^projects/$n/project\.yaml\$#d" -e '/^$/d')"
    if [ -n "$other" ]; then
        printf '%s\n' "$n"
        continue
    fi

    # The ONLY changed non-.md file is project.yaml. Select it ONLY if project.yaml differs in
    # something other than `status`/`validation` (flip) or `guide_version`/`model_versions`/
    # `ported_with` (provenance) — this is what keeps a wip->ported FLIP commit or a provenance
    # backfill from re-triggering validation. A project.yaml that did not exist at base (a
    # brand-new port) is a recipe change.
    if ! git cat-file -e "$base:projects/$n/project.yaml" 2>/dev/null; then
        printf '%s\n' "$n"
        continue
    fi
    if python3 "$ROOT/scripts/ci/recipe_changed.py" \
            <(git show "$base:projects/$n/project.yaml") \
            <(git show "$head:projects/$n/project.yaml"); then
        printf '%s\n' "$n"
    fi
done <<< "$candidates"
exit 0
