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

# postgres — CHERI purecap FULL pg_regress gate (Morello).
#
# SCOPE (verified; supersedes the boot milestone and the multiuser milestone, both of which are
# now the floor rather than the goal):
#   (a) initdb                            -> exit 0 + "Success. ... start the database server"
#   (b) REAL multiuser postmaster         -> "ready to accept connections"
#   (c) concurrent clients                -> two simultaneous psql sessions:
#         SELECT 1 -> 1 ; CREATE/INSERT/count -> 2 ; a second session runs correctly while the
#         first holds a long pg_sleep
#   (d) THE FULL UPSTREAM pg_regress SUITE — every test in `src/test/regress/parallel_schedule`,
#       231 tests, in schedule order, against the live postmaster.  Nothing is skipped, nothing
#       is reduced, and NO expected-output (.out) file is modified anywhere in this port.
#   (e) clean fast shutdown
#   Client smoke (folded in from the former client-only port so no coverage is lost, 10 stages):
#         psql/pg_config/pg_dump/pg_restore/pg_isready/createdb/pgbench/pg_amcheck version+help,
#         plus a libpq program: PQlibVersion + PQconninfoParse + PQconndefaults + a PQconnectdb
#         to a dead endpoint that must fail GRACEFULLY (CONNECTION_BAD + message), no CHERI fault.
#
# HEADLINE PROPERTY, hard-gated below: **ZERO CHERI faults** (si_code in {0xa,0xc,0xd}) across the
# ENTIRE postmaster session — all 231 tests, every backend and auxiliary process. Any fault, in any
# stage, fails the gate.
#
# ---------------------------------------------------------------------------------------------
# EXPECTED RESULT: 229 ok / 2 not ok / 231, 0 CHERI faults.
#
# The two failures are the port's two documented Known Limitations. They are NOT skipped and NOT
# excluded from the run: they EXECUTE like every other test, and their outcome is asserted against
# an explicit named XFAIL list ($XFAIL_TESTS).  The assertion is a SET EQUALITY, so it fails in
# BOTH directions:
#   * a THIRD test failing            -> "REGRESSION" -> gate FAILS
#   * an XFAIL test starting to PASS   -> "LIMITATION FIXED" -> gate FAILS, loudly, telling the
#                                        maintainer to update the recipe (PATCHES.md + this list)
# Justification for each entry (full reasoning in PATCHES.md, "Known Limitations"):
#   - type_sanity : the test SQL hardcodes `typbyval => typlen IN (1,2,4,8)` and
#                   `typalign IN ('c','s','i','d')`.  On a purecap ABI a pointer-sized by-value
#                   type (`internal`, `pg_ddl_command`) has typlen 16 and TYPALIGN_CAP 'p'.
#                   Passing requires editing the test (PROHIBITED) or declaring a typlen narrower
#                   than the value's real width, which would make store_att_byval silently drop a
#                   capability tag.  See PATCHES.md "Known Limitation 1".
#   - vacuum      : needs 8-byte PAGE ITEM alignment (largest indexable btree value 2688 vs 2704).
#                   Raising BTMaxItemSize was TRIED and produced an incoherent state (an accepted
#                   INSERT whose index cannot then be built), so it was deliberately restored.
#                   See PATCHES.md "Known Limitation 2".
# ---------------------------------------------------------------------------------------------
#
# HARNESS DESIGN (this shape is load-bearing — do not "simplify" it back):
#   * ONE pg_regress invocation PER TEST (`--use-existing` after the first) against ONE persistent
#     cluster, in parallel_schedule order.  A plain `make installcheck` scored 64/231 on this port
#     purely from a CRASH CASCADE — one faulting backend makes the postmaster reset the cluster and
#     every concurrent/subsequent test then fails on connection — while the true rate was 160/231.
#     Per-test invocation removes that masking and yields per-test CHERI-fault deltas.  The same
#     harness run against a non-CHERI reference build of the same pinned ref scores 231/231, so it
#     is measured to contribute zero artifact failures.
#   * The postmaster is launched DIRECTLY in the background under SIGNALS-ONLY tracing
#     (`strace -f -e trace=none -e signal=all`).  Full syscall tracing over 231 tests produces a
#     multi-gigabyte trace; signals-only still records every si_code, which is all the gate needs.
#   * NEVER `pg_ctl -w start/stop` under tracing: in the DooD/rootless container pg_ctl's `-w`
#     readiness/shutdown probe fork never returns.  Readiness is a BOUNDED poll; shutdown is SIGINT
#     to the real PID from $DATADIR/postmaster.pid.  An EXIT trap guarantees the postmaster is never
#     left holding the binary if an earlier stage fails.
#
# PostgreSQL refuses to run as root, so this script runs the binaries as an unprivileged
# user ($PGTEST_USER, default "pgtest"), which it creates if absent.
set -uo pipefail
LOGFILE="postgres-test.log"
exec > >(tee -a "$LOGFILE") 2>&1

