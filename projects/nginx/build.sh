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

# nginx — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
set -euo pipefail
LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

# ---------------------------------------------------------------------------
# Dependencies: PCRE2, zlib, and OpenSSL are pre-built in the Morello musl
# sysroot (/morello/musl/lib/libpcre2-8.a, libz.a, libssl.a, libcrypto.a).
# No separate dependency build step is needed. The comprehensive module set
# below (http_v2, stream, stream_ssl, mail, mail_ssl) links ONLY against these
# same four libraries — ssl/crypto (TLS + HPACK/ALPN), zlib (gzip/HPACK), pcre2
# (regex). No new -l flags are required beyond those already in --with-ld-opt.
# ---------------------------------------------------------------------------

echo "=== Verifying purecap dependencies in sysroot ==="
for lib in libpcre2-8.a libz.a libssl.a libcrypto.a; do
    if [ ! -f "/morello/musl/lib/$lib" ]; then
        echo "ERROR: Required library $lib not found in /morello/musl/lib/"
        exit 1
    fi
    echo "  OK: /morello/musl/lib/$lib"
done

# ---------------------------------------------------------------------------
# AP11 fix: Patch auto/types/sizeof to accept 16-byte pointers (CHERI caps).
# nginx's configure script only handles 4 and 8 byte types in its case
# statement; 16-byte void* causes "can not detect void * size" and aborts.
# This patch adds the 16) case before the *) default.
# ---------------------------------------------------------------------------
echo "=== Patching auto/types/sizeof for 16-byte CHERI pointers (AP11) ==="
if ! grep -q '16)' auto/types/sizeof; then
    sed -i '/^    8)$/,/^    ;;$/{
        /^    ;;$/a\
\
    16)\
        ngx_max_value=9223372036854775807LL\
        ngx_max_len='"'"'(sizeof("-9223372036854775808") - 1)'"'"'\
    ;;
    }' auto/types/sizeof
    echo "  Patched: added 16) case to auto/types/sizeof"
else
    echo "  Already patched: auto/types/sizeof has 16) case"
fi

echo "=== Configuring nginx for CHERI purecap ==="

# nginx uses its own configure system (auto/configure), not autoconf.
# Key adaptations for CHERI purecap:
#   --with-cc            : use the Morello Clang
#   --with-cc-opt        : purecap flags + CHERI warnings + musl compat
#   --with-ld-opt        : purecap linker flags (links pcre2/ssl/crypto/z)
#   --with-http_ssl_module : enable HTTPS (OpenSSL from sysroot)
#   --with-pcre          : use system PCRE2 (from sysroot)
#
# COMPREHENSIVE MODULE SET (full-port re-open, 2026-10-23):
# The modules below are the scout's full safe-to-add set — every --with module
# whose dependency is already in the purecap sysroot (openssl/zlib/pcre2/pthread).
# They unblock the ~315 test files that skip today purely because the module was
# not compiled. EXCLUDED on purpose (do NOT add): http_v3/QUIC (scope), xslt
# (needs libxml2+libxslt), image_filter (needs libgd), geoip (needs libGeoIP),
# perl (needs a purecap embedded libperl — host perl is native). See port-notes
# section "Full-Port Re-open — Phase 1 Scout Findings" for the full flag map.
#
# stream/http_v2/mail add NO new link dependencies: stream_ssl/mail_ssl use the
# already-linked -lssl -lcrypto; http_v2 HPACK/ALPN use the already-linked -lz
# and -lssl; --with-threads uses libpthread (already in the sysroot). The
# --with-ld-opt list (-lpcre2-8 -lssl -lcrypto -lz) is therefore unchanged.
#
# NOTE (build-fixer): objs/Makefile is cached by the `if [ ! -f objs/Makefile ]`
# guard below. If you CHANGE this configure flag set (add/remove a module), you
# MUST `rm -rf objs` first — otherwise a stale minimal Makefile from a previous
# flag set is silently reused and the new modules never get built.

if [ ! -f objs/Makefile ]; then
    ./auto/configure \
        --prefix=/opt/nginx \
        --with-http_ssl_module \
        --with-pcre \
        --with-http_v2_module \
        --with-stream \
        --with-stream_ssl_module \
        --with-stream_realip_module \
        --with-stream_ssl_preread_module \
        --with-mail \
        --with-mail_ssl_module \
        --with-threads \
        --with-http_realip_module \
        --with-http_addition_module \
        --with-http_sub_module \
        --with-http_dav_module \
        --with-http_flv_module \
        --with-http_mp4_module \
        --with-http_gunzip_module \
        --with-http_gzip_static_module \
        --with-http_auth_request_module \
        --with-http_random_index_module \
        --with-http_secure_link_module \
        --with-http_degradation_module \
        --with-http_slice_module \
        --with-http_stub_status_module \
        --with-cc="$CC" \
        --with-cc-opt="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-sign-compare -Wno-unused-parameter" \
        --with-ld-opt="-fuse-ld=lld ${PURECAP_FLAGS} -lpcre2-8 -lssl -lcrypto -lz"
fi

echo "=== Building nginx for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="objs/nginx"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
