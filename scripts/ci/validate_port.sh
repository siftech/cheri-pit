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
# validate-port job logic (moved out of .gitlab-ci.yml so it is testable without a runner).
# Same results.txt/validated.txt formats, exit-5 rule, per-port timeouts and artifacts as the
# inline job, PLUS host isolation and cancel-safety on the shared Morello host:
#
#   * HOST LOCK   — an exclusive flock on a fixed host path held for the whole job; a second
#                   validation (or an orphaned, reparented job script still holding the fd) makes
#                   the next job wait then refuse.
#   * PREFLIGHT   — refuse on a stale cheri-validate-* container or a low free-space floor.
#   * PER-JOB IDS — image cheri-validate-<port>:job-<CI_JOB_ID> (id captured with --iidfile);
#                   container --name cheri-validate-<port>-<id> --label cheri-pit.job=<id>, run
#                   from the image id. results.txt digest= is that id.
#   * CANCEL      — a watchdog notices the job's parent dying (GitLab cancel reparents the script),
#                   kills this job's containers and signals the script; the long docker commands
#                   run in the background with `wait`, so the signal runs the abnormal-exit trap
#                   within seconds instead of after the test would have ended.
#   * CLEANUP     — a test timeout / non-zero run docker-kills and rm -f's that container; an
#                   EXIT/TERM/INT/HUP trap removes this job's containers + images, stops the
#                   watchdog, and empties validated.txt (+ validated.meta) on any abnormal exit.
#   * DEADLINE    — a port that cannot finish inside the job's remaining time (CI_JOB_TIMEOUT) is
#                   recorded not-run(deadline) and FAILS the job (it was not validated).
#   * INTEGRITY   — before exit, fail on any unasked or duplicated port.
#   * PUBLISH     — a refusal replaces results.txt/validated.txt with empty files and drops logs/,
#                   so it can never upload another process's files. The normal path writes
#                   validated.meta (CI_PIPELINE_ID/CI_JOB_ID); flip-ports checks it before flipping.
#
# Env knobs (defaults are production values; the test harness overrides them):
#   VALIDATE_LOCK_FILE  VALIDATE_LOCK_WAIT  VALIDATE_MIN_FREE_GB  VALIDATE_DEADLINE_MARGIN
#   VALIDATE_WATCHDOG_INTERVAL  plus VALIDATE_PROJECTS and VALIDATE_{BUILD,TEST}_TIMEOUT[_<key>].

set -euo pipefail

# ---- /proc helpers (NO procps — GitLab's lint image has no ps/pgrep) ------------------------
# starttime (field 22) and ppid (field 4) of a pid from /proc/<pid>/stat; comm (field 2) may
# contain spaces/parens, so strip up to the last ") " before splitting (fields 3.. remain; the
# original field 22 is then the 20th, field 4 the 2nd). awk (mawk) is present even in slim images.
proc_starttime() { awk '{s=$0; sub(/^.*\) /,"",s); split(s,a," "); print a[20]}' "/proc/$1/stat" 2>/dev/null; }
proc_ppid()      { awk '{s=$0; sub(/^.*\) /,"",s); split(s,a," "); print a[2]}'  "/proc/$1/stat" 2>/dev/null; }

# ---- configuration -------------------------------------------------------------------------
LOCK_FILE="${VALIDATE_LOCK_FILE:-/home/gitlab-runner/validate-port.lock}"
LOCK_INFO="${LOCK_FILE}.info"
LOCK_WAIT="${VALIDATE_LOCK_WAIT:-120}"
MIN_FREE_GB="${VALIDATE_MIN_FREE_GB:-10}"
DEADLINE_MARGIN="${VALIDATE_DEADLINE_MARGIN:-300}"
WATCHDOG_INTERVAL="${VALIDATE_WATCHDOG_INTERVAL:-5}"
JOB_ID="${CI_JOB_ID:-local-$$}"
VALIDATED="validated.txt"
RESULTS="results.txt"
META="validated.meta"
OWN_RESULTS=0
# Set to 1 at exactly one place — after the port loop AND a passing integrity check — to mark the
# job's single normal end. The EXIT trap keeps validated.txt/.meta only when this is 1.
NORMAL_PATH=0
JOB_START="$(date +%s)"
MAIN_PID="$$"
ORIG_PPID="$(proc_ppid "$$")"
WATCHDOG_PID=""
CUR_CHILD=""