PREFIX="${PREFIX:-/opt/pg}"
PGTEST_USER="${PGTEST_USER:-pgtest}"
DATADIR="${DATADIR:-/tmp/pgdata_full}"
# Trace/output files MUST live outside DATADIR — initdb refuses a non-empty data dir.
WORKDIR="${WORKDIR:-/tmp/pgfull-test}"
# Unix-socket dir for the postmaster (kept out of /tmp's shared namespace).
SOCKDIR="${WORKDIR}/sock"
PGPORT="${PGPORT:-54329}"

# Source tree root (for pg_regress + the schedule). Defaults to the cwd, which is the upstream
# source root when this script is invoked from there (scratch tree / Docker /src/postgres).
SRCROOT="${SRCROOT:-$PWD}"
REGRESS_DIR="$SRCROOT/src/test/regress"

# The port's two Known Limitations. EXACT expected-failure set — see the block above.
XFAIL_TESTS="type_sanity vacuum"
# The full upstream suite size at this pinned ref. Asserted, so a truncated run cannot pass.
EXPECTED_NTESTS=231

CC=/morello/llvm/bin/clang
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"

INITDB="${PREFIX}/bin/initdb"
POSTGRES="${PREFIX}/bin/postgres"
PSQL="${PREFIX}/bin/psql"

# Server + key client binaries: must exist and be purecap ELFs.
VERIFY_BINARIES="
${PREFIX}/bin/postgres
${PREFIX}/bin/initdb
${PREFIX}/bin/pg_ctl
${PREFIX}/lib/libpq.so.5.18
${PREFIX}/bin/psql
${PREFIX}/bin/pg_config
${PREFIX}/bin/pg_dump
${PREFIX}/bin/pgbench
"

for BINARY in $VERIFY_BINARIES; do
    if [ ! -f "$BINARY" ]; then
        echo "ERROR: Binary not found at $BINARY — run projects/postgres/build.sh first"
        exit 1
    fi
done

echo "=== Verifying purecap ELFs ==="
for BINARY in $VERIFY_BINARIES; do
    /morello/bin/morello_elf "$BINARY" | grep -q EF_AARCH64_CHERI_PURECAP \
        || { echo "ERROR: $BINARY is not EF_AARCH64_CHERI_PURECAP"; exit 1; }
    echo "OK: purecap — $BINARY"
done

# --- Provision an unprivileged user (PostgreSQL refuses to run as root) --------------
if ! id "$PGTEST_USER" >/dev/null 2>&1; then
    echo "=== Creating unprivileged user $PGTEST_USER ==="
    useradd -m "$PGTEST_USER" || adduser -D "$PGTEST_USER"
fi
# DATADIR must NOT exist / be empty when initdb runs — let initdb create it.
# A FRESH cluster is MANDATORY: t_hoff and the index data offset are on-disk layout, so a
# pre-existing data directory from a differently-aligned build is not valid (see PATCHES.md).
rm -rf "$DATADIR" "$WORKDIR"
mkdir -p "$WORKDIR" "$SOCKDIR"
DATADIR_PARENT="$(dirname "$DATADIR")"
mkdir -p "$DATADIR_PARENT"
chown -R "$PGTEST_USER" "$WORKDIR" "$DATADIR_PARENT" "$PREFIX"

# initdb/postgres/psql load libpq from $PREFIX/lib.
export LD_LIBRARY_PATH="${PREFIX}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# --- Build the regression driver + test-support module --------------------------------
# The top-level `make` does not build src/test/regress; the full suite needs pg_regress and
# regress.so (loaded by test_setup). Both are purecap-verified before use.
if [ ! -d "$REGRESS_DIR" ]; then
    echo "ERROR: source regress dir not found at $REGRESS_DIR (set SRCROOT to the source root)"
    exit 1
