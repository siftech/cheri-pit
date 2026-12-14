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

# sqlite — Configure + build for CHERI purecap (Morello).
#
# This is a DOUBLE port: SQLite's real test harness `testfixture` LINKS a TCL
# interpreter. No purecap TCL exists in the sysroot, so this script FIRST builds
# a purecap Tcl 8.6 static library (libtcl8.6.a + tcl.h + tclConfig.sh), then
# builds sqlite3 + libsqlite3 + testfixture against it.
#
# Tcl is a project-specific dependency downloaded + built HERE (the libffi/AP82
# inline-dep precedent). Tcl's own CHERI SOURCE fixes live INLINE in this script
# (the "Tcl CHERI source fixes" section below) — they are NOT in the SQLite
# cherilinux.patch, which is sqlite-source-only.
#
# Invoked by the Dockerfile from the upstream source root (cherilinux.patch already
# applied), and by verify-build.sh from the repo root. Must NOT suppress CHERI warnings.
set -euo pipefail

# Support running from the repo root (verify-build.sh) or the source tree (Dockerfile).
if [ ! -f configure ] && [ -d "_work/sqlite" ]; then
    cd "_work/sqlite"
fi
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

SRC_ROOT="$(pwd)"
NPROC="$(nproc)"

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
LINK_FLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# Where the purecap Tcl install lands (inside the scratch tree, so it is reproducible
# and self-contained). tclConfig.sh + libtcl8.6.a + tcl.h live under here.
TCL_VERSION_TAG="core-8-6-16"
TCL_SRC_DIR="${SRC_ROOT}/.deps/tcl-src"
TCL_PREFIX="${SRC_ROOT}/.deps/tcl-purecap"
TCL_PC_DIR="${TCL_PREFIX}/lib"            # dir containing the purecap tclConfig.sh
TCL_CONFIG_SH="${TCL_PC_DIR}/tclConfig.sh"

# ---------------------------------------------------------------------------
# 1. Host tclsh (NON-purecap) — SQLite codegen + has_tclsh85 + --with-tclsh.
#    This role is DECOUPLED from the purecap Tcl used to LINK testfixture.
#    We never use the purecap tclsh for codegen (it may itself hit CHERI bugs).
# ---------------------------------------------------------------------------
HOST_TCLSH=""
for cand in tclsh8.6 tclsh8.7 tclsh; do
    if command -v "$cand" >/dev/null 2>&1; then
        if "$cand" <<<'exit [expr {[info tclversion] < 8.5}]' >/dev/null 2>&1; then
            HOST_TCLSH="$(command -v "$cand")"
            break
        fi
    fi
done
if [ -z "$HOST_TCLSH" ]; then
    echo "ERROR: no host tclsh >= 8.5 found (needed for SQLite codegen + has_tclsh85)."
    echo "       Install tcl8.6 in the build image (the Dockerfile apt-installs it)."
    exit 1
fi
echo "=== Host tclsh for codegen: $HOST_TCLSH ($($HOST_TCLSH <<<'puts [info patchlevel]')) ==="

