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

# nginx — Test CHERI purecap build (Morello)
# Run from the project's top-level directory (the upstream source root).
#
# This wrapper runs the ENTIRE nginx-tests suite (no file trimming, no skips, no
# assertion edits, no `|| true`) and then decides pass/fail with explicit gates:
#
#   1. Anti-vacuous  : the suite really ran (Files >= 400 AND Tests >= 2000).
#   2. RUN-FLOOR     : enough files actually RAN AND PASSED (passed-files >= PASS_FLOOR).
#                      prove's Files= total COUNTS SKIPPED files, so Gate 1 stays green even
#                      if the newly-enabled modules silently don't build / a perl dep is
#                      missing and ~315 files skip. This gate makes a silent mass-skip FAIL.
#   3. CHERI faults  : no si_code=0x[acd] / signal 34 / SIGPROT / core-dump markers in output.
#   4. strace gate   : run nginx exercising the NEWLY-ENABLED stream/http_v2/mail paths under
#                      strace and FAIL on any si_code=0x[abcd] / BUS_ADRALN. Gate 3 is only a
#                      text grep of prove output and misses SILENT capability corruption in the
#                      new code paths; this gate exercises them directly.
#   5. Allowlist     : every FAILING test file must be a documented, proven-non-CHERI failure.
#
# The raw `prove` exit code is NON-ZERO for this port (the allowlisted files fail for
# non-CHERI reasons, validated against a native same-ref build), so we must NOT gate on it
# directly. We capture prove's exit without aborting and evaluate the gates above.
set -euo pipefail
ORIG_DIR="$(pwd)"
LOGFILE="$ORIG_DIR/nginx-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# ---------------------------------------------------------------------------
# nginx-tests PINNED REF (reproducibility — full-port re-open defect (c)).
# The suite is an external, moving repo (493 files at pin-time -> 512 at HEAD); an
# unpinned `--depth 1` of HEAD makes the file counts and the filename-keyed allowlist
# drift. Pin to a specific upstream SHA here AND in the Dockerfile so the gate is stable.
# Resolved 2026-10-23 from `git ls-remote https://github.com/nginx/nginx-tests.git HEAD`.
# ---------------------------------------------------------------------------
NGINX_TESTS_REF="${NGINX_TESTS_REF:-47e78403ba756629adc3a8421bab700f344b7e3b}"

# ---------------------------------------------------------------------------
# RUN-FLOOR threshold. The comprehensive module set + the Dockerfile's perl layer
# should leave only ~45 legit nginx-module skips (http_v3/xslt/image_filter/perl) plus
# ~7 scgi skips (no trixie SCGI perl package), i.e. passed files in the mid-400s of the
# ~512-file suite. 440 is a conservative floor that still catches the vacuous-green
# state (modules not built => ~176 passed).
#
# PLACEHOLDER — the test-fixer MUST finalize this from the FIRST real full comprehensive
# run (set it a small margin below the measured passed-files count), and re-confirm the
# skip-file parse on that run. Do NOT lower it to accommodate a regression.
# ---------------------------------------------------------------------------
PASS_FLOOR="${NGINX_PASS_FLOOR:-400}"   # finalized from the clean comprehensive run (~408 passed; margin below)

