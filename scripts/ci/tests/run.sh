#!/usr/bin/env bash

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
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#

#
# Self-test for scripts/ci/validate_port.sh with NO real docker and NO network: a fake `docker`
# (scripts/ci/tests/fakebin/docker) on PATH, and the isolation cases from the task's §9/§4.
# Run standalone: bash scripts/ci/tests/run.sh   (needs bash, flock, awk, timeout, python3+pyyaml).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
FAKEBIN="$HERE/fakebin"

PASS=0; FAIL=0
ok()     { printf '    PASS %s\n' "$1"; PASS=$((PASS+1)); }
bad()    { printf '    FAIL %s\n' "$1"; FAIL=$((FAIL+1)); }
check()  { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }   # expect success
refute() { local d="$1"; shift; if "$@"; then bad "$d"; else ok "$d"; fi; }   # expect failure
has()    { grep -q -- "$2" "$1"; }

# A missing required tool FAILS the self-test, naming the tool — never a silent skip: a self-test
# that skips when a tool is absent reports success without testing anything.
require_tools() {
  local miss=0 t
  # Every external command the job (validate_port.sh) and these tests still use after the watchdog
  # was made procps-free. NOT procps (ps/pgrep): the watchdog and the tests now read /proc. A
  # missing one FAILS by name, so a lint-image gap can never again hide behind a passing local run.
  for t in bash flock awk timeout python3 \
           grep sed cat tail tee df date find seq cp ln mktemp wc tr dirname env rm mkdir; do
    if ! command -v "$t" >/dev/null 2>&1; then bad "required tool missing: $t"; miss=1; fi
  done
  if ! python3 -c 'import yaml' >/dev/null 2>&1; then bad "required tool missing: python3 yaml module"; miss=1; fi
  return "$miss"
}
if ! require_tools; then
  echo "==== self-test: PASS=$PASS FAIL=$FAIL (required tools missing — see above) ===="
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Build a minimal repo context the script can run in; prints its path.
setup_workdir() {
  local d="$WORK/repo-$RANDOM"
  mkdir -p "$d/scripts/ci" "$d/infra/base" "$d/projects"
  cp "$REPO/scripts/ci/validate_port.sh" "$REPO/scripts/ci/changed_projects.sh" "$d/scripts/ci/"
  printf 'FROM scratch\n' > "$d/infra/base/Dockerfile"
  local p
  for p in zlib apr slowt poison bigp; do
    mkdir -p "$d/projects/$p"
    printf 'cross_compile: false\n' > "$d/projects/$p/project.yaml"
    printf '#!/bin/sh\necho stub\n' > "$d/projects/$p/test.sh"
  done
  printf '%s' "$d"
}

# Run the job in a fresh state + workdir. Sets globals RC, REPO_DIR, STATE (not in a $() subshell,
# so they survive). Extra args are NAME=VAL env settings. `exec` so a signal reaches the script.
# `env -i` with a minimal allow-list (PATH/HOME/TMPDIR) gives the job a CLEAN environment, so an
# inherited CI_*/GITLAB_*/VALIDATE_*/FAKE_* variable from the surrounding CI job cannot change the
# result (notably CI_JOB_TIMEOUT, which otherwise turned on the deadline guard in every case).
RC=0; REPO_DIR=""; STATE=""
run_job() {
  local out="$1"; shift
  REPO_DIR="$(setup_workdir)"
  STATE="$WORK/state-$RANDOM"; mkdir -p "$STATE/containers" "$STATE/images"
  ( cd "$REPO_DIR" && exec env -i \
      PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
      FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_SLOW_SLEEP=8 \
      VALIDATE_LOCK_FILE="$WORK/lock-$RANDOM" VALIDATE_LOCK_WAIT=3 VALIDATE_MIN_FREE_GB=0 \
      "$@" bash scripts/ci/validate_port.sh ) > "$out" 2>&1
  RC=$?
}
nlines()   { local n; n="$(wc -l < "$1" 2>/dev/null || echo 0)"; printf '%s' "${n// /}"; }
no_images() { [ -z "$(find "$STATE/images" -type f 2>/dev/null)" ]; }
no_conts()  { [ -z "$(find "$STATE/containers" -type f 2>/dev/null)" ]; }
cont_match() { find "$STATE/containers" -type f -name "$1" 2>/dev/null | grep -q .; }
eq() { [ "$1" = "$2" ]; }
ne() { [ "$1" != "$2" ]; }
no_dir()      { [ ! -d "$1" ]; }
# children of a pid via /proc (NO procps — the lint image has no pgrep): true if any process
# has ppid == $1 (field 4 of /proc/<pid>/stat; strip comm's parens first).
has_children() {
  local target="$1" d rest
  for d in /proc/[0-9]*; do
    [ -r "$d/stat" ] || continue
    rest="$(cat "$d/stat" 2>/dev/null)" || continue
    rest="${rest##*) }"
    # shellcheck disable=SC2086  # intentional split of the stat fields
    set -- $rest
    [ "${2:-}" = "$target" ] && return 0
  done
  return 1
}
no_children() { ! has_children "$1"; }

