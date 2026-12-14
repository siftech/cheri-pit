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

# cheri-linux — CHERI purecap build base image.
#
# The Morello SDK toolchains (LLVM + musl purecap sysroot, and the GNU Morello toolchain) +
# the core C/C++ build tools needed to compile purecap software. This image carries NO
# project-specific dependencies and NO agent tooling (no Node, no agent CLI) — every
# projects/<name>/Dockerfile builds FROM this and adds only what it needs (via infra/deps
# scripts). Keeping the base lean is what stops the "shared Dockerfile churn" of the old
# monolithic image.
#
# The upstream Morello SDK image is built on Debian bullseye (EOL). Rather than inherit its
# userland, we copy the SDK tree (/morello) out of it onto a supported Debian release.
# The SDK's glibc-linked host tools were built against bullseye; the ldd audit below fails
# the build if any of them can't resolve a shared library on this base (one known,
# pre-existing exception; see the audit below).
#
# Build with host networking (rootless daemon, --iptables=false); compose.yml already does.
#
# NOTE: the build context is the REPO ROOT (compose sets `context: .`, dockerfile
# `infra/base/Dockerfile`) so the recipe-registry stage below can read `projects/`. A root
# `.dockerignore` keeps that context lean.
#
# Published as: ghcr.io/siftech/cheri-linux:<tag>
#
# TOOLCHAIN SELECTION (build arg MORELLO_TOOLCHAIN, default "1.9" as of T7)
#   docker build ... (no arg)                 -> LLVM 1.9 (clang-15, 1515185) + musl
#                                                morello-release-1.9.0 runtimes, rebuilt from the
#                                                SDK's OWN recipe on top of the pinned SDK image.
#                                                THIS IS THE DEFAULT. Only /morello/llvm and
#                                                /morello/musl are rebuilt; the GNU toolchain, gdb,
#                                                /morello/bin/morello_elf and headers are carried
#                                                from the SDK untouched (identical in both).
#   docker build ... --build-arg MORELLO_TOOLCHAIN=1.8
#                                             -> LLVM 1.8 (clang-14) + musl 1.8.1, the pinned SDK's
#                                                /morello as-is. The FALLBACK; byte-for-byte the
#                                                SDK image's /morello, unchanged by this file.
#   Verify any built image with `bash /opt/cheri-deps/toolchain-probe.sh` (copied in below).

# Pinned by digest (this is what :latest resolved to; the image is Debian 11 bullseye,
# created 2024-11-27).
# Upstream's ENTRYPOINT (/shell-env.sh) only chowns /home/morello/workspace and runs
# `tail -f /dev/null`; it sets no environment, so nothing is lost by not inheriting it.
ARG MORELLO_SDK_IMAGE=registry.morello-project.org/morello/morello-sdk/morello-sdk@sha256:6073aae6dfeb5178ba9e112d5fb8266443cbafaf32250f2b7a43b731015d9f7f
ARG DEBIAN_BASE=debian:trixie
# Which toolchain the final image gets (see the header). "1.9" (default, as of T7) = the rebuilt
# LLVM 1.9 + musl 1.9.0 runtimes; "1.8" = the SDK's /morello as-is (the fallback).
ARG MORELLO_TOOLCHAIN=1.9

FROM ${MORELLO_SDK_IMAGE} AS sdk

