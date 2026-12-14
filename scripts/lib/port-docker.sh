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
# port-docker.sh — the single source of the CHERI-port build/test commands.
#
# `docker build` of a port's committed projects/<name>/Dockerfile on the lean cheri-linux base,
# then `docker run … test.sh`. Sourced by these paths so they cannot drift:
#   - scripts/build-port.sh  (reproduce one port)
#   - scripts/test-all-ports.sh  (batch tester)
#   - the cheri-validator agent  (local fast-path, via the dev container's DooD socket)
#
# Host-daemon targeted: it makes no assumption about a nested daemon and honors DOCKER_HOST from
# the environment, so it works against the host rootless daemon, a CI runner's daemon, and the dev
# container's bind-mounted host socket identically.
#
# Config (override before sourcing, or export in the caller; all have sensible defaults):
#   PD_BASE_IMAGE    base image tag                (default: cheri-linux:latest)
#   PD_INFRA_DIR     dir holding base/Dockerfile   (default: <repo>/infra)
#   PD_PROJECTS_DIR  dir holding <name>/           (default: <repo>/projects)
#   PD_IMAGE_PREFIX  prefix for per-port image tag (default: cheri-port)
#   PD_NO_CACHE      --no-cache on per-port builds  (default: true — authoritative/deterministic;
#                    set false for fast local iteration). Never applied to the base build.
#   PD_BASE_PIN      path to a base digest pin file (default: <repo>/scripts/cheri-linux-base.pin)
#   PD_DRY_RUN       print commands, do not run     (default: false)
#   PD_REBUILD_BASE  force base rebuild             (default: false)

# Idempotent source guard (if-form is unambiguously safe under `set -e`).
if [[ -n "${_PORT_DOCKER_SH:-}" ]]; then return 0; fi
_PORT_DOCKER_SH=1

_PD_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_PD_ROOT="$(cd "$_PD_LIB_DIR/../.." && pwd)"

PD_BASE_IMAGE="${PD_BASE_IMAGE:-cheri-linux:latest}"
PD_ROOT_DIR="${PD_ROOT_DIR:-$_PD_ROOT}"
PD_INFRA_DIR="${PD_INFRA_DIR:-$_PD_ROOT/infra}"
PD_PROJECTS_DIR="${PD_PROJECTS_DIR:-$_PD_ROOT/projects}"
PD_IMAGE_PREFIX="${PD_IMAGE_PREFIX:-cheri-port}"
PD_NO_CACHE="${PD_NO_CACHE:-true}"
PD_BASE_PIN="${PD_BASE_PIN:-$_PD_ROOT/scripts/cheri-linux-base.pin}"
PD_DRY_RUN="${PD_DRY_RUN:-false}"
PD_REBUILD_BASE="${PD_REBUILD_BASE:-false}"

# Default per-port image tag for a project.
pd_image_tag() { echo "${PD_IMAGE_PREFIX}-$1"; }

# Ensure the Docker daemon is reachable. Waits out a cold daemon via docker-ready.sh (honors
# DOCKER_HOST, bounded timeout) when present, then hard-fails if `docker info` still can't answer.
pd_require_docker() {
    local ready="$_PD_ROOT/scripts/docker-ready.sh"
    if [[ -x "$ready" ]]; then
        "$ready" >/dev/null 2>&1 || true
    fi
    if ! docker info >/dev/null 2>&1; then
        echo "ERROR: Docker is not reachable (DOCKER_HOST=${DOCKER_HOST:-default}). Start Docker and try again." >&2
        return 1
    fi
}