# Run flip_ports.sh in an isolated temp repo (it cd's to ITS OWN root). Args:
#   $1 out  $2 meta-pipeline-or-"NONE"  $3 flip's CI_PIPELINE_ID  $4 validated.txt content
flip_run() {
  local out="$1" metapl="$2" pipeline="$3" vcontent="$4"
  local T="$WORK/flip-$RANDOM"; mkdir -p "$T/scripts/ci"
  cp "$REPO/scripts/ci/flip_ports.sh" "$T/scripts/ci/"
  printf '%s\n' "$vcontent" > "$T/validated.txt"
  if [ "$metapl" != NONE ]; then printf 'CI_PIPELINE_ID=%s\nCI_JOB_ID=1\n' "$metapl" > "$T/validated.meta"; fi
  ( exec env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" PYTHONDONTWRITEBYTECODE=1 \
      CI_PIPELINE_ID="$pipeline" bash "$T/scripts/ci/flip_ports.sh" ) > "$out" 2>&1 || true
}

echo "== a. normal: two ports pass =="
run_job "$WORK/a.out" CI_JOB_ID=1001 VALIDATE_PROJECTS="zlib apr"
check  "exit 0"                      eq "$RC" 0
check  "results.txt has 2 lines"     eq "$(nlines "$REPO_DIR/results.txt")" 2
check  "validated.txt has 2 lines"   eq "$(nlines "$REPO_DIR/validated.txt")" 2
check  "digest is the built image id" has "$REPO_DIR/results.txt" 'zlib build=ok test=passed digest=sha256:img-zlib'
check  "no job images left"          no_images
check  "no labelled containers left" no_conts

echo "== b. lock held by a live process -> refuse, and publish nothing (empty, not the foreign file) =="
REPO_DIR="$(setup_workdir)"; printf 'FOREIGN\n' > "$REPO_DIR/validated.txt"; printf 'FOREIGN\n' > "$REPO_DIR/results.txt"
LK="$WORK/lock-b"; ( exec 9>"$LK"; flock 9; exec sleep 20 ) & holder=$!
sleep 0.5
STATE="$WORK/state-b"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" \
    VALIDATE_LOCK_FILE="$LK" VALIDATE_LOCK_WAIT=2 VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1002 VALIDATE_PROJECTS="zlib" bash scripts/ci/validate_port.sh ) > "$WORK/b.out" 2>&1
rcb=$?
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
check  "exit non-zero ($rcb)"        ne "$rcb" 0
check  "prints refusal"              has "$WORK/b.out" 'another validation holds'
# The closing "-----" separator must be on its OWN line: where fuser is present it prints the
# holder PID list with no trailing newline, which previously glued the separator onto it
# (" 123 456-----------------------"). An all-dashes line proves the PID list was terminated.
# (Where fuser/lsof is absent the separator is already its own line, so this still holds.)
check  "lock-refusal separator on its own line" has "$WORK/b.out" '^-\{20,\}$'
check  "validated.txt emptied (not the foreign file)" eq "$(nlines "$REPO_DIR/validated.txt")" 0
check  "results.txt emptied"         eq "$(nlines "$REPO_DIR/results.txt")" 0

echo "== c. stale lock FILE, no holder -> proceed =="
run_job "$WORK/c.out" CI_JOB_ID=1003 VALIDATE_PROJECTS="zlib"
check  "exit 0 (proceeded)"          eq "$RC" 0
check  "zlib validated"              has "$REPO_DIR/validated.txt" '^zlib '

echo "== d. stale cheri-validate-* container -> refuse, remove nothing =="
REPO_DIR="$(setup_workdir)"
STATE="$WORK/state-d"; mkdir -p "$STATE/containers" "$STATE/images"
printf 'status=Up\njob=99999\n' > "$STATE/containers/cheri-validate-fake"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" \
    VALIDATE_LOCK_FILE="$WORK/lock-d" VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1004 VALIDATE_PROJECTS="zlib" bash scripts/ci/validate_port.sh ) > "$WORK/d.out" 2>&1
rcd=$?
check  "exit non-zero ($rcd)"        ne "$rcd" 0
check  "lists the stale container"   has "$WORK/d.out" 'cheri-validate-fake'
check  "did not remove it"           test -f "$STATE/containers/cheri-validate-fake"

echo "== e. test timeout -> test=timeout, container gone, next port runs =="
run_job "$WORK/e.out" CI_JOB_ID=1005 VALIDATE_PROJECTS="slowt zlib" \
        FAKE_TEST_slowt=slow VALIDATE_TEST_TIMEOUT_slowt=2s VALIDATE_TEST_TIMEOUT=30s
check  "exit non-zero ($RC)"         ne "$RC" 0
check  "slowt test=timeout(2s)"      has "$REPO_DIR/results.txt" 'slowt build=ok test=timeout(2s)'
check  "next port (zlib) still ran"  has "$REPO_DIR/results.txt" 'zlib build=ok test=passed'
refute "slowt container killed+removed" cont_match 'cheri-validate-slowt-*'

echo "== f. TERM mid-port -> trap removes labelled containers + job images =="
REPO_DIR="$(setup_workdir)"
STATE="$WORK/state-f"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_SLOW_SLEEP=8 \
    VALIDATE_LOCK_FILE="$WORK/lock-f" VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1006 VALIDATE_TEST_TIMEOUT=1h VALIDATE_PROJECTS="slowt" \
    FAKE_TEST_slowt=slow bash scripts/ci/validate_port.sh ) > "$WORK/f.out" 2>&1 &