fi
echo "=== Building pg_regress + regress.so (purecap) ==="
make -C "$REGRESS_DIR" all || { echo "ERROR: could not build src/test/regress"; exit 1; }
for A in "$REGRESS_DIR/pg_regress" "$REGRESS_DIR/regress.so"; do
    [ -f "$A" ] || { echo "ERROR: $A was not built"; exit 1; }
    /morello/bin/morello_elf "$A" | grep -q EF_AARCH64_CHERI_PURECAP \
        || { echo "ERROR: $A is not EF_AARCH64_CHERI_PURECAP"; exit 1; }
    echo "OK: purecap — $A"
done
PKGLIBDIR="$("${PREFIX}/bin/pg_config" --pkglibdir)"
cp -f "$REGRESS_DIR/regress.so" "$PKGLIBDIR/regress.so"
chown "$PGTEST_USER" "$PKGLIBDIR/regress.so" 2>/dev/null || true
# pg_regress writes into the source tree (results/, tmp_check/); make it writable by pgtest.
chown -R "$PGTEST_USER" "$REGRESS_DIR" 2>/dev/null || true

# --- The ordered test list, straight out of parallel_schedule -------------------------
# Every `test:` line, in file order, expanded to one test per line. Nothing filtered.
TESTLIST="$WORKDIR/testlist"
grep '^test:' "$REGRESS_DIR/parallel_schedule" | sed 's/^test: *//' | tr ' ' '\n' \
    | grep -v '^$' > "$TESTLIST"
NTESTS=$(wc -l < "$TESTLIST")
echo "=== full pg_regress schedule: $NTESTS tests ==="
if [ "$NTESTS" -ne "$EXPECTED_NTESTS" ]; then
    echo "ERROR: expected $EXPECTED_NTESTS tests in parallel_schedule, found $NTESTS."
    echo "       The suite size changed — do NOT lower the expectation; re-measure the port."
    exit 1
fi

STAGE_TOTAL=0
STAGE_PASS=0

# Safety net: the postmaster runs as a background process (a strace-safe replacement for
# `pg_ctl -w`, which hangs under tracing in a rootless container). Make sure it is never left
# holding the binary if a stage fails before the clean-stop stage. The clean-shutdown stage is
# still the ASSERTED shutdown path; this trap only fires on an early/error exit.
cleanup_postmaster() {
    local pmpid
    pmpid="$(sed -n '1p' "$DATADIR/postmaster.pid" 2>/dev/null || true)"
    if [ -n "$pmpid" ] && kill -0 "$pmpid" 2>/dev/null; then
        kill -INT "$pmpid" 2>/dev/null || true
        for _ in $(seq 1 30); do kill -0 "$pmpid" 2>/dev/null || break; sleep 1; done
        kill -KILL "$pmpid" 2>/dev/null || true
    fi
}
trap cleanup_postmaster EXIT

# faults_of <trace-file> — count CHERI faults (si_code 0xa CHERITAG / 0xc CHERIBNDERR / 0xd CHERIPERM).
faults_of() {
    local n
    n=$(grep -c 'si_code=0x[acd]' "$1" 2>/dev/null || true)
    echo "${n:-0}"
}

# fault_check <trace-file> <label> — exit the gate if the trace has any CHERI fault.
fault_check() {
    local trace="$1"; local label="$2"
    local faults
    faults=$(faults_of "$trace")
    echo "[$label] CHERI_FAULTS: ${faults}"
    if [ "${faults}" -ne 0 ]; then
        echo "ERROR: [$label] ${faults} CHERI fault(s) detected (si_code=0x[acd])"
        grep 'si_code=0x[acd]' "$trace" | head
        exit 1
    fi
}

# run_stage <label> <trace-file> <command...> — run as the unprivileged user under full strace,
# then FAIL if any CHERI fault appears. Increments STAGE_TOTAL; returns the command's exit code.
# (Full syscall tracing is fine for these short-lived stages; the 231-test postmaster session uses
# signals-only tracing instead — see the header.)
run_stage() {
    local label="$1"; shift
    local trace="$1"; shift
    STAGE_TOTAL=$((STAGE_TOTAL+1))
    echo "=== [$label] $* ==="
    su "$PGTEST_USER" -c "cd '$WORKDIR' && LD_LIBRARY_PATH='$LD_LIBRARY_PATH' PGPORT='$PGPORT' PGHOST='$SOCKDIR' strace -f -o '$trace' $*"
    local rc=$?
    fault_check "$trace" "$label"
    echo "[$label] EXIT: $rc"
    return "$rc"
}

