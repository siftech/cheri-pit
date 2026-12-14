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

# openssh-portable — Test CHERI purecap build (Morello).
# Run from the OpenSSH source/build root with NO arguments.
#
# REOPEN harness. The prior hollow test.sh ran a single fail-stop `make tests` (which aborts at the
# first crashing test via `|| exit $?`), with NO syscall tracer, so its "19 passing / 0 faults" was a
# unit-tests-only sliver with a vacuous fault gate. This version instead runs the FULL make-tests
# surface with EACH test in its OWN process so one crash cannot mask the rest, traces every test with
# `strace -f` for a REAL per-test CHERI-fault gate (si_code=0x[abcd] + BUS_ADRALN), parses results from
# OpenSSH's exact output strings, and asserts a NONZERO test count.
#
# NATIVE ORACLE (test-fixer responsibility, NOT done here): a strace CHERI-fault here cannot by itself
# be blamed on CHERI — some OpenSSH regress tests fail on container/env quirks. The test-fixer MUST
# build a NATIVE same-ref (non-purecap musl-or-glibc) build of THIS ref through this identical harness
# and diff the failure sets to separate genuine CHERI faults from env-dependent regress failures.
set -uo pipefail

# ---- Locate the build tree ----------------------------------------------------------------
if [ -f ssh ] && [ -f Makefile ] && [ -d regress ]; then
    SRC_DIR="$(pwd)"
elif [ -d _work/openssh-portable ] && [ -f _work/openssh-portable/ssh ]; then
    SRC_DIR="$(cd _work/openssh-portable && pwd)"
else
    echo "ERROR: cannot find OpenSSH build tree — run projects/openssh-portable/build.sh first" >&2
    exit 1
fi
cd "$SRC_DIR"

LOGFILE="openssh-test.log"
: > "$LOGFILE"
exec > >(tee -a "$LOGFILE") 2>&1

BINARY="ssh"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run build.sh first"
    exit 1
fi

echo "=== Testing openssh-portable CHERI purecap build ==="
echo "Binary: $(./ssh -V 2>&1)"

REG="$SRC_DIR/regress"
OBJ="$REG"                      # in-tree build: srcdir == builddir, so OBJ == .CURDIR == .OBJDIR
TRACEDIR="$SRC_DIR/.cheri-traces"
rm -rf "$TRACEDIR"; mkdir -p "$TRACEDIR"

# ---- Hermetic prerequisites (idempotent) --------------------------------------------------
# Privsep user configured at build time (--with-privsep-user=sshd) MUST exist, and PRIVSEP_PATH
# (/var/empty) must be mode 755 root, or sshd aborts before any connection test.
if ! id sshd >/dev/null 2>&1; then
    useradd -r -s /usr/sbin/nologin -d /var/empty sshd 2>/dev/null \
        || adduser -S -H -s /sbin/nologin sshd 2>/dev/null || true
fi
mkdir -p /var/empty
chown root:root /var/empty 2>/dev/null || true
chmod 755 /var/empty 2>/dev/null || true
# Loopback must be up for the forking connection tests.
ip link set lo up 2>/dev/null || ifconfig lo up 2>/dev/null || true
# OBJ lives inside the source tree; StrictModes rejects group/world-writable parents. Allow the
# forking tests to run in a container without re-permissioning the whole tree.
export TEST_SSH_UNSAFE_PERMISSIONS=1

# ---- Build the regress helpers + unit-test binaries (NOT built by build.sh) ---------------
# These are prerequisites of the make test targets; build them up-front so the manual per-test
# loop below has them. This does NOT run any test.
echo "=== Building regress helpers and unit-test binaries ==="
make regress-prep regress-binaries regress-unit-binaries >/dev/null 2>&1 || \
    make regress-prep regress-binaries regress-unit-binaries || true

