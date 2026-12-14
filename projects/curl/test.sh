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

# curl — Test CHERI purecap build (Morello). COMPREHENSIVE runtests.pl harness.
#
# Runs the ENTIRE curl runtests.pl suite (NO hardcoded test-number subset, no skips, no
# assertion edits, no `|| true` swallow) against the purecap curl + purecap test-server
# bundles, then decides pass/fail with explicit gates:
#
#   1. Anti-vacuous : the suite really ran (considered >= CONSIDERED_FLOOR AND ran > 0).
#                     The prior hollow port ran 13 of ~1968 tests; this gate makes that FAIL.
#   2. RUN-FLOOR    : enough tests actually EXECUTED (ran >= RUN_FLOOR). With SSL+zlib enabled
#                     and stunnel4 present, hundreds run. A silent mass-skip (a backend not
#                     built, stunnel missing, servers not found) drops `ran` and FAILS here.
#   3. CHERI faults : no CHERI-fault signature in the suite log (cheap text backstop).
#   4. strace smoke : run smoke.sh (TLS + gzip + file:// transfer) under strace, FAIL on any
#                     si_code=0x[abcd] / BUS_ADRALN — a NON-vacuous gate over the real TLS +
#                     compression transfer paths (the prior port straced only `curl --version`).
#   5. strace suite : run a representative protocol-spanning subset of runtests.pl under strace
#                     so a CHERI fault INSIDE a real test transfer is caught directly.
#   6. Allowlist    : every FAILING test must be a documented, oracle-proven non-CHERI failure
#                     (fails on a NATIVE same-ref curl 8.20.0 build too — see Phase 5 notes).
#
# runtests.pl's own exit code is non-zero whenever any allowlisted (non-CHERI) test fails, so we
# must NOT gate on it directly; we capture it and evaluate the gates below.
set -euo pipefail

# Support running from workspace root (verify-test.sh) or from source tree (Dockerfile)
if [ ! -f CMakeLists.txt ] && [ -d "_work/curl" ]; then
    cd "_work/curl"
fi
ORIG_DIR="$(pwd)"
LOGFILE="$ORIG_DIR/curl-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

BINARY="build/src/curl"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run projects/curl/build.sh first"
    exit 1
fi
CURL_ABS="$ORIG_DIR/$BINARY"

# ---------------------------------------------------------------------------
# Tunables. The test-fixer MUST finalize RUN_FLOOR from the FIRST clean comprehensive
# run (a small margin below the measured executed-test count) and re-confirm the parse.
# Do NOT lower them to accommodate a regression.
# ---------------------------------------------------------------------------
# Finalized from the first clean oracle-classified run (test-fixer, 2026-11-10):
#   considered = 1962 (stable across purecap & native oracle), executed (ran) = 1508 purecap /
#   1527 native. RUN_FLOOR sits a margin below the measured executed count so a mass-skip
#   (a backend not built, stunnel4 missing, the server bundle not found) FAILS the gate, while
#   normal SSL-server-start timing variance (~20 tests) does not. Losing the whole SSL test
#   class (~139 tests) drops `ran` to ~1369 < 1400 and correctly fails. Do NOT lower to mask a
#   regression. The prior hollow HTTP-only state ran ~13.
RUN_FLOOR="${CURL_RUN_FLOOR:-1400}"          # executed (non-skipped) tests must be >= this
CONSIDERED_FLOOR="${CURL_CONSIDERED_FLOOR:-1900}"  # considered (ran+skipped) must be >= this
JOBS="${CURL_TEST_JOBS:-$(nproc)}"

# Representative protocol-spanning subset run UNDER strace (gate 5). Keyword-selected so it stays
# stable across the sparse test-number space: FTP exercises the control/data split, the others the
# newly-enabled protocol handlers. The TLS + zlib transfer paths are covered by smoke.sh (gate 4).
# The test-fixer may refine this list; it is a fault detector, so individual test pass/fail here
# does not matter — only curl's CHERI faults are counted.
STRACE_KEYWORDS="${CURL_STRACE_KEYWORDS:-HTTP FTP IMAP POP3 SMTP}"

