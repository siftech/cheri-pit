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

# cheri-pit dev image entrypoint: expose the mounted repo's agent config under the runtime
# directory names (scripts/link-runtime-dirs.sh), then run the requested command.
set -euo pipefail

if [ -f /workspace/scripts/link-runtime-dirs.sh ]; then
    bash /workspace/scripts/link-runtime-dirs.sh /workspace \
        || echo "entrypoint: link-runtime-dirs.sh failed; agent config may not load" >&2
fi

exec "$@"
