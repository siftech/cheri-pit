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
"""Set scalar fields in a port-notes YAML header, in place.

Use this for every header edit (phase changes, dispatch counts, escalations). It writes the file
in place, so its permissions are preserved -- unlike tools that replace the file, such as
`sed -i` -- and it touches only the named keys; every other byte, comments included, is kept.

A dotted key sets a field inside a mapping: `escalation.trigger=systemic-recurrence`, or
`convergence.build.replan_bound=4`. Missing mappings are created. The enclosing top-level block
is rewritten in block style, existing fields first in their order, so comments inside that one
block are not kept. Without this, the supervisor
had to write the `escalation` block with an editor, around the rule that header edits go
through this helper.

Usage:
  set-header.py <port-notes> key=value [key=value ...]
  set-header.py <port-notes> build_fixer_dispatches+=1 last_agent=build-fixer
  set-header.py <port-notes> status=blocked escalation.trigger=systemic-recurrence \\
      escalation.reason="AP50 at 54 sites" escalation.systemic_sites=54

Values: integers and true/false are written bare; anything else as a double-quoted string, the
header's existing style (phase: "Phase 4 (Build)"). `key+=N` adds N to an integer field.
Exit 0 = written, 1 = the file is not writable, 2 = usage/parse error.
"""
import io
import json
import os
import re
import stat
import sys

import yaml

FM = re.compile(r"\A(---\r?\n)(.*?)(\r?\n---\r?\n)", re.DOTALL)
KEY = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def die(msg, code=2):
    print(f"ERROR: {msg}", file=sys.stderr)
    raise SystemExit(code)


def render(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    return json.dumps(value)


def render_block(mapping, depth):
    """A mapping as block-style YAML lines; lists stay in flow style, as the ledger writes them."""
    out = []
    for k, v in mapping.items():
        pad = "  " * depth
        if isinstance(v, dict):
            out.append(f"{pad}{k}:")
            out.extend(render_block(v, depth + 1))
        elif isinstance(v, list):
            out.append(f"{pad}{k}: {json.dumps(v)}")
        else:
            out.append(f"{pad}{k}: {render(v)}")
    return out


def parse_value(raw):
    if re.fullmatch(r"-?[0-9]+", raw):
        return int(raw)
    if raw in ("true", "false"):
        return raw == "true"
    return raw


def main(argv):
    if len(argv) < 3:
        die("usage: set-header.py <port-notes> key=value [key+=N ...]")
    path, assigns = argv[1], argv[2:]

    try:
        mode = os.stat(path).st_mode
    except OSError as e:
        die(f"cannot stat {path}: {e}")
    if not mode & stat.S_IWUSR:
        die(f"{path} is not writable (mode {stat.S_IMODE(mode):04o}). port-notes must stay "
            f"writable for every agent; restore it with: chmod 644 {path}", code=1)

    text = io.open(path, encoding="utf-8").read()
    m = FM.match(text)
    if not m:
        die("no YAML front matter found -- is this a port-notes.md?")
    open_d, fm_text, close_d, body = m.group(1), m.group(2), m.group(3), text[m.end():]
    try:
        header = yaml.safe_load(fm_text) or {}
    except yaml.YAMLError as e:
        die(f"front matter is not valid YAML: {e}")
    if not isinstance(header, dict):
        die("front matter is not a mapping")

    lines = fm_text.split("\n")
    for a in assigns:
        inc = "+=" in a
        if not inc and "=" not in a:
            die(f"expected key=value or key+=N, got {a!r}")
        key, raw = a.split("+=" if inc else "=", 1)
        parts = key.split(".")
        if not all(KEY.match(p) for p in parts):
            die(f"not a key or a dotted path of keys: {key!r}")
        parent, child = (parts[0], parts[-1]) if len(parts) > 1 else (None, parts[0])
        container = header
        for i, p in enumerate(parts[:-1]):
            nxt = container.get(p)
            if nxt is None:
                nxt = container[p] = {}
            if not isinstance(nxt, dict):
                die(f"{'.'.join(parts[:i + 1])} is {nxt!r}, not a mapping; cannot set {key}")
            container = nxt
        current = container.get(child)
        if isinstance(current, (dict, list)):
            die(f"{key} is a {type(current).__name__}, not a scalar; this helper edits scalars only")
        if inc:
            if not re.fullmatch(r"-?[0-9]+", raw):
                die(f"{key}+= needs an integer, got {raw!r}")
            if current is not None and (isinstance(current, bool) or not isinstance(current, int)):
                die(f"{key} is {current!r}, not an integer; cannot increment")
            value = (current or 0) + int(raw)
        else:
            value = parse_value(raw)
        container[child] = value
        top = parent or child
        idx = next((i for i, l in enumerate(lines) if re.match(rf"^{re.escape(top)}\s*:", l)), None)
        if parent is None:
            block = [f"{child}: {render(value)}"]
        else:
            block = [f"{parent}:"] + render_block(header[parent], 1)
        if idx is None:
            lines.extend(block)
        else:
            end = idx + 1
            if parent is not None:
                while end < len(lines) and lines[end].startswith((" ", "\t")):
                    end += 1
            lines[idx:end] = block
        print(f"SET: {key} = {render(value)}")

    # In place: same inode, so the mode (and any ACL) is exactly what it was.
    io.open(path, "w", encoding="utf-8").write(open_d + "\n".join(lines) + close_d + body)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