# ---------------------------------------------------------------------------
# ALLOWLIST — failing test NUMBERS proven NON-CHERI by the native same-ref oracle
# (curl 8.20.0 built with the same configure minus the purecap toolchain fails/skiplists
# them too). A failing test NOT listed here fails gate 6. PLACEHOLDER: the test-fixer
# populates this from the oracle diff (purecap-only failures are real CHERI bugs to FIX,
# not to allowlist). Format: ALLOWLIST_REASON[<testnum>]="reason".
# ---------------------------------------------------------------------------
declare -A ALLOWLIST_REASON=(
  # Populated by the test-fixer (2026-11-10) from the native same-ref oracle diff. A NATIVE
  # curl 8.20.0 built at the SAME ref with the SAME CMake options (minus the purecap toolchain:
  # host gcc + host OpenSSL/zlib) fails EXACTLY these 9 tests too — they are build-configuration /
  # documentation checks, NOT CHERI faults. (Purecap-only failures are FIXED at the root, not
  # allowlisted: test 3214's struct-size budgets were made capability-aware in unit3214.c.)
  ["1013"]="oracle: native same-ref build fails too. Compares curl --version protocols with curl-config --protocols; curl-config is not generated/compared identically in this static CMake build config. Build-config, not CHERI."
  ["1014"]="oracle: native same-ref build fails too. curl --version vs curl-config --features. Build-config, not CHERI."
  ["1022"]="oracle: native same-ref build fails too. curl --version vs curl-config --version. Build-config, not CHERI."
  ["1023"]="oracle: native same-ref build fails too. curl --version vs curl-config --vernum. Build-config, not CHERI."
  ["1139"]="oracle: native same-ref build fails too. Verifies every libcurl option has a man page; docs are disabled (BUILD_LIBCURL_DOCS=OFF). Build-config, not CHERI."
  ["1140"]="oracle: native same-ref build fails too. Verifies the nroff of man pages; docs disabled. Build-config, not CHERI."
  ["1173"]="oracle: native same-ref build fails too. Man page syntax checks; docs disabled. Build-config, not CHERI."
  ["1177"]="oracle: native same-ref build fails too. Checks feature names and CURL_VERSION_* in lib vs docs are in sync; docs disabled. Build-config, not CHERI."
  ["1477"]="oracle: native same-ref build fails too. Checks error codes in headers vs libcurl-errors.3 are in sync; docs disabled. Build-config, not CHERI."
)

echo "=== Testing curl CHERI purecap build (comprehensive) ==="
"$CURL_ABS" --version

# ---------------------------------------------------------------------------
# Make the purecap test-harness bundles discoverable by runtests.pl. From tests/ the
# harness looks for ./server/servers, ./libtest/libtests, ./unit/units (globalconfig.pm
# SRVDIR/LIBDIR/UNITDIR). CMake builds them under build/tests/<dir>/. Symlink each.
# ---------------------------------------------------------------------------
link_bundle() { # <subdir> <bundle-name>
    local sub="$1" name="$2"
    local built="$ORIG_DIR/build/tests/$sub/$name"
    local dest="$ORIG_DIR/tests/$sub/$name"
    if [ -f "$built" ]; then
        mkdir -p "$ORIG_DIR/tests/$sub"
        ln -sf "$built" "$dest"
        echo "  linked tests/$sub/$name -> $built"
    else
        echo "  WARNING: built bundle $built missing (its tests will skip)"
    fi
}
link_bundle server servers
link_bundle libtest libtests
link_bundle unit units

# curlinfo reports curl's COMPILE-TIME-disabled features (CURL_DISABLE_*) to runtests.pl.
# The runner finds it at ../src/curlinfo (globalconfig.pm $CURLINFO) — NOT overridden by -c —
# but CMake builds it under build/src/. Without it, disabled protocols (LDAP, etc.) are not
# detected and their tests run and FALSELY fail. Symlink build/src/curlinfo -> src/curlinfo.
if [ -f "$ORIG_DIR/build/src/curlinfo" ]; then
    mkdir -p "$ORIG_DIR/src"
    ln -sf "$ORIG_DIR/build/src/curlinfo" "$ORIG_DIR/src/curlinfo"
    echo "  linked src/curlinfo -> build/src/curlinfo"
else
    echo "  WARNING: build/src/curlinfo missing (disabled-feature detection degraded)"
fi

