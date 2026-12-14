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

# httpd 2.4.67 — FULL / DSO CHERI purecap build (Morello).
#
# REOPEN of a hollow port. Differences from the prior (hollow) build:
#   * DYNAMIC binary (dropped -static -all-static) so the purecap musl loader + mod_so work.
#   * --enable-so + the broad feature-module set built as loadable .so (--enable-mods-shared).
#   * all three MPMs (prefork/worker/event) built as loadable mod_mpm_*.so
#     (--with-mpm=event --enable-mpms-shared=all).
#   * make install to a prefix (the Perl Apache::Test suite + apxs need an installed tree).
#   * http2/lua/ldap/brotli explicitly disabled (their purecap libs are not yet ported).
#
# Run from the upstream source root (the scratch tree _work/httpd during a port; the cloned
# source inside the project Dockerfile at reproduction time). Paths are relative to the root.
#
# Set CHERI_CONFIGURE_ONLY=1 to stop right after configure + the libtool fix (fast dry-run gate;
# used by the planner and for flag iteration — never by the Dockerfile or verify-build.sh).
set -euo pipefail

# Tolerate being launched from the repo root (manual convenience); the canonical CWD is the
# source root, as verify-build.sh and the Dockerfile invoke it.
if [ ! -f buildconf ] && [ -d _work/httpd ]; then
    cd _work/httpd
fi

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

PREFIX="/usr/local/apache2"

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
# -Wno-error: surface ALL CHERI warnings without aborting the build, so the build-fixer sees the
# full set and the goal metric is complete. CHERI warnings are never SUPPRESSED (no -Wno-cheri*).
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error"
# DYNAMIC: no -static/-all-static. Pure-C binaries need no rpath on musl purecap (guide); the .so
# modules are found via mod_so/LoadModule against the installed modules dir.
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"
export CPPFLAGS="-I/morello/musl/include"

# AP11: the Morello SDK sysroot makes sizeof(void*)==16; pre-seed the autoconf probes so BOTH
# httpd's configure AND the recursive srclib/apr + srclib/apr-util configures agree. Exported so
# the sub-configures inherit them.
export ac_cv_sizeof_void_p=16
export ac_cv_sizeof_long=8
export ac_cv_sizeof_size_t=8
export ac_cv_header_execinfo_h=no
export apr_cv_mutex_robust_shared=no
export ac_cv_func_setpgrp_void=yes
export ap_cv_void_ptr_lt_long=no

# ============================================================
# Phase 1: Ensure APR 1.7.5 + APR-util 1.6.3 are in srclib/
# (The Dockerfile clones them at repro time; tolerate present OR absent.)
# ============================================================
echo "=== Ensuring APR / APR-util sources in srclib/ ==="
if [ ! -d srclib/apr ]; then
    echo "Cloning APR 1.7.5 into srclib/apr ..."
    git clone --depth=1 --branch=1.7.5 https://github.com/apache/apr.git srclib/apr
fi
if [ ! -d srclib/apr-util ]; then
    echo "Cloning APR-util 1.6.3 into srclib/apr-util ..."
    git clone --depth=1 --branch=1.6.3 https://github.com/apache/apr-util.git srclib/apr-util
fi

# ============================================================
# Phase 2: purecap dependencies (PCRE2 via infra; expat inline; OpenSSL + zlib from sysroot)
# ============================================================
echo "=== Ensuring purecap dependencies ==="

# PCRE2 — core regex. In-sysroot already on this base; build via infra script if absent.
if [ ! -f /morello/musl/lib/libpcre2-8.a ]; then
    echo "Building PCRE2 for purecap ..."
    bash /opt/cheri-deps/build-pcre2.sh
fi

# Expat — required by APR-util XML. Built INLINE here: infra/deps/build-expat.sh has a path bug
# and infra/ is never edited by agents. (AP12/AP36: EXPAT_MALLOC_ALIGNMENT must be 16 on purecap.)
if [ ! -f /morello/musl/lib/libexpat.a ]; then
    echo "Building expat for purecap (inline) ..."
    EXPAT_TAG="R_2_7_4"
    EXPAT_VER="2.7.4"
    EXPAT_TMP="$(mktemp -d)"
    (
        cd "$EXPAT_TMP"
        curl -fsSL "https://github.com/libexpat/libexpat/releases/download/${EXPAT_TAG}/expat-${EXPAT_VER}.tar.gz" | tar xz
        cd "expat-${EXPAT_VER}"
        python3 -c "
from pathlib import Path
p = Path('lib/internal.h')
t = p.read_text()
old = '#define EXPAT_MALLOC_ALIGNMENT sizeof(long long) // largest parser (sub)member'
new = '#if defined(__CHERI_PURE_CAPABILITY__)\n#define EXPAT_MALLOC_ALIGNMENT 16\n#else\n#define EXPAT_MALLOC_ALIGNMENT sizeof(long long) // largest parser (sub)member\n#endif'
if old not in t: raise SystemExit('expected Expat alignment definition not found')
p.write_text(t.replace(old, new, 1))
"
        CC="/morello/llvm/bin/clang" \
        CFLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl --target=aarch64-linux-musl_purecap -rtlib=compiler-rt -O2 -w" \
        LDFLAGS="-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl --target=aarch64-linux-musl_purecap -rtlib=compiler-rt" \
            ./configure --prefix=/morello/musl --host=aarch64-linux-musl --disable-shared --enable-static --without-docbook --without-xmlwf
        make -j"$(nproc)"
        make install
    )
    rm -rf "$EXPAT_TMP"
