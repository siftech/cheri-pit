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

# link-runtime-dirs.sh [root] — expose the tracked agent config under the directory names the
# agent runtime expects. The repo tracks them under neutral names:
#
#   .agent/settings.json, .agent/rules/   -> project settings + auto-loaded rules
#   .plugin/                              -> in-repo marketplace manifest
#   plugins/cheri-pit/.plugin/            -> plugin manifest
#
# This script creates the runtime-name symlinks beside them, git-excludes them, and installs a
# post-checkout hook so new worktrees and branch switches re-run it. Idempotent; symlinks only,
# so nothing it creates can go stale. The dev image's entrypoint runs it at container start;
# on a plain host, run it once after cloning.
set -euo pipefail

ROOT="${1:-$(git rev-parse --show-toplevel)}"
cd "$ROOT"

RT=".claude"            # runtime project-config directory
RT_MANIFEST=".claude-plugin"  # runtime manifest directory name

link() {  # link <target> <link-path>: (re)point link-path at target unless it is a real file
    local target="$1" path="$2"
    if [ -e "$path" ] && [ ! -L "$path" ]; then
        echo "link-runtime-dirs: $path exists and is not a symlink; leaving it" >&2
        return 0
    fi
    ln -sfn "$target" "$path"
}

mkdir -p "$RT/rules"
link ../.agent/settings.json "$RT/settings.json"
for f in .agent/rules/*.md; do
    [ -e "$f" ] || continue
    link "../../.agent/rules/${f##*/}" "$RT/rules/${f##*/}"
done
link .plugin "$RT_MANIFEST"
link .plugin "plugins/cheri-pit/$RT_MANIFEST"

# Git bookkeeping lives in the common dir, shared by every worktree of this repo.
if GIT_COMMON="$(git rev-parse --git-common-dir 2>/dev/null)"; then
    GIT_COMMON="$(cd "$GIT_COMMON" && pwd)"

    mkdir -p "$GIT_COMMON/info"
    EXCLUDE="$GIT_COMMON/info/exclude"
    touch "$EXCLUDE"
    for p in "/$RT/settings.json" "/$RT/rules/" "/$RT/settings.local.json" "/$RT/worktrees/" \
             "/$RT_MANIFEST" "/plugins/cheri-pit/$RT_MANIFEST"; do
        grep -qxF "$p" "$EXCLUDE" || printf '%s\n' "$p" >> "$EXCLUDE"
    done

    HOOK="$GIT_COMMON/hooks/post-checkout"
    MARK="# installed by scripts/link-runtime-dirs.sh"
    if [ ! -e "$HOOK" ] || grep -qF "$MARK" "$HOOK"; then
        mkdir -p "$GIT_COMMON/hooks"
        cat > "$HOOK" <<EOF
#!/bin/sh
$MARK
top="\$(git rev-parse --show-toplevel)" || exit 0
[ -f "\$top/scripts/link-runtime-dirs.sh" ] && bash "\$top/scripts/link-runtime-dirs.sh" "\$top"
exit 0
EOF
        chmod +x "$HOOK"
    else
        echo "link-runtime-dirs: $HOOK exists and is not ours; not installing the post-checkout hook" >&2
    fi
fi