say() { printf '%s\n' "$*"; }

# ---- cleanup + traps -----------------------------------------------------------------------
# Remove every container this job labelled and every image it built. Safe to call repeatedly and
# when docker is unavailable (best-effort; never fails the trap).
cleanup_job_resources() {
  local cids imgs
  cids="$(docker ps -aq --filter "label=cheri-pit.job=${JOB_ID}" 2>/dev/null || true)"
  if [ -n "$cids" ]; then
    # shellcheck disable=SC2086  # cids is a newline/space list of ids, must word-split
    docker kill $cids >/dev/null 2>&1 || true
    # shellcheck disable=SC2086
    docker rm -f $cids >/dev/null 2>&1 || true
  fi
  imgs="$(docker images -q "cheri-validate-*:job-${JOB_ID}" 2>/dev/null | sort -u || true)"
  if [ -n "$imgs" ]; then
    # shellcheck disable=SC2086
    docker rmi -f $imgs >/dev/null 2>&1 || true
  fi
}

# A refusal (lock/stale/disk) must publish NOTHING that isn't ours: GitLab uploads the build dir,
# which may hold an orphan's files. Replace the result files with empty ones and drop logs/.
refuse_clean() {
  : > "$RESULTS" 2>/dev/null || true
  : > "$VALIDATED" 2>/dev/null || true
  rm -f "$META" 2>/dev/null || true
  rm -rf logs 2>/dev/null || true
}

on_exit() {
  # Stop the watchdog and any in-flight docker child first, so nothing outlives the job.
  if [ -n "${WATCHDOG_PID:-}" ]; then kill "$WATCHDOG_PID" 2>/dev/null || true; fi
  if [ -n "${CUR_CHILD:-}" ]; then kill "$CUR_CHILD" 2>/dev/null || true; fi
  cleanup_job_resources
  # validated.txt is flip's input. Keep it (and its meta) ONLY when the job reached its normal end
  # (port loop finished AND integrity passed: NORMAL_PATH=1). On that path a non-zero exit just
  # means some ports failed/timed-out/were deadline-skipped, and the PASSING ports' lines still
  # flip. Every ABNORMAL exit empties it — refusals, integrity failure, a trapped signal/cancel,
  # or any unexpected error. (The EXIT trap does not change the script's exit status.)
  if [ "$OWN_RESULTS" = "1" ] && [ "$NORMAL_PATH" != "1" ]; then
    : > "$VALIDATED" 2>/dev/null || true
    rm -f "$META" 2>/dev/null || true
  fi
}
trap on_exit EXIT
# Turn a delivered signal into a normal non-zero exit so the EXIT trap (cleanup + empty) runs.
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP

# CANCEL WATCHDOG. GitLab cancel does NOT signal the job script; on the real runner it kills
# processes TWO levels above the script (su + the outer bash -l) and leaves the script's own
# parent alive (observed on the Morello CI host: job 106556). So watching only the direct parent never
# fires. The watchdog records every ancestor from the script's parent up to (not including) PID 1
# as pid:starttime, and fires if ANY is gone or its starttime changed (PID reuse). It also keeps
# the direct-ppid check (a subset). Everything here reads /proc + bash builtins + awk — NO procps,
# so it runs in the lint image too. On firing it behaves exactly as before: kill this job's
# containers, signal the script, exit.
ANCESTORS=()
ANCESTORS_HUMAN=""
build_ancestor_chain() {
  ANCESTORS=()
  ANCESTORS_HUMAN=""
  local pid="$ORIG_PPID" guard=0 st comm
  while [ -n "$pid" ] && [ "$pid" != "1" ] && [ "$pid" != "0" ] && [ "$guard" -lt 64 ]; do
    st="$(proc_starttime "$pid")"
    [ -n "$st" ] || break
    ANCESTORS+=("${pid}:${st}")
    comm="$(cat "/proc/$pid/comm" 2>/dev/null || echo '?')"
    ANCESTORS_HUMAN="${ANCESTORS_HUMAN}${ANCESTORS_HUMAN:+ }${pid}:${comm}"
    pid="$(proc_ppid "$pid")"
    guard=$(( guard + 1 ))
  done
}