# ---- Common environment for test-exec.sh (mirrors the parent Makefile's regress invocation) --
export TEST_SHELL="${TEST_SHELL:-/bin/sh}"
export PATH="$SRC_DIR:$PATH"
export TEST_SSH_SSH="$SRC_DIR/ssh"
export TEST_SSH_SSHD="$SRC_DIR/sshd"
export TEST_SSH_SSHD_SESSION="$SRC_DIR/sshd-session"
export TEST_SSH_SSHAGENT="$SRC_DIR/ssh-agent"
export TEST_SSH_SSHADD="$SRC_DIR/ssh-add"
export TEST_SSH_SSHKEYGEN="$SRC_DIR/ssh-keygen"
export TEST_SSH_SSHKEYSCAN="$SRC_DIR/ssh-keyscan"
export TEST_SSH_SCP="$SRC_DIR/scp"
export TEST_SSH_SFTP="$SRC_DIR/sftp"
export TEST_SSH_SFTPSERVER="$SRC_DIR/sftp-server"
export TEST_SSH_SSHPKCS11HELPER="$SRC_DIR/ssh-pkcs11-helper"
export TEST_SSH_PKCS11_HELPER="$SRC_DIR/ssh-pkcs11-helper"
export TEST_SSH_SK_HELPER="$SRC_DIR/ssh-sk-helper"
export TEST_SSH_MODULI_FILE="$SRC_DIR/moduli"
export TEST_ENV="MALLOC_OPTIONS="
# Do NOT set TEST_SSH_QUIET: test-exec.sh prints "ok <tid>" only when it is unset/non-"yes".

PASS=0; FAIL=0; SKIP=0; TOTAL=0; FAULTS=0
FAILED_LIST=""; SKIP_LIST=""; FAULT_LIST=""

# count_faults <tracefile> -> echoes number of CHERI faults (TAG/SEAL/BNDERR/PERM + cap-misalign)
count_faults () {
    grep -cE 'SIGSEGV \{[^}]*si_code=0x[abcd]|SIGBUS \{[^}]*BUS_ADRALN' "$1" 2>/dev/null || echo 0
}

