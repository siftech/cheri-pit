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

# ardupilot — Test CHERI purecap build (Morello). Run from the upstream source root, no args.
#
# REOPEN (2026-11-11): replaces the hollow "6/6 ELF-flag check" harness. This runs ArduPilot's
# REAL gtest unit suite to completion and reports honest per-case pass/total:
#   1. Verify the 6 vehicle binaries are purecap ELFs.
#   2. Build + RUN every build/morello/tests/* gtest executable under a per-binary signal trace,
#      with --gtest_output=xml, aggregating true per-case results and counting CHERI faults
#      (si_code 0xa-0xd + SIGBUS BUS_ADRALN) across the WHOLE suite.
#   3. Build the SAME test binaries with the stock host aarch64 toolchain (--board sitl) as a
#      NATIVE SAME-REF ORACLE, run them, and classify pre-existing failures so CHERI regressions
#      (pass natively, fail on purecap) are distinguished from upstream-flaky/pre-existing.
#   4. Gate: zero CHERI faults AND zero CHERI regressions; assert a nonzero test count first.
#   5. SITL autotest (stretch): a bounded, orphan-reaping deeper SITL run + optional pymavlink
#      poke of the purecap ArduCopter; its blocker is DOCUMENTED, never swallowed.
#
# NOTE: `set -e` is deliberately OFF — we run ~50 test binaries and aggregate their results; a
# single failing test must NOT abort the harness. The honest gate at the end sets the exit code.
set -uo pipefail
LOGFILE="ardupilot-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Morello (purecap) build config — mirrors build.sh exactly: DYNAMIC link, AP_Module (dlopen)
# and networking (SITL host-socket backend) enabled on the board. No --static (it would force
# STATIC_LINKING=True and break dlopen) and no --disable-networking (networking is on the board).
MORELLO_CFG=(--no-submodule-update --enable-scripting)
# Native oracle config (--board sitl, host g++) — kept at --disable-networking so the gcc oracle
# does NOT pull lwip and builds the SAME test-binary set as purecap for pre-existing classification.
BOARD_CFG=(--no-submodule-update --enable-scripting --disable-networking)
BUILD_DIR="build/morello"
NATIVE_DIR="build/sitl"
NPROC="$(nproc)"

# CHERI fault matcher. Morello-Linux strace renders capability faults SYMBOLICALLY as
# si_code=SEGV_CPERR; other straces use the numeric si_code=0xa-0xd (TAG/SEAL/BNDERR/PERM).
# Match BOTH, plus SIGBUS BUS_ADRALN = capability misalignment. (The numeric-only matcher
# was blind to every SEGV_CPERR on this target and silently undercounted CHERI faults.)
FAULT_RE='SIGSEGV \{[^}]*si_code=(0x[a-d]|SEGV_CPERR|SEGV_CHERI[A-Z]*)|SIGBUS \{[^}]*BUS_ADRALN'

RESULTS="$(mktemp -d)"
PURECAP_XML="$RESULTS/purecap"; mkdir -p "$PURECAP_XML"
ORACLE_XML="$RESULTS/oracle";   mkdir -p "$ORACLE_XML"
trap 'rm -rf "$RESULTS"' EXIT

# ----------------------------------------------------------------------------------------------
# Step 1: ELF verification of all vehicle binaries
# ----------------------------------------------------------------------------------------------
echo "=== Step 1: purecap ELF verification (6 vehicles) ==="
BINARY="${BUILD_DIR}/bin/arducopter"
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY — run projects/ardupilot/build.sh first"
    exit 1
fi
for v in arducopter arduplane ardurover ardusub antennatracker blimp; do
    BIN="${BUILD_DIR}/bin/$v"
    if [ -f "$BIN" ]; then
        ELF_CHECK=$(/morello/bin/morello_elf "$BIN" 2>&1)
        echo "$v: $ELF_CHECK"
        echo "$ELF_CHECK" | grep -q "EF_AARCH64_CHERI_PURECAP" || { echo "ERROR: $v is not a purecap binary"; exit 1; }
    else
        echo "ERROR: $v not found at $BIN"; exit 1
    fi
done

# ----------------------------------------------------------------------------------------------
# Step 2: build the purecap gtest unit suite (morello board)
# Explicitly (re)select the morello board — a prior verify cycle may have left the sitl oracle
# board active. Flags mirror build.sh exactly so the built objects stay consistent.
# ----------------------------------------------------------------------------------------------
echo "=== Step 2: build purecap gtest unit suite (./waf tests, morello) ==="
python3 ./waf configure --board morello "${MORELLO_CFG[@]}" 2>&1
python3 ./waf tests -j"$NPROC" 2>&1

