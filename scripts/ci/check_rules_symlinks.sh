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

# Assert that every repo-root .agent/rules/*.md is committed as a relative symlink to the
# same-named file in plugins/cheri-pit/rules/, so the plugin's rules stay the single source.
#
# check_rules_parity.sh checks content; this checks link-ness. A working tree that materialises
# symlinks as copies makes an edit to a rule commit as a regular file (mode 100644), and the two
# then drift. When git is available the committed modes are read from the index, so this passes
# or fails the same way whether the working tree holds links or copies. Without git (a CI image
# that only has the clone) it checks the working tree, which in a fresh clone matches the index.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

bad=0
check() {  # check <path> <mode> <link-target>
    local path="$1" mode="$2" target="$3"
    local want="../../plugins/cheri-pit/rules/${path##*/}"
    if [ "$mode" != 120000 ]; then
        echo "ERROR: $path is not a symlink (mode $mode)" >&2
        bad=1
    elif [ "$target" != "$want" ]; then
        echo "ERROR: $path -> $target (expected $want)" >&2
        bad=1
    fi
}

if command -v git >/dev/null && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    while read -r mode blob _stage path; do
        target=""
        [ "$mode" = 120000 ] && target="$(git cat-file blob "$blob")"
        check "$path" "$mode" "$target"
    done < <(git ls-files -s -- '.agent/rules/*.md')
else
    shopt -s nullglob
    for path in .agent/rules/*.md; do
        if [ -L "$path" ]; then
            check "$path" 120000 "$(readlink "$path")"
        else
            check "$path" 100644 ""
        fi
    done
fi

if [ "$bad" -ne 0 ]; then
    echo "Restore each as a symlink into the plugin and commit the mode change:" >&2
    echo "  ln -sf ../../plugins/cheri-pit/rules/<name>.md .agent/rules/<name>.md" >&2
    exit 1
fi
echo "rules symlinks: every .agent/rules/*.md links to plugins/cheri-pit/rules ✓"