start_watchdog() {
  # Announce on/OFF exactly once (like the deadline guard); never refuse the job for this.
  if [ ! -r "/proc/$$/stat" ] || [ -z "$ORIG_PPID" ]; then
    say "validate-port: watchdog: OFF — cannot read /proc (parent pid unavailable); a GitLab cancel will not be caught."
    return 0
  fi
  build_ancestor_chain
  if [ "${#ANCESTORS[@]}" -eq 0 ]; then
    say "validate-port: watchdog: OFF — no ancestors below PID 1 to watch."
    return 0
  fi
  say "validate-port: watchdog: on, watching ancestors: ${ANCESTORS_HUMAN}"
  {
    set +e
    exec 9>&-                               # drop the lock fd: the watchdog must NOT hold the lock
    while sleep "$WATCHDOG_INTERVAL"; do
      kill -0 "$MAIN_PID" 2>/dev/null || exit 0                 # job already gone
      fire=""
      cur="$(proc_ppid "$MAIN_PID")"                            # /proc, not procps
      [ -n "$cur" ] || exit 0
      if [ "$cur" != "$ORIG_PPID" ]; then                      # direct parent changed (subset case)
        fire="direct parent ${ORIG_PPID} -> ${cur}"
      else
        for entry in "${ANCESTORS[@]}"; do                     # any higher ancestor gone/reused?
          apid="${entry%%:*}"; ast="${entry#*:}"
          cst="$(proc_starttime "$apid")"
          if [ -z "$cst" ] || [ "$cst" != "$ast" ]; then
            fire="ancestor ${apid} gone or reused (starttime ${ast} -> ${cst:-<gone>})"
            break
          fi
        done
      fi
      if [ -n "$fire" ]; then
        say "validate-port: watchdog: ${fire} — the job was cancelled: killing containers and signalling the script." >&2
        cleanup_job_resources
        kill -TERM "$MAIN_PID" 2>/dev/null || true
        exit 0
      fi
    done
  } &
  WATCHDOG_PID=$!
}

# ---- helpers -------------------------------------------------------------------------------
dump_tail() {
  say "----- last 60 lines of $1 -----"
  tail -n 60 "$1" 2>/dev/null || true
  say "----- end $1 -----"
}

# Convert a GitLab-style duration (2h / 30m / 90s / 1d / bare-seconds) to seconds.
to_seconds() {
  local v="$1"
  case "$v" in
    *d) printf '%s' "$(( ${v%d} * 86400 ))" ;;
    *h) printf '%s' "$(( ${v%h} * 3600 ))" ;;
    *m) printf '%s' "$(( ${v%m} * 60 ))" ;;
    *s) printf '%s' "$(( ${v%s} ))" ;;
    *)  printf '%s' "$(( v ))" ;;
  esac
}