# ---------------------------------------------------------------------------
# ALLOWLIST — documented failures proven to be NON-CHERI (a native same-ref
# build fails/skiplists them too). A failing file NOT in this set fails the gate.
# ---------------------------------------------------------------------------
declare -A ALLOWLIST_REASON=(
  ["http_header_buffers.t"]="CHERI ABI floor: sizeof(ngx_pool_t)=160 under 16-byte pointers => NGX_MIN_POOL_SIZE=224; the test's connection_pool_size 128 is below the pool header, and nginx's own unmodified check correctly rejects it (passes on native 8-byte-pointer builds)."
  ["h2_headers.t"]="CHERI ABI floor (same class as http_header_buffers.t): the default connection_pool_size is 64*sizeof(void*) = 1024 on purecap vs 512 native (ngx_http_core_module.c:3547); a server block sets 'large_client_header_buffers 1 512' and nginx's own check (ngx_http_core_module.c:3558, size < connection_pool_size) correctly rejects it at config parse. Oracle: native same-ref build PASSES (connection_pool_size 512 there); not capability-safe to accept (would require masking a legitimate error or 8-byte pointers). Test unmodified per PROHIBITED rules."
  ["proxy_bind_transparent.t"]="Requires the TPROXY kernel capability; fails on the native build too (environment, not CHERI)."
  ["proxy_bind_transparent_capability.t"]="Requires the TPROXY kernel capability (IP_TRANSPARENT / transparent bind). Oracle: native same-ref build also FAILS (exited 2) in this sandbox; environmental, not a CHERI fault. Same class as proxy_bind_transparent.t."
  ["proxy_h2_keepalive.t"]="FLAKY under parallel load (NOT a CHERI fault): passes in isolation (prove -j1 on this file alone) and the bounded serial retry above exists for it, but HTTP/2 keepalive timing flakes under full-suite load. Oracle: the native same-ref build flakes it too (even native prove -j4). Allowlisted as a proven-non-CHERI timing flake, kept distinct from the ABI-floor and TPROXY entries; the retry gives it a second chance before this entry applies."
)

# Check that binary exists
BINARY="objs/nginx"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run projects/nginx/build.sh first"
    exit 1
fi

echo "=== Testing nginx CHERI purecap build ==="

# ---------------------------------------------------------------------------
# Test suite location: prefer a checkout baked into the image at BUILD time
# (the Dockerfile clones nginx-tests to /opt/nginx-tests so the test container
# needs no network egress). Fall back to a caller-provided dir, a local
# checkout, or a fresh clone for standalone use in the scratch tree.
# In every case, PIN the checkout to NGINX_TESTS_REF (defect (c)).
# ---------------------------------------------------------------------------
pin_tests_ref() { # dir — best-effort pin to NGINX_TESTS_REF
    local d="$1"
    if git -C "$d" rev-parse --verify -q "${NGINX_TESTS_REF}^{commit}" >/dev/null 2>&1; then
        git -C "$d" checkout -q "$NGINX_TESTS_REF"
    elif git -C "$d" fetch --depth 1 origin "$NGINX_TESTS_REF" >/dev/null 2>&1; then
        git -C "$d" checkout -q FETCH_HEAD
    else
        echo "WARNING: could not pin ${d} to nginx-tests ref ${NGINX_TESTS_REF}; using its current checkout"
        return 0
    fi
    echo "Pinned ${d} to nginx-tests ref ${NGINX_TESTS_REF}"
}

if [ -n "${NGINX_TESTS_DIR:-}" ] && [ -d "${NGINX_TESTS_DIR}" ]; then
    echo "Using caller-provided nginx-tests: ${NGINX_TESTS_DIR}"
    pin_tests_ref "${NGINX_TESTS_DIR}" || true
elif [ -d /opt/nginx-tests ]; then
    NGINX_TESTS_DIR=/opt/nginx-tests
    echo "Using pre-baked nginx-tests: ${NGINX_TESTS_DIR}"
    pin_tests_ref "${NGINX_TESTS_DIR}" || true
elif [ -d "${ORIG_DIR}/nginx-tests" ]; then
    NGINX_TESTS_DIR="${ORIG_DIR}/nginx-tests"
    echo "Using existing local nginx-tests: ${NGINX_TESTS_DIR}"
    pin_tests_ref "${NGINX_TESTS_DIR}" || true
else
    NGINX_TESTS_DIR="${ORIG_DIR}/nginx-tests"
    echo "Cloning nginx-tests at pinned ref ${NGINX_TESTS_REF}..."
    git clone https://github.com/nginx/nginx-tests.git "${NGINX_TESTS_DIR}"
    pin_tests_ref "${NGINX_TESTS_DIR}" || true
fi

# nginx-tests bundles its own lib/Test/Nginx.pm; point the runner at our binary.
export TEST_NGINX_BINARY="${ORIG_DIR}/${BINARY}"
export TEST_NGINX_GLOBALS="user root;"

