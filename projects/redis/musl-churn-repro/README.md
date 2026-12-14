# AP84 reproducer — musl-purecap mallocng/mallocmap small-chunk-churn metadata-loss defect

This is a **standalone, redis-free** reproducer for the single remaining CHERI fault in the
redis purecap port. It is an **upstream musl libc defect**, not a redis bug, and has **no
application-layer fix**. The redis port is therefore shipped as a documented
**BLOCKED-ON-MUSL** port (see `../port-notes.md`, Test Results, and PATCHES.md / the AP84
guide section).

## Signature

```
SIGSEGV  si_code=SEGV_CPERR  (CHERITAG 0xa)  si_addr=NULL
frame #0  __libc_realloc / __libc_free   in /lib/ld-musl-aarch64_purecap.so.1
```

musl-purecap's allocator is **mallocmap-based**. On free/realloc it calls `mallocmap_find(ptr)`
and, when the chunk is **absent from the map**, deliberately traps with a store through a NULL
capability (`mov x1,xzr ; strb wzr,[c1]`). The faulting chunk is a **genuinely-live, correctly
bounded, validly tagged** capability (verified: `tag=1`, `len>0`, `off=0`), allocated exactly
once and not yet freed — yet the allocator has **lost its map entry**. So the allocator itself
loses track of a live chunk under this churn pattern.

## Trigger

High-rate **same-size small-chunk churn through rax's realloc-grow + node-compression-free
path** — exactly what redis `server.clients_index` produces on every client connect/disconnect.
`bench.c` mimics `clients_index`: 8-byte integer key (client id) → small heap blob (client
object), inserted monotonically with a sliding window so old keys are removed, driving
`raxRemove` node compression (`rax.c`).

Confirmed:
- **purecap rax churn** (`bench_purecap`): crashes with the signature above, reliably at
  iters ≥ 70, window 64 (non-deterministic layout/ASLR-dependent near the threshold).
- **native rax churn** (`bench_native`, glibc): **2,000,000 iterations clean**, exit 0.
- **insert-only** (window > iters, zero removes): **clean** on purecap — the remove-driven
  compression-free path is required.
- **pure malloc/realloc/free churn, no rax** (`allocchurn_purecap`): **clean at 5M ops** —
  arbitrary churn does NOT trigger; rax's specific size-class churn is required.
- Present in **BOTH musl 1.8.1 (clang-14) and musl 1.9.0 (clang-15)** — toolchain-independent.

## Files

| File | Provenance |
|------|-----------|
| `bench.c` | ours — rax churn reproducer (mimics `clients_index`) |
| `allocchurn.c` | ours — pure-malloc negative control |
| `myrax_malloc.h` | ours — routes `rax_malloc` to libc malloc (zmalloc not needed) |
| `redisassert.h` | ours — minimal stub so `rax.c` compiles outside the redis tree |
| `build.sh` | ours — copies `rax.{c,h}` from a redis checkout, then builds all three |
| `rax.c`, `rax.h` | **upstream redis** — copied in by `build.sh`, NOT committed |

## Build & run

```sh
# REDIS_SRC must point at a redis checkout at the pinned ref 009837ec…
REDIS_SRC=/path/to/redis ./build.sh

strace -f -e trace=none -e signal=sigsegv,sigbus ./bench_purecap 2000 64   # => SEGV_CPERR
./bench_native 2000000 64                                                  # => OK (glibc)
./allocchurn_purecap 5000000 130                                          # => OK (control)
```

## Why there is no redis fix

On CHERI a genuine rax out-of-bounds store would trap **at the store** as CHERIBNDERR (0xc),
not later as CHERITAG (0xa) **inside** the allocator; and rax's precisely-bounded node caps
cannot reach musl's **out-of-band** mallocmap at all. A validating allocator shim confirmed rax
hands the allocator only valid tagged caps across a crashing run. The defect is entirely inside
musl's allocator. The only allocator alternative is jemalloc, which does not yet have a purecap
port (its `configure` rejects `sizeof(void*)==16`; ~93 anti-pattern sites — out of scope here).
