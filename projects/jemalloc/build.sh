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

# jemalloc — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
#
# jemalloc is a LIBRARY: this builds BOTH the shared (lib/libjemalloc.so.2) and the static
# (lib/libjemalloc.a) library, with the C++ operator new/delete shim (jemalloc_cpp.cpp).
# There is NO checked-in `configure` — ./autogen.sh runs autoconf then ./configure.
# jemalloc does NOT use libtool (its DSO is linked directly by $(CC)/$(CXX) with LDFLAGS),
# so the libtool --target pass-through patch is N/A here — the purecap flags flow through
# LDFLAGS unmodified.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
CXX=/morello/llvm/bin/clang++
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC CXX
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export CXXFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
# -Wl,-rpath,/morello/musl/lib: the purecap libc++.so.1 that the C++ shim's shared lib
# links against lives only in the sysroot, which the musl loader does not search by default.
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS} -Wl,-rpath,/morello/musl/lib"

# Autoconf cache pre-sets for the Morello SDK sysroot (musl purecap): a 16-byte capability
# pointer, 8-byte long/size_t, and no execinfo.h/backtrace() in musl.
export ac_cv_sizeof_void_p=16
export ac_cv_sizeof_long=8
export ac_cv_sizeof_size_t=8
export ac_cv_header_execinfo_h=no

echo "=== Configuring jemalloc for CHERI purecap ==="
# --build == --host (aarch64-unknown-linux-musl): forces jemalloc's *-*-linux-musl* host
#   branch (musl ABI, NOT the glibc branch that would enable glibc malloc hooks absent from
#   musl). Keeping build == host means autoconf stays in NATIVE mode (cross_compiling=no), so
#   jemalloc's AC_RUN_IFELSE probes (LG_PAGE, asm/pause, __int128, pthread CLOCK_MONOTONIC)
#   EXECUTE on this Morello host and record the correct values rather than cross defaults.
# --with-cxx-stdlib=libcxx: the purecap C++ runtime is libc++ (-lc++), not libstdc++.
# --disable-prof: avoids libunwind/libgcc. --disable-doc: avoids xsltproc.
# --disable-lazy-lock: removes the dlsym(RTLD_NEXT,"pthread_create") AP08 path.
# --disable-initial-exec-tls / --disable-zone-allocator: musl TLS / macOS-only, irrelevant.
# --disable-dss: the DSS (sbrk(2)-based) extent source is non-functional under CHERI purecap on
#   this musl/PCuABI target.  configure's AC_CHECK_FUNC([sbrk]) finds the musl sbrk SYMBOL and so
#   would enable DSS by default, but at RUNTIME the brk syscall is unsupported under PCuABI: a
#   standalone probe shows sbrk(0) == (void *)-38 (ENOSYS) and sbrk(incr) == (void *)-1 (ENOMEM).
#   With DSS "available" but broken, jemalloc's dss-primary path attempts a doomed sbrk on every
#   such allocation and always falls back to mmap, and test/unit/extent_dss's real-sbrk subtests
#   fail (they expect extent_in_dss() to hold).  This is exactly the situation jemalloc already
#   handles for macOS via sbrk_deprecated=1 (have_dss=0): the platform has no usable DSS.  Disabling
#   it makes have_dss=0 so the DSS code compiles out and extent_dss's upstream test_skip_if(!have_dss)
#   skips honestly, while mmap (the only functional extent source here) is unaffected.  Platform
#   limitation, NOT a jemalloc capability bug (the glibc host oracle passes only because glibc/brk work).
# NOTE: the AP11 configure.ac pointer-size patch (add the 16-byte sizeof(void*) => LG_SIZEOF_PTR=4
#   case and the LG_VADDR=48 Morello case) is applied as a SOURCE change (cherilinux.patch);
#   ./configure still aborts with "Unsupported pointer size: 16" without it, even with the
#   ac_cv_sizeof_void_p=16 pre-set above.
CONFIGURE_ARGS="\
  --build=aarch64-unknown-linux-musl \
  --host=aarch64-unknown-linux-musl \
  --enable-cxx \
  --with-cxx-stdlib=libcxx \
  --enable-static \
  --enable-shared \
  --disable-prof \
  --disable-doc \
  --disable-lazy-lock \
  --disable-dss \
  --disable-initial-exec-tls \
  --disable-zone-allocator"

# Re-run autogen+configure on a first build OR whenever configure.ac was edited (the AP11
# patch), so make stays incremental across fix cycles otherwise.
if [ ! -f Makefile ] || [ ! -f config.status ] || [ configure.ac -nt Makefile ]; then
    rm -f Makefile config.status
    # shellcheck disable=SC2086
    ./autogen.sh ${CONFIGURE_ARGS}
fi

echo "=== Building jemalloc for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binaries. The shared library is the authoritative purecap ELF; also sanity-check a
# member of the static archive.
BINARY="lib/libjemalloc.so.2"
if [ -f "$BINARY" ]; then
    echo "=== Shared library built ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Shared library not found at $BINARY"
    exit 1
fi

STATIC="lib/libjemalloc.a"
if [ -f "$STATIC" ]; then
    echo "=== Static library built ==="
    MEMBER=$(ar t "$STATIC" | head -1)
    if [ -n "$MEMBER" ]; then
        TMPD=$(mktemp -d)
        ( cd "$TMPD" && ar x "$OLDPWD/$STATIC" "$MEMBER" ) && \
            /morello/bin/morello_elf "$TMPD/$MEMBER" || \
            echo "WARNING: could not verify purecap flags on static member $MEMBER"
        rm -rf "$TMPD"
    fi
else
    echo "ERROR: Static library not found at $STATIC"
    exit 1
fi

echo "=== Build succeeded (shared + static) ==="