echo "=== Running the FULL nginx-tests suite with prove ==="
echo "TEST_NGINX_BINARY=${TEST_NGINX_BINARY}"
echo "NGINX_TESTS_DIR=${NGINX_TESTS_DIR}"

# Run prove over the ENTIRE suite. Capture combined output and its exit code
# WITHOUT letting set -e abort before we evaluate the gates. (This is NOT `|| true`
# swallowing the result — the explicit gates below are what determine pass/fail.)
PROVE_OUT="$ORIG_DIR/prove-output.log"
: > "$PROVE_OUT"
prove_rc=0
# Non-verbose + parallel (-j8): the full ~512-file suite must finish inside CI's
# verify window (~10-15 min); `prove -v -j1` serially over 512 files exceeds it.
# prove buffers each job's output and emits it atomically in file order, so the
# per-file result lines (ok / skipped: / Failed) and the Test Summary Report that
# the gates below parse are unchanged — only the per-SUBTEST detail that -v adds
# is dropped, and no gate depends on per-subtest lines.
( cd "${NGINX_TESTS_DIR}" && prove -j8 . ) > "$PROVE_OUT" 2>&1 || prove_rc=$?
echo "(prove raw exit code: ${prove_rc})"

# ---------------------------------------------------------------------------
# Normalize output for parsing: strip ANSI escapes and turn CRs into newlines.
# ---------------------------------------------------------------------------
CLEAN="$ORIG_DIR/prove-clean.log"
sed -r 's/\x1b\[[0-9;]*[mGKH]//g; s/\r/\n/g' "$PROVE_OUT" > "$CLEAN"

# --- Gate 1: anti-vacuous ---------------------------------------------------
# prove's trailer looks like: "Files=493, Tests=2693, 123 wallclock secs ..."
# Parse the runner's AUTHORITATIVE summary, not per-test progress lines.
summary_line="$(grep -E 'Files=[0-9]+, Tests=[0-9]+' "$CLEAN" | tail -1 || true)"
files_run="$(printf '%s\n' "$summary_line" | sed -nE 's/.*Files=([0-9]+),.*/\1/p')"
tests_run="$(printf '%s\n' "$summary_line" | sed -nE 's/.*Tests=([0-9]+),.*/\1/p')"
files_run="${files_run:-0}"
tests_run="${tests_run:-0}"

# --- Gate 3: zero CHERI faults in the prove output (cheap text backstop) -----
# NOTE: this host's strace prints si_code 0xa (CHERITAG) SYMBOLICALLY as SEGV_CPERR
# (0xc/0xd print as hex). Match hex 0x[abcd] (fixed: was missing 'b') OR any
# SEGV_C...ERR capability code (SEGV_CPERR/SEGV_CAPTAGERR/SEGV_CAPSEALEDERR/
# SEGV_CAPBOUNDSERR), which can't match the non-CHERI SEGV_MAPERR/SEGV_ACCERR.
CHERI_FAULT_RE='si_code=0x[abcd]|si_code=SEGV_C[A-Z]+ERR|signal 34|SIGPROT|core dumped|\.core'
fault_hits="$(grep -nE "$CHERI_FAULT_RE" "$CLEAN" || true)"

# --- Gate 5: no failing file outside the allowlist --------------------------
# prove prints a "Test Summary Report" block listing every file that did NOT
# cleanly pass; each such file appears as e.g.:
#   http_header_buffers.t (Wstat: 256 Tests: 7 Failed: 1)
# A fully-skipped file does NOT appear here (it counts as passing), so an
# allowlisted file that SKIPs instead of failing is fine — we gate on "no
# failure outside the allowlist", not "exactly these files fail".
report_block="$(awk '/Test Summary Report/{f=1} f{print} /^Result:/{f=0}' "$CLEAN")"
mapfile -t FAILING_FILES < <(printf '%s\n' "$report_block" \
    | grep -E '\.t[[:space:]]+\(Wstat' \
    | sed -E 's/^[[:space:]]*//; s/[[:space:]]+\(Wstat.*$//' \
    | xargs -r -n1 basename \
    | sort -u)