# run_traced <name> <command...> : run one test in its own process under strace, record faults + rc
run_traced () {
    local name="$1"; shift
    local tf="$TRACEDIR/$name.strace"
    echo "--- run $name ---"
    strace -f -e trace=none -e signal=sigsegv,sigbus -o "$tf" "$@"
    local rc=$?
    local f; f=$(count_faults "$tf"); f=${f//[^0-9]/}; : "${f:=0}"
    if [ "$f" -gt 0 ]; then
        FAULTS=$((FAULTS + f)); FAULT_LIST="$FAULT_LIST $name($f)"
        echo "CHERI_FAULT: $name faults=$f"
    fi
    return "$rc"
}

# ---- 1) File tests t1..t12 (report via make exit status only; one make process each) --------
echo "=== File tests (t1..t12) ==="
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do
    TOTAL=$((TOTAL + 1))
    if run_traced "file-t$n" make -C "$SRC_DIR" \
            .CURDIR="$REG" .OBJDIR="$OBJ" OBJ="$OBJ" BUILDDIR="$SRC_DIR" \
            TEST_SSH_SSH="$TEST_SSH_SSH" TEST_SSH_SSHKEYGEN="$TEST_SSH_SSHKEYGEN" \
            -f "$REG/Makefile" "t$n"; then
        PASS=$((PASS + 1)); echo "ok file-t$n"
    else
        FAIL=$((FAIL + 1)); FAILED_LIST="$FAILED_LIST file-t$n"; echo "failed file-t$n"
    fi
done

# ---- 2) LTESTS: the 89-script integration suite, each isolated via test-exec.sh -------------
# The two agent-getpeereid / agent-ptrace tests self-skip when run as root (SKIPPED:).
echo "=== LTESTS (integration, isolated per test) ==="
LTESTS="connect proxy-connect sshfp-connect connect-privsep connect-uri proto-version \
proto-mismatch exit-status exit-status-signal envpass transfer banner rekey dhgex stderr-data \
stderr-after-eof broken-pipe try-ciphers yes-head login-timeout agent agent-getpeereid \
agent-timeout agent-ptrace agent-subprocess keyscan keygen-change keygen-comment keygen-convert \
keygen-knownhosts keygen-moduli keygen-sshfp key-options scp scp3 scp-uri sftp sftp-chroot \
sftp-cmds sftp-badcmds sftp-batch sftp-glob sftp-perm sftp-uri reconfigure dynamic-forward \
forwarding multiplex reexec brokenkeys sshcfgparse cfgparse cfgmatch cfgmatchlisten percent \
addrmatch localcommand forcecommand portnum keytype kextype cert-hostkey cert-userkey host-expand \
keys-command forward-control integrity krl multipubkey limit-keytype hostkey-agent hostkey-rotate \
principals-command cert-file cfginclude servcfginclude allow-deny-users authinfo sshsig knownhosts \
knownhosts-command agent-restrict hostbased channel-timeout connection-timeout match-subsystem \
agent-pkcs11-restrict agent-pkcs11-cert penalty penalty-expire"

for t in $LTESTS; do
    TOTAL=$((TOTAL + 1))
    tf="$TRACEDIR/ltest-$t.strace"
    out="$TRACEDIR/ltest-$t.out"
    strace -f -e trace=none -e signal=sigsegv,sigbus -o "$tf" \
        env SUDO="" "$TEST_SHELL" "$REG/test-exec.sh" "$OBJ" "$REG/$t.sh" > "$out" 2>&1
    rc=$?
    f=$(count_faults "$tf"); f=${f//[^0-9]/}; : "${f:=0}"
    if [ "$f" -gt 0 ]; then
        FAULTS=$((FAULTS + f)); FAULT_LIST="$FAULT_LIST $t($f)"; echo "CHERI_FAULT: $t faults=$f"
    fi
    # Honest parse of OpenSSH's own strings: SKIPPED: => skip; `failed <tid>` or rc!=0 => fail.
    if grep -q '^SKIPPED:' "$out"; then
        SKIP=$((SKIP + 1)); SKIP_LIST="$SKIP_LIST $t"; echo "skip $t"
    elif [ "$rc" -eq 0 ] && ! grep -qE '^failed |^FATAL: ' "$out"; then
        PASS=$((PASS + 1)); echo "ok $t"
    else
        FAIL=$((FAIL + 1)); FAILED_LIST="$FAILED_LIST $t"; echo "failed $t"
        sed -n '1,40p' "$out"
    fi
done

# ---- 3) Unit tests (~10-11 C binaries, run directly, exit status authoritative) ------------
echo "=== Unit tests ==="
U="$OBJ/unittests"
run_unit () {
    local name="$1"; shift
    local bin="$1"; shift
    [ -x "$bin" ] || { echo "MISSING unit binary: $bin"; FAIL=$((FAIL + 1)); TOTAL=$((TOTAL + 1)); \
        FAILED_LIST="$FAILED_LIST unit-$name"; return; }
    TOTAL=$((TOTAL + 1))
    if run_traced "unit-$name" "$bin" "$@"; then
        PASS=$((PASS + 1)); echo "ok unit-$name"
    else
        FAIL=$((FAIL + 1)); FAILED_LIST="$FAILED_LIST unit-$name"; echo "failed unit-$name"
    fi
}
run_unit sshbuf     "$U/sshbuf/test_sshbuf"
run_unit sshkey     "$U/sshkey/test_sshkey"       -d "$REG/unittests/sshkey/testdata"
run_unit sshsig     "$U/sshsig/test_sshsig"       -d "$REG/unittests/sshsig/testdata"
run_unit authopt    "$U/authopt/test_authopt"     -d "$REG/unittests/authopt/testdata"
run_unit bitmap     "$U/bitmap/test_bitmap"
run_unit conversion "$U/conversion/test_conversion"
run_unit kex        "$U/kex/test_kex"
run_unit hostkeys   "$U/hostkeys/test_hostkeys"   -d "$REG/unittests/hostkeys/testdata"
run_unit match      "$U/match/test_match"
run_unit misc       "$U/misc/test_misc"
[ -x "$U/utf8/test_utf8" ] && run_unit utf8 "$U/utf8/test_utf8"

# ---- Report -------------------------------------------------------------------------------
echo "=========================================================="
echo "RESULTS: passed=$PASS failed=$FAIL skipped=$SKIP total=$TOTAL"
[ -n "$FAILED_LIST" ] && echo "FAILED:$FAILED_LIST"
[ -n "$SKIP_LIST" ]   && echo "SKIPPED:$SKIP_LIST"
[ -n "$FAULT_LIST" ]  && echo "CHERI_FAULT_TESTS:$FAULT_LIST"
echo "CHERI_FAULTS: $FAULTS"

# Assert a NONZERO test count — a 0-fault gate over 0 tests is meaningless.
if [ "$TOTAL" -lt 100 ]; then
    echo "ERROR: ran only $TOTAL tests — expected ~111 (12 file + 89 LTESTS + ~10 unit). Harness is not exercising the full surface."
    exit 1
fi

# verify-test.sh computes the goal metric from this line (failing tests + CHERI faults).
echo "CHERI_PIT_TESTS: $PASS/$TOTAL"

if [ "$FAULTS" -gt 0 ]; then
    echo "ERROR: $FAULTS CHERI fault(s) detected across the suite"
    exit 1
fi

echo "=== Tests complete ==="