jobpid=$!
for _ in $(seq 1 100); do [ -f "$STATE/containers/cheri-validate-slowt-1006" ] && break; sleep 0.1; done
kill -TERM "$jobpid" 2>/dev/null; wait "$jobpid" 2>/dev/null; rcf=$?
check  "job exited non-zero on TERM ($rcf)"   ne "$rcf" 0
refute "trap removed labelled container"      cont_match 'cheri-validate-slowt-*'
check  "trap removed job images"              no_images

echo "== g. deadline: a passing port then a deadline-skipped port -> FAIL, passing port kept =="
# zlib fits (tiny limits) and passes; apr's 5h+5h budget cannot fit the 10000s window -> skipped.
run_job "$WORK/g.out" CI_JOB_ID=1007 CI_JOB_TIMEOUT=10000 VALIDATE_PROJECTS="zlib apr" \
        VALIDATE_BUILD_TIMEOUT_zlib=10s VALIDATE_TEST_TIMEOUT_zlib=10s \
        VALIDATE_BUILD_TIMEOUT_apr=5h  VALIDATE_TEST_TIMEOUT_apr=5h
check  "deadline skip FAILS the job (exit non-zero: $RC)" ne "$RC" 0
check  "apr not-run(deadline)"       has "$REPO_DIR/results.txt" 'apr not-run(deadline)'
check  "deadline guard announced on" has "$WORK/g.out" 'deadline guard: on, CI_JOB_TIMEOUT=10000s'
check  "passing port (zlib) kept in validated.txt" has "$REPO_DIR/validated.txt" '^zlib '
check  "validated has exactly 1 line" eq "$(nlines "$REPO_DIR/validated.txt")" 1

