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
# docker-ready.sh — poll `docker info` until the Docker daemon answers.
#
# Used by the shared validation lib (scripts/lib/port-docker.sh) and CI so validation never races
# a cold daemon. Honors DOCKER_HOST from the environment, so it works against the host/CI daemon
# and against the dev container's DooD-mounted host socket alike.
#
# Usage: docker-ready.sh [timeout_seconds]
#   timeout_seconds  max seconds to wait (default: $DOCKER_READY_TIMEOUT, else 60)
#
# Exit: 0 once `docker info` succeeds; 1 on timeout (prints the daemon log tail if available).

set -euo pipefail

TIMEOUT="${1:-${DOCKER_READY_TIMEOUT:-60}}"
DAEMON_LOG="${DOCKER_READY_LOG:-/tmp/dockerd-rootless.log}"

echo "docker-ready: waiting up to ${TIMEOUT}s for docker (DOCKER_HOST=${DOCKER_HOST:-default})" >&2

waited=0
while [ "${waited}" -lt "${TIMEOUT}" ]; do
    if docker info >/dev/null 2>&1; then
        echo "docker-ready: daemon is up after ${waited}s" >&2
        exit 0
    fi
    sleep 1
    waited=$((waited + 1))
done

echo "docker-ready: ERROR — docker not ready after ${TIMEOUT}s" >&2
if [ -f "${DAEMON_LOG}" ]; then
    echo "----- tail ${DAEMON_LOG} -----" >&2
    tail -n 40 "${DAEMON_LOG}" >&2 || true
fi
exit 1
