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

# PreToolUse hook (Edit): Block supervisor from editing source code files.
# Allows editing .md, .sh, .yml, .yaml, .json, .txt, .log files (documentation/scripts the supervisor owns).
INPUT=$(cat)
FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // ""')
if echo "$FILE" | grep -qE '\.(c|h|cpp|hpp|cc|cxx|C|H|S|s|asm|mk|cmake)$|/(Makefile|CMakeLists\.txt)$'; then
  echo "BLOCKED: The supervisor must NEVER edit source code files. Delegate source changes to Build-Fixer or Test-Fixer sub-agents via the Agent tool." >&2
  exit 2
fi
exit 0
