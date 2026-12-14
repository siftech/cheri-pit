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

# projects/openssl/Dockerfile — reproducible CHERI purecap build of OpenSSL 3.6.2 (MAXIMAL scope).
#
# Builds FROM the cheri-linux base, clones the PINNED upstream ref, applies cherilinux.patch,
# and builds with QUIC + shared libraries + AF_ALG + KTLS + loadable .so engines all ENABLED
# (no-asm stays on; FIPS and zlib/brotli/zstd stay off). `docker build` of this file IS the
# port's reproducibility guarantee — it must succeed on Morello hardware and produce purecap
# binaries and libraries.
#
#   docker build --network=host -t cheri-port-openssl projects/openssl/
#   (--network=host needed on rootless hosts set up with --skip-iptables; harmless otherwise)
#
# Build context is projects/openssl/ so cherilinux.patch, build.sh, and test.sh are COPYable.
ARG CHERI_LINUX_IMAGE=cheri-linux:latest
FROM ${CHERI_LINUX_IMAGE}

# --- Dependencies ---------------------------------------------------------------------------
# OpenSSL has no external purecap dependencies (zlib/brotli/zstd disabled; deps: [] in
# project.yaml). Perl is required at build time (for Configure) and is in the base image.

# --- Fetch upstream at the pinned ref --------------------------------------------------------
ARG UPSTREAM_REPO=https://github.com/openssl/openssl.git
ARG UPSTREAM_REF=fe686e15d84334b284f883118ed92f64b409b3aa
WORKDIR /src
RUN git clone "${UPSTREAM_REPO}" openssl \
    && cd openssl \
    && git checkout "${UPSTREAM_REF}"

# --- Apply the CHERI port patch --------------------------------------------------------------
WORKDIR /src/openssl
COPY cherilinux.patch /tmp/cherilinux.patch
RUN git apply /tmp/cherilinux.patch

# --- Build -----------------------------------------------------------------------------------
COPY build.sh /tmp/build.sh
RUN bash /tmp/build.sh

# --- Verify ALL nine maximal-scope outputs are purecap ---------------------------------------
# build.sh already verifies these internally; re-assert here so a failed/empty output fails the
# image build independently. ELF outputs are checked directly; the static archives are checked by
# extracting a member (so we verify the .a holds purecap objects, not just that the file exists).
RUN set -e; \
    for f in apps/openssl libcrypto.so.3 libssl.so.3 \
             engines/afalg.so engines/padlock.so engines/dasync.so engines/ossltest.so; do \
        /morello/bin/morello_elf "$f" | grep -q EF_AARCH64_CHERI_PURECAP \
            || { echo "ERROR: $f is NOT a CHERI purecap ELF"; exit 1; }; \
        echo "OK: $f purecap"; \
    done; \
    for a in libcrypto.a libssl.a; do \
        m="$(/morello/llvm/bin/llvm-ar t "$a" | grep -m1 '\.o$')"; \
        d="$(mktemp -d)"; ( cd "$d" && /morello/llvm/bin/llvm-ar x "/src/openssl/$a" "$m" ); \
        /morello/bin/morello_elf "$d/$m" | grep -q EF_AARCH64_CHERI_PURECAP \
            || { echo "ERROR: archive member $m in $a is NOT CHERI purecap"; exit 1; }; \
        rm -rf "$d"; echo "OK: $a ($m) purecap"; \
    done; \
    echo "OK: all nine maximal-scope outputs verified purecap"

# test.sh is copied for use on Morello hardware (`docker run ... bash /tmp/test.sh`),
# not run at build time (the build host may not be able to execute purecap binaries).
# oracle.sh is a DEV-ONLY companion and is deliberately NOT copied into the image.
COPY test.sh /tmp/test.sh
