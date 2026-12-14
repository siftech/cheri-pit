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

# postgres — Configure + build PostgreSQL 18 for CHERI purecap (Morello).
#
# SCOPE: a full working server — the FULL upstream pg_regress suite (231 tests,
# parallel_schedule) runs against a real multiuser postmaster with ZERO CHERI faults
# (229 ok / 2 documented Known Limitations). A full `make && make install` also builds
# and installs the client (libpq + psql + all src/bin tools), which the smoke stages in
# test.sh exercise. All optional features are disabled (no ICU/readline/zlib/perl/
# python/tcl/llvm), so there are NO external purecap dependencies.
#
# The on-disk cluster format is purecap-native and NOT compatible with a non-CHERI data
# directory — a cluster must be initdb'd fresh. Note the two alignment axes are now
# SEPARATE (see PATCHES.md, "MAXALIGN serves two unrelated jobs"): MAXIMUM_ALIGNOF is 16
# (allocator / C-struct / shmem — must hold a 16-byte capability) while TUPLE_ALIGNOF is
# 8 (heap/index tuple LAYOUT — never holds one), which is what makes the port's page
# counts match upstream's exactly.
#
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time).
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

PREFIX="${PREFIX:-/opt/pg}"

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

echo "=== Configuring postgres-server for CHERI purecap ==="
# No infra/deps scripts: all optional dependencies are disabled below.
#
# The ac_cv_* cache overrides force PostgreSQL's configure to record the purecap ABI
# facts it cannot probe by test-compiling+running on the build host:
#   ac_cv_sizeof_void_p=16   -> SIZEOF_VOID_P=16   (a capability is 16 bytes)
#   ac_cv_sizeof_long=8      -> long stays 8 bytes (CANNOT hold a pointer — see AP04)
#   ac_cv_sizeof_size_t=8    -> size_t stays 8 bytes
#   ac_cv_alignof_double=8   -> ALIGNOF_DOUBLE=8, the TRUE purecap C-ABI alignment of
#                               'double'/'int64'.  It must NOT be inflated to 16 to
#                               force MAXALIGN: ALIGNOF_DOUBLE is what DOUBLEALIGN()
#                               (hence every TYPALIGN_DOUBLE tuple attribute) uses, so
#                               claiming 16 desynchronises catalog tuple layout from the
#                               C struct layout GETSTRUCT() casts to.  MAXIMUM_ALIGNOF=16
#                               now comes from sizeof(void *) in configure(.ac) instead.
#   ac_cv_alignof_long=8, ac_cv_alignof_int64_t=8
#   ac_cv_header_execinfo_h=no  (no backtrace() in the musl purecap sysroot)
./configure --host=aarch64-linux-musl \
  --without-icu --without-readline --without-zlib \
  --without-perl --without-python --without-tcl --without-llvm \
  --disable-rpath --enable-debug --prefix="${PREFIX}" \
  ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8 \
  ac_cv_alignof_double=8 ac_cv_alignof_long=8 ac_cv_alignof_int64_t=8 \
  ac_cv_header_execinfo_h=no

echo "=== Building postgres (server + client) for CHERI purecap ==="
make -j"$(nproc)"
make install

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri …' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify the server binaries AND the installed client artifacts are purecap ELFs — 25 in total.
# (The server build subsumes the former client-only deliverable, so its binaries — libpq,
# psql, pg_config, and the src/bin tools — are verified here too; no client coverage is lost.)
echo "=== Verifying purecap ELFs ==="
FAIL=0
BINARIES="
${PREFIX}/bin/postgres
${PREFIX}/bin/initdb
${PREFIX}/lib/libpq.so.5.18
${PREFIX}/bin/psql
${PREFIX}/bin/pg_config
${PREFIX}/bin/pg_dump
${PREFIX}/bin/pg_restore
${PREFIX}/bin/pg_dumpall
${PREFIX}/bin/pg_isready
${PREFIX}/bin/createdb
${PREFIX}/bin/pgbench
${PREFIX}/bin/pg_amcheck
${PREFIX}/bin/pg_ctl
${PREFIX}/bin/pg_controldata
${PREFIX}/bin/pg_waldump
${PREFIX}/bin/pg_basebackup
${PREFIX}/bin/pg_rewind
${PREFIX}/bin/pg_verifybackup
${PREFIX}/bin/pg_checksums
${PREFIX}/bin/pg_resetwal
${PREFIX}/bin/pg_walsummary
${PREFIX}/bin/pg_archivecleanup
${PREFIX}/bin/pg_test_fsync
${PREFIX}/bin/pg_test_timing
${PREFIX}/bin/pg_combinebackup
"
for BINARY in $BINARIES; do
    if [ ! -f "$BINARY" ]; then
        echo "ERROR: Binary not found at $BINARY"
        FAIL=1
        continue
    fi
    if /morello/bin/morello_elf "$BINARY" | grep -q EF_AARCH64_CHERI_PURECAP; then
        echo "OK: purecap binary verified — $BINARY"
    else
        echo "ERROR: $BINARY is NOT EF_AARCH64_CHERI_PURECAP"
        FAIL=1
    fi
done
[ "$FAIL" -eq 0 ] || exit 1
echo "=== Build succeeded ==="
