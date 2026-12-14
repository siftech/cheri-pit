# Rootless Docker Setup on CherILinux

Instructions for getting Docker running in rootless mode on a CherILinux (Morello) machine. Tested on a Morello CI host.

## Prerequisites

- A CherILinux machine with `sudo` access
- System packages up to date:
  ```bash
  sudo apt update && sudo apt upgrade
  ```

## Install

### 1. Install uidmap

Rootless Docker requires `uidmap` for user namespace mapping:

```bash
sudo apt install uidmap
```

### 2. Run the rootless Docker setup

The `--skip-iptables` flag is required because the CherILinux kernel does not have full netfilter support:

```bash
dockerd-rootless-setuptool.sh install --skip-iptables
```

### 3. Configure your shell environment

Add the following block to the end of your `~/.bashrc`:

```bash
# ROOTLESS DOCKER CONFIG
systemctl --user set-environment DOCKERD_ROOTLESS_ROOTLESSKIT_DISABLE_HOST_LOOPBACK=false
systemctl --user set-environment DOCKERD_ROOTLESS_ROOTLESSKIT_ALLOW_HOST_LOOPBACK=true
systemctl --user set-environment DOCKERD_ROOTLESS_ROOTLESSKIT_NET=slirp4netns
systemctl --user set-environment DOCKERD_ROOTLESS_ROOTLESSKIT_PORT_DRIVER=slirp4netns
export LOOPBACK=10.0.2.2
export PATH=/usr/bin:$PATH
export DOCKER_HOST=unix:///run/user/$(id -u)/docker.sock
```

Then reload:

```bash
source ~/.bashrc
```

### 4. Verify

```bash
docker run hello-world
```

## Configuration notes

### Why rootless mode?

Standard Docker requires root privileges and kernel features (cgroups v2, full netfilter, etc.) that may not be fully available on CherILinux. Rootless mode runs the Docker daemon as your user, sidestepping these issues.

### Why slirp4netns?

The default rootless networking stack (`rootlesskit`) expects kernel-level networking features that CherILinux may not support. `slirp4netns` provides userspace networking without those dependencies. Both the network driver and the port driver are set to `slirp4netns`.

### Why --skip-iptables?

CherILinux does not ship full netfilter/iptables support in the kernel. Without this flag, the rootless setup tool will fail.

### Host loopback access

`LOOPBACK=10.0.2.2` is the default slirp4netns gateway address. Containers can use this IP to reach services running on the host machine. The `DISABLE_HOST_LOOPBACK=false` and `ALLOW_HOST_LOOPBACK=true` settings enable this.

## Pulling Morello SDK images

The Morello SDK Docker images are hosted at the Morello project's container registry. To pull:

```bash
docker pull registry.morello-project.org/morello/morello-sdk/morello-sdk:latest
```

> **Note:** An older registry URL (`git.morello-project.org:5050`) may appear in some documentation but the `registry.morello-project.org` endpoint is the one that works.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `dockerd-rootless-setuptool.sh` not found | Check if rootless extras are installed: `sudo apt install docker-ce-rootless-extras` or `sudo apt install docker.io-rootless-extras` |
| `docker` commands hang or fail with socket errors | Verify `DOCKER_HOST` is set: `echo $DOCKER_HOST` should show `unix:///run/user/<uid>/docker.sock` |
| Container can't reach host services | Use `10.0.2.2` (the slirp4netns gateway) instead of `localhost` |
| `docker pull` fails from `git.morello-project.org:5050` | Use `registry.morello-project.org` instead |

## Validating a port: host/CI daemon + the dev container's DooD fast-path

Everything above sets up rootless docker **on the host**. Port validation — `docker build` of a
port's real `projects/<name>/Dockerfile` on the lean `cheri-linux` base, then `docker run … test.sh`
— runs on that **host daemon (or CI)**, not inside a daemon nested in the dev container. (An earlier
design nested a rootless daemon in `infra/dev`; it was retired — it needed `/dev/fuse` + nested user
namespaces and downgraded the dev container's own confinement, for no benefit over the host/CI path
that already works.)

### Authoritative gate: CI

The tamper-proof verdict that earns a port `status: ported` is CI:
the `validate-port` job in `.gitlab-ci.yml`, on a `morello` runner (purecap binaries need Morello
hardware). It `docker build`s each changed port's committed Dockerfile, runs its tests, and only
then is the status flipped (see [completion-gating.md](completion-gating.md)). The agent never
produces this verdict, so a misbehaving or prompt-injected agent cannot forge a pass. The
validator and batch runs (`scripts/test-all-ports.sh`) share one implementation,
`scripts/lib/port-docker.sh`, so the validator builds exactly what ships.

### Local fast-path: DooD (bind-mount the host socket)

For quick feedback while porting, the `dev` service bind-mounts the **host rootless daemon's socket**
into the container and points the docker CLI at it:

```yaml
volumes:
  - ${XDG_RUNTIME_DIR:-/run/user/1000}/docker.sock:/run/docker.sock
environment:
  - DOCKER_HOST=unix:///run/docker.sock
```

Set `XDG_RUNTIME_DIR` in the launching shell (rootless docker's per-user runtime dir, typically
`/run/user/$(id -u)`). The dev image ships only the docker **client** (`docker-ce-cli`) — no daemon,
no fuse/rootless tooling, and none of the `/dev/fuse` + unconfined-seccomp/apparmor + `cgroup:host`
concessions the retired nested daemon required.

### Security posture (why DooD is acceptable here, and its limits)

A docker socket is a **full escape to whatever user owns the daemon**. Because the host daemon is
**rootless**, that is the unprivileged docker user — **not** host root. The accepted model:

- **Agent trusted; upstream `build.sh`/`test.sh` untrusted.** The untrusted scripts run *inside* the
  child containers a `docker build`/`docker run` spawns; those children never see the mounted
  socket. Only the agent (the orchestrator) can reach it.
- **Single-tenant Morello box** — compromising the docker user there has limited blast radius.
- **Hardening:** validation builds use `--no-cache` + unique per-run image tags (a poisoned cache
  can't carry over); never forward this socket into a child build/test container; prefer a throwaway
  docker context for validation.

**Never** use `privileged: true`, and never mount the **rootful** `/var/run/docker.sock` (that *is*
host root). Because the authoritative verdict lives in CI, the socket the agent holds is a
convenience, not the thing that decides `ported`.
