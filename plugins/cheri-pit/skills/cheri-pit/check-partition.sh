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
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#

# check-partition.sh — the partition invariant, asserted before a parallel fan-out:
#   complete  — the union of partitions[].files equals the error-file set of errors-by-file.json
#   disjoint  — no file is in two partitions (disjoint files are what keep patches conflict-free)
#   ids       — partition ids are exactly 0..P-1, the order fan-out.sh and apply-partitions.sh use
#   count     — recommended_parallelism equals the number of partitions
#
# Usage: check-partition.sh <errors-by-file.json> <triage-partition.json>
# Prints PARTITION_OK or PARTITION_BAD with each check's result.
# Exit: 0 = OK, 1 = BAD, 2 = usage/unreadable input.

set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: check-partition.sh <errors-by-file.json> <triage-partition.json>" >&2
    exit 2
fi

exec python3 - "$1" "$2" <<'PY'
import json, sys
try:
    inv = json.load(open(sys.argv[1]))
    par = json.load(open(sys.argv[2]))
except Exception as e:
    print("ERROR: cannot read inputs: %s" % e, file=sys.stderr)
    sys.exit(2)
allf = {f["path"] for f in inv.get("files", [])}
parts = par.get("partitions") or []
sets = [set(p.get("files") or []) for p in parts]
union = set().union(*sets)
disjoint = sum(len(s) for s in sets) == len(union)
complete = union == allf
ids = [p.get("id") for p in parts] == list(range(len(parts)))
count = par.get("recommended_parallelism") == max(1, len(parts))
ok = disjoint and complete and ids and count
print("PARTITION_OK" if ok else "PARTITION_BAD",
      "disjoint=%s complete=%s ids=%s count=%s" % (disjoint, complete, ids, count))
if not complete:
    for f in sorted(allf - union):
        print("  unassigned: %s" % f)
    for f in sorted(union - allf):
        print("  not in inventory: %s" % f)
sys.exit(0 if ok else 1)
PY
