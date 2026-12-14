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

# openssh-portable — Configure + build for CHERI purecap (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time). Paths must be relative to the root.
#
# Dependencies: purecap libcrypto/libssl (OpenSSL) and libz (zlib) are PRE-INSTALLED into the
# Morello sysroot (/morello/musl) by the project Dockerfile via the shared /opt/cheri-deps
# providers (build-dep.sh openssl / build-dep.sh zlib). This script does NOT rebuild them —
# the Dockerfile owns dependency installation; here we just point configure at the sysroot.
set -euo pipefail

# Locate the OpenSSH source tree. When run from a Dockerfile the cwd IS the
# source; during development it lives under _work/.
if [ -f configure.ac ] && grep -q 'AC_INIT.*OpenSSH' configure.ac 2>/dev/null; then
    SRC_DIR="$(pwd)"
elif [ -d _work/openssh-portable ] && [ -f _work/openssh-portable/configure.ac ]; then
    SRC_DIR="$(cd _work/openssh-portable && pwd)"
else
    echo "ERROR: cannot find OpenSSH source tree" >&2; exit 1
fi
cd "$SRC_DIR"

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
# Kernel UAPI headers (<linux/*.h>, <asm/*.h>) are NOT in the musl sysroot but ARE in the base
# image at /morello/usr/include. -idirafter searches it AFTER the sysroot, so musl's own headers
# still take precedence. REQUIRED for the seccomp_filter sandbox: configure's PR_SET_NO_NEW_PRIVS
# and SECCOMP_MODE_FILTER probes #include <linux/prctl.h> / <linux/seccomp.h>; without this path
# the seccomp sandbox configure check fails ("seccomp_filter sandbox requires PR_SET_NO_NEW_PRIVS")
# and would force a downgrade. Keeping seccomp is the user's REOPEN decision.
KERNEL_UAPI="-idirafter /morello/usr/include"
LINK_FLAGS="-fuse-ld=lld ${PURECAP_FLAGS}"

SYSROOT=/morello/musl

export CC
# -Wno-error: surface ALL CHERI warnings at once without stopping the build; the integrity
# check below still fails the build if any -Wno-cheri* suppression ever reaches the compiler.
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error ${KERNEL_UAPI}"
# -L. -Lopenbsd-compat/ so the regress unit-test binaries can resolve -lssh / -lopenbsd-compat.
export LDFLAGS="-L. -Lopenbsd-compat/ ${LINK_FLAGS}"

# Sanity: the purecap crypto/zlib libs MUST already be in the sysroot (Dockerfile installs them).
for L in libcrypto.a libssl.a libz.a; do
    if [ ! -f "${SYSROOT}/lib/${L}" ]; then
        echo "ERROR: ${SYSROOT}/lib/${L} missing — the Dockerfile must install it via /opt/cheri-deps/build-dep.sh before build.sh runs." >&2
        exit 1
    fi
done

echo "=== Configuring openssh-portable for CHERI purecap ==="

# After a fresh git checkout, m4/*.m4 may have timestamps newer than configure (git writes files
# in directory order). Touch configure's m4 so the staleness check does not demand autoreconf.
find . -name '*.m4' -exec touch -r configure {} +

# Idempotency: configure is slow; only re-run when the tree is not yet configured. configure
# writes config.status/Makefile/config.h last, so gating on Makefile+config.h is safe on a retry.
if [ ! -f Makefile ] || [ ! -f config.h ]; then
    ./configure \
        --host=aarch64-linux-musl \
        --with-ssl-dir="${SYSROOT}" \
        --with-zlib="${SYSROOT}" \
        --without-zlib-version-check \
        --without-openssl-header-check \
        --with-sandbox=seccomp_filter \
        --disable-pkcs11 \
        --without-security-key-builtin \
        --without-pam \
        --without-selinux \
        --without-kerberos5 \
        --without-libedit \
        --disable-strip \
        --with-privsep-user=sshd \
        --with-privsep-path=/var/empty \
        ac_cv_sizeof_void_p=16 \
        ac_cv_sizeof_long=8 \
        ac_cv_sizeof_long_int=8 \
        ac_cv_sizeof_size_t=8 \
        ac_cv_sizeof_short_int=2 \
        ac_cv_sizeof_int=4 \
        ac_cv_header_execinfo_h=no
fi

echo "=== Building openssh-portable for CHERI purecap ==="
make -j"$(nproc)"

# Integrity check: scan the build log's compiler invocation lines only.
# Cannot self-match because a script's own 'grep -Wno-cheri ...' source line
# does not begin with a compiler driver. '^ERROR:' is excluded defensively
# so a tee'd error line from a prior run cannot re-trigger.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify every produced binary is purecap. The Makefile TARGETS builds all 13 programs; with
# --disable-pkcs11 ssh-pkcs11-helper is built as a stub but must still be a valid purecap ELF.
echo "=== Verifying purecap ELF ==="
BINARIES="ssh sshd sshd-session ssh-add ssh-agent ssh-keygen ssh-keyscan ssh-keysign ssh-pkcs11-helper ssh-sk-helper scp sftp sftp-server"
for BINARY in $BINARIES; do
    if [ -f "$BINARY" ]; then
        echo "--- $BINARY ---"
        /morello/bin/morello_elf "$BINARY"
    else
        echo "ERROR: Binary not found at $BINARY"
        exit 1
    fi
done

echo "=== Build succeeded ==="
