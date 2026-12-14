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

# flip-ports CI job (runs on main AFTER merge, on the morello runner). Reads validate-port's
# validated.txt artifact (one `<port> <image-id>` line per port that built AND passed its tests
# on main), records the passing validation into each port's project.yaml (wip->ported), and
# pushes that single flip commit back to main. This is what finally records "ported" for a port
# whose code, as merged, built and tested on Morello hardware.
#
# Kept out of .gitlab-ci.yml so it can be tested off-server (see §3.5 in the task; drive it with
# FLIP_PUSH_URL pointed at a throwaway bare repo and a hand-written validated.txt).
#
# SECURITY: never `set -x`; never echo $CHERI_PIT_FLIP_TOKEN or a URL built from it. The token
# lives only in a named remote's config (removed on exit) and in the push transport; configure
# CHERI_PIT_FLIP_TOKEN as a MASKED CI variable so GitLab also redacts it from the job log.
#
# Env it reads:
#   VALIDATED_FILE         path to validated.txt (default: ./validated.txt)
#   CI_COMMIT_SHA          the commit this main pipeline ran on (the flip's parent / race anchor)
#   CI_DEFAULT_BRANCH      default branch name (default: main)
#   CI_PIPELINE_ID         provenance in the commit message
#   CI_JOB_ID              provenance recorded as validation.runner (gitlab-ci:job/<id>)
#   CHERI_PIT_FLIP_TOKEN   project access token with write_repository (the push credential)
#   CI_SERVER_HOST, CI_PROJECT_PATH   used to build the push URL when no FLIP_PUSH_URL override
#   FLIP_PUSH_URL          TEST override: a push URL/path (e.g. a bare repo) that needs no token
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
export PYTHONDONTWRITEBYTECODE=1   # never leave .pyc behind to be committed

VALIDATED="${VALIDATED_FILE:-validated.txt}"
DEFAULT_BRANCH="${CI_DEFAULT_BRANCH:-main}"
SUMMARY="flip-summary.txt"
PATCH="flip-commit.patch"
: > "$PATCH"          # always exists so `artifacts:` never warns

say() { echo "$@" | tee -a "$SUMMARY"; }
: > "$SUMMARY"

REMOTE="flip-origin"
cleanup() { git remote remove "$REMOTE" >/dev/null 2>&1 || true; }   # drop the token-bearing remote
trap cleanup EXIT

# --- preflight: record_validation.py and validate_projects.py both import yaml + jsonschema.
# Fail early and clearly if the runner host lacks either (nothing has changed yet). ------------
if ! python3 -c 'import yaml, jsonschema' >/dev/null 2>&1; then
    missing="$(python3 - <<'PY'
miss = []
for m in ("yaml", "jsonschema"):
    try:
        __import__(m)
    except Exception:
        miss.append(m)
print(" ".join(miss))
PY
)"
    say "flip-ports: ERROR — missing required Python module(s): ${missing:-yaml jsonschema}."
    say "flip-ports: install python3-yaml and python3-jsonschema on the morello runner host."
    exit 1
fi

# --- 0. needs: validated.txt (validate-port may not have run; optional artifact) -------------
if [ ! -f "$VALIDATED" ]; then
    say "flip-ports: no $VALIDATED (validate-port did not run, or produced no artifact) — nothing to flip."
    exit 0
fi
mapfile -t LINES < <(grep -vE '^[[:space:]]*$' "$VALIDATED" || true)
if [ "${#LINES[@]}" -eq 0 ]; then
    say "flip-ports: $VALIDATED is empty — nothing to flip."
    exit 0
fi

# --- 0b. pipeline-scoped provenance. validate-port writes validated.meta (CI_PIPELINE_ID/
# CI_JOB_ID) ONLY on its normal path; a refused/cancelled/failed job leaves none. Flip only ITS
# OWN pipeline's validations, so a refused validate-port that uploaded another process's
# validated.txt (observed F3) cannot be flipped. The meta travels in validate-port's artifact. ---
META="${VALIDATED_META_FILE:-validated.meta}"
if [ ! -f "$META" ]; then
    say "flip-ports: no $META beside $VALIDATED — validate-port did not finish its normal path (refused/cancelled/failed); nothing to flip."
    exit 0
fi
meta_pipeline="$(sed -n 's/^CI_PIPELINE_ID=//p' "$META" 2>/dev/null | head -1 || true)"
if [ "${meta_pipeline:-}" != "${CI_PIPELINE_ID:-}" ]; then
    say "flip-ports: $META pipeline '${meta_pipeline:-<none>}' != this pipeline '${CI_PIPELINE_ID:-<none>}' — artifact is from another pipeline; nothing to flip."
    exit 0
fi

# --- a. record a passing validation for each validated port ----------------------------------
# --runner provenance: an opaque job id, not a URL — project.yaml is published, the CI host is not.
RUNNER="gitlab-ci:job/${CI_JOB_ID:-local}"
for line in "${LINES[@]}"; do
    port="$(awk '{print $1}' <<< "$line")"
    digest="$(awk '{print $2}' <<< "$line")"   # validated.txt carries the PORT image id (see the finding in the report)
    [ -n "$port" ] || continue
    if [ ! -f "projects/$port/project.yaml" ]; then
        say "flip-ports: $port — projects/$port/project.yaml missing, skipping."
        continue
    fi
    # "already ported": record_validation.py re-writes the validation block (fresh validated_at)
    # on every run, so re-recording an already-validated port churns the file and would push a
    # meaningless flip. Skip a port that is already `ported` with verdict success AND a recipe_hash
    # that still matches; re-record otherwise (wip, or ported with a stale/missing hash). The
    # check exits 0 = already recorded, 1 = not recorded, and 2 = it CRASHED — a crash must fail
    # the job, never be mistaken for "not recorded" (which would wrongly re-flip).
    chk_rc=0
    PYTHONPATH="$ROOT/scripts/ci" python3 - "$port" <<'PY' || chk_rc=$?
