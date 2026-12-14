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

# toolchain-probe.sh — in-image purecap toolchain readiness probe for cheri-linux.
#
# No arguments. Uses the image's /morello (clang at /morello/llvm, sysroot /morello/musl).
# Builds and RUNS six small purecap cases and prints one line each:
#     C-dynamic, C-static, CXX-dynamic,
#     throw-{mixed,shared,static}   (C++ exception-unwind linkage variants)
# Per case: compile rc, count of lld "real symbol" warnings, morello_elf purecap yes/no,
# run rc, output.
#
# Exit status is 0 ONLY if the four GATING cases pass (build purecap AND run cleanly):
#     C-dynamic, C-static, CXX-dynamic, throw-mixed.
# throw-shared and throw-static are REPORTED but do NOT affect the exit status. On the
# current (LLVM 1.8) runtimes they crash (SIGSEGV when a standard-library exception is
# thrown and its tables are resolved through the shared libc++abi); that is the known
# C++ exception-unwind defect, tracked separately, and the supported workaround for C++
# ports that throw is the throw-mixed linkage (static libc++abi+libunwind, dynamic libc++).
# Runtimes that fix the defect make throw-shared/throw-static pass too; this probe still
# exits 0 in that case.
#
# CROSS-BUILD HOST (amd64): the purecap binaries are aarch64 and cannot execute on an x86-64
# host. There the probe still COMPILES each case and inspects the ELF (purecap yes/no), reports
# the run as "skip", and does NOT gate on the un-runnable execution — so the gating cases turn on
# compile success + purecap verification only. On a Morello host (aarch64) every case is run and
# the exit status is exactly as before.
set -u

MORELLO=/morello
CLANG="$MORELLO/llvm/bin/clang"
CLANGXX="$MORELLO/llvm/bin/clang++"
SYSROOT="$MORELLO/musl"
MELF="$MORELLO/bin/morello_elf"

# Can this host EXECUTE the aarch64 purecap binaries we build? Only on a Morello/aarch64 host.
can_run=0
case "$(uname -m)" in
    aarch64|arm64) can_run=1 ;;
esac
COMMON=(-march=morello -mabi=purecap "--sysroot=$SYSROOT"
        --target=aarch64-linux-musl_purecap -rtlib=compiler-rt)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export LD_LIBRARY_PATH="$SYSROOT/lib"

cat > "$work/c.c" <<'SRC'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void) {
    char *b = malloc(32);
    if (!b) return 2;
    strcpy(b, "hello-C");
    int acc = 0, a[8];
    for (int i = 0; i < 8; i++) { a[i] = i * i; acc += a[i]; }
    printf("PROBE-C ok msg=%s acc=%d\n", b, acc);
    free(b);
    return 0;
}
SRC
cat > "$work/cxx.cpp" <<'SRC'
#include <iostream>
#include <vector>
#include <numeric>
int main() {
    std::vector<int> v{1, 2, 3, 4, 5, 6, 7, 8};
    std::cout << "PROBE-CXX ok sum=" << std::accumulate(v.begin(), v.end(), 0) << "\n";
    return 0;
}
SRC
cat > "$work/throw.cpp" <<'SRC'
#include <cstdio>
#include <stdexcept>
int main() {
    try {
        throw std::runtime_error("boom");
    } catch (const std::exception &e) {
        std::printf("caught %s\n", e.what());
        return 0;
    }
    return 1;
}
SRC

rc_overall=0

run_case() {  # name gating(1|0) compiler src extra-flags...
    local name="$1" gating="$2" cc="$3" src="$4"
    shift 4
    local extra=("$@")
    local out="$work/bin" log="$work/log"
    rm -f "$out"
    local crc=0
    "$cc" "${COMMON[@]}" "${extra[@]}" "$src" -o "$out" > "$log" 2>&1 || crc=$?
    local warns
    warns="$(grep -c 'real symbol' "$log" 2>/dev/null || true)"
    local pcap=no
    if [ "$crc" -eq 0 ] && "$MELF" "$out" 2>/dev/null | grep -q EF_AARCH64_CHERI_PURECAP; then
        pcap=yes
    fi
    local rrc="-" rout="(compile-failed)"
    if [ "$crc" -eq 0 ]; then
        if [ "$can_run" -eq 1 ]; then
            if rout="$(timeout 20 "$out" 2>&1)"; then rrc=0; else rrc=$?; fi
        else
            rrc="skip"; rout="($skip_reason)"
        fi
    fi
    printf '%-12s compile_rc=%s lld_realsym_warn=%s purecap=%s run_rc=%s out=%q\n' \
        "$name" "$crc" "${warns:-0}" "$pcap" "$rrc" "$rout"
    # Gate on compile + purecap always; gate on a clean run only where we actually ran it.
    local fail=0
    if [ "$crc" -ne 0 ] || [ "$pcap" != yes ]; then fail=1; fi
    if [ "$can_run" -eq 1 ] && [ "$rrc" != "0" ]; then fail=1; fi
    if [ "$gating" -eq 1 ] && [ "$fail" -eq 1 ]; then
        rc_overall=1
    fi
}

echo "# toolchain-probe: $("$CLANG" --version | head -1)"
# An aarch64 CPU is not enough: an aarch64 host without CHERI (e.g. an Apple Silicon VM) cannot
# execute purecap code. Confirm by running a trivial static purecap binary. Only a binary that
# COMPILES but will not RUN means "no CHERI"; a compile failure leaves can_run alone, so a broken
# toolchain on Morello still shows up as failing cases rather than being skipped.
skip_reason="cross-build host: aarch64 purecap binary not executed"
if [ "$can_run" = 1 ]; then
    printf 'int main(void){return 0;}\n' > "$work/cheri-check.c"
    if "$CLANG" "${COMMON[@]}" -static -fuse-ld=lld "$work/cheri-check.c" -o "$work/cheri-check" >/dev/null 2>&1 \
       && ! ( timeout 10 "$work/cheri-check"; exit $? ) >/dev/null 2>&1; then
        can_run=0
        skip_reason="no CHERI hardware detected: purecap binary not executed"
        echo "# toolchain-probe: aarch64 host without CHERI support; run step skipped, compile checks still apply"
    fi
fi

run_case C-dynamic    1 "$CLANG"   "$work/c.c"       -fuse-ld=lld
run_case C-static     1 "$CLANG"   "$work/c.c"       -static -fuse-ld=lld
run_case CXX-dynamic  1 "$CLANGXX" "$work/cxx.cpp"   -fuse-ld=lld -lc++abi -lunwind
run_case throw-mixed  1 "$CLANGXX" "$work/throw.cpp" -fuse-ld=lld -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic
run_case throw-shared 0 "$CLANGXX" "$work/throw.cpp" -fuse-ld=lld -lc++abi -lunwind
run_case throw-static 0 "$CLANGXX" "$work/throw.cpp" -static -fuse-ld=lld -lc++abi -lunwind

exit "$rc_overall"