# ---------------------------------------------------------------------------
# Run the FULL suite. Capture output + exit code WITHOUT aborting (set -e) so the gates
# below decide pass/fail. This is NOT a `|| true` swallow — the gates are authoritative.
# ---------------------------------------------------------------------------
RUNLOG="$ORIG_DIR/curl-runtests.log"
: > "$RUNLOG"
echo "=== Running the FULL curl runtests.pl suite (-j$JOBS) ==="
runtests_rc=0
( cd tests && perl runtests.pl -a -n -j"$JOBS" -c "$CURL_ABS" ) > "$RUNLOG" 2>&1 || runtests_rc=$?
echo "(runtests.pl raw exit code: ${runtests_rc})"

# Normalize (strip ANSI, CR->LF) for parsing.
CLEAN="$ORIG_DIR/curl-runtests-clean.log"
sed -r 's/\x1b\[[0-9;]*[mGKH]//g; s/\r/\n/g' "$RUNLOG" > "$CLEAN"

# ---------------------------------------------------------------------------
# Parse the runner's AUTHORITATIVE summary (runtests.pl):
#   "TESTDONE: <all> tests were considered during N seconds."   -> considered = ran + skipped
#   "TESTINFO: <n> tests were skipped due to these restraints:"  -> skipped
#   "TESTDONE: <ok> tests out of <total> reported OK: P%"         -> passed=ok, executed=total
#   "TESTFAIL: These test cases failed: <list>"                   -> failing test numbers
# ---------------------------------------------------------------------------
considered="$(grep -oE 'TESTDONE: [0-9]+ tests were considered' "$CLEAN" | grep -oE '[0-9]+' | tail -1 || true)"
skipped="$(grep -oE 'TESTINFO: [0-9]+ tests were skipped' "$CLEAN" | grep -oE '[0-9]+' | tail -1 || true)"
ok="$(grep -oE 'TESTDONE: [0-9]+ tests out of [0-9]+ reported OK' "$CLEAN" | grep -oE '[0-9]+' | sed -n '1p' | tail -1 || true)"
ran="$(grep -oE 'TESTDONE: [0-9]+ tests out of [0-9]+ reported OK' "$CLEAN" | grep -oE '[0-9]+' | sed -n '2p' | tail -1 || true)"
considered="${considered:-0}"; skipped="${skipped:-0}"; ok="${ok:-0}"; ran="${ran:-0}"

# Failing test numbers (may be empty).
FAIL_LINE="$(grep -E 'TESTFAIL: These test cases failed:' "$CLEAN" | tail -1 || true)"
FAILING_NUMS=()
if [ -n "$FAIL_LINE" ]; then
    # shellcheck disable=SC2207
    FAILING_NUMS=($(printf '%s\n' "$FAIL_LINE" | sed -E 's/.*failed:\s*//' | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -un))
fi

fail_count=$(( ran - ok ))
[ "$fail_count" -lt 0 ] && fail_count=0

# Partition failures by the allowlist.
ALLOWED_FAILS=()
OFFENDING_FAILS=()
for n in "${FAILING_NUMS[@]:-}"; do
    [ -z "$n" ] && continue
    if [ -n "${ALLOWLIST_REASON[$n]:-}" ]; then
        ALLOWED_FAILS+=("$n")
    else
        OFFENDING_FAILS+=("$n")
    fi
done

# ---------------------------------------------------------------------------
# Gate 3 (cheap): CHERI-fault signatures in the suite log. A curl CHERI crash usually
# fails the owning test (gate 6), but this catches core dumps / capability si_codes
# surfaced in the harness output directly. strace symbolic forms included.
# ---------------------------------------------------------------------------
CHERI_FAULT_RE='si_code=0x[abcd]|si_code=SEGV_C[A-Z]+ERR|SEGV_CPERR|signal 34|SIGPROT|core dumped|\.core'
suite_fault_hits="$(grep -nE "$CHERI_FAULT_RE" "$CLEAN" || true)"

# ---------------------------------------------------------------------------
# Locate smoke.sh (COPY'd next to test.sh in the image; alongside in the recipe dir in dev).
# ---------------------------------------------------------------------------
SMOKE_SCRIPT="${SMOKE_SCRIPT:-}"
if [ -z "$SMOKE_SCRIPT" ]; then
    for c in \
        "$(dirname "$(readlink -f "$0")")/smoke.sh" \
        "/tmp/smoke.sh" \
        "$ORIG_DIR/smoke.sh" \
        "$ORIG_DIR/../../projects/curl/smoke.sh"; do
        if [ -f "$c" ]; then SMOKE_SCRIPT="$c"; break; fi
    done
