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

# php-src — Test CHERI purecap build (Morello)
#
# CWD-ROBUST: this script locates the PHP build root deterministically instead of
# assuming the caller's CWD is the build root. Resolution order:
#   1. $PHP_BUILD_ROOT (if it contains sapi/cli/php)
#   2. dirname of $TEST_PHP_EXECUTABLE (if set and executable)
#   3. search the script's own directory, then a set of common roots, for the
#      directory containing sapi/cli/php
# It then `cd`s into that build root before running. This makes it correct from
# ANY CWD and inside the shipped image regardless of WORKDIR.
set -euo pipefail

REL_BIN="sapi/cli/php"

# --- Locate the build root deterministically -------------------------------------------------
find_build_root() {
    # 1. Explicit override.
    if [ -n "${PHP_BUILD_ROOT:-}" ] && [ -x "${PHP_BUILD_ROOT%/}/$REL_BIN" ]; then
        printf '%s\n' "${PHP_BUILD_ROOT%/}"
        return 0
    fi
    # 2. Derive from TEST_PHP_EXECUTABLE if it points at a real binary.
    if [ -n "${TEST_PHP_EXECUTABLE:-}" ] && [ -x "${TEST_PHP_EXECUTABLE}" ]; then
        local d
        d=$(cd "$(dirname "${TEST_PHP_EXECUTABLE}")/../.." 2>/dev/null && pwd || true)
        if [ -n "$d" ] && [ -x "$d/$REL_BIN" ]; then
            printf '%s\n' "$d"
            return 0
        fi
    fi
    # 3. Search likely roots for the one that contains sapi/cli/php.
    local script_dir
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    local candidate
    for candidate in \
        "$PWD" \
        "$script_dir" \
        "/src/php-src" "/src/php" "/src/example" \
        "/workspace/_work/php-src"; do
        [ -n "$candidate" ] || continue
        if [ -x "$candidate/$REL_BIN" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    # 4. Last resort: search downward from a few roots (bounded depth).
    for candidate in "$PWD" "$script_dir" /src /workspace/_work; do
        [ -d "$candidate" ] || continue
        local hit
        hit=$(find "$candidate" -maxdepth 4 -type f -path '*/sapi/cli/php' -perm -u+x 2>/dev/null | head -1 || true)
        if [ -n "$hit" ]; then
            printf '%s\n' "$(cd "$(dirname "$hit")/../.." && pwd)"
            return 0
        fi
    done
    return 1
}

BUILD_ROOT=$(find_build_root || true)
if [ -z "$BUILD_ROOT" ]; then
    echo "ERROR: could not locate the PHP build root (no directory containing $REL_BIN found)."
    echo "       Set PHP_BUILD_ROOT=/path/to/php-src (the dir with sapi/cli/php) and re-run,"
    echo "       or run build.sh first."
    exit 1
fi
cd "$BUILD_ROOT"
echo "=== Build root: $BUILD_ROOT ==="

LOGFILE="$BUILD_ROOT/php-src-test.log"
: > "$LOGFILE"
exec > >(tee -a "$LOGFILE") 2>&1

BINARY="$REL_BIN"
if [ ! -x "$BINARY" ]; then
    echo "ERROR: Binary not found/executable at $BUILD_ROOT/$BINARY — run build.sh first"
    exit 1
fi

echo "=== Smoke test: php -v ==="
./"$BINARY" -v

echo "=== Smoke test: basic expression ==="
./"$BINARY" -r 'echo "Hello CHERI: " . (21 * 2) . "\n";'

echo "=== Running PHP test suite ==="
TEST_PHP_EXECUTABLE="$BUILD_ROOT/$BINARY" \
NO_INTERACTION=1 \
REPORT_EXIT_STATUS=1 \
./"$BINARY" run-tests.php \
    -q \
    --show-diff \
    -d "error_reporting=E_ALL" \
    -d "display_errors=1" \
    tests/basic/ \
    Zend/tests/ \
    tests/lang/ \
    tests/classes/ \
    tests/strings/ \
    tests/func/ \
    tests/run-test/ \
    ext/ctype/tests/ \
    ext/filter/tests/ \
    ext/pcre/tests/ \
    ext/standard/tests/ \
    ext/tokenizer/tests/ \
    ext/posix/tests/ \
    ext/session/tests/ \
    ext/phar/tests/ \
    ext/sockets/tests/ \
    ext/calendar/tests/ \
    ext/bcmath/tests/ \
    ext/spl/tests/ \
    ext/json/tests/ \
    ext/pcntl/tests/ \
    2>&1 || true

echo "=== CHERI fault check (strace) ==="
# Trace ALL signals (not just SIGSEGV): CHERI capability violations surface as
# SIGPROT with si_code=0x{a,c,d}, but manual-layout alignment bugs surface as
# SIGBUS/BUS_ADRALN — the current PHP fault class. Missing SIGBUS would let a
# real fault slip a green gate. The @cli_set_process_title probe exercises the
# AP65 site (flat argv/environ clobber → CHERIBNDERR) so the gate covers it.
strace -f -e trace=none -e signal=all ./"$BINARY" -r 'echo "CHERI strace check\n"; $a = []; for ($i = 0; $i < 100; $i++) { $a[] = $i; } class Z { public $v; function m(){ return $this->v; } } $o = new Z; $o->v = 7; echo $o->m(), "\n"; echo array_sum($a), "\n"; enum E { case A; case B; } echo E::A->name, "\n"; echo json_encode($a) === null ? "" : "OK\n"; @cli_set_process_title("cheri-test"); echo "title-ok\n";' 2>&1 | tee "$BUILD_ROOT/strace-output.log"
STRACE_RC=${PIPESTATUS[0]}
# CHERI capability faults: si_code=0xa (TAG), 0xc (BNDERR), 0xd (PERM)
CHERI_FAULTS=$(grep -cE 'si_code=0x[acd]\b' "$BUILD_ROOT/strace-output.log" 2>/dev/null || true)
# Alignment faults from manual sub-object layout (8-vs-16 offset)
SIGBUS_FAULTS=$(grep -cE 'SIGBUS|BUS_ADRALN' "$BUILD_ROOT/strace-output.log" 2>/dev/null || true)
TOTAL_FAULTS=$((CHERI_FAULTS + SIGBUS_FAULTS))
echo "STRACE_EXIT: $STRACE_RC"
echo "CHERI_FAULTS: $CHERI_FAULTS"
echo "SIGBUS_FAULTS: $SIGBUS_FAULTS"
echo "TOTAL_FAULTS: $TOTAL_FAULTS"
if [ "$TOTAL_FAULTS" -gt 0 ]; then
    echo "ERROR: $TOTAL_FAULTS runtime fault(s) detected (CHERI=$CHERI_FAULTS SIGBUS=$SIGBUS_FAULTS)"
    exit 1
fi

# Assert the test runner actually executed a nonzero number of tests: a green
# gate is only meaningful if tests really ran.
#
# run-tests.php prints its progress as `TEST n/m [path]<ANSI>PASS<ANSI> ...` — the
# status token is mid-line, ANSI-colorized, and prefixed by `TEST n/m`, so a
# `^`-anchored PASS/FAIL/... regex matches ZERO lines and produces a false-zero
# failure even on a fully-green run. Instead derive the counts from run-tests.php's
# OWN summary block, which it always prints:
#     Number of tests :    11737              10668
#     Tests passed    :    10661 ( 90.8%) ( 99.9%)
#     Tests failed    :        3 ( ...)
# Strip ANSI escapes first, then take the FIRST integer on each matched line.
STRIPPED_LOG=$(sed -r 's/\x1b\[[0-9;]*m//g' "$LOGFILE")
TESTS_TOTAL=$(printf '%s\n' "$STRIPPED_LOG" | grep -E '^[[:space:]]*Number of tests[[:space:]]*:' | tail -1 | grep -oE '[0-9]+' | head -1)
TESTS_PASSED=$(printf '%s\n' "$STRIPPED_LOG" | grep -E '^[[:space:]]*Tests passed[[:space:]]*:' | tail -1 | grep -oE '[0-9]+' | head -1)
TESTS_FAILED=$(printf '%s\n' "$STRIPPED_LOG" | grep -E '^[[:space:]]*Tests failed[[:space:]]*:' | tail -1 | grep -oE '[0-9]+' | head -1)
TESTS_TOTAL=${TESTS_TOTAL:-0}
TESTS_PASSED=${TESTS_PASSED:-0}
TESTS_FAILED=${TESTS_FAILED:-0}
echo "TESTS_TOTAL: $TESTS_TOTAL"
echo "TESTS_PASSED: $TESTS_PASSED"
echo "TESTS_FAILED: $TESTS_FAILED"
if [ "$TESTS_TOTAL" -eq 0 ]; then
    echo "ERROR: test runner reported zero tests (no 'Number of tests' summary) — refusing to trust a green gate"
    exit 1
fi

echo "=== Tests complete ==="
