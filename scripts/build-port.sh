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
# build-port.sh — reproduce one committed port: build the base if absent, build the port's
# Dockerfile, then run its test.sh in the built image.
#
# A thin front end over scripts/lib/port-docker.sh, so it runs the same commands as the batch
# tester and the validator. PD_* variables from that library are honored (e.g. PD_DRY_RUN=true
# prints the commands without running them).
#
# Usage:
#   scripts/build-port.sh <name> [--no-test] [--rebuild-base]
#
# Exit: 0 = built (and tests passed, if run), 1 = build or test failed, 2 = usage error.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/port-docker.sh
source "$ROOT/scripts/lib/port-docker.sh"

usage() {
    echo "Usage: $(basename "$0") <name> [--no-test] [--rebuild-base]" >&2
    exit 2
}

NAME=""
RUN_TESTS=true
REBUILD=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-test)      RUN_TESTS=false ;;
        --rebuild-base) REBUILD=(--rebuild) ;;
        -h|--help)      usage ;;
        -*)             echo "ERROR: unknown option: $1" >&2; usage ;;
        *)              [[ -z "$NAME" ]] || usage; NAME="$1" ;;
    esac
    shift
done
[[ -n "$NAME" ]] || usage

if [[ ! -f "$PD_PROJECTS_DIR/$NAME/Dockerfile" ]]; then
    echo "ERROR: no port named '$NAME' (expected $PD_PROJECTS_DIR/$NAME/Dockerfile)" >&2
    exit 2
fi

TAG="$(pd_image_tag "$NAME")"

[[ "$PD_DRY_RUN" == true ]] || pd_require_docker
pd_ensure_base "${REBUILD[@]+"${REBUILD[@]}"}"

if ! pd_build_port "$NAME" "$TAG"; then
    echo "FAILED: $NAME did not build" >&2
    exit 1
fi
echo "BUILT: $NAME -> image $TAG"

if [[ "$RUN_TESTS" != true ]]; then
    exit 0
fi
if [[ ! -f "$PD_PROJECTS_DIR/$NAME/test.sh" ]]; then
    echo "NO TESTS: $NAME ships no test.sh"
    exit 0
fi
if pd_test_runs_in_build "$NAME"; then
    echo "TESTED: $NAME runs its tests during the build"
    exit 0
fi

if pd_test_port "$NAME" "$TAG"; then
    echo "PASSED: $NAME"
else
    echo "FAILED: $NAME tests failed (running test.sh requires Morello hardware)" >&2
    exit 1
fi