# client_stage <label> <command-string> — a client tool that must exit 0 with 0 CHERI faults.
client_stage() {
    local label="$1"; shift
    run_stage "$label" "$WORKDIR/${label}.trace" "$@" > "$WORKDIR/${label}.out" 2>&1
    local rc=$?
    sed 's/^/    /' "$WORKDIR/${label}.out" || true
    if [ "$rc" -ne 0 ]; then
        echo "ERROR: [$label] non-zero exit ($rc)"
        exit 1
    fi
    STAGE_PASS=$((STAGE_PASS+1))
    echo "PASS: [$label] (exit 0, 0 CHERI faults)"
}

# psql_as <sql> — run one psql -c against the live server as pgtest (unix socket).
psql_as() {
    local sql="$1"
    su "$PGTEST_USER" -c "LD_LIBRARY_PATH='$LD_LIBRARY_PATH' '$PSQL' -h '$SOCKDIR' -p '$PGPORT' -d postgres -tAc \"$sql\""
}

# ============================ (a) initdb ============================
run_stage "initdb" "$WORKDIR/initdb.trace" \
    "'$INITDB' -D '$DATADIR'" > "$WORKDIR/initdb.out" 2>&1 || true
cat "$WORKDIR/initdb.out"
if ! grep -q "Success" "$WORKDIR/initdb.out"; then
    echo "ERROR: initdb did not report Success"
    exit 1
fi
STAGE_PASS=$((STAGE_PASS+1))
echo "PASS: [initdb] Success, 0 CHERI faults"

# Listen only on the private unix socket (no TCP), quiet logging. max_connections must be large
# enough for the full suite's parallel groups.
su "$PGTEST_USER" -c "cat >> '$DATADIR/postgresql.conf'" <<EOF
listen_addresses = ''
unix_socket_directories = '$SOCKDIR'
port = $PGPORT
logging_collector = off
max_connections = 100
EOF

# ============================ (b) real multiuser postmaster ============================
# Launch `postgres` DIRECTLY under SIGNALS-ONLY strace -f so every forked backend/aux process is
# covered for the whole session (231 tests) without a multi-GB syscall trace. Readiness is a
# BOUNDED poll — never `pg_ctl -w` (see the header's harness note).
STAGE_TOTAL=$((STAGE_TOTAL+1))
POSTMASTER_TRACE="$WORKDIR/postmaster.trace"
SERVERLOG="$WORKDIR/server.log"
: > "$SERVERLOG"
chown "$PGTEST_USER" "$SERVERLOG" 2>/dev/null || true
echo "=== [postmaster] launch postgres directly under strace -f (signals only) ==="
su "$PGTEST_USER" -c "cd '$WORKDIR' && LD_LIBRARY_PATH='$LD_LIBRARY_PATH' \
    strace -f -e trace=none -e signal=all -o '$POSTMASTER_TRACE' \
    '$POSTGRES' -D '$DATADIR' -k '$SOCKDIR' -c listen_addresses='' \
    >> '$SERVERLOG' 2>&1 &
    echo \$! > '$WORKDIR/launch.pid'"
sleep 1
LAUNCH_PID="$(cat "$WORKDIR/launch.pid" 2>/dev/null || true)"
echo "    strace/postmaster launch pid = ${LAUNCH_PID:-unknown}"

# wait_ready <seconds> — bounded readiness / crash-recovery wait. NO pg_ctl -w.
wait_ready() {
    local n="${1:-90}"
    for _ in $(seq 1 "$n"); do
        if su "$PGTEST_USER" -c "LD_LIBRARY_PATH='$LD_LIBRARY_PATH' '${PREFIX}/bin/pg_isready' -h '$SOCKDIR' -p '$PGPORT'" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 1
}
if ! wait_ready 60; then
    if ! grep -q "ready to accept connections" "$SERVERLOG" 2>/dev/null; then
        echo "ERROR: [postmaster] did not reach readiness within 60s"
        sed 's/^/    server.log: /' "$SERVERLOG" 2>/dev/null | tail -30 || true
        fault_check "$POSTMASTER_TRACE" "postmaster"
        exit 1
    fi
