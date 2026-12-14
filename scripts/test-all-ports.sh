#!/bin/bash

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

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECTS_DIR="$ROOT/projects"
INFRA_DIR="$ROOT/infra"
BASE_IMAGE="cheri-linux:latest"
IMAGE_PREFIX="cheri-test"
TIMESTAMP="$(date +%Y%m%dT%H%M%S)"
RESULTS_DIR="$ROOT/test-results/$TIMESTAMP"

# Shared build/test commands — the single source of truth also used by the CI gate and the
# validator agent (see scripts/lib/port-docker.sh). PD_* config is set from this script's globals
# in main(), after arg parsing.
source "$ROOT/scripts/lib/port-docker.sh"

DRY_RUN=false
BUILD_ONLY=false
KEEP_IMAGES=false
REBUILD_BASE=false
NO_CACHE=true          # authoritative/deterministic per-port builds by default (FB-F); --cache to opt out
PARALLEL=1
FILTER_PROJECTS=()

usage() {
    cat <<'USAGE'
Usage: scripts/test-all-ports.sh [OPTIONS] [PROJECT ...]

Build and test every committed CHERI purecap port end-to-end.

Options:
  --rebuild-base    Force rebuild of the cheri-linux base image (ignores the digest pin)
  --cache           Use the Docker build cache for port builds (fast local iteration; NOT
                    authoritative — the default is --no-cache for deterministic results)
  --dry-run         Print what would be done without executing
  --build-only      Build only; skip docker run test.sh
  --keep-images     Do not remove Docker images after testing
  --parallel N      Run up to N ports concurrently (default: 1)
  -h, --help        Show this help

If one or more PROJECT names are given, only those are tested.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild-base) REBUILD_BASE=true; shift ;;
        --cache)        NO_CACHE=false; shift ;;
        --dry-run)      DRY_RUN=true; shift ;;
        --build-only)   BUILD_ONLY=true; shift ;;
        --keep-images)  KEEP_IMAGES=true; shift ;;
        --parallel)     PARALLEL="${2:?--parallel requires a number}"; shift 2 ;;
        -h|--help)      usage; exit 0 ;;
        -*)             echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
        *)              FILTER_PROJECTS+=("$1"); shift ;;
    esac
done

check_python_yaml() {
    if ! python3 -c "import yaml" 2>/dev/null; then
        echo "ERROR: python3 PyYAML is required (pip3 install pyyaml)." >&2
        exit 1
    fi
}

read_yaml_field() {
    local yaml_file="$1"
    local field="$2"
    python3 -c "
import yaml, sys
d = yaml.safe_load(open('$yaml_file'))
v = d.get('$field')
if v is not None:
    print(v)
else:
    sys.exit(1)
" 2>/dev/null
}

read_status() {
    local project="$1"
    local yaml_file="$PROJECTS_DIR/$project/project.yaml"
    local status
    status=$(read_yaml_field "$yaml_file" "status") && { echo "$status"; return; }
    # Fallback for non-standard schemas (e.g. cfs): if build/test keys exist, treat as ported
    python3 -c "
import yaml, sys
d = yaml.safe_load(open('$yaml_file'))
if 'build' in d and 'test' in d:
    print('ported')
else:
    print('unknown')
" 2>/dev/null || echo "error"
}

read_cross_compile() {
    local project="$1"
    local yaml_file="$PROJECTS_DIR/$project/project.yaml"
    local cc
    cc=$(read_yaml_field "$yaml_file" "cross_compile") && { echo "$cc"; return; }
    # Fallback: check build.type for "cross-compile"
    python3 -c "
import yaml, sys
d = yaml.safe_load(open('$yaml_file'))
bt = d.get('build', {}).get('type', '')
print('True' if 'cross-compile' in bt else 'False')
" 2>/dev/null || echo "error"
}

