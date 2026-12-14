#!/usr/bin/env bash
set -euo pipefail

SRCDIR="${1:-.}"
PATCHFILE="${2:-$(dirname "$0")/cherilinux.patch}"

cd "$SRCDIR"

# Extract one "# === SECTION: <name> ===" block from the combined patch. Use a CUSTOM sed address
# delimiter (\|...|) because section names contain '/' (e.g. "NEW FILE sample_defs/...", "apps/cf")
# — with the default '/' delimiter those '/'s terminated the regex early, so the section extracted
# to garbage and its `git apply` silently failed ("unrecognized input"), leaving the toolchain file
# and the apps/{cf,cs,sbn} patches unapplied (→ CMake "Unable to find toolchain file").
extract_section() {
    local section="$1" file="$2"
    sed -n "\|^# === SECTION: ${section} ===|,\|^# === SECTION:|{ \|^# === SECTION: ${section}|d; \|^# === SECTION:|d; p; }" "$file"
}

# NOTE: no `|| true` on any apply below — a failed hunk MUST fail the build (set -euo pipefail),
# never be silently swallowed (see .claude/rules/cheri-prohibited-fixes.md).

echo "Applying top-level patches..."
extract_section "top-level" "$PATCHFILE" | git apply --whitespace=nowarn

echo "Creating toolchain file..."
extract_section "NEW FILE sample_defs/toolchain-morello-purecap.cmake" "$PATCHFILE" | git apply --whitespace=nowarn

for sub in osal cfe psp apps/cf apps/cs apps/sbn; do
    echo "Applying patches to ${sub}..."
    extract_section "${sub}" "$PATCHFILE" | sed "s|^diff --git a/${sub}/|diff --git a/|; s|^--- a/${sub}/|--- a/|; s|^+++ b/${sub}/|+++ b/|" | (cd "$sub" && git apply --whitespace=nowarn)
done

echo "All patches applied."