# Read an optional per-port duration field (build_timeout / test_timeout) from a port's
# project.yaml. Prints the value if present and well-formed; prints nothing if the field is absent.
# Exits 2 (the caller fails the job, naming the port) if the file cannot be parsed or the value is
# not a <int>[s|m|h|d] duration that to_seconds() understands. python3 + PyYAML are already a hard
# dependency of this script (cross_compile is read the same way in the per-port loop below).
port_timeout_field() {
  python3 - "$1" "$2" <<'PY'
import re, sys, yaml
port, field = sys.argv[1], sys.argv[2]
path = "projects/%s/project.yaml" % port
try:
    with open(path) as fh:
        doc = yaml.safe_load(fh) or {}
except Exception as e:                      # missing file, bad YAML, ...
    sys.stderr.write("cannot read %s: %s" % (path, e))
    sys.exit(2)
v = doc.get(field)
if v is None:
    sys.exit(0)                             # field absent -> caller uses the default
v = str(v)
if not re.fullmatch(r"[0-9]+[smhd]?", v):
    sys.stderr.write("%s=%r in %s is not a <int>[s|m|h|d] duration (e.g. 45m, 2h)" % (field, v, path))
    sys.exit(2)
sys.stdout.write(v)
PY
}

# Resolve one port's build/test time limit and record its source in RL_LIMIT / RL_SRC.
# Order: (a) a per-run variable VALIDATE_<KIND>_TIMEOUT_<key> (kept for one-off experiments);
#        (b) the port's project.yaml <kind>_timeout; (c) VALIDATE_<KIND>_TIMEOUT; else the default.
# A present-but-unparsable project.yaml value FAILS the job, naming the port.
RL_LIMIT=""; RL_SRC=""
resolve_limit() {
  local port="$1" kind="$2" default="$3"          # kind = build | test
  local KIND; KIND="$(printf '%s' "$kind" | tr '[:lower:]' '[:upper:]')"
  local key="${port//[^A-Za-z0-9_]/_}"
  local runvar="VALIDATE_${KIND}_TIMEOUT_${key}"
  local envvar="VALIDATE_${KIND}_TIMEOUT"
  if [ -n "${!runvar:-}" ]; then
    RL_LIMIT="${!runvar}"; RL_SRC="per-run variable ${runvar}"; return 0
  fi
  local out rc
  if out="$(port_timeout_field "$port" "${kind}_timeout" 2>&1)"; then rc=0; else rc=$?; fi
  if [ "$rc" -ne 0 ]; then
    say "::: ERROR: $port: $out" >&2
    exit 1
  fi
  if [ -n "$out" ]; then
    RL_LIMIT="$out"; RL_SRC="project.yaml"; return 0
  fi
  if [ -n "${!envvar:-}" ]; then
    RL_LIMIT="${!envvar}"; RL_SRC="${envvar}"; return 0
  fi
  RL_LIMIT="$default"; RL_SRC="default"
}

# Fail the job if results/validated name a port not asked for, or name any port twice.
check_integrity() {
  local f port line bad=0
  local -A allowed=()
  local -A seen=()
  local p
  for p in "${PROJECTS[@]}"; do allowed["$p"]=1; done
  for f in "$RESULTS" "$VALIDATED"; do
    [ -f "$f" ] || continue
    seen=()
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      port="${line%% *}"
      if [ -z "${allowed[$port]:-}" ]; then
        say "INTEGRITY: $f names a port not in this job's list: $line"
        bad=1
      fi
      seen["$port"]=$(( ${seen["$port"]:-0} + 1 ))
    done < "$f"
    for port in "${!seen[@]}"; do
      if [ "${seen[$port]}" -gt 1 ]; then
        say "INTEGRITY: $f names '$port' ${seen[$port]} times:"
        grep -nE "^${port}( |\$)" "$f" | sed 's/^/    /' || true
        bad=1
      fi
    done
  done
  return "$bad"
}

