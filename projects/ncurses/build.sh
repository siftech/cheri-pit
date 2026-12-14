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

# ncurses — Configure + build for CHERI purecap (Morello).
# FULL WORKING PORT (reopen): wide-char SHARED libraries (libncursesw / libformw /
# libmenuw / libpanelw / libncurses++w) + the real programs (progs/: tic, infocmp, tput,
# toe, tabs, clear, tset) + the test/ demo programs + the C++ binding and demo.
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
CXX=/morello/llvm/bin/clang++
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC CXX

# C flags: purecap toolchain + mandatory CHERI warning flags (never suppressed).
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
# C++ flags: same, plus -femulated-tls for the SHARED C++ build. musl purecap's native
# TLSDESC resolution is broken (AP54); -femulated-tls uses the call-based TLS model so
# thread_local in the C++ binding resolves correctly in libncurses++w.so.
export CXXFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -femulated-tls"
# wcwidth prototype visibility under musl (prior port lesson): without this the widec
# build emits implicit-declaration + -Wcheri-prototypes warnings on wcwidth.
export CPPFLAGS="-D_XOPEN_SOURCE=600"
# Link flags. rpath to the sysroot so the dynamic C++ runtime (libc++.so.1, which lives
# ONLY in /morello/musl/lib and is NOT on the musl loader's default search path) is found
# at startup by the C++ demo; harmless for the pure-C programs. -fuse-ld=lld is mandatory
# for purecap relocations.
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS} -Wl,-rpath,/morello/musl/lib"
# C++ runtime libraries, appended by ncurses on EVERY C++ link line ($(CXXLIBS) in
# c++/Makefile and the test Makefiles) — including the libncurses++w.so shared-lib link,
# which ncurses performs with ${CC} via mk_shared_lib.sh (NOT clang++), so the C++ runtime
# must be supplied explicitly. Exception-safe split (guide index.md / AP-notes): static
# libc++abi + libunwind, DYNAMIC libc++ — the only configuration where throwing a C++
# standard-library exception does not crash on Morello.
export CXXLIBS="-Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic"

# Autoconf cache overrides for the Morello purecap / musl SDK sysroot.
export ac_cv_sizeof_void_p=16
export ac_cv_sizeof_long=8
export ac_cv_sizeof_size_t=8
export ac_cv_header_execinfo_h=no

echo "=== Configuring ncurses for CHERI purecap (wide-char, shared, progs+tests, C++) ==="
# Idempotency: skip the (slow) configure on an incremental rebuild. To re-run configure
# after changing flags, remove the top-level Makefile first (or `make distclean`).
if [ ! -f Makefile ]; then
    # --prefix MUST be set to the purecap musl sysroot. ncurses's "checking if $CXX
    # works" test (configure ~3512) force-prepends -I${includedir} to CPPFLAGS and then
    # compiles a hello-world that #includes <stdlib.h>. When --prefix is left at its NONE
    # default, ncurses probes for an existing ncurses curses.h and sets includedir to the
    # HOST's /usr/include (it finds the host system ncurses there). That injects
    # -I/usr/include ahead of the purecap --sysroot, so <stdlib.h> resolves to the HOST
    # glibc header, which pulls <bits/libc-header-start.h> (absent in this context) and
    # fails to compile. ncurses then concludes "clang++ cannot compile hello-world",
    # empties CXX ("cf_with_cxx=no; CXX=\"\""), and substitutes @CXX@ -> "" into
    # c++/Makefile -> the C++ binding compile lines run an empty command -> Error 127.
    # Setting --prefix non-NONE skips that host-include probe entirely, so includedir
    # resolves to ${prefix}/include = /morello/musl/include (the purecap sysroot's own
    # consistent headers) and the C++ works-test compiles -> CXX stays clang++ and the
    # C++ binding (libncurses++w.so + c++/demo) builds. Build only runs `make`, never
    # `make install`, so --prefix only affects compiled-in default paths (TERMINFO etc.),
    # which test.sh/Dockerfile override with explicit env anyway.
    ./configure \
        --host=aarch64-linux-musl \
        --prefix=/morello/musl \
        --with-shared \
        --with-cxx-shared \
        --without-normal \
        --enable-widec \
        --with-progs \
        --with-tests \
        --with-cxx-binding \
        --with-abi-version=6 \
        --with-tparm-arg=intptr_t \
        --enable-ext-putwin \
        --enable-ext-colors \
        --enable-ext-mouse \
        --enable-ext-funcs \
        --enable-sp-funcs \
        --with-trace \
        --without-gpm \
        --without-dlsym \
        --without-ada \
        --enable-overwrite \
        --disable-stripping \
        --disable-rpath-hack \
        --without-manpages \
        --without-debug \
        CC="$CC" \
        CXX="$CXX" \
        CFLAGS="$CFLAGS" \
        CXXFLAGS="$CXXFLAGS" \
        CPPFLAGS="$CPPFLAGS" \
        LDFLAGS="$LDFLAGS" \
        CXXLIBS="$CXXLIBS" \
        ac_cv_sizeof_void_p=16 \
        ac_cv_sizeof_long=8 \
        ac_cv_sizeof_size_t=8 \
        ac_cv_header_execinfo_h=no
fi

# Libtool pass-through patch: ONLY needed when ncurses is configured --with-libtool (it
# then links shared libs via the system libtool, whose flag whitelist strips --target=*).
# We do NOT pass --with-libtool — ncurses uses its own mk_shared_lib.sh and LIB_LINK=${CC}
# — so no `libtool` script is generated and this block is a no-op. It is kept (guarded) so
# that if a future flag change introduces libtool, the pass-through fix still applies.
if [ -f libtool ]; then
    sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' libtool
    grep -q -- '--target=\*' libtool || { echo "ERROR: libtool pass-through patch did not apply" >&2; exit 1; }
fi

echo "=== Building ncurses for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only for CHERI warning
# suppression (never allowed). Cannot self-match this script's own grep line.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify the key purecap artifacts across the C, shared-library, and C++ surfaces.
echo "=== Verifying purecap ELF flags ==="
PRIMARY="progs/tic"
if [ ! -f "$PRIMARY" ]; then
    echo "ERROR: Binary not found at $PRIMARY"
    exit 1
fi
echo "=== Build succeeded ==="
/morello/bin/morello_elf "$PRIMARY"
# Best-effort verification of the other representative artifacts (do not fail the build if a
# particular optional artifact name differs; the primary check above is authoritative).
for art in progs/infocmp progs/tput lib/libncursesw.so.6 lib/libncurses++w.so.6 c++/demo; do
    [ -f "$art" ] && /morello/bin/morello_elf "$art" || true
done