fi

# ---------------------------------------------------------------------------
# Gate 4: strace the smoke (TLS + gzip + file) exercise. Non-vacuous over the real
# transfer paths. FAIL (not vacuous pass) if smoke.sh or strace is unavailable.
# ---------------------------------------------------------------------------
SMOKE_GATE_OK=1
echo "=== Gate 4: strace CHERI-fault gate over the TLS + compression smoke transfer ==="
if [ -z "$SMOKE_SCRIPT" ] || [ ! -f "$SMOKE_SCRIPT" ]; then
    echo "GATE FAIL (strace smoke): smoke.sh not found; the Dockerfile must COPY it alongside test.sh."
    SMOKE_GATE_OK=0
elif ! command -v strace >/dev/null 2>&1; then
    echo "GATE FAIL (strace smoke): strace not installed; cannot detect silent CHERI faults."
    SMOKE_GATE_OK=0
else
    SMOKE_STRACE_LOG="$ORIG_DIR/curl-smoke-strace.log"
    smoke_rc=0
    strace -f -e trace=none -e signal=sigsegv,sigbus \
        bash "$SMOKE_SCRIPT" "$CURL_ABS" > "$SMOKE_STRACE_LOG" 2>&1 || smoke_rc=$?
    smoke_faults="$(grep -cE 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN' "$SMOKE_STRACE_LOG" 2>/dev/null || true)"
    smoke_faults="${smoke_faults:-0}"
    echo "  smoke exit=$smoke_rc  CHERI faults=$smoke_faults"
    if [ "$smoke_faults" -gt 0 ]; then
        echo "GATE FAIL (strace smoke): CHERI fault(s) in the TLS/zlib transfer path:"
        grep -E 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN|\+\+\+ killed by' "$SMOKE_STRACE_LOG" | head -5 | sed 's/^/    /'
        SMOKE_GATE_OK=0
    elif [ "$smoke_rc" -ne 0 ]; then
        echo "GATE FAIL (strace smoke): smoke exercise exited $smoke_rc (TLS or zlib may not be linked)."
        tail -20 "$SMOKE_STRACE_LOG" | sed 's/^/    /'
        SMOKE_GATE_OK=0
    else
        echo "GATE OK (strace smoke): TLS + zlib + file transfer ran with 0 CHERI faults."
    fi
fi
echo ""

# ---------------------------------------------------------------------------
# Gate 5: strace a representative protocol-spanning subset of the real suite. Only
# curl's CHERI faults are counted here (test pass/fail is irrelevant to this gate).
# ---------------------------------------------------------------------------
SUITE_STRACE_GATE_OK=1
echo "=== Gate 5: strace CHERI-fault gate over a representative runtests subset ==="
if ! command -v strace >/dev/null 2>&1; then
    echo "GATE FAIL (strace suite): strace not installed."
    SUITE_STRACE_GATE_OK=0
else
    SUITE_STRACE_LOG="$ORIG_DIR/curl-suite-strace.log"
    sub_rc=0
    ( cd tests && strace -f -e trace=none -e signal=sigsegv,sigbus \
        perl runtests.pl -a -n -c "$CURL_ABS" ${STRACE_KEYWORDS} ) > "$SUITE_STRACE_LOG" 2>&1 || sub_rc=$?
    suite_faults="$(grep -cE 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN' "$SUITE_STRACE_LOG" 2>/dev/null || true)"
    suite_faults="${suite_faults:-0}"
    echo "  subset keywords='${STRACE_KEYWORDS}'  CHERI faults=$suite_faults  (runner rc=$sub_rc)"
    if [ "$suite_faults" -gt 0 ]; then
        echo "GATE FAIL (strace suite): CHERI fault(s) inside real test transfers:"
        grep -E 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN|\+\+\+ killed by' "$SUITE_STRACE_LOG" | head -5 | sed 's/^/    /'
        SUITE_STRACE_GATE_OK=0
    else
        echo "GATE OK (strace suite): representative subset ran with 0 CHERI faults."
    fi