# ---------------------------------------------------------------------------
# 2. Build purecap Tcl 8.6 (STATIC) against /morello/musl with Morello LLVM.
#    Produces libtcl8.6.a + tcl.h + tclConfig.sh for linking testfixture.
#    Guarded for idempotency (slow). Delete .deps/tcl-purecap to force a rebuild.
# ---------------------------------------------------------------------------
if [ ! -f "$TCL_CONFIG_SH" ] || [ ! -f "${TCL_PREFIX}/lib/libtcl8.6.a" ]; then
    echo "=== Building purecap Tcl 8.6 (static) ==="
    rm -rf "$TCL_PREFIX"
    if [ ! -d "$TCL_SRC_DIR/.git" ]; then
        rm -rf "$TCL_SRC_DIR"
        git clone --depth 1 --branch "$TCL_VERSION_TAG" https://github.com/tcltk/tcl.git "$TCL_SRC_DIR"
    fi

    # ----- Tcl CHERI source fixes (INLINE — build-fixer extends this block) -----
    # Tcl purecap hazards to expect (fix at the Tcl SOURCE, here, via sed/patch —
    # NEVER in the SQLite cherilinux.patch, and NEVER by suppressing CHERI warnings):
    #   * Tcl_Obj.internalRep union mixing `long`/`Tcl_WideInt` with pointers
    #     (ptrAndLongRep / twoPtrValue) — AP02/AP15/AP39 (long is 8B, ptr is 16B).
    #   * tclExecute.c bytecode engine value<->pointer round-trips.
    #   * tclAlloc / tclThreadAlloc object-pool alignment must be >= 16 (AP12/AP36).
    # The build-fixer appends targeted `sed`/`patch` commands here as real compile
    # errors / CHERI warnings surface. Leave this marker in place.
    # ---------------------------------------------------------------------------

    # AP37: TclInitByteCodeObj carves cap-bearing sub-arrays (objArrayPtr Tcl_Obj**,
    # auxDataArrayPtr AuxData*) out of one ckalloc blob at offsets rounded by
    # TCL_ALIGN, which rounds to 8. On purecap a Tcl_Obj* array stored at an
    # 8-aligned (not 16-aligned) offset faults SIGBUS BUS_ADRALN. Round to 16 under
    # purecap. structureSize and the matching `p += TCL_ALIGN(...)` advances both use
    # this one macro, so they stay consistent. (ckalloc is already >=16-aligned:
    # TCL_ALLOCALIGN = 2*sizeof(void*) = 32 on purecap.)
    if ! grep -q 'CHERI_TCL_ALIGN_FIX' "$TCL_SRC_DIR/generic/tclInt.h"; then
        perl -0pi -e 's{#define TCL_ALIGN\(x\) \(\(\(int\)\(x\) \+ 7\) & ~7\)}{/* CHERI_TCL_ALIGN_FIX (AP37): cap-bearing bytecode sub-arrays need 16-byte align */\n#ifdef __CHERI_PURE_CAPABILITY__\n#define TCL_ALIGN(x) (((size_t)(x) + 15) & ~(size_t)15)\n#else\n#define TCL_ALIGN(x) (((int)(x) + 7) & ~7)\n#endif}' "$TCL_SRC_DIR/generic/tclInt.h"
    fi

    # AP37: TclNRExecuteByteCode packs a combined stack in one TclStackAlloc block:
    # a catch stack of ptrdiff_t (8 bytes each) immediately followed by the object
    # stack of Tcl_Obj* (16 bytes each on purecap). initTosPtr is computed as
    # initCatchTop + maxExceptDepth, so when maxExceptDepth is odd the object stack
    # starts 8-misaligned and every Tcl_Obj* PUSH faults SIGBUS BUS_ADRALN. (On
    # conventional targets ptrdiff_t==pointer==8, so it never misaligns.) Round the
    # object-stack start up to sizeof(Tcl_Obj*). The allocation already reserves
    # sizeof(void*) (16) per catch entry while the catch stack only uses 8, so the
    # <=8-byte bump always fits.
    if ! grep -q 'CHERI_TEBC_TOS_ALIGN_FIX' "$TCL_SRC_DIR/generic/tclExecute.c"; then
        perl -0pi -e 's{#define\tinitTosPtr\t\(\(Tcl_Obj \*\*\) \(initCatchTop\+codePtr->maxExceptDepth\)\)}{/* CHERI_TEBC_TOS_ALIGN_FIX (AP37): obj stack must be 16-aligned after catch stack */\n#ifdef __CHERI_PURE_CAPABILITY__\n#define\tinitTosPtr\t((Tcl_Obj **) __builtin_align_up(initCatchTop+codePtr->maxExceptDepth, sizeof(Tcl_Obj *)))\n#else\n#define\tinitTosPtr\t((Tcl_Obj **) (initCatchTop+codePtr->maxExceptDepth))\n#endif}' "$TCL_SRC_DIR/generic/tclExecute.c"
    fi

    (
        cd "$TCL_SRC_DIR/unix"
        make distclean >/dev/null 2>&1 || true
        CC="$CC" \
        CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}" \
        LDFLAGS="${LINK_FLAGS}" \
        ./configure \
            --host=aarch64-linux-musl \
            --prefix="$TCL_PREFIX" \
            --disable-shared --enable-static \
            --disable-load \
            ac_cv_sizeof_void_p=16 \
            ac_cv_sizeof_long=8 \
            ac_cv_sizeof_long_long=8 \
            tcl_cv_sizeof_long=8
        make -j"$NPROC"
        # install-binaries: libtcl8.6.a + tclConfig.sh; install-headers: tcl.h et al.
        make install-binaries install-headers install-libraries
    )
    [ -f "$TCL_CONFIG_SH" ] || { echo "ERROR: purecap tclConfig.sh not produced at $TCL_CONFIG_SH"; exit 1; }
    /morello/bin/morello_elf "${TCL_PREFIX}/lib/libtcl8.6.a" 2>/dev/null || true
    echo "=== purecap Tcl built: $TCL_CONFIG_SH ==="