import sys, yaml
from validate_port import PROJECTS, compute_recipe_hash
try:
    name = sys.argv[1]
    entry = PROJECTS / name
    doc = yaml.safe_load((entry / "project.yaml").read_text()) or {}
    v = doc.get("validation")
    already = (doc.get("status") == "ported" and isinstance(v, dict)
               and v.get("verdict") == "success"
               and v.get("recipe_hash") == compute_recipe_hash(entry))
except Exception as e:
    print(f"already-ported check crashed: {e}", file=sys.stderr)
    sys.exit(2)
sys.exit(0 if already else 1)   # 0 = already recorded; 1 = not recorded
PY
    if [ "$chk_rc" -eq 0 ]; then
        say "flip-ports: $port — already ported with a matching validation record, skipping."
        continue
    elif [ "$chk_rc" -ne 1 ]; then
        say "flip-ports: ERROR — the already-ported check for $port failed (exit $chk_rc); aborting the flip."
        exit 1
    fi
    # chk_rc == 1: not yet recorded -> record it.
    say "flip-ports: recording validation for $port"
    python3 scripts/ci/record_validation.py "$port" --base-digest "$digest" --runner "$RUNNER"
done

# --- b. the result must pass the corpus gate (incl. "ported => validated") -------------------
say "flip-ports: running validate_projects.py over the flipped corpus"
python3 scripts/ci/validate_projects.py

# --- c. nothing actually changed? then there is nothing to flip ------------------------------
if git diff --quiet -- 'projects/*/project.yaml'; then
    say "flip-ports: no project.yaml changed — nothing to flip."
    exit 0
fi
CHANGED_PORTS="$(git diff --name-only -- 'projects/*/project.yaml' \
    | sed -nE 's#^projects/([^/]+)/project\.yaml$#\1#p' | sort -u | tr '\n' ' ')"
say "flip-ports: flipping: $CHANGED_PORTS"

# --- resolve the push destination (and fail loudly if we have no credential) -----------------
if [ -n "${FLIP_PUSH_URL:-}" ]; then
    PUSH_URL="$FLIP_PUSH_URL"                       # test override — no token needed
elif [ -n "${CHERI_PIT_FLIP_TOKEN:-}" ]; then
    : "${CI_SERVER_HOST:?flip-ports: CI_SERVER_HOST unset}"
    : "${CI_PROJECT_PATH:?flip-ports: CI_PROJECT_PATH unset}"
    PUSH_URL="https://cheri-pit-ci:${CHERI_PIT_FLIP_TOKEN}@${CI_SERVER_HOST}/${CI_PROJECT_PATH}.git"
else
    say "flip-ports: ERROR — neither FLIP_PUSH_URL nor CHERI_PIT_FLIP_TOKEN is set; cannot push the flip."
    exit 1
fi
git remote remove "$REMOTE" >/dev/null 2>&1 || true
git remote add "$REMOTE" "$PUSH_URL"               # URL may carry the token; never echo it

# --- d. RACE GUARD: require that main has NOT moved since this pipeline's commit --------------
ANCHOR="${CI_COMMIT_SHA:-$(git rev-parse HEAD)}"
if ! git fetch --quiet "$REMOTE" "$DEFAULT_BRANCH"; then
    say "flip-ports: ERROR — could not fetch $DEFAULT_BRANCH for the race guard."
    exit 1
fi
REMOTE_MAIN="$(git rev-parse FETCH_HEAD)"
if [ "$REMOTE_MAIN" != "$ANCHOR" ]; then
    say "flip-ports: $DEFAULT_BRANCH moved (remote=$REMOTE_MAIN, this pipeline=$ANCHOR) — refusing to push."
    say "flip-ports: nothing pushed. To record these ports, start a pipeline by hand on $DEFAULT_BRANCH with VALIDATE_PROJECTS=\"$CHANGED_PORTS\"."
    exit 1   # loud on purpose: a newer main pipeline only re-validates ports whose recipes changed
fi

# --- e. commit as the CI identity, with a Signed-off-by for it -------------------------------
git add -- projects/*/project.yaml
git -c user.name="cheri-pit-ci" -c user.email="noreply@sift.net" \
    commit -s \
    -m "ci(flip): record validated ports as ported:${CHANGED_PORTS:+ }$CHANGED_PORTS" \
    -m "Built and tested on main by pipeline ${CI_PIPELINE_ID:-<unknown>} (source commit ${ANCHOR})." \
    -m "Pushed by the flip-ports job; status-only, so validate-port does not re-run (recipe_changed.py)."

# artifacts: the flip commit, for a human to inspect.
git show --stat HEAD | tee -a "$SUMMARY" >/dev/null
git show HEAD > "$PATCH"

# --- f. push the flip commit to main (fast-forward; the race guard proved it ff's) -----------
# g. deliberately NO `[skip ci]`: the flip commit's own main pipeline runs lint, which re-checks
#    "ported => validated"; §3.2 keeps validate-port from re-selecting the status-only change.
if ! git push "$REMOTE" "HEAD:${DEFAULT_BRANCH}"; then
    say "flip-ports: ERROR — push to $DEFAULT_BRANCH failed."
    exit 1
fi
say "flip-ports: pushed flip commit $(git rev-parse --short HEAD) to $DEFAULT_BRANCH."
exit 0