fi
sed 's/^/    server.log: /' "$SERVERLOG" 2>/dev/null || true
echo "PASS: [postmaster] ready to accept connections"
STAGE_PASS=$((STAGE_PASS+1))

# ============================ (c) concurrent clients ============================
STAGE_TOTAL=$((STAGE_TOTAL+1))
echo "=== [concurrent] two simultaneous psql sessions ==="
CONC_FAIL=0

OUT1=$(psql_as "SELECT 1;")
echo "    SELECT 1 -> '$OUT1'"
[ "$OUT1" = "1" ] || { echo "ERROR: SELECT 1 did not return 1"; CONC_FAIL=1; }

psql_as "CREATE TABLE mu_t(id int);" >/dev/null || CONC_FAIL=1
psql_as "INSERT INTO mu_t VALUES (1),(2);" >/dev/null || CONC_FAIL=1
OUT2=$(psql_as "SELECT count(*) FROM mu_t;")
echo "    SELECT count(*) FROM mu_t -> '$OUT2'"
[ "$OUT2" = "2" ] || { echo "ERROR: count(*) after 2 inserts != 2"; CONC_FAIL=1; }

echo "    starting a long pg_sleep session in the background ..."
su "$PGTEST_USER" -c "LD_LIBRARY_PATH='$LD_LIBRARY_PATH' '$PSQL' -h '$SOCKDIR' -p '$PGPORT' -d postgres \
    -tAc 'SELECT pg_sleep(5), count(*) FROM mu_t;'" > "$WORKDIR/sleep-session.out" 2>&1 &
SLEEP_PID=$!
sleep 1   # ensure the sleeper is connected and holding its session open
OUT3=$(psql_as "SELECT count(*) FROM mu_t;")
echo "    concurrent SELECT count(*) (during pg_sleep) -> '$OUT3'"
[ "$OUT3" = "2" ] || { echo "ERROR: concurrent count(*) != 2"; CONC_FAIL=1; }
wait "$SLEEP_PID"
SLEEP_RC=$?
SLEEP_OUT=$(cat "$WORKDIR/sleep-session.out")
echo "    long session result -> '$SLEEP_OUT' (rc=$SLEEP_RC)"
[ "$SLEEP_RC" -eq 0 ] || { echo "ERROR: long pg_sleep session failed"; CONC_FAIL=1; }
echo "$SLEEP_OUT" | grep -q "2" || { echo "ERROR: long session did not see count 2"; CONC_FAIL=1; }

if [ "$CONC_FAIL" -ne 0 ]; then
    echo "ERROR: [concurrent] one or more concurrent-client checks failed"
    exit 1
fi
echo "PASS: [concurrent] concurrent sessions returned correct results"
STAGE_PASS=$((STAGE_PASS+1))

# ============================ (d) FULL pg_regress suite (231 tests) ============================
# One pg_regress invocation per test, in parallel_schedule order, against the ONE live cluster.
# The first invocation creates the `regression` database; the rest use --use-existing.
# Per-test CHERI-fault deltas are read from the postmaster's signals-only trace.
RESULTS="$WORKDIR/per-test-results.tsv"
: > "$RESULTS"
echo "=== [pg_regress] FULL parallel_schedule: $NTESTS tests, one invocation each ==="
STAGE_TOTAL=$((STAGE_TOTAL + NTESTS))
IDX=0
FIRST=1
SERVER_LOST=0
while read -r T; do
    IDX=$((IDX+1))
    # A previous test may have crashed a backend; wait out crash recovery (bounded).
    if ! wait_ready 90; then
        echo "ERROR: server not recoverable before test $IDX ($T)"
        printf '%d\t%s\tSERVER_DOWN\t-\t0\n' "$IDX" "$T" >> "$RESULTS"
        SERVER_LOST=1
        break
    fi
    F_BEFORE=$(faults_of "$POSTMASTER_TRACE")
    su "$PGTEST_USER" -c ": > '$REGRESS_DIR/regression.diffs'" 2>/dev/null || true
    UE="--use-existing"
    [ "$FIRST" -eq 1 ] && UE=""
    OUT="$WORKDIR/t.out"
    su "$PGTEST_USER" -c "cd '$REGRESS_DIR' && LD_LIBRARY_PATH='$LD_LIBRARY_PATH' \
        ./pg_regress --inputdir='$REGRESS_DIR' --bindir='$PREFIX/bin' --dlpath='$PKGLIBDIR' \
          --host='$SOCKDIR' --port='$PGPORT' $UE '$T'" > "$OUT" 2>&1
    RC=$?
    FIRST=0
    F_AFTER=$(faults_of "$POSTMASTER_TRACE")
    DF=$(( F_AFTER - F_BEFORE ))
    VERD=$(grep -oE '^(not ok|ok) ' "$OUT" | head -1 | tr -d ' ')
    [ -z "$VERD" ] && VERD="NORESULT"
    if [ "$VERD" != "ok" ] && [ -s "$REGRESS_DIR/regression.diffs" ]; then
        cp -f "$REGRESS_DIR/regression.diffs" "$WORKDIR/diff.${T}" 2>/dev/null || true
    fi
    printf '%d\t%s\t%s\t%s\t%d\n' "$IDX" "$T" "$VERD" "$RC" "$DF" >> "$RESULTS"
    printf '%3d/%d %-28s %-8s rc=%-3s faults=%d\n' "$IDX" "$NTESTS" "$T" "$VERD" "$RC" "$DF"
