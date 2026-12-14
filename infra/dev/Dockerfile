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

# cheri-pit dev image — what you run to PERFORM ports.
#
# FROM the cheri-linux base + Node.js + the agent CLI. The cheri-pit plugin is NOT baked in:
# you mount the repo at /workspace, the entrypoint exposes the repo's agent config (.agent/,
# .plugin/) under the names the agent runtime reads (scripts/link-runtime-dirs.sh), and the
# project settings auto-enable the plugin from its in-repo marketplace (after the project-trust
# prompt). This keeps the dev image independent of plugin versions.
#
# Project dependencies are NOT pre-baked — during an interactive port, run the relevant
# /opt/cheri-deps/build-*.sh script (inherited from cheri-linux) to install what the target needs.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

SHELL ["/bin/bash", "-c"]

# Node.js 20 + the agent CLI (the agent runtime).
RUN curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
    && apt-get install -y nodejs \
    && npm install -g @anthropic-ai/claude-code \
    && rm -rf /var/lib/apt/lists/*

# mdBook, to build/preview the porting guide locally.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path \
    && /root/.cargo/bin/cargo install mdbook --version "^0.4"
ENV PATH="/root/.cargo/bin:${PATH}"

# --- Docker CLI for the in-session validation fast-path (DooD) --------------------------------
# The dev container runs NO docker daemon of its own. For fast local Phase-7 feedback, compose
# bind-mounts the HOST rootless daemon's socket and sets DOCKER_HOST (see compose.yml and
# docs/cherilinux-docker-setup.md). That needs only the docker *client* here — no daemon,
# containerd, or rootless/fuse tooling, and none of the /dev/fuse + unconfined-seccomp/apparmor +
# cgroup:host concessions the old nested daemon required. The AUTHORITATIVE validation gate is CI
# (.github/workflows/validate-port.yml), not this convenience path.
#
# The distro path ($ID) and codename ($VERSION_CODENAME) come from /etc/os-release so the repo
# tracks the cheri-linux base: morello-sdk is Debian bullseye → download.docker.com/linux/debian
# bullseye (the ubuntu repo has no bullseye → 404).
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL "https://download.docker.com/linux/$(. /etc/os-release && echo "$ID")/gpg" -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$(. /etc/os-release && echo "$ID") $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
        > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y docker-ce-cli \
    && rm -rf /var/lib/apt/lists/*

# Links the mounted repo's agent config into place at container start, then execs CMD.
COPY entrypoint.sh /usr/local/bin/cheri-pit-entrypoint
RUN chmod +x /usr/local/bin/cheri-pit-entrypoint

WORKDIR /workspace
ENTRYPOINT ["/usr/local/bin/cheri-pit-entrypoint"]
CMD ["/bin/bash"]
