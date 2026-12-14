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

# ncurses — Test the CHERI purecap build (Morello). FULL WORKING HARNESS (reopen).
#
# ncurses ships no upstream pass/fail suite. This harness drives the REAL programs
# (tic/infocmp/tput/toe/tabs/clear) and the non-interactive test/ demos headlessly, plus a
# -V load-smoke across EVERY built progs/ and test/ binary and a dynamic-load smoke of the
# C++ demo, all under a SINGLE `strace -f` whose fault gate matches BOTH the hex si_code
# (0xa-0xd) AND the symbolic SEGV_CPERR / SIGPROT rendering (the prior hollow gate's
# hex-only regex was blind to symbolic SEGV_CPERR). It asserts a NONZERO test count before
# trusting the 0-fault result, and reports the real pass/total.
#
# Run from the upstream source root with no arguments.
set -euo pipefail
LOGFILE="ncurses-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

# Export SRCROOT so the strace'd child harness (a fresh `bash "$HARNESS"`) inherits it; it
# runs under `set -u`, so an unexported SRCROOT/DB would abort it immediately.
export SRCROOT="$PWD"

# The shared libraries live in ./lib; the programs are dynamically linked against them.
# Export so every child of the strace harness (and the C++ demo) can resolve them. libc++
# is found via the -Wl,-rpath,/morello/musl/lib baked into the C++ links at build time.
export LD_LIBRARY_PATH="$SRCROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# Deterministic terminfo: pin TERM and compile our OWN DB with the just-built purecap tic,
# independent of any system/base-image terminfo database.
export TERM=xterm
export DB="$SRCROOT/.cheri-terminfo"
export TERMINFO="$DB"

if [ ! -x progs/tic ]; then
    echo "ERROR: progs/tic not found — run projects/ncurses/build.sh first"
    exit 1
fi

echo "=== Testing ncurses CHERI purecap build ==="

# ---------------------------------------------------------------------------------------
# The harness body runs as a child script so `strace -f` traces it and every program it
# forks. It records pass/total to a counts file that this outer script reads back.
# ---------------------------------------------------------------------------------------
HARNESS="$SRCROOT/.cheri-harness.sh"
COUNTS="$SRCROOT/.cheri-harness.counts"
rm -f "$COUNTS"

cat > "$HARNESS" <<'HARNESS_EOF'
#!/bin/bash
# Inner harness — inherits SRCROOT, DB, TERM, TERMINFO, LD_LIBRARY_PATH from the parent.
set -uo pipefail
cd "$SRCROOT"
PASS=0; TOTAL=0
TMP="$SRCROOT/.cheri-harness.tmp"; rm -rf "$TMP"; mkdir -p "$TMP" "$DB"

# chk: strict functional check — PASS iff the command string succeeds (rc 0).
chk() {
    local desc="$1"; shift
    TOTAL=$((TOTAL+1))
    if timeout 120 bash -c "$1" >/dev/null 2>&1; then
        PASS=$((PASS+1)); echo "PASS: $desc"
    else
        echo "FAIL: $desc (rc=$?)"
    fi
}
# smoke: lenient load check — PASS iff the program loaded and exited on its own without a
# crash signal (rc < 124: not a timeout-kill 124, not a signal 128+). The strace fault gate
# independently catches any CHERI fault regardless of this rc.
smoke() {
    local desc="$1"; shift
    TOTAL=$((TOTAL+1))
    local rc=0
    timeout 15 bash -c "$1" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -lt 124 ]; then
        PASS=$((PASS+1)); echo "PASS(smoke): $desc (rc=$rc)"
    else
        echo "FAIL(smoke): $desc (rc=$rc)"
    fi
}

# --- 1. tic: build the terminfo DB from the full in-tree source (large parser/writer) ---
chk "tic compile terminfo.src -> DB"      "progs/tic -x -o '$DB' misc/terminfo.src"
chk "tic check-only (-c) terminfo.src"    "progs/tic -c -x misc/terminfo.src"

# --- 2. infocmp round-trip + diff ---
chk "infocmp xterm (-A DB)"               "progs/infocmp -A '$DB' xterm"
chk "infocmp vt100 (-1)"                  "progs/infocmp -1 vt100"
chk "infocmp->tic->infocmp round-trip"    "progs/infocmp xterm > '$TMP/a.ti' && progs/tic -x -o '$DB' '$TMP/a.ti' && progs/infocmp xterm > '$TMP/b.ti' && diff '$TMP/a.ti' '$TMP/b.ti'"

