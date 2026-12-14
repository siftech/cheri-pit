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

# Assert that the repo-root .agent/rules/ (auto-loaded in-repo) hold the same content as the
# plugin's canonical rules (plugins/cheri-pit/rules/).
#
# The .agent/rules/*.md are committed as relative symlinks into the plugin (git mode 120000).
# They are NOT always symlinks in the working tree: a checkout on Windows, with
# core.symlinks=false, from a zip export, or through some Docker COPY paths materialises them as
# regular file COPIES -- which is the state of this repo's own dev checkout. When that happens
# drift is entirely possible, and this check is the only thing that catches it. So the invariant
# enforced here is CONTENT parity, not link-ness; `diff -rq` follows symlinks and compares
# content, which is correct under both materialisations.
#
# (An earlier version of this comment claimed drift was "structurally impossible" because they
# are symlinks. That is false wherever the working tree has copies, which is common.)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if diff -rq "$ROOT/.agent/rules" "$ROOT/plugins/cheri-pit/rules" >/dev/null; then
    echo "rules parity: .agent/rules == plugins/cheri-pit/rules ✓"
else
    echo "ERROR: repo .agent/rules/ and plugins/cheri-pit/rules/ have drifted:" >&2
    diff -rq "$ROOT/.agent/rules" "$ROOT/plugins/cheri-pit/rules" >&2 || true
    echo "plugins/cheri-pit/rules/ is canonical. Fix by copying the plugin copy over the other:" >&2
    echo "  cp plugins/cheri-pit/rules/<name>.md .agent/rules/<name>.md" >&2
    echo "If your checkout preserves symlinks, you can restore the link form instead:" >&2
    echo "  ln -sf ../../plugins/cheri-pit/rules/<name>.md .agent/rules/<name>.md" >&2
    exit 1
fi