echo "== h. foreign line appended to validated.txt -> fail before artifacts, print it =="
run_job "$WORK/h.out" CI_JOB_ID=1008 VALIDATE_PROJECTS="zlib" FAKE_INJECT_VALIDATED="xxhash sha256:foreign"
check  "exit non-zero ($RC)"         ne "$RC" 0
check  "prints INTEGRITY"            has "$WORK/h.out" 'INTEGRITY'
check  "names the foreign port"      has "$WORK/h.out" 'xxhash'
check  "validated.txt emptied (no flip)" eq "$(nlines "$REPO_DIR/validated.txt")" 0
#   (case h IS case k: an integrity failure still empties validated.txt under the new keep-on-
#    normal-path rule, because a failing integrity check leaves NORMAL_PATH=0.)

echo "== i. one port passes, one FAILS its test -> only the passing port validated =="
run_job "$WORK/i.out" CI_JOB_ID=1009 VALIDATE_PROJECTS="zlib apr" FAKE_TEST_apr=fail
check  "exit non-zero ($RC)"             ne "$RC" 0
check  "results has zlib passed"         has "$REPO_DIR/results.txt" 'zlib build=ok test=passed'
check  "results has apr failed"          has "$REPO_DIR/results.txt" 'apr build=ok test=failed'
check  "validated has exactly 1 line"    eq "$(nlines "$REPO_DIR/validated.txt")" 1
check  "validated is zlib only"          has "$REPO_DIR/validated.txt" '^zlib '

echo "== j. one port passes, one TIMES OUT -> passing port still validated, timed-out container gone =="
run_job "$WORK/j.out" CI_JOB_ID=1010 VALIDATE_PROJECTS="zlib slowt" \
        FAKE_TEST_slowt=slow VALIDATE_TEST_TIMEOUT_slowt=2s VALIDATE_TEST_TIMEOUT=30s
check  "exit non-zero ($RC)"             ne "$RC" 0
check  "validated has exactly 1 line"    eq "$(nlines "$REPO_DIR/validated.txt")" 1
check  "validated is zlib only"          has "$REPO_DIR/validated.txt" '^zlib '
check  "slowt test=timeout(2s)"          has "$REPO_DIR/results.txt" 'slowt build=ok test=timeout(2s)'
refute "slowt container removed"         cont_match 'cheri-validate-slowt-*'

echo "== l. TERM mid-run AFTER one port passed -> abnormal exit empties validated.txt =="
REPO_DIR="$(setup_workdir)"
STATE="$WORK/state-l"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_SLOW_SLEEP=8 \
    VALIDATE_LOCK_FILE="$WORK/lock-l" VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1011 VALIDATE_TEST_TIMEOUT=1h VALIDATE_PROJECTS="zlib slowt" \
    FAKE_TEST_slowt=slow bash scripts/ci/validate_port.sh ) > "$WORK/l.out" 2>&1 &
jobpid=$!
for _ in $(seq 1 100); do [ -f "$STATE/containers/cheri-validate-slowt-1011" ] && break; sleep 0.1; done
kill -TERM "$jobpid" 2>/dev/null; wait "$jobpid" 2>/dev/null; rcl=$?
check  "job exited non-zero on TERM ($rcl)"       ne "$rcl" 0
check  "zlib HAD passed mid-run"                  has "$WORK/l.out" 'zlib test: ok'
check  "validated.txt emptied (abnormal exit)"    eq "$(nlines "$REPO_DIR/validated.txt")" 0

echo "== m. deadline guard announces itself (OFF when unset, on when set) =="
run_job "$WORK/m1.out" CI_JOB_ID=1012 VALIDATE_PROJECTS="zlib"
check  "OFF line when CI_JOB_TIMEOUT unset" has "$WORK/m1.out" 'deadline guard: OFF'
run_job "$WORK/m2.out" CI_JOB_ID=1013 CI_JOB_TIMEOUT=86400 VALIDATE_PROJECTS="zlib"
check  "on line when CI_JOB_TIMEOUT set"    has "$WORK/m2.out" 'deadline guard: on, CI_JOB_TIMEOUT=86400s'