# ---------------------------------------------------------------------------
# BOUNDED single serial retry of ONLY the files that failed the parallel run.
# The suite has one genuinely-flaky file under heavy -j8 load (proxy_h2_keepalive.t:
# passes standalone and on the native same-ref oracle). Re-run the failed set ONCE,
# serially (-j1, far less port/CPU contention): a flaky file passes and is cleared,
# while a REAL regression fails deterministically and stays failing. This is NOT a
# `|| true` swallow and does NOT reduce scope — every file still ran in the main -j8
# pass, and a file is cleared ONLY if it cleanly PASSES the serial re-run. Any CHERI
# fault in the retry output is folded into Gate 3. (CI note: this second pass means
# project.yaml should set test_timeout: 30m so the retry has headroom.)
# ---------------------------------------------------------------------------
if [ "${#FAILING_FILES[@]}" -gt 0 ]; then
    echo "=== Bounded serial retry of ${#FAILING_FILES[@]} failed file(s) (prove -j1, once) ==="
    printf '    retrying: %s\n' "${FAILING_FILES[*]}"
    RETRY_OUT="$ORIG_DIR/prove-retry.log"
    retry_rc=0
    ( cd "${NGINX_TESTS_DIR}" && prove -j1 "${FAILING_FILES[@]}" ) > "$RETRY_OUT" 2>&1 \
        || retry_rc=$?
    echo "(retry raw exit code: ${retry_rc})"

    RETRY_CLEAN="$ORIG_DIR/prove-retry-clean.log"
    sed -r 's/\x1b\[[0-9;]*[mGKH]//g; s/\r/\n/g' "$RETRY_OUT" > "$RETRY_CLEAN"

    # Fold any CHERI-fault signature from the retry into Gate 3 (never hide a fault).
    retry_faults="$(grep -nE "$CHERI_FAULT_RE" "$RETRY_CLEAN" || true)"
    if [ -n "$retry_faults" ]; then
        fault_hits="${fault_hits:+$fault_hits$'\n'}${retry_faults}"
    fi

    # Re-derive the still-failing set from the retry's Test Summary Report. A file
    # that does NOT reappear here passed the retry (flaky) and is cleared.
    retry_report="$(awk '/Test Summary Report/{f=1} f{print} /^Result:/{f=0}' "$RETRY_CLEAN")"
    mapfile -t STILL_FAILING < <(printf '%s\n' "$retry_report" \
        | grep -E '\.t[[:space:]]+\(Wstat' \
        | sed -E 's/^[[:space:]]*//; s/[[:space:]]+\(Wstat.*$//' \
        | xargs -r -n1 basename \
        | sort -u)

    cleared=()
    for f in "${FAILING_FILES[@]}"; do
        still=0
        for g in "${STILL_FAILING[@]:-}"; do [ "$f" = "$g" ] && still=1 && break; done
        [ "$still" -eq 0 ] && cleared+=("$f")
    done
    [ "${#cleared[@]}" -gt 0 ] && \
        echo "  cleared on retry (flaky — passed cleanly serially): ${cleared[*]}"

    # Rebuild FAILING_FILES as a genuinely length-0 array when nothing still fails
    # (a bare ("${arr[@]:-}") would leave one empty-string element => length 1).
    FAILING_FILES=()
    for f in "${STILL_FAILING[@]:-}"; do [ -n "$f" ] && FAILING_FILES+=("$f"); done
fi

ALLOWED_FAILS=()
OFFENDING_FAILS=()
for f in "${FAILING_FILES[@]:-}"; do
    [ -z "$f" ] && continue
    if [ -n "${ALLOWLIST_REASON[$f]:-}" ]; then
        ALLOWED_FAILS+=("$f")
    else
        OFFENDING_FAILS+=("$f")
    fi
done

# --- Run accounting (RUN-FLOOR, Gate 2) -------------------------------------
# Count file-level SKIP result lines from prove's -v output ("foo.t .. skipped: reason").
# This is a per-file skip line, distinct from a subtest-level "ok N # skip ...".
# NOTE (test-fixer): re-confirm this parse against the first real run's $CLEAN.
skip_files="$(grep -cE '\.t[[:space:]]+\.*[[:space:]]*skipped:' "$CLEAN" || true)"
skip_files="${skip_files:-0}"
fail_files="${#FAILING_FILES[@]}"
allowed_count="${#ALLOWED_FAILS[@]}"
offending_count="${#OFFENDING_FAILS[@]}"

