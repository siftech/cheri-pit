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

# smoke-check.sh — run a port's smoke command once under strace and count CHERI faults.
#
# The single definition of a CHERI fault for the tool, used by verify-test.sh's fault gate on a
# Morello host. It is not used in cross-compile mode: there the host is not Morello, and its exit
# status cannot tell "cannot run here" from "broken".
#   - SIGSEGV with si_code 0xa-0xd: the four CHERI capability faults (Morello Linux).
#   - SIGBUS with BUS_ADRALN: a capability load or store at an address that is not 16-byte
#     aligned (AP36, AP37, AP52, AP67). It is not a CHERI si_code, but on purecap it is a CHERI
#     bug. The old gate traced SIGSEGV only, so a binary dying of it read as zero faults.
# Other SIGBUS causes (BUS_ADRERR, reading an mmap past EOF, ...) are not counted as CHERI
# faults, but a smoke command killed by one still fails.
#
# Usage: smoke-check.sh <target-name> '<smoke-command>'      (run from the repo root)
# The command runs from the repo root via `bash -c`, so its own quoting holds. The strace log
# is <target-name>-smoke.log.
# Prints SMOKE_EXIT:, CHERI_FAULTS:, up to 5 fault lines, then SMOKE: pass|fail.
# Exit: 0 = pass (exit 0, no faults), 1 = fail (a fault, a signal, or a non-zero exit), 2 = usage.

set -uo pipefail

if [ "$#" -ne 2 ] || [ -z "$2" ]; then
    echo "Usage: smoke-check.sh <target-name> '<smoke-command>'" >&2
    exit 2
fi
TARGET_NAME="$1"
SMOKE_CMD="$2"
LOG="${TARGET_NAME}-smoke.log"

if command -v strace >/dev/null 2>&1; then
    strace -f -e trace=none -e signal=sigsegv,sigbus bash -c "$SMOKE_CMD" > "$LOG" 2>&1
    SMOKE_EXIT=$?
else
    echo "WARNING: strace not found; faults are judged from the exit status alone" >&2
    bash -c "$SMOKE_CMD" > "$LOG" 2>&1
    SMOKE_EXIT=$?
fi

# This host's strace prints si_code 0xa (CHERITAG) symbolically as SEGV_CPERR (0xc/0xd
# print as hex). Match hex 0x[abcd] OR any SEGV_C...ERR capability code (SEGV_CPERR/
# SEGV_CAPTAGERR/SEGV_CAPSEALEDERR/SEGV_CAPBOUNDSERR); SEGV_C[A-Z]+ERR cannot match the
# non-CHERI SEGV_MAPERR/SEGV_ACCERR. Change only ADDS matches (hex preserved).
FAULT_RE='SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN'
CHERI_FAULTS=$(grep -cE "$FAULT_RE" "$LOG" 2>/dev/null || true)
CHERI_FAULTS=${CHERI_FAULTS:-0}

echo "SMOKE_EXIT: $SMOKE_EXIT"
echo "CHERI_FAULTS: $CHERI_FAULTS"
grep -E "$FAULT_RE|\+\+\+ killed by" "$LOG" 2>/dev/null | head -5 | sed 's/^/  /'

if [ "$CHERI_FAULTS" -eq 0 ] && [ "$SMOKE_EXIT" -eq 0 ]; then
    echo "SMOKE: pass"
    exit 0
fi
echo "SMOKE: fail (see $LOG)"
exit 1