echo "== n. a required tool missing from PATH -> self-test FAILS naming it =="
tb="$WORK/nobin-flock"; mkdir -p "$tb"
for t in bash dirname awk timeout python3; do ln -s "$(command -v "$t")" "$tb/$t" 2>/dev/null; done   # deliberately NO flock
PATH="$tb" "$(command -v bash)" "$REPO/scripts/ci/tests/run.sh" > "$WORK/n.out" 2>&1
nrc=$?
check  "missing-tool run exits non-zero ($nrc)" ne "$nrc" 0
check  "names the missing tool (flock)"         has "$WORK/n.out" 'required tool missing: flock'

echo "== o. regression: inherited CI_* in the PARENT must not reach the job (env -i isolates it) =="
# Without isolation, this leaked CI_JOB_TIMEOUT=3600 made every port not-run(deadline) (PASS=24
# FAIL=22 on GitLab). With env -i the job sees none of these, so it behaves exactly as the plain
# case a: two ports pass, two validated, deadline guard OFF.
export CI=true CI_JOB_TIMEOUT=3600 CI_PIPELINE_ID=1 GITLAB_CI=true GITLAB_USER_ID=9 CI_JOB_STARTED_AT="2020-01-01T00:00:00Z"
run_job "$WORK/o.out" CI_JOB_ID=1014 VALIDATE_PROJECTS="zlib apr"
unset CI CI_JOB_TIMEOUT CI_PIPELINE_ID GITLAB_CI GITLAB_USER_ID CI_JOB_STARTED_AT
check  "parent CI_* ignored: exit 0"          eq "$RC" 0
check  "parent CI_* ignored: 2 validated"     eq "$(nlines "$REPO_DIR/validated.txt")" 2
check  "deadline guard OFF (CI_JOB_TIMEOUT not forwarded)" has "$WORK/o.out" 'deadline guard: OFF'

echo "== p. GitLab-cancel tree: su + outer bash die TWO levels up, the script's parent lives -> watchdog fires =="
# Reproduce the Morello CI host's process tree: A (su) -> B (bash -l) -> C (bash -l, the script's parent) -> job.
# SIGKILL A and B, leave C alive. A ppid-only watchdog would never fire (C unchanged); the
# ancestor-chain watchdog must.
REPO_DIR="$(setup_workdir)"; STATE="$WORK/state-p"; mkdir -p "$STATE/containers" "$STATE/images"; LKP="$WORK/lock-p"
rm -f "$WORK/A.pid" "$WORK/B.pid" "$WORK/C.pid"
cat > "$WORK/wC.sh" <<EOF
echo \$\$ > "$WORK/C.pid"
cd "$REPO_DIR" || exit 1
env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_BLOCK_SLEEP=20 VALIDATE_LOCK_FILE="$LKP" VALIDATE_MIN_FREE_GB=0 VALIDATE_WATCHDOG_INTERVAL=1 CI_JOB_ID=1020 VALIDATE_TEST_TIMEOUT=1h VALIDATE_PROJECTS="slowt" FAKE_TEST_slowt=block bash scripts/ci/validate_port.sh > "$WORK/p.out" 2>&1
true
EOF
cat > "$WORK/wB.sh" <<EOF
echo \$\$ > "$WORK/B.pid"; bash "$WORK/wC.sh"; true
EOF
cat > "$WORK/wA.sh" <<EOF
echo \$\$ > "$WORK/A.pid"; bash "$WORK/wB.sh"; true
EOF
bash "$WORK/wA.sh" & topp=$!
for _ in $(seq 1 150); do { [ -f "$STATE/containers/cheri-validate-slowt-1020" ] && [ -f "$WORK/A.pid" ] && [ -f "$WORK/B.pid" ]; } && break; sleep 0.1; done
Apid="$(cat "$WORK/A.pid" 2>/dev/null || true)"; Bpid="$(cat "$WORK/B.pid" 2>/dev/null || true)"; Cpid="$(cat "$WORK/C.pid" 2>/dev/null || true)"
kill -KILL "$Apid" "$Bpid" 2>/dev/null                 # cancel: kill su + outer bash; LEAVE the script's parent (C) alive
okp=0
for _ in $(seq 1 150); do                              # bound ~15s
  if [ ! -f "$STATE/containers/cheri-validate-slowt-1020" ] && flock -n "$LKP" -c true 2>/dev/null; then okp=1; break; fi
  sleep 0.1