done < "$TESTLIST"

TESTS_RUN=$(wc -l < "$RESULTS")
NPASS=$(awk -F'\t' '$3=="ok"' "$RESULTS" | wc -l)
ACTUAL_FAIL=$(awk -F'\t' '$3!="ok" {print $2}' "$RESULTS" | sort | tr '\n' ' ' | sed 's/ *$//')
EXPECT_FAIL=$(echo "$XFAIL_TESTS" | tr ' ' '\n' | grep -v '^$' | sort | tr '\n' ' ' | sed 's/ *$//')
SESSION_FAULTS=$(faults_of "$POSTMASTER_TRACE")

echo "=== [pg_regress] SUMMARY: ${NPASS} ok / $((TESTS_RUN - NPASS)) not ok / ${TESTS_RUN} run ==="
echo "    CHERI faults across the whole postmaster session so far: ${SESSION_FAULTS}"
echo "    expected-failure set (XFAIL): ${EXPECT_FAIL:-<none>}"
echo "    actual-failure set          : ${ACTUAL_FAIL:-<none>}"

REGRESS_GATE_FAIL=0

# (d.1) the whole suite must have RUN — a truncated run must never look like a pass.
if [ "$SERVER_LOST" -ne 0 ] || [ "$TESTS_RUN" -ne "$NTESTS" ]; then
    echo "ERROR: [pg_regress] only ${TESTS_RUN}/${NTESTS} tests ran (server lost: ${SERVER_LOST})"
    REGRESS_GATE_FAIL=1
fi

# (d.2) SET EQUALITY against the named XFAIL list. Fails in BOTH directions.
if [ "$ACTUAL_FAIL" != "$EXPECT_FAIL" ]; then
    REGRESS_GATE_FAIL=1
    echo "ERROR: [pg_regress] failure set does not match the expected Known-Limitation set."
    for T in $ACTUAL_FAIL; do
        case " $EXPECT_FAIL " in
            *" $T "*) ;;
            *) echo "  REGRESSION: '$T' failed but is NOT a documented Known Limitation."
               [ -f "$WORKDIR/diff.${T}" ] && sed 's/^/      diff: /' "$WORKDIR/diff.${T}" | head -60 ;;
        esac
    done
    for T in $EXPECT_FAIL; do
        case " $ACTUAL_FAIL " in
            *" $T "*) ;;
            *) echo "  LIMITATION FIXED: '$T' now PASSES. This is good news, and it means the"
               echo "      recipe is STALE: remove '$T' from XFAIL_TESTS in test.sh, drop its"
               echo "      Known Limitation from PATCHES.md, and re-run the finalizer so"
               echo "      project.yaml metrics are regenerated. Failing deliberately so this"
               echo "      cannot pass unnoticed." ;;
        esac
    done
fi

# (d.3) per-test CHERI-fault deltas must all be zero.
if awk -F'\t' '$5>0 {print "  CHERI FAULT: " $2 " (" $5 " fault(s))"; found=1} END{exit !found}' "$RESULTS"; then
    echo "ERROR: [pg_regress] one or more tests produced CHERI faults"
    REGRESS_GATE_FAIL=1
fi