# ---- 1. HOST LOCK --------------------------------------------------------------------------
mkdir -p "$(dirname "$LOCK_FILE")"
exec 9>"$LOCK_FILE"
if ! flock -w "$LOCK_WAIT" 9; then
  say "validate-port: another validation holds ${LOCK_FILE} after ${LOCK_WAIT}s — refusing, nothing validated." >&2
  say "----- lock holder -----" >&2
  if [ -f "$LOCK_INFO" ]; then
    cat "$LOCK_INFO" >&2 || true
    hpid="$(sed -n 's/^pid=\([0-9][0-9]*\).*/\1/p' "$LOCK_INFO" 2>/dev/null || true)"
    if [ -n "$hpid" ] && ! kill -0 "$hpid" 2>/dev/null; then
      say "NOTE: recorded holder pid=${hpid} is NOT alive — this info is STALE; the lock is held by another process that did not update ${LOCK_INFO}." >&2
    fi
  else
    say "(no holder info file)" >&2
  fi
  if command -v fuser >/dev/null 2>&1; then
    say "actual lock holder pid(s) (fuser ${LOCK_FILE}):" >&2
    # fuser prints the PID list to stdout with NO trailing newline (its newline rode on the
    # stderr summary, which we discard), so route it through say() to terminate the line — else
    # the "-----" separator below runs onto the PID list (" 123 456-----------------------").
    fpids="$(fuser "$LOCK_FILE" 2>/dev/null || true)"
    if [ -n "$fpids" ]; then say "$fpids" >&2; fi
  elif command -v lsof >/dev/null 2>&1; then
    say "actual lock holder pid(s) (lsof -t ${LOCK_FILE}):" >&2; lsof -t "$LOCK_FILE" >&2 2>/dev/null || true
  else
    say "(fuser/lsof unavailable — cannot identify the real lock holder without root)" >&2
  fi
  say "-----------------------" >&2
  refuse_clean           # publish nothing that isn't ours (F3)
  exit 75
fi
printf 'pid=%s job=%s pipeline=%s start=%s\n' \
  "$$" "${CI_JOB_ID:-?}" "${CI_PIPELINE_ID:-?}" "$(date -u +%FT%TZ)" > "$LOCK_INFO"
say "validate-port: host lock held (${LOCK_FILE}) by job ${JOB_ID}."

# We now own the result files; create them empty so an early exit still uploads OUR (empty) files.
: > "$VALIDATED"
: > "$RESULTS"
OWN_RESULTS=1
mkdir -p logs
start_watchdog         # from here a GitLab cancel (parent death) is caught within WATCHDOG_INTERVAL

# ---- 2. STALE-STATE PREFLIGHT --------------------------------------------------------------
stale="$(docker ps -a --filter 'name=cheri-validate-' \
          --format '{{.ID}} {{.Names}} {{.Label "cheri-pit.job"}} {{.Status}}' 2>/dev/null \
          | awk -v job="$JOB_ID" '$3 != job' || true)"
if [ -n "$stale" ]; then
  say "validate-port: stale cheri-validate-* container(s) present — refusing (remove them by hand):" >&2
  say "$stale" | sed 's/^/    /' >&2
  refuse_clean
  exit 76
fi

docker_root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /)"
floor_kb=$(( MIN_FREE_GB * 1024 * 1024 ))
for dir in "$docker_root" "$PWD"; do
  avail_kb="$(df -Pk "$dir" 2>/dev/null | awk 'NR==2 {print $4}')"
  if [ -n "${avail_kb:-}" ] && [ "$avail_kb" -lt "$floor_kb" ]; then
    say "validate-port: only $(( avail_kb / 1024 )) MB free on ${dir} (floor ${MIN_FREE_GB} GB) — refusing." >&2
    refuse_clean
    exit 77
  fi
done

# ---- select the port set (unchanged: exit-5 rule preserved) --------------------------------
projlist=""
rc=0
projlist="$(scripts/ci/changed_projects.sh)" || rc=$?
if [ "$rc" -ne 0 ]; then
  say "validate-port: changed_projects.sh exited $rc — see the message above; nothing validated." >&2
  exit "$rc"
fi
mapfile -t PROJECTS < <(printf '%s\n' "$projlist" | sed '/^$/d')

if [ "${#PROJECTS[@]}" -eq 0 ]; then
  say "validate-port: no changed ports to validate — built nothing, recorded nothing."
  exit 0
fi
say "validate-port: validating ${PROJECTS[*]}"