fi

# OpenSSL (mod_ssl) + zlib (mod_deflate) are expected in the sysroot (deps: openssl, zlib).
OPENSSL_DIR=""
if [ -f /morello/musl/lib/libssl.a ] && [ -f /morello/musl/lib/libcrypto.a ]; then
    OPENSSL_DIR="/morello/musl"
else
    echo "ERROR: purecap OpenSSL not found in /morello/musl — mod_ssl is in scope (deps: openssl)." >&2
    exit 1
fi
if [ ! -f /morello/musl/lib/libz.a ]; then
    echo "ERROR: purecap zlib not found in /morello/musl — mod_deflate is in scope (deps: zlib)." >&2
    exit 1
fi

# ============================================================
# Phase 3: PCRE2 config shim (upstream pcre2-config bakes the wrong, non-purecap prefix)
# ============================================================
echo "=== Creating PCRE2 config shim ==="
mkdir -p .cheri-shims
cat > .cheri-shims/pcre2-config <<'SHIMEOF'
#!/bin/sh
case "$1" in
    --version)    echo "10.45" ;;
    --cflags)     echo "-I/morello/musl/include" ;;
    --libs8)      echo "-L/morello/musl/lib -lpcre2-8" ;;
    --libs-posix) echo "-L/morello/musl/lib -lpcre2-posix -lpcre2-8" ;;
    --libs)       echo "-L/morello/musl/lib -lpcre2-8" ;;
    --prefix)     echo "/morello/musl" ;;
    *)            echo "" ;;
esac
SHIMEOF
chmod +x .cheri-shims/pcre2-config

# ============================================================
# Phase 4: buildconf → generate configure (needs autoconf + libtoolize + python3)
# ============================================================
echo "=== Running buildconf ==="
# APR's buildconf needs the standalone `libtool` binary, not just `libtoolize`.
# Debian splits it into the `libtool-bin` package (installed by the project Dockerfile).
# Assert it here so a standalone run fails fast with a clear message instead of a cryptic
# "buildconf: libtool not found" mid-bootstrap.
if [ ! -f configure ]; then
    command -v libtool >/dev/null 2>&1 || {
        echo "ERROR: 'libtool' binary not found — install Debian package 'libtool-bin' before building (APR buildconf requires it)." >&2
        exit 1
    }
    ./buildconf
fi

# ============================================================
# Phase 5: Configure httpd for CHERI purecap — FULL / DSO
# ============================================================
echo "=== Configuring httpd for CHERI purecap (full/DSO) ==="

CONFIGURE_ARGS=(
    --host=aarch64-linux-musl_purecap
    --prefix="$PREFIX"
    --with-included-apr
    --with-pcre=.cheri-shims/pcre2-config
    --with-expat=/morello/musl

    # DSO: real mod_so + broad feature set as loadable .so
    --enable-so
    --enable-mods-shared=most

    # All three MPMs as loadable mod_mpm_*.so; default/primary = event
    --with-mpm=event
    --enable-mpms-shared=all

    # mod_ssl (sysroot OpenSSL) + mod_deflate (sysroot zlib) as shared
    --with-ssl="$OPENSSL_DIR"
    --enable-ssl=shared
    --with-z=/morello/musl
    --enable-deflate=shared

    # proxy family (shared) — exercises MAP_SHARED balancer/slotmem at runtime
    --enable-proxy=shared
    --enable-proxy-connect=shared
    --enable-proxy-ftp=shared
    --enable-proxy-http=shared
    --enable-proxy-fcgi=shared
    --enable-proxy-scgi=shared
    --enable-proxy-uwsgi=shared
    --enable-proxy-wstunnel=shared
    --enable-proxy-ajp=shared
    --enable-proxy-balancer=shared
    --enable-proxy-express=shared
    --enable-proxy-hcheck=shared

    # MAP_SHARED / feature modules (shared) — the set the hollow port left unexercised
    --enable-slotmem-shm=shared
    --enable-slotmem-plain=shared
    --enable-socache-shmcb=shared
    --enable-socache-dbm=shared
    --enable-watchdog=shared
    --enable-cgi=shared
    --enable-cgid=shared
    --enable-rewrite=shared
    --enable-headers=shared
    --enable-dav=shared
    --enable-dav-fs=shared
    --enable-dav-lock=shared

    # Deferred deps (no purecap lib yet) — each is a follow-on library port
    --disable-http2
    --disable-proxy-http2
    --disable-lua
    --disable-ldap
    --disable-authnz-ldap
    --disable-brotli
    # heartbeat family depends on the (disabled) heartbeat lbmethod shm plumbing
    --disable-heartbeat
    --disable-heartmonitor
    --disable-lbmethod-heartbeat
)