# Provision the lean cheri-linux base. Determinism (FB-F): if a digest pin is set, pull that exact
# published image and tag it to the working ref (no silent drift); otherwise build-iff-absent from
# infra/base. `--rebuild` / PD_REBUILD_BASE always rebuilds from source (ignoring the pin).
# Context is the REPO ROOT (not infra/) so the base can bake library recipes from projects/ (FB-D);
# a root .dockerignore keeps it lean. --network=host, as in CI and compose.yml: on the rootless
# (--iptables=false) Morello hosts, RUN steps need host networking for DNS/egress (the
# toolchain-1.9 stage runs apt-get and git clone).
pd_ensure_base() {
    local rebuild="$PD_REBUILD_BASE"
    [[ "${1:-}" == "--rebuild" ]] && rebuild=true

    # Digest pin: first non-comment, non-blank line of the pin file (e.g.
    # ghcr.io/siftech/cheri-linux@sha256:...). Empty/absent = build locally. The `|| true` keeps a
    # no-match grep (all-comment pin file) from aborting under `set -e`/`pipefail`.
    local pin=""
    if [[ -f "$PD_BASE_PIN" ]]; then
        pin="$(grep -vE '^[[:space:]]*(#|$)' "$PD_BASE_PIN" 2>/dev/null | head -1 | tr -d '[:space:]' || true)"
    fi

    if [[ "$rebuild" != true && -n "$pin" ]]; then
        if [[ "$PD_DRY_RUN" == true ]]; then
            echo "[DRY RUN] docker pull $pin && docker tag $pin $PD_BASE_IMAGE   (pinned base)"
            return 0
        fi
        echo "Using pinned base $pin"
        docker pull "$pin"
        docker tag "$pin" "$PD_BASE_IMAGE"
        return 0
    fi

    if [[ "$PD_DRY_RUN" == true ]]; then
        echo "[DRY RUN] docker build --network=host -t $PD_BASE_IMAGE -f $PD_INFRA_DIR/base/Dockerfile $PD_ROOT_DIR"
        return 0
    fi
    if [[ "$rebuild" == true ]] || ! docker image inspect "$PD_BASE_IMAGE" >/dev/null 2>&1; then
        echo "Building base image $PD_BASE_IMAGE ..."
        docker build --network=host -t "$PD_BASE_IMAGE" -f "$PD_INFRA_DIR/base/Dockerfile" "$PD_ROOT_DIR"
    else
        echo "Base image $PD_BASE_IMAGE exists (use --rebuild / PD_REBUILD_BASE=true to force)."
    fi
}

# A port's Dockerfile parameterizes the base via `ARG CHERI_LINUX_IMAGE`?
pd_uses_build_arg() {
    grep -q 'ARG CHERI_LINUX_IMAGE' "$PD_PROJECTS_DIR/$1/Dockerfile"
}

# A port runs its tests inside the build (RUN … test.sh) rather than at `docker run` time?
pd_test_runs_in_build() {
    grep -qE 'RUN\s+.*test\.sh' "$PD_PROJECTS_DIR/$1/Dockerfile"
}

# Build a port image. Args: <project> [image_tag] [log_file]
# Per-port builds use --network=host (the Morello kernel lacks full netfilter; every
# projects/*/Dockerfile assumes host-net egress for clone/deps). Returns the build exit code.
pd_build_port() {
    local project="$1"
    local image_tag="${2:-$(pd_image_tag "$project")}"
    local log_file="${3:-}"
    local build_args=()

    if pd_uses_build_arg "$project"; then
        build_args+=(--build-arg "CHERI_LINUX_IMAGE=$PD_BASE_IMAGE")
    fi
    [[ "$PD_NO_CACHE" == true ]] && build_args+=(--no-cache)

    if [[ "$PD_DRY_RUN" == true ]]; then
        echo "[DRY RUN] docker build ${build_args[*]+"${build_args[*]}"} --network=host -t $image_tag $PD_PROJECTS_DIR/$project/"
        return 0
    fi

    if [[ -n "$log_file" ]]; then
        docker build "${build_args[@]+"${build_args[@]}"}" \
            --network=host \
            -t "$image_tag" \
            "$PD_PROJECTS_DIR/$project/" 2>&1 | tee "$log_file"
        return "${PIPESTATUS[0]}"
    fi
    docker build "${build_args[@]+"${build_args[@]}"}" \
        --network=host \
        -t "$image_tag" \
        "$PD_PROJECTS_DIR/$project/"
}

# Run a port's tests. Args: <project> [image_tag] [log_file]
pd_test_port() {
    local project="$1"
    local image_tag="${2:-$(pd_image_tag "$project")}"
    local log_file="${3:-}"

    if [[ "$PD_DRY_RUN" == true ]]; then
        echo "[DRY RUN] docker run --rm --network=host $image_tag bash /tmp/test.sh"
        return 0
    fi

    if [[ -n "$log_file" ]]; then
        docker run --rm --network=host "$image_tag" bash /tmp/test.sh 2>&1 | tee "$log_file"
        return "${PIPESTATUS[0]}"
    fi
    docker run --rm --network=host "$image_tag" bash /tmp/test.sh
}

# Best-effort image removal. Args: <project> [image_tag]
pd_cleanup_image() {
    local project="$1"
    local image_tag="${2:-$(pd_image_tag "$project")}"
    if [[ "$PD_DRY_RUN" == true ]]; then
        echo "[DRY RUN] docker image rm $image_tag"
        return 0
    fi
    docker image rm "$image_tag" >/dev/null 2>&1 || true
}