# --- recipe registry: bake previously-ported LIBRARY recipes -----------------------------------
# A port is a reusable library iff it ships an `install.sh` (the self-registration marker). Copy
# every such port's recipe into /opt/cheri-deps/recipes/ so `build-dep.sh <name>` can build+install
# it into the sysroot for dependent ports. A newly-ported library therefore becomes available with
# NO infra/ edit — just its projects/<name>/ recipe + a base rebuild. Applications (no install.sh)
# are skipped, keeping the base lean. Throwaway stage so unused port recipes never bloat the image.
# (Runs from the pinned SDK stage above; it only copies files, so any image with sh would do.)
FROM sdk AS recipes
COPY projects/ /all-projects/
RUN mkdir -p /recipes \
    && for d in /all-projects/*/; do \
         name="$(basename "$d")"; \
         case "$name" in EXAMPLE|schema) continue ;; esac; \
         if [ -f "$d/install.sh" ]; then cp -a "$d" "/recipes/$name"; fi; \
       done

# --- toolchain stages: MORELLO_TOOLCHAIN selects which /morello the final image COPYs ----------
# toolchain-1.8 (fallback): the pinned SDK's /morello as-is (LLVM 1.8 + musl 1.8.1). No-op stage,
# so `--build-arg MORELLO_TOOLCHAIN=1.8` reproduces the SDK's original /morello byte-for-byte.
FROM sdk AS toolchain-1.8

# toolchain-1.9 (DEFAULT as of T7): take the SDK's /morello, then rebuild ONLY /morello/llvm and
# /morello/musl at the 1.9 pins, by the SDK's OWN recipe (morello-sdk build-musl.sh: musl
# `./configure --enable-morello`, then musl `tools/build-morello.sh libruntimes`). The rest of
# /morello (gnu toolchain, gdb, bin/morello_elf, usr/ headers) is carried over from the SDK
# untouched. Every fetch is pinned by commit and verified.
#
# This stage runs on ${DEBIAN_BASE} (trixie), NOT `FROM sdk`: the SDK image is Debian 11 bullseye
# (EOL) whose apt is broken (the reason T1 moved the final image to trixie), so the recipe's
# build-time apt-get must run on trixie. /morello is brought in with `COPY --from=sdk`.
#
# /morello/musl is removed and rebuilt into an EMPTY prefix (as T4/T4b verified): installing over
# the SDK's 1.8 sysroot would leave stale clang-14 libc++ headers behind (e.g. __config_site-less
# include/c++/v1, __nullptr, __string, module.modulemap — dropped by libc++ 15). The musl sysroot
# ships NO kernel-uapi headers (verified T4b), so nothing needed is lost by the wipe.
#
# PROVENANCE: this recipe — trixie, empty sysroot, kernel headers pinned to a commit — was
# re-verified host-direct on Morello in T4b (reproducing T4's 1.9 probe exactly), and T4' then
# built this stage IN-IMAGE with `docker build`: the 1.9 image built, passed the final-stage ldd
# audit over the clang-15 host binaries, and reported clang 15.0.0 (1515185). This task (T7, no
# docker) only flips the default to 1.9; T7' rebuilds the default base on-branch before merge. A
# failure in this stage in-image would be a Docker packaging gap, not a recipe error (the recipe is
# verified).
FROM ${DEBIAN_BASE} AS toolchain-1.9
COPY --from=sdk /morello /morello
# Arm publishes each Morello LLVM 1.9 release per BUILD-HOST arch, as a branch of
# llvm-project-releases: morello/linux-aarch64-release-1.9 (aarch64 build host) and
# morello/linux-release-1.9 (x86-64 build host). Both carry the SAME clang 15 source commit
# (LLVM19_SOURCE_COMMIT below) and differ only in the host binaries' architecture; step (1) picks
# the one matching THIS build host (TARGETARCH, set by BuildKit) so the clang it installs and then
# executes can run here. Installing the aarch64 release on an amd64 host is the "cannot execute
# binary file: Exec format error" that this selection fixes. Both commits are the current heads of
# those branches, verifiable with `git ls-remote` (see infra/README.md).
ARG LLVM19_RELEASE_COMMIT=b549f1643e1e6aff35d8eda90cc4f6732043907c        # arm64 host: linux-aarch64-release-1.9
ARG LLVM19_RELEASE_COMMIT_AMD64=c1a5a1bae3a3e5c45c7edd40f479fa582ec5b8be  # amd64 host: linux-release-1.9
ARG LLVM19_SOURCE_COMMIT=1515185132d1cd510dac5225af0196ce6c9487d4
ARG MUSL19_COMMIT=64ae92a5460476c13c8b73919fdbc3a1f7bbaeb8
# Kernel UAPI headers for the libruntimes build. The SDK's build-musl.sh passes NO 6th arg to
# `build-morello.sh libruntimes`, so it defaults to the moving branch morello/master (unpinned).
# We pin it to the commit of morello-linux-headers tag morello-release-1.8.0 (the SDK's header
# release; no 1.9 headers exist) for reproducibility. build-morello.sh fetches the GitLab archive
# by this ref (a commit SHA works in the /-/archive/<ref>/ URL; verified T4b).
ARG MUSL_HEADERS_COMMIT=c8ec88646ec9c427f26bfc35e9b270caab31d359
ARG MORELLO_GIT=https://git.morello-project.org/morello
SHELL ["/bin/bash", "-euxo", "pipefail", "-c"]
# Build deps, one per recipe step (trixie apt): git = the three clones (steps 1-3);
# cmake + make = build-morello.sh libruntimes configure+build (step 5) and musl make (step 4);
# python3 (+ a `python` alias, which build-morello.sh's kernel-header fetch calls) and wget +
# ca-certificates = that kernel-header download (step 5). clang/lld/llvm-ar come from /morello.
RUN apt-get update && apt-get install -y --no-install-recommends \
        git cmake make python3 wget ca-certificates \
    && ln -sf /usr/bin/python3 /usr/local/bin/python \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /toolchain19
# (1) Prebuilt clang-15 (llvm-project-releases), pinned by commit, replaces /morello/llvm. The
#     release repo root IS the toolchain tree (not git-LFS). TARGETARCH (set by BuildKit) selects
#     the host-matching release commit: arm64 -> linux-aarch64-release-1.9, amd64 ->
#     linux-release-1.9. The clone/checkout/rev-parse/tar/clang-run below are byte-identical to the
#     pre-TARGETARCH recipe; only the commit chosen into $rel_commit differs, and for arm64 it is
#     exactly LLVM19_RELEASE_COMMIT (unchanged). The final `clang --version` executes the installed
#     clang, so the release MUST match the build host.
ARG TARGETARCH
RUN case "${TARGETARCH}" in \
        arm64) rel_commit="${LLVM19_RELEASE_COMMIT}" ;; \
        amd64) rel_commit="${LLVM19_RELEASE_COMMIT_AMD64}" ;; \
        "") echo "ERROR: TARGETARCH is empty. This build requires BuildKit (DOCKER_BUILDKIT=1 or buildx), which sets TARGETARCH, so the host-matching Morello clang 1.9 release can be selected. Refusing to default-guess the host arch." >&2; exit 1 ;; \
        *) echo "ERROR: unsupported build-host arch TARGETARCH='${TARGETARCH}'. cheri-linux can be built only on amd64 or arm64 hosts; Arm publishes a Morello clang 1.9 release for those two host flavors only." >&2; exit 1 ;; \
    esac \
    && echo "toolchain-1.9 (1): TARGETARCH=${TARGETARCH}, clang release commit=${rel_commit}" \
    && git clone --filter=blob:none --no-checkout "${MORELLO_GIT}/llvm-project-releases.git" rel \
    && git -C rel checkout --detach "${rel_commit}" \
    && [ "$(git -C rel rev-parse HEAD)" = "${rel_commit}" ] \
    && rm -rf /morello/llvm && mkdir -p /morello/llvm \
    && tar -C rel --exclude=.git -cf - . | tar -C /morello/llvm -xf - \
    && rm -rf rel \
    && /morello/llvm/bin/clang --version
# (1b) amd64 ONLY: graft the purecap TARGET runtime dir AND the resource-dir headers from the
#     aarch64 release into the x86-hosted clang. Two distinct gaps in the x86 (Android) release:
#       * RUNTIME: it ships compiler-rt/crt per-target-triple dirs only for its x86/Android host
#         flavors; it has NO aarch64-unknown-linux-musl_purecap runtime dir, so clang falls back to
#         the old lib/linux layout, emits bare `crtbeginS.o` and the PLAIN (non-purecap) builtins,
#         and every purecap link fails ("cannot open crtbeginS.o"; or "cannot link object files with
#         different EF_AARCH64_CHERI_PURECAP"). The aarch64 release carries the purecap per-triple
#         dir (clang_rt.crtbegin.o, clang_rt.crtend.o, libclang_rt.builtins.a — ALL -mabi=purecap).
#       * HEADERS: the x86 resource-dir include/ is Android-patched — a different <stdatomic.h>
#         (atomic_thread_fence/atomic_flag as static-inline vs extern; no atomic_char16_t/char32_t)
#         plus extras (bits/stdatomic.h, omp.h, omp-tools.h, profile/InstrProfData.inc). That
#         changes the preprocessed output of C11 atomics, so a port's object would differ from the
#         aarch64 build. Replace include/ wholesale with the aarch64 release's.
#     Both are TARGET-side, host-independent, from the SAME clang-15 source commit, so grafting them
#     makes the amd64 toolchain compile AND link purecap exactly like the arm64 one. On arm64 the
#     release already ships both, so this step is skipped. Pinned to the arm64 release commit.
RUN if [ "${TARGETARCH}" = "amd64" ]; then \
        triple=aarch64-unknown-linux-musl_purecap; \
        srcdir="lib/clang/15.0.0/lib/${triple}"; \
        incdir="lib/clang/15.0.0/include"; \
        resdir="$(/morello/llvm/bin/clang -print-resource-dir)"; \
        git clone --filter=blob:none --no-checkout "${MORELLO_GIT}/llvm-project-releases.git" aarel \
        && git -C aarel sparse-checkout init --no-cone \
        && git -C aarel sparse-checkout set --no-cone \
             "${srcdir}/clang_rt.crtbegin.o" "${srcdir}/clang_rt.crtend.o" "${srcdir}/libclang_rt.builtins.a" \
             "${incdir}/*" \
        && git -C aarel checkout --detach "${LLVM19_RELEASE_COMMIT}" \
        && [ "$(git -C aarel rev-parse HEAD)" = "${LLVM19_RELEASE_COMMIT}" ] \
        && [ -f "aarel/${srcdir}/libclang_rt.builtins.a" ] \
        && [ -f "aarel/${incdir}/stdatomic.h" ] \
        && mkdir -p "${resdir}/lib/${triple}" \
        && cp -a "aarel/${srcdir}/." "${resdir}/lib/${triple}/" \
        && rm -rf "${resdir}/include" \
        && cp -a "aarel/${incdir}" "${resdir}/include" \
        && echo "toolchain-1.9 (1b): grafted purecap runtime dir -> ${resdir}/lib/${triple}; grafted aarch64 resource headers -> ${resdir}/include" \
        && ls -1 "${resdir}/lib/${triple}" \
        && rm -rf aarel; \
    fi
# (1c) amd64 ONLY: give the x86-hosted clang the aarch64 release's LINK + default-target behaviour.
#     The x86 (Android) release's clang-15 defaults differ from the aarch64 release's: default
#     linker /usr/bin/ld (not ld.lld), runtime libgcc (not compiler-rt), C++ stdlib libstdc++ (not
#     libc++), and default target x86_64 (not aarch64). Any build that relies on these defaults
#     builds the WRONG thing on x86 — most importantly musl's configure, whose link probes
#     (tryldflag) use the compiler's DEFAULT target, so on x86 they test x86_64 and decide
#     --local-caprelocs=elf=no and LIBCC=libgcc, producing a libc.so that SIGSEGVs (SEGV_CPERR) on
#     Morello. (musl's own x86-host path, LLVM_TARGETS=X86;AArch64, is dead here: it emits the
#     clang-15-rejected single-dash `-target=`.)
#
#     Fix: a clang config file carrying the aarch64 release's defaults, loaded on EVERY invocation
#     via --config from shims installed over clang.real / clang++.real (clang/clang++ are the
#     Android Go compiler_wrapper, which exec *.real -> clang-15). --config options are exempt from
#     -Werror=unused-command-line-argument, so they do not break compile-only steps; an explicit
#     --target/--sysroot/-rtlib on the command line still wins (config options apply first), so the
#     guide's purecap flags and the CMake toolchain files are unaffected. The default --sysroot
#     points at the GNU Morello toolchain's aarch64 glibc so the default (aarch64) target can find
#     <stdlib.h> — the aarch64 host gets this from /usr; it only affects the no-explicit-sysroot
#     case (every real purecap build passes --sysroot=/morello/musl). Also drop the x86 release's
#     lib/linux/aarch64 runtime dir: it holds NON-purecap Android aarch64 libs (libc++.a, libunwind
#     .a, …) that clang would otherwise put on a `-L` ahead of the sysroot. With this, the x86
#     clang's driver link lines and musl's config.mak match the aarch64 release (only the resource
#     dir path, lib64 vs lib, differs). On arm64 the release already behaves this way; skipped there.
RUN if [ "${TARGETARCH}" = "amd64" ]; then \
        { printf '%s\n' \
            '# amd64: give the x86-hosted Android clang 1.9 the aarch64 release link + target defaults.' \
            '--target=aarch64-unknown-linux-gnu' \
            '--sysroot=/morello/gnu/aarch64-none-linux-gnu/libc' \
            '-fuse-ld=lld' \
            '--rtlib=compiler-rt' \
            '--unwindlib=none' \
            '-stdlib=libc++' ; } > /morello/llvm/morello-x86.cfg \
        && rm -rf "$(/morello/llvm/bin/clang -print-resource-dir)/lib/linux/aarch64" \
        && cd /morello/llvm/bin \
        && rm -f clang.real clang++.real \
        && printf '%s\n' '#!/bin/sh' 'exec /morello/llvm/bin/clang-15 --config /morello/llvm/morello-x86.cfg "$@"' > clang.real \
        && printf '%s\n' '#!/bin/sh' 'exec /morello/llvm/bin/clang-15 --driver-mode=g++ --config /morello/llvm/morello-x86.cfg "$@"' > clang++.real \
        && chmod +x clang.real clang++.real \
        && cd / \
        && echo "toolchain-1.9 (1c): installed x86 link-default config + clang.real/clang++.real shims; removed non-purecap lib/linux/aarch64" \
        && /morello/llvm/bin/clang -print-target-triple; \
    fi
# (2) musl source (tag morello-release-1.9.0) pinned by commit.
RUN git clone --filter=blob:none --no-checkout "${MORELLO_GIT}/musl-libc.git" musl \
    && git -C musl checkout --detach "${MUSL19_COMMIT}" \
    && [ "$(git -C musl rev-parse HEAD)" = "${MUSL19_COMMIT}" ]
# (3) llvm-project runtimes source (morello/release-1.9) pinned by commit. Sparse: only the dirs
#     `tools/build-morello.sh libruntimes` needs (runtimes + the three runtime libs + cmake +
#     llvm/utils for llvm-lit, since the recipe sets LIBCXX_INCLUDE_TESTS=ON).
RUN git clone --filter=blob:none --no-checkout "${MORELLO_GIT}/llvm-project.git" llvm-src \
    && git -C llvm-src sparse-checkout init --no-cone \
    && git -C llvm-src sparse-checkout set --no-cone \
         runtimes libcxx libcxxabi libunwind cmake third-party llvm/utils llvm/cmake \
    && git -C llvm-src checkout --detach "${LLVM19_SOURCE_COMMIT}" \
    && [ "$(git -C llvm-src rev-parse HEAD)" = "${LLVM19_SOURCE_COMMIT}" ]
# (4) musl libc into an EMPTY /morello/musl (build-musl.sh musl_build recipe, verbatim flags).
#     Wipe first so no stale 1.8 sysroot file survives the rebuild.
RUN rm -rf /morello/musl \
    && cd musl \
    && CC=/morello/llvm/bin/clang ./configure --enable-morello \
         --target=aarch64-linux-musl_purecap --prefix=/morello/musl \
    && make -j"$(nproc)" \
    && make install
# (5) libunwind + libc++abi + libc++ into the sysroot (build-musl.sh musl_cpp_build recipe:
#     build-morello.sh libruntimes <llvm-src> <toolchain> <build> <sysroot> <triple> <kernel-ref>).
#     Installs the libs into /morello/musl/lib and the musl-configured libc++ headers into
#     /morello/llvm/include/<triple>/c++/v1. The 6th arg pins the kernel-header download (step 2).
RUN cd musl/tools \
    && ./build-morello.sh libruntimes \
         /toolchain19/llvm-src /morello/llvm /toolchain19/rt-build /morello/musl \
         aarch64-unknown-linux-musl_purecap "${MUSL_HEADERS_COMMIT}"
# Drop builder scratch so nothing but /morello is carried into the final image's COPY.
RUN rm -rf /toolchain19

# Resolve the toolchain selection into a single, static stage name: Docker forbids variable
# expansion in `COPY --from=`, so alias the chosen stage here (FROM may use the global ARG).
FROM toolchain-${MORELLO_TOOLCHAIN} AS toolchain

FROM ${DEBIAN_BASE}

USER root
SHELL ["/bin/bash", "-c"]

# The old SDK base set LANG=en_US.UTF-8 (with localedef). C.UTF-8 is built into Debian's
# glibc and needs no locales package; switch back only if something requires en_US.
ENV LANG=C.UTF-8
# Bullseye's system Python accepted `pip install`; trixie's refuses it (PEP 668,
# externally-managed-environment). Ports rely on the old behaviour (px4-autopilot, ardupilot, cfs),
# so restore it for parity. Prefer apt python3-* packages or a venv in new ports.
ENV PIP_BREAK_SYSTEM_PACKAGES=1
ENV MORELLO_HOME=/morello
ENV MUSL_HOME=/morello/musl
ENV PATH="${MORELLO_HOME}/bin:${MORELLO_HOME}/llvm/bin:${MUSL_HOME}/bin:${MORELLO_HOME}/gnu/bin:${MORELLO_HOME}/gdb/bin:${PATH}"

# `toolchain` is the stage aliased above from toolchain-${MORELLO_TOOLCHAIN}: for the default (1.9)
# it is the rebuilt LLVM 1.9 + musl 1.9.0 tree; for `--build-arg MORELLO_TOOLCHAIN=1.8` it is the
# SDK's /morello unchanged (identical to the previous `COPY --from=sdk`). A static --from is
# required (Docker cannot interpolate a var in --from).
COPY --from=toolchain /morello /morello

# Core C/C++ build + diagnosis toolchain (no language runtimes, no agent tooling).
#
# python3-yaml + python3-jsonschema are REQUIRED, not optional: scripts/ci/validate_port.py and
# the plugin's convergence.py import them. Without them the entire validation substrate fails at
# runtime inside the container -- the finalize gate reads ModuleNotFoundError as "port invalid",
# the write-time hook emits a bogus schema violation, and the re-plan checkpoint fails open.
# Installed from apt (not pip) so the image build needs no PyPI access.
# guile-3.0-libs: runtime for the Morello gdb (/morello/gdb/bin/gdb).
RUN apt-get update && apt-get install -y \
    ca-certificates \
    curl \
    git \
    git-lfs \
    wget \
    unzip \
    zip \
    file \
    jq \
    tree \
    procps \
    lsof \
    less \
    ripgrep \
    fd-find \
    build-essential \
    cmake \
    ninja-build \
    pkg-config \
    autoconf \
    automake \
    libtool \
    flex \
    bison \
    bc \
    gdb \
    strace \
    patch \
    python3 \
    python3-pip \
    python3-venv \
    python3-yaml \
    python3-jsonschema \
    guile-3.0-libs \
    && ln -sf /usr/bin/fdfind /usr/bin/fd \
    && rm -rf /var/lib/apt/lists/*

# Fail the build if any glibc-linked HOST TOOL copied from the SDK has an unresolved shared
# library. A "host tool" is an ELF executable under /morello whose interpreter is THE IMAGE'S OWN
# glibc loader — derived here from a known host binary (/usr/bin/file) at build time, NOT
# hard-coded per arch — so the one predicate works on amd64 (/lib64/ld-linux-x86-64.so.2) and
# arm64 (/lib/ld-linux-aarch64.so.1) alike. This EXCLUDES target code by construction: purecap
# musl binaries (interpreter ld-musl-aarch64_purecap.so.1) and the GNU purecap-glibc sysroot
# (lib64c, interpreter ld-linux-aarch64_purecap.so.1) carry a different interpreter, and
# non-ELF / shared-object files have no matching interpreter line at all.
#
# The audit is NON-VACUOUS: it FAILS if it selects zero tools (the old interpreter-string filter
# silently matched nothing on an amd64 image and "passed" while checking nothing), and it FAILS if
# any selected tool's ELF machine is not the image's architecture (an off-arch host tool can never
# execute here). The selection count is printed.
#
# KNOWN PRE-EXISTING DEFECTS (allowed, exactly): host tools carried from the SDK / clang release
# that link bullseye-era libraries the trixie base does not ship, so they have never started. The
# allow-list names the EXACT missing libraries per host arch and is not widened beyond them:
#   * GNU Morello gdb (aarch64-none-linux-gnu-gdb, Arm release 10.1.morello-alp3) links an absent
#     libncurses + libtinfo. The SONAME differs by host flavor: the arm64 gdb links libncurses.so.5,
#     the x86-64 gdb the wide libncursesw.so.5; both also link libtinfo.so.5.
#   * amd64 ONLY: the x86 clang release (linux-release-1.9) additionally bundles an lldb linked
#     against libpython3.9.so.1.0 (its build host was Debian bullseye); trixie ships python 3.13, so
#     this lldb cannot start. The arm64 clang release does not surface this (its allow-list is the
#     verified a0e03fd set, unchanged here). Fixing these tools is separate work, out of this scope.
ARG TARGETARCH
RUN set -euo pipefail; \
    ref=/usr/bin/file; \
    host_loader="$(file -b "$ref" | sed -n 's/.*interpreter \([^,]*\),.*/\1/p')"; \
    host_machine="$(file -b "$ref" | awk -F', ' '{print $2}')"; \
    { [ -n "$host_loader" ] && [ -n "$host_machine" ]; } || { echo "ldd-audit: could not derive the image's own loader/machine from $ref" >&2; exit 1; }; \
    echo "ldd-audit: image loader=$host_loader machine='$host_machine' host-arch=${TARGETARCH:-<unset>}"; \
    tools="$(find /morello -type f -perm -u+x -print0 \
             | while IFS= read -r -d '' f; do if file -b "$f" | grep -F "interpreter $host_loader," >/dev/null; then printf '%s\n' "$f"; fi; done)"; \
    n="$(printf '%s' "$tools" | grep -c .)" || true; \
    echo "ldd-audit: selected ${n:-0} host tool(s) dynamically linked against $host_loader"; \
    [ "${n:-0}" -gt 0 ] || { echo "ldd-audit: selected ZERO host tools — the predicate matched nothing, so a passing audit here would be vacuous" >&2; exit 1; }; \
    while IFS= read -r f; do \
        [ -n "$f" ] || continue; \
        m="$(file -b "$f" | awk -F', ' '{print $2}')"; \
        [ "$m" = "$host_machine" ] || { echo "ldd-audit: host tool $f is ELF machine '$m', not the image arch '$host_machine' — it can never execute in this image" >&2; exit 1; }; \
    done <<<"$tools"; \
    case "${TARGETARCH:-}" in \
        arm64) allow="$(printf '%s\n' \
                 '/morello/gnu/bin/aarch64-none-linux-gnu-gdb: libncurses.so.5' \
                 '/morello/gnu/bin/aarch64-none-linux-gnu-gdb: libtinfo.so.5')" ;; \
        amd64) allow="$(printf '%s\n' \
                 '/morello/gnu/bin/aarch64-none-linux-gnu-gdb: libncursesw.so.5' \
                 '/morello/gnu/bin/aarch64-none-linux-gnu-gdb: libtinfo.so.5' \
                 '/morello/llvm/bin/lldb: libpython3.9.so.1.0')" ;; \
        *) echo "ldd-audit: unsupported TARGETARCH='${TARGETARCH:-<unset>}'" >&2; exit 1 ;; \
    esac; \
    missing="$(while IFS= read -r f; do [ -n "$f" ] || continue; ldd "$f" 2>/dev/null | awk -v f="$f" '/not found/{print f": "$1}'; done <<<"$tools" \
               | grep -vxF -f <(printf '%s\n' "$allow") || true)"; \
    if [ -n "$missing" ]; then echo "ldd-audit: unresolved libraries in host tools (not in the per-arch gdb allowance):"; echo "$missing"; exit 1; fi; \
    echo "ldd-audit: OK — ${n} host tool(s) checked, no unresolved libraries beyond the known gdb allowance"

# Install the musl purecap dynamic linker so dynamically-linked purecap binaries can run
# (musl's libc.so serves as the dynamic linker).
RUN ln -sf /morello/musl/lib/libc.so /lib/ld-musl-aarch64_purecap.so.1

# Reusable purecap dependency providers: the generic build-dep.sh (resolves any baked library
# recipe) + the tarball-based build-<lib>.sh scripts (pcre2/expat/libyaml/re2c). Projects run these
# from /opt/cheri-deps/ in their Dockerfile, or call them interactively in the dev image.
COPY infra/deps/ /opt/cheri-deps/
# In-image toolchain readiness probe (purecap C/C++/exceptions); run it in any built image as
# `bash /opt/cheri-deps/toolchain-probe.sh`. Toolchain-agnostic — works for both 1.8 and 1.9.
COPY infra/base/toolchain-probe.sh /opt/cheri-deps/toolchain-probe.sh
# Library recipes baked from the recipes stage (see top) — the build-dep.sh registry.
COPY --from=recipes /recipes/ /opt/cheri-deps/recipes/
RUN chmod +x /opt/cheri-deps/*.sh

WORKDIR /workspace
ENTRYPOINT []
CMD ["/bin/bash"]