fi
echo ""

# ---------------------------------------------------------------------------
# Goal accounting. passing = ok + allowlisted-non-CHERI; total = passing + offending +
# run-shortfall below the floor. So total-passing = real regressions + missing runs.
# ---------------------------------------------------------------------------
allowed_count="${#ALLOWED_FAILS[@]}"
offending_count="${#OFFENDING_FAILS[@]}"
good=$(( ok + allowed_count ))
missing=$(( RUN_FLOOR - ran ))
[ "$missing" -lt 0 ] && missing=0
report_total=$(( good + offending_count + missing ))

echo "==================== curl runtests GATE SUMMARY ===================="
echo "  Considered     : ${considered}  (floor ${CONSIDERED_FLOOR})"
echo "  Executed (ran) : ${ran}  (RUN-FLOOR ${RUN_FLOOR})"
echo "  Passed (ok)    : ${ok}"
echo "  Skipped        : ${skipped}"
echo "  Failed         : ${fail_count} (allowlisted ${allowed_count}, offending ${offending_count})"
[ "${#FAILING_NUMS[@]}" -gt 0 ] && echo "  Failing tests  : ${FAILING_NUMS[*]}"
echo "==================================================================="
echo ""

GATE_OK=1

# Gate 1: anti-vacuous
if [ "$considered" -lt "$CONSIDERED_FLOOR" ] || [ "$ran" -lt 1 ]; then
    echo "GATE FAIL (anti-vacuous): considered=${considered} (need >= ${CONSIDERED_FLOOR}), ran=${ran} (need >= 1)."
    GATE_OK=0
else
    echo "GATE OK (anti-vacuous): considered=${considered}, ran=${ran}."
fi

# Gate 2: RUN-FLOOR
if [ "$ran" -lt "$RUN_FLOOR" ]; then
    echo "GATE FAIL (RUN-FLOOR): only ${ran} tests executed; need >= ${RUN_FLOOR}."
    echo "  A mass-skip (backend not built, stunnel4 missing, server bundle not found) drops this."
    echo "  The prior hollow HTTP-only state ran ~13. Do NOT lower the floor to hide a regression."
    GATE_OK=0
else
    echo "GATE OK (RUN-FLOOR): ${ran} tests executed (>= ${RUN_FLOOR})."
fi

# Gate 3: text-grep faults
if [ -n "$suite_fault_hits" ]; then
    echo "GATE FAIL (CHERI faults): fault signature(s) in the suite log:"
    printf '%s\n' "$suite_fault_hits" | head -5 | sed 's/^/    /'
    GATE_OK=0
else
    echo "GATE OK (CHERI faults): no fault signature in the suite log."
fi

# Gate 4: strace smoke
if [ "$SMOKE_GATE_OK" -ne 1 ]; then echo "GATE FAIL (strace smoke): see above."; GATE_OK=0; else echo "GATE OK (strace smoke): see above."; fi

# Gate 5: strace suite subset
if [ "$SUITE_STRACE_GATE_OK" -ne 1 ]; then echo "GATE FAIL (strace suite): see above."; GATE_OK=0; else echo "GATE OK (strace suite): see above."; fi

# Gate 6: allowlist
if [ "${#OFFENDING_FAILS[@]}" -gt 0 ]; then
    echo "GATE FAIL (regression): failing test(s) OUTSIDE the allowlist (real regression or CHERI fault):"
    printf '    - test %s\n' "${OFFENDING_FAILS[@]}"
    echo "  Classify each against the native same-ref oracle before allowlisting."
    GATE_OK=0
else
    echo "GATE OK (no un-allowed failures): every failing test is a documented non-CHERI failure."
    [ "${#ALLOWED_FAILS[@]}" -gt 0 ] && printf '    (allowlisted, failing this run: %s)\n' "${ALLOWED_FAILS[*]}"
fi

# ---------------------------------------------------------------------------
# Authoritative goal metric for verify-test.sh.
# ---------------------------------------------------------------------------
echo ""
echo "CHERI_PIT_TESTS: ${good}/${report_total}"
echo ""

if [ "$GATE_OK" -eq 1 ]; then
    echo "TEST GATE: PASS"
    exit 0
else
    echo "TEST GATE: FAIL"
    exit 1
fi
