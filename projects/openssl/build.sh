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

# openssl — Configure + build for CHERI purecap (Morello), MAXIMAL scope.
# Run from the upstream source root (the scratch tree _work/openssl/ during a port; the
# cloned source inside the project Dockerfile at reproduction time). Paths are relative
# to the source root.
#
# MAXIMAL REOPEN scope (2026-10-27): QUIC, shared libraries (libcrypto.so/libssl.so),
# AF_ALG engine, KTLS, and loadable .so engines are all ENABLED (by omission of their
# no-* flags). no-asm stays on (no upstream Morello assembly). FIPS stays off.
set -euo pipefail

if [ -n "${SOURCE_DIR:-}" ]; then
    cd "$SOURCE_DIR"
fi

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

echo "=== Configuring openssl for CHERI purecap (MAXIMAL scope) ==="
# OpenSSL uses a Perl-based Configure (NOT autoconf / libtool), so there is no
# libtool pass-through patch to apply and no ac_cv_* overrides to seed; Configure's
# own linux-aarch64 target + our CC/CFLAGS/LDFLAGS drive it.
#
# Scope / flag rationale (maximal reopen):
#   no-asm       — no upstream Morello assembly; compile the C paths (incl. bn_nist.c).
#   no-zlib/-brotli/-zstd — optional compression deps, not in the sysroot; disabled.
#   (DROPPED no-shared)   — build libcrypto.so.3 / libssl.so.3 + loadable .so engines.
#   (DROPPED no-quic)     — QUIC enabled (rides on TLS 1.3); exercises the AP01 hash sites.
#   enable-ktls (NOT default-on on linux — dropping no-ktls is insufficient) — KTLS
#                 record layer compiled; crypto round-trip runtime-skips if kernel lacks TLS ULP.
#   (DROPPED no-afalgeng) — AF_ALG engine (engines/afalg.so) built.
#   enable-shared auto-enables dynamic-engine + uplink (engines become loadable .so).
#
# CFLAGS additions:
#   -idirafter /morello/usr/include — the musl sysroot's linux/ tree is empty; the base
#       image has /morello/usr/include/linux/{version,tls,socket,if_alg,aio_abi,mman}.h.
#       Searched AFTER the sysroot, so musl's own headers still win. This one flag
#       unblocks BOTH KTLS and AF_ALG (incl. the kernel-AIO zero-copy path, which
#       OpenSSL auto-enables when <linux/aio_abi.h> is found — USE_KERNEL_AIO stays ON
#       per user decision; nothing here disables it).
#   -DSSL3_ALIGN_PAYLOAD=16 — AP12: capability-aligned record payloads (default is 8).
#   -Wno-error — see every CHERI warning at once (NOT a -Wno-cheri suppression).
#
# Configure regenerates Makefiles on every run; guard so incremental rebuilds skip it.
if [ ! -f Makefile ] || [ ! -f include/openssl/configuration.h ]; then
    perl Configure linux-aarch64 \
        no-asm enable-ktls \
        no-zlib no-brotli no-zstd \
        --cross-compile-prefix= \
        CC="$CC" \
        CFLAGS="${CFLAGS} -Wno-error -DSSL3_ALIGN_PAYLOAD=16 -idirafter /morello/usr/include" \
        LDFLAGS="${LDFLAGS}"
fi

echo "=== Building openssl for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger. Requires verbose
# compile output (the default for make without -s).
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

echo "=== Verifying purecap ELF on all maximal-scope outputs ==="

verify_elf_purecap() {
    # $1 = path to an ELF (executable or shared object)
    local f="$1"
    if [ ! -f "$f" ]; then
        echo "ERROR: expected output not found at $f"
        exit 1
    fi
    echo "--- $f ---"
    if ! /morello/bin/morello_elf "$f" | grep -q EF_AARCH64_CHERI_PURECAP; then
        echo "ERROR: $f is NOT a CHERI purecap ELF (missing EF_AARCH64_CHERI_PURECAP)"
        exit 1
    fi
}

verify_archive_purecap() {
    # $1 = path to a static archive (.a). Extract one member and check its ELF flag,
    # so we verify the .a actually contains purecap objects (not just that it exists).
    local a="$1"
    if [ ! -f "$a" ]; then
        echo "ERROR: expected archive not found at $a"
        exit 1
    fi
    echo "--- $a ($(stat -c%s "$a") bytes) ---"
    local member tmpd abspath
    abspath="$(cd "$(dirname "$a")" && pwd)/$(basename "$a")"
    member="$(/morello/llvm/bin/llvm-ar t "$a" 2>/dev/null | grep -m1 '\.o$' || true)"
    if [ -n "$member" ]; then
        tmpd="$(mktemp -d)"
        ( cd "$tmpd" && /morello/llvm/bin/llvm-ar x "$abspath" "$member" 2>/dev/null ) || true
        if [ -f "$tmpd/$member" ]; then
            if ! /morello/bin/morello_elf "$tmpd/$member" | grep -q EF_AARCH64_CHERI_PURECAP; then
                echo "ERROR: archive member $member in $a is NOT CHERI purecap"
                rm -rf "$tmpd"; exit 1
            fi
        fi
        rm -rf "$tmpd"
    fi
}

# CLI + both static archives
verify_elf_purecap apps/openssl
verify_archive_purecap libcrypto.a
verify_archive_purecap libssl.a

# Shared libraries (the headline maximal-scope outputs)
verify_elf_purecap libcrypto.so.3
verify_elf_purecap libssl.so.3

# Loadable .so engines
for eng in afalg padlock dasync ossltest; do
    verify_elf_purecap "engines/${eng}.so"
done

echo "=== Build succeeded (all maximal-scope outputs verified purecap) ==="