# ----------------------------------------------------------------------------------------------
# Step 3: run every purecap test binary under strace, collect per-case XML + CHERI faults
# ----------------------------------------------------------------------------------------------
echo "=== Step 3: run purecap test binaries under per-binary fault trace ==="
TOTAL_FAULTS=0
RAN_BINS=0
shopt -s nullglob
for bin in "${BUILD_DIR}"/tests/*; do
    [ -f "$bin" ] && [ -x "$bin" ] || continue
    case "$bin" in *.xml|*.log) continue;; esac
    name="$(basename "$bin")"
    st="$RESULTS/${name}.purecap.strace"
    # Each gtest binary runs to completion and exits on its own; bounded guard against a hang.
    timeout 300 strace -f -e trace=none -e signal=sigsegv,sigbus \
        "$bin" --gtest_output="xml:${PURECAP_XML}/${name}.xml" >"$RESULTS/${name}.purecap.out" 2>"$st" || true
    f=$(grep -cE "$FAULT_RE" "$st" 2>/dev/null || true); f=${f:-0}
    TOTAL_FAULTS=$((TOTAL_FAULTS + f))
    RAN_BINS=$((RAN_BINS + 1))
    if [ "$f" -gt 0 ]; then
        echo "  [$name] CHERI FAULTS: $f"
        grep -E "$FAULT_RE" "$st" | head -5
    else
        echo "  [$name] ok (0 faults)"
    fi
done
echo "PURECAP test binaries run: $RAN_BINS"
echo "PURECAP total CHERI faults: $TOTAL_FAULTS"
if [ "$RAN_BINS" -eq 0 ]; then
    echo "ERROR: no purecap test binaries found in ${BUILD_DIR}/tests — ./waf tests produced nothing"
    exit 1
fi

# ----------------------------------------------------------------------------------------------
# Step 4: native same-ref ORACLE — build + run the SAME tests with the stock host toolchain
# (--board sitl, host g++, dynamic). Same --disable-networking so the SAME binary set builds.
# ----------------------------------------------------------------------------------------------
echo "=== Step 4: native same-ref oracle (./waf tests, sitl / host toolchain) ==="
python3 ./waf configure --board sitl "${BOARD_CFG[@]}" 2>&1
python3 ./waf tests -j"$NPROC" 2>&1
ORACLE_RAN=0
for bin in "${NATIVE_DIR}"/tests/*; do
    [ -f "$bin" ] && [ -x "$bin" ] || continue
    case "$bin" in *.xml|*.log) continue;; esac
    name="$(basename "$bin")"
    # Stage A scope: classify only tests that are ALSO in the purecap build.
    # The SITL/tests binaries (test_sim_ms5611/test_sim_ms5525) are board-guarded
    # to BOARD==sitl (libraries/SITL/tests/wscript) and are the Stage B recovery
    # target, so they build for the native oracle (--board sitl) but not yet for
    # the purecap morello board. A test binary absent from the purecap build is a
    # build-scope difference, NOT a CHERI regression, and must not be classified
    # as one (it would otherwise appear as a spurious REGRESSION_MISSING case).
    [ -f "${BUILD_DIR}/tests/$name" ] || continue
    timeout 300 "$bin" --gtest_output="xml:${ORACLE_XML}/${name}.xml" >"$RESULTS/${name}.oracle.out" 2>&1 || true
    ORACLE_RAN=$((ORACLE_RAN + 1))
done
echo "ORACLE test binaries run: $ORACLE_RAN"
if [ "$ORACLE_RAN" -eq 0 ]; then
    echo "ERROR: native oracle produced no test binaries — cannot classify pre-existing failures"
    exit 1
fi

# ----------------------------------------------------------------------------------------------
# Step 5: aggregate per-case results and classify (purecap vs native oracle)
# The GATE counts only cases that PASS natively (i.e. are expected to pass on purecap). A case
# that fails BOTH natively and on purecap is a documented pre-existing/upstream failure and does
# NOT block. A case that passes natively but fails on purecap is a CHERI REGRESSION (hard fail).
# ----------------------------------------------------------------------------------------------
echo "=== Step 5: aggregate + classify ==="
AGG="$RESULTS/aggregate.py"
cat > "$AGG" << 'PYEOF'
import sys, glob, os, xml.etree.ElementTree as ET

def load(d):
    res = {}
    for f in glob.glob(os.path.join(d, "*.xml")):
        try:
            root = ET.parse(f).getroot()
        except Exception as e:
            sys.stderr.write("WARN: unparseable %s: %s\n" % (f, e))
            continue
        for tc in root.iter("testcase"):
            cid = "%s.%s" % (tc.get("classname",""), tc.get("name",""))
            passed = not any(c.tag in ("failure", "error") for c in tc)
            # A case counts as passing only if it never failed in any suite/run.
            res[cid] = passed if cid not in res else (res[cid] and passed)
    return res

pc = load(sys.argv[1])   # purecap
orc = load(sys.argv[2])  # oracle

oracle_pass = {c for c, ok in orc.items() if ok}
pre_existing = sorted(c for c, ok in orc.items() if not ok)

# gated universe = cases that pass natively
gated = sorted(oracle_pass)
gated_total = len(gated)
regressions = sorted(c for c in gated if pc.get(c) is False)      # pass native, fail purecap
missing = sorted(c for c in gated if c not in pc)                 # pass native, absent purecap
gated_passing = sum(1 for c in gated if pc.get(c) is True)

raw_total = len(pc)
raw_passing = sum(1 for ok in pc.values() if ok)

print("RAW_PURECAP_PASSING: %d" % raw_passing)
print("RAW_PURECAP_TOTAL: %d" % raw_total)
print("GATED_PASSING: %d" % gated_passing)
print("GATED_TOTAL: %d" % gated_total)
print("PREEXISTING_FAILURES: %d" % len(pre_existing))
print("CHERI_REGRESSIONS: %d" % (len(regressions) + len(missing)))
for c in pre_existing:
    print("PREEXISTING: %s" % c)
for c in regressions:
    print("REGRESSION: %s" % c)
for c in missing:
    print("REGRESSION_MISSING: %s" % c)
PYEOF
AGG_OUT="$RESULTS/aggregate.out"
python3 -I "$AGG" "$PURECAP_XML" "$ORACLE_XML" | tee "$AGG_OUT"

get() { sed -n "s/^$1: //p" "$AGG_OUT" | head -1; }
RAW_TOTAL=$(get RAW_PURECAP_TOTAL);       RAW_TOTAL=${RAW_TOTAL:-0}
GATED_PASSING=$(get GATED_PASSING);       GATED_PASSING=${GATED_PASSING:-0}
GATED_TOTAL=$(get GATED_TOTAL);           GATED_TOTAL=${GATED_TOTAL:-0}
REGRESSIONS=$(get CHERI_REGRESSIONS);     REGRESSIONS=${REGRESSIONS:-0}
PREEXISTING=$(get PREEXISTING_FAILURES);  PREEXISTING=${PREEXISTING:-0}

echo "--- classification ---"
echo "raw purecap cases observed : $RAW_TOTAL"
echo "gated (oracle-passing) pass: $GATED_PASSING / $GATED_TOTAL"
echo "pre-existing (fail both)   : $PREEXISTING (documented, non-blocking)"
echo "CHERI regressions          : $REGRESSIONS"

# ----------------------------------------------------------------------------------------------
# Step 6: nonzero-count assertion + honest gate
# ----------------------------------------------------------------------------------------------
# A 0-fault gate over 0 tests is meaningless. Scout counted ~243 cases across ~50 execs; floor at
# 50 to catch a vacuous run.
if [ "$RAW_TOTAL" -lt 50 ]; then
    echo "ERROR: suspiciously low purecap test count ($RAW_TOTAL < 50) — likely a vacuous/broken run"
    exit 1
fi
if [ "$GATED_TOTAL" -eq 0 ]; then
    echo "ERROR: native oracle reported zero passing cases — cannot trust the gate"
    exit 1
fi

# ----------------------------------------------------------------------------------------------
# Step 7: SITL autotest (stretch) — bounded, orphan-reaping. Attempt it; DOCUMENT any blocker.
# autotest.py's own flow rebuilds ArduCopter with the HOST toolchain (board 'sitl'), which would
# test the NATIVE binary, not purecap. So we drive the PRE-BUILT purecap ArduCopter SITL directly
# under strace (a deeper/longer run than the old 30s init smoke — exercises param_io_timer, the
# AP16/AP46 ring path), and, if pymavlink is present, poke it over MAVLink. Hard-bounded so the
# background watchdog cannot kill a long run and orphan a sim holding the port.
# ----------------------------------------------------------------------------------------------
echo "=== Step 7: SITL autotest (stretch, bounded) ==="
AUTOTEST_FAULTS=0
AUTOTEST_STATUS="ATTEMPTED"
reap_sim() {
    # Reap orphaned sim/mavproxy processes. Patterns are specific (binary path / module) and do
    # NOT match this script (test.sh), avoiding the pkill-self-kill footgun.
    pkill -f "${BUILD_DIR}/bin/arducopter" 2>/dev/null || true
    pkill -f "mavproxy" 2>/dev/null || true
    pkill -f "pymavlink" 2>/dev/null || true
}
trap 'reap_sim' EXIT
ATLOG="$RESULTS/autotest.strace"
# 180s hard cap: enough for param load + arming/EKF + a short flight attempt; short enough to
# stay well under the watchdog. --defaults primes params; --synthetic-clock/--speedup run fast.
timeout --kill-after=20 200 strace -f -e trace=none -e signal=sigsegv,sigbus \
    "$BINARY" --model quad --speedup 10 --home 0,0,0,0 \
    --defaults Tools/autotest/default_params/copter.parm \
    >"$RESULTS/autotest.out" 2>"$ATLOG" &
SIM_PID=$!
# Give the sim time to initialize, then optionally poke it with pymavlink, then let it run out.
sleep 25
if python3 -I -c "import pymavlink" >/dev/null 2>&1; then
    echo "pymavlink present — poking SITL over MAVLink (TCP 5760)"
    python3 -I - << 'MAVEOF' 2>&1 | head -20 || true
try:
    from pymavlink import mavutil
    m = mavutil.mavlink_connection('tcp:127.0.0.1:5760', retries=3)
    m.wait_heartbeat(timeout=20)
    print("MAVLINK_HEARTBEAT: ok sys=%s comp=%s" % (m.target_system, m.target_component))
    for _ in range(10):
        msg = m.recv_match(blocking=True, timeout=5)
        if msg is None:
            break
    print("MAVLINK_POKE: ok")
except Exception as e:
    print("MAVLINK_POKE: blocked: %r" % e)
MAVEOF
else
    echo "pymavlink not available — MAVLink poke SKIPPED (install MAVProxy/pymavlink in the Dockerfile)"
    AUTOTEST_STATUS="DEGRADED(no-pymavlink)"
fi
wait "$SIM_PID" 2>/dev/null || true
reap_sim
AUTOTEST_FAULTS=$(grep -cE "$FAULT_RE" "$ATLOG" 2>/dev/null || true); AUTOTEST_FAULTS=${AUTOTEST_FAULTS:-0}
echo "AUTOTEST_STATUS: $AUTOTEST_STATUS"
echo "AUTOTEST CHERI faults: $AUTOTEST_FAULTS"
if [ "$AUTOTEST_FAULTS" -gt 0 ]; then
    echo "  --- autotest CHERI faults ---"
    grep -E "$FAULT_RE" "$ATLOG" | head -10
fi

# ----------------------------------------------------------------------------------------------
# Step 8: report + gate
# ----------------------------------------------------------------------------------------------
ALL_FAULTS=$((TOTAL_FAULTS + AUTOTEST_FAULTS))
echo ""
echo "=== SUMMARY ==="
echo "CHERI_FAULTS: $ALL_FAULTS   (unit-suite=$TOTAL_FAULTS autotest=$AUTOTEST_FAULTS)"
echo "CHERI_REGRESSIONS: $REGRESSIONS"
echo "PREEXISTING (non-blocking): $PREEXISTING"

# verify-test.sh computes the goal metric from this line (failing = total - passing). Report the
# GATED counts: passing == total exactly when every CHERI regression is fixed. Pre-existing
# oracle failures are excluded (they are not CHERI bugs and cannot be fixed by the port).
echo "CHERI_PIT_TESTS: ${GATED_PASSING}/${GATED_TOTAL}"

RC=0
if [ "$ALL_FAULTS" -gt 0 ]; then
    echo "FAIL: $ALL_FAULTS CHERI fault(s) across the suite"
    RC=1
fi
if [ "$REGRESSIONS" -gt 0 ]; then
    echo "FAIL: $REGRESSIONS CHERI regression(s) (pass natively, fail on purecap)"
    RC=1
fi
if [ "$RC" -eq 0 ]; then
    echo "=== Tests complete: PASS ($GATED_PASSING/$GATED_TOTAL gated, 0 faults, 0 regressions) ==="
else
    echo "=== Tests complete: FAIL ==="
fi
exit "$RC"
