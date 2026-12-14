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

# redis — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time, AFTER cherilinux.patch is applied).
# Paths must be relative to the root.
#
# redis is a plain-Makefile project (no ./configure). Build knobs are make variables:
#   MALLOC=jemalloc    -- build redis's OWN bundled deps/jemalloc (jemalloc 5.3.0, redis fork:
#                         carries `--with-jemalloc-prefix=je_` and redis's active-defrag additions
#                         je_get_defrag_hint / iget_defrag_hint → the JEMALLOC_FRAG_HINT/HAVE_DEFRAG
#                         path that defrag.c and zmalloc.c require). The bundled jemalloc is made
#                         purecap by cherilinux.patch, which backports the cheri-pit jemalloc purecap
#                         fix set (projects/jemalloc) onto the 5.3.0 tree: AP11/AP59 configure
#                         pointer-size (LG_SIZEOF_PTR=4 + LG_VADDR=48), AP54 force_tls=0, AP62
#                         default_retain, no-brk DSS, AP15/AP01 non-compact rtree leaf, AP50/AP15
#                         rb.h color-bit + AP50 edata summary encode, AP56 faithful bounds narrowing,
#                         AP85 xallocx in-place-grow decline, AP81 background_thread index, AP49 ctl.
#                         This replaces MALLOC=libc, whose musl-purecap mallocng/mallocmap allocator
#                         loses a live small-chunk map entry under redis's high-rate same-size
#                         small-chunk churn (AP84 libc defect; now MOOT — the defective allocator is
#                         no longer used; repro kept in projects/redis/musl-churn-repro/).
#   BUILD_TLS=yes      -- compile+link tls.c against OpenSSL (static .a in the sysroot).
#   OPTIMIZATION       -- left at the redis default (-O3 -flto). LTO makes -fuse-ld=lld
#                         MANDATORY at link; it is already in LDFLAGS.
# -Wno-error only downgrades warnings so the whole CHERI warning surface is visible in one
# build; it is NOT a -Wno-cheri* suppression (those are prohibited and checked below).
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
# -DNO_MALLOC_USABLE_SIZE: zmalloc.c must not call malloc_usable_size under purecap (AP56 —
# the returned size can exceed the capability bounds). redis's zmalloc.h still uses
# je_malloc_usable_size for jemalloc accounting, which is rtree-address-resolved and AP56-safe.
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -DNO_MALLOC_USABLE_SIZE"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# Autoconf cache pre-sets for the Morello SDK sysroot (musl purecap). redis's top Makefile
# `export`s CFLAGS/LDFLAGS to the deps sub-make, and these env vars flow to the bundled
# jemalloc's ./configure: a 16-byte capability pointer, 8-byte long/size_t, no execinfo.h.
# (The AP11 "Unsupported pointer size: 16" abort still requires the generated
# deps/jemalloc/configure source patch in cherilinux.patch — the cache var alone is not enough.)
export ac_cv_sizeof_void_p=16
export ac_cv_sizeof_long=8
export ac_cv_sizeof_size_t=8
export ac_cv_header_execinfo_h=no

# Configure options for the bundled jemalloc. Passed as a make command-line variable so it
# OVERRIDES deps/Makefile's `JEMALLOC_CONFIGURE_OPTS += --host=$(DEB_HOST_GNU_TYPE)` default
# (a command-line assignment discards the makefile `+=`), and is appended AFTER the recipe's
# hardcoded flags so later values win:
#   --build==--host=aarch64-unknown-linux-musl : force jemalloc's musl host branch (NOT the glibc
#     branch DEB_HOST_GNU_TYPE=aarch64-linux-gnu would select) and native mode (cross_compiling=no)
#     so jemalloc's AC_RUN_IFELSE probes (LG_PAGE, pthread CLOCK_MONOTONIC, __int128) execute here.
#   --with-lg-quantum=4 : restore the 16-byte purecap quantum (AP12) — wins over redis's hardcoded
#     --with-lg-quantum=3 (8-byte), so capability allocations are 16-aligned.
#   --disable-dss : musl/PCuABI brk is unsupported at runtime (sbrk → ENOSYS); have_dss=0.
#   --disable-initial-exec-tls / --disable-zone-allocator / --disable-lazy-lock : match the
#     validated cheri-pit jemalloc configuration (musl TLS; macOS-only; drop the dlsym AP08 path).
JEMALLOC_CONFIGURE_OPTS="--build=aarch64-unknown-linux-musl --host=aarch64-unknown-linux-musl --disable-dss --disable-initial-exec-tls --disable-zone-allocator --disable-lazy-lock --with-lg-quantum=4"

echo "=== Building redis for CHERI purecap (MALLOC=jemalloc, BUILD_TLS=yes, OPT=-O3 -flto) ==="
# Incremental: make tracks object deps, and redis rebuilds deps/relinks automatically when the
# make-settings (MALLOC/BUILD_TLS) or .make-cflags change. No forced clean -> fast fix-loop.
make -C src -j"$(nproc)" \
    CC="$CC" \
    CFLAGS="${CFLAGS} -Wno-error" \
    LDFLAGS="${LDFLAGS}" \
    MALLOC=jemalloc \
    BUILD_TLS=yes \
    JEMALLOC_CONFIGURE_OPTS="${JEMALLOC_CONFIGURE_OPTS}"

# Integrity check: scan the build log's compiler invocation lines only. A -Wno-cheri* flag that
# reached the compiler means a warning was suppressed instead of FIXED -- fail hard.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Sanity-check the bundled jemalloc selected its MUSL host branch (not glibc) during configure.
if [ -f deps/jemalloc/config.log ]; then
    if grep -qE "host.*=.*linux-gnu" deps/jemalloc/config.log; then
        echo "ERROR: bundled jemalloc configured for a glibc (linux-gnu) host — the musl branch was not selected."
        exit 1
    fi
fi

# Verify the three purecap binaries. redis-sentinel / redis-check-rdb / redis-check-aof are
# argv[0]-dispatched COPIES of redis-server, so verifying redis-server covers them.
echo "=== Build succeeded — verifying purecap ELF flags ==="
RC=0
for b in src/redis-server src/redis-cli src/redis-benchmark; do
    if [ ! -f "$b" ]; then
        echo "ERROR: Binary not found at $b"
        RC=1; continue
    fi
    if /morello/bin/morello_elf "$b" | grep -q 'EF_AARCH64_CHERI_PURECAP'; then
        echo "PURECAP OK: $b"
    else
        echo "ERROR: $b is NOT EF_AARCH64_CHERI_PURECAP"
        RC=1
    fi
done
exit "$RC"