# --- 3. tput / toe / tabs / clear (headless) ---
chk "tput cols"                           "progs/tput -T xterm cols"
chk "tput longname"                       "progs/tput -T xterm longname"
chk "tput sgr0 | od"                       "progs/tput -T xterm sgr0 | od -c"
chk "toe DB (list our compiled DB)"       "progs/toe '$DB'"
chk "toe -a (all terminfo dirs)"          "progs/toe -a"
chk "tabs -T xterm -d"                     "progs/tabs -T xterm -d"
chk "clear -T xterm | od"                  "progs/clear -T xterm | od -c"

# --- 4. test/test_tparm: the KEY tparm/tiparm (TPARM_ARG=intptr_t) varargs runtime gate ---
[ -x test/test_tparm ] && chk "test_tparm (intptr_t tparm path)" "test/test_tparm"

# --- 5. non-interactive setupterm demos ---
[ -x test/demo_terminfo ] && chk "demo_terminfo xterm"  "test/demo_terminfo -q xterm"
[ -x test/demo_termcap ]  && chk "demo_termcap xterm"   "test/demo_termcap -q xterm"
[ -x test/list_keys ]     && chk "list_keys xterm"      "test/list_keys xterm"
[ -x test/test_sgr ]      && chk "test_sgr xterm"        "test/test_sgr xterm"
[ -x test/test_vidputs ]  && chk "test_vidputs"          "test/test_vidputs -p"

# --- 6. putwin/getwin text-format round-trip (ext-putwin) via savescreen if built ---
[ -x test/savescreen ] && smoke "savescreen load" "test/savescreen -V"

# --- 7. -V load-smoke across EVERY built progs/ and test/ binary ---
#     (every program threads OPTS_COMMON "hV" through getopt, so -V prints the version and
#      exits WITHOUT opening a screen — a true load-and-run check of each binary.)
for d in progs test; do
    for bin in "$d"/*; do
        [ -f "$bin" ] && [ -x "$bin" ] || continue
        case "$bin" in *.sh|*.dat|*.in) continue;; esac
        smoke "load-smoke $bin -V" "'$bin' -V"
    done
done

# --- 8. C++ demo: dynamic-load smoke of libncurses++w.so + libc++ (the AP54 risk path) ---
#     c++/demo opens a screen via NCursesApplication, which runs the full purecap dynamic
#     load + C++ runtime init + emulated-TLS + static-initializer path (the AP54 risk) BEFORE
#     the interactive menu loop. It is an interactive menu, so feed it the "Quit" pattern
#     ('Q' selects the Quit item by name-match, CR activates it) on stdin for a deterministic
#     clean exit — NOT a scripted PTY, just a terminating keystroke so the load smoke returns.
[ -x c++/demo ] && smoke "c++/demo dynamic load + C++ runtime" "printf 'Q\\r' | c++/demo"

echo "$PASS $TOTAL" > "$SRCROOT/.cheri-harness.counts"
echo "HARNESS_SUMMARY: PASS=$PASS TOTAL=$TOTAL"
HARNESS_EOF
chmod +x "$HARNESS"

# --- Run the whole harness under one strace -f ---------------------------------------
echo "=== Running harness under strace -f (CHERI fault gate) ==="
STRACE_LOG="strace-output.log"
set +e
strace -f -e trace=none -e signal=sigsegv,sigbus -o "$STRACE_LOG" bash "$HARNESS"
HARNESS_RC=$?
set -e
echo "HARNESS_RC: $HARNESS_RC"

# --- CHERI fault gate: match BOTH hex si_code (0xa-0xd) AND symbolic SEGV_CPERR/SIGPROT ---
echo "=== CHERI fault check (strace) ==="
CHERI_FAULTS=$(grep -cE 'si_code=0x[abcd]\b|SEGV_CPERR|BUS_ADRALN|SIGPROT' "$STRACE_LOG" 2>/dev/null || true)
echo "CHERI_FAULTS: $CHERI_FAULTS"

# --- Read the harness pass/total ---
if [ ! -f "$COUNTS" ]; then
    echo "ERROR: harness produced no counts file — it did not run to completion"
    exit 1
fi
read -r PASS TOTAL < "$COUNTS"
PASS=${PASS:-0}; TOTAL=${TOTAL:-0}

# --- Assert a NONZERO test count before trusting a 0-fault gate (anti-hollow guard) ---
if [ "$TOTAL" -lt 1 ]; then
    echo "ERROR: zero tests ran — a 0-fault gate over 0 tests is meaningless (hollow)"
    exit 1
fi

# verify-test.sh reads this line to compute the goal metric (failing tests + faults).
echo "CHERI_PIT_TESTS: $PASS/$TOTAL"

if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected"
    exit 1
fi
if [ "$PASS" -lt "$TOTAL" ]; then
    echo "ERROR: $((TOTAL - PASS)) test(s) failed"
    exit 1
fi

echo "=== Tests complete: $PASS/$TOTAL passed, 0 CHERI faults ==="
