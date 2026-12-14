#!/usr/bin/env python3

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

"""Deterministic build-fixer partitioner for cheri-pit.

Reads a triage error inventory (errors-by-file.json, validated against
errors-by-file.schema.json) and emits a file-disjoint partition (triage-partition.json,
validated against triage-partition.schema.json). Given identical input this produces
byte-identical output — there is no randomness and every sort has an explicit tie-break.

Algorithm:
  1. Work per file = errors + CHERI warnings (both count toward the build goal metric).
     Parallelism N from total work + file count (fixed thresholds).
  2. Header-affinity grouping: files sharing an include header are unioned into one group. A
     header file in the inventory counts as including itself, so it groups with its includers.
  3. A group heavier than a fair share (ceil(total work / N)) is split: its most widely included
     header is cut from the affinity graph (tie-break: header name), the group is re-grouped
     without it, and any piece still too heavy is split the same way, down to single files.
     Without this, one ubiquitous header (config.h, runtime.h) glued every file into one group.
  4. Groups sorted by (work desc, smallest file path asc), greedily bin-packed into the
     N lightest bins (tie-break: lowest bin id).
  5. shared_headers = include headers referenced by files that land in >1 partition. These are
     exactly the headers step 3 cut; the supervisor pre-fixes them once before the fan-out.

Usage: partition.py <errors-by-file.json> [<out triage-partition.json>]
       (writes to stdout if no output path given)
"""
import json
import sys


def choose_parallelism(total_work: int, file_count: int) -> int:
    """Fixed, deterministic thresholds. Never exceed available files."""
    if file_count <= 4 or total_work < 15:
        n = 1
    elif total_work < 40 and file_count <= 15:
        n = 2
    else:
        n = 3
    return max(1, min(n, file_count))


class _UF:
    def __init__(self, items):
        self.parent = {x: x for x in items}

    def find(self, x):
        while self.parent[x] != x:
            self.parent[x] = self.parent[self.parent[x]]
            x = self.parent[x]
        return x

    def union(self, a, b):
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            # deterministic: smaller root wins
            hi, lo = (ra, rb) if ra > rb else (rb, ra)
            self.parent[hi] = lo


def _components(paths, headers_of, cut):
    """Group `paths` by shared headers, ignoring the headers in `cut`. Sorted, deterministic."""
    uf = _UF(paths)
    header_to_files = {}
    for p in paths:
        for h in sorted(headers_of[p] - cut):
            header_to_files.setdefault(h, []).append(p)
    for fs in header_to_files.values():
        for other in fs[1:]:
            uf.union(fs[0], other)
    groups = {}
    for p in paths:
        groups.setdefault(uf.find(p), []).append(p)
    return sorted(groups.values(), key=min)


def _split(group, headers_of, work, cap, cut):
    """Split `group` until every piece weighs <= cap or is a single file."""
    if len(group) == 1 or sum(work[p] for p in group) <= cap:
        return [group]
    counts = {}
    for p in group:
        for h in headers_of[p] - cut:
            counts[h] = counts.get(h, 0) + 1
    shared = [h for h, c in counts.items() if c > 1]
    if not shared:
        return [[p] for p in group]
    hub = min(shared, key=lambda h: (-counts[h], h))
    cut = cut | {hub}
    pieces = []
    for c in _components(group, headers_of, cut):
        pieces.extend(_split(c, headers_of, work, cap, cut))
    return pieces


def partition(inv: dict) -> dict:
    files = inv.get("files", [])
    target = inv.get("target", "")
    file_count = len(files)

    if file_count == 0:
        return {"target": target, "recommended_strategy": "sequential",
                "recommended_parallelism": 1, "shared_headers": [], "partitions": []}

    by_path = {f["path"]: f for f in files}
    paths = sorted(by_path)  # canonical order
    errors = {p: by_path[p].get("errors", 0) for p in paths}
    work = {p: errors[p] + by_path[p].get("warnings", 0) for p in paths}
    total_work = sum(work.values())

    n = choose_parallelism(total_work, file_count)
    cap = -(-total_work // n)  # ceil: the fair share of one bin

    headers_of = {}
    for p in paths:
        hs = set(by_path[p].get("includes") or [])
        base = p.rsplit("/", 1)[-1]
        if base.endswith((".h", ".hh", ".hpp")):
            hs.add(base)
        headers_of[p] = hs

    # 1) header-affinity groups, 2) split any group heavier than a fair share
    group_list = []
    for g in _components(paths, headers_of, frozenset()):
        group_list.extend(_split(g, headers_of, work, cap, frozenset()))

    def group_work(g):
        return sum(work[p] for p in g)

    # sort by (work desc, smallest path asc) — fully deterministic
    group_list.sort(key=lambda g: (-group_work(g), min(g)))

    # 3) greedy bin-pack into N bins (assign to lightest; tie-break lowest bin id)
    bins = [[] for _ in range(n)]
    bin_work = [0] * n
    for g in group_list:
        i = min(range(n), key=lambda b: (bin_work[b], b))
        bins[i].extend(g)
        bin_work[i] += group_work(g)

    # keep only non-empty bins, re-id from 0
    partitions = []
    pid = 0
    file_to_partition = {}
    for b in bins:
        if not b:
            continue
        b_sorted = sorted(b)
        aps = sorted({ap for p in b_sorted for ap in (by_path[p].get("ap_categories") or [])})
        partitions.append({"id": pid, "files": b_sorted, "ap_categories": aps,
                           "est_errors": sum(errors[p] for p in b_sorted)})
        for p in b_sorted:
            file_to_partition[p] = pid
        pid += 1

    # 4) shared_headers: headers whose files span >1 partition
    header_parts = {}
    for p in paths:
        for h in headers_of[p]:
            header_parts.setdefault(h, set()).add(file_to_partition[p])
    shared = sorted(h for h, parts in header_parts.items() if len(parts) > 1)

    strategy = "parallel" if len(partitions) > 1 else "sequential"
    return {
        "target": target,
        "recommended_strategy": strategy,
        "recommended_parallelism": len(partitions),
        "shared_headers": shared,
        "partitions": partitions,
    }


def main(argv) -> int:
    if len(argv) < 2:
        print(__doc__)
        return 2
    inv = json.loads(open(argv[1]).read())
    out = partition(inv)
    text = json.dumps(out, indent=2, sort_keys=True) + "\n"
    if len(argv) >= 3:
        open(argv[2], "w").write(text)
        print(f"wrote {argv[2]}: {out['recommended_parallelism']} partition(s), strategy={out['recommended_strategy']}")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