done
check  "watchdog cleaned up within ~15s"     eq "$okp" 1
check  "job images removed"                  no_images
check  "validated.txt empty"                 eq "$(nlines "$REPO_DIR/validated.txt")" 0
check  "watchdog logged the ancestor chain"  has "$WORK/p.out" 'watching ancestors'
check  "fired on an ANCESTOR (not the direct parent)" has "$WORK/p.out" 'watchdog: ancestor'
refute "did NOT fire via the direct-parent subset" has "$WORK/p.out" 'direct parent'
kill "$Cpid" "$topp" 2>/dev/null; wait "$topp" 2>/dev/null

echo "== p2. only the direct parent dies -> the ppid (subset) check fires =="
REPO_DIR="$(setup_workdir)"; STATE="$WORK/state-p2"; mkdir -p "$STATE/containers" "$STATE/images"; LKP2="$WORK/lock-p2"
( cd "$REPO_DIR" || exit; env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
    FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_BLOCK_SLEEP=20 \
    VALIDATE_LOCK_FILE="$LKP2" VALIDATE_MIN_FREE_GB=0 VALIDATE_WATCHDOG_INTERVAL=1 \
    CI_JOB_ID=1027 VALIDATE_TEST_TIMEOUT=1h VALIDATE_PROJECTS="slowt" FAKE_TEST_slowt=block \
    bash scripts/ci/validate_port.sh > "$WORK/p2.out" 2>&1 ; true ) &
wrapper2=$!
for _ in $(seq 1 150); do [ -f "$STATE/containers/cheri-validate-slowt-1027" ] && break; sleep 0.1; done
kill -KILL "$wrapper2" 2>/dev/null                     # the job's DIRECT parent dies
okp2=0
for _ in $(seq 1 150); do
  if [ ! -f "$STATE/containers/cheri-validate-slowt-1027" ] && flock -n "$LKP2" -c true 2>/dev/null; then okp2=1; break; fi
  sleep 0.1
done
check  "watchdog cleaned up within ~15s (direct parent)" eq "$okp2" 1
check  "fired via the direct-parent check"               has "$WORK/p2.out" 'direct parent'

echo "== q. TERM with a blocking docker run -> job exits in seconds, not after the block ends =="
REPO_DIR="$(setup_workdir)"; STATE="$WORK/state-q"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
    FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_BLOCK_SLEEP=20 \
    VALIDATE_LOCK_FILE="$WORK/lock-q" VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1021 VALIDATE_TEST_TIMEOUT=1h VALIDATE_PROJECTS="slowt" FAKE_TEST_slowt=block \
    bash scripts/ci/validate_port.sh ) > "$WORK/q.out" 2>&1 &
jobq=$!
for _ in $(seq 1 100); do [ -f "$STATE/containers/cheri-validate-slowt-1021" ] && break; sleep 0.1; done
tq=$SECONDS; kill -TERM "$jobq" 2>/dev/null; wait "$jobq" 2>/dev/null; rcq=$?; eq_dur=$(( SECONDS - tq ))
check  "job exited non-zero on TERM ($rcq)"              ne "$rcq" 0
check  "exited in <15s, not after the 20s block (${eq_dur}s)" test "$eq_dur" -lt 15
refute "blocking container removed by cleanup"          cont_match 'cheri-validate-slowt-*'

echo "== r. TERM-ignoring run: 137 at/after limit -> timeout; 137 before limit -> failed =="
run_job "$WORK/r1.out" CI_JOB_ID=1022 VALIDATE_PROJECTS="slowt" \
        FAKE_TEST_slowt=late137 FAKE_LATE_SLEEP=3 VALIDATE_TEST_TIMEOUT_slowt=2s
check  "late 137 (>= limit) -> test=timeout(2s)"  has "$REPO_DIR/results.txt" 'slowt build=ok test=timeout(2s)'
run_job "$WORK/r2.out" CI_JOB_ID=1023 VALIDATE_PROJECTS="slowt" \
        FAKE_TEST_slowt=oom137 VALIDATE_TEST_TIMEOUT_slowt=30s
check  "early 137 (< limit) -> test=failed"       has "$REPO_DIR/results.txt" 'slowt build=ok test=failed'