ran_files=$(( files_run - skip_files ))
[ "$ran_files" -lt 0 ] && ran_files=0
pass_files=$(( ran_files - fail_files ))
[ "$pass_files" -lt 0 ] && pass_files=0

# Treat allowlisted (proven non-CHERI) failures as "good" for the goal metric, so a
# fully-healthy port reports passing == total. A regression (offending) or a run
# shortfall below the floor makes passing < total (see CHERI_PIT_TESTS below).
good_files=$(( pass_files + allowed_count ))
missing_files=$(( PASS_FLOOR - good_files ))
[ "$missing_files" -lt 0 ] && missing_files=0

# ---------------------------------------------------------------------------
# Banner
# ---------------------------------------------------------------------------
echo ""
echo "==================== nginx-tests GATE SUMMARY ===================="
echo "  Files run      : ${files_run}"
echo "  Tests run      : ${tests_run}"
echo "  Ran (non-skip) : ${ran_files}"
echo "  Passed files   : ~${pass_files}"
echo "  Skipped files  : ~${skip_files}"
echo "  Failed files   : ${fail_files} (allowlisted ${allowed_count}, offending ${offending_count})"
echo "  RUN-FLOOR      : passed-files must be >= ${PASS_FLOOR}"
echo "  Allowlisted known non-CHERI failures:"
for f in "${!ALLOWLIST_REASON[@]}"; do
    echo "    - ${f}: ${ALLOWLIST_REASON[$f]}"
done
echo "================================================================="
echo ""

# ---------------------------------------------------------------------------
# Gate (b): strace exercise of the newly-enabled stream/http_v2/mail paths.
# Uses smoke.sh as the single exercise driver. It MUST be present (the Dockerfile
# COPYs it next to test.sh); if it cannot be found we FAIL the gate rather than
# vacuously pass. strace -f follows the forked/daemonized nginx master + workers.
# ---------------------------------------------------------------------------
STRACE_GATE_OK=1
SMOKE_SCRIPT="${SMOKE_SCRIPT:-}"
if [ -z "$SMOKE_SCRIPT" ]; then
    for c in \
        "$(dirname "$(readlink -f "$0")")/smoke.sh" \
        "/tmp/smoke.sh" \
        "${ORIG_DIR}/smoke.sh"; do
        if [ -f "$c" ]; then SMOKE_SCRIPT="$c"; break; fi
    done
fi

echo "=== Gate (b): strace CHERI-fault gate over the new stream/http_v2/mail paths ==="
if [ -z "$SMOKE_SCRIPT" ] || [ ! -f "$SMOKE_SCRIPT" ]; then
    echo "GATE FAIL (strace exercise): smoke.sh not found (looked next to test.sh, /tmp, and \$ORIG_DIR)."
    echo "  The Dockerfile must COPY smoke.sh alongside test.sh. Not running the new paths under"
    echo "  strace would be a vacuous pass, so this gate FAILS."
    STRACE_GATE_OK=0
elif ! command -v strace >/dev/null 2>&1; then
    echo "GATE FAIL (strace exercise): strace not installed; cannot detect silent CHERI faults."
    STRACE_GATE_OK=0
else
    STRACE_LOG="$ORIG_DIR/nginx-smoke-strace.log"
    strace -f -e trace=none -e signal=sigsegv,sigbus \
        bash "$SMOKE_SCRIPT" "${ORIG_DIR}/${BINARY}" > "$STRACE_LOG" 2>&1
    smoke_rc=$?
    strace_faults="$(grep -cE 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN' "$STRACE_LOG" 2>/dev/null || true)"
    strace_faults="${strace_faults:-0}"
    echo "  smoke exit code : ${smoke_rc}"
    echo "  CHERI faults    : ${strace_faults}"
    if [ "$strace_faults" -gt 0 ]; then
        echo "GATE FAIL (strace exercise): ${strace_faults} CHERI fault(s) in the new stream/http_v2/mail paths:"
        grep -E 'SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN|\+\+\+ killed by' "$STRACE_LOG" | head -5 | sed 's/^/    /'
        STRACE_GATE_OK=0
    elif [ "$smoke_rc" -ne 0 ]; then
        echo "GATE FAIL (strace exercise): smoke exercise exited ${smoke_rc} (nginx failed to start/stop —"
        echo "  a newly-enabled module may not be built). See ${STRACE_LOG}."
        tail -20 "$STRACE_LOG" | sed 's/^/    /'
        STRACE_GATE_OK=0
    else
        echo "GATE OK (strace exercise): new stream/http_v2/mail paths ran with 0 CHERI faults."
    fi
