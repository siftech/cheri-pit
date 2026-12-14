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

# libxml2 -- FULL test suite on CHERI purecap (Morello hardware).
#
# Runs EVERY test binary under `strace -f` and counts CHERI faults
# (SIGSEGV si_code 0x[abcd] + SIGBUS BUS_ADRALN) -- not just `xmllint --version`
# (the hollow-port defect). The W3C XML Conformance Suite is vendored (pinned URL +
# sha256) so `runxmlconf` runs its ~2000-case conformance gate. Asserts a NONZERO
# test count before trusting a 0-fault result.
#
# Classification of any non-CHERI failure (CHERI-introduced vs pre-existing upstream/
# environment) is done by the test-fixer with a NATIVE same-ref (v2.15.3) oracle built
# through this identical harness -- see projects/libxml2/port-notes.md.
#
# Run from the upstream source root (after build.sh). On Morello:
#   docker run --rm --network=host <image> bash /tmp/test.sh
set -uo pipefail
LOGFILE="libxml2-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Navigate to source root (scratch tree during port, WORKDIR in Dockerfile)
if [ ! -f "CMakeLists.txt" ] && [ -d "_work/libxml2" ]; then
    cd _work/libxml2
fi
ROOT="$(pwd)"
BUILD="build"

if [ ! -f "$BUILD/xmllint" ]; then
    echo "ERROR: $BUILD/xmllint not found -- run projects/libxml2/build.sh first" >&2
    exit 1
fi

# --- Vendor the pinned W3C XML Conformance Suite (for runxmlconf) ------------------------------
XMLCONF_URL="https://www.w3.org/XML/Test/xmlts20130923.tar.gz"
XMLCONF_SHA256="9b61db9f5dbffa545f4b8d78422167083a8568c59bd1129f94138f936cf6fc1f"
if [ ! -f "xmlconf/xmlconf.xml" ]; then
    echo "=== Fetching + verifying W3C conformance suite ($XMLCONF_URL) ==="
    TARBALL="$(mktemp -d)/xmlts.tar.gz"
    curl -fsSL --retry 3 -o "$TARBALL" "$XMLCONF_URL"
    GOT="$(sha256sum "$TARBALL" | awk '{print $1}')"
    if [ "$GOT" != "$XMLCONF_SHA256" ]; then
        echo "ERROR: W3C conformance tarball sha256 mismatch." >&2
        echo "  expected $XMLCONF_SHA256" >&2
        echo "  got      $GOT" >&2
        exit 1
    fi
    tar xzf "$TARBALL" -C "$ROOT"      # extracts ./xmlconf/
    rm -rf "$(dirname "$TARBALL")"
fi
[ -f "xmlconf/xmlconf.xml" ] || { echo "ERROR: xmlconf/xmlconf.xml missing after vendoring" >&2; exit 1; }

echo "=== Testing libxml2 CHERI purecap build (full suite under strace) ==="

TOTAL=0        # total tests observed
PASS=0         # tests that passed
FAULTS=0       # CHERI faults across ALL binaries
RAN_BINS=0     # number of test binaries actually executed
declare -a FAILED_BINS=()

# count_faults <strace-log> -> echoes the CHERI-fault count in that log
# NOTE: on this CHERI-Linux/Morello-musl host strace renders CHERITAG (0xa) SYMBOLICALLY as
# `si_code=SEGV_CPERR` (and other cap faults as SEGV_CHERI*ERR), while CHERIBNDERR/CHERIPERM
# still print as hex 0xc/0xd. A hex-only regex is therefore blind to the single most common
# CHERI fault (tag violations). Match BOTH forms; SEGV_C[A-Z]+ERR cannot match the non-CHERI
# SEGV_MAPERR/SEGV_ACCERR. SIGBUS BUS_ADRALN = 16-byte capability misalignment.
count_faults() {
    grep -cE 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN' "$1" 2>/dev/null || true
}

# run_binary <name> <cwd> -- runs "<build>/<name>" (plus extra args in RUN_ARGS) under strace.
# Sets globals RC (exit code) and adds its fault count to FAULTS. Caller interprets RC.
RUN_ARGS=()
run_binary() {
    local name="$1" cwd="$2"
    local slog="$ROOT/strace-${name}.log"
    local bin="$ROOT/$BUILD/$name"
    if [ ! -x "$bin" ]; then
        echo "WARNING: $name not built -- skipping (feature expected ON for a full port)"
        RC=127
        return
    fi
    echo "--- $name (cwd=$cwd) ---"
    ( cd "$cwd" && strace -f -e trace=none -e signal=sigsegv,sigbus \
        "$bin" "${RUN_ARGS[@]}" ) >"$ROOT/out-${name}.log" 2>"$slog"
    RC=$?
    cat "$ROOT/out-${name}.log"
    local f; f="$(count_faults "$slog")"; f="${f:-0}"
    FAULTS=$((FAULTS + f))
    RAN_BINS=$((RAN_BINS + 1))
    echo "[$name] exit=$RC cheri_faults=$f"
    RUN_ARGS=()
}