echo "== s. refusal with pre-existing foreign files -> both emptied, logs/ gone =="
REPO_DIR="$(setup_workdir)"
printf 'xxhash sha256:foreign\n' > "$REPO_DIR/validated.txt"
printf 'xxhash build=ok test=passed\n' > "$REPO_DIR/results.txt"
mkdir -p "$REPO_DIR/logs"; printf 'foreign log\n' > "$REPO_DIR/logs/foreign.log"
LKS="$WORK/lock-s"; ( exec 9>"$LKS"; flock 9; exec sleep 20 ) & holds=$!
sleep 0.5
STATE="$WORK/state-s"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" \
    VALIDATE_LOCK_FILE="$LKS" VALIDATE_LOCK_WAIT=2 VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1024 VALIDATE_PROJECTS="zlib" bash scripts/ci/validate_port.sh ) > "$WORK/s.out" 2>&1
rcs=$?; kill "$holds" 2>/dev/null; wait "$holds" 2>/dev/null
check  "refused (exit non-zero: $rcs)"      ne "$rcs" 0
check  "validated.txt emptied"              eq "$(nlines "$REPO_DIR/validated.txt")" 0
check  "results.txt emptied"                eq "$(nlines "$REPO_DIR/results.txt")" 0
check  "logs/ removed"                      no_dir "$REPO_DIR/logs"

echo "== t. flip: validated.meta gate (missing / wrong pipeline -> nothing; matching -> proceeds) =="
flip_run "$WORK/t1.out" NONE 42 "zlib sha256:x"
check  "meta missing -> nothing to flip"    has "$WORK/t1.out" 'nothing to flip'
flip_run "$WORK/t2.out" 99 42 "zlib sha256:x"
check  "wrong pipeline -> nothing to flip"  has "$WORK/t2.out" 'another pipeline'
flip_run "$WORK/t3.out" 42 42 "nosuchport sha256:x"
check  "matching pipeline proceeds past the meta gate" has "$WORK/t3.out" 'nosuchport'
refute "matching pipeline did NOT meta-reject"         has "$WORK/t3.out" 'another pipeline'

echo "== u. lock refusal with a DEAD recorded holder pid -> stale note printed =="
REPO_DIR="$(setup_workdir)"; LKU="$WORK/lock-u"
( exec 9>"$LKU"; flock 9; exec sleep 20 ) & holdu=$!; sleep 0.3
printf 'pid=999999 job=106496 pipeline=1 start=old\n' > "${LKU}.info"   # recorded holder is DEAD
STATE="$WORK/state-u"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" FAKE_DOCKER_STATE="$STATE" \
    VALIDATE_LOCK_FILE="$LKU" VALIDATE_LOCK_WAIT=2 VALIDATE_MIN_FREE_GB=0 \
    CI_JOB_ID=1025 VALIDATE_PROJECTS="zlib" bash scripts/ci/validate_port.sh ) > "$WORK/u.out" 2>&1
rcu=$?; kill "$holdu" 2>/dev/null; wait "$holdu" 2>/dev/null
check  "refused (exit non-zero: $rcu)"      ne "$rcu" 0
check  "prints STALE holder note"           has "$WORK/u.out" 'STALE'