# (d.4) THE headline property: zero CHERI faults across the entire session.
if [ "$SESSION_FAULTS" -ne 0 ]; then
    echo "ERROR: [pg_regress] ${SESSION_FAULTS} CHERI fault(s) in the postmaster session"
    grep 'si_code=0x[acd]' "$POSTMASTER_TRACE" | head
    REGRESS_GATE_FAIL=1
fi

if [ "$REGRESS_GATE_FAIL" -ne 0 ]; then
    echo "ERROR: [pg_regress] FULL-SUITE gate FAILED"
    exit 1
fi
STAGE_PASS=$((STAGE_PASS + NPASS))
echo "PASS: [pg_regress] ${NPASS}/${NTESTS} tests ok; the only failures are exactly the documented"
echo "      Known Limitations (${EXPECT_FAIL}); 0 CHERI faults across all ${NTESTS} tests."

# ============================ (e) stop the postmaster ============================
# SIGINT (fast shutdown) to the real PID from postmaster.pid — never `pg_ctl -w stop`.
STAGE_TOTAL=$((STAGE_TOTAL+1))
echo "=== [postmaster-stop] fast shutdown via SIGINT to postmaster.pid (no pg_ctl -w) ==="
PMPID="$(sed -n '1p' "$DATADIR/postmaster.pid" 2>/dev/null || true)"
echo "    postmaster.pid -> ${PMPID:-unknown}"
if [ -n "$PMPID" ] && kill -0 "$PMPID" 2>/dev/null; then
    kill -INT "$PMPID" 2>/dev/null || true
else
    echo "WARN: [postmaster-stop] no live postmaster.pid; signalling launch pid ${LAUNCH_PID:-none}"
    [ -n "${LAUNCH_PID:-}" ] && kill -INT "$LAUNCH_PID" 2>/dev/null || true
fi
STOPPED=0
for _ in $(seq 1 90); do
    if [ -n "$PMPID" ] && kill -0 "$PMPID" 2>/dev/null; then
        sleep 1
    else
        STOPPED=1; break
    fi
done
# Reap the backgrounded strace/su launcher so its trace is fully flushed to disk.
[ -n "${LAUNCH_PID:-}" ] && wait "$LAUNCH_PID" 2>/dev/null || true
if [ "$STOPPED" -ne 1 ]; then
    echo "ERROR: [postmaster-stop] postmaster (pid $PMPID) did not exit within 90s"
    exit 1
fi
sed 's/^/    server.log: /' "$SERVERLOG" 2>/dev/null | tail -5 || true
# Final whole-session assertion, now including shutdown/checkpoint.
fault_check "$POSTMASTER_TRACE" "postmaster-session"
echo "PASS: [postmaster-stop] clean shutdown, 0 CHERI faults across the whole session"
STAGE_PASS=$((STAGE_PASS+1))

# ============================ CLIENT smoke (folded in) =========================
# The server build (`make install`) also installs libpq + psql + all src/bin tools;
# these 10 stages preserve the coverage of the former client-only port.

client_stage psql-version   "'${PREFIX}/bin/psql' --version"
client_stage psql-help      "'${PREFIX}/bin/psql' --help"
client_stage pg_config      "'${PREFIX}/bin/pg_config'"
client_stage pg_dump-ver    "'${PREFIX}/bin/pg_dump' --version"
client_stage pg_restore-ver "'${PREFIX}/bin/pg_restore' --version"
client_stage pg_isready-hlp "'${PREFIX}/bin/pg_isready' --help"
client_stage createdb-ver   "'${PREFIX}/bin/createdb' --version"
client_stage pgbench-ver    "'${PREFIX}/bin/pgbench' --version"
client_stage pg_amcheck-ver "'${PREFIX}/bin/pg_amcheck' --version"

# --- Final client stage: a libpq program exercising the connection code path ----------
# Compiles against the INSTALLED libpq (${PREFIX}/include + ${PREFIX}/lib), then runs the
# program as the unprivileged user under strace. The connection attempt targets a dead
# endpoint and MUST fail gracefully (CONNECTION_BAD + message) with NO CHERI fault.
PROG="${WORKDIR}/libpq_smoke"
cat > "${PROG}.c" <<'EOF'
#include <stdio.h>
#include <string.h>
#include "libpq-fe.h"

