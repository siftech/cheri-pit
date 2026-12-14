#!/bin/bash
#
# Build the AP84 reproducer (musl-purecap mallocng/mallocmap small-chunk-churn defect).
#
# rax.c and rax.h are UPSTREAM redis source (not committed here per the no-upstream-source
# rule). Point REDIS_SRC at a redis checkout at the pinned ref
# (009837ec26475d53982241fe2c0ba3b8d68ee40d) and this copies them in.
#
# Produces: bench_purecap / bench_native (rax churn — reproduces the defect)
#           allocchurn_purecap               (pure-malloc control — stays clean)
#
# To observe the fault:
#   strace -f -e trace=none -e signal=sigsegv,sigbus ./bench_purecap 2000 64
#     => SIGSEGV {si_code=SEGV_CPERR, si_addr=NULL}  inside __libc_realloc/__libc_free
#   ./bench_native 2000000 64   => DONE ... OK   (glibc: clean at 2M iters)
#   ./allocchurn_purecap        => OK            (purecap pure-malloc control: clean)
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
REDIS_SRC="${REDIS_SRC:-/workspace/.claude/worktrees/cheri-pit-redis/_work/redis}"
cd "$HERE"

for f in rax.c rax.h; do
    if [ ! -f "$REDIS_SRC/src/$f" ]; then
        echo "ERROR: $REDIS_SRC/src/$f not found. Set REDIS_SRC to a redis checkout at the pinned ref." >&2
        exit 1
    fi
    cp "$REDIS_SRC/src/$f" "$HERE/$f"
done

PC=/morello/llvm/bin/clang
PCFLAGS="--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt -fuse-ld=lld"
COMMON="-O2 -g -I$HERE -DRAX_MALLOC_INCLUDE=\"myrax_malloc.h\" -include errno.h"

echo "=== purecap rax churn (reproduces AP84) ==="
$PC $PCFLAGS $COMMON bench.c rax.c -o bench_purecap
/morello/bin/morello_elf bench_purecap | grep -i cheri || true

echo "=== native rax churn (control: clean) ==="
cc $COMMON bench.c rax.c -o bench_native -lm

echo "=== purecap pure-malloc churn (negative control: clean) ==="
$PC $PCFLAGS -O2 -g bench.c >/dev/null 2>&1 || true
$PC $PCFLAGS -O2 -g allocchurn.c -o allocchurn_purecap

echo "=== built ==="
ls -la bench_purecap bench_native allocchurn_purecap