echo "== v. normal run, nothing dies for several watchdog intervals -> no misfire, nothing left over =="
# FAKE_SLOW_SLEEP=6 with WATCHDOG_INTERVAL=1 => the watchdog polls ~6 times while no ancestor dies.
REPO_DIR="$(setup_workdir)"; STATE="$WORK/state-v"; mkdir -p "$STATE/containers" "$STATE/images"
( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
    FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" FAKE_SLOW_SLEEP=6 \
    VALIDATE_LOCK_FILE="$WORK/lock-v" VALIDATE_MIN_FREE_GB=0 VALIDATE_WATCHDOG_INTERVAL=1 \
    CI_JOB_ID=1026 VALIDATE_TEST_TIMEOUT=1h VALIDATE_PROJECTS="slowt" FAKE_TEST_slowt=slow \
    bash scripts/ci/validate_port.sh ) > "$WORK/v.out" 2>&1 &
jobv=$!
for _ in $(seq 1 100); do [ -f "$STATE/containers/cheri-validate-slowt-1026" ] && break; sleep 0.1; done
nchild=0; if has_children "$jobv"; then nchild=1; fi    # watchdog + test are children while running (via /proc)
wait "$jobv" 2>/dev/null; rcv=$?
check  "watchdog present (job had a child) during the run" eq "$nchild" 1
check  "normal run succeeded (no misfire): exit 0"         eq "$rcv" 0
check  "slowt validated"                                   has "$REPO_DIR/validated.txt" '^slowt '
refute "watchdog did NOT misfire over several intervals"   has "$WORK/v.out" 'was cancelled'
check  "no children of the job remain"                     no_children "$jobv"

# ---- per-port timeouts come from the port's project.yaml (T8c) -----------------------------
# Helper: run one port with a prepared project.yaml, no deadline unless CI_JOB_TIMEOUT is given.
run_port_yaml() {  # $1 out  $2 state-tag  $3 project.yaml-body  $4 port  $5.. extra env
  local out="$1" tag="$2" body="$3" port="$4"; shift 4
  REPO_DIR="$(setup_workdir)"; printf '%s' "$body" > "$REPO_DIR/projects/$port/project.yaml"
  STATE="$WORK/state-$tag"; mkdir -p "$STATE/containers" "$STATE/images"
  ( cd "$REPO_DIR" && exec env -i PATH="$FAKEBIN:$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
      FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_ROOT="$STATE/root" \
      VALIDATE_LOCK_FILE="$WORK/lock-$tag" VALIDATE_MIN_FREE_GB=0 \
      "$@" VALIDATE_PROJECTS="$port" bash scripts/ci/validate_port.sh ) > "$out" 2>&1
  RC=$?
}

echo "== w. per-port limit from project.yaml is used and reported =="
run_port_yaml "$WORK/w.out" w $'cross_compile: false\nbuild_timeout: 90m\ntest_timeout: 42m\n' zlib CI_JOB_ID=1030
check  "exit 0 ($RC)"                 eq "$RC" 0
check  "build limit from project.yaml" has "$WORK/w.out" 'zlib build: started (limit 90m, from project.yaml)'
check  "test limit from project.yaml"  has "$WORK/w.out" 'zlib test: started (limit 42m, from project.yaml)'

echo "== x. a per-run variable overrides project.yaml =="
run_port_yaml "$WORK/x.out" x $'cross_compile: false\ntest_timeout: 42m\n' zlib CI_JOB_ID=1031 VALIDATE_TEST_TIMEOUT_zlib=7s
check  "per-run var wins over project.yaml" has "$WORK/x.out" 'zlib test: started (limit 7s, from per-run variable VALIDATE_TEST_TIMEOUT_zlib)'

echo "== y. absent field -> default, reported =="
run_port_yaml "$WORK/y.out" y $'cross_compile: false\n' zlib CI_JOB_ID=1032
check  "exit 0 ($RC)"                 eq "$RC" 0
check  "build default reported"       has "$WORK/y.out" 'zlib build: started (limit 2h, from default)'
check  "test default reported"        has "$WORK/y.out" 'zlib test: started (limit 1h, from default)'

echo "== z. unparsable project.yaml timeout -> job fails naming the port =="
run_port_yaml "$WORK/z.out" z $'cross_compile: false\ntest_timeout: soon\n' zlib CI_JOB_ID=1033
check  "exit non-zero ($RC)"          ne "$RC" 0
check  "error names port + field"     has "$WORK/z.out" 'ERROR: zlib: test_timeout'

echo "== aa. the deadline guard uses the project.yaml limit =="
run_port_yaml "$WORK/aa.out" aa $'cross_compile: false\nbuild_timeout: 5h\ntest_timeout: 5h\n' zlib CI_JOB_ID=1034 CI_JOB_TIMEOUT=10000
check  "deadline skip FAILS ($RC)"    ne "$RC" 0
check  "deadline cites project.yaml limits" has "$WORK/aa.out" 'build 5h + test 5h'

echo
echo "==== self-test: PASS=$PASS FAIL=$FAIL ===="
[ "$FAIL" -eq 0 ]