int main(void)
{
    int rc = 0;

    /* 1. library version */
    int v = PQlibVersion();
    printf("PQlibVersion = %d\n", v);
    if (v <= 0) { fprintf(stderr, "FAIL: bad PQlibVersion\n"); rc = 1; }

    /* 2. conninfo parsing (pointer-heavy: builds a PQconninfoOption array) */
    char *errmsg = NULL;
    PQconninfoOption *opts =
        PQconninfoParse("host=localhost port=5432 dbname=nonexistent", &errmsg);
    if (opts == NULL) {
        fprintf(stderr, "FAIL: PQconninfoParse returned NULL: %s\n",
                errmsg ? errmsg : "(no message)");
        rc = 1;
    } else {
        int n = 0;
        for (PQconninfoOption *o = opts; o->keyword != NULL; o++) n++;
        printf("PQconninfoParse OK: %d option keywords\n", n);
        PQconninfoFree(opts);
    }
    if (errmsg) PQfreemem(errmsg);

    /* 2b. PQconndefaults(): allocates the full default option array (pointer-heavy) */
    PQconninfoOption *defs = PQconndefaults();
    if (defs == NULL) {
        fprintf(stderr, "FAIL: PQconndefaults returned NULL\n");
        rc = 1;
    } else {
        int nd = 0;
        for (PQconninfoOption *o = defs; o->keyword != NULL; o++) nd++;
        printf("PQconndefaults OK: %d default option keywords\n", nd);
        PQconninfoFree(defs);
    }

    /* 3. connection attempt to a dead endpoint: MUST fail gracefully, no CHERI fault. */
    PGconn *conn = PQconnectdb("host=127.0.0.1 port=1 dbname=nope connect_timeout=2");
    ConnStatusType st = PQstatus(conn);
    printf("PQstatus = %d (want %d = CONNECTION_BAD)\n", (int) st, (int) CONNECTION_BAD);
    if (st != CONNECTION_BAD) {
        fprintf(stderr, "FAIL: expected CONNECTION_BAD against dead endpoint\n");
        rc = 1;
    } else {
        const char *m = PQerrorMessage(conn);
        printf("expected connection error: %s", (m && *m) ? m : "(empty)\n");
        if (!(m && *m)) { fprintf(stderr, "FAIL: no error message on failed connect\n"); rc = 1; }
    }
    PQfinish(conn);

    if (rc == 0) printf("libpq_smoke: ALL CHECKS PASSED\n");
    return rc;
}
EOF

echo "=== compiling libpq smoke program (purecap, against installed libpq) ==="
$CC $PURECAP_FLAGS -Wcheri -Wcheri-capability-misuse -Wcheri-provenance \
    -I"${PREFIX}/include" \
    "${PROG}.c" -o "$PROG" \
    -L"${PREFIX}/lib" -lpq -fuse-ld=lld $PURECAP_FLAGS
/morello/bin/morello_elf "$PROG" | grep -q EF_AARCH64_CHERI_PURECAP \
    || { echo "ERROR: libpq smoke program is not purecap"; exit 1; }
chmod 755 "$PROG"

client_stage libpq-smoke "'$PROG'"

# ============================ verdict ==========================================
# STAGE_TOTAL counts: 1 initdb + 1 postmaster + 1 concurrent + 231 pg_regress tests + 1 stop
#                     + 10 client stages = 245.
# STAGE_PASS is short by exactly the 2 documented Known Limitations, which the (d.2) set-equality
# assertion above has already verified are EXACTLY {type_sanity, vacuum}.
NXFAIL=$(echo "$EXPECT_FAIL" | wc -w)
echo "=== FULL pg_regress gate complete: ${STAGE_PASS}/${STAGE_TOTAL} stages passing, 0 CHERI faults ==="
echo "    pg_regress: ${NPASS}/${NTESTS}; expected failures (Known Limitations): ${EXPECT_FAIL}"
if [ "$STAGE_PASS" -ne $((STAGE_TOTAL - NXFAIL)) ]; then
    echo "ERROR: stage tally mismatch — expected $((STAGE_TOTAL - NXFAIL)) passing, got ${STAGE_PASS}"
    exit 1
fi
# Goal-metric contract for verify-test.sh (see templates/test.sh.tmpl). Uses the STAGE tally,
# which is what project.yaml metrics record; the pg_regress-only figure is reported above.
echo "CHERI_PIT_TESTS: ${STAGE_PASS}/${STAGE_TOTAL}"

echo "GATE: PASS"