if [ -n "${CI_JOB_TIMEOUT:-}" ]; then
  say "deadline guard: on, CI_JOB_TIMEOUT=${CI_JOB_TIMEOUT}s, margin=${DEADLINE_MARGIN}s"
else
  say "deadline guard: OFF — CI_JOB_TIMEOUT not set"
fi

# ---- base image build (backgrounded + wait so a cancel interrupts promptly) ----------------
say "::: base-image build: started"
bi_start=$SECONDS
bi_rc=0
docker build --network=host -t cheri-linux:latest -f infra/base/Dockerfile . > logs/base-image.log 2>&1 9>&- & CUR_CHILD=$!
if wait "$CUR_CHILD"; then bi_rc=0; else bi_rc=$?; fi
CUR_CHILD=""
bi_dur=$(( SECONDS - bi_start ))
if [ "$bi_rc" -ne 0 ]; then
  say "::: base-image build: failed (exit $bi_rc) (${bi_dur}s)"
  dump_tail logs/base-image.log
  exit "$bi_rc"
fi
say "::: base-image build: ok (${bi_dur}s)"

# ---- per-port build + test -----------------------------------------------------------------
fail=0
for p in "${PROJECTS[@]}"; do
  say "::: validate $p :::"
  cname="cheri-validate-${p}-${JOB_ID}"
  itag="cheri-validate-${p}:job-${JOB_ID}"
  iidfile="logs/${p}.iid"
  rm -f "$iidfile"

  # Per-port limits come from the PORT (project.yaml), not CI config. See resolve_limit.
  resolve_limit "$p" build 2h; build_limit="$RL_LIMIT"; build_src="$RL_SRC"
  resolve_limit "$p" test  1h; test_limit="$RL_LIMIT";  test_src="$RL_SRC"

  # DEADLINE GUARD: never start a port that cannot finish inside the job's remaining time.
  if [ -n "${CI_JOB_TIMEOUT:-}" ]; then
    remaining=$(( CI_JOB_TIMEOUT - ( $(date +%s) - JOB_START ) ))
    need=$(( $(to_seconds "$build_limit") + $(to_seconds "$test_limit") + DEADLINE_MARGIN ))
    if [ "$remaining" -lt "$need" ]; then
      say "::: $p: not-run(deadline) — ${remaining}s left < ${need}s needed (build ${build_limit} + test ${test_limit} + ${DEADLINE_MARGIN}s)"
      say "$p not-run(deadline)" | tee -a "$RESULTS"
      # A skipped port was NOT validated, so the job must not look green: fail it like a failed
      # port. NORMAL_PATH is still set after the loop, so passing ports' validated lines are kept.
      fail=1
      continue
    fi
  fi

  # --- build (backgrounded + wait); capture the built image id with --iidfile ---
  say "::: $p build: started (limit $build_limit, from $build_src)"
  b_start=$SECONDS
  b_rc=0
  timeout -k 30s "$build_limit" docker build \
        --build-arg CHERI_LINUX_IMAGE=cheri-linux:latest \
        --network=host \
        --iidfile "$iidfile" \
        -t "$itag" "projects/$p/" > "logs/$p-build.log" 2>&1 9>&- & CUR_CHILD=$!
  if wait "$CUR_CHILD"; then b_rc=0; else b_rc=$?; fi
  CUR_CHILD=""
  b_dur=$(( SECONDS - b_start ))
  if [ "$b_rc" -ne 0 ]; then
    # A build timeout is still a build failure (no container to clean up); keep results.txt's
    # build=failed unchanged — only the job-log line distinguishes the timeout.
    if [ "$b_rc" -eq 124 ] || [ "$b_rc" -eq 137 ]; then
      say "::: $p build: TIMED OUT after $build_limit (${b_dur}s, rc=$b_rc)"
    else
      say "::: $p build: failed (exit $b_rc) (${b_dur}s)"
    fi
    dump_tail "logs/$p-build.log"
    say "$p build=failed" | tee -a "$RESULTS"
    fail=1
    continue
  fi
  image_id="$(cat "$iidfile" 2>/dev/null || true)"
  if [ -z "$image_id" ]; then
    say "::: $p build: ok but no image id (iidfile empty) — recording build=failed (${b_dur}s)"
    say "$p build=failed" | tee -a "$RESULTS"
    fail=1
    continue
  fi
  say "::: $p build: ok (${b_dur}s) image=$image_id"

  cross="$(python3 -c "import yaml;print(yaml.safe_load(open('projects/$p/project.yaml'))['cross_compile'])")"

  if [ "$cross" = "True" ]; then
    say "::: $p test: skipped (built-untested: cross_compile)"
    say "$p build=ok test=built-untested reason=cross_compile digest=$image_id" | tee -a "$RESULTS"
  elif [ ! -f "projects/$p/test.sh" ]; then
    say "::: $p test: skipped (built-untested: no-test.sh)"
    say "$p build=ok test=built-untested reason=no-test.sh digest=$image_id" | tee -a "$RESULTS"
  else
    # --- test: named + labelled container, run from the image id; backgrounded + wait ---
    say "::: $p test: started (limit $test_limit, from $test_src)"
    t_start=$SECONDS
    t_rc=0
    timeout -k 30s "$test_limit" docker run --rm \
          --name "$cname" --label "cheri-pit.job=${JOB_ID}" --network=host \
          "$image_id" bash /tmp/test.sh > "logs/$p-test.log" 2>&1 9>&- & CUR_CHILD=$!
    if wait "$CUR_CHILD"; then t_rc=0; else t_rc=$?; fi
    CUR_CHILD=""
    t_dur=$(( SECONDS - t_start ))
    if [ "$t_rc" -eq 0 ]; then
      say "::: $p test: ok (${t_dur}s)"
      say "$p build=ok test=passed digest=$image_id" | tee -a "$RESULTS"
      say "$p $image_id" >> "$VALIDATED"
    else
      # timeout kills the docker CLI, NOT the container, and a test that ignores TERM is KILLed
      # by `timeout -k` (exit 137, observed F2). Kill+remove the named container now.
      docker kill "$cname" >/dev/null 2>&1 || true
      docker rm -f "$cname" >/dev/null 2>&1 || true
      # A run that hit the limit (124 = TERM at limit, or 137 = KILL at limit+grace) is a timeout;
      # 137 BEFORE the limit (e.g. an OOM kill) stays a plain failure.
      limit_s="$(to_seconds "$test_limit")"
      if { [ "$t_rc" -eq 124 ] || [ "$t_rc" -eq 137 ]; } && [ "$t_dur" -ge "$limit_s" ]; then
        say "::: $p test: TIMED OUT after $test_limit (${t_dur}s, rc=$t_rc) — container killed"
        say "$p build=ok test=timeout($test_limit) digest=$image_id" | tee -a "$RESULTS"
      else
        say "::: $p test: failed (exit $t_rc) (${t_dur}s) — container removed"
        say "$p build=ok test=failed digest=$image_id" | tee -a "$RESULTS"
      fi
      dump_tail "logs/$p-test.log"
      fail=1
    fi
  fi

  docker rmi -f "$itag" >/dev/null 2>&1 || true
done

# ---- RESULTS INTEGRITY (before artifacts) --------------------------------------------------
if check_integrity; then
  NORMAL_PATH=1
  # Stamp the validations with this job's pipeline so flip-ports consumes only ITS OWN artifact.
  printf 'CI_PIPELINE_ID=%s\nCI_JOB_ID=%s\n' "${CI_PIPELINE_ID:-}" "${CI_JOB_ID:-}" > "$META"
else
  say "validate-port: results integrity check FAILED (see lines above) — publishing no validations."
  fail=1
fi

say "=== per-project results ==="
cat "$RESULTS"
say "=== validated (build+test passed) ==="
cat "$VALIDATED"
exit "$fail"