fi
echo ""

# ---------------------------------------------------------------------------
# Evaluate the gates.
# ---------------------------------------------------------------------------
GATE_OK=1

# Gate 1
if [ "$files_run" -lt 400 ] || [ "$tests_run" -lt 2000 ]; then
    echo "GATE FAIL (anti-vacuous): the suite did not really run"
    echo "  need Files>=400 AND Tests>=2000; got Files=${files_run}, Tests=${tests_run}"
    GATE_OK=0
else
    echo "GATE OK (anti-vacuous): Files=${files_run} (>=400), Tests=${tests_run} (>=2000)"
fi

# Gate 2 (RUN-FLOOR)
if [ "$pass_files" -lt "$PASS_FLOOR" ]; then
    echo "GATE FAIL (RUN-FLOOR): only ~${pass_files} files passed; need >= ${PASS_FLOOR}."
    echo "  A mass-skip (modules not built / perl deps missing) silently drops this. The vacuous-green"
    echo "  state (modules off) is ~176 passed. Do NOT lower the floor to hide a regression."
    GATE_OK=0
else
    echo "GATE OK (RUN-FLOOR): ~${pass_files} files passed (>= ${PASS_FLOOR})."
fi

# Gate 3 (text-grep faults)
if [ -n "$fault_hits" ]; then
    echo "GATE FAIL (CHERI faults): CHERI-fault signature(s) present in prove output:"
    printf '%s\n' "$fault_hits" | sed 's/^/    /'
    GATE_OK=0
else
    echo "GATE OK (CHERI faults): no si_code=0x[acd] / signal 34 / SIGPROT / core-dump markers in prove output"
fi

# Gate 4 (strace exercise)
if [ "$STRACE_GATE_OK" -ne 1 ]; then
    echo "GATE FAIL (strace exercise): see details above."
    GATE_OK=0
else
    echo "GATE OK (strace exercise): see details above."
fi

# Gate 5 (allowlist)
if [ "${#OFFENDING_FAILS[@]}" -gt 0 ]; then
    echo "GATE FAIL (regression): failing test file(s) OUTSIDE the allowlist:"
    printf '    - %s\n' "${OFFENDING_FAILS[@]}"
    echo "  (a failure here is a real regression or a new CHERI fault — investigate, do not allowlist blindly)"
    GATE_OK=0
else
    echo "GATE OK (no un-allowed failures): every failing file is a documented non-CHERI failure"
    if [ "${#ALLOWED_FAILS[@]}" -gt 0 ]; then
        printf '    (allowlisted, failing this run: %s)\n' "${ALLOWED_FAILS[*]}"
    else
        echo "    (all allowlisted files passed or skipped this run)"
    fi
fi

# ---------------------------------------------------------------------------
# Authoritative goal metric for verify-test.sh (templates/test.sh.tmpl contract).
# passing = good files (passed + allowlisted-non-CHERI); total = good + offending +
# run-shortfall below the floor. So total - passing = (real regressions) + (missing runs):
# it is zero IFF there is no regression AND the RUN-FLOOR is met. A silent mass-skip or a
# regression therefore drives the goal metric up, exactly as the fix loop needs.
report_total=$(( good_files + offending_count + missing_files ))
echo ""
echo "CHERI_PIT_TESTS: ${good_files}/${report_total}"

echo ""
if [ "$GATE_OK" -eq 1 ]; then
    echo "TEST GATE: PASS"
    exit 0
else
    echo "TEST GATE: FAIL"
    exit 1
fi