if [ ! -f Makefile ] || [ ! -f include/ap_config_auto.h ]; then
    ./configure \
        "${CONFIGURE_ARGS[@]}" \
        CC="$CC" \
        CFLAGS="$CFLAGS" \
        LDFLAGS="$LDFLAGS" \
        CPPFLAGS="$CPPFLAGS"
fi

# ============================================================
# Phase 6: Libtool passthrough fix (httpd + APR + APR-util all build .so here)
# Libtool's flag whitelist drops --target=* / -rtlib=*, so the wrong (non-purecap) builtins
# get linked. Patch all three generated libtool scripts and assert the patch landed.
# ============================================================
echo "=== Applying libtool passthrough fix ==="
for lt in srclib/apr/libtool srclib/apr-util/libtool libtool; do
    if [ -f "$lt" ]; then
        sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' "$lt"
        grep -q -- '--target=\*' "$lt" || { echo "ERROR: libtool pass-through patch did not apply to $lt" >&2; exit 1; }
    fi
done

if [ "${CHERI_CONFIGURE_ONLY:-0}" = "1" ]; then
    echo "=== CHERI_CONFIGURE_ONLY=1: configure + libtool fix complete, stopping before make ==="
    exit 0
fi

# ============================================================
# Phase 7: Build + install (install is MANDATORY — the Perl suite + apxs run against it)
# ============================================================
echo "=== Building httpd for CHERI purecap ==="
make -j"$(nproc)"

echo "=== Installing httpd to $PREFIX ==="
make install

# Enable the FULL built module set in the installed default conf. In this full-DSO build EVERY
# module is a .so, and the Perl Apache::Test harness mirrors the installed httpd.conf's active
# LoadModule lines (loaded BEFORE its own compiled c-modules). The suite's generated per-area
# configs (proxy.conf, ssl, dav, rewrite, session, ...) use directives like ProxyPass / SSLEngine
# / Dav / RewriteRule and compile mod_test_session.so (which hard-references mod_session's
# ap_hook_session_* symbols at RELOCATION time) UNCONDITIONALLY. On the usual mostly-static Apache
# those modules are built in, so the dependencies are implicit; in an all-DSO server they must be
# LoadModule'd or the server aborts at startup ("Invalid command"/"symbol not found") and Gate A
# runs ZERO tests. The user's decision is to exercise the broad module set, so enable every
# commented module that was built — EXCEPT the two alternate MPMs (exactly one MPM may be active;
# the prefork Gate-A run swaps mpm_event->mpm_prefork in its OWN generated conf). Uncommenting in
# place preserves the default conf's dependency-correct order (mod_proxy before proxy_*,
# mod_cache before cache_*, mod_dav before dav_*, proxy_balancer before lbmethod_*, etc.).
CONF="$PREFIX/conf/httpd.conf"
if [ -f "$CONF" ]; then
    sed -i -E '/^#LoadModule (mpm_prefork_module|mpm_worker_module) /!s|^#(LoadModule .*)|\1|' "$CONF"
    echo "=== LoadModule count now active in installed conf ==="
    grep -cE '^[[:space:]]*LoadModule ' "$CONF"
    echo "=== MPMs active (must be exactly one) ==="
    grep -E '^[[:space:]]*LoadModule mpm' "$CONF" || echo "WARNING: no MPM active"
fi

# Integrity check: no CHERI-warning suppression ever reached the compiler.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# apxs must be installed and must drive the purecap compiler (its config_vars.mk bakes in CC/CFLAGS).
if [ ! -x "$PREFIX/bin/apxs" ]; then
    echo "ERROR: $PREFIX/bin/apxs not installed — the Perl Apache::Test suite needs it." >&2
    exit 1
fi
echo "=== apxs purecap sanity (CC / CFLAGS baked into config_vars.mk) ==="
"$PREFIX/bin/apxs" -q CC || true
"$PREFIX/bin/apxs" -q CFLAGS || true

# Verify the installed binary is a purecap ELF (the shipped artifact).
BINARY="$PREFIX/bin/httpd"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
elif [ -f httpd ]; then
    BINARY="httpd"
    echo "=== Build succeeded (source-tree binary) ==="
    /morello/bin/morello_elf "$BINARY"
elif [ -f .libs/httpd ]; then
    BINARY=".libs/httpd"
    echo "=== Build succeeded (.libs binary) ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: httpd binary not found at $PREFIX/bin/httpd, ./httpd, or ./.libs/httpd"
    exit 1
fi
