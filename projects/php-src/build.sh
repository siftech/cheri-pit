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

# php-src — Configure + build for CHERI purecap (Morello).
# Expects to run from the upstream source root OR from the repo root (auto-detects _work/).
set -euo pipefail

if [ -d "_work/php-src" ] && [ ! -f configure.ac ]; then
    cd _work/php-src
fi

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
export CC
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS} -static -all-static"

echo "=== Running buildconf ==="
if [ ! -f configure ]; then
    ./buildconf --force
fi

echo "=== Configuring php-src for CHERI purecap ==="
if [ ! -f Makefile ]; then
    ./configure \
        --disable-all \
        --disable-cgi \
        --disable-phpdbg \
        --disable-fpm \
        --enable-cli \
        --disable-shared \
        --enable-static \
        --without-valgrind \
        --disable-opcache-jit \
        --without-pcre-jit \
        --enable-fiber-asm \
        --disable-zend-signals \
        --enable-pcntl \
        --enable-posix \
        --enable-ctype \
        --enable-tokenizer \
        --enable-filter \
        --enable-calendar \
        --enable-bcmath \
        --enable-session \
        --enable-shmop \
        --enable-phar \
        --enable-sockets \
        --enable-sysvmsg \
        --enable-sysvsem \
        --enable-sysvshm \
        --enable-exif \
        --host=aarch64-linux-musl \
        --build=$(uname -m)-pc-linux-gnu \
        ac_cv_sizeof_void_p=16 \
        ac_cv_sizeof_long=8 \
        ac_cv_sizeof_size_t=8 \
        ac_cv_sizeof_intmax_t=8 \
        ac_cv_sizeof_ssize_t=8 \
        ac_cv_sizeof_ptrdiff_t=8 \
        ac_cv_sizeof_off_t=8 \
        ac_cv_header_execinfo_h=no \
        php_cv_have_stack_limit=yes \
        ac_cv_c_stack_direction=-1 \
        php_cv_align_mm="(size_t)16 (size_t)4 0" \
        php_cv_func_getaddrinfo=yes \
        php_cv_func_copy_file_range=yes \
        php_cv_have__asm_goto=yes

    # No libtool --target pass-through patch here: php-src ships its own libtool 1.5
    # (build/ltmain.sh), whose passthrough list has no --sysroot=* entry to anchor on,
    # and this port links statically, so no shared-library link needs --target.
    # (The 2.4.6-era sed that used to be here never matched this libtool.)
fi

echo "=== Building php-src for CHERI purecap ==="
make -j$(nproc)

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="sapi/cli/php"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