discover_projects() {
    local projects=()
    for dir in "$PROJECTS_DIR"/*/; do
        local name
        name="$(basename "$dir")"
        [[ "$name" == "EXAMPLE" || "$name" == "schema" ]] && continue
        [[ -f "$dir/project.yaml" ]] || continue
        [[ -f "$dir/Dockerfile" ]] || continue

        local status
        status=$(read_status "$name")
        if [[ "$status" != "ported" ]]; then
            echo "  skip: $name (status=$status)" >&2
            continue
        fi
        projects+=("$name")
    done

    if [[ ${#FILTER_PROJECTS[@]} -gt 0 ]]; then
        local filtered=()
        for want in "${FILTER_PROJECTS[@]}"; do
            local found=false
            for have in "${projects[@]}"; do
                if [[ "$want" == "$have" ]]; then
                    filtered+=("$want")
                    found=true
                    break
                fi
            done
            if [[ "$found" == false ]]; then
                echo "  warn: requested project '$want' not found or not ported" >&2
            fi
        done
        projects=("${filtered[@]}")
    fi

    printf '%s\n' "${projects[@]}"
}

run_port() {
    local project="$1"
    local status_file="$RESULTS_DIR/${project}.status"
    local start_time
    start_time=$(date +%s)

    # Unreadable metadata fails the port. Treating it as cross-compile would skip the tests and
    # report a pass.
    local cross_compile
    cross_compile="$(read_cross_compile "$project")"
    if [[ "$cross_compile" == "error" ]]; then
        echo "METADATA_FAIL" > "$status_file"
        echo "  FAILED (cannot read cross_compile from project.yaml)"
        return 1
    fi

    # Build
    echo "  Building..."
    if ! pd_build_port "$project" "" "$RESULTS_DIR/${project}-build.log"; then
        echo "BUILD_FAIL" > "$status_file"
        local elapsed=$(( $(date +%s) - start_time ))
        echo "  FAILED (build, ${elapsed}s)"
        return 1
    fi
    local build_elapsed=$(( $(date +%s) - start_time ))
    echo "  Build OK (${build_elapsed}s)"

    # Test
    local test_result="PASS"
    if [[ "$BUILD_ONLY" == true ]]; then
        test_result="PASS (skipped test: --build-only)"
    elif [[ "$cross_compile" == "True" ]]; then
        test_result="PASS (skipped test: cross-compile)"
    elif pd_test_runs_in_build "$project"; then
        test_result="PASS (tests ran in build)"
    else
        echo "  Testing..."
        if ! pd_test_port "$project" "" "$RESULTS_DIR/${project}-test.log"; then
            echo "TEST_FAIL" > "$status_file"
            local elapsed=$(( $(date +%s) - start_time ))
            echo "  FAILED (test, ${elapsed}s)"
            [[ "$KEEP_IMAGES" == true ]] || pd_cleanup_image "$project"
            return 1
        fi
        local test_elapsed=$(( $(date +%s) - build_elapsed - start_time ))
        echo "  Test OK (${test_elapsed}s)"
    fi

    echo "$test_result" > "$status_file"

    if [[ "$KEEP_IMAGES" != true ]]; then
        pd_cleanup_image "$project"
    fi

    local elapsed=$(( $(date +%s) - start_time ))
    echo "  Done (${elapsed}s total)"
    return 0
}

print_summary() {
    local total=0 passed=0 skipped=0 failed=0
    local lines=()

    for status_file in "$RESULTS_DIR"/*.status; do
        [[ -f "$status_file" ]] || continue
        local project
        project="$(basename "$status_file" .status)"
        local result
        result="$(cat "$status_file")"
        total=$((total + 1))

        case "$result" in
            PASS*)       passed=$((passed + 1)) ;;
            BUILD_FAIL)  failed=$((failed + 1)) ;;
            TEST_FAIL)   failed=$((failed + 1)) ;;
            METADATA_FAIL) failed=$((failed + 1)) ;;
            DRY_RUN)     skipped=$((skipped + 1)) ;;
            *)           failed=$((failed + 1)) ;;
        esac

        lines+=("$(printf "  %-22s %s" "$project" "$result")")
    done

    local summary
    summary="$(cat <<EOF
====================================================
  cheri-pit port test results  $TIMESTAMP
====================================================
  PROJECT                RESULT
  -------------------    ----------------------------
$(printf '%s\n' "${lines[@]}")
----------------------------------------------------
  Total: $total  Passed: $passed  Skipped: $skipped  Failed: $failed
  Build cache: $([[ "$NO_CACHE" == true ]] && echo "disabled (--no-cache)" || echo "ENABLED (--cache) — not authoritative")
====================================================
EOF
)"

    echo ""
    echo "$summary"
    echo "$summary" > "$RESULTS_DIR/summary.txt"
    echo ""
    echo "Logs: $RESULTS_DIR/"
}

main() {
    # Feed this script's globals into the shared lib (scripts/lib/port-docker.sh).
    PD_BASE_IMAGE="$BASE_IMAGE"
    PD_ROOT_DIR="$ROOT"
    PD_INFRA_DIR="$INFRA_DIR"
    PD_PROJECTS_DIR="$PROJECTS_DIR"
    PD_IMAGE_PREFIX="$IMAGE_PREFIX"
    PD_NO_CACHE="$NO_CACHE"
    PD_DRY_RUN="$DRY_RUN"
    PD_REBUILD_BASE="$REBUILD_BASE"

    check_python_yaml
    if [[ "$DRY_RUN" != true ]]; then
        pd_require_docker
    fi
    mkdir -p "$RESULTS_DIR"
    pd_ensure_base

    echo ""
    echo "Discovering ports..."
    mapfile -t projects < <(discover_projects)

    if [[ ${#projects[@]} -eq 0 ]]; then
        echo "No projects to test."
        exit 0
    fi

    echo "Testing ${#projects[@]} port(s)..."
    echo "Results: $RESULTS_DIR/"
    if [[ "$NO_CACHE" == true ]]; then
        echo "Build cache: DISABLED (--no-cache) — authoritative, deterministic run"
    else
        echo "Build cache: ENABLED (--cache) — WARNING: cached layers may mask fresh-clone/dep issues; not authoritative"
    fi
    echo ""

    if [[ "$DRY_RUN" == true ]]; then
        for project in "${projects[@]}"; do
            echo "=== [$project] ==="
            if run_port "$project"; then
                echo "DRY_RUN" > "$RESULTS_DIR/${project}.status"
            fi
        done
    elif [[ "$PARALLEL" -le 1 ]]; then
        local i=0
        for project in "${projects[@]}"; do
            i=$((i + 1))
            echo "=== [$project] ($i/${#projects[@]}) ==="
            run_port "$project" || true
        done
    else
        local running=0
        local pids=()
        local pid_project=()
        for project in "${projects[@]}"; do
            echo "=== [$project] (parallel) ==="
            run_port "$project" &
            pids+=($!)
            pid_project+=("$project")
            running=$((running + 1))
            if [[ "$running" -ge "$PARALLEL" ]]; then
                wait -n 2>/dev/null || true
                running=$((running - 1))
            fi
        done
        wait
    fi

    print_summary

    if grep -qlE 'BUILD_FAIL|TEST_FAIL|METADATA_FAIL' "$RESULTS_DIR"/*.status 2>/dev/null; then
        exit 1
    fi
}

main "$@"
