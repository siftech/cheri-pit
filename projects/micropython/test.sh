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

# micropython -- Test the CHERI purecap build (Morello).
# Run from the upstream source root (the scratch tree during a port; the cloned source
# inside the project Dockerfile at reproduction time).
set -euo pipefail

# Locate the source root BEFORE opening the log. Normally this script is run FROM
# the source root (that is how the Dockerfile invokes it), but the port-time
# supervisor runs projects/<name>/test.sh from the monorepo root, where the relative
# binary path does not resolve. Falling back silently to "no binary" there would make
# the CHERI fault gate vacuous -- it would report success having run nothing -- so
# resolve the root explicitly and fail loudly if it cannot be found. This has to
# happen before the log is opened, because the summary block below is parsed back out
# of that same log and would otherwise be written to a different directory.
BINARY="ports/unix/build-standard/micropython"
if [ ! -f "$BINARY" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    for CANDIDATE in "${MICROPY_SRC:-}" "$SCRIPT_DIR"; do
        if [ -n "$CANDIDATE" ] && [ -f "$CANDIDATE/$BINARY" ]; then
            cd "$CANDIDATE" || exit 1
            break
        fi
    done
fi
if [ ! -f "$BINARY" ]; then
    echo "ERROR: Binary not found at $BINARY (cwd $(pwd)) -- run build.sh first, or set"
    echo "       MICROPY_SRC to the source root when running this script from elsewhere."
    exit 1
fi

LOGFILE="micropython-test.log"
exec > >(tee -a "$LOGFILE") 2>&1
ABS_PROG="$(cd "$(dirname "$BINARY")" && pwd)/$(basename "$BINARY")"

echo "=== micropython CHERI purecap test suite ==="
/morello/bin/morello_elf "$BINARY" | grep -q EF_AARCH64_CHERI_PURECAP || {
    echo "ERROR: $BINARY is not a purecap binary"; exit 1; }

# Smoke test
echo 'print("hello CHERI")' | "$ABS_PROG"

# The garbage collector is the most CHERI-sensitive subsystem in the interpreter:
# the conservative collector scans the C stack through a capability, and a
# mis-derived scan capability faults with CHERIBNDERR. Short scripts never trigger
# a collection, so a smoke test alone will NOT catch a broken GC -- an earlier
# revision of this port shipped with every gc.collect() faulting and still showed a
# green smoke test. Gate on an explicit collection before anything else.
echo "=== GC gate (explicit collection must not fault) ==="
"$ABS_PROG" -c 'import gc
gc.collect()
print("gc ok")'

# Upstream MicroPython CI runs the unix suite under `ulimit -n 1024`. The
# extmod/select_poll_fd.py test registers 6000 fds and REQUIRES the poll to fail
# with EINVAL, which only happens when RLIMIT_NOFILE is near the usual 1024.
# Containers commonly default to 1048576, which makes that test fail on ANY
# platform (it fails on a non-CHERI host build of the same ref too). Match CI.
ulimit -n 1024 || echo "WARNING: could not lower RLIMIT_NOFILE; select_poll_fd may fail"

# extmod/vfs_posix*.py create a scratch directory and remove it on success. If a
# previous run crashed, the leftover directory makes those tests print SKIP and exit,
# silently converting a real failure into a skip. The runner chdir's into tests/extmod,
# so the directory lands there; clean both locations to be safe.
rm -rf tests/extmod/micropy_test_dir tests/micropy_test_dir
rm -rf tests/extmod/vfs_posix_ilistdir_del_test_dir tests/vfs_posix_ilistdir_del_test_dir

# The suite is run TWICE, because the two things we must prove need different
# conditions and one interferes with the other:
#
#   PASS 1 (clean)  -- authoritative correctness. No tracing, so nothing perturbs
#                      timing. This is where the pass/fail count comes from.
#   PASS 2 (traced) -- authoritative fault gate. `-e trace=none` traces no syscalls
#                      so overhead is small, but every fatal signal is still reported
#                      with its si_code, which is how CHERI faults (0xa CHERITAG /
#                      0xc CHERIBNDERR / 0xd CHERIPERM) surface. Gating the WHOLE
#                      suite matters: a fault-free `print(1+1)` says nothing about
#                      real code paths, and an earlier revision of this recipe
#                      recorded "0 faults" on exactly that basis while uctypes tests
#                      were dying of CHERITAG.
#
# Why pass 2's pass/fail count is NOT authoritative: the latency strace adds to every
# syscall exposes a PTY-echo race in MicroPython's own tests/run-tests.py. Its only
# synchronisation point is `banner = get(True)`, which returns after 20 ms of silence
# (select.select([master], [], [], 0.02)). shared/runtime/pyexec.c calls
# mp_hal_stdio_mode_raw() -- which clears ECHO -- immediately BEFORE printing the
# banner, and cmdline/repl_inspect.py is the only suite test whose child writes to the
# tty first (-c print("test")), opening a window between that write and the tcsetattr.
# Tracing inflates the gap past 20 ms, so the harness writes input while the line
# discipline is still echoing and the input line appears twice.
# Measured: 35/35 pass untraced; ~4/47 traced runs fail, all byte-identical; the traced
# signal logs contain no signals at all. A harness race, not a capability fault and not
# CHERI-specific (upstream already lists cmdline/repl_lock.py in flaky_tests_to_ignore
# for REPL timing under QEMU). So correctness comes from pass 1 and faults from pass 2,
# rather than excluding the test from either.
echo "=== Test suite pass 1/2: correctness (untraced) ==="
cd tests
set +e
MICROPY_MICROPYTHON="$ABS_PROG" python3 ./run-tests.py
TEST_RC=$?
set -e
cd ..

# Parse the runner's OWN summary block -- never per-test progress lines.
SUMMARY_TESTS=$(grep -oE '^[0-9]+ tests performed' "$LOGFILE" | tail -1 | grep -oE '^[0-9]+' || echo 0)
SUMMARY_PASS=$(grep -oE '^[0-9]+ tests passed'    "$LOGFILE" | tail -1 | grep -oE '^[0-9]+' || echo 0)
SUMMARY_FAIL=$(grep -oE '^[0-9]+ tests failed'    "$LOGFILE" | tail -1 | grep -oE '^[0-9]+' || echo 0)
SUMMARY_SKIP=$(grep -oE '^[0-9]+ tests skipped'   "$LOGFILE" | tail -1 | grep -oE '^[0-9]+' || echo 0)

echo "TESTS_PERFORMED: $SUMMARY_TESTS"
echo "TESTS_PASSED:    $SUMMARY_PASS"
echo "TESTS_FAILED:    $SUMMARY_FAIL"
echo "TESTS_SKIPPED:   $SUMMARY_SKIP"
echo "RUNNER_EXIT:     $TEST_RC"

# Goal-metric contract for verify-test.sh (see templates/test.sh.tmpl). Reuses the runner's own
# summary numbers parsed above -- not a separate count that could drift from them.
echo "CHERI_PIT_TESTS: ${SUMMARY_PASS}/${SUMMARY_TESTS}"

# A 0-fault gate over 0 tests is meaningless. Assert the suite actually ran.
if [ "$SUMMARY_TESTS" -lt 900 ]; then
    echo "ERROR: only $SUMMARY_TESTS tests performed (expected >= 900) -- the suite did not"
    echo "       run to completion, so neither the pass count nor the fault gate can be trusted."
    exit 1
fi
if [ "$SUMMARY_PASS" -eq 0 ]; then
    echo "ERROR: 0 tests passed -- harness failure, not a real result"
    exit 1
fi

if [ "$SUMMARY_FAIL" -ne 0 ]; then
    echo "ERROR: $SUMMARY_FAIL test(s) failed"
    exit 1
fi

# PASS 2 -- the fault gate. Same suite, same binary, now under signal tracing.
# Its pass/fail count is deliberately ignored (see the note above); only signals count.
echo "=== Test suite pass 2/2: CHERI fault gate (traced) ==="
rm -rf tests/extmod/micropy_test_dir tests/micropy_test_dir
rm -rf tests/extmod/vfs_posix_ilistdir_del_test_dir tests/vfs_posix_ilistdir_del_test_dir
FAULT_LOG="cheri-signals.log"
rm -f "$FAULT_LOG"
# Clear any pre-existing core dumps so the check after this pass attributes only
# what THIS run produced.
find . -name core -type f -delete 2>/dev/null || true
cd tests
set +e
strace -f -e trace=none -e signal='!SIGCHLD,SIGWINCH,SIGPIPE' -o "../$FAULT_LOG" \
    env MICROPY_MICROPYTHON="$ABS_PROG" python3 ./run-tests.py > /dev/null 2>&1
set -e
cd ..
if [ ! -s "$FAULT_LOG" ]; then
    echo "ERROR: signal trace log is empty -- the fault gate did not run, so a"
    echo "       '0 faults' result would be vacuous."
    exit 1
fi

# CHERI fault gate over the whole suite.
echo "=== CHERI fault check ==="
CHERI_FAULTS=$(grep -c 'si_code=0x[acd]\b' "$FAULT_LOG" 2>/dev/null || true)
CHERI_FAULTS=${CHERI_FAULTS:-0}
echo "CHERI_FAULTS: $CHERI_FAULTS"
if [ "$CHERI_FAULTS" -gt 0 ]; then
    echo "ERROR: $CHERI_FAULTS CHERI fault(s) detected during the test suite:"
    grep -oE 'si_code=0x[acd]\b' "$FAULT_LOG" | sort | uniq -c
    exit 1
fi

# SIGBUS is also CHERI-relevant (BUS_ADRALN = unaligned capability access) and
# carries no CHERI si_code, so it must be checked separately.
BUS_FAULTS=$(grep -c 'SIGBUS' "$FAULT_LOG" 2>/dev/null || true)
BUS_FAULTS=${BUS_FAULTS:-0}
if [ "$BUS_FAULTS" -gt 0 ]; then
    echo "ERROR: $BUS_FAULTS SIGBUS (likely BUS_ADRALN -- unaligned capability access)"
    exit 1
fi

# Belt and braces: a core dump means something died, whether or not the trace
# attributed an si_code to it. During this port a thread-stack race produced core
# dumps that left the pass/fail count at 934/934 -- correctness alone would never
# have caught it, and stale cores from earlier runs are easy to mistake for noise.
CORES=$(find . -name core -type f 2>/dev/null | head -20)
if [ -n "$CORES" ]; then
    echo "ERROR: core dump(s) produced during the test suite:"
    echo "$CORES"
    exit 1
fi

echo "=== Tests complete: $SUMMARY_PASS/$SUMMARY_TESTS passed, 0 CHERI faults, 0 cores ==="
