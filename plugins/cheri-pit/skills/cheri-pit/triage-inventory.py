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

"""Build log -> errors-by-file.json, deterministically. Called by triage.sh.

This was a heredoc the triage agent retyped each dispatch. It had two silent failures:
  - Log paths are relative to the directory make ran in (`../../extmod/modframebuf.c` from
    micropython's ports/unix). It opened them relative to the repo root, found nothing, and so
    left every `includes` list empty, which is the partitioner's header-affinity key.
  - Retyping it, plus reading the AP table and all of port-notes first, used up the agent's
    8 turns. Two runs ended with no handoff file at all.

Paths are resolved against the scratch tree: absolute paths under it, then the path with leading
./ and ../ stripped, then a unique suffix match among tracked files. A path that cannot be
resolved is kept as stripped and counted in UNRESOLVED. CHERI warnings are counted the way
verify-build.sh counts them (a `warning:` line naming cheri or capability).

ap_categories come from <scratch>/ap-categories.json when it exists ({"path": ["AP50", ...]}),
written by the triage agent after it categorizes. Otherwise they are empty, which is valid.

Usage: triage-inventory.py <target-name> <build-log> <out errors-by-file.json>
Prints a per-file summary for categorization. Exit 0 = written, 2 = usage/input error.
"""
import collections
import json
import os
import re
import subprocess
import sys

DIAG = re.compile(r"^(?P<path>[^\s:][^:]*\.(?:c|h|cc|cpp|cxx|hpp|hh|C|H|m|S|s)):\d+:\d+:\s+"
                  r"(?P<kind>error|fatal error|warning):\s*(?P<msg>.*)$")
FLAG = re.compile(r"\[(-W[^\]]+)\]")
AP_ID = re.compile(r"^AP[0-9]{2,}$")


def resolver(tree):
    tree_abs = os.path.abspath(tree)
    r = subprocess.run(["git", "-C", tree, "ls-files"], capture_output=True, text=True)
    tracked = r.stdout.splitlines() if r.returncode == 0 else []
    by_base = collections.defaultdict(list)
    for t in tracked:
        by_base[os.path.basename(t)].append(t)
    cache = {}

    def resolve(p):
        if p in cache:
            return cache[p]
        out = None
        if os.path.isabs(p):
            rel = os.path.relpath(p, tree_abs)
            if not rel.startswith(".."):
                out = rel
        if out is None:
            s = p
            while s.startswith(("./", "../")):
                s = s[2:] if s.startswith("./") else s[3:]
            if os.path.isfile(os.path.join(tree, s)):
                out = s
            else:
                hits = [t for t in by_base.get(os.path.basename(s), [])
                        if t == s or t.endswith("/" + s)]
                out = hits[0] if len(hits) == 1 else None
            if out is None:
                out = s
                cache[p] = (out, False)
                return cache[p]
        cache[p] = (os.path.normpath(out), True)
        return cache[p]
    return resolve


def includes(tree, path):
    found = set()
    try:
        with open(os.path.join(tree, path), errors="ignore") as fh:
            for line in fh:
                m = re.match(r'\s*#\s*include\s*"([^"]+)"', line)
                if m:
                    found.add(os.path.basename(m.group(1)))
    except OSError:
        pass
    return sorted(found)


def main(argv):
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    name, log, out = argv[1], argv[2], argv[3]
    tree = f"_work/{name}"
    if not os.path.isfile(log):
        print(f"ERROR: build log not found: {log}", file=sys.stderr)
        return 2
    resolve = resolver(tree)
    err, warn = collections.Counter(), collections.Counter()
    flags = collections.defaultdict(collections.Counter)
    first_err = {}
    ok = {}
    unattributed = 0
    for line in open(log, errors="ignore"):
        line = line.rstrip("\n")
        m = DIAG.match(line)
        if not m:
            if re.search(r"^(ld|ld\.lld|lld|collect2)[^:]*: error:|: undefined reference to", line):
                unattributed += 1
            continue
        path, resolved = resolve(m.group("path"))
        ok[path] = resolved
        msg = m.group("msg")
        if m.group("kind") != "warning":
            err[path] += 1
            first_err.setdefault(path, msg[:110])
        elif re.search(r"cheri|capability", msg, re.I):
            warn[path] += 1
            for f in FLAG.findall(msg):
                flags[path][f] += 1

    cats = {}
    cat_file = os.path.join(tree, "ap-categories.json")
    if os.path.isfile(cat_file):
        try:
            raw = json.load(open(cat_file))
        except ValueError as e:
            print(f"ERROR: {cat_file} is not JSON: {e}", file=sys.stderr)
            return 2
        for p, aps in raw.items():
            bad = [a for a in aps if not AP_ID.match(a)]
            if bad:
                print(f"ERROR: {cat_file}: {p}: not AP ids: {bad}", file=sys.stderr)
                return 2
            cats[p] = sorted(set(aps))
        unknown = sorted(set(cats) - set(err) - set(warn))
        for p in unknown:
            print(f"WARNING: ap-categories.json names {p}, which has no errors or CHERI warnings")

    files = []
    for p in sorted(set(err) | set(warn)):
        files.append({"path": p, "errors": err[p], "warnings": warn[p],
                      "ap_categories": cats.get(p, []), "includes": includes(tree, p)})
    doc = {"target": name, "generated_from": log, "total_errors": sum(err.values()),
           "total_warnings": sum(warn.values()), "files": files}
    with open(out, "w") as fh:
        json.dump(doc, fh, indent=2)
        fh.write("\n")

    print(f"INVENTORY: {out}")
    print(f"TOTAL_ERRORS: {doc['total_errors']}  TOTAL_CHERI_WARNINGS: {doc['total_warnings']}  "
          f"FILES: {len(files)}")
    print(f"UNATTRIBUTED_LINK_ERRORS: {unattributed}")
    print(f"UNRESOLVED_PATHS: {sum(1 for f in files if not ok[f['path']])}")
    print(f"CATEGORIZED: {sum(1 for f in files if f['ap_categories'])}/{len(files)}")
    for f in sorted(files, key=lambda f: (-(f["errors"] + f["warnings"]), f["path"]))[:60]:
        top = ", ".join(f"{k} x{n}" for k, n in flags[f["path"]].most_common(3))
        line = f"  {f['path']}  e={f['errors']} w={f['warnings']}"
        if top:
            line += f"  [{top}]"
        if f["path"] in first_err:
            line += f"  first error: {first_err[f['path']]}"
        if f["ap_categories"]:
            line += f"  aps={','.join(f['ap_categories'])}"
        if not ok[f["path"]]:
            line += "  (path not found in the scratch tree)"
        print(line)
    if len(files) > 60:
        print(f"  ... {len(files) - 60} more in {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