# tally_runner <name> -- for the big data-driven runners that print "Total N tests[, M errors]".
# Uses the EXIT CODE as the pass/fail authority (runxmlconf exits 0 on its 5 expected-error
# baseline), and the printed "Total N tests" as the test count.
tally_runner() {
    local name="$1"
    local out="$ROOT/out-${name}.log"
    local n; n="$(grep -oE 'Total [0-9]+ tests' "$out" | tail -1 | grep -oE '[0-9]+' || true)"
    n="${n:-0}"
    if [ "$n" -eq 0 ]; then n=1; fi          # the runner ran but reported no parsable count
    TOTAL=$((TOTAL + n))
    if [ "$RC" -eq 0 ]; then
        PASS=$((PASS + n))
    else
        FAILED_BINS+=("$name(rc=$RC)")
        # credit the tests the runner itself reported as non-erroring
        local e; e="$(grep -oE 'Total [0-9]+ tests, [0-9]+ errors' "$out" | tail -1 | grep -oE '[0-9]+ errors' | grep -oE '[0-9]+' || true)"
        e="${e:-$n}"
        PASS=$((PASS + (n > e ? n - e : 0)))
    fi
}

# tally_binary <name> -- for standalone binaries without a "Total N tests" summary: 1 test each.
tally_binary() {
    local name="$1"
    TOTAL=$((TOTAL + 1))
    if [ "$RC" -eq 0 ]; then PASS=$((PASS + 1)); else FAILED_BINS+=("$name(rc=$RC)"); fi
}

RUNTEST_OUT="$(mktemp -d)"

# --- Data-driven runners (CWD = source root; read ./test and ./result) ------------------------
RUN_ARGS=(--out "$RUNTEST_OUT"); run_binary runtest   "$ROOT"; tally_runner runtest
run_binary runsuite   "$ROOT"; tally_runner runsuite
run_binary runxmlconf "$ROOT"; tally_runner runxmlconf   # needs ./xmlconf (vendored above)

# --- Unit / API test binaries -----------------------------------------------------------------
run_binary testapi     "$ROOT"; tally_binary testapi
run_binary testcatalog "$ROOT"; tally_binary testcatalog
run_binary testchar    "$ROOT"; tally_binary testchar
run_binary testdict    "$ROOT"; tally_binary testdict
run_binary testparser  "$ROOT"; tally_binary testparser
run_binary testrecurse "$ROOT"; tally_binary testrecurse
run_binary testlimits  "$ROOT"; tally_binary testlimits

# --- Module / dlopen path (CWD = build so testModule finds .libs/testdso.so) ------------------
run_binary testModule  "$ROOT/$BUILD"; tally_binary testModule

rm -rf "$RUNTEST_OUT"

echo "=== Results ==="
echo "Binaries executed: $RAN_BINS"
if [ ${#FAILED_BINS[@]} -gt 0 ]; then
    echo "Failing binaries: ${FAILED_BINS[*]}"
fi

# MANDATORY: a 0-fault gate over 0 tests is meaningless -- assert a real surface was exercised.
if [ "$TOTAL" -le 0 ] || [ "$RAN_BINS" -le 0 ]; then
    echo "ERROR: no tests ran (TOTAL=$TOTAL, binaries=$RAN_BINS) -- vacuous gate, refusing to pass." >&2
    exit 1
fi

echo "CHERI_FAULTS: $FAULTS"
echo "CHERI_PIT_TESTS: $PASS/$TOTAL"

if [ "$FAULTS" -gt 0 ]; then
    echo "ERROR: $FAULTS CHERI fault(s) detected across the suite" >&2
    exit 1
fi
if [ "$PASS" -lt "$TOTAL" ]; then
    echo "ERROR: $((TOTAL - PASS)) test(s) failed (classify vs the native same-ref oracle)" >&2
    exit 1
fi

echo "=== Tests complete: $PASS/$TOTAL passed, 0 CHERI faults ==="