else
    echo "=== purecap Tcl already built ($TCL_CONFIG_SH) — skipping ==="
fi

# ---------------------------------------------------------------------------
# 3. Configure SQLite (autosetup — NOT autoconf).
#    `./configure` execs autosetup/jimsh0, generates Makefile including main.mk.
#
#    TCL decoupling (load-bearing): we pass --with-tclsh (host) so configure sets
#    HAVE_TCL=1 and codegen uses the host tclsh, and --with-tcl (purecap dir) for
#    the link specs. BUT when --with-tclsh is given, autosetup runs find_tclconfig.tcl
#    with the HOST tclsh, which TRUMPS --with-tcl and makes TCL_CONFIG_SH point at the
#    HOST tclConfig.sh. We therefore OVERRIDE TCL_CONFIG_SH on the make command line
#    below to the PURECAP tclConfig.sh — the testfixture link harvests TCL_LIB_SPEC /
#    TCL_INCLUDE_SPEC / TCL_LIBS by sourcing $(TCL_CONFIG_SH) at build time, so the
#    make-time override fully controls what testfixture links against.
# ---------------------------------------------------------------------------
echo "=== Configuring SQLite for CHERI purecap ==="
export CC
# -Wno-error: let the whole build complete so verify-build.sh enumerates every CHERI
# warning in one pass (index.md guidance). This is NOT -Wno-cheri* (which is prohibited).
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error"
export LDFLAGS="${LINK_FLAGS}"

./configure \
    --host=aarch64-linux-musl \
    --with-tcl="$TCL_PC_DIR" \
    --with-tclsh="$HOST_TCLSH" \
    --disable-readline

# ---------------------------------------------------------------------------
# 4. Build sqlite3 CLI, libsqlite3, and testfixture (the real test target).
#    TCLSH_CMD=host (codegen); TCL_CONFIG_SH=purecap (testfixture link) — see note above.
#    Command-line make vars override the Makefile's own assignments.
# ---------------------------------------------------------------------------
echo "=== Building sqlite3 + libsqlite3 + testfixture for CHERI purecap ==="
make -j"$NPROC" \
    TCLSH_CMD="$HOST_TCLSH" \
    TCL_CONFIG_SH="$TCL_CONFIG_SH" \
    sqlite3 libsqlite3.a testfixture

# ---------------------------------------------------------------------------
# 5. Integrity + purecap verification.
# ---------------------------------------------------------------------------
# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

for BINARY in sqlite3 testfixture; do
    if [ -f "$BINARY" ]; then
        echo "=== $BINARY built ==="
        /morello/bin/morello_elf "$BINARY"
    else
        echo "ERROR: Binary not found at $BINARY"
        exit 1
    fi
done

echo "=== Build succeeded (sqlite3 + testfixture, purecap) ==="
