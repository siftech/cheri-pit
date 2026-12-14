# Project-Specific Notes and Prior Art

musl libc considerations, quick reference patterns, and lessons from completed ports.

---

## musl libc Considerations

| Feature | glibc | musl |
|---------|-------|------|
| `execinfo.h` / `backtrace()` | Available | Not available |
| `<linux/mman.h>` (Linux UAPI) | Available (glibc ships kernel UAPI) | Not available — `<sys/mman.h>` already supplies `MLOCK_ONFAULT` etc. on musl; guard the include with `__has_include` |
| `<asm-generic/termbits.h>` (kernel UAPI) | Available | Not in the musl sysroot, but present at `/morello/usr/include`: add `-idirafter /morello/usr/include` (see index.md Build System Tips). Only `TCGETS2`/`TCSETS2` still need an `#if !defined(TCGETS2)` fallback, because musl `<sys/ioctl.h>` does not include `asm/ioctls.h`. PX4 sbus.cpp (v1.17.0); earlier PX4 ports pasted the whole `termios2` definition |
| `<linux/spi/spidev.h>` (kernel UAPI) | Available | Not in the musl sysroot, but present at `/morello/usr/include` (also `linux/i2c-dev.h`). With `-idirafter /morello/usr/include` no fallback defines are needed (PX4 gps.cpp, v1.17.0). The UAPI `spi_ioc_transfer.tx_buf`/`rx_buf` are `__u64`, so a buffer pointer can only be passed as an address there |
| `mqueue.h` limits | Configurable | Kernel-limited (default 10) |
| Thread stack default | Usually 8MB | Usually 128KB |
| `malloc_usable_size()` | Available | Not available |
| `strerror()` text | Verbose POSIX-ish ("Transport endpoint is already connected") | Terse, divergent strings ("Socket is connected") — every project that hard-codes glibc error strings in its test suite hits failures here; classify as non-CHERI, do not chase |
| `setlocale()` behavior | Full locale implementation | Accepts locale names syntactically but may not implement locale-specific numeric behavior (decimal_point stays `.`). Validate with `strtod("1,5")` probe after `setlocale(LC_NUMERIC, ...)`. Found in Lua 5.4.7. |

**Pattern for missing headers:**
```c
#ifdef __has_include
#if __has_include(<execinfo.h>)
#include <execinfo.h>
#define HAVE_BACKTRACE 1
#endif
#endif
```

**musl purecap allocator (mallocng) known defects.** Beyond AP80 (cannot
`free()` an allocation ≥ 4 GiB), musl's mallocng/mallocmap loses a *live*
small-chunk map entry under high-rate same-size allocation/free **churn**:
`mallocmap_find()` returns 0 for a valid, tagged, correctly-bounded, live
chunk → `SEGV_CPERR` si_addr=NULL in `__libc_realloc`/`free` with no
application frame. It is **probabilistic and churn-cumulative** (the native
same-ref oracle does not reproduce it; a live-allocation tracker shows zero
double/bad frees), present in both musl 1.8.1 and 1.9.0, and **unconfineable
by test deselection** — so there is no application-side fix. The resolution is
to **swap the allocator**: use a purecap jemalloc instead of the musl path
(Redis 7.4.9 did this with its bundled `deps/jemalloc`; see its lessons). A
standalone reproducer lives at `projects/redis/musl-churn-repro/`. Report
upstream to musl.

## Port Difficulty Comparison

| Port | Patch Size | Files | Difficulty | Key Challenge |
|------|-----------|-------|------------|---------------|
| zlib 1.3.2 | 0 lines | 0 | None | CHERI-clean; integer-heavy compression, custom configure with env var overrides |
| OpenSSH 9.9p1 (reopened — full 113-test regress suite, per-test strace + native oracle) | +13 / -0 | 1 | Medium | Trivial SOURCE (one SPT_NONE guard, AP17/AP65) but Medium overall for TEST BREADTH: full regress/ suite (12 file + 89 LTESTS + 11 unit), 106/113 passing in Docker, **0 CHERI faults**. Seccomp sandbox SURVIVES purecap (0 SIGSYS, no downgrade); `-idirafter /morello/usr/include` so configure's seccomp probe finds `<linux/seccomp.h>`. Prior "19-test" row was a hollow fail-stop sliver |
| libsodium 1.0.22 | 0 lines | 0 | None | CHERI-clean; crypto with integer-only constant-time ops |
| xxHash 0.8.3 | 0 lines | 0 | None | CHERI-clean |
| libxml2 2.15.3 (REOPEN — full shared+zlib+threads+modules+TLS build, 11-binary suite + W3C runxmlconf conformance, native same-ref oracle) | +17 / -1 | 1 | Medium | **One source change** — the `globals.c` USE_TLS gate (AP84 + AP54): `_Thread_local xmlGlobalState` is a capability-bearing TLS AGGREGATE that faults `SEGV_CPERR` / `si_addr=NULL` before any output in the shared lib on musl purecap; gate USE_TLS off under `__CHERI_PURE_CAPABILITY__` → the already-present pthread_key_t heap-backed per-thread state. Everything else SAFE (AP01/AP15/AP33/AP34 intptr_t offset-rebase macros runtime-confirmed; AP08/AP54 dlopen/testModule clean; AP12/AP36 debug-allocator safe-by-accident). **7632/7632 tests, 0 CHERI faults** across runtest+runsuite+runxmlconf (~2273 W3C cases, vendored xmlts20130923, sha256-pinned)+testModule/testlimits, docker-validated. Native same-ref oracle (glibc, 7656/7656) classified the 24-test delta as musl-vs-glibc iconv (EBCDIC/IBM1141, EUC-JP), NOT a CHERI regression. deps:[zlib]. **The prior "0 lines / None / CHERI-clean" row was a HOLLOW port**: a scope-reduced static build (zlib/TLS/modules/shared all disabled), runxmlconf skipped (no vendored data), an `xmllint --version`-only fault gate, and a hex-only strace regex blind to `SEGV_CPERR` — it never exercised the TLS/DSO paths where the one real fault lives |
| curl 8.20.0 (comprehensive: OpenSSL TLS + zlib, full runtests.pl suite — reopened from a hollow HTTP-only port) | +85 / -1 | 8 | Medium | Source side is near-CHERI-clean (upstream cheribuild builds curl purecap with NO source patches): only the AP01/AP07 `%p` fix in `lib/mprintf.c out_pointer()` + an AP01-class libtest fix. The real work is the TEST HARNESS — building the C test servers purecap surfaced **NEW AP86** (`sin6_addr = in6addr_any` struct-copy of a libc const global that is untagged under NULL-DDC → SEGV_CPERR at IPv6 server startup, ×5 sites, whole-suite strace 8→0); unit3214 CHERI-ABI struct-size budgets (16-byte caps inflate pointer-bearing structs; see AP59/AP76); install native `stunnel4` or ~139 HTTPS/FTPS tests silently skip and re-hollow the TLS port; pkg-config sysroot hygiene (host `openssl.pc` `Libs.private` leaked `-lzstd`). Full suite 1962 considered / 1527 executed / 1518 ok (9 oracle-allowlisted non-CHERI), **0 CHERI faults**. The prior "HTTP-only, 4 lines, Trivial" row was a hollow HTTP-only static build (TLS+zlib disabled, 13 tests) |
| wolfSSL 5.9.1 (full --enable-all, dynamic; REOPEN — hardened 3-binary TLS fault gate + authorized CRL test-data regen) | +134 / -58 | 9 | Medium | SP Math + SAKKE AP44, TLSDESC crash in .so (AP54), pthread stack (AP14), compat ctx sizes, Morello LLVM -O2 miscompile of `wc_EncryptedInfoParse` fixed with optnone (AP77). **REOPEN hardened the fault gate**: the shipped strace gate covered ONLY `wolfcrypt/test/testwolfcrypt` (the crypto/compute unit test) and was BLIND to the capability-bearing TLS socket/handshake binaries (`testsuite/testsuite.test` = internal TLS client+server over loopback, `tests/unit.test`); now straces all three from the source root with the robust `SEGV_CPERR` matcher — **0 CHERI faults on the previously-ungated TLS paths** (no silent capability fault was hiding behind `make check`'s exit code). Also fixed a pinned-ref test-DATA time-bomb: `test_wolfSSL_CertManagerCRL`'s embedded DER CRL (`crl_buff`) had `nextUpdate` 2026-10-05 (expired; non-CHERI — 0 signals, fails identically on native), regenerated from the committed `certs/crl/crl.der` (CA-signed, `nextUpdate` Aug 2028 = signer `notAfter`), assertion unchanged. **21/21 (16 PASS + 5 external-interop SKIP, 0 FAIL, 0 CHERI faults), docker-revalidated** |
| OpenSSL 3.6.2 (scope-reduced: core libs+CLI, no QUIC/shared/AF_ALG/KTLS) — **SUPERSEDED, see MAXIMAL row below** | +16 / -2 (41-line patch) | 2 | Trivial | **This "trivial, 2-file" result was an artifact of a scope-reduced build** (`no-quic no-shared no-afalgeng no-ktls`) that sidestepped the real CHERI work, plus a hollow 3-CLI-command fault gate. REOPENED 2026-10-28 at maximal scope (next row). Original notes: musl `<linux/mman.h>` guard, AP52 ASN.1 PRIMITIVE NULL-check skip; 249/350 test files (77 skip), 0 CHERI faults |
| OpenSSL 3.6.2 MAXIMAL (QUIC + shared libs + AF_ALG + KTLS; no-asm) | +174 / -22 | 7 | High | Reopen of the row above. Real CHERI work surfaced only once the subsystems were re-enabled AND every test binary was fault-traced: AP01 QUIC CID-map hash/order (srtm/lcidm), AP78/AP15 AF_ALG kernel-AIO `aio_buf`, AP59 hashtable `CACHE_LINE_BYTES` capacity, AP52 refined (inline-value primitives only), AP16/AP12 radix test-harness operand alignment; bn_nist.c diagnosed no-fix (3.6.2 uses cap-safe C ternaries). **4531/4531 tests, 0 CHERI faults** over 6234 per-exec strace traces + glibc same-ref oracle |
| OpenSSL 4.1.0-dev (TLS+QUIC+FIPS) | +126 / -25 (254-line patch) | 4 | High | Custom `linux-aarch64-purecap` Configure target (bn_ops fix, no perlasm), musl `<linux/mman.h>` guard, ASN.1 PRIMITIVE NULL-check skip (NEW AP52), QUIC radix test-DSL operand alignment (AP16 write-side); 330/352 local + 345/378 fresh-clone test files, 4773 individual tests, 0 CHERI faults |
| ncurses 6.4 (REOPEN — full working port: shared + widec + C++ binding + progs + real-program harness) | +5 / -5 | 2 | Medium | Reopen of the hollow "library-only, 67-TEST" row (lessons below). Source stays near-CHERI-clean (same tiny patch: AP01/AP81 `test/ncurses.c` userptr int↔ptr round-trip via `uintptr_t` — matches the Linaro Morello `ncurses-morello` precedent — + AP07 `comp_parse.c` function-ptr hook `%#PRIxPTR`→`%p`); the newly-built C++ binding (cursesf/m/w/p, cursesapp) and widec `cchar_t` paths added **zero** new `-Wcheri`. The real work is PROCESS/BUILD: (1) the `--prefix=NONE` host-include-leak trap — ncurses's "checking if $CXX works" probe force-prepends `-I/usr/include` ahead of `--sysroot`, so the probe's `<stdlib.h>` resolves to host glibc, fails, and configure **silently** sets `CXX=""` → empty `c++/` compile command (`-DHAVE_CONFIG_H: not found`, Error 127); fixed with `--prefix=/morello/musl` (a non-NONE prefix skips the host-include probe — `--includedir` alone does NOT work). (2) Full-port CHERI config: `--with-tparm-arg=intptr_t` + `--with-abi-version=6` make `TPARM_ARG` a 16-byte capability so pointers survive tparm's hand-rolled varargs; `--enable-ext-putwin` gives an ABI-independent TEXT WINDOW dump (binary dump holds 16-byte caps); C++ binding builds shared under purecap via `-femulated-tls` + the exception-safe split. (3) HOLLOW→FULL harness: drive the REAL programs headlessly (tic self-compiles `misc/terminfo.src`; infocmp↔tic round-trip; tput/toe/tabs/clear; `test_tparm` intptr_t gate; demo_terminfo/termcap/list_keys/test_sgr/test_vidputs; `-V`/`-h` load-smoke over EVERY built progs/+test/ binary; c++/demo dynamic-load) under a strace gate matching BOTH hex `si_code=0x[abcd]` AND symbolic `SEGV_CPERR`, with a nonzero-count assertion. **117/117, 0 CHERI faults** (284 PIDs), docker-validated. Goes further than the Linaro Morello recipe (which disabled widec + C++). The prior "4-line / Low / 67-test" row was HOLLOW — libs-only build + a self-authored 67-`TEST()` C program + a hex-only `si_code=0x[acd]` gate blind to symbolic SEGV_CPERR |
| libucl 0.9.4 | +94 / -78 | 10 | Medium | Bundled uthash ptrdiff_t casts (AP01), ucl_object_t value union split into scalar/pointer unions (AP02), array iterator int-to-ptr (AP01); 8/8 tests, 0 CHERI faults |
| dtc v1.8.1 | +22 / -15 | 5 | Low | AP17 buffer overread in checks.c; AP01/AP03 PALIGN; AP07 format specifiers |
| FreeRTOS V11.3.0 (Posix_GCC demo — REOPEN: genuine counted/bounded two-gate harness, AMP enabled) | +711 / -42 | 8 | Medium | Source side stays easy (StackType_t widening AP13, alignment AP12, opaque-ID casts AP01). Medium is the HARNESS: the signal-driven POSIX simulator (SIGALRM tick @1000 Hz + per-switch SIGUSR1) **deadlocks under `strace -f`** (ptrace stops on every signal; no tick rate avoids it) → gate on the **fatal-signal property** (no SIGSEGV/SIGBUS handler ⇒ clean `exit(0)` over the full workload proves 0 faults) + a dedicated no-scheduler `freertos_smoke` as `smoke_command`. Enabling the AMP demo surfaced the real **AP05/AP16/AP34** capability-through-byte-ring bug (fixed with a general file-static side table, not a 2-element lookup) + an AP14-adjacent StreamBuffer margin bump (2→4). **26/26 checks, 0 CHERI faults, docker-validated**, deps:[]. The prior "+30/-9, 6 files, Low" row was the borderline-hollow version (time-capped strace gate, hand-mapped 25/25) |
| lz4 1.10.0 (re-port — full 22-case strace-gated suite) | +76 / -23 | 3 | Low-Medium | AP21 virtual base ptr (lz4.c compression), AP21/AP22 UNCOVERED sibling copies in lz4hc.c (sites 376/434/452/905/1075/2188 + LZ4MID) that a prior lz4.c-only port missed, AP11 sizeof(void*) test gate. 22/22 cases, 0 CHERI faults incl. Tier-2 hugefile pair (3 GB fast + 4.2 GB HC). Closes the prior port's tests_total=0 vacuous-green gap |
| zstd 1.5.7 (reopen — hollow port made genuinely comprehensive) | +576 / -259 | 15 | Medium | **AP21 canonical `baseAdj` transformation** (in-bounds base/dictBase + integer index-adjust across ~197 match-finder sites in all 5 compress finders + window/overflow helpers) — SUPERSEDES the original port's `address_set` virtual-base + 896 MB `ZSTD_CURRENT_MAX` cap, which silently DROPPED the external dictionary on full-buffer refPrefix/LDM (ratio→1.0x, 0 faults); removing the cap restores full windowLog-31 `--ultra --long`. AP80 large-cwksp `free` (`--max`/ldmHashLog≥29 → single ≥4 GiB alloc → `SEGV_CPERR` in musl `get_meta`) fixed with mmap/munmap backing. AP03/AP12 allocator. Decompress/legacy keep the narrower `address_set`. **1065/1065, 0 CHERI faults suite-wide (whole-suite strace gate), 1 honest memory-gated `--max` skip, 12/12 native-oracle byte-identical.** The original "completed" port was HOLLOW: a `-b1 -i1` smoke-only fault gate + "7/9 targets" hid thousands of real tests |
| Lua 5.4.7 | +48 / -11 | 4 | Moderate | Function ptr cast (AP01 variant), C89 flex arrays (AP23 x4), musl locale validation |
| Redis 7.4.9 (REOPENED — full working port, bundled purecap jemalloc) | 33-file patch | 33 | Medium | **8016/8016 tests, 0 CHERI faults** across the full 5-suite surface (runtest ± tls, moduleapi, cluster ± tls, sentinel, failover ± tls, logging). The raw COMPILE is easy (AP01 REGISTER_API macro, AP12 zmalloc PREFIX_SIZE, AP03 page-align, AP07 format, AP65 setproctitle, syscheck/memtest skip); the REAL work was (1) the **allocator** and (2) the **test harness**. musl-purecap mallocng loses a live small-chunk map entry under high-rate same-size churn (clients_index rax nodes) → SEGV_CPERR si_addr=NULL in `__libc_realloc`/`free`; probabilistic, churn-cumulative, UNCONFINEABLE by deselection (no redis-side fix) → **resolved by building redis's own bundled jemalloc 5.3.0 purecap** (backport of the `projects/jemalloc` fix set; `MALLOC=jemalloc`). Real CHERI bugs fixed: **AP31** liblzf uninit hash table (`INIT_HTAB=1`), **AP16** pqsort sub-cap-width swap granule, **AP49** client-cap-in-rax-key (key by address, carry cap as node DATA), **AP50** jemalloc provenance. Harness: `strace -D` (pid-transparent) + un-shim the pause_process/ptrace-timing suites; honest per-subtest skips for 16-byte-quantum frag-floor active-defrag + CHERI memory-threshold overshoots (native-je-oracle-proven). Dep: `projects/openssl` library port for BUILD_TLS=yes. The prior "416 tests / MALLOC=libc" row was HOLLOW (suite never ran — no tclsh in base) |
| sqlite3 3.53.0 | +114 / -59 | 20 | Medium | Sub-allocation alignment (ROUND8→ROUNDPTR), composite-expression rounding |
| sqlite3 3.53.2 (re-ported) — **SUPERSEDED, see reopen row below** | +41 / -18 | 3 | Low | `uptr` typedef fallthrough (AP01), ROUND8/ROUNDDOWN8 16-byte (AP12), mem1.c allocator header (AP36), SZ_VDBECURSOR alignment (AP37); compiles clean, crashes at runtime. **This "Low, 3-file" result was a HOLLOW port**: a 3-block heredoc SQL smoke harness that never built or ran `testfixture` / the upstream TCL suite. Reopened 2026-11-06 (next row) |
| sqlite3 3.53.2 (reopen — full `testfixture` + upstream TCL suite, double port with purecap Tcl 8.6) | +272 / -26 | 14 | Very High | Reopen of the hollow row above. Real test target is `testfixture` (links purecap Tcl 8.6 static + ~50 `src/test*.c` the amalgamation-only port never built) — a **double port** (Tcl + SQLite). **Shipped veryquick gate 329855/329868, comprehensive full suite 1021132/1021147, 0 CHERI faults across ~1.02M assertions**, resource-bounded + non-root + whole-suite strace gate + native same-ref oracle. Core: AP01/AP12/AP36/AP37 baseline alignment (3 files). Runtime: **AP81 address→capability provenance registry** (the dominant harness hazard — `test1/2/3/_blob/_malloc/_mutex/_quota.c`, null-DDC can't rebuild a pointer from a `"%p"` string), AP59 hand-rolled `printf %p` width-ternary desyncs the vararg cursor, AP16 `build.c` nested-parse save buffer alignment, AP37 in the bundled Tcl subtree (fixed inline in `build.sh`, not the app patch). AP50 `&15` masks verified-clean (no fault). zlib build-dep for `ext/misc/zipfile.c`. All 13–15 residuals oracle-proven non-CHERI (purecap 16-byte-pointer accounting/footprint divergences, run-as-root artifacts, musl message diffs); only wal64k+mmap1 deselected (musl mallocng purecap defect, AP80 family) |
| PHP 8.6.0-dev (re-ported 2026-05-15) | +166/-12 (415-line patch) | 9 | High | Zend allocator, XOR encoding, opcache serialization, prepare.sh re2c bootstrap |
| PHP 8.4.9 (FULL native runtime port) | +393/-19 | 20 | Very High | First WORKING native PHP: 10661/11737 tests, 0 CHERI faults, 0 SIGBUS. Systemic manual-suballoc carve-offset SIGBUS across ≥4 Zend sites (NEW AP67); WeakMap/weakref provenance via companion map, no DDC (AP15/AP01); packed-HashTable sentinel-reset (AP17); PS_USE_CLOBBER_ARGV cli_set_process_title (AP65); CHERI-safe XOR allocator (AP38), purecap fiber asm (AP10) |
| APR 1.7.6 (standalone) | +39 / -5 | 5 | Medium | Same core patterns as httpd+APR 2.x; standalone validates findings independently |
| httpd 2.5 + APR 2.x | +20 / -6 | 5 | High | APR types + APR_ALIGN_DEFAULT 8→16 + libtool-bin + two-tree git layout |
| httpd 2.4.67 + APR 1.x | +103 / -27 | 9 | High | Same APR core fixes (AP01/AP36), plus AP40 mod_auth_digest shm offsets, AP50 apr_hash.c provenance, AP01 in 4 httpd modules; 12/12 tests, 0 CHERI faults |
| httpd 2.4.67 full/DSO reopen (full module set + all 3 MPMs, real Perl Apache::Test under strace) | +156 / -29 | 13 | High | Reopen of the hollow "12/12" row above — now a genuine full port. **9459/9459 tests, 0 CHERI faults** (reproducible Docker), full ~89-module DSO server + all 3 MPMs. Built ON the 9-file APR/httpd baseline (AP01/AP36/AP50/AP40-RMM). New runtime work: **AP58** scoreboard `worker_score.tid` (`pthread_t` in MAP_SHARED → 0xd; store as `(apr_uint64_t)(ptraddr_t)`; resolves AP46 read side; live only under worker/event, not prefork), **AP59** `apr_snprintf.c` `%pT`/`%pt` thread-id formatters (`switch(sizeof)` matched neither case on purecap → silently printed 0; baseline fixed only `%p`). **AP54 COUNTEREXAMPLE/REFINEMENT**: real DSO works — all ~89 modules `dlopen` + serve 0 faults (event + prefork), no static fallback, no code change (httpd's hook/optional-function module ABI, not raw cross-module globals/TLS). Behavioral (non-CHERI): `apr_dso_sym` on a NULL handle returned APR_SUCCESS via `dlsym(RTLD_DEFAULT)` + musl's no-op `dlclose` → fixed to APR_ESYMNOTFOUND (fixes APR testdso). Real suite = separate-repo Perl Apache::Test (apache/httpd-tests), run non-root, orphan-reaper + skip-ceiling + count-based native-oracle xfail (141 pre-existing). AP40 proc_pthread serialization carry-forward stayed DORMANT (`APR_USE_PROC_PTHREAD_SERIALIZE=0`) |
| cFS (Bootes, 97dbe0ed) — FULL native WORKING port | +599 / -578 | 34 | High | First WORKING native NASA cFS: **2235/2235 tests, 0 CHERI faults** (T1 155 module coverage + T2 35 OSAL functional + T3 core-cpu1 boot with 2045 cfe assertions incl. SBSendRecv pointer-through-queue and ES MemPool). Two-stage CMake superbuild. AP05 mqueue→in-process condvar+ring-buffer queue (caps survive put→get; tasks are threads); AP12/36/37 REAL mempool 16-byte alignment floor at the allocator layer (BUS_ADRALN, not a CHERI si_code); AP14 purecap thread-stack 2x+64KB floor; NEW AP75 (CRC over own sealed .text → CHERISEAL 0xb), NEW AP76 (test backing storage sized 8B overrun by 16B cap store → 0xc); AP01/AP34 test-stub cap round-trips. Supersedes the prior cross-compile-only row |
| nginx 1.29.7 | 1631 ins / 185 del | 29 | Very High | MAP_SHARED everything (AP40, AP46-48) |
| nginx 1.30.2 (COMPREHENSIVE module set — http_v2/stream/mail/threads/realip, NO QUIC) | +2860 / -953 | 41 | Very High | COMPLETE offset conversion of the whole shm subsystem (slab/shmtx/pool/rbtree/queue + every zone consumer: limit_conn/limit_req, SSL session cache, OCSP stapling cache, proxy/file-cache keys_zone, upstream shared zone incl. dynamic-DNS resolve) via AP40/AP58 with a tag/bounds dual-context accessor; AP71 (relocate an in-zone callback/timer object to per-worker memory), AP72 (explicit `(prev,peer)` walk — `**pp` splice can't carry a re-derivation base). Plus non-shm bugs found ONLY via native oracle: AP73 (`uintptr_t` byte-pack drops bytes >64-bit word), AP74 (`sizeof(size_t*)` vs `sizeof(size_t)` stride), AP59 (HPACK `#if (NGX_PTR_SIZE==8)` picked the 4-byte accumulator-write path → silent HTTP/2 header corruption), AP47 (script-VM `codes` cross-realloc rebase), and AP48/tries `peers->next` re-derive. ENTIRE `src/stream/` ported as a twin of the committed `src/http/` side (not new research). **The shm-only recipe's smoke-only strace gate falsely reported "0 faults" — the full suite + native oracle found FOUR real CHERI faults it never exercised.** 413/413 (CHERI_PIT contract), 0 CHERI faults; suite Files=512/Tests=6056, ~408 passed / ~100 env-skipped; 5 allowlisted non-passers all native-oracle-proven non-CHERI (ABI pool floor x2, TPROXY env x2, a parallel-load timing flake) |
| CPython 3.15.0a6 (re-validated 2026-05-06) | +439 / -61 (1150 patch lines) | 37 | Very High | Allocator + compiler + GC + eval + bundled-lib AP49 (expat, _sre) + AP50 + musl `pthread_t self` shadow; 66/70 PASS, 9926 individual tests, 0 CHERI faults |
| CPython 3.13.3 (full working port — reopened from a hollow wip) | ~42 files (cherilinux.patch) | 42 | Very High | **Full ~470-module suite, 0 PORT-CAUSED CHERI faults** (468/512; residue all non-port). Self-hosted build; AP12 allocator/specializer, AP37 dict/dtoa alignment, AP54 cross-module dlopen CHERITAG via all-static modules, AP50 provenance, AP49 bundled-lib. **ctypes + multiprocessing/_posixshmem RESTORED** (purecap libffi CHERI fork built inline in build.sh). Dominated by **NEW AP81** — on this null-DDC target every integer-rebuilt pointer is untagged: ctypes `CDLL._handle` threaded as a `PyCapsule` (one fix cleared ~20 `test_ctypes` submodules), `pthread_t` via an `ident→handle` companion map (AP15). Residue: **NEW AP82** libffi closures + variadic (BLOCKED-ON-DEP, 16, inline in build.sh), **NEW AP83** perf trampoline needs Executive (platform-disabled), AP81-fundamental bare-int-address ctypes APIs (5, deselection-proven). The wip "66/76, 0 faults" was hollow — a curated sliver + a fail-stop runner that undercounted (saw 28 where 48 existed) |
| PostgreSQL 19dev | +3,759 / -1,346 | 103 | Extreme | Datum=uintptr_t, ShmemPtr offsets (~50 files), MAXIMUM_ALIGNOF=16 sed fixup, static extension registry, AP49/AP50 |
| PostgreSQL REL_18_4 (CLIENT-ONLY: libpq + psql + all src/bin tools) | +40 / -0 | 3 | Low | CHERI-clean by design (same archetype as curl client); only change is a musl `<linux/fs.h>` `__has_include` + FICLONE fallback guard (portability, NOT a CHERI AP). 23 purecap client binaries, 10/10 client smoke tests, 0 CHERI faults. **Superseded**: folded into the boot-milestone `postgres` deliverable below (the server build produces the same client artifacts; its FICLONE guard subsumes this one, and its test.sh retains the client smoke gate), so this is no longer a separate project |
| PostgreSQL REL_18_4 (FULL SERVER — earlier whole-subsystem attempt) | — | 56 | Stalled | Backend stores raw pointers pervasively in `MAP_SHARED` (AP40/AP58). Hardware probe proved MAP_SHARED cannot carry capabilities at all (AP58). A 56-file whole-subsystem offset-from-base conversion clean-built purecap but held the runtime fault metric flat at ~25 for 11 cycles. Superseded by the per-field boot-milestone effort below, which showed the apparent "unbounded tail" was actually bounded (and partly build-artifact noise) |
| PostgreSQL REL_18_4 (FULL SERVER — **FULL pg_regress suite, 229/231, 0 CHERI faults**) | 121 files, +4073/-1412 | 121 | Extreme | **A full working purecap PostgreSQL server.** The COMPLETE upstream `pg_regress` suite — all 231 tests of `parallel_schedule`, nothing skipped, no `.out` file edited — runs against a real multiuser postmaster at **229 ok / 2 not ok with ZERO CHERI faults**, reproducibly from a fresh clone in docker on the lean base (`build_rc=0`, `test_rc=0`; 243/245 total gated stages = 4 multiuser server + 231 pg_regress + 10 client smoke). Supersedes the multiuser and boot rows at the SAME pinned ref. The CHERI-fault frontier is EXHAUSTED (last fault: `LogicalRepWorker.proc`, AP40). **NEW AP66** — MAXALIGN conflates allocator alignment (16, must hold a capability) with tuple/page LAYOUT alignment (8, never holds one); no fault of ANY kind, only up to 73% index bloat that surfaces as changed query plans. **AP59 landmark**: the port's own `ac_cv_alignof_double=16` workaround was both unnecessary and the dominant root cause of ~55 of 71 baseline failures (silent catalog wrong answers). Also AP12/AP16 (indirect-TOAST capability memcpy'd to an unaligned `p+2`), AP50 (abbreviated keys sized by `SIZEOF_DATUM`; a 127-bit shift + a 10-byte OOB read), AP04/AP39 (`TYPALIGN_CAP` for 16-byte by-value types), AP40 (last fault). Correctness cross-checked against a **non-CHERI reference build of the same ref** (231/231) whose page counts the purecap cluster now matches EXACTLY. 2 documented Known Limitations: `type_sanity` (hard-coded `typlen IN (1,2,4,8)`), `vacuum` (needs 8-byte *page item* alignment) |
| PostgreSQL REL_18_4 (FULL SERVER — MULTIUSER milestone, **SUPERSEDED** by the row above) | 83 files, +3458/-1325 | ~83 | Extreme | First CHERI purecap PostgreSQL SERVER to run a live multiuser postmaster: `pg_ctl`-started postmaster reaches "ready to accept connections", serves **concurrent** psql sessions + **parallel query**, and passes a **core-datatype pg_regress subset (19 tests incl. TOAST)**, 0 CHERI faults throughout. Extends the boot milestone (initdb + `postgres --single`) at the same pinned ref via 8 new frontier fixes on top of the ~76-file offset-from-base rework. New: **AP65** (flat argv/environ clobber for process title, PS_USE_CLOBBER_ARGV → PS_USE_NONE, 0xc). Landmark reuse: AP40/AP60 (parallel-DSM leader PGPROC + shm_mq via sh_ptr; AIO worker-slot latch), AP46 (typcache SharedRecordTableKey dshash DSA copy stores scalar not cap), AP49 (DatumGetEOHP re-derive from tagged datum), AP22/AP41 (TOAST slice-dest pointer-arith overshoot clears tag), AP58 (io_method=sync — cross-process iovec cannot cross StoreCap-less shmem). The parallel-query DSM proved a FINITE cluster, not the AP58 unbounded tail. This is the canonical `projects/postgres` deliverable: 33 test stages (4 multiuser server + 19 pg_regress + 10 client), 25 purecap binaries verified, 0 CHERI faults. OUT OF SCOPE: the full 231-test pg_regress suite (a tractable per-test tail remains, next: `name[]` array-element Datum provenance) |
| PX4-Autopilot (SITL/POSIX) | +281 / -50 | 23 | High | First robotics/flight-control port. CMake gold→lld guard, CHERI toolchain file + new cheri.px4board, selective submodule init, CDev ioctl ABI uintptr_t (AP78; labeled AP04 at the time), prctl thread-naming (AP79), poll EFAULT syscall-restart guard (AP51); 12/15 systemcmds (3 env-excluded), 0 CHERI faults |
| PX4-Autopilot v1.16.2 (re-port) | +90 / -13 | 13 | High | Re-port to v1.16.2 baseline (54f0455f). Same core patterns (AP78 ioctl width — labeled AP04 at the time, AP51, gold-lld, prctl/AP79). New: musl missing `asm-generic/termbits.h` fallback defines, SPI ioctl platform guard, CMSIS_5/GYRO_FFT disable, explicit `-lc++ -lc++abi -lunwind` for CMAKE_CXX_COMPILER_WORKS; 12/15 systemcmds, 0 CHERI faults |
| PX4-Autopilot v1.17.0 (fresh port, current recipe) | +193 / -25 | 27 | High | Fresh port at v1.17.0 (d6f12ad1). The two rows above are historical records of earlier PX4 ports. **Full upstream SITL harness + `i2c_spi_cli`: 29/29, 0 CHERI faults**, no env-excluded tests (earlier ports: 12/15). AP78 ioctl chain completed (`device::CDev` re-declaration, overriders, `orb_check`/`orb_get_interval` casts that earlier ports missed), AP01 ioctl pointer args, AP51, NEW AP79 (musl self-thread naming EFAULT, 10 sites). Dynamic link + `-rpath /morello/musl/lib` so `dyn` dlopens a `.px4mod`; `-DUSE_LD_GOLD=OFF` (no gold hunk); `-idirafter /morello/usr/include` (no pasted UAPI defines); CONFIG_I2C/SPI with empty bus tables; NOLOCKSTEP; GYRO_FFT kept |
| ArduPilot Copter-4.6.3 (SITL — reopen, full gtest suite + bounded pymavlink SITL autotest, DYNAMIC) | +316 / -69 | 16 | Very High | Reopen of the hollow row below — now a genuine full working port. **861/861 gated gtest cases, 0 CHERI faults (unit-suite=0, autotest=0), 0 regressions vs a native gcc same-ref oracle, docker-validated.** Six DYNAMIC purecap vehicles; the build was switched `-static`→dynamic to enable **AP_Module (`dlopen`)** + networking via the **SITL host-socket backend** (no lwip; `AP_NETWORKING_NEED_LWIP` false for SITL). **NEW AP87** — ArduPilot relies on a `calloc`-backed zeroing `operator new` so unset pointer members read NULL; the morello board had dropped `-Wl,--wrap,malloc`, leaving `c++.o` with a dangling `__real_malloc` → linker EXCLUDED the TU → libc++abi's weak NON-zeroing `operator new` → every uninitialised ptr member held untagged garbage → `SEGV_CPERR` in dtors/`free` (moving-target; only the pymavlink-poked autotest reproduced it; fixed WHOLE-CLASS by relinking the strong calloc `operator new` via `env.LIB` + `-Wl,-u,_ZnwmRKSt9nothrow_t`). AP43 EKF_Buffer uninit `buffer`, AP59 `%p` vararg width, AP01/AP02/AP03 AP_Param char*+offset, AP12 PACKED, AP11/AP17/AP80-family CHERI-UB test fixes. **AP54 de-risked**: dlopen under musl purecap DYNAMIC works (valid tagged handle, fn+global dlsym) — AP_Module clean, matching the httpd DSO refinement; a `-static` musl binary links dlopen but returns NULL at runtime. AP16/AP46 param_save ring suspected but DISPROVEN (16-aligned 32-byte slots, musl memcpy tag-safe). HARNESS: `FAULT_RE` must match `SEGV_CPERR` (numeric-only was blind). `accepted_residual=13` (7 AP49 AP_Param `-Wcheri-inefficient` + 4 AP15 SIM spidev `__u64` + 2 AP01 Lua, all benign/out-of-scope, from a CLEAN build; incremental masked them). The prior "6/6, 0 faults" row was HOLLOW — ELF purecap-flag checks on the 6 vehicle binaries, not test cases; `./waf tests` built-but-never-ran the gtest suite |
| ArduPilot Copter-4.6.3 (SITL — original, **HOLLOW**, superseded) | +172 / -58 | 9 | High | Second robotics/flight-control port (waf build system). AP_Param ptrdiff_t→char* pointer arithmetic overhaul (AP01/AP02/AP03), PACKED struct alignment (AP12), morello waf board class (extends SITL_static, custom toolchain), `--wrap,malloc` removal (later shown to be what DROPPED the operator-new TU — see AP87 in the reopen row above), musl `asm/ioctls.h` guard, CHERI-detected test UB fixes; recorded "6/6 vehicles, 0 CHERI faults" but the gate was ELF-flag checks, not test cases |
| Ruby 3.5-dev (miniruby works, full ruby partial) | +1,631 / -185 (3,063-line patch) | 30 | Very High | First language-runtime port introducing AP53. VALUE via `unsigned __intcap` macro layer (AP15), centralized GC page-derivation helper `cheri_rederive_obj` (AP53 NEW) across ~15 GC entry points, `bits_t`/`BULK_LEAD_WORD_T` = uint64_t (AP32 ext), String heap.ptr bounds narrowing (AP17), worker-thread machine.stack_start widening, posix_memalign heap pages, shape_id split from RBasic.flags (AP33), `--disable-yjit/zjit` (no Morello Rust target), baseruby 3.1.7 source-built. miniruby smokes 0 CHERI faults; full ruby blocked at enc.mk generation. |
| Ruby 3.4.9 (FULL interpreter + full GC incl. compaction) | +1,165 / -148 | 54 | Very High | First COMPLETE CRuby purecap port: full `ruby` (not just miniruby) with mark-sweep AND the compacting/moving GC. VALUE=`unsigned __intcap` macro layer (AP15/AP01/AP50), USE_FLONUM=0, JIT + all native extensions disabled, coroutine=pthread (AP10). The AP53 page-wide GC discipline was reworked into the **slot-bounds discipline (NEW AP61)** — page-wide object caps defeated per-object safety and masked the `test_ast` fstring UAF as silent corruption. Heap pages became untrimmed **mmap reservations (NEW AP62)** because PCuABI reservations are immutable (posix_memalign pages can't be `mprotect`'d) — the read-barrier prerequisite that then made the **moving GC correct with slot-bounded forwarding (NEW AP64)**. Byte-precise CHERI malloc exposed a conservative-scan tmpbuf over-read (**NEW AP63**). Also poll/ppoll EFAULT retry (AP51), `j`/`J` pack width (AP01), fstring hash consistency (AP31). **Re-validated in-image (docker build on lean base)**: 920/920 test-all files, 26573/26823 tests, 0 worker crashes, 0 CHERI faults incl. GC.compact / verify_compaction_references. Re-validation also fixed the committed `test.sh`, which had silently not run the suite in the shipped image (build-root/`.ext/common` load path + `RUBY=<build>/ruby` — a harness bug, not a CHERI fault; see the 3.4.9 lessons). |
| Qt Base v6.11.1 (core-only, shared libs, `-O1`) | +825 / -64 | 61 | Very High | First large C++ **framework** port. libQt6Core + moc/rcc/uic, all `EF_AARCH64_CHERI_PURECAP`; **203/213 corelib tests, 0 CHERI faults** (the 10 residuals are all external toolchain/libc++/musl defects, fully classified). Single-capability `QTaggedPointer` with the tag in the address component (AP15/AP58); `std::atomic<struct>` strips the tag → `std::atomic<void*>` (AP15); `QVersionNumber` SBO byte-pack through `__intcap` garbles >7-segment versions (AP02); `q_rotate` element-granularity to keep tags (AP05); strip clang's `__capability` from QMetaType names (AP07); musl `__cxa_thread_atexit_impl` shim + static-into-exe libc++abi (AP54); musl `pthread_getname_np(self)` EFAULT → `PR_GET_NAME` (AP79); purecap 2× thread stack for the recursive JSON parser (AP14/AP70); 16-byte pointer-atomic probe-gating (AP11); AP49/AP57. **Whole project forced to `-O1`** — Morello LLVM 1.9 pervasively miscompiles Qt at `-O2` (69 corelib tests; pervasive form of AP77). Residuals: shared-Qt libc++abi exception-RTTI vtable-bounds (AP54 corollary, repro `exc.cpp`); libc++ `__tree` AP69; **NEW AP80** musl mallocng ≥ 4 GiB `free()` defect (repro `musl-free-4gib.c`, 4 tests); + env/upstream non-CHERI |
| MicroPython v1.29.0-preview (unix port, REPR_A) | +511 / -34 | 19 | High | **934/934 tests, 0 CHERI faults, 0 SIGBUS, 0 cores** (3 consecutive runs; skip count unchanged at 179). Supersedes an earlier 878/932 entry whose recorded metrics were false. REPR_A (`mp_obj_t` = `void*`) is the correct representation — REPR_D needs a DDC and musl purecap's is NULL. The difficulty is the INTEGER type: `mp_int_t` is `intptr_t` is `__intcap`, 16 bytes of storage but 64 bits of value (**NEW AP68**, the systemic form of AP55) — ~25 tests silently wrong with no diagnostic; fixed by a value-width `MP_INT_BITS` macro, NOT by retypedefing the word (measured: `MP_INT_TYPE_INT64` gives 208 capability-misuse warnings and 567/341 with BUS_ADRALN). Conservative GC stack scan re-derived from CSP, not `&jmp_buf`/DDC (**NEW AP69**, 12 tests). `uctypes`/`struct` int↔ptr laundering fixed with an AP15 provenance registry `py/cheriprov.c` (16 tests). CHERI exposed an **upstream** thread stack-limit data race (**NEW AP70**). Also AP03, AP10 (NLR setjmp), AP11, AP50. 98 `-Wcheri-provenance` warnings are INHERENT to REPR_A — do not "fix" them |
| jemalloc 5.4.0 (faithful purecap allocator — static + shared lib, in-tree suite) | +409 / -60 | 24 | Medium | First standalone memory-allocator port (a dependency provider, `kind: library`). **146/146 real tests, 0 CHERI faults, bounds narrowing SHIPPED** (not just a functional port); native glibc same-ref oracle (112/0/27) classified every fail. The DOMINANT pattern is AP59/AP68: `LG_SIZEOF_PTR==4` (16-byte cap) misused as a proxy for the 8-byte `size_t`/48-bit VA width across `SC_PTR_BITS`/`SC_LARGE_MAXCLASS` (→ size-class loop toward `2**126` = **pre-`main()` INIT HANG**), `ffs_zu`/`fls_zu`, prng 128-shift UB, the U64-atomics gate, and test strides that underflow to 0 (99%-CPU hangs) — fixed with a value-width split (`TEST_LG_SIZEOF_WORD`) and the config-macro-keyed `#error` guards (**NEW: `-MM` dep-pass must key on `LG_SIZEOF_PTR`, not `__CHERI_PURE_CAPABILITY__`**). **NEW AP84** — musl offsets a 16-byte-aligned `__thread tsd_t`'s runtime TLS image +16 (TCB-gap defect; first `malloc` CHERITAG) → `force_tls=0` pthread TSD backend. **NEW AP85** — faithful narrowing conflicts with `xallocx` in-place GROWTH (monotonic caps + size_t return can't widen) → `xallocx` declines growth, callers fall back to `rallocx`; zero test weakening. AP62 retain was gated off under purecap → extent-corruption CHERIBNDERR; enable retain + `--disable-dss` (musl no-`brk`). AP50 real allocator bug: `edata_cmp_summary_encode` OR dropped `sn` into a capability addr → wrong extent chosen. AP15/AP01 rtree compact-leaf + rb.h color-bit forced to the non-compact capability-preserving path. AP56 narrow-to-usable keeps `malloc_usable_size` in-bounds; AP12 test alignment `<16`; AP17 one-past-nul read in the test JSON tokenizer (exposed by narrowing). AP08 dlsym inerted via `--disable-lazy-lock` + musl host. Known limitations (documented, not faults): HPA disabled under purecap (`hpa_supported()` AP59 proxy), `xallocx` in-place grow (AP85) |

## Key Project Lessons

### Projects that port easily
- **Well-structured code** with clean abstraction layers needs minimal changes (FreeRTOS kernel: 0 core changes)
- **Integer-offset-based** APIs are naturally CHERI-safe (dtc's FDT, xxHash, zlib)
- **No custom allocators, no pointer bit-tagging, no union type-puns** = near-zero effort (curl, libsodium, zlib)
- **Typed pointer stores + integer-only arithmetic** = **compile**-clean even at scale: 0 CHERI warnings at 600K LOC (OpenSSL) / ~130K LOC (OpenSSH 9.9p1, 1 source change). But compile-clean ≠ runtime-clean once optional subsystems are on: OpenSSL's maximal 3.6.2 port still compiled with 0 CHERI warnings yet needed 7 runtime fixes (+174/-22) in QUIC/AF_ALG/hashtable/ASN.1/test-harness — the core crypto is clean; the subsystems around it are where the CHERI work lives.

### Common hard patterns
- **MAP_SHARED memory**: All pointer fields must become integer offsets (nginx 1.29.7 ~29 files full conversion, nginx 1.30.2 27 files — a COMPLETE offset conversion of the whole shm subsystem + every zone consumer, 176/493 tests 0 faults, PostgreSQL ~40+ files)
- **Kernel IPC carrying pointers**: Must be redesigned to user-space ring buffers (cFS)
- **Fundamental tagged-union types** (`Datum`, `TValue`, `mp_obj_t`): Changing to `uintptr_t` has massive ripple effects; `void*`-based representations (MicroPython REPR_A, Lua TValue) are easier than nanboxing (REPR_D, which needs an authority capability to rebuild a pointer — musl purecap's DDC is NULL). But the word type must then STAY capability-typed, which makes every `sizeof(word)*8` a silent value-width bug (AP68) and makes the resulting `-Wcheri-provenance` warnings inherent
- **Custom allocators**: Alignment 8→16, plus XOR encoding, bin sizes, metadata layout
- **Libtool strips `-static`**: Use `-all-static` instead when static linking is explicitly needed (PHP, httpd)
- **Extension modules via dlopen**: musl purecap dynamic linker fails to tag cross-module symbol references **only when a plugin touches the main binary's `__thread`/cross-module globals directly** (CPython, PHP) → build those extensions as static/built-in (AP54). This is NOT a blanket "DSO is unusable" rule: Apache httpd's 2.4.67 full/DSO reopen ran ~89 `dlopen`'d modules with **0 CHERI faults and no static fallback**, because its module ABI routes cross-module access through a registered hook/optional-function table rather than raw cross-module symbols. Check *how* modules reference each other before forcing static linkage.

### General observations
- CHERI finds **real bugs** latent on conventional hardware (buffer overreads, uninitialized pointers)
- Most ports: 5-15 files, surgical changes of a few lines each
- **Subobject-safe bounds** reveal additional patterns (C89 `[1]` arrays, union member access)
- **Always run the project's own test suite** — "doesn't crash" is not enough
- **Output flushing**: `fflush(stdout)` after status messages when running under `timeout`
- **Anti-pattern scanner false positives**: `uintptr_t` casts preserve capability tags on CHERI — distinguish `uintptr_t` (safe) from `uint64_t`/`unsigned long` (unsafe) when scanning for AP01/AP03
- **Crypto libraries with integer-only constant-time ops** are inherently CHERI-safe for those code paths (libsodium, OpenSSL `constant_time.h`); only pointer-typed cmov/cswap triggers AP44 (wolfSSL)
- **Re-ports to newer baselines confirm pattern stability.** PX4-Autopilot was re-ported from fd50e04a to v1.16.2 (54f0455f) with the same core anti-patterns (AP78 ioctl width, then labeled AP04; AP51) in the same files. A third port to v1.17.0 (2026-10) reached 29/29 of upstream's own SITL harness after closing ioctl-chain sites that both earlier ports missed. Patch shrank 68% (+90/-13 vs +281/-50) because generated artifacts moved to the build script. CPython was similarly re-validated across baselines. **Lesson: a known-good CHERI patch recipe is reusable across upstream baselines, but always run a `-Wcheri-*`-driven sweep for new code that appeared between baselines.**

### zlib 1.3.2 lessons (zero-modification CHERI purecap port — integer-heavy compression library)

- **Result**: 0 files changed, 0 insertions, 0 deletions vs upstream
  baseline `da607da739fa6047df13e66a2af6b8bec7c2a498` (v1.3.2). Build
  clean with zero CHERI warnings under the full purecap flag set
  (`-Wcheri -Wcheri-capability-misuse -Wcheri-provenance`). Static
  library `libz.a` and two test binaries (`example`, `minigzip`)
  verified `EF_AARCH64_CHERI_PURECAP`. **2/2 tests PASS (`example`
  program + `minigzip` round-trip), 0 CHERI faults** under strace.
  Difficulty **None** -- compiles and passes all tests unmodified.
  Already part of CheriBSD base system in purecap mode.
- **Validates the "integer-heavy compression library" archetype.**
  zlib's core compression/decompression algorithms (`deflate.c`,
  `inflate.c`, `trees.c`, `adler32.c`, `crc32.c`) operate almost
  entirely on integer arithmetic -- hash-chain indexing, bit-stream
  manipulation, checksum computation. Pointer usage is limited to
  typed `Bytef*` (= `unsigned char*`) buffer traversal with standard
  `memcpy`/`memset` patterns. No pointer-to-integer casts, no custom
  allocators (uses libc `malloc`/`free` by default), no union type-puns
  on pointer fields, no MAP_SHARED usage, no pointer bit-tagging.
  **Design archetype: a compression library whose core operates on
  integer streams through typed byte-pointer traversal is CHERI-
  compatible by construction.**
- **`gzprintf()` K&R fallback self-disables via `sizeof(int) !=
  sizeof(void*)`.** `gzwrite.c` contains a `sizeof(int) !=
  sizeof(void *)` guard (line 527) that disables the non-stdarg
  `gzprintf()` fallback path on CHERI purecap (where `sizeof(int) = 4`
  and `sizeof(void*) = 16`). This guard returns `Z_STREAM_ERROR`
  immediately for the K&R path, routing all callers through the
  stdarg-based `gzvprintf()` / `gzprintf()` path used by all modern
  compilers. This is intentional upstream behavior -- not a CHERI bug
  but a correct self-defense mechanism. **Reusable observation: some
  projects use `sizeof(int) != sizeof(void*)` or similar type-width
  guards to disable legacy code paths. On CHERI these guards fire more
  aggressively (because `sizeof(void*)` jumps from 8 to 16), which is
  usually the correct behavior -- verify that the fallback path is
  acceptable before treating it as a bug.**
- **`(z_size_t)buf & 7` alignment check is safe.** `crc32.c` contains
  `(z_size_t)buf & 7` to check buffer alignment for optimized CRC
  computation. On CHERI, `z_size_t` is `size_t` (8 bytes), so this
  cast truncates the 16-byte capability to an 8-byte address. However,
  the result is used only for a bitmask check (no round-trip back to a
  pointer), so no capability tag is destroyed and no CHERI fault
  occurs. **Same safe pattern as xxHash's `(size_t)ptr` alignment
  checks -- address extraction for bitwise testing without pointer
  reconstruction is harmless on Morello.**
- **Custom (non-autoconf) configure script with env var overrides.**
  zlib uses its own configure script (not autoconf) that reads `CC`,
  `CFLAGS`, `LDFLAGS`, `AR`, and `RANLIB` directly from environment
  variables. Running `./configure --static` with the Morello purecap
  toolchain flags generated a correct Makefile on first attempt. No
  `ac_cv_sizeof_void_p=16` override needed (not autoconf). No CMake
  toolchain file needed (not CMake). **Reusable pattern: projects with
  custom configure scripts that simply read `CC`/`CFLAGS`/`LDFLAGS`
  from the environment are the simplest build integration -- even
  simpler than autoconf or CMake, because there are no configure checks
  to work around.**
- **No dependencies beyond the musl sysroot.** zlib depends only on
  libc (`malloc`, `free`, `memcpy`, `memset`, stdio). No Docker
  packages needed beyond the base `cheri-linux` image.
- **Reusable lessons:**
  1. Integer-heavy compression libraries (zlib, xxHash, lz4 core) with
     typed byte-pointer buffer traversal are inherently CHERI-compatible.
     The port effort is zero or near-zero. However, compression
     libraries with virtual base pointer patterns (lz4 compression
     engine, AP21) are a separate category -- check for
     `base = source - offset` patterns.
  2. Projects already in CheriBSD base or ports (unpatched) are
     confirmed CHERI-clean. Always check CheriBSD before starting.
  3. `sizeof(int) != sizeof(void*)` guards that disable legacy code
     paths fire more aggressively on CHERI. Verify the fallback
     behavior is acceptable -- it usually is.
  4. Custom configure scripts with env var overrides are the simplest
     build integration path for CHERI purecap -- no configure-cache
     workarounds, no toolchain files, no build-system patches.

### xxHash 0.8.3 lessons (zero-modification CHERI purecap port — canonical baseline)

- **Result**: 0 files changed, 0 insertions, 0 deletions vs upstream
  baseline `e626a72bc2321cd320e953a0ccf1584cad60f363` (v0.8.3).
  `xxhsum` CLI and `libxxhash.a` build clean with zero CHERI warnings
  under the full purecap flag set. **6/6 `make check` tests PASS,
  0 CHERI faults** under strace. Difficulty **None** — compiles and
  passes all tests unmodified. CheriBSD ports also ships xxHash
  (v0.8.2) unpatched.
- **Validates the "integer-offset-based APIs are naturally CHERI-safe"
  pattern.** xxHash's public API accepts `(const void* input,
  size_t length)` and internally performs pure integer arithmetic on
  the data read through typed pointers. No pointer-to-integer
  round-trips, no custom allocator tricks, no union type-puns on
  pointer fields. This is the design archetype that makes a library
  CHERI-compatible by construction.
- **16 latent anti-pattern instances (AP03, AP11, AP12) work correctly
  on Morello.** The source contains 11 AP03 instances (pointer-to-
  `size_t` casts for alignment arithmetic/asserts), 4 AP11 instances
  (`sizeof(void*)` comparisons), and 1 AP12 instance
  (`XXH_alignedMalloc` custom allocator). None produce CHERI warnings
  or runtime faults because: (a) Morello user-space addresses fit in
  48 bits so truncation to `size_t` (8 bytes) does not lose address
  bits; (b) the AP11 sizeof comparisons take the correct code path
  (64-bit) even when `sizeof(void*) == 16`; (c) the custom allocator
  alignment arithmetic produces correct results with the 48-bit
  address assumption. These are latent concerns for hypothetical
  systems with >48-bit virtual addresses, not runtime bugs on Morello.
- **Build system: Makefile with env var overrides, DISPATCH=0.**
  xxHash's Makefile accepts `CC`, `CFLAGS`, `LDFLAGS` as environment
  overrides. Set `DISPATCH=0` to disable x86 SIMD dispatch (irrelevant
  on aarch64). No autoconf, no CMake, no configure script — the
  simplest possible build integration for CHERI purecap.
- **Reusable lessons:**
  1. A hashing library with `void* + size_t` APIs and pure integer
     arithmetic internals is inherently CHERI-compatible. When
     evaluating a library for CHERI portability, check the public API
     surface first: if it never exposes or stores pointers beyond the
     input/output buffers, the port will likely be trivial.
  2. Latent AP03 alignment casts via `(size_t)ptr` work on Morello
     because user-space addresses fit in 48 bits. This is **not** a
     guarantee on all CHERI implementations — `ptraddr_t` and
     `__builtin_align_up/down` are the correct idioms. Do not treat
     xxHash's zero-change result as evidence that AP03 patterns are
     universally safe.
  3. A zero-modification port is the ideal baseline for validating the
     CHERI porting workflow itself (build scripts, Dockerfile,
     verification checks, test harness).

### libsodium 1.0.22 lessons (zero-modification CHERI purecap port — first trivial-difficulty crypto library)

- **Result**: 0 files changed, 0 insertions, 0 deletions vs upstream
  baseline `77e1ce5d6dee871c49ef211222ba18ef0c486bda` (tag: 1.0.22-RELEASE).
  Build clean with zero CHERI warnings. Static library `libsodium.a`
  verified `EF_AARCH64_CHERI_PURECAP` on all object files. **101/101
  `make check` tests PASS, 0 CHERI faults** under strace across 30+
  representative test binaries. Difficulty **None** — compiles and
  passes all tests unmodified.
- **Anti-pattern scanning false positives — `uintptr_t` preserves
  capability on CHERI.** The scout identified 5 apparent anti-pattern
  sites: 4 AP01 (overlap detection via `uintptr_t` comparison in
  `crypto_secretbox_easy.c` and `secretbox_xchacha20poly1305.c`) and
  1 AP03 (page alignment via `uintptr_t` cast in `utils.c`). All are
  false positives. On CHERI purecap, `uintptr_t` is `unsigned __intcap`
  (128-bit capability) — casts to and from `uintptr_t` preserve
  capability tags and provenance. The overlap detection pattern
  `(uintptr_t)a > (uintptr_t)b` is safe because it operates on
  full capabilities, not truncated addresses. The alignment pattern
  `(uintptr_t)ptr & ~mask` is safe for the same reason. **Critical
  distinction: `uintptr_t` (16 bytes, capability) vs `uint64_t` /
  `unsigned long` (8 bytes, integer) — only the latter destroys
  capability tags. Anti-pattern scanning tools must distinguish
  between these types to avoid false positives.** This is the most
  important lesson from the libsodium port: not every pointer-to-
  integer cast is an anti-pattern on CHERI.
- **Crypto constant-time operations are inherently CHERI-safe when
  operating on integer types.** libsodium uses branchless
  conditional-move (cmov) and conditional-swap (cswap) operations
  throughout its crypto primitives for side-channel resistance.
  These operations apply bitwise masks (`& mask`, `| mask`, `^ mask`)
  to select between values in constant time. Because libsodium
  applies these operations exclusively to integer types (`uint32_t`,
  `uint64_t`, `unsigned char`) and never to pointer types, AP44
  (constant-time pointer-select) is not exercised. **Design
  archetype: a crypto library that keeps constant-time operations
  on integers and never performs constant-time pointer selection is
  CHERI-safe by construction for those code paths.** Contrast with
  wolfSSL, where SP Math and SAKKE perform constant-time pointer
  selection and require `__builtin_cheri_address_set()` rewrites.
- **`--disable-asm` provides clean C fallbacks.** libsodium ships
  architecture-specific assembly (x86 SSE/AVX, ARMv8 NEON) for
  performance-critical primitives. The `--disable-asm` configure
  flag selects portable C implementations for all primitives. These
  C fallbacks compiled clean with zero CHERI warnings on Morello.
  **Reusable pattern: crypto libraries with `--disable-asm` flags
  that provide complete C fallback implementations are the easiest
  path to CHERI purecap — the C code is typically more
  capability-clean than hand-written assembly.**
- **Autotools with `ac_cv_sizeof_void_p=16` works smoothly.** The
  standard autotools configure override set
  (`ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8`)
  with `--host=aarch64-linux-musl` produced a working build on first
  attempt. Combined with `--disable-shared --enable-static
  --disable-asm --disable-ssp --disable-pie --with-pthreads
  ac_cv_header_execinfo_h=no`, the build completed with no libtool
  issues and no configure failures.
- **Libtool `--target` and `-rtlib` passthrough fix required.** The
  libtool script generated by configure stripped
  `--target=aarch64-linux-musl_purecap` and `-rtlib=compiler-rt` from
  link commands. Fix: the build script patches libtool after configure
  to add these flags to the passthrough whitelist. Same mitigation as
  wolfSSL and other autotools projects.
- **No dependencies beyond the musl sysroot.** libsodium has no
  external dependencies — all crypto primitives are self-contained.
  No Docker packages needed beyond the base `cheri-linux` image.
- **Reusable lessons:**
  1. `uintptr_t` (= `unsigned __intcap` on CHERI) preserves capability
     tags on cast to/from pointers. Code using `uintptr_t` for pointer
     arithmetic or comparison is NOT an anti-pattern — only code using
     `uint64_t`, `unsigned long`, or `size_t` for the same purpose is.
     Anti-pattern scanners must distinguish these types.
  2. Crypto libraries with integer-only constant-time operations are
     inherently CHERI-safe for those code paths. Check whether cmov/
     cswap operates on pointers (AP44, needs fix) or integers (safe).
  3. The `--disable-asm` flag in crypto libraries is the fastest path
     to a working CHERI port. C fallbacks are almost always more
     portable than hand-written assembly.
  4. A zero-modification port of a real-world crypto library (101
     tests, extensive API coverage) validates the claim that
     well-structured C code with no custom allocators, no pointer
     bit-tagging, and no union type-puns on pointer fields ports
     trivially to CHERI purecap.

### libxml2 2.15.3 lessons (REOPEN — full shared+zlib+threads+modules+TLS port — CMake XML parser)

> **This supersedes a HOLLOW "zero-modification" port.** The earlier libxml2 row and
> lessons claimed "0 files changed / Difficulty None / CHERI-clean out of the box." That
> result was an artifact of a **scope-reduced static build** (`BUILD_SHARED_LIBS=OFF`,
> zlib/TLS/modules all disabled) with a hollow gate: runxmlconf skipped (no vendored W3C
> data), testModule/testlimits built but never registered in ctest, a fault gate that only
> ran `xmllint --version`, and a hex-only strace regex blind to `SEGV_CPERR`. The reduced
> build never compiled the `_Thread_local xmlGlobalState` TLS path or the shared-library/
> dlopen path — exactly where the one real CHERI fault lives. The reopen below is the real
> full working port.

- **Result (reopen)**: 1 file changed, +17 / -1 vs the SAME pinned baseline
  `c94eb0210183b9d7cb43f8e7fddc6be55843ef49` (v2.15.3). Full build:
  `BUILD_SHARED_LIBS=ON` + zlib (dep:[zlib]) + threads + modules (dlopen/testModule) +
  TLS; ICU/lzma/readline/python OFF (no purecap provider). All program/test binaries +
  `libxml2.so.16.1.3` + `testdso.so` verified `EF_AARCH64_CHERI_PURECAP`. **7632/7632
  tests PASS, 0 CHERI faults** under a strace gate over all 11 test binaries
  (runtest + runsuite + runxmlconf + testapi/testcatalog/testchar/testdict/testparser/
  testrecurse/testlimits/testModule). docker-validated. Difficulty **Medium** (medium for
  the shared/DSO/TLS/conformance BREADTH, not for source volume — the source change is one
  gate). The prior "testparser fails / 21-22 ctest / None" result was a hollow sliver.
- **The one source change — `globals.c` USE_TLS gate (AP84 + AP54).**
  `static _Thread_local xmlGlobalState globalState` is a capability-bearing TLS
  **aggregate** (function pointers `malloc`/`free`/`genericError`/`structuredError`, an
  `xmlError lastError` with pointers, a context `void*`, `const char *treeIndentString`).
  In the shared library on musl purecap it faults **`SIGSEGV si_code=SEGV_CPERR
  si_addr=NULL`, exit 139, before any output** (reproduced without the fix; cleared with
  it). Fix: add `&& !defined(__CHERI_PURE_CAPABILITY__)` to the USE_TLS `#if` (globals.c:115)
  so the already-present `pthread_key_t` heap-backed per-thread-state backend is selected
  under purecap — the same remedy family as jemalloc's `force_tls=0` (AP84) and
  wolfSSL's `--disable-threadlocal` (AP54). Everything else SAFE (see below).
- **Vendor the pinned W3C XML Conformance Suite to make an XML-parser gate non-hollow.**
  The single highest-leverage non-hollowness lever for an XML parser is running
  `runxmlconf` against the real **W3C XML Conformance Suite** (`xmlts20130923.tar.gz`,
  sha256 `9b61db9f5dbffa545f4b8d78422167083a8568c59bd1129f94138f936cf6fc1f`, 641522 bytes,
  ~2273 cases, NB_EXPECTED_ERRORS=5 baseline on v2.15.3). The Dockerfile pre-vendors the
  tarball (checksum-pinned); test.sh extracts and runs it under the fault gate. Without it
  the suite silently skips its conformance arm — that omission is precisely what hollowed
  the prior port.
- **Native same-ref oracle: distrust an unbaselined skip.** A native glibc build at the
  same ref through the identical harness gave 7656/7656; purecap gave 7632/7632. The
  24-test delta is entirely `runtest` encoding-gated SKIPs of two documents
  (`ebcdic_566012.xml`, `icu_parse_test.xml`) — **musl iconv lacks EBCDIC/IBM1141 +
  EUC-JP that glibc provides**; `xmlGetCharEncodingHandler` returns NULL and runtest skips
  them, and the skip recurs across every `./test/*` glob section → 24. **Environmental
  (musl-vs-glibc iconv), NOT a CHERI regression** — zero pass-native/fail-purecap
  failures. A reusable "classify the delta, don't hand-wave it" data point (the hollow
  port's unbaselined "testparser fails" claim is exactly the hazard this retires).
- **`intptr_t` for integer-in-void* slots is CHERI-safe — runtime-confirmed under the full
  suite.** libxml2's `XML_INT_TO_PTR` / `XML_PTR_TO_INT` (libxml.h:58-59) store small
  integers (indices, sort keys, line numbers) in `void*` hash/node slots via `intptr_t`
  (== `__intcap`, 16 bytes), never dereferenced as pointers. The MR-200 offset-rebase
  idiom in parser.c (store `attvalue - base` offset, rebase `ctxt->input->base + offset`)
  derives from the **live** `ctxt->input->base`, preserving provenance. The hollow port
  reasoned this SAFE statically; the reopen's full suite + native oracle confirmed it at
  runtime (0 faults). Contrast AP01 where a `long`/`uint64_t` cast truncates to 8 bytes.
- **dlopen / modules are safe here — a positive AP08/AP54 data point.** `xmlmodule.c`'s
  `dlopen`/`dlsym`/`dlclose` under the shared+modules build: `testModule` exercised the
  real dlopen path ("Success!"), `testdso.so` is purecap, 0 faults. Reinforces the
  httpd/ArduPilot refinement that real DSO is safe on this host when cross-module access
  does not reach for another module's `__thread`/global directly.
- **Python bindings: the CHERI path is clear, the generator tooling is not (out of scope).**
  Best-effort attempt against the ported purecap CPython 3.13.3: a dlopen'd purecap C
  extension (`libxml2mod` linking `libxml2.so`) builds with 0 CHERI warnings, imports, and
  does real cross-module capability work (2000× newNode + capability accessors + serialize)
  with **0 CHERI faults** — the AP54 concern is empirically retired for this path (see the
  AP54 chapter). The bindings remain OUT OF SCOPE as a deliverable for a **non-CHERI**
  reason: libxml2's doxygen-driven `python/generator.py` emits a drastically incomplete
  wrapper (~75 of ~1500 APIs) because `doc/Doxyfile PREDEFINED=XML_TREE_INTERNALS` excludes
  feature-gated APIs and the generator is doxygen-version-sensitive — `AttributeError`,
  never a fault. A future porter should know the capability path works; the build tooling
  is the blocker.
- **Check the CheriBSD ports tree FIRST.** CheriBSD already has a
  working purecap libxml2 port (`textproc/libxml2`, no
  `BROKEN_purecap`). Both upstream CHERI fixes -- MR 200 (realloc
  pointer relocation fix) and MR 202 (heuristic pointer detection
  removal) -- were already merged into the v2.15.3 baseline. Checking
  CheriBSD ports before starting a port saves significant effort when
  upstream has already accepted CHERI patches. **General rule: before
  spending any time on a port, query
  `https://github.com/CTSRD-CHERI/cheribsd-ports` for the package
  name.** If it builds purecap (`!BROKEN_purecap`), the upstream source
  at that version (or later) is likely already CHERI-clean.
- **`intptr_t` for integer-in-void* slots is CHERI-safe.** libxml2's
  `XML_INT_TO_PTR` / `XML_PTR_TO_INT` macros store small integer
  values (indices, counters) in `void*` hash table slots by casting
  through `intptr_t`. On CHERI purecap, `sizeof(intptr_t) ==
  sizeof(void*)` (both 16 bytes), so the round-trip preserves width.
  The stored values are never dereferenced as pointers -- they are
  integer sentinels compared with `==`. This is the correct pattern
  for storing integers in pointer-typed slots; contrast with AP01
  where a `long` or `uint64_t` cast truncates to 8 bytes.
- **CMake toolchain file approach works well for CMake projects —
  including the FULL shared build.** libxml2's CMake build accepted the
  CHERI toolchain file (`-DCMAKE_TOOLCHAIN_FILE=...`) with no
  build-system patches, now proven for the full-feature scope (shared
  lib + zlib + threads + modules + TLS), not just the reduced static
  subset. Key configure flags: `-DBUILD_SHARED_LIBS=ON
  -DLIBXML2_WITH_ICONV=ON -DLIBXML2_WITH_ZLIB=ON -DLIBXML2_WITH_THREADS=ON
  -DLIBXML2_WITH_TLS=ON -DLIBXML2_WITH_MODULES=ON -DLIBXML2_WITH_ICU=OFF
  -DLIBXML2_WITH_LZMA=OFF -DLIBXML2_WITH_PYTHON=OFF
  -DLIBXML2_WITH_READLINE=OFF`. Confine pkg-config to the purecap sysroot
  so the zlib find does not drag in host libs (see index.md). CMake omits
  `testdso.so`; build.sh compiles it explicitly so testModule exercises
  the real dlopen path.
- **One real dependency: zlib (dep:[zlib]).** zlib IS in the purecap
  sysroot (`/morello/musl/lib/libz.a`) and has a `projects/zlib/`
  provider — the hollow port WRONGLY disabled it. iconv/pthreads/libdl
  are musl built-ins. ICU/lzma/readline/python stay OFF (no purecap
  provider). No new infra/deps script needed (zlib already provided).
- **Separate the test-runner exit code from the CHERI fault assertion, and
  broaden the fault regex.** The fault check is the load-bearing assertion
  and must always run regardless of individual test results. Critically,
  this host renders CHERITAG (si_code 0xa) as the SYMBOLIC `SEGV_CPERR`,
  so a hex-only `si_code=0x[abcd]` regex is blind to it — broaden to
  `si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|BUS_ADRALN`. This single harness
  defect is what let the prior hollow libxml2 gate "pass" over the TLS
  fault (see the debugging chapter's SEGV_CPERR matcher lesson).
- **Reusable lessons:**
  1. Check CheriBSD ports first, but do NOT let "upstream merged CHERI
     patches" become a license to ship a scope-reduced build — MR 200's
     offset-rebase idiom made the CORE parser CHERI-clean, yet the TLS
     aggregate and the shared/dlopen paths still needed work the reduced
     static build never compiled.
  2. `intptr_t` (not `long` or `uint64_t`) is the correct type for
     storing integers in `void*` slots on CHERI — runtime-confirmed.
  3. CMake + CHERI toolchain file is a proven zero-build-system-change
     path even for a full shared+modules+TLS build.
  4. For an XML parser, vendor the pinned W3C conformance suite and run
     runxmlconf — it is the primary lever that makes the gate non-hollow.
  5. Build a native same-ref oracle and CLASSIFY every purecap/native
     test delta — here it was musl-vs-glibc iconv coverage, not CHERI.
  6. A capability-fault gate MUST match the symbolic `SEGV_CPERR`, not
     only hex `si_code=0x[abcd]`.

### ncurses 6.4 lessons (REOPEN — full working port: shared + widec + C++ binding + progs + real-program harness)

> **Supersedes the prior "near-zero-modification library-only" ncurses port**, which was
> hollow: it built only the four `*w` **static libraries** with `--without-progs
> --without-tests`, and its "67 tests PASS" came from a **self-authored 67-`TEST()` C
> program** rather than any real ncurses program or upstream test — gated by a **hex-only
> `si_code=0x[acd]` strace regex blind to symbolic `SEGV_CPERR`** (the same hollow-gate defect
> found across the curl / libxml2 / cpython reopens). This reopen builds **shared** libncursesw
> + libformw/menuw/panelw **and the C++ binding** (libncurses++w) **and the real `progs/`
> programs** (tic, infocmp, tput, toe, tabs, clear, tset) **and the `test/` demos**, then drives
> them headlessly under a SEGV_CPERR-aware fault gate. The still-valid technical lessons from the
> prior port (ABI-6 tparm, wcwidth visibility, trace AP01/AP07, container_of, configure-flag
> mitigations) are retained below and remain accurate; the "library-only test strategy" lesson is
> superseded by the real-program harness lesson.

- **Result**: 2 files changed, **+5 / -5** vs upstream baseline
  `87c2c84cbd2332d6d94b12a1dcaf12ad1a51a938` (ncurses 6.4, patch 20230311). Build produces
  **shared** `libncursesw`/`libformw`/`libmenuw`/`libpanelw.so.6.4` + the C++ binding
  `libncurses++w.so.6.4`, all 7 `progs/` programs, and 89 `test/` demos; `progs/tic`,
  `libncursesw.so`, `libncurses++w.so`, and `c++/demo` all verified
  `EF_AARCH64_CHERI_PURECAP`. **117/117 tests PASS, 0 CHERI faults** (strace `-f` followed 284
  PIDs; fault gate matches BOTH hex `si_code=0x[abcd]` AND symbolic `SEGV_CPERR`/`SIGPROT`/
  `BUS_ADRALN`), docker-validated. Only **3 source sites** needed fixing (AP01/AP81 ×2 in
  `test/ncurses.c`, AP07 ×1 in `comp_parse.c`); the whole point of the reopen — the C++ binding
  and widec `cchar_t` paths the prior port never built — compiled with **zero** new
  `-Wcheri`/`-Wformat`. Difficulty **Medium** (shared + C++ + widec + full harness adds the AP54
  TLS/exception runtime surface over the scout's library-only "Low"). CheriBSD ports ncurses with
  zero source patches -- strong signal the library is well-structured.
- **The `--prefix=NONE` host-include leak SILENTLY disables the C++ binding (build-system fix,
  the headline reopen lesson).** With the default `--prefix=NONE`, ncurses's own include-dir probe
  sets `includedir=/usr/include` (the HOST path), and its `checking if $CXX works` probe
  force-prepends `-I${includedir}` — i.e. `-I/usr/include` — **ahead of** `--sysroot=/morello/musl`.
  The probe's `<stdlib.h>` then resolves to host glibc (which needs the absent
  `bits/libc-header-start.h`), the hello-world fails, and configure concludes the C++ compiler
  cannot compile: it sets `cf_with_cxx=no` and substitutes **`CXX=""`** (empty) into `c++/Makefile`.
  The build then invokes an empty compile command → `/bin/sh: -DHAVE_CONFIG_H: not found` (Error
  127) on `cursesf/m/w/p.cc` — a failure that looks nothing like its cause. Fix: pass
  **`--prefix=/morello/musl`**; a non-NONE prefix skips the host-include probe entirely, so
  `includedir=/morello/musl/include` (the purecap sysroot's own consistent headers) and clang++ is
  retained. **`--includedir=/morello/musl/include` alone does NOT work** — the probe is gated on
  `prefix==NONE`, not on `includedir`. The build never runs `make install`, so `--prefix` only
  affects compiled-in default paths that test.sh/Dockerfile already override. **Generalizable: a
  host-include leak ahead of `--sysroot` can poison a purecap configure works-probe and silently
  drop a whole language binding — see index.md Build System Tips.**
- **Full-port CHERI configure for ncurses.** `--with-tparm-arg=intptr_t` + `--with-abi-version=6`
  make `TPARM_ARG` a 16-byte capability (`__intcap`) so a real pointer survives `tparm`'s
  hand-rolled variadic cursor (string pointers live in a separate `p_is_s[]` array, never the
  numeric slot). `--enable-ext-putwin` selects an ABI-independent **TEXT** putwin/getwin format —
  the legacy binary WINDOW dump embeds 16-byte capabilities + 16-byte alignment and is not portable
  across CHERI/non-CHERI. The C++ binding builds **shared** under purecap with `-femulated-tls`
  (TLSDESC avoidance, AP54) plus the exception-safe runtime split
  `-Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic`, and ran
  CHERI-clean (no new `-Wcheri` in cursesf/m/w/p / cursesapp or the widec `cchar_t` paths). Verify
  generated `include/curses.h`/`nc_tparm.h` resolve `NCURSES_TPARM_ARG` to `intptr_t`, not the
  inert `long` fallback. `--with-shared --with-cxx-shared` (NOT `--with-libtool`) means **no
  `libtool` script is generated** (`LIB_LINK=${CC}`, `mk_shared_lib.sh`), so the guide's libtool
  pass-through patch is **N/A** here.
- **AP01/AP81 userptr round-trip (the one source build-blocker).** `test/ncurses.c`
  (make_field / edit_secure) stores a per-field editing counter in the FIELD `void*` userptr slot
  via a bare `set_field_userptr(me,(void*)len)` and reads it back as
  `(size_t)(char*)field_userptr(me)` — an int→ptr→int round-trip that draws
  `-Wcheri-capability-misuse` (the zero-warning build-gate blocker) and, on this NULL-DDC target,
  would be untagged if ever dereferenced (AP81). Route it through `uintptr_t`:
  `len=(size_t)(uintptr_t)field_userptr(me)`, `set_field_userptr(me,(void*)(uintptr_t)len)`. The
  stored value is an opaque counter that is never dereferenced, so this is runtime-safe; it matches
  the single source patch in the Linaro Morello `ncurses-morello` recipe. This is honest
  pointer-width-int storage, **not** a `-Wno-cheri-*` suppression.
- **ABI version 6 is the critical configure decision for CHERI
  purecap.** `--with-abi-version=6` sets `TPARM_ARG=intptr_t` instead
  of the default `long`. On CHERI purecap, `sizeof(long) == 8` but
  `sizeof(void*) == 16`. The `tparm()` function passes terminal
  capability arguments through a variadic interface sized by
  `TPARM_ARG`. With ABI 5 (default), `TPARM_ARG=long` truncates any
  pointer-carrying argument to 8 bytes -- a silent data-loss bug on
  CHERI that would not crash on conventional hardware. ABI 6 also
  enables `ext_colors`, `ext_putwin`, and `ext_mouse`, all of which
  use wider types that accommodate capability-sized values. **General
  rule: when an autoconf library offers an ABI version that widens
  integer types to `intptr_t`, always prefer it for CHERI purecap.**
- **wcwidth() prototype visibility under musl (build-only fix, no
  source changes).** ncurses' configure sets `_POSIX_C_SOURCE=199506L`,
  which does not expose `wcwidth()` from `<wchar.h>` on musl. This
  produces 32 warnings (16x implicit-function-declaration + 16x
  `-Wcheri-prototypes`). Fix: add `-D_XOPEN_SOURCE=600` to CPPFLAGS
  in the build script. This is a build-system-only fix -- no source
  files need modification. **Reusable pattern: when autoconf/configure
  sets `_POSIX_C_SOURCE` to a pre-SUSv3 value, it may hide XSI
  functions like `wcwidth`, `wcswidth`, `strdup`, `getline` on musl.
  Adding `-D_XOPEN_SOURCE=600` (or `700`) to CPPFLAGS is the
  standard fix.**
- **AP01/AP07 in trace code -- mechanical fix, 2 files.** Three
  locations format `pthread_self()` using `%lx`/`%#lx` with a cast
  through `(long)(intptr_t)` or `(unsigned long)`. On CHERI purecap,
  `pthread_t` is `unsigned __intcap` (16 bytes); the `(long)` cast
  truncates the address. Fix: change the format to `%p` and cast to
  `(void*)(uintptr_t)pthread_self()`. Files: `ncurses/trace/lib_trace.c`
  (2 locations) and `ncurses/curses.priv.h` (1 location, `TR_MUTEX`
  macro). This is a cosmetic fix (trace output shows wrong thread ID)
  but follows the policy of fixing all CHERI warnings rather than
  suppressing them. A second AP07 site surfaced only once the reopen's
  config was in effect: `ncurses/tinfo/comp_parse.c:228`
  (`_nc_read_entry_source`) prints a function-pointer hook via
  `%#"PRIxPTR` with an `(intptr_t)` cast; under
  `--with-tparm-arg=intptr_t` the arg is a 16-byte `__intcap` while
  musl's `PRIxPTR` expands to `"lx"` (8-byte) → `-Wformat`. Fixed to
  `hook=%p` with `(void*)hook` (no widen-truncate). **Enabling the
  intptr_t tparm ABI can turn a latent `%PRIxPTR` on a capability into a
  live `-Wformat` — grep the tree for `PRIxPTR`/`PRIuPTR` after choosing
  the wide ABI.**
- **AP18 (container_of / WINDOW_EXT) confirmed safe at runtime.**
  `WINDOW_EXT` in `curses.priv.h` uses `container_of` to recover
  the `WINDOWLIST` from a `WINDOW*` member. This is a known
  CHERI sub-object bounds risk (AP18). Runtime verification under
  strace confirmed 0 CHERI faults across all test exercises because
  `WINDOW` is always allocated within `WINDOWLIST`, so the
  capability bounds from the allocation cover the full containing
  struct. **When `container_of` targets a member that is always
  allocated as part of the containing struct (not a standalone
  object), it is safe under CHERI sub-object bounds.**
- **AP16 (_nc_fmt_funcptr byte-walks function pointer) -- trace-only,
  not fixed.** The `_nc_fmt_funcptr` function in `lib_trace.c`
  byte-walks a function pointer to format it as hex for trace output.
  On CHERI purecap this would destroy capability tags, but since the
  function is trace-only (never dereferences the result) and the trace
  subsystem is debug infrastructure, it was left unfixed. This is the
  correct triage for AP16 instances in diagnostic/trace code that only
  format values for display.
- **AP08 and AP11 resolved by configure flags, not source changes.**
  `--without-gpm --without-dlsym` eliminates all `dlopen`/`dlsym`
  paths (AP08). `--with-abi-version=6` sets `TPARM_ARG=intptr_t`,
  resolving the pointer-size configure check (AP11). Both are
  configure-time mitigations requiring zero source modifications.
  **For autoconf projects, configure flags are often the right place
  to resolve AP08 and AP11 -- check the configure help output before
  reaching for source patches.**
- **Hollow→full harness: DRIVE THE REAL PROGRAMS headlessly (supersedes the prior
  "library-only test strategy").** ncurses ships **no** upstream unit/assertion suite — its 88
  `test/` programs are mostly interactive full-screen curses demos needing a PTY. The prior hollow
  port let that fact become a zero-real-test gate: it tested a **self-authored 67-`TEST()` C
  program** against the libraries. A genuine gate instead exercises the REAL programs
  non-interactively: `tic` self-compiles `misc/terminfo.src` → the terminfo fixture (and the
  per-cycle smoke_command); an `infocmp → tic → infocmp` round-trip diff; `tput`/`toe`/`tabs`/
  `clear` capability queries; `test/test_tparm` as the **intptr_t tparm runtime gate** (directly
  drives the variadic path the wide ABI protects); the setupterm-only demos (demo_terminfo,
  demo_termcap, list_keys, test_sgr, test_vidputs); a `-V`/`-h` **load-smoke across EVERY built
  `progs/` + `test/` binary** (every demo threads `OPTS_COMMON "hV"` through getopt, so it accepts
  `-V`/`-h` without opening a screen); and a `c++/demo` dynamic-load smoke with a deterministic
  `printf 'Q\r'` Quit keystroke (exercises the whole purecap dynamic-load + libc++ + emulated-TLS
  + static-init AP54 path — NOT a scripted PTY). All of it runs under one `strace -f` whose fault
  gate matches BOTH hex `si_code=0x[abcd]` **and** symbolic `SEGV_CPERR`/`SIGPROT`/`BUS_ADRALN`,
  with a **nonzero-count assertion** (117) so a 0-fault result over a nonzero real-program count is
  meaningful. This went further than the Linaro Morello `ncurses-morello` precedent, which used the
  same `test/ncurses.c` userptr fix but **disabled widec + the C++ binding**. **Lesson: when a
  project has no unit suite, an interactive-skip must not become a zero-test gate — build the real
  programs and drive their non-interactive subset under a symbolic-SEGV_CPERR fault gate with a
  nonzero-count guard.**
- **Three HARNESS-only bugs (no source / no assertion change) each initially looked like a
  failure.** (1) The strace'd child harness is a fresh `bash` under `set -u`, so the previously
  unexported `SRCROOT`/`DB` aborted it immediately ("unbound variable", **0 tests ran** — exactly
  the hollow-looking signature); export both. (2) `toe` has **no `-A` flag** (that is a
  tic/infocmp flag) — it takes a terminfo directory positionally; `toe -a -A $DB` → `toe '$DB'` +
  `toe -a`. (3) `c++/demo` is an interactive `NCursesApplication` menu that renders a full UI then
  blocks on `getch`; a `printf 'Q\r'` Quit-item name-match keystroke gives a deterministic clean
  exit. None of these is a CHERI or functional fault; fixing them is harness hygiene, never a
  scope reduction.
- **No dependencies beyond the musl sysroot.** GPM, dlsym, and Ada are
  disabled at configure time; the **C++ binding is now INCLUDED**
  (`--with-cxx-binding --with-cxx-shared`) and links against the
  sysroot's own purecap libc++/libc++abi/libunwind — no Docker packages
  needed beyond the base `cheri-linux` image. `project.yaml deps: []`;
  the only runtime input is a self-hosted terminfo DB compiled by the
  just-built purecap `tic` from in-tree `misc/terminfo.src` (set
  `TERM=xterm TERMINFO=<ourDB>` for determinism, independent of any
  system DB).
- **Reusable lessons:**
  1. When an autoconf library offers ABI versions with different
     integer widths for variadic APIs (tparm, ioctl, etc.), choose the
     widest ABI for CHERI purecap. The ABI selection resolves
     pointer-size issues at configure time without source patches.
  2. musl's `_POSIX_C_SOURCE` behavior hides XSI functions. When
     a project's configure sets `_POSIX_C_SOURCE`, add
     `-D_XOPEN_SOURCE=600` to CPPFLAGS as a build-system-only fix.
  3. CheriBSD ports with zero patches is a strong signal that the
     upstream library is CHERI-clean by design. Start by checking
     CheriBSD before investing effort in source analysis.
  4. `container_of` is safe when the member is always allocated as
     part of the containing struct -- verify with a strace run, not
     by static analysis alone.
  5. AP16 in trace/diagnostic code that only formats values (never
     dereferences reconstructed pointers) can be triaged as
     non-critical and left unfixed when the effort/benefit ratio is
     unfavorable.

### curl 8.20.0 lessons (comprehensive reopen — OpenSSL TLS + zlib, full runtests.pl suite)

> **Supersedes the prior "HTTP-only static, trivial single-fix" curl port**, which
> was hollow: TLS and compression were disabled (no OpenSSL, no zlib) and only 13 of
> curl's ~2000 tests ran. This reopen enables OpenSSL TLS + zlib and runs the real
> `runtests.pl` suite under a strace CHERI-fault gate and a native same-ref oracle.

- **Result**: 8 files changed, +85 / -1 vs upstream baseline
  `a05f34973e6c4bb629d018f7cb51487be1c904d8` (tag: curl-8_20_0). Static purecap
  `build/src/curl` reports `OpenSSL/3.x`, `zlib`, and `aarch64-linux-musl_purecap`.
  Full suite: **1962 considered / 1527 executed / 1518 ok (9 oracle-allowlisted
  non-CHERI), 0 CHERI faults** across the whole suite + smoke (TLS + gzip + file://).
  Difficulty **Medium**: a tiny source delta over a large runtime/test surface.
- **curl itself is near-CHERI-clean — the port IS the test harness.** Upstream
  cheribuild (`pycheribuild/projects/cross/curl.py`) builds curl purecap for
  Morello/CheriBSD with **no CHERI source patches** (configure flags + `autoreconf`
  only). Our whole-`lib/`+`src/` scan agreed: the only compiled-code fix is the
  AP01/AP07 `%p` site. Everything else that took effort was the *runtime/test*
  surface, not curl's own code. When a well-maintained client library scans clean,
  budget the work for the harness, not the source.
- **AP01/AP07 — `lib/mprintf.c:930` `out_pointer()`.** The `%p` path did
  `size_t num = (size_t)ptr;` to extract the numeric value for hex formatting —
  `-Wcapability-to-integer-cast` (truncates the 16-byte cap to an 8-byte address).
  Fix: `(size_t)__builtin_cheri_address_get(ptr)` under `__CHERI_PURE_CAPABILITY__`.
  The canonical "custom-printf `out_pointer`" AP01 site — grep `(size_t)ptr` /
  `(unsigned long)ptr` in any project with its own printf. One AP01-class libtest
  fix (`tests/libtest/lib650.c:92`, a legacy form-array int length stored in a
  `char*` slot) was routed through `uintptr_t`, matching curl's own `form_int_arg`
  idiom. `lib/formdata.c:313` emitted no warning in this config and was left alone.
- **NEW AP86 — `sin6_addr = in6addr_any` struct-copy of a libc const global.** The
  five purecap C test servers (`tests/server/{util,sws,rtspd,dnsd,tftpd}.c`) all did
  `X.sa6.sin6_addr = in6addr_any;` at IPv6 startup and crashed `SEGV_CPERR`. On this
  NULL-DDC Morello-Linux/musl target the capability *to* the libc const global
  `in6addr_any` is **untagged** (gdb: `$c1 = <in6addr_any> (invalid)`), so the
  16-byte struct-copy tag-faults — no integer round-trip (not AP81), no cast (compiles
  clean). Fix: a guarded `memset(&…sin6_addr,0,sizeof …)` (in6addr_any is all-zero;
  the field was already zeroed). The whole-suite `strace -f` fault surface went
  **8 → 0**; the harness log undercounted the 8 crashes as one "core dumped"
  (fail-stop/undercount lesson). See AP86, AP81 (shared NULL-DDC platform fact).
- **unit3214 CHERI-ABI struct-size budgets — a recurring TEST-SIDE pattern.** curl's
  struct-size regression test hardcodes `MAX_*` budgets assuming 8-byte pointers;
  under purecap every pointer is a 16-byte capability, so pointer-bearing structs are
  legitimately larger (`curl_slist` 16→32). This is **not** a capability fault (clean
  exit with a count) — it is a layout-assertion-vs-ABI mismatch. Fix at the root:
  capability-ABI budgets measured on Morello, guarded by `__CHERI_PURE_CAPABILITY__`,
  native budgets unchanged, bloat-guard preserved — **not** allowlisted (the oracle
  passes it). This "size budget / layout assert assumes 8-byte pointers" shape is the
  test-side sibling of AP59/AP76 (pointer-width assumptions); expect it in any suite
  with hardcoded struct-size or alignment asserts.
- **Build-system: restrict pkg-config to the purecap sysroot.** CMake's FindOpenSSL
  (via pkg-config) pulled the HOST `openssl.pc` `Libs.private` (`-lzstd -lz …`) into
  the purecap link, failing with `ld.lld: unable to find library -lzstd`. Fix:
  `PKG_CONFIG_LIBDIR=/morello/musl/lib/pkgconfig:/morello/musl/share/pkgconfig`,
  `PKG_CONFIG_SYSROOT_DIR=/morello/musl`, clear `PKG_CONFIG_DIR` — FindOpenSSL then
  falls back to `OPENSSL_ROOT_DIR`. Generalizes to ANY CMake `find_package` that
  consults host pkg-config; see the Build System Tips in the index chapter.
- **Dependencies.** Links purecap-static OpenSSL + zlib from `/morello/musl` (repo
  ports `projects/openssl/` + `projects/zlib/`, installed in the project Dockerfile
  via `infra/deps/build-dep.sh {openssl,zlib}`). **The project Dockerfile MUST
  `apt-get install stunnel4 openssl gzip perl`** — all native host tools. stunnel4 in
  particular was MISSING from the dev image: without it `secureserver.pl` cannot wrap
  the test server and the ~139 HTTPS/FTPS tests SILENTLY SKIP, re-hollowing the TLS
  coverage. nghttp2 (HTTP/2) and c-ares (async DNS) have no purecap provider yet and
  stay out of scope (those tests auto-skip; curl uses the threaded resolver).
- **Native same-ref oracle is what makes the full suite trustworthy.** Build a NATIVE
  curl 8.20.0 at the SAME ref with the SAME configure (host clang + host openssl/zlib,
  no purecap toolchain), run the SAME `runtests.pl`, and diff the failing sets. The 9
  purecap failures (`1013/1014/1022/1023` curl-config vs `--version`;
  `1139/1140/1173/1177/1477` man-page/doc sync) fail IDENTICALLY on native → proven
  non-CHERI, allowlisted by number with reason. The ONE purecap-only failure
  (unit3214) was fixed at the root, not allowlisted. Without the oracle the doc/config
  failures masquerade as CHERI regressions.
- **Reusable lessons:**
  1. A near-CHERI-clean client library (no custom allocators, no pointer bit-tagging,
     no MAP_SHARED) has near-zero *source* cost; the effort moves to building the
     test servers purecap and wiring the harness honestly.
  2. Build the C test servers purecap and strace the WHOLE suite — server-side
     capability bugs (AP86 here) never show up in a `curl --version` smoke gate and a
     fail-stop harness undercounts their crashes.
  3. A non-native dependency that is only a *test harness* tool (stunnel4) is as
     load-bearing as the libraries: omit it and a whole protocol class silently skips.
     Put it in the project Dockerfile and defend it with a RUN-FLOOR.
  4. Any CMake `find_package` that consults pkg-config can drag host `Libs.private`
     into a purecap link — pin pkg-config to the sysroot.

### dtc v1.8.1 lessons (Device Tree Compiler + libfdt — confirmed LOW difficulty)

- **Result**: 5 source files patched, +22 / -15 vs upstream baseline
  `8f48565e5cfedc74d3f7512f1e0188e9d85dc1de` (v1.8.1). Build produces
  5 purecap binaries (`dtc`, `fdtdump`, `fdtget`, `fdtput`,
  `fdtoverlay`) + `libfdt.a`, all verified `EF_AARCH64_CHERI_PURECAP`.
  **2068/2068 tests PASS, 0 FAIL, 0 CHERI faults.** Difficulty **Low**
  (predicted Low, confirmed). First CHERI Linux + musl port of dtc.
- **Integer-offset API design is naturally CHERI-safe.** libfdt's
  public API works entirely with integer offsets (`int` node/property
  offsets) into a flat binary blob (`void *fdt`), not pointer
  arithmetic. The ~15 sites in `libfdt.h` and `libfdt_internal.h`
  that cast through `(void *)(uintptr_t)` for const-stripping
  are CHERI-safe because `uintptr_t` preserves the full capability.
  The `FDT_ALIGN`/`FDT_TAGALIGN` macros operate on integer sizes,
  not pointers. **Lesson: an API designed around integer offsets into
  a contiguous buffer is the ideal CHERI-safe pattern for binary
  format libraries.**
- **PALIGN macro -- two implementations, one broken (AP01/AP03).**
  `fdtdump.c` had `PALIGN(p, a)` casting through `uintptr_t` (works
  on CHERI but not idiomatic); `tests/tests.h` had the same macro
  casting through `unsigned long` (broken -- destroys capability tag).
  Both replaced with `__builtin_align_up(p, a)`. The `tests/tests.h`
  version uses a `__CHERI_PURE_CAPABILITY__` guard to preserve the
  original for non-CHERI builds. **When the same alignment macro
  appears in multiple files with different integer types, fix all
  sites uniformly to `__builtin_align_up`.**
- **AP17 confirmed -- CHERI exposed a real upstream buffer over-read
  bug.** `checks.c:check_alias_paths()` used `%s` format to print
  `prop->val.val` in `FAIL_PROP`, but the property value (`nonull =
  [626164]`) is not null-terminated (3 bytes of raw data, no trailing
  `'\0'`). On conventional hardware the `%s` silently reads past the
  buffer into adjacent memory (undefined behavior). On CHERI, tight
  capability bounds make this a hard **CHERIBNDERR (0xc)** fault.
  Fix: `%.*s` with `prop->val.len` to bound the read. This is the
  kind of real bug CHERI is designed to catch.
- **`EXTRA_CFLAGS` for Make-based builds (build system tip).** dtc's
  Makefile defines its own `CFLAGS` with `-Werror -Wall` etc.
  Overriding `CFLAGS=` on the command line loses those settings.
  Instead, use `EXTRA_CFLAGS=` to inject purecap flags additively,
  preserving the project's own warning and optimization flags. The
  `CC=` and `LDFLAGS=` overrides work as usual.
- **`STATIC_BUILD=1` naturally excludes `dlopen` tests.** Two test
  programs (`asm_tree_dump`, `value-labels`) use `dlopen()`/`dlsym()`
  and are not built under `STATIC_BUILD=1`. The test harness
  (`run_tests.sh`) guards these with `if [ -x ./program ]` checks,
  so they are cleanly skipped with no test infrastructure changes.
- **No new dependencies needed.** `flex` and `bison` are host-side
  build tools (lexer/parser generators) already in the base image.
  `libyaml` (optional YAML input) disabled via `NO_YAML=1`. No
  purecap libraries required beyond the Morello musl sysroot.

### FreeRTOS V11.3.0 lessons (Posix_GCC demo — canonical AP13 / AP12 RTOS port; REOPENED for a genuine two-gate harness)

> **Reopen note (supersedes the original "Low / +30 / under strace"
> result).** The first FreeRTOS port shipped a borderline-hollow gate:
> `timeout 35`-capped, `OK_COUNT>=2`, a hand-mapped "25/25", and a
> full-binary `strace -f` fault check that — as the reopen discovered —
> **cannot actually run** (see the fatal-signal-property bullet below).
> The reopen replaced it with a genuine counted/bounded **two-gate**
> harness, enabled the MessageBufferAMP demo (exposing a real AP05/AP16/
> AP34 capability bug), and docker-validated the result. The AP13/AP12/AP01
> source lessons below are unchanged and still canonical; the result and
> the harness lessons are updated.

- **Result (reopen)**: 8 files changed, +711 / -42 (cherilinux.patch) vs
  upstream baseline `b72aef2d316c0571eaf6a9e528e759b8e2ba107b` (main,
  kernel submodule at V11.3.0 / `fcc665325`). Build clean — zero CHERI
  warnings; both `posix_demo` and the new `freertos_smoke` carry
  `EF_AARCH64_CHERI_PURECAP`. **26 live self-checking demo health checks
  (25 baseline + TaskNotifyArray), N=3 consecutive fully-healthy cycles,
  0 CHERI faults, docker-validated.** deps:[] (pthreads/libc/signals all
  in the musl sysroot). Difficulty **Medium** (source easy, harness hard).

- **Headline — a signal-driven RTOS POSIX port CANNOT be traced; gate on
  the fatal-signal property instead.** The Posix_GCC demo delivers the tick
  as SIGALRM @1000 Hz and every context switch as SIGUSR1. `strace -f`
  ptrace-stops on every signal, so the port deadlocks in its
  `rt_sigprocmask` critical sections (SIGALRM delivery stops after ~tick
  2156; zero cycles in 600 s). No tick rate avoids it — lowering
  `configTICK_RATE_HZ` rounds many `pdMS_TO_TICKS(small_ms)` delays to 0
  ticks and livelocks/crashes the demos (tuned for 1000 Hz). The sound gate
  without a tracer: the port installs **no SIGSEGV/SIGBUS handler**, so any
  CHERI fault is an unhandled fatal signal (non-zero exit) → a direct
  (untraced) full-workload run that reaches its bounded `exit(0)` is a
  conclusive 0-fault proof. Shipped as a **two-gate harness** — GATE 1: the
  full demo run DIRECT, asserting `FREERTOS_RESULT: PASS healthy_checks=26
  cycles=3` + exit 0; GATE 2: a dedicated no-scheduler `freertos_smoke`
  (capability work on the main thread, zero tick/switch signals, ~6 ms) as
  `smoke_command`, traced for 0 CHERI faults. See the debugging chapter's
  "signal-driven program can't be traced" section for the full pattern,
  including the `smoke/` subdir (so `$(wildcard *.c)` can't collide on
  `main()`) and the `timeout -s KILL` / submodule-patch-check gotchas.
- **Canonical AP13 example — `portSTACK_TYPE` widening.** The
  Posix port defines `portSTACK_TYPE = unsigned long` (8 bytes on
  AArch64). The POSIX port stores `Thread_t*` (containing
  `pthread_t`, function pointers) in `StackType_t`-indexed stack
  positions. Without widening to `uintptr_t`, capabilities are
  truncated — the FreeRTOS kernel stores and retrieves task context
  pointers via `StackType_t *` arithmetic in `port.c`. Fix:
  ```c
  #if defined( __CHERI_PURE_CAPABILITY__ )
      #define portSTACK_TYPE       uintptr_t
  #else
      #define portSTACK_TYPE       unsigned long
  #endif
  ```
  This is the simplest, most self-contained AP13 instance: one
  `#define` in `portmacro.h`, zero cascade files, immediate effect
  across the entire kernel.
- **AP12 confirmation — `portBYTE_ALIGNMENT` 8 to 16.** FreeRTOS's
  kernel already supports alignment 16 in its alignment-mask lookup
  table in `portable.h` (`portBYTE_ALIGNMENT_MASK = 0x000f`). The
  fix is a single `#define` in `portmacro.h`:
  ```c
  #if defined( __CHERI_PURE_CAPABILITY__ )
      #define portBYTE_ALIGNMENT             16
  #else
      #define portBYTE_ALIGNMENT             8
  #endif
  ```
  Without this, `pvPortMalloc` returns 8-aligned buffers; capability
  stores to those buffers silently clear tags (CHERITAG 0xa on later
  dereference). The kernel's built-in support for 16-byte alignment
  means zero code changes beyond the macro — a best-case AP12 fix.
- **AP01 — opaque integer-to-void\* casts for timer/task IDs.** The
  demo code passes integer loop counters as `void*` timer IDs (e.g.,
  `(void *) xTimer`). On CHERI this creates a DDC-derived capability
  from an integer. Fix: intermediate `(void *)(uintptr_t)` cast.
  Seven sites across `TimerDemo.c`, `MessageBufferAMP.c`, and
  `code_coverage_additions.c`. These are opaque identifiers never
  dereferenced as pointers — the `(uintptr_t)` intermediate is the
  canonical pattern for integer-as-opaque-handle round-trips.
- **AMP capability-through-byte-ring (AP05/AP16/AP34), reopen-only.**
  Enabling `configINCLUDE_MESSAGE_BUFFER_AMP_DEMO=1` reaches
  `vGenerateCoreBInterrupt`, which serialized a 16-byte
  `MessageBufferHandle_t` (a capability) **by value through a
  length-prefixed byte ring buffer** (`xControlMessageBuffer`) — the
  16-byte copy lands at a non-16-aligned offset, clears the tag, and
  CoreB's later deref faults CHERITAG / `SEGV_CPERR`. The kernel
  `stream_buffer.c` byte-copy is CORRECT for its byte-stream contract and
  must NOT be touched; the fix is demo-side: send an **integer slot index**
  through the ring and re-derive the tagged handle at the receiver (the
  "send an ID, not a pointer" family — AP05/AP20/AP58). **Subtlety worth
  keeping:** `sbSEND_COMPLETED` is a GLOBAL override, so
  `vGenerateCoreBInterrupt` fires for *every* stream/message buffer in the
  system, not just the two AMP buffers. A 2-element `xCoreBMessageBuffers[]`
  lookup would therefore drop send-completed notifications for every other
  buffer and break their health checks — the correct fix is a **general
  file-static side table** (`xPendingHandles[8]`) holding the live tagged
  handle, keyed by the integer slot index. Guard with
  `__CHERI_PURE_CAPABILITY__`; non-CHERI path unchanged.
- **StreamBuffer trigger-level margin (AP14-adjacent, NOT a new
  anti-pattern) — raised 2→4 by the AMP override.** The POSIX simulator's
  `StreamBufferDemo` trigger-level test has tight timing expectations, and
  enabling the AMP demo made `sbSEND_COMPLETED` a global override that adds
  send-completed latency to *every* buffer — widening the trigger-level
  unblock-to-read window so 1–2 extra bytes intermittently accumulate
  (`xBytesReceived - xTriggerLevel > margin`). This is a TIMING flake, not a
  CHERI `si_code` fault. Fixed by raising FreeRTOS's own
  `configSTREAM_BUFFER_TRIGGER_LEVEL_TEST_MARGIN` 2→4 under
  `__CHERI_PURE_CAPABILITY__` (minimal value that restores determinism;
  stays below the 9-byte / 2..6-trigger range so gross errors are still
  caught). Determinism proven over 22+ GATE-1 runs. The root-cause
  alternative — a lighter non-AMP send-completed path calling the FROM_ISR
  primitive from task context — was TRIED and REVERTED: it clobbers the
  `pthread_sigmask` and HANGS the SIGTERM-blocking port. When a framework
  provides a built-in timing-tolerance config, prefer it over touching the
  completion path or the test assertions.
- **musl stdout buffering (libc, not CHERI).** musl buffers stdout
  (unlike glibc line-buffering to terminals). FreeRTOS's check task
  `printf` output wasn't visible without `fflush(stdout)`. Added
  `fflush(stdout)` after the status message in `main_full.c` and
  `#include <unistd.h>`. Same pattern applies to any CHERI Linux
  port running under `timeout` or a test harness that reads stdout.
- **Submodule patch handling.** FreeRTOS uses a git submodule
  (`FreeRTOS/Source` pointing to `FreeRTOS-Kernel`). The
  `cherilinux.patch` must cover both the main repo and the
  submodule. After `git submodule update --init FreeRTOS/Source`,
  the kernel changes appear as a submodule pointer diff in the main
  repo and as real content diffs inside the submodule. The
  deliverable patch concatenates both: main-repo hunks (with `a/`
  and `b/` prefixes rooted at the repo top) plus submodule hunks
  (with paths like `FreeRTOS/Source/portable/...`). `git apply`
  from the repo root applies all hunks in one shot, provided the
  submodule is initialized first. Same two-tree technique as Apache
  httpd + APR. **Gotcha:** a disposable-worktree patch check
  (`check-patch.sh`) does NOT init submodules, so the `portmacro.h`
  hunk inside `FreeRTOS/Source` reads as a false "does not apply" — the
  real path is correct because the Dockerfile runs the submodule init
  BEFORE `git apply`. Verify against a submodule-initialized tree.
- **No external dependencies.** pthreads, libc (`malloc`/`free` via
  `heap_3.c`), and POSIX signals (tick interrupt) are all in the
  Morello musl sysroot. No `apt-get install`, no purecap libraries
  to build from source.
- **Reusable lessons**:
  1. FreeRTOS kernel core (`tasks.c`, `queue.c`, `list.c`,
     `timers.c`, `event_groups.c`, `stream_buffer.c`) needed **zero
     source changes**. The kernel's use of `portPOINTER_SIZE_TYPE`
     (already `intptr_t` in the Posix port) for alignment casts
     and its configurable `portBYTE_ALIGNMENT` make the kernel
     architecture CHERI-ready by design. All fixes land in the
     port-specific `portmacro.h` and demo/test code.
  2. RTOS ports with a well-factored port layer (portmacro.h /
     port.c) are among the easiest CHERI targets — the scope of
     change is bounded by the port abstraction.
  3. When an RTOS / framework provides a built-in tolerance
     mechanism for timing-sensitive tests (e.g.,
     `configSTREAM_BUFFER_TRIGGER_LEVEL_TEST_MARGIN`), use it
     rather than modifying test assertions or disabling tests.

### Lua 5.4.7 lessons (tagged-union interpreter, CHERI-safe by design)

- **Result**: 4 source files changed, **+48 / -11** vs upstream
  baseline `1ab3208a1fceb12fca8f24ba57d6e13c5bff15e3` (v5.4.7). Build
  produces a purecap `lua` interpreter, `luac` compiler, and `liblua.a`,
  all carrying `EF_AARCH64_CHERI_PURECAP`. **28/28 test files PASS
  ("final OK !!!"), 0 CHERI faults** under strace. Difficulty
  **Moderate** -- completed in 2 build-fixer dispatches and 1 test-fixer
  dispatch.
- **Patched files** (4): `lapi.c` (AP01 function pointer cast),
  `lobject.h` (AP23 flexible array annotation x4), `ltests.c` (AP01
  pointer-integer round-trips x5), `loslib.c` (musl locale validation).
- **AP01 function pointer variant -- direct cast, no integer
  intermediate.** `lua_topointer` in `lapi.c` converted a function
  pointer to `void*` via `cast_voidp(cast_sizet(fvalue(o)))`.
  `size_t` is 8 bytes, truncating the 16-byte capability. The first fix
  widened to `uintptr_t`, which preserved the width but still triggered
  `-Wcheri-capability-misuse` (provenance warning on the integer-to-
  pointer cast). The correct fix was to cast **directly**: `cast_voidp(
  fvalue(o))` -- no integer intermediate at all. C permits implicit
  conversion from any function pointer to `void*`; the direct cast
  preserves the capability tag and provenance. **Lesson: for function-
  pointer-to-void* conversions (display, comparison, opaque handles),
  always cast directly. `uintptr_t` is the right width but the wrong
  level of indirection -- it introduces a provenance-losing integer
  hop that the compiler correctly warns about.**
- **AP23 -- four C89 flexible arrays.** `TString.contents[1]`,
  `Udata.uv[1]`, `CClosure.upvalue[1]`, `LClosure.upvals[1]` all use
  the C89 `[1]` idiom. Under CHERI subobject bounds, the compiler
  tightens bounds to 1 element, causing CHERIBNDERR on any access past
  the first. Fix: `CHERI_FLEX_ARRAY` macro applying
  `cheri_subobject_bounds_use_remaining_size`. Confirms existing AP23
  guidance. The macro is defined once in `lobject.h` and applied to all
  four members.
- **Lua's TValue union is CHERI-safe by construction.** Despite being a
  tagged union storing both pointers (`GCObject*`) and integers
  (`lua_Integer`) in the same `Value` union, Lua ALWAYS checks the type
  tag (`tt_`) before accessing union members. No conservative scanning,
  no type-punning. Key CHERI-safe patterns:
  - **Precise GC**: traverses typed pointer fields via `gcvalue()`,
    never conservatively scanning memory for pointer-like bit patterns.
    No AP53 risk.
  - **`savestack`/`restorestack`**: pointer subtraction to `ptrdiff_t`,
    then addition back to base pointer. Preserves CHERI provenance.
  - **`point2uint` hashing**: goes through `uintptr_t` (16 bytes on
    CHERI) then truncates to `unsigned int` for hash bucket index. Used
    only for indexing, never for pointer reconstruction.
  - **`LUA_EXTRASPACE` = `sizeof(void*)` = 16**: doubles on CHERI but
    code uses `sizeof` consistently, so no hardcoded `8` assumptions.
  **Lesson: a language runtime with a discriminated tagged union that
  enforces type-tag checks before member access, uses precise (not
  conservative) GC, and avoids pointer-integer round-trips in its core
  value representation is CHERI-safe by construction.** This is the
  design archetype for how to build a tagged-union value type that
  survives CHERI without fundamental redesign.
- **musl locale limitation (not a CHERI issue).** musl's `setlocale()`
  accepts locale names it recognizes syntactically (e.g., `"pt_BR"`)
  and returns success, but does not implement locale-specific numeric
  behavior -- `decimal_point` stays `'.'` regardless. Lua's
  `literals.lua` test expects `tonumber("3,4")` to parse under a
  Brazilian locale. Fix: patched `os_setlocale` in `loslib.c` to
  validate that `LC_NUMERIC` locale changes actually take effect by
  probing `strtod("1,5")` -- if the comma is not consumed as a decimal
  separator, restore the C locale and report failure (`nil`). **This is
  a musl platform issue that affects any project with locale-dependent
  tests. When porting to musl, treat `setlocale()` success as necessary
  but not sufficient -- always validate the expected behavior.**
- **ltests.c (test debug code) -- five AP01 pointer-integer round-trips.**
  `pushuserdata`, `udataval`, `func2num`, `rawgetp`, `rawsetp` all
  round-tripped pointers through `size_t` (8 bytes) or `long` (8
  bytes). Fixed to use `uintptr_t` (16 bytes) throughout. These are
  test-only functions compiled under `LUA_DEBUG`, but the policy is to
  fix all CHERI warnings rather than suppress them.
- **No dependencies beyond the musl sysroot.** Lua builds against musl
  libc (libm, libdl for dynamic loading). libreadline disabled (not
  needed for the port). No Docker packages beyond the base `cheri-linux`
  image.
- **Build system: plain Makefile with env var overrides.** Override
  `CC`, `MYCFLAGS`, `MYLDFLAGS` on the `make linux` command line. No
  autoconf, no CMake. Simplest possible build integration.
- **Reusable lessons:**
  1. For function-pointer-to-void* conversions, cast directly -- never
     through an integer intermediate, even `uintptr_t`. The direct cast
     preserves capability tag and provenance without triggering
     `-Wcheri-capability-misuse`.
  2. A language runtime with a discriminated tagged union, precise GC,
     and `ptrdiff_t`-based stack save/restore is CHERI-safe by
     construction. Contrast with Ruby (conservative GC, AP53) and
     CPython (specializer cache slots, AP12).
  3. musl's `setlocale()` returning success does not guarantee locale-
     specific behavior is implemented. Validate the expected behavior
     at runtime when porting locale-dependent tests.
  4. The `CHERI_FLEX_ARRAY` macro pattern
     (`cheri_subobject_bounds_use_remaining_size`) is reusable across
     any project with C89 `field[1]` flexible arrays. Define the macro
     once, apply to all instances.

### wolfSSL 5.9.1 lessons (TLS / crypto library, full `--enable-all` port)

- **Scope delta vs narrow port**: A narrow smoke-only port of 5.9.1 (just
  `testsuite.test` + wolfCrypt KATs) lands in 2 files / ~84 lines.
  The full-scope `--enable-all` port that runs the whole `make check`
  suite (wolfcrypt tests + `tests/unit.test` + `testsuite/testsuite.test`
  + ~22 `scripts/*.test` harnesses) roughly triples the patch — **10
  files, +227 / -33 lines**. Final result: **16/21 Automake tests PASS,
  5 SKIP (intentional network/openssl-CLI), 0 FAIL, 0 CHERI faults.** The 3
  encrypted-PEM failures in `tests/unit.test` that an earlier port recorded
  as "pre-existing non-CHERI assertions" were **NOT** pre-existing — a
  native A/B (byte-identical `options.h`) proved they are a genuine
  purecap-only regression, root-caused to a Morello LLVM `-O2` miscompile of
  `wc_EncryptedInfoParse` and now **FIXED** in the port with `optnone`
  (**AP77**; see below).
- Crypto libraries are **not inherently CHERI-hostile** — wolfSSL's TLS
  layer (`src/internal.c`, `tls.c`, `tls13.c`, `ssl.c`, `x509.c`) needed
  zero source changes even under `--enable-all`. All fixes land in
  big-int / async / OpenSSL-compat / TLS-cache plumbing.
- **Pick SP Math All over TFM/FastMath** (`--enable-sp-math-all
  --disable-fastmath`). Both backends contain a constant-time
  branchless pointer-select pattern (`sp_off_on_addr` / `wc_off_on_addr`),
  but only SP Math All is actively maintained — fix once, accept TFM as
  a known-issue if anyone re-enables fastmath.
- **Disable hand-asm** (`--disable-asm --disable-armasm`). wolfSSL's
  ARMv8 asm uses `x` registers; on Morello purecap, pointer-bearing
  registers must be `c` registers. Re-enabling asm would require
  rewriting every asm block in `wolfcrypt/src/port/arm/`.
- **Never enable FIPS mode.** FIPS 140-3 requires bit-for-bit identical
  binary boundaries (HMAC over `.text`); any source modification breaks
  the boundary HMAC.
- **wc_ptr_t typedef autoconf branch**: pre-set
  `ac_cv_sizeof_void_p=16` so autoconf selects `HAVE_UINTPTR_T` →
  `wc_ptr_t = uintptr_t = 16 bytes`. Without this, autoconf may fall
  through to `size_t` (8 bytes) and every `(wc_ptr_t)ptr` cast silently
  truncates a capability — the most damaging silent failure mode.
- **AP44 (constant-time ptr-select)** is the wolfSSL-specific pattern.
  Two surfaces in 5.9.1:
  - `wolfcrypt/src/sp_int.c` (active, SP Math All, ~7 sites) — the
    prior-port-documented surface.
  - `wolfcrypt/src/sakke.c:2653-2657` (SAKKE KEM, 2 sites) — **new
    surface**, pulled in by `--enable-all`. Apply the same
    `__builtin_cheri_address_set()` rewrite.
  See `anti-patterns-runtime.md` and section 4.44 of the monolith.
- **Buffer-cast-to-struct sizing**: `WOLFSSL_ASYNC.args[]` is a generic
  byte buffer cast to per-step `*Args` structs. When those structs
  contain pointer fields (8→16 bytes each + 16-byte alignment), the
  byte budget must grow under purecap. Sized in `uintptr_t` units:
  `uintptr_t args[WOLFSSL_ASYNC_ARGS_SLOTS]` where `WOLFSSL_ASYNC_ARGS_SLOTS`
  is `(MAX_ASYNC_ARGS * sizeof(word32) * 2)` rounded up. Note: apply this
  fix even with `--disable-asynccrypt` — `--enable-all` still compiles
  `WOLFSSL_ASYNC_IO` paths that hit the relevant `static_assert`.
- **OpenSSL-compat opaque ctx types** (AP36-adjacent): public headers
  `wolfssl/openssl/md5.h`, `wolfssl/openssl/sha.h`, `wolfssl/openssl/rc4.h`
  expose `WOLFSSL_MD5_CTX`, `WOLFSSL_SHA_CTX`, `WOLFSSL_RC4_KEY` as
  opaque-sized structs. Under purecap their private layouts include
  capability-sized fields, so the published opaque sizes must be bumped
  or callers get truncated state.
- **Session-cache memcpy `-Wcheri-inefficient`** (`src/ssl_sess.c:575`):
  `XMEMCPY(ClientCache, row, sizeof(ClientCache))` typed the source
  as `SessionRow*` (capability-aligned) into a 4-byte-aligned
  `ClientRow[]`. Fix: re-derive the source as `(const ClientRow *)row`
  — `ClientRow` carries no capability members, so natural alignment
  matches the destination and the warning disappears without any
  capability-bearing data being involved.
- **Large THREAD_LS_T state (AP45 — NEW)**: `wolfcrypt/src/ecc.c`
  `fp_cache[FP_ENTRIES]` (~77 KB) and `wolfcrypt/src/logging.c`
  `wc_errors` queue both exceeded musl's purecap TLS capability bounds
  (~1 KB cap). Faulted with CHERITAG / CHERIBNDERR on indexed access.
  Fix: convert each to a lazy heap-allocated thread-local pointer with
  explicit cleanup. Same workaround used in PHP and Apache httpd ports.
  See AP45 in `anti-patterns-runtime.md`.
- **pthread stack size (AP14 reinforcement)**: musl's default pthread
  stack (~128 KB) overflowed under purecap in `testsuite/testsuite.test`,
  producing an opaque SIGSEGV with no CHERI fault code (raw stack
  overrun, not a capability violation). Fix: wrap both `pthread_create`
  call sites in `wolfcrypt/src/wc_port.c` with
  `pthread_attr_setstacksize(1 MiB)` under `__CHERI_PURE_CAPABILITY__`.
  **Recommended default for crypto/TLS apps under CHERI + musl:
  512 KB – 1 MiB.**
- **NEW AP54 — `__thread` / TLSDESC in shared libraries (dynamic-linking
  port).** The prior static-linking port (`--disable-shared`) did not
  encounter TLSDESC issues because all `__thread` variables used the
  initial-exec TLS model in the main executable. The dynamic-linking
  port (`--enable-shared`, producing `libwolfssl.so`) crashed on any
  access to `THREAD_LS_T` variables (`fp_cache`, `wc_errors`) because
  musl purecap's TLSDESC resolution returns untagged capabilities. Fix:
  `--disable-threadlocal` in configure, which makes wolfSSL fall back to
  mutex-based thread safety. This is the **only** configure-flag
  difference from the static-linking prior art. See AP54 in
  `anti-patterns-runtime.md`.
- **Libtool flag-stripping for `--target` and `-rtlib` (dynamic-linking
  build-system lesson).** When building shared libraries via libtool,
  the `--target=aarch64-linux-musl_purecap` and `-rtlib=compiler-rt`
  flags are stripped from link commands because libtool's flag whitelist
  does not recognise them. Without these flags, the linker picks the
  wrong (non-purecap) `compiler-rt` builtins library, causing link
  failures or silent ABI mismatch. Fix: patch the generated `libtool`
  script to add `--target=*` and `-rtlib=*` to its flag passthrough
  pattern:
  ```bash
  sed -i 's/--sysroot=\*|/--sysroot=*|--target=*|-rtlib=*|/' libtool
  grep -q -- '--target=\*' libtool || { echo "ERROR: libtool pass-through patch did not apply" >&2; exit 1; }
  ```
  This must run after `./configure` generates the `libtool` script
  (generated, not committed). Same class of build-system mitigation as
  the `-all-static` fix for libtool stripping `-static` (PHP, httpd).
- **AP44 cross-allocation refinement (sakke.c).** The prior static port
  applied `__builtin_cheri_address_set` uniformly to all constant-time
  pointer-select sites. The dynamic port's `testsuite.test` (which
  exercises SAKKE) exposed that `c[0]` and `c[1]` in `sakke.c` are
  **separate** heap allocations with independent capability bounds.
  Re-deriving from `c[0]`'s capability with an address in `c[1]`'s range
  triggers CHERIBNDERR. Fix: use `c[j^1]` array indexing (constant-time
  on `j`) instead of address-mask re-derivation for separate allocations.
  **Decision rule:** contiguous allocation = re-derive from any element;
  separate allocations = use array indexing. See AP44 in
  `anti-patterns-runtime.md`.
- **Dynamic-linking test results.** **16/21 PASS, 5 SKIP (network/interop),
  0 FAIL, 0 CHERI faults.** The dynamically-linked build (`libwolfssl.so` +
  dynamically-linked test binaries) achieves identical test coverage to the
  static build. All CHERI source fixes (AP44, AP14, AP36, AP12) transfer
  directly; `--disable-threadlocal` and the AP77 `-O2` `optnone` pin are new.
  **Correction to prior art:** the 3 encrypted-PEM failures the earlier port
  called "pre-existing PEM assertions" were a genuine CHERI-specific
  regression (AP77), not pre-existing — see the AP77 note below.
- **Build/test dependencies**: `autoconf`, `automake`, `libtool`
  (already in Docker image). `bwrap` (bubblewrap) optional only for
  `scripts/unit.test.in` isolation; falls back gracefully without it.

- **NEW AP77 — encrypted PEM keys failed to load at purecap `-O2`
  (`wc_EncryptedInfoParse`), now FIXED in the port.**
  `tests/unit.test` had failed `test_wolfSSL_PEM_PrivateKey`,
  `test_wolfSSL_PEM_write_bio_encryptedKey`,
  `test_wolfSSL_PEM_get_EVP_CIPHER_INFO` and the `test_wolfSSL_PEM_read`
  family: `wc_KeyPemToDer()` on an encrypted key (`DEK-Info: DES-CBC,...`)
  returned `BUFFER_E` (-132) while unencrypted keys decoded. **No CHERI
  fault, no warning — a silent wrong value.** Isolation: the same patched
  tree built natively passes all 1341 API tests; purecap passes at
  `-O1`/`-O0`; the `-O1` `asn.c` object alone fixes it, and
  `__attribute__((optnone))` on `wc_EncryptedInfoParse` alone fixes it. The
  function's C is well-defined (pointer comparisons and subtractions within
  one buffer), so this is a **Morello LLVM `-O2` code-generation bug, not a
  CHERI type/provenance defect.** **Fix APPLIED in the port:**
  `__attribute__((optnone))` on that one function under
  `__CHERI_PURE_CAPABILITY__ && __clang__`, body unchanged, with a comment;
  reported upstream to the toolchain. **Diagnosis warning (cost 6 fixer
  dispatches):** debug / `printf` / trace builds change code generation and
  MASK the failure — the bug first presented as an apparent "Proc-Type header
  omitted on write" value-divergence, which was a *symptom* of the
  miscompile, not the cause; most of the lost dispatches were spent
  instrumenting that symptom. Narrow by optimization level and
  object/function swaps, never by adding diagnostics. Method: debugging.md,
  *Isolate a failure that appears only under purecap at `-O2`*; see **AP77**
  in `anti-patterns-runtime.md`.
- **`scripts/ocsp-stapling.test` needs internet access** (connects to `login.live.com:443`). It
  fails with `no entry for host` in a container without network and passes with host networking.
- **REOPEN (2026-11-24) — hollow fault gate for a TLS library.** The shipped
  `test.sh` strace CHERI-fault gate covered ONLY `wolfcrypt/test/testwolfcrypt`
  (the wolfCrypt compute/KAT unit test) and reported `0 faults` — but a TLS
  library's most CHERI-relevant code is the socket/handshake path, and those live
  in `testsuite/testsuite.test` (an internal TLS client+server over loopback) and
  `tests/unit.test`. `make check`'s exit code catches a hard crash there, but a
  SILENT or masked-child capability fault (a tag-clear or wrong value that does not
  abort) goes unseen. Hardened gate: run EVERY capability-bearing binary from the
  source root under `strace -f -e trace=none -e signal=sigsegv,sigbus`, sum faults,
  fail on nonzero. Result: **0 CHERI faults on the previously-ungated TLS paths** —
  no silent capability fault was hiding behind the exit code. Same class as the
  nginx smoke-only gate and the MicroPython whole-suite rules in `debugging.md`: for
  a network library, "gate the whole suite" means "gate the handshake/socket
  binaries," not just the crypto unit test.
- **REOPEN — robust fault matcher.** The old hex-only `grep si_code=0x` was blind
  to this Morello-Linux host's SYMBOLIC `SEGV_CPERR` rendering of CHERITAG. The
  hardened gate uses `si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)` plus `BUS_ADRALN`
  (mirrors the tool's `smoke-check.sh`). This is the same cross-project platform
  fact already documented in `debugging.md` (nginx/zstd/ArduPilot/libxml2) — wolfSSL
  is a fifth confirmation; see that section rather than re-deriving it.
- **REOPEN — pinned-ref test-DATA time-bomb (authorized regeneration, not an
  assertion edit).** `test_wolfSSL_CertManagerCRL` (`tests/api/test_certman.c`)
  embeds a hardcoded DER CRL (`crl_buff`) whose `nextUpdate` was UTCTime 2026-10-05;
  past that wall-clock date wolfSSL's default CRL date check (`ASN_AFTER_DATE_E`)
  fails the `wolfSSL_CertManagerLoadCRLBuffer(...) == 1` assertion — on EVERY build,
  CHERI or not. Classified non-CHERI the native-oracle way: 0 signals under strace,
  deterministic value failure on hardcoded data, fails identically on a native
  build, and PASSED at the earlier 2026-10-02 validation. Fixed by regenerating the
  embedded vector from the committed `certs/crl/crl.der` (CA-signed by the same test
  CA, same issuer DN / revoked serial / CRL number, new `nextUpdate` Aug 2028 = the
  signing CA cert's own `notAfter`) — the assertion is unchanged. `faketime` /
  clock-pinning is NOT viable for a purecap musl binary (`LD_PRELOAD` can't cross
  the musl/purecap boundary; a container-clock override needs privileges rootless
  Docker lacks). See the pinned-ref test-data time-bomb rule in `debugging.md`.

### OpenSSL 3.6.2 lessons (core libs + CLI — remarkably CHERI-clean 600K LOC project)

> **SUPERSEDED / READ WITH CAUTION.** This subsection records the
> **scope-reduced** 3.6.2 port (`no-quic no-shared no-afalgeng no-ktls`),
> which was reopened at maximal scope on 2026-10-28 — see
> **"OpenSSL 3.6.2 MAXIMAL lessons"** below. The "2 source changes / 0 CHERI
> warnings / Trivial" conclusion here was an **artifact of disabling the
> subsystems that carry the real CHERI work** plus a hollow 3-CLI-command
> fault gate. The maximal reopen needed 7 files (+174/-22) and a full
> per-test-binary fault trace. In particular the AP52 advice below
> (`fit->itype != ASN1_ITYPE_PRIMITIVE`) is **too broad** — see the refined
> AP52 lesson and the AP52 chapter REFINEMENT note.

- **Result**: 2 source files changed, **+16 / -2 (41-line
  cherilinux.patch)** vs baseline `fe686e15d84334b284f883118ed92f64b409b3aa`
  (openssl-3.6.2). Build clean — zero CHERI warnings, zero errors.
  `apps/openssl`, `libcrypto.a`, `libssl.a` all carry
  `EF_AARCH64_CHERI_PURECAP`. **249/350 test files PASS, 77 SKIP
  (FIPS/dynamic-engine/platform-specific), 2 FAIL (non-CHERI), 0 CHERI
  faults** under strace. Difficulty **Trivial** in terms of source
  changes, despite the codebase being ~600K LOC.
- **Remarkably CHERI-clean by construction.** OpenSSL compiles with only
  2 source file changes and 0 CHERI warnings, making it one of the
  cleanest large C projects ported. Key design properties that make it
  CHERI-safe:
  - **Consistent `unsigned char *` for buffer operations** — not
    `void *` casts or integer round-trips through `uint64_t`.
  - **BN_ULONG (`unsigned long`, 8 bytes) used only for bignum
    arithmetic**, never to hold pointers. The SIXTY_FOUR_BIT_LONG
    config is safe because BN_ULONG is a pure integer type.
  - **`constant_time.h` operates exclusively on integer types**
    (`unsigned int`, `uint32_t`, `uint64_t`, `size_t`, `BN_ULONG`) —
    no pointer-typed selects, so AP44 is not exercised.
  - **No custom allocator tricks** — the secure-memory buddy allocator
    (`crypto/mem_sec.c`) stores freelist links via typed pointer stores
    from the arena base, never via byte copies or XOR encoding.
  - **No MAP_SHARED usage** in the core libraries.
  This is the **design archetype for a CHERI-clean C project**: typed
  pointer stores, integer-only arithmetic paths, no pointer bit-tagging,
  no union type-puns on pointer fields.
- **Patched files** (2): `crypto/mem_sec.c` (musl `<linux/mman.h>`
  guard + inline `MLOCK_ONFAULT` definition), `crypto/asn1/tasn_prn.c`
  (AP52 — skip NULL check for PRIMITIVE ASN1 types).
- **AP52 confirmed in a second OpenSSL version.** The ASN.1 printer
  SIGBUS BUS_ADRALN fault in `crypto/asn1/tasn_prn.c` reproduces
  identically in 3.6.2 as in 4.1.0-dev. The same fix applies: check
  `fit->itype != ASN1_ITYPE_PRIMITIVE` before the cap-sized load.
  This confirms AP52 is a stable, version-independent pattern in
  OpenSSL's ASN.1 template runtime.
- **CFLAGS-only AP12 mitigation: `-DSSL3_ALIGN_PAYLOAD=16`.** The
  default `SSL3_ALIGN_PAYLOAD=8` in `include/openssl/ssl3.h` is
  below the 16-byte capability alignment requirement. Rather than
  patching the header, pass `-DSSL3_ALIGN_PAYLOAD=16` in CFLAGS.
  **Reusable pattern: alignment constants defined as macros can often
  be overridden via `-D` in CFLAGS, avoiding source patches entirely.**
  This is the lowest-friction AP12 mitigation when the project's
  build system accepts CFLAGS overrides.
- **Scope-driven port complexity.** Compare this 3.6.2 port (no-quic,
  no-fips, no-asm, no-shared, no-afalgeng) with the 4.1.0-dev port
  (full TLS+QUIC+FIPS): 41-line patch vs 254-line patch, 2 files vs 4
  files. The difference is entirely scope-driven — QUIC adds the radix
  test-DSL AP16 fix and FIPS adds the custom Configure target.
  **Lesson: for CHERI-clean projects like OpenSSL, the patch size scales
  linearly with the number of enabled subsystems, not with LOC.**
- **musl sysroot missing kernel headers.** Three kernel headers absent
  from the Morello musl sysroot: `linux/mman.h`, `linux/version.h`,
  `linux/if_alg.h`. Mitigations: guard `linux/mman.h` include and
  define `MLOCK_ONFAULT=1` directly (musl's `sys/mman.h` provides
  `MAP_ANON`, `MADV_DONTDUMP`); disable `no-ktls` (avoids
  `linux/version.h`, `linux/tls.h`, `linux/socket.h`); disable
  `no-afalgeng` (avoids `linux/version.h`, `linux/if_alg.h`).
- **Perl-based Configure accepts rich overrides.** OpenSSL's Configure
  takes `CC=`, `CFLAGS=`, `LDFLAGS=` as positional arguments AND has
  fine-grained `no-*` feature disable flags. The combination of
  `-DSSL3_ALIGN_PAYLOAD=16` in CFLAGS and `no-asm no-quic no-ktls
  no-afalgeng` made it possible to build with only 2 source changes.
  **Lesson: invest time understanding the project's configure system
  before reaching for source patches — feature flags and macro
  overrides can eliminate entire anti-pattern categories.**
- **Test failures (2, both non-CHERI):**
  1. `02-test_errstr.t` (73/137 subtests) — musl `strerror()` returns
     different strings than glibc. Recurs in every musl-based build.
  2. `03-test_internal_poly1305.t` (1/1) — flaky under
     `HARNESS_JOBS=4`, passes when run individually. Pre-existing
     upstream race.
- **No dependencies beyond the base image.** OpenSSL's full build+test
  cycle completed with no `apt-get install`, no purecap libraries built
  from source. Perl (build-time), make, clang, lld, Morello musl sysroot,
  `morello_elf` are the only requirements — all standard cheri-pit
  baseline.
- **Reusable lessons:**
  1. A project that uses `unsigned char *` for buffer operations,
     keeps integer arithmetic separate from pointer operations, and
     avoids custom allocator tricks is likely CHERI-clean by
     construction. Check the codebase's pointer discipline before
     estimating patch size.
  2. Alignment macro overrides via `-D` in CFLAGS are the
     lowest-friction AP12 mitigation. Check the project's headers for
     overridable `#define ALIGN` constants before patching source.
  3. Feature disable flags (`no-*`, `--without-*`, `--disable-*`) can
     eliminate entire anti-pattern surfaces. For a CHERI-clean core,
     the first port should disable optional subsystems and re-enable
     them incrementally.
  4. AP52 is a stable, cross-version pattern in any framework that
     overloads pointer-typed slots with inline integer variants.
     Once identified in one version, the same fix applies to all
     versions of the same codebase. **(Refined — see the MAXIMAL
     lessons: the *mechanism* is stable, but the earlier blanket
     "skip all PRIMITIVEs" discriminator was wrong.)**

### OpenSSL 3.6.2 MAXIMAL lessons (QUIC + shared libs + AF_ALG + KTLS — the real-scope reopen)

This is the reopen of the scope-reduced 3.6.2 port above. **Headline: the
"trivial, CHERI-clean" conclusion did not survive turning the real
subsystems on.** Result: 7 source files, **+174 / -22**, difficulty **HIGH**,
**4531/4531 tests, 0 CHERI faults** over 6234 per-exec strace traces plus a
glibc same-ref native oracle. All 7 anti-patterns used were **existing ids**
(AP01, AP12, AP15, AP16, AP52, AP59, AP78) — no new APNN was needed — but
several appear in *new instances* worth reading in their chapters.

- **MAXIMAL vs scope-reduced is the central lesson.** The prior "completed"
  OpenSSL port disabled QUIC/shared/AF_ALG/KTLS and shipped a 3-CLI-command
  fault gate; it reported 2 files and 0 warnings. Re-enabling those four
  subsystems *and* fault-tracing every test binary surfaced five real CHERI
  bugs that the scope reduction and the hollow gate had hidden. **A clean
  build and a passing smoke gate prove nothing about the disabled code.**
- **One build flag unblocks both KTLS and AF_ALG.** The musl sysroot's
  `linux/` tree is empty, but `/morello/usr/include/linux/` has
  `{version,tls,socket,if_alg,aio_abi,mman}.h`. Adding
  **`-idirafter /morello/usr/include`** to CFLAGS makes both subsystems
  compile with **no source disable** — strictly better than the earlier
  port's `no-ktls no-afalgeng`. (`-idirafter` so these never shadow the
  musl sysroot's own headers.)
- **OpenSSL gotcha: KTLS is DEFAULT-OFF on linux-aarch64.** Dropping
  `no-ktls` is **not** sufficient — `ktls` is `[default]`-off on that
  platform (verified via `configdata.pm --dump`); you must pass
  **`enable-ktls`** explicitly. QUIC, shared libs, AF_ALG and dynamic
  engines all come on by *omission* of their `no-` flags; only KTLS needs
  the explicit enable.
- **`bn_nist.c` cross-version evolution — do NOT reapply the old CheriBSD
  patch.** The CheriBSD 3.0.8 integer-bitmask / `PTR_SIZE_INT` constant-time
  pointer-selection fix is **obsolete** on 3.6.2: upstream rewrote those
  selections as plain C ternaries on *live* capabilities
  (`res = cond ? r_d : c_d;`, `adjust = carry ? bn_sub_words : bn_add_words`)
  during the clang-14 strict-aliasing rework, and those are already
  capability-safe. Applying the old patch would "fix" a problem that no
  longer exists. Verified by passing the bn/ec/ecdsa recipes with no change.
- **Per-recipe CHERI-fault gate for a Perl-harness project (reusable).**
  OpenSSL's `OpenSSL::Test` wraps every test binary through `EXE_SHELL`.
  Set `EXE_SHELL` to a generated wrapper that runs each exec under
  `strace -f -o <unique-trace>` and then calls `util/wrap.pl` (EXE_SHELL
  *replaces* wrap.pl, so the wrapper must re-invoke it to keep the
  shared-lib/engine/provider env), with `HARNESS_JOBS=1`. This gives
  per-exec fault coverage over the whole suite and closes the hollow
  3-command gate. Reusable for any project whose harness funnels test
  binaries through a single launcher variable.
- **Native-oracle limitation (musl vs glibc).** There is no non-purecap
  **musl** toolchain on the host (`/morello/musl` is purecap-only and cannot
  link non-purecap), so the same-ref oracle was **glibc**-based. It proves
  the CHERI patches cause no functional regression (350 files PASS), but it
  **cannot reproduce musl-only failures** — e.g. `02-test_errstr.t`'s 73
  `strerror()` content diffs. Those are classified pre-existing **by
  mechanism** (glibc Perl computes expected strings a musl OpenSSL can't
  match), not by oracle reproduction. When your oracle libc differs from the
  target libc, libc-string tests must be triaged by mechanism.
- **AF_ALG/KTLS kernel-skip is a PASS, not a failure.** This Morello-Linux
  kernel has `CONFIG_TLS` off and all `CONFIG_CRYPTO_USER_API_*` off, so
  `socket(AF_ALG)` returns EPERM and the KTLS/AF_ALG crypto round-trips
  runtime-skip. Compile+link+load-as-purecap plus passing the fault gate for
  whatever executes is the success criterion for kernel-gated subsystems.
- **New instances to read in their chapters:** AP01 QUIC CID-map hash/order
  key truncation (`quic_srtm.c`/`quic_lcidm.c`); AP78/AP15 AF_ALG kernel-AIO
  `aio_buf` (fixed kernel ABI you can't widen → pass only the address);
  AP59 hashtable `CACHE_LINE_BYTES` (a capability-doubled entry halves a
  lockless table's capacity); AP16/AP12 radix test-harness operand alignment
  (a legitimate harness-side tag-preservation fix, not assertion tampering);
  AP52 refined to inline-value primitives only.

### OpenSSL 4.1.0-dev lessons (master, full TLS + QUIC + FIPS — first publicly-known working purecap OpenSSL port)

- **Result**: 4 source files patched, **+126 / -25 (254-line
  cherilinux.patch)** vs baseline `ecb4757b377ffb468b39bee76ed6d38f6bf51416`.
  Build clean — zero CHERI warnings, no `-Wno-cheri*` suppression.
  `apps/openssl`, `libcrypto.a`, `libssl.a`, and `providers/fips.so`
  all carry `EF_AARCH64_CHERI_PURECAP`. **365 test files / 4773
  individual tests; 330/352 (local) and 345/378 (fresh-clone) test
  files PASS; 0 CHERI faults** across both runs (strace-verified).
  Difficulty **High** (~1M LOC) but the patch is surgical because
  OpenSSL's core abstractions are already capability-clean.
- **First publicly-known working purecap OpenSSL.** CheriBSD ports
  marks OpenSSL `BROKEN_purecap_failed=1` (pinned at 1.1.1v); this
  port supersedes it on master (4.1.0-dev) at full TLS + QUIC + FIPS
  scope.
- **Patched files** (4): `Configurations/10-main.conf` (custom
  `linux-aarch64-purecap` Configure target), `crypto/mem_sec.c` (musl
  `<linux/mman.h>` guard), `crypto/asn1/tasn_prn.c` (AP52 NULL-check
  skip for PRIMITIVE types), `test/radix/terp.c` (AP16 write-side
  alignment in QUIC radix test-DSL).
- **Custom `linux-aarch64-purecap` Configure target — AP05/AP11.**
  Default `linux-aarch64` inherits `bn_ops => "SIXTY_FOUR_BIT_LONG"`,
  which assumes `sizeof(long) == sizeof(void*)` (false on purecap).
  **Inherit from `linux-generic64`** (NOT `linux-aarch64` — that auto-
  pulls perlasm) and override `bn_ops => "SIXTY_FOUR_BIT RC4_CHAR"`,
  set `asm_arch => undef`, `perlasm_scheme => undef`, and pin Morello
  CFLAGS/LDFLAGS. **Belt-and-braces**: also pass `CC=`/`CFLAGS=`/
  `LDFLAGS=` explicitly on the Configure command line in case
  internal config-merge logic prefers env/argv over the target hash.
  Ships in the patch via `openssl-prepare.sh` injecting it
  idempotently into `Configurations/10-main.conf`.
- **musl sysroot lacks `<linux/mman.h>`.** `crypto/mem_sec.c`
  includes it for `MLOCK_ONFAULT`. Linux UAPI headers are absent
  from the Morello musl sysroot; `<sys/mman.h>` under musl already
  supplies `MLOCK_ONFAULT`. One-line `__has_include` guard. Generic
  pattern: any project pulling Linux UAPI headers needs the same
  guard on musl.
- **NEW anti-pattern AP52 — cap-sized load on type-discriminated
  union slot holding a sub-cap-aligned inline value.**
  `crypto/asn1/tasn_prn.c::asn1_item_print_ctx` performed `*fld ==
  NULL` on every ASN.1 field. ASN.1 templates store either a real
  `ASN1_VALUE *` (16-byte capability, 16-aligned) or an inline
  PRIMITIVE value (`long`/`ZLONG`, 8-byte integer, 8-aligned) in
  the same slot, discriminated by `ASN1_ITEM.itype`. The cap-sized
  load against the 8-aligned slot raised **SIGBUS BUS_ADRALN** (a
  normal bus error, NOT a CHERI `si_code`). Fix: skip the NULL
  check entirely for PRIMITIVE types — value always present, slot
  never holds a nullable pointer. **The compiler cannot statically
  prove the slot is 8-aligned** (at the type level `fld` is
  `ASN1_VALUE **`), so `-Wcheri-inefficient` does not catch this;
  only runtime BUS_ADRALN surfaces it. See AP52 in
  `anti-patterns-runtime.md`.
- **AP16 write-side reinforcement — byte-stream-encoded
  capabilities in a test/script harness.** `test/radix/terp.c` (the
  QUIC radix test DSL) encoded both script operands and interpreter-
  stack values into a packed `uint8_t[]` buffer via
  `memcpy(dst, &val, sizeof(val))`. Some operands are real
  capabilities (`void *`, `helper_func_t`); the packed byte stream
  stripped tags because slots were not naturally aligned to 16
  bytes. **Fix (write side)**: add `_Alignof(type)` to
  `openc_alloc_space` / `SRDR_get_operand` so the encoder pads
  slots to the operand's natural alignment, and round
  `TERP_stk_push` / `TERP_stk_pop` `buf_len` up to `sizeof(void *)`
  so the interpreter stack never strands a capability across an
  unaligned slot. The operand buffer becomes an aligned-slot array
  rather than a packed byte stream. Alternative (read-side fix:
  deserialize integers, never reconstruct capabilities from byte
  streams) applies only if operands are *all* opaque data; here
  some are genuinely capabilities, so the write-side fix is
  required.
- **`mem_sec.c` buddy allocator worked under CHERI with ONLY the
  musl header guard.** Refutes the prior-port assumption that
  custom heap allocators inevitably need AP12 / AP38 work. The
  OpenSSL secure-memory arena uses a `char **` freelist chained
  through freed blocks; on a conventional allocator this is where
  XOR encoding (AP38) or min-size bumps (AP12) would be required.
  Under CHERI it worked unchanged **because every freelist link is
  stored via a typed pointer store from a same-provenance
  derivation** (the arena base), not via byte copies or integer
  XOR. No fault in any test recipe — though it remains a latent
  watch for workloads that exercise `CRYPTO_secure_malloc` more
  heavily. Positive example: a buddy allocator can be CHERI-safe
  by construction if its metadata path uses typed pointer stores
  throughout.
- **FIPS provider self-test passed under purecap with ZERO fixes.**
  The FIPS provider integrity check `dlopen()`s `providers/fips.so`
  at runtime, walks its sections, and verifies an in-place HMAC
  integrity digest. On many CHERI ports this would surface AP08
  (dynamic-loading capability-relocation) issues. Under Morello
  musl + clang-14 lld, the dynamic-loading capability-relocation
  path is well-handled — first publicly-known working purecap
  OpenSSL FIPS integration.
- **Configure flags (final)**:
  `linux-aarch64-purecap no-shared no-asm no-ktls no-sctp
  no-afalgeng no-padlockeng no-uplink no-zlib no-brotli no-zstd
  no-fuzz-tools no-fuzz-afl no-fuzz-libfuzzer no-docs enable-fips`.
  `no-asm` is mandatory — `crypto/{aes,bn,sha}/asm/*.pl` (~38
  files) emit AArch64 A64 using `x` registers, not Morello A64C
  `c` registers (AP10). `no-shared` builds static archives and
  sidesteps the dynamic-linker capability-relocation surface for
  the main libs (same pattern as PHP/httpd/curl).
- **NOT disabled** (per user choice, all worked under purecap):
  `enable-fips`, default `quic`, default `secure-memory`
  (`mem_sec.c`), default `engine` / `dso` / `module` /
  `dynamic-engine`, default `deprecated`. Full TLS state machine,
  QUIC packet/connection state machine, BIO-based transport, FIPS
  HMAC integrity loop, secure-heap allocator — all in scope, all
  worked.
- **Test failures (3 documented, none CHERI bugs)**:
  1. `02-test_errstr.t` — musl `strerror()` returns different
     strings than glibc. Affects every musl-based OpenSSL build.
     **Recommendation: classify musl-vs-glibc string divergence
     as a pre-existing non-CHERI failure category across all
     future ports** — recurs whenever a project's test suite
     hard-codes glibc error strings.
  2. `02-test_lhash.t` — `test_hashtable_stress` 2.5M-entry
     insert: CHERI capability overhead (16 vs 8 bytes) pushes
     the working set past memory; clean ENOMEM, no fault.
     Test-scale problem, not correctness.
  3. `03-test_property.t` — stochastic flake; passes standalone.
     Pre-existing upstream flake.
- **Anti-patterns NOT exercised** (initially feared, latent risks):
  AP12/AP26/AP27/AP38 (`mem_sec.c` buddy heap surfaces beyond the
  header guard), AP08 (FIPS dlopen self-test), AP14 (pthread
  stacks — musl 128 KB was enough), AP44 (constant_time callsites
  in BN/EC/RSA blinding), AP17–AP22 (`crypto/punycode.c` — nqminds
  CVE-2022-3602 historical report did NOT reproduce). All remain
  latent risks for workloads exercising these surfaces more
  heavily than the upstream test recipes.
- **Docker dependencies: NONE.** OpenSSL's full build + test cycle
  completed inside the existing `claude-code` container with no
  `apt-get install`, no `curl`/`git clone` of third-party deps, no
  purecap libraries built from source. `perl` (host), `make`,
  `clang`, `lld`, Morello musl purecap sysroot, `morello_elf` are
  the only requirements — all standard cheri-pit baseline.
- **Reusable lessons**:
  1. Crypto/TLS libraries are not inherently CHERI-hostile. As
     with wolfSSL, the TLS layer proper needed zero changes.
  2. FIPS dlopen + HMAC integrity self-test is achievable under
     purecap — Morello musl ld.so handles capability relocations
     for dynamically-loaded providers correctly out of the box.
  3. Custom secure-memory allocators with typed-pointer-store
     freelists can be CHERI-clean without code changes — the
     decisive property is "freelist links written via typed
     pointer stores from a same-provenance base".
  4. Type-discriminated union slots that overload a pointer slot
     with an inline integer require the discriminator check
     *before* the pointer load (AP52).
  5. Write-side alignment for byte-stream-encoded capabilities:
     when a test DSL or script harness encodes operands of mixed
     pointer/integer types into a packed buffer, align slots to
     the operand's natural alignment on the *encoder* — not just
     the decoder.
  6. **Build-config layer is the right place to fix BN-style
     `SIXTY_FOUR_BIT_LONG` assumptions** — a single custom
     Configure target captures AP05/AP11/AP10 without touching
     any source files. Generalizes to any OpenSSL-like build that
     selects per-arch C dialects via a config table.

### nginx 1.29.7 lessons (canonical "MAP_SHARED everywhere" port — re-validated 2026-05-05)

- **Result**: 29 files changed, +1631/-185 vs baseline
  `a29476464cc86092135401bdcad91e4d38ac6b6d`. Build produces a
  purecap binary (`EF_AARCH64_CHERI_PURECAP`); 59/233 nginx-tests
  files pass with **0 CHERI faults** across the entire suite.
  Remaining failures are 403 Forbidden (filesystem permissions) and
  test-infrastructure issues, not CHERI faults.
- **Default prepare disables PCRE2/zlib-dependent modules.** The
  Morello musl sysroot has no purecap PCRE2 or zlib. The default
  `nginx-prepare.sh` therefore configures with `--without-pcre
  --without-http_rewrite_module --without-http_gzip_module`. To
  re-enable: build a purecap PCRE2/zlib and install into
  `/morello/musl/lib` + `/morello/musl/include`, then drop the
  `--without-*` flags (or pass `--with-pcre=/path` for a custom
  PCRE2 location).
- **MAP_SHARED is the entire port.** The slab allocator
  (`ngx_slab_pool_t`), shared rbtrees (limit_conn), shared
  rbtree+queue pairs (limit_req), and round-robin upstream zones all
  hold pointer fields in MAP_SHARED. Every one becomes
  `ngx_shm_addr_t` (= `size_t`) at rest, re-derived via
  `ngx_shm_ptr(base, addr)` (= `__builtin_cheri_address_set(base, addr)`)
  at use. Function pointers cannot live in MAP_SHARED at all —
  callbacks must be parameters at each call site, not struct fields.
- **Two scaling techniques worth importing into other shm-heavy ports:**
  1. **Parallel "shm" struct types.** Define `ngx_shm_rbtree_t`,
     `ngx_shm_rbtree_node_t`, `ngx_shm_queue_t` whose link fields are
     integer offsets. Modules that need both the regular and the shm
     variant `#if defined(__CHERI_PURE_CAPABILITY__)` between them.
  2. **Tag-based dual-context discriminator.** When the same struct
     must work in MAP_SHARED *and* as a process-local global (nginx
     `ngx_shmtx`), store a `void *shm_base` and inspect
     `__builtin_cheri_tag_get(shm_base)` at runtime. tag=0 →
     MAP_SHARED path; tag=1 → process-local path. Same lock/unlock
     API in both cases.
- **AP46 — bulk memcpy into MAP_SHARED clears tags (NEW).**
  `ngx_http_upstream_zone_module.c` cloned full
  `ngx_http_upstream_rr_peer_t` structs into slab via a single
  `ngx_memcpy`. Even after re-typing every pointer field to
  `ngx_shm_addr_t`, the bulk memcpy stores capability-width and
  silently clears tags on the destination side. The fault doesn't
  appear at the memcpy — it appears at the first deref of any field
  that was capability-sized at the source. **Fix**: copy individual
  scalar fields, never bulk-memcpy a struct that contains pointers
  into MAP_SHARED.
- **AP47 — cross-pool-block capability derivation (NEW).** The
  `ngx_http_upstream_rr_peers_t` struct and its peer array can land
  in different `ngx_palloc()` blocks. Using the peers struct address
  as the capability-derivation base (`__builtin_cheri_address_set(
  (void*)peers, addr_of_peer)`) yields a capability whose *bounds*
  cover the peers struct's pool block, not the array's. First deref
  is OOB. **Fix**: store `pool_peers_base` (a full capability to the
  array) on the outer struct; derive peer pointers from that base.
- **AP48 — sockaddr copy length must equal `socklen`, not the union
  max (NEW).** `ngx_rrpeer_set_sockaddr` originally copied
  `sizeof(ngx_sockaddr_t)` (~112 bytes for the worst case
  `sockaddr_un`) from a sockaddr that may sit near the end of a pool
  block with only ~48 bytes of headroom. Conventional hardware
  ignores the over-read; CHERI traps with CHERIBNDERR inside the
  memcpy. **Fix**: copy only `socklen` bytes (16 for IPv4, 28 for
  IPv6).
- **Configure script gotcha (AP11).** `auto/types/sizeof` rejects
  16-byte pointers. Patch the `case` to accept `16)`. This single
  edit gates the entire build — without it, configure aborts before
  any source compiles.
- **Slab allocator details.**
  - `ngx_slab_page_s.next` becomes `ngx_shm_addr_t` with a
    `ngx_slab_page_set_next()` macro.
  - Bitmap word size uses `ngx_slab_uint_t` (= `size_t`, 8 bytes)
    instead of `uintptr_t` (16 bytes on CHERI). Add the
    `NGX_PTR_SIZE == 16` case reusing the 64-bit bitmap constants
    (AP32).
  - `setproctitle` is disabled on CHERI — argv manipulation crosses
    tight per-string capability bounds (CHERIBNDERR).
  - `ngx_create_pool()` enforces a minimum pool size on CHERI to
    cover larger pointer-containing pool headers.
- **Test strategy.** nginx-tests is a separate repo
  (`https://github.com/nginx/nginx-tests`); use Perl `prove` with
  `TEST_NGINX_BINARY=./objs/nginx`. The load-bearing pass criterion
  is "0 CHERI faults across the whole test corpus", *not* the pass
  count — a permissions/test-infrastructure failure is a non-CHERI
  failure and does not block the port. Confirm via `grep -c
  'si_code=0x[acd]'` over a strace pass.

### nginx 1.30.2 lessons (COMPLETE shm offset conversion — the "whole port")

> **Correction (supersedes the earlier 1.30.2 note).** An earlier pass
> recorded 1.30.2 as a "lighter, compile-time-only" re-port (13 files,
> +177/-75, 206/490, MAP_SHARED left open) and drew the lesson that "a
> compile-clean baseline with open MAP_SHARED work is a valid deliverable."
> The finished port proves that framing wrong for nginx: the deliverable
> went all the way to a **complete offset conversion of the entire shared-
> memory subsystem**. The numbers and lessons below replace it.

- **Result**: 27 files changed, +1899 / -605 vs upstream baseline
  `a92a537860c7b87d3793d9eb41c9cf3ed833b53c` (release-1.30.2,
  nginx-1.30.2-RELEASE). Build clean — zero CHERI warnings, zero errors;
  `objs/nginx` carries `EF_AARCH64_CHERI_PURECAP`. **176/493 nginx-tests
  files pass, 315 skipped, 2 non-passers, 0 CHERI faults** (strace,
  `si_code 0x[acd]` = 0). Difficulty **Very High**. Both non-passers are
  proven non-CHERI: `http_header_buffers.t` (an unavoidable ABI pool floor,
  below) and `proxy_bind_transparent.t` (needs the TPROXY kernel capability;
  fails on a native build too). The 315 skips are environmental (no
  stream/http_v2/http_v3 modules built; no perl `IO::Socket::SSL`/`FCGI`/
  `Cache::Memcached`), not CHERI. (The lower *raw* pass count vs the earlier
  206/490 note is purely a fresh-worktree skip artifact — more optional perl
  modules absent — not a regression; every previously-failing MAP_SHARED
  test that can run now PASSES.)
- **The whole port is the shm subsystem (AP40/AP58).** On CHERI-Linux/musl
  the kernel strips the capability tag on any store into a MAP_SHARED region,
  so a pointer stored into a slab-backed zone comes back untagged and faults
  on deref (CHERITAG 0xa) — or on the store itself (CHERIPERM 0xd) — even in a
  single process. Every zone-resident structure had to move to **integer
  offsets re-derived from a process-local, full-zone base capability**:
  slab/shmtx/pool/rbtree/queue got new offset-based APIs (`ngx_shm_*`,
  `ngx_shm_rbtree_*`, `ngx_shm_queue_*`) on the SAME node/tree/queue types,
  and *every* consumer was routed through them — limit_conn, limit_req, the
  SSL session cache, the proxy/file-cache `keys_zone` (19 proxy_cache files /
  265 subtests), and the upstream shared zone (round-robin peers +
  balancers + the runtime dynamic-DNS `resolve` path). On non-CHERI the whole
  layer collapses to plain pointer ops. This is the confirming nginx instance
  for AP40 and AP58.
- **A tag/bounds DUAL-CONTEXT accessor for structs used in BOTH pool memory
  and shm (`ngx_rr_deref`).** The upstream round-robin peer structs live in
  process-local pool memory for a non-zoned upstream but in the shm zone for a
  `zone` upstream. One accessor handles both: if the stored field is a tagged
  capability (tag=1) use it directly; if it is an untagged in-zone address
  (tag=0) re-derive it from a zone-spanning base. This is the AP40 idiom #2
  (tag-based discriminator) taken to a whole balancer with ~147 pointer-field
  sites — the same `_deref` at every read site avoids parallel struct types.
- **Three CHERI failure shapes the offset conversion CANNOT express — three
  NEW anti-patterns:**
  1. **A callback/timer object cannot be offset-converted; it must be
     RELOCATED (NEW AP71).** The dynamic-DNS resolvable host embedded an
     `ngx_event_t` timer *inside* the shm zone — a process-local rbtree node
     with a function-pointer `handler` and capability `data`/`log`. Storing
     those into the zone faulted CHERIPERM at `init_worker`/`ngx_add_timer`
     on *every* `server ... resolve` in a `zone`. There is no offset for a
     function pointer; the fix moves the whole event into a per-worker
     `ngx_http_upstream_zone_resolve_ctx_t` allocated from `cycle->pool` and
     recovers it in the handler by cast. Only zone-resident *data* stays
     offset-converted.
  2. **A `**pp` intrusive-list splice can't carry a re-derivation base (NEW
     AP72).** The classic `for (pp=&head; *pp; pp=&(*pp)->next) …; *pp = …`
     idiom takes the address of the link *slot*, but in an offset list that
     slot is a bare address with no base capability. Replaced with an
     explicit `(prev, peer)` walk that re-derives each node from the zone base
     and writes links via `ngx_shm_pset`.
  3. **`ngx_http_upstream_tries` raw-dereferenced `peers->next`.** For a
     shared zone the primary→backup list link is an untagged in-zone address;
     `(p)->next->tries` faulted CHERITAG at `init_round_robin_peer` on the
     all-down backup path. Re-derived via `ngx_rr_deref` (AP40/AP47/AP48).
- **Two non-shm CHERI bugs, both `uintptr_t`/`sizeof` width mistakes, found
  ONLY via a native oracle:**
  - **Access-log short-copy packed bytes into a `uintptr_t` above the 64-bit
    word (NEW AP73).** The literal optimization packed a short string into
    `op->data` (a 128-bit `uintptr_t`) via `<<=`/`>>=`; only the low 64 bits
    round-trip, so a 10-byte literal silently lost byte 8. Fix: cap the inline
    pack path at `sizeof(uint64_t)` under purecap.
  - **SSI `lengths` array sized `sizeof(size_t *)` but indexed as `size_t`
    (NEW AP74).** `ngx_array_init(..., sizeof(size_t *))` = 16-byte stride,
    but the elements were `size_t` (8-byte index stride), corrupting
    multi-part `$var`+literal expansion (ssi_if / subrequest_output_buffer /
    proxy_keepalive inmemory). Fix: `sizeof(size_t)`. A latent upstream bug,
    benign only where `sizeof(T*)==sizeof(T)`.
- **CHERI raises struct-minimum config floors — a documented behavioral
  limitation, NOT a port bug.** `sizeof(ngx_pool_t)` is 160 under 16-byte
  pointers (vs ~80 native), so `NGX_MIN_POOL_SIZE` becomes 224 (vs 112). A
  config setting `connection_pool_size 128` is **correctly rejected by
  unmodified upstream** — accepting it would require masking a legitimate
  "too small" error or 8-byte pointers, neither capability-safe. Per the
  PROHIBITED rules the test (`http_header_buffers.t`) was left unmodified.
  Some upstream tests hard-code sizes invalid under CHERI's larger ABI
  (related to AP42/AP66). Not a CHERI fault.
- **Methodology: a NATIVE (non-CHERI, same-ref) reference build run through
  the IDENTICAL harness is the output oracle that classifies a failing test.**
  Pass native / fail purecap ⇒ CHERI-caused; fail both ⇒ pre-existing or
  environmental. This diff caught **4 failures a fixer had mislabeled
  "pre-existing"** (the access_log byte-drop and the three SSI-stride
  targets) — they were CHERI-caused all along — and confirmed
  `proxy_bind_transparent.t` and the pool-floor test as genuinely non-CHERI.
  Without the oracle these silent-corruption bugs (no `si_code`, no warning)
  are nearly undiagnosable. See the debugging chapter.
- **ngx_int_t/ngx_uint_t typedef fix -- reusable pattern for
  project-defined "pointer-sized integer" types (AP01 variant).**
  nginx typedefs `ngx_int_t` as `intptr_t` and `ngx_uint_t` as
  `uintptr_t`. On CHERI purecap these become capability types (128-bit
  `__intcap` / `unsigned __intcap`), causing ~185 provenance warnings
  because arithmetic on capability-width values propagates provenance
  metadata even when no pointer semantics are intended. Fix: under
  `__CHERI_PURE_CAPABILITY__`, typedef as `ptrdiff_t` / `size_t`
  instead. These are the correct 8-byte "pointer-difference-sized"
  and "address-sized" integer types that match the original intent
  without carrying capability metadata. **This is a new sub-pattern
  of AP01: projects that define their own "pointer-sized integer"
  types via `intptr_t`/`uintptr_t` (nginx, APR `apr_uintptr_t`,
  SQLite `uptr`, wolfSSL `wc_ptr_t`) need a CHERI branch selecting
  a non-capability integer type when the type is used for arithmetic,
  not pointer round-trips. The key diagnostic is a flood of
  `-Wcheri-provenance` warnings on non-pointer arithmetic expressions.**
- **variables_hash_bucket_size default too small for CHERI.** The
  default `variables_hash_bucket_size 64` is sized for 8-byte
  pointers. On CHERI where hash elements include 16-byte capability
  pointers, the default is too tight, causing 101 "could not build
  variables_hash_table" warnings in the test suite. Not a crash or
  CHERI fault, but a configuration-level issue. Fix: nginx.conf
  test configurations should set `variables_hash_bucket_size 128`.
  **Reusable observation: projects with hash tables that size buckets
  based on pointer width may need configuration-level tuning on CHERI,
  even when the code compiles and runs correctly.**
- **Full feature set achieved with sysroot dependencies.** Unlike the
  1.29.7 port (which disabled PCRE2/zlib), the 1.30.2 port builds
  with `--with-http_ssl_module --with-pcre` plus zlib, using
  pre-built purecap static libraries from the Morello musl sysroot
  (`/morello/musl/lib/libpcre2-8.a`, `libssl.a`, `libcrypto.a`,
  `libz.a`). No separate dependency builds needed. **Lesson: when
  sysroot pre-built purecap libraries are available, enable the full
  feature set from the start -- it exercises more code paths and
  provides better test coverage.**
- **Every runnable MAP_SHARED test now PASSES.** vs the 1.29.7 port's
  59/233 baseline, the full offset conversion recovered limit_conn/limit_req
  (7 files, 64 subtests), proxy_cache (19 files, 265 subtests), the upstream
  shared zone (upstream_zone{,_ssl}) and the dynamic-DNS resolve cluster (6
  files) — all previously "Can't start nginx" MAP_SHARED crashes, now green
  with 0 CHERI faults. The only two non-passers are non-CHERI (pool-floor ABI
  test + TPROXY env). The 315 skips are environmental (absent optional modules
  / perl libs), and the balancer regression gate (upstream / hash /
  least_conn / keepalive / max_conns / sticky / sticky_route / random; 306+
  subtests) stayed green throughout.
- **Patched files** (27) span the whole shm subsystem and its consumers:
  `auto/types/sizeof` (AP11); `src/core/ngx_config.h` (AP01 typedef + the
  `ngx_shm_*` offset-helper layer, AP40/AP58); `ngx_crc32.c` (AP01);
  `ngx_slab.{c,h}` (AP40/AP58 + AP32 bitmap word size); `ngx_shmtx.{c,h}`,
  `ngx_cycle.c`, `ngx_rbtree.{c,h}`, `ngx_queue.h` (AP40/AP58 shm APIs);
  `ngx_palloc.c` (AP12/AP36); the zone consumers `ngx_http_limit_conn_module.c`,
  `ngx_http_limit_req_module.c`, `ngx_event_openssl.c`,
  `ngx_http_file_cache.c` (AP40/AP58); the upstream shared zone
  `ngx_http_upstream_zone_module.c` (AP40/AP46/AP47/AP48/AP58 + NEW AP71/AP72)
  and `ngx_http_upstream_round_robin.{c,h}` (AP40/AP47/AP48/AP58 + tries
  re-derive); `ngx_http_geo_module.c` (AP34); four upstream balancer modules
  (AP01 provenance); `ngx_http_log_module.c` (NEW AP73);
  `ngx_http_ssi_filter_module.c` (NEW AP74); `ngx_setproctitle.h` (setproctitle
  disabled — argv/environ per-string bounds, CHERIBNDERR).
- **Four NEW anti-patterns minted (AP71–AP74).** AP71 (relocate an in-zone
  callback/timer object to per-worker memory), AP72 (`**pp` splice can't carry
  a re-derivation base → explicit `(prev,peer)` walk), AP73 (`uintptr_t`
  byte-pack drops bytes >64-bit word), AP74 (`sizeof(T*)` vs `sizeof(T)` array
  stride). The AP40/AP46/AP47/AP48/AP58 catalog covered the *bulk* shm work;
  the four new IDs capture what offset conversion alone could not express.
- **No dependencies beyond the sysroot.** PCRE2, zlib, OpenSSL are pre-built
  purecap static libs in `/morello/musl/lib/`; the Dockerfile is
  `FROM cheri-linux` with no extra dependency installation.
- **Reusable lessons:**
  1. For a MAP_SHARED-heavy server, the shm offset conversion **is** the
     port — a compile-clean binary is only the starting line, not a
     deliverable. Budget for converting slab/rbtree/queue plus *every* zone
     consumer, and for the callback/list edge cases (AP71/AP72) the data
     conversion doesn't reach.
  2. Project-defined "pointer-sized integer" types via `intptr_t`/`uintptr_t`
     (nginx `ngx_int_t`/`ngx_uint_t`, APR `apr_uintptr_t`, SQLite `uptr`,
     wolfSSL `wc_ptr_t`) are a systematic AP01 source: when used for
     non-pointer arithmetic, redirect to `ptrdiff_t`/`size_t` under
     `__CHERI_PURE_CAPABILITY__` (the tell is a flood of `-Wcheri-provenance`).
  3. Build a **native, same-ref reference and run the identical harness as an
     output oracle** to classify each failure (pass-native/fail-purecap =
     CHERI; fail-both = pre-existing/env). It is the only practical way to
     catch silent width/stride bugs (AP73/AP74) that emit no `si_code` and no
     warning — and it caught 4 failures a fixer had mislabeled "pre-existing."
  4. `variables_hash_bucket_size 64` (default) is sized for 8-byte pointers;
     with 16-byte capability hash elements it is too tight (101 "could not
     build variables_hash_table" warnings). Set it to 128 in test configs —
     a config-level consequence of pointer-width-derived sizing, not a fault.
  5. Some upstream tests hard-code sizes that are invalid under CHERI's larger
     ABI (`connection_pool_size 128` < the 160-byte pool header ⇒ correctly
     rejected). That is a documented behavioral limitation, not a port bug;
     per PROHIBITED rules the test stays unmodified.
  6. Test suites that talk to the target over a protocol (nginx-tests via
     HTTP) run their harness natively — no need to port the test framework.

### nginx 1.30.2 comprehensive-module re-open lessons (http_v2 + full stream + mail + threads; the shm-only port's green gate was hollow)

> **This re-open extends the shm-only 1.30.2 recipe above to the full
> module set** (`http_v2`, `stream` + `stream_ssl` + `stream_realip` +
> `stream_ssl_preread`, `mail` + `mail_ssl`, `threads`, `http_realip`,
> and the common `http_*` modules; **NO QUIC/http_v3**). Final:
> **41 files, +2860 / -953** vs the same pinned ref
> `a92a537860c7b87d3793d9eb41c9cf3ed833b53c`; **413/413** (the test.sh
> `CHERI_PIT_TESTS` good/total contract), **0 CHERI faults**, full suite
> Files=512 / Tests=6056, reproducibly docker-validated. Supersedes the
> shm-only metrics above for the module scope it adds.

- **The highest-value lesson: the shm-only port's "0 faults" was a HOLLOW
  GATE.** The committed shm-only recipe's `test.sh` straced only a
  `smoke.sh` driver, and that driver exercised only the modules the
  shm-only build enabled. It reported `faults: 0` and the port was recorded
  capability-clean. Enabling the full module set and running the WHOLE
  suite against a **native same-ref oracle** found **four real CHERI faults
  the smoke gate had never touched**: HPACK Huffman silent header
  corruption (AP59), the OCSP stapling shm cache (AP40/AP58), the binary
  `geo` base (AP40/AP58), and the entire `src/stream/` subsystem
  (AP40/46/47/48/58/71/72/73). **Never declare a module capability-clean
  from a gate that does not run it** — see the debugging chapter's
  "A smoke-only strace gate is blind to every module the smoke driver
  omits" and "A CHERI fault gate that does not cover the WHOLE suite is
  vacuous."
- **Twin-subsystem porting method: `src/stream/` is a near-exact copy of
  `src/http/`, so the port is a MIRROR, not new research.** nginx's
  stream-side upstream-zone, limit_conn, log, geo, and balancer modules are
  line-for-line siblings of the already-committed HTTP-side equivalents. The
  entire incremental shm risk lived in `src/stream/`; http/v2 and mail
  compiled with **zero** CHERI warnings. Every fix was a direct port of a
  committed HTTP-side helper: `ngx_shm_rbtree_*` / `ngx_shm_queue_*` /
  `ngx_rr_deref` / `ngx_shm_pset`, the per-worker resolve-ctx relocation
  (AP71), the explicit `(prev,peer)` walk (AP72), the `socklen` copies
  (AP48), and the AP73 inline-short-copy cap at `sizeof(uint64_t)`.
  **Lesson: when a codebase has parallel subsystems and one is already
  ported, diff the two, direct the fixer at the committed sibling as the
  template, and budget "mirror" effort, not "research" effort.** Scope the
  patterns scan to *newly-enabled* code only — the core/shm/slab/zone work
  was already resolved and did not need re-scanning.
- **HPACK silent corruption from a pointer-size `#if` (AP59, confirmed +
  generalized).** `src/http/ngx_http_huff_encode.c` guarded its 8-byte
  accumulator-write with `#if (NGX_PTR_SIZE == 8)` as a proxy for
  `sizeof(ngx_uint_t) == 8`. On purecap `NGX_PTR_SIZE == 16` but
  `ngx_uint_t` stays an 8-byte `unsigned long`, so the 4-byte `#else` path
  wrote half the accumulator → every HPACK-Huffman-encoded response header
  silently corrupted (no `si_code`, no warning; cleared ~23 h2/grpc files
  with one line). Fix: `#if (NGX_PTR_SIZE == 8) || defined(__CHERI_PURE_CAPABILITY__)`.
  This broadens AP59 from the ternary form to **any `#if`/ternary that
  uses a pointer-size token as a stand-in for an integer/value width.**
- **OCSP stapling shm response cache (AP40/AP58, confirmed instance).** The
  `ngx_ssl_ocsp_cache_node_t` embedded rbtree+queue was never offset-
  converted → CHERIPERM in `ngx_ssl_ocsp_cache_init`; fixed by mirroring the
  SSL session cache in `ngx_event_openssl.c`. A reminder that the offset
  conversion is **per-consumer** — every new MAP_SHARED zone a module adds
  is a fresh AP40/AP58 site, however well the core shm layer is ported.
- **strace renders CHERITAG (`0xa`) SYMBOLICALLY as `SEGV_CPERR` on this
  host** while `0xc`/`0xd` print as hex. A hex-only fault-gate regex
  (`si_code=0x[abcd]`) silently misses the most common CHERI fault; harden
  it to `si_code=0x[abcd]|si_code=SEGV_C[A-Z]+ERR`. See the debugging
  chapter. (Also recorded as a shared-tooling Infra Suggestion to harden
  `smoke-check.sh`'s `FAULT_RE`.)
- **Anti-hollowness gates a shipped `test.sh` needs:** a RUN-FLOOR gate so
  silent mass-skips FAIL (`prove`'s `Files=` counts SKIPs as present — a
  files/tests floor alone is met by a fully-skipped suite); the whole suite
  (not a smoke driver) straced as the fault backstop; the external
  nginx-tests repo PINNED to a ref (it grew 493→512 during the port, rotting
  the filename-keyed allowlist); and a bounded single serial retry of failed
  files so one parallel-load timing flake cannot fail the gate. All five
  allowlisted non-passers were native-oracle-proven non-CHERI (two
  larger-ABI pool-size floors the config exceeds, two TPROXY-kernel env
  tests that fail natively too, and the timing flake).
- **No new dependencies.** The comprehensive module set adds no link deps
  beyond the sysroot: `stream_ssl`/`mail_ssl` reuse `-lssl`/`-lcrypto`,
  http_v2 HPACK/ALPN reuse `-lz`/`-lssl`, threads uses the sysroot
  libpthread. The purecap source build stays `FROM cheri-linux`. The Perl
  test-harness modules (IO::Socket::SSL, FCGI, Cache::Memcached, etc.) are
  HOST/native apt packages in `projects/nginx/Dockerfile` — never purecap.

### SQLite 3.53.0 lessons (canonical "compiles clean, crashes silently" port)

- **Zero compile diagnostics, fatal at runtime.** Pristine SQLite
  builds clean under the full purecap flag set with no warnings — but
  the resulting `sqlite3` CLI faults silently on real workloads. The
  entire port is alignment work that the compiler cannot see. Always
  treat "compiles cleanly" as the *start* of a CHERI port for any
  project with custom sub-allocation, never the end.
- **Pervasive alignment macro = systematic replacement.**
  `ROUND8(x) (((x)+7)&~7)` is used in 15+ files for sub-allocation
  layout. Add a parallel `ROUNDPTR(x)` (16-byte under
  `__CHERI_PURE_CAPABILITY__`, falls back to `ROUND8`) and replace
  `ROUND8` only in pointer-bearing layouts. Leave `ROUND8` alone for
  scalar-only layouts so the diff stays surgical.
- **Composite expressions must round on the outside.**
  `SZ_VDBECURSOR(N) = ROUND8(offsetof(...)) + (N+1)*sizeof(u64)` is
  16-byte aligned in its first term but the sum is only 8-byte aligned;
  the `BtCursor` placed immediately after lands misaligned. Wrap the
  *whole* expression in `ROUNDPTR`, not just the inner term. Same
  pattern applies anywhere `ROUND8(x) + y*sizeof(...)` appears.
- **Custom allocator headers add bytes too.** `mem1.c` prepends an
  8-byte `sqlite3_int64` header to every malloc result to track size.
  Even though musl returns 16-aligned memory, an 8-byte header shifts
  the user pointer to 8-aligned. Pad the header to 16 bytes under
  purecap. Any project with an N-byte allocator preamble where N < 16
  has the same defect (PHP `zend_mm`, see also AP12/AP37).
- **Cross-check against the CheriBSD ports tree.** Three SQLite defects
  surface only with broad workloads and are *not* fixed by ROUND8→ROUNDPTR
  alone. They are fixed in `CTSRD-CHERI/cheribsd-ports/databases/sqlite3`
  but easy to miss when reading the symptom-driven build log:
  1. `vdbeapi.c nullMem` static — needs `__attribute__((aligned(16)))`
     under `__CHERI_PURE_CAPABILITY__` (pristine has only an 8-byte
     attribute under `SQLITE_DEBUG && __GNUC__`).
  2. `pcache1.c` szExtra threshold — `assert( szExtra < 300 )` must
     become `< 400` because `PgHdr` grows when its capability-pointer
     fields widen 8→16 bytes.
  3. `btree.c aSpace1` divider-cell scratch — pristine has
     `aSpace1 = (u8*)&b.szCell[nMaxCells];` with **no rounding at all**.
     Add `(u8*)ROUNDPTR((uptr)&b.szCell[nMaxCells])` (where
     `uptr = uintptr_t` under purecap so capability provenance is
     preserved).
  When a CheriBSD ports patch exists for any future port target, scan
  it for fixes that aren't visible in the symptom-driven build/test
  loop.
- **Clang 14 `_Alignas` declarator-position gotcha.** `_Alignas(16)`
  attached to a `static const Mem nullMem` declarator produced an
  `expected ';'` parse error under Morello Clang 14. The GCC attribute
  spelling `__attribute__((aligned(16)))` was accepted in the same
  position. Prefer the GCC spelling for static initializers.
- **Test strategy when the canonical harness needs a missing dep.**
  SQLite's `.test` suite is TCL-driven and requires `libtcl` (not in the
  musl purecap sysroot). Substitute a hand-written CLI-driven test
  script (15 tests covering CREATE/INSERT/SELECT, indexes, WAL,
  transactions, JSON, recursive CTE, aggregates, integrity_check) plus
  a mandatory strace pass asserting **zero** `si_code=0x[acd]` entries.
  "0 CHERI faults under strace on the full smoke run" is the
  load-bearing assertion — it catches the silent-misalignment class of
  bug that the test outputs alone would miss.
- **Amalgamation build needs `make clean` after every src edit.** The
  `Makefile.linux-generic` overlay regenerates `sqlite3.c` from `src/*.c`
  via the amalgamation step, but the resulting `.o` is not invalidated
  by edits to individual `src/` files. Always pair source changes with
  `make clean`.
- **No external dependencies needed.** With
  `SQLITE_OMIT_LOAD_EXTENSION`, `SQLITE_MAX_MMAP_SIZE=0`, and the TCL/
  readline/zlib disables, SQLite ports against just the Morello
  toolchain and standard build tools — no extra Docker packages, no
  purecap libraries to build first.

### SQLite 3.53.2 lessons (re-ported, minimal 3-file patch with full-featured CLI)

- **Result**: 3 files changed, +41 / -18 vs upstream baseline
  `ccc132c5be20ab5c755c97a08d06b1b592fef330` (version-3.53.2). Build
  produces a full-featured `sqlite3` CLI with readline, zlib, and
  ncurses support, carrying `EF_AARCH64_CHERI_PURECAP`. **3/3 tests
  PASS (smoke, functional, strace CHERI fault check), 0 CHERI
  faults.** Difficulty **Low** -- down from Medium on 3.53.0 (20 files,
  +114/-59) because the re-port targeted only the three load-bearing
  files.
- **Re-port stability: same anti-patterns, smaller patch.** All four
  anti-patterns from the 3.53.0 port (AP01, AP12, AP36, AP37)
  reproduced identically in 3.53.2. The patch shrank from 20 files /
  +114/-59 to 3 files / +41/-18 by redefining `ROUND8`/`ROUNDDOWN8`
  in place (under `__CHERI_PURE_CAPABILITY__` guard) rather than
  introducing a parallel `ROUNDPTR` macro and replacing call sites.
  **Lesson: for sub-allocation alignment macros used pervasively,
  redefining the existing macro under a CHERI guard is smaller and
  more maintainable than adding a parallel macro.** The tradeoff:
  all ROUND8 call sites (including scalar-only layouts) get 16-byte
  rounding, which wastes a few bytes but eliminates any risk of
  missing a pointer-bearing site.
- **AP01 variant: project-defined integer type falls through to
  narrow width.** SQLite's `uptr` typedef has a three-way branch:
  `uintptr_t` (if `HAVE_STDINT_H`), `u32` (if `SQLITE_PTRSIZE==4`),
  or `u64` (else). On CHERI purecap, `SQLITE_PTRSIZE` evaluates to
  16 -- not 4, not 8 -- so `uptr` falls through to `u64` (8 bytes),
  which cannot hold a 16-byte capability. This is invisible at
  compile time because `u64` is large enough for address arithmetic;
  it manifests as silent tag loss at runtime wherever `uptr` is used
  to round-trip a pointer. Fix: add a
  `#elif defined(__CHERI_PURE_CAPABILITY__)` branch selecting
  `uintptr_t` before the `SQLITE_PTRSIZE==4` check. **General
  rule: when a project defines its own pointer-width integer typedef
  with a `sizeof(void*)` switch, check whether the switch handles
  16. If not, add an explicit CHERI branch -- the `else` fallback
  is almost certainly too narrow.**
- **Autosetup configure handled cross-compilation well.** SQLite's
  autosetup (not autoconf) configure accepted `--host=aarch64-linux-musl`
  and `CC_FOR_BUILD=cc` cleanly. The `CC_FOR_BUILD` variable controls
  host-side tool compilation (lemon, mkkeywordhash), keeping it
  separate from the purecap `CC`. Combined with
  `ac_cv_sizeof_void_p=16`, the configure step required no patches.
  **Reusable pattern for autosetup: `CC_FOR_BUILD=cc` is the
  autosetup equivalent of autoconf's `CC_FOR_BUILD` / `BUILD_CC` --
  always set it explicitly when cross-compiling to prevent the build
  system from trying to run purecap binaries on the host.**
- **Full-featured CLI build with purecap dependencies.** Unlike the
  3.53.0 port (which disabled readline/zlib), this port builds zlib
  1.3.1, ncurses 6.4, and readline 8.2 as purecap static libraries.
  All three compiled cleanly with zero CHERI warnings. Dependencies
  are built from source inside `build.sh` (installed to
  `/opt/cheri-deps/sqlite/`), keeping them project-local. **Lesson:
  zlib, ncurses, and readline are trivially CHERI-clean -- they can
  be built from source as purecap static libraries with no patches,
  making them safe to include in any port that needs them.**
- **`-Wcheri-inefficient` advisory at `sqlite3BtreeOpen`
  (informational, not a bug).** The compiler emits a
  `-Wcheri-inefficient` note for a capability load in the btree open
  path. Inspection confirmed this is a performance advisory (the
  load is correctly aligned but the compiler cannot prove it
  statically), not a correctness issue. No CHERI faults triggered
  at runtime through this code path. **Distinguish
  `-Wcheri-inefficient` from `-Wcheri-capability-misuse`: the
  former is sometimes a genuine AP49 fault (see CPython, PostgreSQL)
  but can also be a benign advisory when the runtime alignment is
  actually correct.**
- **Build optimization level matters.** SQLite's autosetup defaults
  to `-O0` (debug). Under purecap, `-O0` produced unstable runtime
  behavior in some test paths. Adding `OPTS="-O2"` to the make
  command stabilized the build. **Lesson: always verify the default
  optimization level when using autosetup/autoconf -- `-O0` can
  interact poorly with CHERI capability handling in the compiler.**
- **Reusable lessons:**
  1. Re-porting a project to a newer upstream version validates that
     CHERI fixes for sub-allocation alignment are stable across
     minor-version evolution (3.53.0 to 3.53.2: same patterns, same
     files, smaller patch).
  2. Project-defined pointer-width typedefs (`uptr`, `wc_ptr_t`,
     `apr_uintptr_t`) are a common AP01 variant. Grep for
     `SIZEOF_VOIDP`, `PTRSIZE`, `sizeof(void*)` in typedef
     cascades and verify the 16-byte case is handled.
  3. Redefining alignment macros in place (ROUND8 becomes 16-byte
     under a CHERI guard) is simpler than parallel-macro approaches
     when the macro is used pervasively and padding overhead is
     acceptable.
  4. zlib, ncurses, and readline build cleanly as purecap static
     libraries with no patches -- safe dependencies for any port.

### APR 1.7.6 lessons (standalone library port — validates httpd+APR 2.x findings independently)

- **Result**: 5 files changed, **+39 / -5 (112-line cherilinux.patch)**
  vs upstream baseline `5c18df51a91bcb3807f78eb36841d4d2ccf5563d`
  (tag: 1.7.6). Build produces `libapr-1.so` (dynamic) carrying
  `EF_AARCH64_CHERI_PURECAP`. **44/44 test suites (446 individual
  tests) PASS, 0 CHERI faults** under strace. Difficulty **Medium**.
- **Independently validates httpd+APR 2.x findings.** APR 1.7.x is a
  separate maintenance branch from APR 2.x (bundled with httpd 2.5-dev),
  but the same core anti-patterns apply identically: `apr_uintptr_t`
  typedef cascade (AP01/AP11), `APR_ALIGN_DEFAULT` 8 to 16 (AP12/AP36),
  hash seed XOR provenance (AP50), and proc_pthread MAP_SHARED
  serialization (AP40). The prior httpd+APR 2.x port documentation in
  this guide was directly applicable with no corrections needed.
  **Lesson: when a library has been ported as part of a larger project
  (httpd+APR), a standalone port of the same library on a different
  branch validates the findings and confirms they are intrinsic to the
  library's design, not artifacts of the embedding project.**
- **Patched files** (5): `include/apr.h.in` (AP01/AP11/AP40),
  `include/apr_general.h` (AP12/AP36), `strings/apr_snprintf.c` (AP01),
  `tables/apr_hash.c` (AP50), `dso/unix/dso.c` (musl dlsym fix).
- **AP01/AP11 -- `apr_uintptr_t` typedef cascade.** Identical pattern
  to APR 2.x: `apr.h.in` checks `APR_SIZEOF_VOIDP == 8` and falls
  through to 32-bit on CHERI (where `sizeof(void*) == 16`). Fix: add
  `__CHERI_PURE_CAPABILITY__` branch selecting C standard `uintptr_t`.
  The `apr_snprintf.c` `%p` handler also needed a cast fix: changed
  `#if APR_SIZEOF_VOIDP == 8` to `>= 8` and cast through
  `apr_uintptr_t` for safe address extraction.
- **AP12/AP36 -- `APR_ALIGN_DEFAULT` 8 to 16.** The one-liner in
  `apr_general.h` that controls all APR pool sub-allocation alignment.
  Same fix as httpd+APR 2.x. Without this, pool-allocated data
  containing capability pointers lands at 8-byte-aligned offsets,
  causing silent tag loss (CHERITAG 0xa) on later dereference.
- **AP40 -- proc_pthread serialization.** `apr.h.in` disables
  `APR_HAS_PROC_PTHREAD_SERIALIZE` under `__CHERI_PURE_CAPABILITY__`
  because the implementation stores pthread mutexes in MAP_SHARED
  memory with capability-bearing fields. Switches to POSIX semaphore
  serialization instead.
- **AP50 -- hash seed XOR.** `apr_hash.c` hash seed initialization
  XORs a pointer value with a mask. Uses `ptraddr_t` to avoid
  capability provenance ambiguity from `uintptr_t ^ uintptr_t`
  (which would trigger `-Wcheri-provenance`).
- **musl dlsym(NULL,...) behavioral fix in dso/unix/dso.c.** After
  `apr_dso_unload` calls `dlclose`, the handle's internal pointer is
  set to NULL. On subsequent `apr_dso_sym`, musl's `dlsym(NULL,
  "symbol")` searches the global symbol table (because the library
  was loaded with RTLD_GLOBAL) and returns a match instead of
  failing. This caused testdso to report 2/9 failures
  (apr_dso_sym after unload returned success instead of
  ESYMNOTFOUND). Fix: add a NULL handle check at the top of
  `apr_dso_sym` to return APR_ESYMNOTFOUND before calling dlsym.
  **This is a musl behavioral difference, not a CHERI anti-pattern
  -- glibc's dlsym(NULL,...) after dlclose of an RTLD_GLOBAL library
  also searches the global table, but the glibc test environment
  may not exercise this path.**
- **CWD-dependent test execution.** APR's CuTest-based test suite
  expects data files relative to the current working directory (e.g.,
  `data/mmap_datafile.txt`). Tests must be run from the `test/`
  directory, not from the project root. Running from the wrong
  directory causes testmmap to SEGFAULT (NULL file handle from failed
  `apr_file_open`, then `apr_mmap_create` returns error, test
  dereferences `themmap->mm` at offset 0x48 from NULL -- not a CHERI
  fault, but confusing to diagnose). **Reusable lesson: when tests
  fail with SIGSEGV at a low offset from NULL (0x00-0xFF), suspect a
  NULL return from an I/O function before suspecting a CHERI fault.
  Check CWD and data file paths first.**
- **Dynamic linking with libtool.** Built as a shared library
  (`libapr-1.so`) using autoconf + libtool. Libtool strips
  `--target=aarch64-linux-musl_purecap` and `-rtlib=compiler-rt` from
  link commands. Same libtool passthrough fix as wolfSSL, httpd, and
  PHP: patch the generated `libtool` script after configure to add
  these flags to the passthrough whitelist.
- **No external dependencies.** APR depends only on musl libc and
  pthreads (both in the CHERI sysroot). Host build tools (autoconf,
  libtool, libtool-bin) are installed in the project Dockerfile.
- **Reusable lessons:**
  1. When a library has already been ported as part of a larger
     project, the prior port's documentation transfers directly to a
     standalone port on a different branch. This is the strongest
     validation that anti-pattern fixes are intrinsic to the library.
  2. The `apr_uintptr_t` / `APR_ALIGN_DEFAULT` / hash-seed-XOR
     pattern trio is the APR-specific CHERI signature. Any project
     embedding APR (httpd, Subversion, OpenOffice) will need the same
     three fixes.
  3. musl's dlsym(NULL, ...) behavioral difference (searching the
     global symbol table after RTLD_GLOBAL unload) can cause test
     failures that look like CHERI issues but are not. Always verify
     DSO test failures by checking handle state before blaming CHERI.
  4. CWD-dependent test suites need a test.sh wrapper that `cd`s to
     the correct directory. Document the required CWD in the test
     script header.

### Apache httpd 2.5-dev + APR 2.x lessons (re-validated 2026-05-05)

- **Result**: 5 source files patched (4 in `srclib/apr/`, 1 in
  `server/Makefile.in`), +20/-6 lines vs upstream baseline
  `b9bc3690ba`. **55/55 smoke tests PASS, 0 CHERI faults** across six
  strace-instrumented runs (`httpd -V`, `-t`, `-M`, `-S`,
  `-t -D DUMP_CONFIG`, plus an in-flight request handler). Cross-
  validated by a fresh-clone build that also reaches 55/55 PASS. All
  exercised anti-patterns (AP01, AP07, AP08, AP11, AP12, AP36, AP40)
  are existing entries; no new AP numbers required.
- **APR is the entire port.** httpd proper has effectively zero CHERI
  defects — 4 of the 5 patched files live under `srclib/apr/`. The
  one httpd-side fix (`server/Makefile.in`, `gen_test_char`) is a
  build-system bypass for libtool stripping `-static`, not a logic
  change. Treat httpd as an APR test harness when planning future
  Apache-stack ports (mod_*, sub-projects).
- **`APR_ALIGN_DEFAULT 8 → 16` is the load-bearing one-liner.** This
  single constant in `srclib/apr/include/apr_general.h` controls the
  alignment of every APR pool sub-allocation. Without the bump httpd
  faults at startup with BUS_ADRALN long before reaching any HTTP
  code. It is the highest-impact one-line CHERI fix in the entire
  Apache stack — see AP12 / AP36 in `anti-patterns-compile.md` for the
  general pattern.
- **`apr_uintptr_t` falls through to `apr_uint32_t` on CHERI.** The
  cascade in `apr.h.in` only handles `APR_SIZEOF_VOIDP == 8`; under
  purecap (`== 16`) it silently selects the 32-bit branch, truncating
  every pointer round-tripped through the typedef. Always grep
  portability headers for `SIZEOF_VOIDP == 8` and add an explicit
  `__CHERI_PURE_CAPABILITY__` branch selecting native `uintptr_t`.
- **Build-system gotcha — libtool packaging on Debian.** Debian-
  derived distros split GNU libtool into two packages: `libtool`
  installs `libtoolize` only, and the actual `libtool` script lives in
  `libtool-bin`. APR's `srclib/apr/build/buildcheck.sh` runs
  `libtool --version` during `./buildconf` and aborts when only
  `libtoolize` is present. Two viable mitigations:
  1. Install `libtool-bin` in the Docker image (preferred — covers any
     future autoconf+libtool port).
  2. As a port-local workaround, generate a minimal shim
     `.libtool-shim/libtool` whose only behavior is to print
     `"libtool (GNU libtool) 2.4.6"` for `--version`, then put it on
     `PATH` for the duration of `./buildconf`. The real per-project
     libtool is regenerated from `ltmain.sh` by `configure` afterward.
     This is what `httpd-prepare.sh` does today; revisit once
     `libtool-bin` is added to the Dockerfile.
- **Two-tree git layout is unusual.** `httpd/` and
  `httpd/srclib/apr/` are independent git checkouts (not a
  submodule), so `git diff` from the httpd top-level does NOT see APR
  changes. The deliverable `cherilinux.patch` must root paths at the
  httpd top-level (e.g. `srclib/apr/include/apr.h.in`) so a single
  `patch -p1` from `httpd` applies hunks across both trees
  in one shot. Generation pattern: run `git diff` inside each tree
  separately, then prefix the APR hunks with `srclib/apr/` before
  concatenating into `cherilinux.patch`.
- **Pre-built dependency wrapper pattern (reusable).** PCRE2 was
  consumed from a previously-built purecap artifact at
  `pcre2/build-cheri/`. Its upstream-generated
  `pcre2-config` script bakes in the wrong `prefix=/morello/musl`, so
  `httpd-prepare.sh` writes a tiny replacement `pcre2-config-cheri`
  shim that emits the correct `-Ipcre2/build-cheri/interface
  -Lpcre2/build-cheri -lpcre2-8 -lpcre2-posix`. The same
  wrapper pattern works for any pre-built purecap dependency whose
  `*-config` was not regenerated against its install prefix — fast,
  dependency-free, no need to re-run the dep's configure. Document
  the wrapper inline in the prepare script so the build is fully
  reproducible.
- **Disable every MAP_SHARED-using module at configure time.** A
  configure-time module disable set neutralizes the entire AP40
  surface without writing any code: `--disable-slotmem-shm
  --disable-socache-shmcb --disable-watchdog --disable-heartbeat
  --disable-heartmonitor --disable-lbmethod-heartbeat --disable-proxy
  --disable-cgid`. Combined with `--with-mpm=prefork --disable-so
  --disable-dso`, this leaves a fully static, fork-only httpd with no
  pointer-bearing shared memory — a clean baseline that the Apache
  scoreboard (ints/atomics only) tolerates without source changes.
- **Libtool `-all-static` reinforcement.** Same lesson as PHP, curl,
  and APR: libtool silently strips `-static` from `LDFLAGS`. The
  workaround is `LDFLAGS="… -static -all-static"`. For build-time
  helper binaries that are linked through libtool's `$(LINK)` macro
  (`gen_test_char`, `gen_test_protos`), the cleanest fix is to bypass
  libtool entirely and compile with `$(CC) $(LDFLAGS)` directly.

### Apache httpd 2.4.67 + APR 1.x lessons (confirms APR fixes are version-independent)

- **Result**: 9 files changed (5 in httpd, 4 in APR 1.7.5), +103 / -27
  vs upstream baseline `1284d059e417308158be7594be7b14d321a2ac61`
  (tag: 2.4.67). APR 1.7.5 and APR-util 1.6.3 cloned into `srclib/`.
  Build clean -- zero CHERI warnings, zero errors. `httpd` binary
  carries `EF_AARCH64_CHERI_PURECAP`. **12/12 tests PASS (6 smoke +
  6 functional HTTP tests), 0 CHERI faults** under strace. Difficulty
  **High** (same as 2.5-dev, driven by APR dependency and two-tree
  layout).
- **APR 1.x vs APR 2.x: same core CHERI fixes, different repos.**
  The prior port used httpd 2.5-dev with bundled APR 2.x. This port
  uses httpd 2.4.67 with separate APR 1.7.5 + APR-util 1.6.3. The
  two fundamental APR CHERI fixes -- `APR_ALIGN_DEFAULT` 8 to 16
  (AP36) and `apr_uintptr_t` fallthrough to `uintptr_t` (AP01) --
  apply identically to both APR versions with the same file paths
  (`apr.h.in`, `apr_general.h`). **Confirms these are fundamental
  APR issues, not version-specific quirks.** Any future APR-based
  project (Subversion, mod_perl, etc.) needs the same two fixes
  regardless of which APR branch it uses.
- **"APR is the entire port" confirmed with a twist.** The 2.5-dev
  port patched 4 APR files and 1 build-system file. The 2.4.67 port
  patched the same 4 APR files (apr.h.in, apr_general.h,
  apr_snprintf.c, apr_hash.c) plus 5 httpd module files. The httpd
  module fixes are all mechanical AP01 casts (`int`/`long` to
  `intptr_t`/`uintptr_t` for integer-as-void* idioms) that were
  presumably dormant or absent in the 2.5-dev module set.
- **Full module set achieved despite prior port disabling MAP_SHARED
  modules.** The 2.5-dev port disabled proxy, slotmem_shm,
  socache_shmcb, watchdog, and cgid. This port enabled all of them
  with only minor AP01 fixes in `mod_cgid.c` (6 file-descriptor
  casts through `intptr_t`). The key enabler was `mod_auth_digest`
  getting a proper AP40 fix (offsets via APR RMM), proving that
  MAP_SHARED modules CAN be fixed surgically when the shared-memory
  API provides an offset mechanism (APR's `apr_rmm_offset_get` /
  `apr_rmm_addr_get`).
- **AP40 in mod_auth_digest -- APR RMM offset pattern.** The client
  hash table (`client_entry.next`, `hash_table.table`) lives in
  `MAP_SHARED` memory via APR's relocatable memory manager (RMM).
  Capabilities stored in shared pages lose their tag on read-back.
  Fix: replace all pointer fields with `apr_rmm_off_t` offsets and
  add accessor macros (`CLIENT_TABLE`, `CLIENT_TABLE_ENTRY`,
  `CLIENT_NEXT`, `CLIENT_NEXT_SET`) that convert between offsets and
  pointers using the existing APR RMM API. **This is a cleaner AP40
  fix than the nginx pattern** (which required a custom
  `ngx_shm_addr_t` typedef and `ngx_shm_ptr` macro): APR already
  provides the offset/address conversion API, so the fix reuses
  existing infrastructure rather than inventing new types.
- **AP50 in APR hash -- ptraddr_t for hash seed XOR.** The hash
  seed computation `(apr_uintptr_t)pool ^ (apr_uintptr_t)ht ^
  (apr_uintptr_t)&now` XORs three capabilities with different
  provenance, triggering `-Wcheri-provenance`. Fix: cast to
  `ptraddr_t` before XOR since hash seeds only need the address
  component, not capability provenance. This is a textbook AP50
  instance: binary operations between capability-typed operands
  where the result is a scalar (hash seed), not a pointer.
- **AP01 in httpd modules -- integer-as-void* idiom.** Four httpd
  modules store small integer values (file descriptors, namespace
  IDs, boolean flags, counters) as `void*` via casts through
  `(long)`. On CHERI purecap `long` is 8 bytes; the cast truncates.
  Fix: use `(intptr_t)` or `(uintptr_t)` as the intermediate type.
  Files: `mod_cgid.c` (6 FD casts), `dbm.c` (3 namespace ID casts),
  `repos.c` (2 boolean/rollback casts), `liveprop.c` (1 counter
  cast). All mechanical, zero risk.
- **apr_snprintf.c %p handler -- ptraddr_t address extraction.**
  The `%p` format handler cast `void*` to `apr_uint64_t` (8 bytes),
  truncating the capability. Fix: cast through `ptraddr_t` under
  `__CHERI_PURE_CAPABILITY__` to extract the raw 64-bit address.
  Same class of fix as curl's `mprintf.c out_pointer()` (AP01).
  **Reusable grep: search for `(apr_uint64_t) va_arg(ap, void *)`
  or `(uint64_t) va_arg(ap, void *)` in any custom printf
  implementation.**
- **Multi-repo patch structure.** httpd 2.4.x requires APR and
  APR-util cloned into `srclib/` before the patch can apply. The
  `cherilinux.patch` uses `srclib/apr/` prefixed paths for APR
  files, so `git apply` from the httpd root applies hunks across
  both trees in one shot. The Dockerfile handles the sequencing:
  clone httpd, clone APR + APR-util into srclib/, THEN apply patch.
  Same two-tree technique as FreeRTOS submodules.
- **Expat dependency for APR-util.** APR-util requires expat for
  XML parsing. The infra `build-expat.sh` script had a path bug
  (looking for `expat/lib/internal.h` instead of `lib/internal.h`).
  The httpd `build.sh` works around this with an inline expat build.
  **Lesson: when a dependency build script from `infra/deps/` fails
  on a path assumption, a port-local inline build in `build.sh` is
  the correct workaround -- do not modify shared infrastructure.**
- **Compiled with warnings-only on first try.** httpd compiled
  successfully on the first CHERI purecap build attempt -- no
  errors, only 9 warnings across APR and httpd modules. All 9
  warnings were genuine CHERI issues (not false positives) fixed in
  subsequent passes. **Reinforces "APR is the entire port": the
  httpd application code is so clean that the build succeeds with
  only APR-layer and module-layer warnings.**
- **No dependencies beyond PCRE2.** The Dockerfile calls
  `/opt/cheri-deps/build-pcre2.sh` (pre-existing infra script).
  Expat is built inline in `build.sh`. No new infra scripts needed.
- **Reusable lessons:**
  1. APR's two CHERI fixes (`APR_ALIGN_DEFAULT` 8 to 16 and
     `apr_uintptr_t` fallthrough) are stable across APR 1.x and
     APR 2.x. Any APR-based project needs these regardless of
     APR version.
  2. When the project's shared-memory API already provides
     offset/address conversion functions (like APR RMM), use them
     for the AP40 fix rather than inventing custom shm types.
     The APR RMM pattern is cleaner than the nginx custom-typedef
     pattern.
  3. The integer-as-void* idiom (`(void *)(long)fd`) is pervasive
     in Apache modules. The mechanical fix (`(void *)(intptr_t)fd`)
     is zero-risk and should be applied globally via grep.
  4. Re-porting the same project to a different major version
     (2.4.x vs 2.5-dev) validates that CHERI fixes are rooted in
     fundamental type-system properties, not version-specific code
     paths.
  5. MAP_SHARED modules that were disabled in a prior port may be
     trivially fixable when the framework provides an offset API.
     Re-evaluate disabled modules before accepting the prior port's
     scope reduction.

### Apache httpd 2.4.67 full/DSO reopen lessons (hollow-port reopen — full ~89-module DSO server, all 3 MPMs, real Perl Apache::Test)

- **Result**: reopen of a HOLLOW committed port (the "12/12 tests" row
  above was 6 `httpd -V/-t/-M` smoke invocations + 6 curl GETs, with the
  real Apache::Test suite gated behind an unmet `use Apache::Test` and run
  as `make test … || echo WARNING` — swallowed, uncounted, unstraced). The
  reopen rebuilds it as a **genuine full port on the same pinned ref**
  (`1284d059…`, tag 2.4.67), building ON the prior 9-file known-good
  APR/httpd baseline (which re-applied cleanly). **13 source files, +156 /
  -29; 9459/9459 tests, 0 CHERI faults** reproducibly in Docker on the lean
  base, with the full feature-module set as DSO and all three MPMs
  (prefork/worker/event). Difficulty **High**.
- **AP58 — scoreboard `worker_score.tid` is a capability in MAP_SHARED.**
  The threaded MPMs store each worker's thread id (`apr_os_thread_t` =
  `pthread_t`, a 16-byte capability) into the `MAP_SHARED` scoreboard:
  `include/scoreboard.h` declares the field; `server/mpm/event/event.c` and
  `server/mpm/worker/worker.c` write it at thread start. The capability
  store faults CHERIPERM (0xd) on the first worker (single process — the
  AP58 discriminator). `tid` is display/logging only and never
  dereferenced, so the fix stores the *address*: re-type the field to
  `apr_uint64_t` under `__CHERI_PURE_CAPABILITY__` and store
  `(apr_uint64_t)(ptraddr_t)apr_os_thread_current()`. **The same change
  resolves AP46** (the scoreboard's bulk `memcpy(worker_score)` read side).
  **Live only under worker/event — prefork never writes `tid`.** Both MPMs
  were gated at 0 faults.
- **AP59 — `%pT`/`%pt` thread-id formatters silently printed 0.** APR's
  custom printf (`srclib/apr/strings/apr_snprintf.c`) formatted a thread id
  via `conv_os_thread_t` (:486) and `conv_os_thread_t_hex` (:666) by punning
  `pthread_t` through a `u64`/`u32` union and a `switch(sizeof(tid))` that
  matched **neither** the 4- nor 8-byte case on purecap (`sizeof==16`), so
  the union stayed zero → `%pT`/`%pt` printed 0. **Compiles clean, no
  `si_code`** — a correctness bug a strace gate cannot catch (only the
  native same-ref oracle / reading the output does). Fix: extract the
  capability address under purecap, mirroring the baseline `%p` fix.
  **Lesson: the baseline had fixed `%p` (AP01) but not the sibling
  thread-id conversions — when one pointer formatter in a custom printf is
  patched, audit every sibling conversion in the same file.**
- **AP54 COUNTEREXAMPLE — real DSO is safe here; no static fallback
  needed.** The user chose the harder path (`--enable-so` +
  `--enable-mods-shared`, genuinely exercising `mod_so`/`LoadModule`) over
  the all-static dodge. All ~89 feature modules (proxy family, ssl, dav,
  rewrite, cache, socache, deflate, cgi/cgid, slotmem, watchdog, …)
  `dlopen` and serve HTTP with **0 CHERI faults under both event and
  prefork**. This refines AP54's default "build extensions static" guidance:
  httpd's module ABI routes cross-module access through APR's registered
  hook / optional-function machinery and a well-defined module struct —
  **not** raw cross-module global/`__thread` references, which is what AP54
  actually punishes (CPython/PHP extensions reaching into the main binary's
  globals). The deciding factor is the *mechanism* of cross-module access,
  not being a `.so`. See the AP54 refinement in anti-patterns-runtime.md.
- **Behavioral (non-CHERI) fix — `apr_dso_sym` on a NULL handle.**
  `srclib/apr/dso/unix/dso.c`: calling `apr_dso_sym` on an unloaded (NULL)
  handle fell through to `dlsym(RTLD_DEFAULT)` (a global search) and, because
  musl's `dlclose` is a no-op (the symbol persists), wrongly returned
  `APR_SUCCESS`. Fixed to return `APR_ESYMNOTFOUND` for a NULL handle. This
  is platform-agnostic correctness (fixes APR's `testdso`), not a CHERI AP —
  but worth recording because musl's no-op `dlclose` makes DSO-unload
  semantics diverge from glibc and can mask real "symbol gone after unload"
  logic in any ported library.
- **Two-tree bundled-dep layout + the check-patch structural N/A.** httpd
  2.4.x is a two-tree port: httpd + `srclib/apr` (1.7.5) + `srclib/apr-util`
  (1.6.3), with the patch rooted at `srclib/apr/...`. `check-patch.sh` is
  **structurally N/A** here and reports `PATCH_CHECK: 1` — at the pure-httpd
  pinned ref `srclib/` has no `apr/` tree (APR is cloned separately), so the
  `srclib/apr/*` hunks have nothing to apply against. The **Docker build is
  the real patch gate**: the Dockerfile clones APR + APR-util into `srclib/`
  *before* `git apply`, and `git apply --check` is rc=0 against that tree.
  (Same technique as the prior httpd recipe.)
- **The REAL httpd 2.4.x test suite is the separate-repo Perl
  Apache::Test**, not the in-tree pytest. At this ref `test/` is the modern
  pytest framework (`pyhttpd`), which **hard-requires `dlopen` of
  `mod_aptest.so`** compiled on every setup — almost certainly why the prior
  `--disable-so` static build could never run a real suite. Apache::Test
  lives in `apache/httpd-tests` (pinned `2879045700…`); Apache-Test is
  bundled inside that repo (offline bootstrap, no CPAN), and the client Perl
  modules the tests need are apt-installable on Debian 13. This suite does
  NOT dlopen a test module, so it runs cleanly against the dynamically-linked
  server.
- **Anti-hollow test-harness lessons** (all in `test.sh`, a recipe file, not
  the patch): (1) **run as a non-root user** — Apache::Test hard-refuses
  root; (2) **reap orphaned installed-httpd** holding the harness port range
  (8500-8600) between MPM runs — a watchdog-killed run leaves children bound
  to those ports with no pid file, and the next cold run then starts ZERO
  tests (the exact "hollow run" to guard against); (3) **enforce a skip-file
  ceiling AND assert nonzero executed**, so a silently-shrunk suite fails the
  gate; (4) **count-based native-oracle xfail accounting** — a glibc same-ref
  build ran the identical suite; all 141 pre-existing failures fail
  identically natively (upstream/env, not CHERI) and are excused only up to
  their native count, per file. Never edit assertions, never `|| true`.
- **AP40 proc_pthread serialization stayed DORMANT.** APR 1.7.6 disables
  `APR_HAS_PROC_PTHREAD_SERIALIZE` under purecap (pthread mutexes in
  MAP_SHARED carry capability fields), switching to POSIX-semaphore
  serialization. This build ran `APR_USE_PROC_PTHREAD_SERIALIZE=0`, so the
  carry-forward was never needed even with event/worker + shm accept mutex —
  0 faults. Recorded so a future higher-concurrency config knows where to
  look if it resurfaces.
- **Project Docker deps** (all in `projects/httpd/Dockerfile`, build-time,
  not infra): `libtool-bin` (APR's `./buildconf` needs the standalone
  `libtool` binary, not just `libtoolize`), `psmisc` (`fuser`, for the
  test.sh orphan/port reaper), and the 9 Gate-A client Perl modules +
  `libdatetime-perl` installed at BUILD time (a cold `docker run` may have no
  network, and runtime apt would then silently skip those tests → hollowing).
- **Reusable lessons:**
  1. A capability stored into MAP_SHARED faults even single-process (AP58);
     when the stored pointer is display-only (a thread id, a pid), store its
     address as an integer rather than offset-converting it.
  2. Fixing one pointer formatter in a custom printf (`%p`) does not fix its
     siblings (`%pT`/`%pt`) — a `switch(sizeof(ptr))` that enumerates 4/8
     bytes silently falls through on purecap's 16-byte pointer (AP59), with
     no fault.
  3. "Build extensions static to avoid AP54" is a mitigation, not a law:
     plugin architectures that talk through a registered hook/function table
     (APR hooks) can ship real DSO on purecap.
  4. For a two-tree bundled-dep port, the Docker build (clone deps → apply →
     build) is the patch gate when `check-patch.sh` is structurally N/A.
  5. Pick the test suite that does NOT require dlopen'ing a freshly-compiled
     test module if purecap dlopen viability is uncertain (Perl Apache::Test
     over in-tree pytest), and harden the harness against orphaned-port
     poisoning so a cold run can never silently run zero tests.

### PHP 8.6.0-dev lessons (re-ported 2026-05-15)

- **Result**: 9 source files patched, +166 / -12 (415-line patch) vs upstream
  baseline `cde32beadeee`. Prior port baseline was `13b83a46cf` (220 lines,
  408-line patch). Build produces `sapi/cli/php` carrying `EF_AARCH64_CHERI_PURECAP`.
  **607/688 tests PASS (99.7% of non-skipped), 2 FAIL, 79 SKIP, 0 CHERI faults.**
  The 2 failures are infrastructure-only (bug67198.phpt needs POST data,
  bug71273.phpt needs ext dir config). The prior port's 54 FAIL + 3 BORK were
  CGI/POST tests now correctly counted as SKIP by the test runner on this baseline.
- **Patched files** (9): `Zend/zend_alloc.c`, `Zend/zend_alloc_sizes.h`,
  `Zend/zend_alloc.h`, `Zend/zend_fibers.c`, `Zend/zend_hash.c`,
  `Zend/zend_types.h`, `ext/opcache/zend_file_cache.c`,
  `ext/opcache/ZendAccelerator.c`, `ext/spl/php_spl.c`.
- **Anti-patterns exercised**: AP07 (format string width in php_spl.c),
  AP09 (ucontext stubs for musl purecap static), AP12 (allocator
  bin table 30->26, bin sizes multiples of 16, hash table sentinel
  expansion), AP16 (fiber asm disabled), AP34 (opcache serialization
  casts), AP37 (zend_ast_ref padded 8->16), AP38 (XOR free-list
  guard disabled, opcache globals NULL check).
- **Self-bootstrapping build-tool dependency from prepare.sh
  (reusable pattern).** `re2c` is required by `./buildconf`
  but is neither in the morello-claude-code Docker image nor
  available via `apt-get` (the image's apt repos do not carry a
  re2c package). Rather than blocking the port on a Dockerfile change,
  `php-src-prepare.sh` defines an idempotent `ensure_re2c`
  helper that runs at the top of the script. It skips if
  `re2c --version` already reports >= 1.0.3; otherwise it `curl`s
  `re2c-3.1.tar.xz` from the upstream GitHub release, builds with
  `./configure --prefix=/usr/local --disable-debug --disable-libs &&
  make -j$(nproc) && make install`, then `hash -r`s the shell.
  This is the same family of port-local build-system mitigations
  as the httpd `libtool-shim` and the `pcre2-config-cheri` wrapper:
  prepare script owns build-tool gaps, Dockerfile owns long-lived
  runtime/sysroot deps.
- **AP37 -- small-header-precedes-capability-array.** `zend_ast_ref`
  is 8 bytes (just `zend_refcounted_h`); `zend_ast` is laid out
  immediately after it, with `child[]` of capability pointers at
  `offsetof(zend_ast, child) = 16`. With an 8-byte prefix the
  child array lands at offset 24 from the 16-byte-aligned
  allocation base -- `BUS_ADRALN` at startup. Fix: pad
  `zend_ast_ref` to 16 bytes under `__CHERI_PURE_CAPABILITY__`.
- **AP38 -- XOR-encoded free-list pointers.** `ZEND_MM_HEAP_PROTECTION`
  XORs free-slot pointers with a per-process secret. On CHERI
  any XOR through `uintptr_t` (= `__intcap`) destroys capability
  tags. Disable on CHERI -- hardware capability tags provide
  the same defense.
- **AP34 -- opcache serialization casts.** `SERIALIZE_STR` macro
  and `zend_file_cache_serialize_interned()` assigned integer
  offsets to pointer fields without `(uintptr_t)` intermediate
  cast -- 40 warnings. Fixed by adding the cast, matching the
  existing `SERIALIZE_PTR` pattern.
- **AP12 -- bin count must match bin table.** The CHERI 26-bin
  table required `ZEND_MM_BINS=26` and a rewritten
  `zend_mm_small_size_to_bin()`. Without this, `bin_data_size[28]`
  was OOB causing CHERIBNDERR in `_emalloc` -- a runtime-only
  fault invisible at compile time.
- **`--disable-all` + ext-disable shopping list.** The minimal
  configuration is `--disable-all --disable-fiber-asm
  --disable-gcc-global-regs --disable-zend-signals
  --without-libxml --without-pcre-jit --enable-static
  --disable-shared` plus `ac_cv_sizeof_void_p=16` and
  `php_cv_align_mm="(size_t)16 (size_t)4 0"` (forces
  ZEND_MM_ALIGNMENT=16).
- **AP12 carry-over (acceptable)**. `--disable-all` does not
  exercise GC bit-tagging in `zend_gc.c`, weakrefs, cache slots,
  or object-handler property hooks. These remain bit-tagged
  and are documented as carry-over for any future port that
  re-enables those subsystems.
- **Libtool `-all-static` reinforcement.** Same lesson as curl,
  Apache httpd, and APR: libtool silently strips `-static` from
  LDFLAGS. Fix: `LDFLAGS="... -static -all-static"`.
- **Re-port stability lesson.** Re-porting from `13b83a46cf` to
  `cde32beadeee` required no new anti-pattern fixes. All 9 files
  needed the same classes of changes. The patch shrank slightly
  (+166/-12 vs +220/-12) due to autotools drift. CHERI fixes for
  a project's core allocator and type system are stable across
  upstream minor-version evolution.
- **Test-runner contract.** Running `sapi/cli/php run-tests.php`
  on the smoke subset (`tests/lang/ tests/basic/ tests/classes/`,
  ~688 .phpt files) is the load-bearing assertion. Full PHP
  test corpus is ~21,615 .phpt files but most live under
  extension subdirs (`ext/*/tests/`) that aren't built by
  `--disable-all`; running the smoke subset is the largest
  meaningful coverage available without enabling extensions.

### PHP 8.4.9 lessons (full CLI with purecap fiber assembly and CHERI-safe XOR allocator)

> **UPDATE (native runtime port, 2026-08-19).** The section below documents
> the original **cross-compile-only** build (compiled + purecap-verified,
> never run). That build was subsequently taken to a **FULL WORKING NATIVE
> port** on the Morello emulator: the shipped recipe now runs the suite
> in-image to **10,661 / 11,737 tests passing, 0 CHERI faults, 0 SIGBUS**
> (the 3 remaining failures are benign: one 1.0 s timing threshold too tight
> under emulation, two musl-vs-glibc `pathconf` limit values). The patch
> grew from +182/-7 (10 files) to **+393/-19 (20 files)** — the extra 10
> deltas are the runtime fixes below. The new-lessons subsection at the end
> captures what running the interpreter revealed that cross-compiling could
> not. Difficulty stays **Very High**.

- **Result**: 10 files changed, **+182 / -7** vs upstream baseline
  `3683f1cd7c9aa18d0f75ade9c25d93ae200188fc` (tag: php-8.4.9). Build
  clean -- zero CHERI warnings, zero errors. `sapi/cli/php` carries
  `EF_AARCH64_CHERI_PURECAP`. Cross-compile mode originally (no emulator for
  runtime testing; later run natively — see the update box above). Difficulty
  **Very Hard** -- ~1033 C files, custom allocator with XOR-encoded free-list,
  VM with computed gotos, fiber context-switch assembly, JIT engine. 3
  build-fixer dispatches.
- **Patched files** (10): `Zend/asm/jump_arm64_aapcs_elf_gas.S` (AP10
  fiber asm purecap port), `Zend/asm/make_arm64_aapcs_elf_gas.S`
  (AP10), `Zend/zend_alloc.c` (AP38 CHERI-safe XOR + AP03 alignment),
  `Zend/zend_map_ptr.h` (AP01 ptr-to-offset conversion),
  `Zend/zend_vm_def.h` (AP01 int-to-ptr cast), `Zend/zend_vm_execute.h`
  (generated from zend_vm_def.h), `ext/pcntl/pcntl.c` (AP01 signal
  handler casts), `ext/sockets/sockets.c` (musl BPF header),
  `ext/spl/php_spl.c` (AP07 format string), `main/streams/cast.c`
  (musl off64_t).
- **Anti-patterns exercised**: AP01 (VM opcode handlers, signal casts,
  map_ptr offsets), AP03 (ZEND_MM_ALIGNED_BASE), AP07 (spl_object_hash
  format), AP10 (fiber context-switch assembly), AP11 (configure cache
  vars), AP38 (XOR-encoded free-list).
- **CHERI-safe XOR obfuscation -- superior AP38 fix.** The prior PHP
  8.6.0-dev port disabled XOR encoding entirely under
  `__CHERI_PURE_CAPABILITY__`. This port implements a CHERI-safe
  alternative: `__builtin_cheri_address_get(slot)` extracts the 8-byte
  address, XORs it with `heap->shadow_key`, then
  `__builtin_cheri_address_set((void *)slot, xored_addr)` injects the
  obfuscated address back into the original capability. The tag,
  bounds, and permissions survive the round-trip. This preserves the
  hardening intent of the XOR encoding (free-list pointer
  obfuscation against heap corruption attacks) while remaining
  CHERI-safe. **This is the recommended AP38 fix for security-relevant
  XOR encoding.** Updated guidance in the AP38 section of
  anti-patterns-compile.md.
- **Purecap fiber context-switch assembly -- first full boost.context
  port (AP10).** Rather than disabling fiber assembly
  (`--disable-fiber-asm` as in the 8.6.0-dev port), this port provides
  a complete Morello purecap implementation of `jump_fcontext` and
  `make_fcontext`. Key differences from standard arm64: capability
  registers c19-c28 replace x19-x28 (16 bytes each vs 8), frame grows
  from 160 to 272 bytes, `csp` replaces `sp`, `alignd` replaces
  `and ... ~0xF` for stack alignment, `ret c4` for capability return.
  FP/NEON saves (d8-d15) are unchanged. **This is a reusable template
  for any project using boost.context fibers** (Swoole, libco, any C++
  coroutine library using boost.context). Updated guidance in the AP10
  section of anti-patterns-compile.md.
- **VM opcode handler provenance fix.** `ZEND_JMP_FRAMELESS` stored a
  small integer result (1 or 2) as `(void *)result` in the opcode
  cache slot. This creates a provenance-free integer-derived
  capability. Fixed with `(void *)(uintptr_t)result` to make the
  integer-to-void* intent explicit. These values are never
  dereferenced as pointers -- only compared as integers -- so the
  fix is purely for compiler warning cleanliness.
- **zval union is CHERI-safe by construction.** PHP's fundamental
  value type (`zval`) is a type-discriminated union holding pointers,
  integers, and doubles. Despite looking like a classic AP02 risk,
  PHP always accesses the correct union member via type guards
  (`Z_TYPE_P(zv)` check before any member access). No changes needed.
  **Lesson: a discriminated union that always checks the type tag
  before member access is CHERI-safe.** Same design property as Lua's
  TValue union. Contrast with libucl (needed AP02 split because the
  union mixed pointer and scalar storage without strict discrimination
  in all code paths).
- **Signal handler casts in ext/pcntl.** `pcntl.c` cast integer
  signal constants (SIG_DFL, SIG_IGN) through `(zend_long)` to
  `Sigfunc *`. On CHERI, `zend_long` is 8 bytes (too narrow for a
  16-byte capability). Fix: explicit comparison with `SIG_IGN`/
  `SIG_DFL` constants and direct assignment of the correct function
  pointer, avoiding the integer intermediate. Similar to the Lua
  function-pointer-through-integer lesson -- always use direct
  pointer assignment, never an integer intermediate.
- **musl compatibility (2 fixes, not CHERI-specific).**
  `off64_t` is undefined on musl (uses 64-bit `off_t` natively);
  guard with `!defined(__CHERI_PURE_CAPABILITY__)` on the
  `COOKIE_SEEKER_USES_OFF64_T` path. BPF socket filter headers
  (`struct sock_fprog`) need explicit `#include <linux/filter.h>`;
  also `#undef SO_ATTACH_REUSEPORT_CBPF` when the header is
  unavailable.
- **Autoconf/libtool handling.** Standard libtool `--target` /
  `-rtlib` passthrough patch (same as wolfSSL, httpd, APR).
  Configure cache vars: `ac_cv_sizeof_void_p=16`,
  `ac_cv_sizeof_long=8`, `ac_cv_sizeof_size_t=8`,
  `ac_cv_sizeof_intmax_t=8`, `ac_cv_sizeof_ssize_t=8`,
  `ac_cv_sizeof_ptrdiff_t=8`, `ac_cv_header_execinfo_h=no`.
  PHP-specific: `php_cv_align_mm="(size_t)16 (size_t)4 0"` forces
  `ZEND_MM_ALIGNMENT=16` for the Zend allocator. Also
  `--without-pcre-jit` and `--disable-opcache-jit` to disable JIT
  engines that generate native code incompatible with purecap.
- **Comparison with PHP 8.6.0-dev port.** Both ports target the same
  codebase; key differences:
  - 8.6.0-dev disabled XOR encoding; 8.4.9 implements CHERI-safe XOR
  - 8.6.0-dev disabled fiber asm; 8.4.9 ports it to purecap
  - 8.6.0-dev patched opcache serialization (AP34); 8.4.9 does not
    enable opcache
  - 8.6.0-dev had runtime tests (607/688 pass); 8.4.9 is cross-
    compile only
  - Both share: allocator alignment, VM handler fixes, libtool
    patches, configure cache overrides
  **Lesson: a re-port of the same project with different scope
  decisions (XOR vs disable, asm vs fallback) validates that the
  core CHERI fixes are stable across versions and scope choices.**
- **No dependencies beyond the musl sysroot.** PHP CLI builds with
  all bundled extensions only. No Docker packages needed beyond the
  base `cheri-linux` image.
- **Reusable lessons:**
  1. XOR-encoded free-list pointers can be made CHERI-safe by
     operating on the address component only via
     `__builtin_cheri_address_get`/`__builtin_cheri_address_set`.
     This preserves the hardening intent; disabling XOR is simpler
     but weaker.
  2. boost.context fiber assembly can be ported to Morello purecap
     by replacing x-registers with c-registers, doubling register
     slot sizes, and using `alignd` for stack alignment. The
     purecap assembly is a direct mechanical translation.
  3. A type-discriminated union that always checks the type tag
     before member access is CHERI-safe by construction. Do not
     apply AP02 restructuring to unions with strict type guards.
  4. JIT engines that generate native code must be disabled under
     CHERI purecap unless they support Morello A64C instructions.
     Use `--disable-opcache-jit` and `--without-pcre-jit`.
  5. Signal handler registration via integer constants cast to
     function pointers needs explicit comparison and direct
     assignment under CHERI, not integer intermediate casts.

#### PHP 8.4.9 native-runtime lessons (what running the interpreter revealed)

- **THE systemic runtime lesson — manual header+payload sub-allocation
  carves the payload at a sub-16 offset → SIGBUS (NEW AP67).** This was the
  dominant, recurring runtime fault and the reason the earlier cross-compile
  build (which never ran) missed it entirely. Zend — like most bytecode
  interpreters — pervasively carves a variable-size payload out of *one*
  allocation at an offset computed from a **raw `sizeof(header)`** (e.g. an
  8-byte `zend_ast_ref` immediately followed by a `zend_ast` holding 16-byte
  capability child pointers). On purecap the payload lands 8-aligned, so the
  first capability store into it traps **SIGBUS / BUS_ADRALN** — a plain
  alignment fault with **no CHERI `si_code`** (0xa/0xc/0xd), which made it
  easy to misdiagnose as "not a CHERI bug." One root cause, ≥4 distinct Zend
  sites, one uniform fix: route the carve offset through the engine's own
  `ZEND_MM_ALIGNED_SIZE(sizeof(header))` (already 16 under purecap) or pad
  the header to a 16-multiple. Sites: Zend MM small-bin table
  (`zend_alloc.c`/`zend_alloc_sizes.h`), packed `HashTable` data
  (`zend_hash.c`/`zend_types.h`), `zend_ast` after `zend_ast_ref`
  (`zend_ast.c`/`zend_enum.c`), bcmath stack arena (`ext/bcmath/bcmath.c`).
  **Every interpreter/VM port (Python, Ruby, Lua, JS engines) will hit
  this** — grep the allocator/object-init paths for `sizeof(<header>)`-
  relative offsets before running the suite. See AP67 (and AP37 for the
  single-struct form, AP36/AP12 for the underlying allocator alignment).
- **WeakMap/WeakReference provenance — recover from a companion map, never
  DDC (AP15/AP01).** PHP's weak storage tags the low bit of the object
  pointer *and* keys entries by object identity (address-as-integer), then
  reconstructs the object pointer from that integer key — an untagged
  capability on CHERI. Fix: store the live object capability in a
  process-local companion map (added `zend_globals.h` state +
  `zend_weakrefs.h` accessors) and look it up on notification/dtor.
  **Explicitly rejected `cheri_ddc_get()`** to rebuild the pointer: DDC
  grants process-wide bounds, so the reconstructed cap would be valid but
  enormous, silently defeating spatial safety on every weakref deref. The
  companion cap carries the object's true bounds. (Commit `6ecf8f3`.)
- **Packed-HashTable negative sentinel reset (AP17/AP12).** Bumping the
  packed data block to 16-byte alignment changed `HT_MIN_MASK` from `-2` to
  `-4`, which requires resetting **all** `HT_MIN_MASK_SLOTS` packed sentinels
  (`-3` and `-4`), not just the first — otherwise the data-block capability
  derives from the wrong base offset → wrong bounds → CHERIBNDERR on a
  specific packed index. (Commits `6b52e66`, `33dbfb9`.)
- **`cli_set_process_title()` inherits PostgreSQL's flat-argv clobber
  (AP65).** PHP vendors PostgreSQL's `ps_status.c` as `sapi/cli/ps_title.c`.
  `cli_set_process_title(null)` (exercised by `arginfo_zpp_mismatch`) writes
  the flat argv/environ span through `argv[0]`'s musl-tight capability →
  CHERIBNDERR (0xc). Same fix as PostgreSQL: select `PS_USE_NONE` under
  `__CHERI_PURE_CAPABILITY__` (title is cosmetic). Second occurrence of AP65
  across two unrelated projects — grep `PS_USE_CLOBBER_ARGV` early. (Commit
  `a61b461`.)
- **Cross-compile silently disabled PHP's stack-overflow guard (build-tips
  lesson).** `php_cv_have_stack_limit` is a *run-test* probe autoconf skips
  under `cross_compiling=yes`, leaving `ZEND_CHECK_STACK_LIMIT` undefined, so
  deep-recursion tests crashed as a raw stack overflow (SEGV, no `si_code`)
  instead of PHP's graceful error — trivially mistaken for a CHERI stack
  fault. Fix: pre-seed `php_cv_have_stack_limit=yes ac_cv_c_stack_direction=-1`
  in `build.sh` just like the `sizeof` cache vars. Generalizes the autoconf
  cache-override guidance to *runtime-feature* probes (see the Build System
  Tips in the index).
- **`test.sh` must parse `run-tests.php`'s summary block, not progress
  lines.** `run-tests.php` prints progress mid-line and ANSI-colorized
  (`TEST n/m [path]<ANSI>PASS<ANSI>`), so a `^`-anchored PASS/FAIL grep counts
  ZERO on a fully-green run and trips the (correct) nonzero-count guard →
  false `exit 1`. Parse the ANSI-stripped `Number of tests :` / `Tests passed
  :` summary instead. The `run-tests.php` analogue of the Ruby "assert a
  nonzero test count in-image" lesson.
- **Confirmed CHERI-safe under load.** The cross-compile-era claims held up
  when actually run: the CHERI-safe XOR allocator (AP38), the purecap fiber
  asm (`--enable-fiber-asm` works — no crashes across the suite), and the
  type-discriminated `zval` union (needed no change) all survived 10.6k tests
  with 0 faults. Difficulty stays Very High because the single systemic
  alignment root cause plus weakref provenance had to be solved by running.

### PostgreSQL REL_18_4 lessons (CLIENT-ONLY success + empirically-proven full-server infeasibility)

- **Two first-class results.** (1) The **client** target — libpq + psql +
  all `src/bin` tools — is **CHERI-clean by design**: 0 real CHERI
  anti-patterns, 3 files / +40 / -0 vs pinned ref
  `f5cc81719e6da4cbdb1f797c48b693e91018153a` (REL_18_4), 23 purecap
  client binaries (`EF_AARCH64_CHERI_PURECAP`), 10/10 client smoke tests,
  0 CHERI faults. (2) The **full server** was attempted and found
  **infeasible in-session** — a decisive, hardware-backed negative result.
- **Client-only is the curl-client archetype.** The single source change is
  a musl-sysroot header-portability guard, **not a CHERI fix**:
  `<linux/fs.h>` is absent from `/morello/musl`, so wrap the include in
  `__has_include(<linux/fs.h>)` and provide a minimal
  `#define FICLONE _IOW(0x94, 9, int)` fallback (the only symbol used, and
  already guarded by `#if defined(FICLONE)`). This keeps the reflink
  fast-path active. Files: `pg_combinebackup/pg_combinebackup.c`,
  `pg_combinebackup/copy_file.c`, `pg_upgrade/file.c`. **Lesson: a database
  *client* that speaks a wire protocol and never touches the backend's
  shared-memory segment ports as trivially as any well-written C client;
  scope a hard project down to its capability-clean subset when the full
  target is architecturally blocked.**
- **NEW AP58 — MAP_SHARED cannot carry capabilities at all on this kernel
  (hardware-probed).** A standalone purecap probe proved that
  CHERI-Linux/Morello-musl strips `LOAD_CAP`/`STORE_CAP` from the backing
  capability of *every* shared mapping — `MAP_SHARED|ANON`,
  `+PROT_MAX(rwx)`, `MAP_SHARED_VALIDATE` (EINVAL), post-map `mprotect`,
  `memfd_create`, and `shm_open` all yield a StoreCap-less mapping; storing
  a capability faults `si_code=0xd` **even single-process**. `MAP_PRIVATE`
  has StoreCap but a stored cap reads back tag=0 in a forked child (COW).
  This is the *root cause* underneath AP40's difficulty and it rules out any
  "make the segment carry caps" wholesale shortcut. See AP58 for the full
  permission-bit table.
- **Cautionary lesson — a whole-subsystem list conversion does NOT advance
  the runtime frontier when the blockers are scattered non-list pointer
  fields.** The full-server attempt clean-built (0 err / 0 CHERI-warn /
  verified purecap ELF) a **56-file** AP40 offset-from-base conversion
  (dynahash, SLRU, shmem index, predicate, syncrep, the whole lock manager,
  proc array, deadlock detector, plus a reusable `sh_ilist.h` / `sh_ptr.h`
  substrate) — yet `initdb` bootstrap still faulted at `InitProcGlobal`
  (~25 CHERIPERM 0xd) on `proc->sem = PGSemaphoreCreate()`. The goal metric
  stayed flat at ~25 across 11 cycles. The reason: converting whole
  *subsystems* and whole *list families* leaves each shmem struct's plain
  raw-pointer fields (`proc->sem`, latch owners, ~one per struct)
  unconverted, and those gate initdb one field at a time — an **unbounded
  per-field tail**. **Lesson: for a scattered-per-field systemic AP,
  progress is measured by the runtime frontier moving, not by files
  touched or lists converted. A clean-building purecap binary that boots
  ZERO steps further is not progress. Convert PER-STRUCT ALL-FIELDS (list
  links *and* raw pointers *and* pointer arrays) in strict init order, or
  recognize that the tail is unbounded and re-scope.**
- **A purecap PostgreSQL *backend* requires upstream-scale rework** on this
  platform — multi-process shared memory with pervasive raw pointers is the
  single hardest CHERI pattern, and (per AP58) there is no shortcut around
  per-field offset conversion of the entire shmem surface.
- **No new dependencies.** The client builds against the bare
  `/morello/musl` sysroot with every optional PostgreSQL library disabled
  (`--without-icu --without-readline --without-zlib …`, no `--with-*`);
  zero external purecap libraries, no `infra/deps` scripts, `deps: []`.
- **Relationship to the PostgreSQL 19devel entry below.** That earlier entry
  reports a working full-server regression run using `ShmemPtr` offsets. The
  REL_18_4 attempt did not reproduce that on this kernel: the hardware probe
  (AP58) and the flat-frontier measurement show that whole-subsystem
  conversion alone does not boot the server, and the per-field tail did not
  terminate in-session. Treat "convert the ~50 shmem files" as necessary
  but **not sufficient** — every raw-pointer field of every shmem struct
  must be converted, in init order, and the milestone is a booting `initdb`,
  not a clean build.

### PostgreSQL 19devel lessons (re-validated 2026-05-06)

- **Result**: 103 source files patched, **+3,759 / -1,346 (net +2,413)**
  vs upstream baseline `6322a02`. Build clean (0 CHERI compiler warnings,
  0 errors) on a full fresh-clone rebuild. **213/239 regression tests
  pass (89.1%), 0 crashes, 0 CHERI faults across all 239 tests** under
  strace. The 26 failures are all output-diff in 4 documented categories
  (7 dlopen, 4 Snowball, 5 MAXALIGN=16 layout, 10 plan/output ordering).
- **Three architectural decisions drive ~80% of the patch:**
  1. **`Datum` → `uintptr_t`** (AP39) — every fmgr call, every tuple op,
     every index access widens to 16 bytes.
  2. **`MAXIMUM_ALIGNOF` 8 → 16** (AP42) — postgres `configure`
     explicitly caps it at 8; **must be `sed`-patched in
     `pg_config.h` after `./configure`** (env override is ignored).
  3. **All MAP_SHARED pointer fields → `ShmemPtr` integer offsets**
     (AP40) — `src/include/storage/shmem_ptr.h` typedef = `size_t`;
     `ShmemPtrLoad(sp, T)` re-derives via
     `__builtin_cheri_address_set(shm_base, ptraddr)`. Affects ~50
     files across PGPROC, lock tables, lwlock, predicate locks, SLRU,
     WAL, bufmgr, dynahash, sinvaladt, pgstat, walsender, procarray,
     AIO. Companion file `shm_dlist.h` (integer-offset linked list).
- **AP49 (NEW) — underaligned Datum store/load in serialised streams.**
  `*(Datum *)ptr = val` patterns into byte-aligned tuple-data buffers
  trigger `-Wcheri-inefficient`. Fix: explicit `memcpy(ptr, &val,
  sizeof(Datum))` under purecap. Affects `datum.c`, `network.c`,
  `spgutils.c`, `uuid.c`, plus `gininsert.c`, `vacuumlazy.c`,
  `reorderbuffer.c` (cast bulk-memcpy `dst` to `(char *)` for
  serialisation memcpy of capability-bearing structs).
- **AP50 (NEW) — Datum binary-expression provenance.** `Datum & Datum`
  triggers `-Wcheri-provenance` because both operands are capabilities.
  **Fix: cast each operand to `(uint64_t)` before the op, then back to
  `Datum`.** Casting through `(uintptr_t)` is *wrong* — uintptr_t is
  itself a capability under purecap. Affects: `network.c` (CIDR mask).
- **Static extension registry replaces dlopen.**
  `static_extensions.[ch]` registers `plpgsql` and `regress` directly
  into the postgres binary; activated via `CHERI_STATIC_EXTENSIONS=1`
  make variable. Static musl has no `dlopen`/`dlsym`. The 7 dynamic-
  loading test failures are accepted consequences.
- **AIO forced sync**: `cheri_test.conf` sets `io_method = sync`.
  liburing isn't built for purecap, and AIO iovec structs in
  MAP_SHARED would otherwise need full ShmemPtr threading.
- **Mandatory `-O1`**: Morello clang 14 miscompiles capability handling
  at `-O2` (CHERITAG faults in unmodified code). Pinned in build script.
- **`DatumGetEOHP` rewrite**: Morello DDC is *untagged* on Linux —
  `__builtin_cheri_global_data_get()` cannot recover a tagged
  capability. Re-derive header pointers by subtracting `offsetof(...)`
  from the live (already-tagged) Datum pointer instead.
- **`oidvector` / `int2vector` padding (AP42)**: when MAXIMUM_ALIGNOF
  becomes 16, `values[]` must start at offset 32, not 24, to match
  what `ARR_DATA_PTR` computes. Add `_pad_to_maxalign[8]` block.
- **Build-script gotcha (in script, not in patch)**: a previously-
  aborted run can leave a 0-byte `pl_gram.h` next to an up-to-date
  `pl_gram.c`. The plpgsql Makefile rule for `pl_gram.h` is just
  `touch $@` (the real generator is `bison -d` running on `pl_gram.y`,
  which produces the .h as a side effect of the .c rule). Fix in
  `postgres-build.sh`: detect 0-byte `pl_gram.h` and delete both
  `pl_gram.{c,h}` so bison regenerates them; run plpgsql header
  generation as a sequential pre-step before the `-j$(nproc)` build
  to avoid races with static-extension compilation.
- **AP07 in regress.c**: musl's `inttypes.h` defines `PRI{d,u,x,X}PTR`
  with the `"l"` length modifier. Under purecap `intptr_t`/`uintptr_t`
  are `__intcap` (16 bytes), not `long` (8). The PRI-macro NLS test
  prints tiny constants (`±9999`), so the lossless fix is a
  `(long)`/`(unsigned long)` cast under `__CHERI_PURE_CAPABILITY__`.
- **Patch-baseline tag confusion**: this repo has a CHERI-WIP commit
  oddly named "baseline" (`79f698dc54`) that is *mid-CHERI-history*.
  The TRUE upstream baseline against which `cherilinux.patch` applies
  is `6322a028fa437669022473be8af39bbd89b644c3`. Always resolve
  "baseline" by reading the prepare/patch script's `git checkout`
  line, not the commit subject.
- **Test-runner contract**: `make check NO_LOCALE=1
  CHERI_STATIC_EXTENSIONS=1` from a non-root user (`postgres-test.sh`
  auto-creates a `pgtest` user when invoked as root — initdb refuses
  to run as root). `pg_regress` spawns a temp postmaster on a Unix-
  domain socket under `src/test/regress/tmp_check/`.
- **No new Docker dependencies.** All external libraries are
  `--without-*` disabled (readline, zlib, openssl, libxml, icu, llvm,
  perl, python, tcl, gssapi, pam, ldap, bonjour, systemd, liburing,
  libnuma, libcurl). Only the existing autoconf / automake / libtool
  / bison / flex / perl / make tooling is used; the Morello toolchain
  is the only purecap dep.
- **Lesson — plan for 2-3x growth past the initial typedef change.**
  Once `Datum` widens, every serialisation site, every MAP_SHARED
  field, and every alignment macro must be audited. The patch grew
  from ~3,462 ins (initial port) to ~3,759 ins after re-validation
  surfaced 4 new files of underaligned-Datum and Datum-provenance
  warnings that the original fixer missed. For any project with a
  fundamental tagged-union type, allocate a third of the work for
  the typedef and two thirds for the cascade.

### CPython 3.15.0a6 lessons (re-validated 2026-05-06)

- **Result**: 37 source files patched, +439 / -61 (cherilinux.patch
  1,150 lines) vs upstream baseline `9ebac5ceb6470c0411614bd84c4e31fda03d27cc`.
  Build clean (0 CHERI compiler warnings), `./python` carries
  `EF_AARCH64_CHERI_PURECAP`. **66/70 selected test files PASS,
  9926 individual tests, 0 CHERI faults under strace.** Cross-
  validated by a fresh-clone re-build (Phase 7) reproducing 66/70.
- **Self-hosted host-Python pattern (NEW reusable).** CPython 3.15
  build *requires* a host Python 3.15 (`--with-build-python=…`) for
  Argument Clinic, module freezing, and code generation. The
  morello-claude-code Docker image only carries Python 3.9, so
  `cpython-prepare.sh` builds a *native* (non-purecap) Python 3.15
  from the **same** source tree into `build-host/` first, then runs
  the purecap configure with `--with-build-python=$PWD/build-host/python`.
  Adds no Docker dependency at the cost of ~10–15 min wall-clock.
  **Reusable for any CPython port whose host interpreter is older
  than the target**, and the same pattern applies to any
  bootstrap-from-self build (cmake building cmake, m4 building m4,
  flex building flex).
- **musl regression — parameter-name shadowing (NEW).**
  `Modules/timemodule.c` declared `int func(PyObject *self, ...)` at
  file scope and inside one branch shadowed it with
  `pthread_t self = pthread_self();`. On glibc this compiles fine;
  on musl purecap, `pthread_t` is reached through a header chain that
  injects macros colliding with the outer `self` parameter, producing
  a cryptic `"expected expression"` error far from the real cause.
  Fix: rename the inner local to `tid`. **Watch for parameter-name
  shadowing on musl purecap whenever a header introduces a typedef
  with the same identifier as a function parameter** — `self`,
  `time`, `index`, `wait` are common collision names.
- **`-Wcheri-inefficient` is a real fault, not a perf hint.** Round 2
  surfaced an underaligned-cap-load warning at
  `Include/internal/pycore_call.h:97`. Initially mistaken for a
  performance suggestion, the warning was load-bearing: the
  compiler had emitted a non-tag-preserving load sequence that would
  silently strip capability tags from a hot eval-loop call path.
  Promotion: every `-Wcheri-inefficient` site is a candidate AP46/
  AP49 fix; verify destination alignment, never suppress.
- **AP49 in bundled third-party C libraries (NEW surface).**
  `Modules/expat/xmltok.c` `XmlInitUnknownEncoding` was passing
  `void* mem` (alignment 1) into a memcpy targeting a struct
  containing function pointers — fix: pass typed `&e->normal` whose
  alignment matches `_Alignof(void*)`. `Modules/_sre/sre_lib.h`
  `LAST_PTR_PUSH/POP` and `DATA_STACK_PUSH/POP` memcpy capabilities
  into a byte-aligned regex `data_stack` — fix:
  `__builtin_assume_aligned` hints under `__CHERI_PURE_CAPABILITY__`
  (the underlying `data_stack_base` is in fact 16-aligned because
  it is `PyMem_Realloc`'d and every push size is a multiple of 16).
  **Lesson — bundled third-party C libraries inside an interpreter
  / large-app source tree are a common AP49 site.** Audit
  `Modules/expat/`, `Modules/_hacl/`, `Modules/_decimal/`,
  `Modules/_ctypes/`, and any vendored zlib/sqlite/ffi *before*
  enabling them.
- **AP50 fires from compilation, not invocation.**
  `Python/remote_debugging.c:130` performed `uintptr_t + uintptr_t`
  where both sides were capabilities. The module is *disabled at link*
  via `MODULE_*_STATE=disabled` — it never runs — but it is still
  *compiled* into a static archive, so the `-Wcheri-provenance`
  warning fires anyway. Fix: cast both operands to `(uint64_t)`
  before the add and back to `(uintptr_t)` for the `read_memory()`
  call. **General rule: "not built / not loaded" is not the same as
  "not compiled"** — always grep for AP50 candidates across the
  *full* Setup.local module list, including the disabled ones.
- **`_PyStackRef` non-debug round-trip via `uint64_t` is empirically
  safe with `Py_GIL_DISABLED=0` (default).** 9926 individual tests
  passed with 0 `si_code=0x[acd]` faults, replicating the prior-port
  outcome. Re-verify on any future CPython port that enables
  free-threading (`Py_GIL_DISABLED=1`) — that path was *not*
  exercised here.
- **CPython 3.15 baseline drift since prior port (lessons specific
  to ae0d2875 → 9ebac5c).** Round 2 of the build-fixer had to apply
  drift fixes in `Objects/call.c`, `Objects/typeobject.c`,
  `Python/ceval_gil.c`, `Python/crossinterp_data_lookup.h`,
  `Python/perf_jit_trampoline.c`, `Python/traceback.c`,
  `Modules/_elementtree.c`, `Modules/_struct.c`, `Modules/signalmodule.c`,
  `Modules/timemodule.c`. None were fundamental new anti-patterns;
  all were re-instances of AP12/AP15/AP49 in code that didn't exist
  in the prior baseline. **Lesson — re-applying a known-good patch to
  a newer baseline of the same project still requires a
  `-Wcheri-*`-driven sweep**, not just the fuzz-resolution reapply.
- **Disabled features and why** (carry-over from prior port,
  re-confirmed). All optional Python deps (`zlib`, `_ssl`,
  `_ctypes`/libffi, `_uuid`, `_dbm`/`_gdbm`, `_bz2`, `_lzma`,
  `_zstd`, `readline`, `_decimal`/libmpdec) are disabled because the
  upstream libraries are not in the CHERI musl sysroot.
  `_multiprocessing` and `_posixshmem` are disabled because
  MAP_SHARED strips capability tags (AP40). `mimalloc` is disabled
  because its XOR-encoded free-list (AP38) is incompatible.
  Adaptive bytecode specialiser (`ENABLE_SPECIALIZATION`) is
  disabled because its 2-byte `uint16_t` cache slots cannot store a
  16-byte capability (AP12). `--without-doc-strings`, `--disable-ipv6`,
  `--disable-test-modules` are cosmetic minimisation, not CHERI-
  forced — re-enable on demand.
- **No new Docker dependencies.** prepare.sh self-hosts the host
  Python from the same source tree; all required system packages
  (`autoconf`, `automake`, `gcc`, `make`, `clang`, `perl`) are
  already in `Dockerfile.claude-code`.

### CPython 3.13.3 lessons (stable release, leaner patch than 3.15)

- **Result**: 21 source files patched, +212 / -8 (cherilinux.patch
  489 lines) vs upstream baseline `6280bb547840b609feedb78887c6491af75548e8`.
  Build clean (0 CHERI compiler warnings), `./python` carries
  `EF_AARCH64_CHERI_PURECAP`. **66/76 selected test files PASS,
  0 CHERI faults under strace.** 10 failures all expected: sizeof
  mismatches (test_str, test_struct, test_pickle), musl locale
  differences (test_re, test_os), disabled modules (test_class,
  test_compile, test_logging), and function introspection (test_functools,
  test_operator).
- **Smaller patch than 3.15, same core patterns.** The 3.13.3 patch is
  489 lines vs 1,150 for 3.15.0a6, touching 21 files vs 37. The
  reduction comes from 3.13.3 having fewer bundled-library AP49 sites
  (no expat/sre patches needed) and no `remote_debugging.c` module.
  The core anti-patterns are identical: AP10 (asm guard), AP11
  (sizeof checks), AP12 (allocator + specializer), AP37 (dict/dtoa
  alignment), AP50 (GC provenance), AP54 (static modules).
  **Lesson -- older stable releases of the same project are often
  easier to port than bleeding-edge alphas**, because they have fewer
  experimental subsystems (e.g., no adaptive specializer changes, no
  remote debugging module).
- **Cross-module dlopen CHERITAG is the dominant runtime issue (AP54
  broadening).** The single highest-impact fix was building all 22
  extension modules as static via `Modules/Setup.local`. musl purecap's
  dynamic linker does not set capability tags for cross-module symbol
  references when `.so` files access globals in the main binary. This
  is broader than the original AP54 (TLS-only): it affects any global
  variable, function pointer, or type object accessed across a dlopen
  boundary. Resolved 6+ crash-class test failures in one commit.
  **Reusable pattern: for any interpreter with loadable modules
  (CPython, PHP, Ruby, Lua), default to static-linking all modules
  under musl purecap until the dynamic linker is fixed.**
- **Adaptive specializer incompatible with CHERI (AP12).** CPython's
  adaptive bytecode specializer uses `uint16_t` cache slots (2 bytes)
  to store inline cache entries. On CHERI, capability-typed cache
  entries require 16 bytes. Rather than restructuring the cache layout,
  the fix is to disable specialization entirely:
  ```c
  #ifdef __CHERI_PURE_CAPABILITY__
  #undef ENABLE_SPECIALIZATION
  #define ENABLE_SPECIALIZATION 0
  #endif
  ```
  Performance impact is acceptable for a correctness-first port. The
  same pattern applies to any JIT/specializer with fixed-width inline
  caches smaller than 16 bytes.
- **Dict entry alignment (AP37) via `__builtin_cheri_address_set`.**
  `_DK_ENTRIES()` in `pycore_dict.h` returns a pointer to dict entries
  that may not be 16-byte aligned (the dict key/value arrays follow a
  variable-length hash table). Fix: align the computed entry pointer
  up to `_Alignof(void*)` using `__builtin_cheri_address_set` +
  `__builtin_align_up`. This is a reusable technique when the
  allocation base is known-aligned but computed offsets are not.
- **dtoa.c alignment fixes (AP37).** CPython's bundled dtoa (float-to-
  string conversion) uses a custom allocator (`Balloc`) that returns
  blocks with metadata headers. On CHERI the header size changes,
  misaligning subsequent pointer fields. Fix: pad the header in both
  `pycore_dtoa.h` and `dtoa.c` to maintain 16-byte alignment. Same
  pattern as SQLite's `mem1.c` allocator header fix (AP36/AP37).
- **`_PyRuntime` section attribute guard.** `Python/pylifecycle.c`
  applies `__attribute__((section(".PyRuntime")))` to the `_PyRuntime`
  global. Under CHERI purecap, this custom section placement can cause
  the runtime structure to be placed at an address where the dynamic
  linker does not set capability tags. Fix: guard the section attribute
  with `#ifndef __CHERI_PURE_CAPABILITY__` so the standard `.bss`
  placement is used under purecap. This is a variant of AP54 --
  custom section placement can interfere with capability tag setup.
- **Self-hosted build pattern confirmed.** Identical to 3.15: build a
  native host Python first (`./configure && make`), then cross-compile
  purecap with `--with-build-python=$PWD/build-host/python`. CPython
  3.13+ requires Python 3.10+ as the build host (match statements in
  build tools). No external Docker dependencies needed.
- **No new Docker dependencies.** The Dockerfile uses only the base
  `cheri-linux` image. All extension modules are compiled from CPython's
  own source tree as static built-ins.

### CPython 3.13.3 full-working-port reopen lessons (ctypes + multiprocessing + full suite, null-DDC systemic AP81)

The `wip` port above was **hollow on the test/feature axis** and was
reopened. `66/76` was a curated ~10-module sliver of the ~470-module
suite; `ctypes`/`multiprocessing`/`_posixshmem`/the specializer were
disabled to reach green; and the strace gate covered 10 modules. The
reopen restored ctypes + multiprocessing/`_posixshmem`, ran the **full
suite** against a native same-ref oracle, and held a **0 port-caused CHERI
faults** bar. Result: **468/512, 0 port-caused faults**, residue entirely
non-port. The build-side fixes (AP10/AP11/AP12/AP37/AP50/AP54) carried over
unchanged — this reopen is a lesson about *features and verification*, not
about the original build fixes being wrong.

- **The null-DDC platform fact is the dominant systemic driver (NEW
  AP81).** Morello-Linux/musl's DDC is **NULL (tag=0)** — measured
  directly. So the CheriBSD idiom "rebuild a pointer from a bare integer
  via `address_set` on the DDC" produces an **untagged** pointer that
  faults SEGV_CPERR. Every API that stashes a pointer as an integer and
  reconstructs it later is broken. Two committed fixes dominated the whole
  port:
  - **ctypes `CDLL._handle` as a `PyCapsule`** (not a Python `int` →
    `PyLong_AsVoidPtr`). ONE fix cleared **~20 `test_ctypes` submodules**
    (the plain `dll.func` idiom) plus the spawned-child
    multiprocessing/subprocess/`concurrent.futures` cluster.
  - **`pthread_t` via an `ident → pthread_t` companion map** (AP15),
    recovered at `pthread_kill`/`pthread_getcpuclockid`. A
    `(pthread_t)(uintptr_t)id` cast is **not** a fix — still provenance-free.
  The *fundamental* sub-case — `from_address(int)`, `PyLong_AsVoidPtr(int)`
  — is **unfixable** on null-DDC (a bare integer carries no provenance and
  there is no DDC to rebuild from). Classify CHERI-FUNDAMENTAL, prove each
  by **deselection**, document as a platform limitation.
- **A fail-stop test runner undercounts faults even over the WHOLE suite.**
  `regrtest` runs each test *file* as one worker that **stops at its first
  crashing subtest**, so a full-suite strace count saw **28** faults where
  **48** existed (`test_ctypes` hid ~20 behind its first crash). The port
  nearly shipped on that false premise. The authoritative surface needs
  each subtest in its **own process** + per-core symbolization — a
  partitioned, isolation-classified gate (see the debugging chapter).
- **ctypes is restorable; its closures and variadics are not (NEW AP82,
  BLOCKED-ON-DEP).** A purecap static libffi (the **CTSRD-CHERI fork**
  `v3.4.4-cheriabi`, built **inline in `build.sh`**) assembles under
  `-mabi=purecap` (clearing the AP10 blocker that stops upstream libffi
  3.4.6) and plain `ffi_call` works. But `ffi_closure_SYSV` returns with
  `csp`/`c29` **untagged** across the inner call (every `CFUNCTYPE`
  callback faults), and variadic `ffi_call` faults in musl `pop_arg`/
  `va_arg`. A standalone ~30-line repro against `libffi.a` proves both are
  **external** (static-tramp swap + Executive-entry both proven non-fixes).
  16 faults — classify BLOCKED-ON-DEP, report upstream; all libffi edits
  live in `build.sh`, never `cherilinux.patch`.
- **The perf/JIT trampoline is unsupportable on Morello-Linux (NEW AP83).**
  The mmap'd perf stack trampoline needs the capability **Executive**
  permission, which userspace `mmap` cannot grant → it runs Restricted
  (`csp`=RCSP=0) and faults CHERIPERM. Disable via CPython's own gate
  (leave `PY_HAVE_PERF_TRAMPOLINE` undefined in the purecap `pyconfig.h`);
  `test_perf_profiler` then SKIPS honestly and `perf_jit_trampoline.c` is
  net-zero. Same Executive-mode-execution class as the libffi closures.
- **multiprocessing/`_posixshmem` AP40 was over-applied in the wip port.**
  Neither C extension stores a capability in a `MAP_SHARED` region
  (`_posixshmem` wraps `shm_open`/`shm_unlink`; `_multiprocessing` provides
  POSIX named semaphores; `SharedMemory.buf` is raw bytes). Re-enabling
  them needed only an AP11 16-byte format-code arm in `multiprocessing.h`
  and a `-Wcheri` sweep — no offset redesign. **Lesson: AP40 applies only
  when a capability is actually stored in shared memory; verify with grep
  before disabling a feature for it.**
- **The specializer stays disabled (AP12), by user decision.** Restoring it
  is an architectural bytecode-format redesign (16-byte caps can't sit at
  2-byte `_Py_CODEUNIT` granularity inside `co_code_adaptive`) with zero
  correctness benefit. Ship `ENABLE_SPECIALIZATION=0` and document it.
- **Infra Suggestion (recorded, for a maintainer).** Purecap **libffi** is
  broadly reusable (ctypes, any FFI port). Promote the inline `build.sh`
  build to a reusable `infra/deps/build-libffi.sh` (or a `projects/libffi/`
  library port). Agents must not edit `infra/`; this is a maintainer note.

### PX4-Autopilot lessons (SITL / POSIX, first robotics / flight-control port)

- **Result**: 23 files changed, +281 / -50 (683-line patch) vs upstream
  baseline `fd50e04a473faa21e8db606bcd431cd513af49d5`. Single static
  purecap ELF `bin/px4` (~32 MB), `morello_elf` → `EF_AARCH64_CHERI_PURECAP`,
  0 CHERI compiler warnings. Boots no-sim to clean shutdown with **0 CHERI
  faults** (strace `si_code=0x[abcd]` = 0). In-binary `tests all` systemcmds
  suite: **12/15 PASS**; the 3 fails are env/config-excluded, none CHERI
  (i2c_spi_cli registry empty on SITL, sleep needs a real-time backend,
  parameters disk-export I/O). Difficulty **HIGH** — size + C++ + middleware
  + build-system complexity, not any single hostile pattern. ~1.0M LOC, ~4,554
  C/C++ files, 34-submodule CMake superbuild. **Greenfield**: first PX4 /
  uORB / MAVLink / robotics CHERI port anywhere.
- **CMake superbuild gold-vs-lld override was the #1 link blocker.** PX4
  unconditionally probes for GNU `gold` on POSIX and appends `-fuse-ld=gold`,
  which **overrides** the toolchain's `-fuse-ld=lld` (last `-fuse-ld` wins).
  gold cannot process Morello capability relocations
  (`ld.gold: error: Invalid/unrecognized reloc reloc 57347`, R_MORELLO_*).
  Fix: toolchain file sets `set(PX4_CHERI_PURECAP TRUE)`; guard the gold probe
  with `if(POSIX AND NOT PX4_CHERI_PURECAP)`. **Generalize: audit any CMake
  project for hardcoded `-fuse-ld=gold` / `find_program(... gold)` that
  overrides lld.**
- **Generated-artifact capture gap (fresh-clone-only regression).** A file
  that is **both** shipped in `cherilinux.patch` **and** regenerated by a
  `prepare.sh` heredoc must be kept consistent in **both** places. PX4's
  toolchain file is patched (so it ships in the diff) and regenerated by
  prepare.sh; the gold-skip marker was added to the patched copy but not the
  heredoc, so a fresh clone overwrote the marker at prepare time → gold
  reappeared at link → fails on Morello relocs. The working tree never
  exercises the generator, so **only fresh-clone validation catches this.**
  Same class as the two-tree submodule pitfall, but for generated artifacts.
- **Large-CMake-superbuild methodology**: use a CHERI toolchain file via
  `-DCMAKE_TOOLCHAIN_FILE` (mandatory purecap flags, `-Wcheri*` ON, static
  link flags, `set(CMAKE_C/CXX_COMPILER_WORKS/FORCED TRUE)` to skip the
  try-compile probe); add a **new pruned build config** (`cheri.px4board`, a
  new `px4_sitl_cheri` label flipping only DDS + simulation Kconfig to `=n`)
  rather than editing the default; **selectively init only the submodules the
  target needs** (mavlink recursively for nested pymavlink codegen, libevents,
  gps/devices, heatshrink) — never `--init --recursive` over the multi-GB tree.
- **CDev ioctl ABI width (now AP78; this entry originally said "AP04-class", cross-cutting).** `ioctl(..., unsigned
  long arg)` (8 B) cannot carry a 16-B capability — handlers cast `arg` to
  pointers. Widen `arg` to `uintptr_t` across the whole CDev ABI (both CDev
  base classes + `px4_ioctl` + uORB device node + every overriding handler:
  px4io, iridiumsbd, led). A single header-rooted type change touching all
  overriders and call sites.
- **prctl thread-naming (env/libc, not a capability bug).** `pthread_setname_np`
  / `getname_np` for the **self** thread hit EFAULT / "failed to set name" on
  this musl/Morello target. Reroute self thread-name set/get to direct
  `prctl(PR_SET_NAME / PR_GET_NAME)`.
- **px4::atomic / 128-bit capability atomics is a NON-issue (phantom blocker).**
  PX4's `atomic.h` gates pointer atomics behind
  `static_assert(__atomic_always_lock_free(sizeof(T), 0))`. On Morello musl
  `__atomic_always_lock_free(16, 0) == 1` — 128-bit capability load/store/CAS
  on `T*` is lock-free and compiles/runs cleanly (the `DynamicSparseLayer`
  `Slot*` CAS hot path proves it). Flagged as the #1 compile-gating risk; a
  standalone probe retired it before any source change. Record so future ports
  do not chase it.
- **fuzztest infrastructure exclusion (test-path lesson).** PX4's GoogleTest
  macros (`px4_add_unit_gtest` / `px4_add_functional_gtest`) **unconditionally**
  link `fuzztest`, which `FetchContent`-pulls abseil / re2 / googletest /
  antlr4 / protobuf and forces `FUZZTEST_FUZZING_MODE ON` (ASAN, not
  purecap-compatible). No standalone-buildable gtest path exists. **Lesson: a
  large C++ project's "unit test" target may hard-depend on a heavyweight test
  framework that cannot build under purecap — identify a lighter native test
  path that still exercises the CHERI-sensitive code** (here PX4's in-binary
  `tests all` systemcmds suite, covering atomics, bitset, BSON serialization,
  value math, and the param store).
- **CHERI-friendly by construction (no source change needed):** the uORB
  message bus is a **value-copy of POD message structs** (byte-wise memcpy of
  generated scalar/array structs — no shared memory, no pointer-passing);
  intrusive containers store real `T*` links (no `container_of` / offsetof
  reconstruction); flight math is value-math templates (`src/lib/matrix`, not
  Eigen); the `param_value_u` tagged union grows to 16 B cleanly and BSON
  serializes typed scalars, never the raw `void*` arm.
- **New anti-pattern surfaced: AP51** — poll()/ppoll() EFAULT on a
  provably-valid capability under concurrent-signal syscall restart (Morello
  kernel artifact). The load-bearing runtime finding; every other runtime
  concern (param union, uORB/dataman POD serialization, `%l*` format sites)
  cleared at boot with 0 CHERI faults and needed no source change.
- **No purecap libraries built from source.** PX4 vendors all C/C++ deps as
  in-tree git submodules. The only external requirement is **8 host-side
  Python codegen pip packages** (`empy`, `pyros-genmsg`, `jinja2`,
  `kconfiglib`, `packaging`, `pyyaml`, `jsonschema`, `toml`) that prepare.sh
  runtime-installs — recommend baking them into `Dockerfile.claude-code`.

### PX4-Autopilot v1.16.2 lessons (re-port, confirming stable patterns)

- **Result**: 13 files changed, +90 / -13 (299-line patch) vs upstream
  baseline `54f0455ffcd755534539a7cf33a09a20bf71d29d` (tag v1.16.2).
  Single static purecap ELF `bin/px4` (~32 MB),
  `morello_elf` confirms `EF_AARCH64_CHERI_PURECAP`, 0 CHERI compiler warnings.
  **12/15 systemcmds PASS, 0 CHERI faults** (strace verified). Same 3
  env/config-excluded tests as the prior port (i2c_spi_cli, sleep,
  parameters disk-export). Difficulty **HIGH** (same as prior), but patch
  is 68% smaller (+90/-13 vs +281/-50) due to a cleaner board config
  and fewer submodule init issues on the v1.16.2 tag.
- **Second successful PX4 re-port confirms pattern stability.** Every
  anti-pattern identified in the prior port (baseline fd50e04a) was
  present in the same files with the same fix. No anti-pattern disappeared
  and no new CHERI-specific anti-pattern appeared. This validates that the
  PX4 CHERI port recipe is reproducible across baselines: apply the CDev
  ioctl ABI widening (AP78, then labeled AP04), gold linker guard, prctl thread-naming, and
  AP51 poll/ppoll EFAULT guard, and the build succeeds.
- **NEW: musl sysroot missing `asm-generic/termbits.h` (kernel UAPI header).**
  `sbus.cpp` needs `BOTHER`, `CBAUD`, `TCGETS2`, `TCSETS2`, and
  `struct termios2` for the S.Bus 100 kbaud custom baud rate. The CHERI musl
  sysroot does not ship `asm-generic/termbits.h`. Fix: under
  `__CHERI_PURE_CAPABILITY__`, provide inline definitions matching the
  AArch64 kernel ABI values. **Generalizes: any project using custom baud
  rates (`BOTHER` / `termios2`) will hit this on musl; provide fallback
  defines guarded by `__CHERI_PURE_CAPABILITY__`.**
- **NEW: musl sysroot missing `linux/spi/spidev.h`.**
  `gps.cpp` uses `SPI_IOC_WR_MAX_SPEED_HZ` / `SPI_IOC_RD_MAX_SPEED_HZ`.
  Same pattern: provide the two ioctl definitions inline under
  `__CHERI_PURE_CAPABILITY__` with the standard SPI ioctl magic.
- **NEW: CMSIS_5 / Cortex-M inline assembly in GYRO_FFT.** Embedded
  projects often bundle CMSIS DSP libraries containing ARM Cortex-M inline
  assembly (`__asm volatile` with Thumb-2/M-profile instructions). These
  cannot assemble on AArch64/Morello. Disable the offending module in the
  board config (here: `GYRO_FFT=n` in `cheri.px4board`). **Generalizes:
  any embedded project with bundled CMSIS, ARM DSP, or Cortex-M asm must
  disable those modules for AArch64 CHERI builds.** **[Correction, v1.17.0
  port: too strong for PX4. The CMSIS `cmsis_gcc.h` Cortex-M asm in
  GYRO_FFT is never instantiated on SITL. Its only effect is a clang
  `-Wasm-operand-widths` warning (fatal under PX4's `-Werror`), not an
  assembler error. Upstream already exempts Apple arm64 from that warning;
  extending the exemption to `CMAKE_SYSTEM_PROCESSOR aarch64` keeps
  GYRO_FFT enabled, and upstream's `imu_filtering` test then passes on
  purecap. Check whether the asm is actually reachable before disabling a
  module, and do not confuse this non-CHERI warning with a `-Wcheri*` one.]**
- **NEW: C++ implicit link libraries with `CMAKE_CXX_COMPILER_WORKS TRUE`.**
  When a CMake toolchain file sets `CMAKE_CXX_COMPILER_WORKS TRUE` (or
  `CMAKE_CXX_COMPILER_FORCED TRUE`) to skip the try-compile probe, CMake
  also skips its implicit C++ runtime library detection. The linker then
  fails with undefined references to `__cxa_*`, `operator new/delete`,
  `__gxx_personality_v0`, etc. Fix: add `-lc++ -lc++abi -lunwind` to the
  toolchain file's linker flags (`CMAKE_EXE_LINKER_FLAGS`,
  `CMAKE_SHARED_LINKER_FLAGS`). **This applies to ALL CMake cross-compile
  ports using the CHERI toolchain file with compiler-works bypass.**
- **GoogleTest subset: confirmed infeasible (fuzztest FetchContent).** PX4's
  `px4_add_unit_gtest` / `px4_add_functional_gtest` macros unconditionally
  pull fuzztest via `FetchContent`, which chains abseil / re2 / protobuf.
  No way to build a GoogleTest subset without fuzztest. Confirmed same
  conclusion as the prior port.
- **Patch size reduction (68% smaller) explained.** The v1.16.2 re-port
  needed fewer changes because: (1) the CHERI toolchain file and
  `cheri.px4board` board config are generated by the build script rather
  than patched into upstream (avoiding the "generated-artifact capture gap"
  lesson from the prior port); (2) the v1.16.2 codebase had fewer
  driver-level ioctl overrides that needed widening (only CDev base +
  uORB, not px4io/iridiumsbd/led); **[Correction, v1.17.0 port: wrong.
  `device::CDev::ioctl(..., unsigned long)` and the px4io/IridiumSBD/led
  overrides, plus the `(unsigned long)` narrowing in `orb_check` and
  `orb_get_interval`, are all present at v1.16.2. That recipe missed them; it
  did not avoid them. See AP78.]** (3) the build script handles submodule
  init directly. **Lesson: for re-ports, keep generated artifacts out of
  the patch and in the build script where possible.**

### PX4-Autopilot v1.17.0 lessons (fresh port, full upstream harness, 29/29)

- **Result**: 27 files changed, +193 / -25 (3 new: `boards/px4/sitl/cheri.px4board`,
  `boards/px4/sitl/src/i2c.cpp`, `spi.cpp`) vs `d6f12ad1c4f70ad3230afd7d86e971421e02fef4`
  (tag v1.17.0). Dynamically linked purecap `bin/px4` plus `examples__dyn_hello.px4mod`, both
  `EF_AARCH64_CHERI_PURECAP`, 0 compile errors, 0 CHERI warnings. **29/29 tests, 0 CHERI faults**
  (strace over every test): upstream's 19 per-test SITL scripts plus `i2c_spi_cli`, 4 cmd tests,
  `imu_filtering`, `dyn` and 3 posix cmd tests. One build-fixer cycle and one test-fixer cycle.
  The three tests earlier ports wrote off as "env-excluded" (`i2c_spi_cli`, `sleep`,
  `parameters`) all pass. None of them was a CHERI problem; each was a configuration or harness
  problem.
- **Label boards are merged over `default.px4board`.** `-DCONFIG=px4_sitl_<label>` merges
  `boards/px4/sitl/<label>.px4board` on top of `default.px4board`
  (`Tools/kconfig/merge_config.py`, `cmake/kconfig.cmake`). So `cheri.px4board` should be a small
  **delta**: list only the changes, and use explicit `=n` lines to turn things off. A full board
  copied from an older release breaks when upstream renames options. v1.17.0 removed
  `MODULES_FW_POS_CONTROL` / `MODULES_ROVER_POS_CONTROL`, which the earlier port's board still set.
  The tests need no extra line: `default.px4board` sets `CONFIG_BOARD_TESTING=y`, and the
  top-level `Kconfig` `BOARD_TESTING` does `select SYSTEMCMDS_TESTS`. The v1.17.0 delta mirrors
  upstream `test.px4board` (`BOARD_NOLOCKSTEP=y`, `DRIVERS_DISTANCE_SENSOR_LIGHTWARE_LASER_SERIAL=y`)
  and turns off only `UXRCE_DDS_CLIENT` and `SIMULATION_GZ_{MSGS,BRIDGE,PLUGINS}`.
- **`CONFIG_BOARD_NOLOCKSTEP=y` is required for upstream's SITL harness when no simulator runs.**
  Every per-test script (`test_template.in`) runs `simulator_mavlink start`. Under the lockstep
  scheduler that start blocks until a simulator sends `HIL_SENSOR`, so time never advances. That
  is the real cause of the old `sleep` "env-excluded" failure. Upstream's own `test.px4board`
  sets NOLOCKSTEP for the same reason.
- **`i2c_spi_cli` fails on stock SITL because the bus options are compiled out.**
  `platforms/common/i2c_spi_buses.cpp` builds the `-I/-s/-S/-X` options only
  `#if defined(CONFIG_I2C)/(CONFIG_SPI)`, and the SITL `board_config.h` defines neither. getopt
  returns `?` and the test's first assert fails. The fix, without touching the test: define
  `CONFIG_I2C 1` / `CONFIG_SPI 1` in `boards/px4/sitl/src/board_config.h` (as navio2 and
  beaglebone-blue do), and add empty `px4_i2c_buses` / `px4_spi_buses` tables
  (`= {}`, bus = -1) so the board links. This also compiles the Linux i2c-dev/spidev driver
  paths, which exposed AP01 `I2C_RDWR` in `device/posix/I2C.cpp`. `SPI.cpp`'s
  `spi_ioc_transfer.tx_buf`/`rx_buf` stay `__u64` addresses (the UAPI type). That code is
  unreachable on SITL and left open for real spidev hardware.
- **dyn/dlopen works with a dynamic purecap link.** Link px4 with
  `-rdynamic -Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic -ldl`.
  `dyn` then dlopens `examples__dyn_hello.px4mod` and prints `1: PASSED` with 0 faults. AP54
  (cross-module TLS/globals) did not trigger for this small module. Without the rpath, px4 fails
  at startup with `Error loading shared library libc++.so.1` / `Error relocating ... symbol not
  found` (see index.md). The Dockerfile checks the purecap loader, `/morello/musl/lib/libc.so`,
  `libc++.so.1` and px4's RUNPATH.
- **Upstream's harness, reimplemented without ctest.** In v1.17.0, `BUILD_TESTING` (and therefore
  `CONFIG=px4_sitl_test`) runs `add_subdirectory(test)` and `fuzztest_setup_fuzzing_flags()`.
  That pulls in the fuzztest submodule, abseil and forced ASAN, none of which can build purecap.
  Keep `-DCMAKE_TESTING=OFF`. `test.sh` then reproduces `platforms/posix/cmake/sitl_tests.cmake`
  directly: the same templates (`test_template.in`, `test_cmd_template.in`, `cmd_template.in`)
  with the same `@var@` substitution, argv, working directories and PASS/FAIL regex semantics,
  and ctest's default 1500 s timeout. Every test runs under `strace -f` for the CHERI fault
  gate. **Lesson: when the test driver cannot be built purecap, reimplement its *semantics*.
  Do not shrink the suite.**
- **Recipe simplifications vs the earlier ports:** `-DUSE_LD_GOLD=OFF` replaces the gold guard
  hunk. `-idirafter /morello/usr/include` replaces the pasted spidev/termios2 definitions; only a
  `TCGETS2`/`TCSETS2` fallback remains in `sbus.cpp`. GYRO_FFT stays enabled: the upstream Apple
  arm64 `-Wno-asm-operand-widths` exemption is extended to aarch64 (a non-CHERI warning from
  unused Cortex-M asm), so `imu_filtering` runs.
- **Non-CHERI log noise checked and left alone:** `param importing/export failed (-1)` in
  cmd-template tests (no `param select`; the POSIX flash stubs return -1); the tests' own negative
  cases that log ERROR; `pthread_setschedparam failed (1)`, which is EPERM because the container
  lacks CAP_SYS_NICE; a single mavlink-receiver `ppoll` restart EFAULT (AP51 family), which its
  `ret <= 0` loop already absorbs.

### ArduPilot Copter-4.6.3 REOPEN lessons (full working port — real gtest suite + bounded SITL autotest, dynamic)

The original ArduPilot port (lessons in the subsection below) was **hollow**: its committed
`test.sh` "6/6" was ELF purecap-flag checks on the six vehicle binaries, not test cases, and
`./waf tests` built the gtest suite but never ran it (`|| echo WARNING` swallowed). The 2026-11-12
reopen made it a genuine full working port. Difficulty **Very High**.

- **Result**: 16 files, +316 / -69 vs baseline `92b0cd788ec29406f26c6f9c31d5ceedbd1cc538`
  (Copter-4.6.3). **861/861 gated gtest cases, 0 CHERI faults (unit-suite=0, autotest=0), 0
  CHERI regressions** against a native gcc same-ref oracle, reproducibly in Docker. Six vehicles,
  all `EF_AARCH64_CHERI_PURECAP`, now **dynamically linked**.
- **NEW AP87 — the headline: a zeroing (`calloc`-backed) `operator new` dropped by a link
  change.** ArduPilot (`AP_Common/c++.cpp`) defines `operator new`/`new[]` via `calloc` on
  purpose so that pointer members a constructor leaves unset read back as NULL. That invariant is
  brittle under CHERI: the morello board had dropped `-Wl,--wrap,malloc`, which left `c++.o` with
  an unresolved `__real_malloc`, so the linker **excluded the whole TU** and `operator new`
  resolved to libc++abi's **weak, non-zeroing** definition. Every class with an unset pointer
  member deref'd/freed in a destructor then held untagged garbage → `SEGV_CPERR`. It was a
  **moving target** — each "initialise this one member" fix shifted the fault to the next class
  (`ekf_imu_buffer::buffer` → `Device::_checked.regs`(`delete[]`) → `GCS_MAVLINK*` in
  `MissionItemProtocol` → `send_text`). The root fix is a **whole-class** one: relink the strong
  calloc-backed `operator new` (C++ runtime at the END of the link line via waf `env.LIB` +
  `-Wl,-u,_ZnwmRKSt9nothrow_t`, verified `_Znwm` tail-calls `calloc`), remove the dead
  `__wrap_malloc`/dangling `__real_malloc`, and value-init members as defence-in-depth. See AP87.
  **Note the irony**: the original port recorded `--wrap,malloc` *removal* as its operator-new
  fix — that removal is exactly what later dropped the override TU under the dynamic reopen.
- **Only a deep runtime driver reproduced AP87.** The fault needs objects constructed, used, and
  *destroyed* on a dirty heap. It surfaced ONLY under the pymavlink-poked SITL autotest; the
  degraded (no-poke) 200 s runs and 25× standalone 30 s runs never hit it, and it was intermittent
  (~1/50, heap-state dependent). A shallow init smoke proves nothing about destructor/allocator
  paths — gate such a project with a runtime driver that exercises object teardown.
- **`./waf tests` builds, `./waf check` runs** (the hollow-test trap — see the build-system tips in
  the toolchain chapter). The real gate builds `./waf tests`, then runs each
  `build/morello/tests/*` under a per-binary `strace -f` fault trace with `--gtest_output=xml`,
  aggregates true per-case pass/total, and classifies pre-existing failures with a native gcc
  same-ref oracle (`--board sitl`). 14 pre-existing non-blocking failures (10 `HAL_DEBUG_BUILD`-gated
  death tests + clang-vs-gcc FP divergence) fail BOTH oracle and purecap, so they are not CHERI bugs.
- **The `SEGV_CPERR` symbolic-rendering hazard struck again** (now a cross-project fact — nginx,
  zstd, ArduPilot). The first honest run reported `unit-suite=0 faults` while `test_ring_buffer`
  was actually `SEGV_CPERR`-crashing, because `FAULT_RE` matched only numeric `si_code=0x[a-d]`.
  Broaden to `SEGV_CPERR|SEGV_CHERI[A-Z]*|si_code=0x[a-d]|BUS_ADRALN`. See the debugging chapter.
- **static → dynamic to enable AP_Module; AP54 de-risked.** A `-static` musl binary links
  `dlopen` but returns NULL at runtime ("Dynamic loading not supported"), so enabling AP_Module's
  dlopen plugins required switching the whole build to dynamic linking. Under dynamic musl purecap,
  dlopen/dlsym resolve with **valid tags** (standalone proof + full 6-vehicle AP_Module context, 0
  faults), reinforcing the httpd AP54 refinement that real DSO is safe when modules talk through a
  registered function table. See AP54.
- **Networking re-enabled via the SITL host-socket backend, no lwip** (`AP_NETWORKING_NEED_LWIP`
  is false for the SITL board). See the build-system tips.
- **Incremental builds mask CHERI warnings.** Stage A's incremental `verify-build` reported 0
  warnings; a clean full build surfaced 13 benign pre-existing ones (7 AP49 AP_Param
  `-Wcheri-inefficient` + 4 AP15 SIM spidev `__u64` + 2 AP01 Lua) — declared `accepted_residual=13`
  from the clean build. This also explains how the prior hollow port recorded `cheri_warnings=0`.
- **AP16/AP46 param_save ring: suspected but DISPROVEN.** The scout flagged the only pointer-bearing
  `ObjectBuffer<T>` as a tag-loss risk; a standalone proof (16-aligned 32-byte slots, no wrap-split,
  18M-op churn) showed musl memcpy preserves the tags. Not the cause of the autotest fault — AP87 was.

### ArduPilot Copter-4.6.3 lessons (second robotics/flight-control port, waf build system)

- **Result**: 9 files changed, +172 / -58 (572-line patch) vs upstream
  baseline `92b0cd788ec29406f26c6f9c31d5ceedbd1cc538` (tag Copter-4.6.3).
  Six static purecap SITL binaries (arducopter, arduplane, ardurover,
  ardusub, antennatracker, blimp), all verified `EF_AARCH64_CHERI_PURECAP`.
  **6/6 vehicles build and start, 0 CHERI faults** (strace verified on
  --help and SITL initialization). 13 CHERI warnings (non-fatal, in
  AP_Param and Lua subsystems). Difficulty **High** (~3,184 source files
  excluding submodules, waf build system, AP_Param union type-pun used
  by 503 files).
- **First CHERI purecap port of ArduPilot.** No prior CHERI support
  existed in the ArduPilot codebase or CheriBSD ports. This is the
  second robotics/flight-control port after PX4-Autopilot.
- **AP_Param `ptrdiff_t` pointer arithmetic is the dominant issue
  (AP01/AP02/AP03).** ArduPilot's parameter system stores object
  base addresses as `ptrdiff_t` (8 bytes on CHERI), then uses
  `reinterpret_cast<ptrdiff_t>(this)` for pointer arithmetic. On
  CHERI, this truncates the 16-byte capability to 8 bytes, destroying
  the tag. Fix: replace all `ptrdiff_t`-based pointer arithmetic with
  `char*` operations that preserve capability provenance. This is the
  same class of problem as PX4's CDev ioctl `unsigned long` → `uintptr_t`
  (AP78), but expressed through pointer subtraction rather than function
  parameter types. **Generalizes: any C++ codebase using `ptrdiff_t` or
  integer types for base-address arithmetic needs conversion to typed
  pointer operations.**
- **waf build system integration via board class.** ArduPilot uses waf
  (Python-based) with a board class abstraction (`Tools/ardupilotwaf/boards.py`).
  Creating a new `morello` board class extending `SITL_static` with
  `toolchain = 'custom'` and overriding `configure_toolchain()` /
  `configure_env()` was the cleanest integration point. The QURT board
  class provided the template for custom toolchain injection.
  **Generalizes: for waf-based projects, the board/variant class
  abstraction is the right place to inject CHERI toolchain settings.**
- **`-Wl,--wrap,malloc` breaks operator new (CRITICAL runtime bug).**
  ArduPilot's SITL build wraps malloc with `--wrap,malloc` for memory
  tracking. On CHERI purecap, `__wrap_malloc` was weak-undefined,
  causing `operator new` to branch to the next instruction (returning
  the allocation size instead of a pointer). This produced a CHERITAG
  fault on first heap allocation. Fix: remove `--wrap,malloc` from the
  morello board class LINKFLAGS. **Generalizes: linker symbol wrapping
  (`--wrap`) for allocator instrumentation must be verified or disabled
  under CHERI purecap — weak-undefined wrapped symbols silently corrupt
  return values.**
- **musl sysroot missing `asm/ioctls.h`.** ArduPilot's UART_utils.cpp
  includes `<asm/ioctls.h>` for serial ioctl constants. The CHERI musl
  sysroot does not ship kernel UAPI headers. Fix: guard with
  `__CHERI_PURE_CAPABILITY__` to use `<termios.h>` instead (same
  pattern as PX4's `asm-generic/termbits.h` fix).
- **CHERI detects real test UB invisible on conventional hardware.**
  Two test files had undefined behavior that CHERI's bounds enforcement
  would catch at runtime: (1) `test_expandingstring.cpp` passes a
  non-null-terminated char array to `%s`; (2) `test_prescaler.cpp`
  reads one past the end of a test_results array. These are real bugs
  latent on x86/ARM64, found by CHERI's stricter runtime model.
- **PX4 pattern transfer confirmed.** The PX4-Autopilot port's lessons
  transferred directly: musl header guards (`asm/ioctls.h`), C++ link
  libraries (`-lc++ -lc++abi -lunwind`), static build approach, and
  feature disabling via board config. The core anti-patterns differ
  (ArduPilot: AP01/AP02/AP03 in AP_Param; PX4: AP78 in CDev ioctl)
  but the porting methodology is identical.

### NASA cFS Bootes (97dbe0ed) lessons (flight software framework -- two-stage CMake superbuild, third aerospace port; FULL native WORKING port)

- **Result (native re-port)**: 34 files patched, **+599 / -578** vs
  upstream baseline `97dbe0ed2c73b6b2e8c19ac0c236a2b48a487993` (Bootes
  release). Build produces `core-cpu1` executable + `.so` shared library
  modules (all `EF_AARCH64_CHERI_PURECAP`). This is the **first WORKING
  native cFS purecap port** — the test suite RUNS on the Morello host with
  **2235/2235 tests passing and 0 CHERI faults** across three tiers:
  **T1** 155 module coverage tests (stub-linked, real module code), **T2**
  35 OSAL functional/unit tests (real mqueue/dlopen/threads/semaphores),
  **T3** a `core-cpu1` boot + the cfe_assert/cfe_testcase functional suite
  (2045 cfe assertions incl. SBSendRecv shipping a `CFE_SB_BufferD_t*`
  through the queue and the ES MemPool functional path). Difficulty **High**
  (the runtime bringup + AP05/AP12 architectural fixes are materially harder
  than the compile-only pass). **Supersedes the prior CROSS-COMPILE-ONLY
  port** (which built 41 purecap binaries but never ran them); the runtime
  work turned two previously-"open" risks (AP02, AP05) into resolved
  findings and surfaced two NEW anti-patterns (AP75, AP76).
- **Two-stage CMake superbuild is the defining build-system challenge.**
  cFS uses a top-level CMake that first builds host-side code-generation
  tools (elf2cfetbl, etc.) with the host compiler (`/usr/bin/cc`), then
  spawns a per-CPU sub-build using a toolchain file for the target
  architecture. The toolchain file (`toolchain-morello-purecap.cmake`)
  must set all six mandatory CHERI purecap flags (`--target`, `-march`,
  `-mabi`, `--sysroot`, `-rtlib`, `-fuse-ld`) plus CHERI-specific
  warning flags (`-Wcheri`, `-Wcheri-capability-misuse`,
  `-Wcheri-provenance`). The `CMAKE_CROSSCOMPILING TRUE` and
  `CMAKE_C_COMPILER_WORKS TRUE` settings prevent CMake from attempting
  to run cross-compiled test binaries during configuration. **Reusable
  pattern: CMake superbuilds that spawn per-target sub-builds need
  `CMAKE_CROSSCOMPILING TRUE` and `CMAKE_C_COMPILER_WORKS TRUE` in the
  toolchain file to prevent configure-time execution of cross-compiled
  binaries.** This is the same pattern as PX4's CMake build, but cFS
  makes the two-stage nature more explicit (host tools are built as
  CMake `IMPORTED` targets in the outer build).
- **AP01 (6 sites) -- three distinct sub-patterns.**
  1. **`unsigned long` for stack addresses** (`os-impl-tasks.c`):
     VxWorks OSAL task implementation stores stack base addresses as
     `unsigned long` (8 bytes). Since these are derived from pointers,
     the correct type is `cpuaddr` (which is `uintptr_t` = 16 bytes on
     CHERI purecap). Same pattern as FreeRTOS `portSTACK_TYPE` (AP13),
     but in a helper variable rather than a type alias.
  2. **Integer macro as pointer argument** (`coveragetest-no-*.c`, 3
     files): Unit test stubs pass `UT_INDEX_0` (an integer-typed macro)
     where the function signature expects `const OS_object_token_t
     *token`. On CHERI, this creates an untagged capability from an
     integer. Fix: replace with `NULL`, which is the correct null
     pointer constant. **Reusable pattern: when test stubs pass integer
     constants (0, 1, -1) to functions expecting pointer arguments, the
     fix is always `NULL` -- not a cast through `uintptr_t`.** The
     intent is "no valid token," which is exactly what `NULL` expresses.
  3. **Cast through `unsigned long` for function pointer** (`tbl_UT.c`):
     `(CFE_TBL_CallbackFuncPtr_t)((unsigned long)&func)` truncates the
     16-byte function pointer capability to 8 bytes. Fix: use
     `(CFE_TBL_CallbackFuncPtr_t)(void *)&func` -- the `(void *)`
     intermediate preserves the full capability. Same lesson as Lua's
     `lua_topointer` function pointer variant of AP01.
- **AP12 (3 sites) -- bitmask alignment destroys capability provenance.**
  Three memory pool alignment implementations used the pattern
  `(PoolStart + ALIGN - 1) & ~((cpuaddr)ALIGN - 1)` where `cpuaddr`
  is `uintptr_t` on CHERI. Bitwise AND on a capability-width value
  destroys the capability tag. Fix: `__builtin_align_up((void *)
  PoolStart, ALIGN)` preserves provenance by operating on the pointer
  directly. The most interesting site was `cfe_es_handlers.c`, which
  computed the alignment constant via `(cpuaddr)&((struct
  UT_AlignTest *)0)->Align` -- a null-pointer dereference cast that
  creates an invalid capability on CHERI. Replaced with `offsetof(
  struct UT_AlignTest, Align)`. **Reusable pattern: any alignment
  constant computed by casting a null pointer to a struct and taking
  the address of a member must be replaced with `offsetof` on CHERI.**
- **`container_of` provenance fix in CF app** (`cf_clist.h`). The
  `container_of` macro had `(char *)offsetof(type, member)` -- casting
  `size_t` (from `offsetof`) to `char *` creates a pointer-from-integer
  on CHERI. Since `offsetof` returns `size_t`, and subtracting `size_t`
  from `char *` is valid pointer arithmetic, the fix was simply removing
  the `(char *)` cast around the offset. **Lesson: `container_of` macros
  should subtract `offsetof` directly from the `(char *)` pointer, never
  cast the offset to a pointer type.** Complements the AP18 guidance for
  `container_of` under subobject bounds.
- **musl `backtrace()` guard** (`cfe_psp_exception.c`). The PSP
  exception handler used `<execinfo.h>` and `backtrace()`, which are
  glibc extensions not available in musl. Fix: `#ifdef __GLIBC__` guard
  with an `#else` branch that sets `context_size` to the base struct
  size (no backtrace entries). Same pattern as every other musl port
  needing execinfo -- see the musl libc Considerations table at the top
  of this chapter.
- **Table simplification for build-time dependency isolation.** The
  table files (`sch_lab_table.c`, `to_lab_sub.c`) included headers for
  all 17+ apps (cf, hs, md, fm, lc, cs, mm, sc, ds, hk, sbn). At
  table-build time, these app targets are not yet available in the CMake
  dependency graph, causing header-not-found errors. Fix: simplify
  tables to include only core cFE + lab app entries. Similarly,
  `install_custom.cmake` referenced `TARGET_PROPERTY` for apps not yet
  built, causing CMake configure errors. Fix: remove the unavailable
  target references. **Reusable lesson for CMake superbuilds: table/
  config files that reference headers from apps built in a later stage
  must be decoupled or deferred. Check the build-order dependency graph
  when configuring multi-stage builds.**
- **SBN submodule cmake_minimum_required bump.** The SBN app and its
  filter/protocol submodules specified `cmake_minimum_required(VERSION
  2.6.4)`. CMake 3.x+ (required by the cFS top-level) warns about
  deprecated policies from the 2.6 era, cluttering the build output.
  Fix: bump to `VERSION 3.5`. This is a mechanical fix with no
  behavioral change -- the cmake_minimum_required only sets the policy
  baseline.
- **Pre-existing bugs found by stricter CHERI/Clang compilation.**
  - `cf_utils_tests.c`: `CF_WriteHistoryQueueDataToFile` was called
    with `CF_QueueIdx_HIST` (wrong enum type) instead of
    `CF_Direction_RX` (correct `CF_Direction_t`). Pre-existing type
    mismatch bug exposed by stricter type checking.
  - `cs_table_processing.c`: Extra parentheses in
    `if ((Result == CFE_TBL_INFO_UPDATED))` -- Clang warns about
    redundant parentheses around equality comparisons.
  - `todimpl.h`: Include guard `OVERRIDE_TOOIMPL_H` should be
    `OVERRIDE_TODIMPL_H`. Pre-existing typo.
  These are not CHERI anti-patterns but confirm that porting to CHERI
  with `-Wall -Wextra` reveals latent code quality issues.
- **The "0 tests ran" trap (native runtime bringup).** cFS registers its
  ctest tests in the **Stage-2 arch build directory**
  (`.../morello-purecap/default_cpu1`), NOT the Stage-1 host/mission build
  dir — `enable_testing()` lives in the arch sub-build (`cfe/CMakeLists.txt`).
  A runner pointed at the top-level build dir (`cd build-morello-purecap &&
  ctest`) silently finds **zero tests** and reports a vacuous green. **The
  correct runner is `ctest --test-dir
  build-morello-purecap/morello-purecap/default_cpu1`.** **Reusable lesson
  for two-stage CMake superbuilds: `enable_testing()` fires in the sub-build,
  so the test-dir is one level down; always assert a nonzero executed-test
  count per tier — a 0-fault gate over 0 tests proves nothing.**
- **AP05 (POSIX mqueue IPC) — RESOLVED via an in-process ring buffer.**
  cFS tasks are **threads in one process**, so the OSAL POSIX-mqueue queue
  backend (`os-impl-queues.c`) was replaced with a thread-safe **in-process
  ring buffer (pthread mutex + one condvar)**. A kernel mqueue strips
  capability tags (AP05), so the raw `CFE_SB_BufferD_t*` capability that SB
  sends (`OS_QueuePut(&BufDscPtr, sizeof(BufDscPtr))`, max_size=16) would
  read back untagged. The ring buffer keeps the bytes in-process:
  capability-aligned slots copied with tag-preserving `memcpy`, exact OSAL
  semantics preserved (FULL/EMPTY/TIMEOUT/PEND/CHECK). This also removes the
  `/dev/mqueue` kernel dependency at test time. **Test-proof lesson: the
  OSAL queue-test only sends a `uint32`, so it passes *vacuously* even with
  a broken backend — the real proof is an integration test that ships a
  pointer through the queue (T3 SBSendRecv: SB Transmit/Receive/Zero-Copy/
  Broadcast all pass, a `CFE_SB_BufferD_t*` survives put→get, 0 CHERI
  faults). A green queue-test alone does NOT prove AP05 fixed.**
- **AP12/AP36/AP37 (mempool alignment) — fix the REAL pool, not the UT
  stubs.** The prior cross-compile port touched only the unit-test alignment
  stubs; the actual `cfe_es_generic_pool.c` allocator still floored
  alignment at 4. Under purecap the payload must be 16-aligned: the fix is a
  `sizeof(void*)` floor in the allocator layer (`CFE_ES_PoolCreateEx_
  WithAlignment` / the `cfe_es_mempool.c` clamp) plus
  `DEFAULT_CFE_PLATFORM_ES_MEMPOOL_ALIGN_SIZE_MIN → 16`. **A missed carve
  faults BUS_ADRALN — which is NOT a CHERI `si_code`**, so a
  `strace | grep si_code=0x[a-d]` gate is blind to it; it needs a
  *functional* test to detect (T1 `coverage-es-ALL` exercises the real
  GenPool carve; T3 runs the full ES MemPool functional suite end-to-end).
  A related sub-pattern: on CHERI the inline UT `struct MPOOL_REC` grows to
  24 B (a `cpuaddr` member is 16 B) and overran a 16-B `MPOOL_ALIGN` header
  slot — bumped to 32 with a portable `sizeof(MPOOL_REC) <= MPOOL_ALIGN`
  compile-time guard.
- **AP14 (purecap thread-stack scaling) applied in OSAL.**
  `OS_Posix_InternalTaskCreate_Impl` (`os-impl-tasks.c`) scaled thread
  stacks **2x + a 64 KB floor** under purecap. A 4 KB count-sem worker stack
  overran its CSP bounds inside musl `printf_core` (CHERIBNDERR 0xc); the
  same scaling ALSO fixed the T2 timer/sem-family teardown SIGSEGVs — see
  the native-oracle note below.
- **NEW AP75 — CRC/checksum over your own sealed .text segment
  (CHERISEAL 0xb).** The T3 boot crashed in `CFE_ES_CalculateCRC`
  (`cfe_es_task.c:405`) computing a checksum over the CFE core image.
  `CFE_PSP_GetCFETextSegmentInfo` (`cfe_psp_memory.c`) handed it
  `(cpuaddr)&_init` — a **sealed code-sentry** capability — which the CRC
  loop read as data. Fix: derive a LOAD-permitted DATA capability over
  `[_init,_fini)` from PCC, with a tag-check fallback to the existing
  PSP-unavailable path. See AP75 in the runtime chapter.
- **NEW AP76 — caller/test backing storage sized for 8-byte pointers
  (CHERIBNDERR 0xc).** The cfe_testcase `CFE_TBL_GetAddresses` test's
  backing array was 8 bytes/element; `GetAddresses` writes a 16-byte table
  ADDRESS (`void*`) capability into it, overrunning the element. Fix: type
  the storage `void*[]`. It is an AP04-class storage-type bug on the CALLER
  side — the cFE API is correct. See AP76.
- **Native-oracle triage of the T2 teardown SIGSEGVs.** The T2
  timer/sem-family teardown crashes initially looked like a separate
  pre-existing OSAL-on-musl bug (SI_KERNEL at process exit, non-CHERI). They
  turned out to be the **same AP14 stack-size issue** — confirmed by the
  scaling fix clearing them alongside the count-sem CHERIBNDERR (T2 went
  35/35, 0 crashes). **Lesson: a non-CHERI-looking teardown SEGV in a
  concurrency-heavy suite can still be a purecap stack-size problem;
  confirm by correlation (does the stack fix clear it?) before writing it
  off as pre-existing.**
- **AP02 (union type-punning in `OS_VoidPtrValueWrapper_t`) — CLOSED /
  benign.** The native run heavily exercised it: an integer id is couriered
  through a never-dereferenced `void*` pthread arg; the low 64 bits
  round-trip fine, so it will NOT fault. The EDS `edslib_database_types.h`
  unions are not compiled into the default native build. **Do not spend fix
  effort here** — contrast with the prior port's "would surface as CHERITAG"
  worry, which the runtime disproved.
- **Comparison with PX4 and ArduPilot (aerospace port trio).**
  - **PX4**: AP78 (CDev ioctl ABI), AP51 (poll EFAULT), AP79 (musl thread naming), custom board
    class. CMake with custom `*.px4board` config.
  - **ArduPilot**: AP01/AP02/AP03 in AP_Param pointer arithmetic. waf
    build system with custom morello board class.
  - **cFS**: compile-time AP01 (ptr-int casts in OSAL/cFE stubs) + AP12
    (bitmask alignment); **runtime** AP05 (mqueue→in-process ring buffer),
    AP12/36/37 (real mempool alignment), AP14 (thread-stack scaling), and
    two NEW patterns AP75/AP76. CMake superbuild with toolchain file.
  All three share: musl compatibility fixes (`backtrace`, `execinfo`),
  dynamic linking for module loading. cFS was the cleanest of the three at
  **compile-time** because its core framework (`cpuaddr = uintptr_t`) was
  already partially CHERI-aware — but the native re-port shows that a clean
  compile is NOT a clean run: the RUNTIME surfaced an IPC redesign
  (AP05), a real-allocator alignment fix (AP12/36/37), stack scaling
  (AP14), and two new anti-patterns (AP75/AP76). **Lesson: flight software
  frameworks that already typedef a pointer-width integer (cFS `cpuaddr`,
  PX4 `uintptr_t` in CDev) need fewer *compile-time* changes than those
  using raw `unsigned long` — but only running the suite exercises the
  kernel-IPC, allocator, and thread-stack paths where the real purecap work
  lives.**
- **No external dependencies.** cFS depends only on POSIX APIs
  (pthreads, mqueue) provided by the musl sysroot. The one host-tool
  dependency is a pinned CMake — `pip3 install 'cmake>=3.19,<4'` in
  `build.sh` (the base image's 3.18.4 is too old for cFS's
  `get_target_property(... SOURCES)` on an INTERFACE library; CMake 4
  drops the older `cmake_minimum_required` cFS still declares). No `|| true`
  — a failed install fails the build rather than silently using the too-old
  cmake. No purecap libraries need to be built from source.
- **Reusable lessons:**
  1. CMake superbuilds with host-side tool generation need a toolchain
     file that sets `CMAKE_CROSSCOMPILING TRUE` and
     `CMAKE_C_COMPILER_WORKS TRUE`. Without these, CMake tries to run
     cross-compiled binaries during configuration, which fails on the
     host.
  2. Test stubs that pass integer constants (0, 1) to pointer-typed
     parameters should use `NULL`, not `(void *)(uintptr_t)0`. The
     intent is a null pointer, and `NULL` is the clearest expression of
     that intent on any platform.
  3. Alignment constants computed via null-pointer-to-struct casts
     (`(cpuaddr)&((struct T *)0)->member`) must be replaced with
     `offsetof(struct T, member)` on CHERI. The null pointer cast
     creates an invalid capability.
  4. `container_of` macros should subtract `offsetof` (a `size_t`)
     directly from a `(char *)` pointer -- never cast the offset value
     to a pointer type.
  5. Flight software frameworks with an existing pointer-width integer
     typedef (`cpuaddr`, `StackType_t`) are easier to port than those
     using raw `unsigned long` -- the typedef concentrates changes to
     one definition site plus its callers.

### Ruby 3.5-dev lessons (first language-runtime port introducing AP53 — partial)

- **Result**: 30 source files patched, +1,631 / -185 (~3,063-line
  cherilinux.patch) vs upstream baseline `ce7f3ed8`. **`./miniruby`
  builds clean and is verified `EF_AARCH64_CHERI_PURECAP`**; all
  bootstrap smokes (`puts 1+1`, ERB.new, FileUtils, String#scan,
  String#[]= mutation) pass with 0 CHERI faults under strace.
  **Full `./ruby` blocked at `enc.mk` generation** — the structural
  GC page-derivation refactor (AP53) is implemented across ~15 GC
  entry points but the ERB-driven bootstrap still surfaces deeper
  faults. Difficulty **Very High** (~2M LOC, 1628 `(VALUE)` casts,
  132 tag-bit ops). **Partial port.**
- **First publicly-known purecap-working `miniruby`.** Upstream
  CheriBSD ports marks `lang/ruby33` `BROKEN_purecap_failed=1` —
  purecap Ruby officially unsupported. arXiv 2603.05645
  "Pitfalls in VM Implementation on CHERI: Lessons from Porting
  CRuby" is the only prior art and ships no patch.
- **NEW anti-pattern AP53 — centralized page-derivation helper for
  conservatively-scanned heap pages.** The load-bearing structural
  insight. After ~30 build-fixer dispatches across sessions 2–4
  chased individual CHERIBNDERR faults at `MARKED_IN_BITMAP`,
  `GET_HEAP_PAGE`, `GET_PAGE_BODY`, `is_pointer_to_heap`, etc., each
  successive local fix opened a new fault at a different GC entry
  point. Session 5 introduced
  `cheri_obj_to_page(objspace, obj)` and
  `cheri_rederive_obj(objspace, obj)` in `gc/default/default.c`,
  re-deriving any obj's capability against its heap page's
  wide-bounds capability sourced from `objspace->heap_pages.sorted[]`.
  Then routed *every* GC entry point through the helper:
  `gc_mark`, `gc_mark_and_pin`, `gc_mark_set`, `gc_mark_children`,
  `gc_pin`, `gc_sweep_plane`, `gc_sweep_compact`, `gc_move`,
  `invalidate_moved_page`, `rb_gc_impl_mark_maybe`,
  `rb_gc_impl_make_zombie`, `rb_gc_writebarrier*`,
  `define_finalizer`, `undefine_finalizer`,
  `verify_internal_consistency_i`, `gc_verify_heap_page`. **General
  rule:** for any conservatively-scanned GC, don't derive page
  bounds from the obj; derive obj from the page. See AP53 in
  `anti-patterns-runtime.md`.
- **AP15 deep instance — `VALUE` via `unsigned __intcap`.** Ruby's
  decision tree was: (1) `unsigned __intcap` + macro-layer
  rewrite of tag macros via `__builtin_cheri_address_get/set`,
  `USE_FLONUM=0`, no ABI break **[CHOSEN]**; (2) struct/union
  `VALUE` — ABI break, every C extension rebuilds; (3) box
  Fixnum/Symbol as heap objects (TruffleRuby precedent), perf
  regression. Implementation: ~15 macros in `special_consts.h` +
  `arithmetic/long.h` rewritten to flow through the address layer;
  the 1628 `(VALUE)` call sites inherit the corrected semantics
  through the macro layer **without per-site change**. **The
  load-bearing tactical lesson:** change tag-encoding semantics at
  the macro layer, not at call sites. (Commit `fd3151b`.)
- **AP32 reinforced — `bits_t` and `BULK_LEAD_WORD_T`.** Two
  distinct sites where the pristine code uses `uintptr_t` as a
  *storage width* for non-capability data: the GC heap-page bitmap
  (`mark_bits`, `pinned_bits`, etc. in `gc/default/default.c`) and
  the UTF-8 bulk-lead-byte scan (`count_utf8_lead_bytes_with_word`,
  `enc_strlen` UTF-8 fast path, `str_utf8_nth` in `string.c`). Both
  fault under purecap because 16-byte capability loads land on
  byte storage that doesn't contain capabilities. Fix: typedef
  `uint64_t` under `__CHERI_PURE_CAPABILITY__`. See AP32 in
  `anti-patterns-compile.md`.
- **String heap.ptr bounds narrowing (`STR_HEAP_PTR_BOUNDS_SET`).**
  Every `RSTRING(str)->as.heap.ptr = ...` site that follows an
  `ALLOC_N` / `ZALLOC_N` / `SIZED_REALLOC_N` /
  `rb_xmalloc_mul_add_mul` wrapped in a CHERI-only
  `__builtin_cheri_bounds_set` macro: `RESIZE_CAPA_TERM`,
  `str_enc_new`, `str_make_independent_expand`, `rb_str_buf_new`,
  `rb_str_resize`, `str_duplicate`, `rb_str_dup`,
  `obj_as_string_result`, `rb_str_times`. Without bounds narrowing,
  `String#scan` over the large `enc/Makefile.in` ERB template
  reads past the heap buffer with valid-but-too-wide capability
  bounds. (Commits `d0d963d`, `6e01086`.)
- **Worker-thread `machine.stack_start` bounds widening.** Ruby's
  M:N thread implementation captures `machine.stack_start` at the
  top of the worker entry; the captured capability inherits the
  local variable's narrow bounds, but the conservative GC stack
  scan needs to walk the entire stack range. Fix: derive
  `machine.stack_start` from the worker's machine-stack allocation
  capability via `__builtin_cheri_bounds_set`. (Commit `c507fe2`.)
- **Heap pages via `posix_memalign`.**
  `posix_memalign(HEAP_PAGE_ALIGN, HEAP_PAGE_SIZE)` returns a
  capability bounded to exactly `HEAP_PAGE_SIZE` — the wide-bounds
  capability AP53 depends on. The conventional `mmap` + manual-align
  trick is wrong here: it returns a capability bounded to the mmap
  region, narrowed to "page-aligned" later by masking off slack.
  (Commit `d275288`.)
- **AP33 instance — `shape_id` promoted to dedicated `RBasic`
  field.** `RBasic.flags` packs `T_TYPE` in the low byte plus
  `FL_FREEZE/FL_SHAREABLE/FL_USER0..19/FL_EXIVAR` bitops. Under
  purecap the bitops on a `VALUE`-typed flags field fan out into
  capability-arithmetic warnings everywhere. Fix: promote
  `shape_id` to a dedicated `uint32_t` field on `RBasic` under
  `__CHERI_PURE_CAPABILITY__`. Companion adjustments in
  `internal/class.h`, `method.h`, `internal/fl_type.h`. (Commit
  `c778f65`.)
- **YJIT/ZJIT mandatory disable.** `rustc --print target-list`
  confirms no Morello target triple. Configure:
  `--disable-yjit --disable-zjit --disable-rjit --disable-jit-support`.
  Same posture for any future Rust-binding subsystem on Morello.
- **All native extensions disabled.** No purecap builds of OpenSSL,
  zlib, libffi, libyaml, gmp, or readline in `/morello/musl/`. Use
  `--disable-shared --with-static-linked-ext --with-out-ext='openssl,psych,zlib,readline,fiddle,bigdecimal,-test-/*' --without-gmp`.
- **Coroutine ucontext fallback** — `--with-coroutine=ucontext`.
  Ruby's `coroutine/arm64/Context.S` uses `stp/ldp x19-x30`, not
  capability-aware (would need `c19-c30`). Same path PHP fibers
  took.
- **Docker dependency: ruby >= 3.1 host (baseruby).** `configure.ac`
  requires `BASERUBY >= 3.1.0` for `tool/*.rb` source generators
  (encoding tables, `id.h`, `mini_builtin.c`). Debian bullseye
  ships only Ruby 2.7. **Workaround**: `ruby-prepare.sh` builds
  Ruby 3.1.7 from source into `/opt/baseruby/` using apt's 2.7 +
  system gcc as bootstrap (~5 min one-time). Configure consumes
  `--with-baseruby=/opt/baseruby/bin/ruby`. **Long-term Docker
  fix**: add `ruby >= 3.1` to `Dockerfile.claude-code`. Same
  reusable pattern as PHP's `re2c` source-build and CPython's
  self-hosted host Python.
- **GC tuning unblocks bootstrap.** Bootstrap stage 2 (`enc.mk`)
  runs miniruby with allocation-heavy ERB. The build script
  exports `RUBY_GC_HEAP_INIT_BYTES=64MB`, `GROWTH_FACTOR=2.0`,
  large malloc/oldmalloc limits — delays the first major
  collection past `enc.mk` so unfixed GC entry points are exercised
  less. This is **unblocking infrastructure, not a fix.**
- **Reusable lessons for any language runtime:**
  1. Change fundamental-type semantics at the **macro layer**
     (AP15). 1628 call sites is too many to patch individually.
  2. For conservatively-scanned GCs, page bounds are an
     **architectural decision**, not a per-site fix (AP53).
     Centralize early.
  3. Distinguish *storage width* (always `uint64_t`) from
     *capability-carrying* uses of `uintptr_t` (AP32). Audit all
     uintptr_t-as-storage sites at typedef time.
  4. The build's bootstrap interpreter (`miniruby` here) is a
     separate landing target. Get it working before chasing the
     full binary — isolates VM-core fixes from build-system fixes.
  5. Defer JIT / Rust subsystems behind `--disable-*` until Rust
     gains a Morello target.

### Ruby 3.4.9 lessons (first COMPLETE CRuby port — full interpreter + full compacting GC)

- **Result**: 54 source files patched, **+1,165 / -148** vs upstream
  baseline `76cca827ab52ab1d346a728f068d5b8da3e2952b` (v3.4.9). The
  **full `ruby` interpreter** builds purecap-clean (0 correctness-class
  CHERI warnings; the 91 `-Wcheri-inefficient` notes are unavoidable
  tag-preserving `memcpy` in `memory.h`, NOT suppressed) and is verified
  `EF_AARCH64_CHERI_PURECAP`. `make test-all` runs **920/920 files,
  25631/25868 tests, 6.47M assertions, 0 CHERI faults**, including the
  **compacting/moving GC** (`GC.compact` /
  `GC.verify_compaction_references`). This completes what the 3.5-dev
  port left partial (blocked at `enc.mk`) — the full ERB-driven
  bootstrap now succeeds. Difficulty **Very High**. **First complete,
  publicly-known purecap CRuby including a working moving GC.**
- **The load-bearing lesson — slot-bounds discipline supersedes the
  page-wide AP53 discipline (NEW AP61).** The 3.5-dev AP53 fix got the
  GC to *run* by re-deriving every object against its heap page's full
  capability — but that made every object cap in normal VM use
  **page-wide** (`HEAP_PAGE_SIZE` bounds). On CHERI that silently
  discards per-object spatial safety heap-wide: a wrong-size/offset
  store no longer traps, it corrupts a *neighbor* slot. This masked the
  `test_ast` fstring UAF as silent corruption instead of a clean trap.
  The rework mints **slot-bounded** object caps at the single allocation
  choke point (`ractor_cache_allocate_slot`,
  `__builtin_cheri_bounds_set(obj, slot_size)`), redefines
  `GET_PAGE_BODY` to source page scope transiently from the
  address-indexed page directory (CHERI monotonicity forbids widening a
  slot cap), and confines page-wide derivation to GC-internal code. This
  restores heap-wide spatial safety AND is the foundation for correct
  moving-GC forwarding. (Commit `76612678`; user-approved architectural
  re-plan. See AP61.)
- **PCuABI reservations are immutable — heap pages must be untrimmed
  mmap reservations (NEW AP62).** On Morello/PCuABI, `mprotect`/`munmap`
  need a capability spanning the WHOLE original mmap reservation, which
  is immutable. A `posix_memalign` page (the 3.5-dev choice, AP53/AP36)
  is a malloc-arena sub-allocation and can NEVER be `mprotect`'d
  (EINVAL) — which breaks the compacting-GC read barrier. The
  over-allocate-then-`munmap`-slack alignment trick leaves a trimmed
  sub-range that later faults ERESERVATION. Fix: `mmap` the page and DO
  NOT trim; keep the full-reservation cap+size on `struct heap_page` for
  `munmap`, hand out a page-length `__builtin_cheri_bounds_set` sub-cap
  as `page->body`. This **corrects the 3.5-dev "use posix_memalign"
  advice** for any GC that mprotects its pages. (Commit `3048aee8`. See
  AP62.)
- **Byte-precise CHERI malloc exposes conservative-scan over-reads (NEW
  AP63).** `rb_alloc_tmp_buffer_with_count(store, size, cnt)` xmalloc'd
  exactly `size` bytes, but the GC conservatively scans it as `cnt`
  `VALUE`s where `cnt = ceil(size/sizeof(VALUE))` — up to 15 bytes past
  `size`. Non-CHERI malloc rounding hides it; purecap malloc is
  byte-precise (`malloc(20)` → length 20), so the trailing scan overruns
  the buffer cap → CHERIBNDERR when GC marks a live tmpbuf mid-bignum
  multiply (`TestInteger#test_pow`). Fix: allocate
  `max(size, cnt*sizeof(VALUE))`. (Commit `fd15492a`. See AP63.)
- **A moving/compacting GC "just worked" once AP61 + AP62 were in place
  (NEW AP64) — no compaction-specific CHERI code.** A moving GC requires
  every reference to a relocated object to become a slot-bounded, tagged
  cap at the new address. That falls out of the design: `gc_move`
  re-derives dest to the dest `slot_size` before storing the forwarding
  pointer; `rb_gc_impl_location` returns that stored slot-bounded cap (a
  cap store/load preserves tag+bounds); the `mprotect` read barrier
  works because AP62 pages are reservations; and the SEGV
  `read_barrier_handler` resolves the faulting page from `si_addr` via
  the address directory, so it never depends on the fault cap's
  tag/bounds. Enabling compaction needed only
  `GC_COMPACTION_SUPPORTED = GC_CAN_COMPILE_COMPACTION &&
  HEAP_PAGE_ALLOC_USE_MMAP`, which AP62 already flipped true. (See AP64.)
- **`VALUE` = `unsigned __intcap` at the macro layer (AP15/AP01/AP50),
  same strategy as 3.5-dev.** 1600+ cast sites inherit corrected
  semantics through the macro layer without per-site change. A
  clean-build (`make clean`) `-Wcheri-provenance`/`-Wcheri-capability-misuse`
  sweep surfaced 46 additional sites the incremental build never
  recompiled — always run a full clean-build warning sweep before
  declaring a large runtime purecap-clean.
- **`USE_FLONUM=0`** (flonum uses incompatible pointer tag bits), **JIT
  disabled** (no Morello Rust target), **all native extensions
  disabled** (no purecap OpenSSL/zlib/libffi/libyaml/gmp/readline in the
  sysroot), **coroutine = pthread** (arm64 coroutine asm uses
  x-registers, AP10), **baseruby 3.1.7 source-built** as a host tool.
- **Environment fixes reused from other ports:** poll/ppoll EFAULT
  capability-validated retry under concurrent-signal syscall restart
  (AP51, also seen in PX4/PostgreSQL), `j`/`J` pack directive uses the
  8-byte address width not `sizeof(uintptr_t)==16` (AP01), fstring-table
  hash consistency to close a sweep-time UAF (AP31), `#undef
  HAVE_MALLOC_USABLE_SIZE` (AP56).
- **The CHERI port was sound; the *committed test harness* was not —
  and a scratch-tree pass hid it (re-validation, 2026-08-01).** A later
  `docker build` re-validation of the already-committed recipe on the
  lean `cheri-linux` base reproduced the build exactly (miniruby + full
  `ruby`, both `EF_AARCH64_CHERI_PURECAP`) but revealed the committed
  `projects/ruby/test.sh` did not actually run the suite **inside the
  shipped image** — the recorded pass count had only ever been produced
  in the scratch tree. Three harness defects, all yielding a vacuously
  green run (0 CHERI faults over ~0 tests), fixed with **no** scope
  reduction / no excludes / no touched assertions:
  1. `RUBYLIB` omitted the **build root** (where `rbconfig.rb` lives, not
     `lib/`) → rubygems' transitive `require 'rbconfig'` LoadError at
     startup → 0/25868 tests ran. Fix: put the build root first on the
     load path via a CWD-independent `find_build_root()` (dir holding
     `ruby`+`miniruby`+`rbconfig.rb`) so it resolves in the scratch tree
     AND at `/src/ruby` in the image.
  2. `RUBYLIB` omitted `$EXTOUT/.ext/common` — **the direct consequence
     of the AP54-driven `--with-static-linked-ext` choice.** Static
     linking splits `monitor` into `monitor.so` + `.ext/common/monitor.rb`
     (`MonitorMixin`); the first test to pull in `logger` died with
     `uninitialized constant MonitorMixin` and crashed the `-j` worker.
     Choosing static extensions to dodge AP54 (dlopen/TLS faults) moves
     the runner's required load path — always mirror the build's own
     `RUNRUBY -I$(EXTOUT)/common`.
  3. Subprocess-spawning tests resolve `EnvUtil.rubybin` to `RbConfig.ruby`
     = the *install* path `/usr/local/bin/ruby` (nonexistent in the tree
     or image) → `Errno::ENOENT` aborted a worker. Fix: `RUBY=<build>/ruby`
     on the runner invocations so the built interpreter is used; this also
     degrades disabled-extension `-test-/*` requires to **counted**
     ProxyErrors instead of aborts.
  Two meta-lessons: `make btest` was a **no-op** in this cross-style build
  (`CROSS_COMPILING=yes`, `TEST_RUNNABLE=no`) — real bootstrap coverage
  needs a direct `bootstraptest/runner.rb` invocation on the purecap
  `./ruby`; and a **vacuous "tests passed" (0 tests actually ran) must be
  caught by asserting a nonzero test count before trusting a 0-fault
  strace gate**. In-image confirmation (`docker run --rm cheri-validate-ruby
  bash /tmp/test.sh`, build root `/src/ruby`): build reproduces, btest
  `PASS all 2019`, GC/compaction 0 faults, test-all ran **[920/920]** to
  completion — **26573/26823 passing, 0 worker crashes, 0 CHERI faults**.
  This is a build/test-harness lesson — **no new capability anti-pattern**
  (no new runtime fault; the CHERI port itself was already sound).
- **Reusable lessons for any managed-runtime GC on CHERI:**
  1. Object capabilities handed to the mutator must be **slot-bounded**,
     never page-wide — page-wide caps silently defeat the entire point
     of CHERI and hide corruption. Source page scope transiently from a
     directory (AP61).
  2. On PCuABI, anything you will `mprotect`/`munmap` must be its own
     untrimmed mmap **reservation** — `posix_memalign` and trimmed
     sub-ranges cannot be protected/freed (AP62).
  3. A moving/compacting GC is *correct by construction* once (1) and (2)
     hold and forwarding pointers are re-derived to the destination slot
     bounds; resolve read-barrier faults via the address directory, not
     the faulting capability (AP64).
  4. A byte-precise allocator turns "harmless" conservative-scan
     over-reads into hard faults — size allocations for the scan range,
     not just the payload (AP63).

### MicroPython lessons (tagged-pointer interpreter, REPR_A — full suite green; supersedes an earlier partly-wrong entry)

> **This entry replaces an earlier MicroPython write-up that described a
> REPR_D/DDC design, claimed "no AP53-style work needed", and reported
> 878/932 with `cheri_warnings: 0` and `faults: 0`. That port was
> substantially broken and those metrics were false — the build actually
> emitted 98 `-Wcheri-provenance` warnings, every `gc.collect()` faulted
> CHERIBNDERR, and the `uctypes` tests died of CHERITAG. The fault gate
> had straced only `print(1+1)`. The corrected record is below.**

- **Result**: 19 files changed, **+511 / -34** vs upstream baseline
  `af38ee165f23040e4a78a19f8d8391d89d94fc4c` (v1.29.0-preview).
  **934 tests performed, 934 PASS, 0 FAIL, 179 SKIP, 0 CHERI faults,
  0 SIGBUS, 0 core dumps**, confirmed over three consecutive full runs
  (each = untraced correctness pass + whole-suite traced fault gate).
  Build: 0 errors, **98 `-Wcheri-provenance` warnings (inherent — see
  below)**, `EF_AARCH64_CHERI_PURECAP` verified. Difficulty **High**.
  Test-loop convergence: 55 failing -> 18 -> 1 -> **0**.
- **REPR_A is the correct representation, and REPR_D is not available on
  this platform.** MicroPython has four value representations. REPR_A
  (the default) is `typedef void *mp_obj_t` — every value *is* a
  capability, tags are preserved end to end for free, and the conservative
  GC's scanning works on real capabilities. REPR_D (nanboxing into a
  `uint64_t`) requires reconstructing a capability from a 64-bit payload,
  which needs an authority capability: **musl purecap Linux has a NULL
  DDC**, so there is none — and using DDC would be AP15 even if it worked.
  REPR_D's `mp_rom_obj_t` union also expands to 32 bytes on CHERI,
  breaking ROM map iteration. The patch keeps a REPR_D DDC-derivation path
  in `py/obj.h` for platforms that have a valid DDC, but it is **not
  compiled here and therefore unverified** — anyone enabling REPR_D must
  replace it with a bounded authority (the `py/cheriprov.c` registry
  shape, or a heap-derived capability).
- **The load-bearing fact of the whole port: `mp_int_t` is `intptr_t` is
  `__intcap` — 16 bytes of storage, 64 bits of value (NEW AP68).**
  Choosing REPR_A moves the difficulty from the object representation to
  the *integer* type. MicroPython assumes storage width == value width, so
  every `sizeof(mp_int_t) * 8` yields **128 where it means 64**, with **no
  diagnostic at all**: `1 << 66` == `4`, `1 >> 64` == `1`,
  `int(2.0**66)` == `-1`, `int(1e25)` == `-1`,
  `(10).to_bytes(8,"little")` raises `OverflowError`, and `struct` /
  `uctypes` take the wrong encoder branch. Fixed by a new **value-width**
  macro `MP_INT_BITS` (64 under purecap-INTPTR, the original
  `sizeof(...)*CHAR_BIT` elsewhere) routed through 8 sites in 6 files —
  ~25 tests. `MP_BYTES_PER_OBJ_WORD` was deliberately **not** changed. The
  earlier port's AP55 fix (`MP_OBJ_WORD_MSBIT_HIGH` pinned to bit 63) was
  correct but was only the tip of this; `sys.maxsize` is unchanged at
  9223372036854775807 either way.
- **The one-flag "root fix" is a trap, and it was MEASURED.**
  `MP_INT_TYPE=MP_INT_TYPE_INT64` is upstream-supported, needs no source
  edit, and would erase all 98 provenance warnings. It gives **208
  `-Wcheri-capability-misuse`** warnings instead (a worse class, all
  encode-direction, a fan-out of three header macros) and **567 passed /
  341 failed**, with `SIGBUS BUS_ADRALN` on `print(2.5)`: collapsing the
  object word to 8 bytes while `mp_obj_t` stays a 16-byte capability
  mis-sizes GC block size, GC scan stride and object slot arrays. The
  obvious mitigation (untagged `address_set` encoders) **does not
  compile** — `MP_ROM_QSTR`/`MP_ROM_INT` alias them across ~1600 static
  initialisers where `address_set` is not a constant expression, for any
  base, so DDC does not rescue it. **In a tagged-pointer interpreter on
  CHERI, the fundamental integer type must stay capability-typed.** The 98
  `-Wcheri-provenance` warnings are therefore **inherent to REPR_A on
  CHERI, not sloppiness** — say so loudly in the port's docs so a future
  reader does not "fix" them by retypedefing `mp_int_t`.
- **The conservative GC DID need work — the earlier claim that it "works
  unmodified" was wrong (NEW AP69).**
  `gc_helper_collect_regs_and_stack()` derived its scan capability from
  `&regs`, a `jmp_buf` local of length `0x1b0`, then walked kilobytes of C
  stack: **every `gc.collect()` faulted CHERIBNDERR** at a `0xffff…`
  address. `MP_STATE_THREAD(stack_top)` was no help — though declared
  `char *`, clang narrows it to **length 4** because `py/cstack.c`
  initialises it from `&stack_dummy`, a `volatile int`. Bounds are
  monotonic, so neither can be widened. The only authority that
  legitimately spans the stack is **CSP**,
  `__builtin_cheri_stack_get()` (`0x8010000` main thread, `0x20000` per
  pthread): re-address it with `__builtin_cheri_address_set`, compute the
  length from `ptraddr_t` differences (avoiding AP50), round inward to
  16-byte alignment, clamp to CSP's own base/top. **DDC was explicitly
  rejected** (AP15). Valid inside the `MP_THREAD_GC_SIGNAL` handler
  *because* no `sigaltstack`/`SA_ONSTACK` exists anywhere in the tree —
  checked, not assumed. Verified the GC still *reclaims* (50 x 2000
  allocate/drop cycles return `mem_alloc()` to baseline), not merely
  survives. Fixed 12 tests.
- **`uctypes` and `struct` launder pointers through Python integers by
  design (AP01 out, AP02 back) — fixed with a provenance registry, never
  DDC.** `uctypes.addressof()` publishes a bare integer address and
  `uctypes.struct()`, `bytearray_at()`, `bytes_at()`, PTR-field access and
  `struct`'s `'S'` typecode cast one back; each produced a tag=0
  capability that faulted **CHERITAG (0xa)** on first use. New
  `py/cheriprov.{c,h}` implements AP15's endorsed fix — a 64-entry
  newest-first table where producers `mp_cheri_prov_register(cap, len)`
  and consumers `mp_cheri_prov_lookup(addr)` re-derive with
  `__builtin_cheri_address_set`, inheriting exactly the source object's
  bounds and permissions. An unregistered address deliberately yields a
  correctly-addressed **untagged** capability, so synthetic addresses
  (`bytearray_at(1 << i, 8)`) still construct and print and fault only if
  actually dereferenced — matching non-CHERI behaviour. The table is
  intentionally **not a GC root**: handing out a bare integer never kept a
  buffer alive either. It had to be lifted out of `extmod/moductypes.c`
  into `py/` as a **linkage requirement** — it sat under
  `#if MICROPY_PY_UCTYPES`, so `py/binary.c` could not call it. Fixed 16
  tests. PTR-field reads deliberately load the 8-byte `ptraddr_t` half
  rather than a 16-byte capability: a capability load additionally demands
  16-byte alignment that a uctypes-described buffer does not guarantee
  (SIGBUS risk), and on Morello the address is the low 64 bits either way.
- **CHERI found an upstream concurrency bug (NEW AP70).**
  `ports/unix/mpthreadport.c` reserved the stack-overflow margin *after*
  `pthread_create()`, but that variable aliases the struct the new thread
  reads to set its own `stack_limit`. With the GIL disabled the child
  could win the race and adopt a limit **larger than its real stack**, so
  the soft check could never fire. On purecap the thread's CSP is bounded
  to exactly its stack mapping, so the overrun traps **CHERIBNDERR** —
  every `si_addr` ended in `f80`, 128 bytes below a page boundary. Proven
  by a 20/20 correlation experiment, not by inspection. **This is an
  upstream MicroPython bug, not CHERI-introduced**; CHERI is the detector.
  It is also **intermittent** and invisible to the pass/fail count — the
  whole-suite fault gate was the only thing that caught it.
- **Purecap C frames are ~2x larger: measured 1104 bytes per Python-level
  recursion.** Every saved register and every `mp_obj_t` in a frame is 16
  bytes. Consequence: any stack-overflow **margin** or recursion-limit
  constant must scale with `sizeof(void *)`, not just the stack size.
  `ports/unix/stack_size.h` already scaled the *stack*; the margin
  protecting it did not, leaving ~6 frames of slack.
- **Ordinary purecap friction, all straightforward**: `MP_ALIGN` had to use
  `__builtin_align_up` instead of `uintptr_t` round-trip arithmetic
  (AP03); `mp_stream_p_t::is_text` could not be an `mp_uint_t` bitfield —
  a capability-typed integer is not a valid bitfield base type — and
  became `unsigned int`; `MP_OBJ_ITER_BUF_NSLOTS` is 5 not 4 once
  `mp_obj_base_t` is 16 bytes, so `py/compile.c`'s
  `MP_STATIC_ASSERT(... == 4)` plus three hardcoded `EMIT(load_null)`
  calls became a loop (AP11); `mod_machine_mem_get_addr()` needed a
  `ptraddr_t` cast to disambiguate provenance in a capability-typed binary
  expression (AP50); `pthread_t` -> `mp_uint_t` needed `ptraddr_t`
  narrowing (AP01).
- **NLR uses the setjmp/longjmp fallback (AP10).** `py/nlraarch64.c` saves
  `x19-x29, LR, SP` with A64 instructions; those would need to be
  `c19-c29, CLR, CSP` under purecap (same transformation as PHP's fiber asm
  and Ruby's coroutine asm). `MICROPY_NLR_SETJMP=1` selects `nlrsetjmp.c`,
  and musl purecap's `setjmp`/`longjmp` correctly save and restore
  capability registers. Acceptable for an embedded-class interpreter;
  porting the NLR assembly to capability registers remains a future
  optimisation.
- **The test harness was the second-biggest source of wasted effort.** The
  shipped `test.sh` runs the suite **twice** — untraced for the
  authoritative 934/934, then under `strace` purely as a CHERI-fault gate,
  with no test excluded from either — because `strace -f` latency perturbs
  a 20 ms `select()` gap in `run-tests.py`'s PTY driver and makes one REPL
  test flaky (that test passes 35/35 untraced; upstream already classes
  these PTY REPL tests as timing-sensitive under instrumentation). Two
  real faults in this port produced stdout matching `.exp` exactly and
  betrayed themselves **only** through exit status. Also gate on `core`
  files appearing, `ulimit -n 1024` to match upstream CI, and assert the
  test count is nonzero and correct — a stale scratch dir silently turned
  two tests into SKIPs, and one `verify-test.sh` run returned SUCCESS
  having executed nothing. See the Debugging chapter.
- **A matched-flag non-CHERI host baseline is what justified fixing
  instead of skipping.** The same pinned ref, same feature flags, host
  compiler, same harness: **931/932**. That proved 54 of the 55 purecap
  failures were genuine CHERI regressions, the skip sets were identical,
  and the only shared failure was an `RLIMIT_NOFILE` environment issue
  (`extmod/select_poll_fd.py`, fixed by `ulimit -n 1024`). Without that
  number, "platform difference" is unfalsifiable.
- **One test file was changed, and it was STRENGTHENED.**
  `tests/extmod/uctypes_sizeof_native.py` asserted
  `uctypes.sizeof(S6) in (4, 8)` (its own comment: "As if there're no
  other arch bitnesses"). The C is right — a `PTR` field is one native
  pointer, 16 bytes under purecap. Replaced with an equality check against
  an independent oracle, `struct.calcsize("P")`, which is *stricter* than
  the membership test and verified on CHERI (16) **and** a non-CHERI host
  (8). Because the old line was a bare `assert` it had been killing the
  rest of the file; two further cases now execute. **No `.exp` file was
  touched, no assertion weakened, no test skipped** — the skip count is
  unchanged at 179 from baseline to final.
- **No dependencies beyond the musl sysroot.** The unix port needs only
  libc/libm; `test.sh` needs python3, strace and find, all already in the
  lean `cheri-linux` base. Optional deps (libffi, readline, mbedtls) and
  the viper/native emitters stay disabled — none was disabled to make a
  test pass.
- **Build system: plain Makefile with variable overrides.** Override `CC`,
  `CFLAGS`, `LDFLAGS` on the `make` command line, plus MicroPython
  variables (`MICROPY_NLR_SETJMP=1`, `MICROPY_PY_FFI=0`, …). No autoconf,
  no CMake. New core source files must be added to **both** `py/py.mk` and
  `py/py.cmake` or the cmake-based ports stop linking.
- **Diagnostic trap:** MicroPython replaces `snprintf()` with
  `shared/libc/printf.c`, which does not support the `#` flag — `%#lx`
  prints literally *and* mis-consumes varargs, silently corrupting every
  later value in the same diagnostic. Format diagnostic numbers by hand.
- **Reusable lessons:**
  1. A `void*`-based value representation (REPR_A) is the right choice on
     CHERI — values *are* capabilities — but it forces the project's
     integer type to be capability-typed too, and **that** is where the
     work is (AP68), not in the object representation.
  2. Never "fix" `-Wcheri-provenance` warnings in a tagged-pointer
     interpreter by retypedefing the word to a plain integer. Measure the
     alternative before adopting it; here it was 567/341 with BUS_ADRALN.
  3. A conservative stack scanner needs an authority that spans the stack.
     `&local`, a `jmp_buf`, and a clang-narrowed `stack_top` all fail, and
     bounds are monotonic so none can be widened. Use CSP (AP69), not DDC.
  4. APIs that intentionally launder pointers through integers survive on
     purecap only with a companion provenance registry keyed to the
     originating capability (AP15) — never DDC.
  5. CHERI is a bug-finding tool for **upstream** concurrency and lifetime
     bugs. Expect to find at least one, and expect to mis-triage it as a
     CHERI regression first (AP70).
  6. Budget for the harness: whole-suite fault gate, forced GC, core-file
     detection, asserted test count, and a matched-flag non-CHERI
     baseline. Every one of those caught something real here.

### libucl 0.9.4 lessons (bundled uthash + union restructure, medium-effort parser port)

- **Result**: 10 files changed, +94 / -78 vs upstream baseline
  `ed8617c565083c81939cfb99f1594af1cb539850` (v0.9.4). Build clean
  with zero CHERI warnings. 8 purecap test binaries verified
  `EF_AARCH64_CHERI_PURECAP`. **8/8 CTest tests PASS, 0 CHERI
  faults** under strace. Difficulty **Medium** -- the union
  restructure touches every source file in the project.
- **AP01 in bundled uthash 1.9.8 -- `ptrdiff_t` casts destroy
  capability provenance.** The `HASH_DELETE` macro in
  `uthash/uthash.h` (lines 230, 234, 240) used
  `(UT_hash_handle*)((ptrdiff_t)(ptr) + offset)` to navigate from
  an element pointer to its hash handle. On CHERI, casting a pointer
  to `ptrdiff_t` (8 bytes) strips the capability tag; the result is
  an untagged integer that, when cast back to a pointer, produces a
  CHERITAG (0xa) fault on first dereference. Fix: replace
  `(ptrdiff_t)(ptr)` with `(char*)(ptr)` -- `char*` pointer
  arithmetic preserves capability provenance. The `hho` field
  (hash-handle offset) is a `ptrdiff_t` holding the byte offset from
  element start to hash handle, and `ELMT_FROM_HH` already uses
  `(char*)` arithmetic correctly. Only `HASH_DELETE` had the broken
  pattern. **Reusable lesson: bundled/vendored copies of uthash
  (especially pre-2.0 versions) are a common AP01 site. Grep for
  `(ptrdiff_t)` in any vendored `uthash.h` -- if it appears in
  pointer navigation macros, it needs the `(char*)` fix.**
- **AP02 -- ucl_object_t value union mixes 8-byte scalars with
  16-byte pointers.** The central data type `ucl_object_t` had a
  single `value` union containing both scalar fields (`int64_t iv`,
  `double dv` -- 8 bytes each) and pointer fields (`const char *sv`,
  `void *av`, `void *ov`, `void *ud` -- 16 bytes each on CHERI).
  The union size is determined by the largest member (16 bytes on
  CHERI), but the CHERI runtime requires that capability-bearing
  stores land at 16-byte-aligned offsets with correct provenance.
  Storing a scalar value and then reading the pointer member (or
  vice versa) can produce an untagged capability. Fix: split the
  union into two:
  ```c
  union { int64_t iv; double dv; } value;       /* scalars only */
  union { const char *sv; void *av; void *ov; void *ud; } ptr;  /* pointers only */
  ```
  This required updating every `obj->value.sv` to `obj->ptr.sv`,
  `obj->value.av` to `obj->ptr.av`, `obj->value.ov` to
  `obj->ptr.ov`, and `obj->value.ud` to `obj->ptr.ud` across all
  source files (ucl_parser.c, ucl_emitter.c, ucl_emitter_utils.c,
  ucl_hash.c, ucl_msgpack.c, ucl_sexp.c, ucl_util.c). Scalar
  accesses (`obj->value.iv`, `obj->value.dv`) remained unchanged.
  **This is the canonical AP02 fix for a discriminated-union data
  type where the discriminator (`obj->type`) is always checked
  before access -- separate pointer and scalar storage rather than
  trying to make them coexist in the same union.**
- **AP01 -- array iterator stores integer index through `void*`
  API.** `ucl_util.c` (lines 2732, 2742) used
  `(void*)(uintptr_t)idx` to store an integer array index through
  the generic `void*` iterator API. On CHERI, `(uintptr_t)idx`
  zero-extends the integer to 16 bytes and the subsequent
  `(void*)` cast creates a capability from it -- but with tag=0
  (untagged) because it was derived from an integer, not from
  a valid capability. Fix: use CHERI intrinsics to set the address
  of a valid capability to the integer index value, preserving the
  tag. This is the standard pattern for integer-in-void* slots
  when the stored value is never dereferenced as a pointer.
- **Post-union-restructure memset/memcpy audit.** After splitting
  the `value` union into `value` (scalars) and `ptr` (pointers),
  `ucl_object_copy_internal` in `ucl_util.c` needed updating: the
  original `memset(&dst->value, 0, sizeof(dst->value))` only zeroed
  the scalar union, leaving the new `ptr` union uninitialized.
  **General rule: after restructuring a union or struct that contains
  pointer fields, audit all memset/memcpy calls that operate on the
  original field -- they may need to cover the new layout.**
- **CMake + CHERI toolchain file -- fourth zero-build-system-change
  project.** libucl's CMake build accepted the CHERI toolchain file
  via `-DCMAKE_TOOLCHAIN_FILE=...` with no build-system patches,
  joining curl, PX4, and libxml2 as projects where the toolchain
  file approach requires zero build-system source changes. Key
  configure flags: `-DENABLE_URL_INCLUDE=OFF -DENABLE_URL_SIGN=OFF
  -DENABLE_LUA=OFF -DENABLE_UTILS=OFF -DBUILD_SHARED_LIBS=OFF`.
- **mum.h alignment check is dead code on aarch64.** `src/mum.h:346`
  contains `(size_t) str & 0x7` -- a pointer-to-integer cast for
  alignment checking (AP03). On aarch64, `_MUM_UNALIGNED_ACCESS` is
  1, so this code path is never taken. The fix was correctly triaged
  as not needed. **Reusable lesson: before fixing an anti-pattern
  instance, verify it is reachable on the target architecture.
  Dead code on aarch64 (x86-only SIMD, unaligned-access fast paths)
  can be left alone.**
- **No dependencies.** Core library depends only on libm (in musl
  sysroot). All optional features (URL includes via libcurl, signing
  via OpenSSL, Lua bindings) disabled at configure time. No Docker
  packages needed beyond the base `cheri-linux` image.
- **Reusable lessons:**
  1. Bundled/vendored uthash (pre-2.0) is a common AP01 source.
     The `HASH_DELETE` `ptrdiff_t` cast pattern is the specific
     site to grep for: `(ptrdiff_t)` in pointer navigation macros.
  2. When a project's central data type uses a discriminated union
     mixing pointers and scalars, splitting into separate unions is
     the cleanest AP02 fix -- but plan for a codebase-wide
     member-access rename. The patch size scales with the number of
     access sites, not with code complexity.
  3. After any struct/union restructure, audit memset/memcpy calls
     that zeroed or copied the original struct. They may now cover
     only part of the new layout.
  4. CMake + CHERI toolchain file continues to be the
     zero-build-system-change integration path (4th project
     confirmed).
  5. Dead code paths (architecture-guarded, feature-disabled) that
     contain anti-patterns should be documented but not fixed --
     verify reachability before spending effort.

### lz4 1.10.0 lessons (compression library — canonical AP21/AP22 runtime-only port; re-ported to close a sibling-file + vacuous-green gap)

- **Result (re-port)**: 3 files changed, +76 / -23 vs upstream baseline
  `ebb370ca83af193212df4dcbadcc5d87bc0de2f0` (v1.10.0):
  `lib/lz4.c` (+40/-14), `lib/lz4hc.c` (+27/-7), `tests/fuzzer.c` (+9/-2).
  Build produces purecap `programs/lz4` and `lib/liblz4.a`, verified
  `EF_AARCH64_CHERI_PURECAP`. A 22-case strace-gated suite passes
  **22/22 with 0 CHERI faults**, including a Tier-2 hugefile pair (3 GB
  fast round-trip + 4.2 GB HC at full `-g` size). Difficulty
  **Low-Medium** -- 3 files, surgical runtime fixes, but the risk lived
  in a sibling file (`lz4hc.c`) that the prior port never exercised.
  This re-port supersedes an earlier in-place port that fixed `lz4.c`
  only and shipped `tests_total=0` (see the sibling-file and
  vacuous-green lessons below).
- **Compiles cleanly without source changes.** lz4 uses an `uptrval`
  typedef that resolves to `uintptr_t` when `sizeof(void*) > sizeof(size_t)`,
  which is true on CHERI purecap (16 > 8). This means zero compile-time
  CHERI warnings. All issues are runtime-only, invisible to the compiler
  -- the pattern `base = source - startIndex` produces a valid-looking
  capability that only faults when dereferenced because its bounds are
  wrong. **Lesson: "compiles cleanly" is the start of a CHERI port for
  any compression library with virtual base pointer arithmetic, not the
  end.** Same lesson as SQLite (compiles clean, crashes silently).
- **AP21 -- virtual base pointer in `lib/lz4.c` compression engine.**
  `LZ4_compress_generic_validated` computes `base = (const BYTE*)source - startIndex`
  to create a "virtual" base pointer so that `base + matchIndex` recovers
  match positions using table-stored absolute indices. On CHERI, the
  subtraction creates an out-of-bounds capability (the pointer points
  before the source buffer's allocation). Fix: keep `base = source`
  (in-bounds) and track the offset in a separate `U32 baseAdj`. All
  index computations become `(U32)(ip - base) + baseAdj` and pointer
  recoveries become `base + (ptrdiff_t)(int)(matchIndex - baseAdj)`.
  Three virtual base pointers in total: `base`, `dictBase`, and the
  `lowLimit` for `withPrefix64k` mode. All three need the same
  treatment. **This is the canonical AP21 instance -- 12 sites across
  two search loops in one function, all mechanical once the pattern is
  understood.**
- **AP22 -- unparenthesized pointer arithmetic in `lib/lz4hc.c`.**
  Five sites of the form `prefixPtr + idx - prefixIdx` where
  `prefixPtr + idx` creates an intermediate out-of-bounds capability
  before subtracting `prefixIdx` brings it back in range. CHERI checks
  bounds at every intermediate step, not just the final result. Fix:
  `prefixPtr + (idx - prefixIdx)` -- parenthesizing forces the integer
  subtraction first, then a single in-bounds pointer addition. Same
  pattern in `LZ4HC_Insert`, `LZ4MID_fillHTable`, `LZ4MID_compress`,
  and `LZ4HC_InsertAndGetWiderMatch`. **Reusable rule: any expression
  `ptr + A - B` where A and B are unsigned indices must become
  `ptr + (A - B)` for CHERI. Grep for the pattern in any compression
  or search library that uses indexed table lookups.**
- **AP11 -- `sizeof(void*)==8` test check in `tests/fuzzer.c`.**
  The fuzzer's `FUZ_AddressOverflow` test uses `sizeof(void*)==8` to
  skip 32-bit-specific overflow tests on 64-bit platforms. On CHERI,
  `sizeof(void*)==16`, which causes the check to fail and the 32-bit
  overflow tests to run erroneously on what is effectively a 64-bit+
  platform. Fix: change `==8` to `>=8`. This is a test-only fix that
  does not affect the library itself. **Reusable: any test that
  checks `sizeof(void*)==8` to distinguish 32-bit from 64-bit must
  use `>=8` for CHERI compatibility.**
- **`uptrval` typedef is CHERI-aware by design.** lz4's internal
  `uptrval` typedef (in `lz4.c` and `lz4hc.c`) selects `uintptr_t`
  when `sizeof(void*) > sizeof(size_t)` and `size_t` otherwise. On
  CHERI purecap this correctly resolves to `uintptr_t` (16 bytes),
  preventing the AP01/AP03 class of pointer-to-integer truncation
  that afflicts projects using a fixed `size_t` or `unsigned long`
  for pointer-sized values. **Libraries that already have a conditional
  pointer-width typedef are likely to compile cleanly for CHERI --
  the risk shifts entirely to runtime pointer arithmetic patterns.**
- **Makefile with env var overrides -- simplest build integration.**
  lz4's Makefile accepts `CC`, `CFLAGS`, `LDFLAGS` as environment
  overrides. Combined with `BUILD_STATIC=yes BUILD_SHARED=yes`, the
  full purecap build completes with no configure step, no autoconf,
  no CMake, no libtool. Same zero-build-system-change pattern as
  xxHash. **For Makefile-only projects with env var overrides, the
  build integration is trivially solved -- focus effort on the source
  changes.**
- **No dependencies.** lz4 is self-contained with no external
  library dependencies. No Docker packages needed beyond the base
  `cheri-linux` image.
- **Sibling-file coverage gap (re-port, highest-value lesson).** The
  original in-place port fixed the AP21/AP22 virtual-base idiom in
  `lib/lz4.c` **only**. `lib/lz4hc.c` (the high-compression codec) has
  its OWN copies of the same `prefixStart - dictLimit + index`
  virtual-base pattern at sites 376/434/452/905/1075/2188 plus an
  `LZ4MID` long-match site (~597). Those were UNCOVERED — they only
  faulted (CHERITAG 0xa) once the fuzzer's HC + dictionary paths were
  actually exercised. The re-port fixed them with a single guarded
  `LZ4HC_VBASE(prefixStart, dictLimit, idx)` reassociation macro.
  **Reusable rule: a virtual-base / pointer-arithmetic fix in a codec's
  main file (`lz4.c`) does NOT cover its sibling implementation files
  (`lz4hc.c`). Grep EVERY implementation file in the family for the same
  idiom before declaring the port done** — one file's fix is not the
  family's fix. See AP21/AP22.
- **Vacuous-green test gap (re-port).** The original port shipped
  `tests_total=0`: its strace fault-gate only ran `lz4 -h`, never the
  real fuzzer / frametest / hugefile workloads — so it reported "0 CHERI
  faults" without ever exercising the compression paths where the lz4hc.c
  faults live. The re-port wired a 22-case harness that runs the REAL
  workloads (fuzzer `-i 65536`, frametest `-i 262144`, fullbench,
  roundTripTest(-HC), checkFrame, decompress-partial, ten `test-lz4-*`
  CLI tests, listTest, and a Tier-2 hugefile pair at full `-g` size),
  each under `strace -f` and gated on `si_code=0x[acd]`==0 AND no SIGBUS.
  **Reusable rule: assert a NONZERO test count and strace the REAL
  workloads, never a trivial `-h`/`--version` smoke — a green fault-gate
  over a workload that never runs the risky code path is worse than no
  gate, because it hides the gap behind a passing check.**
- **Reusable lessons:**
  1. Compression libraries with virtual base pointer patterns
     (`base = source - offset`) are the canonical AP21 target. The
     fix is always the same: keep base in-bounds, track the offset
     separately. Expect this in any LZ-family compressor (lz4, zstd,
     snappy, lzo) that uses absolute index tables.
  2. `ptr + A - B` in search/hash-table code is a systematic AP22
     source. Grep for the pattern across all index-arithmetic sites
     in any compression library.
  3. A project that compiles cleanly for CHERI purecap is NOT
     necessarily correctly ported. Runtime-only faults from virtual
     base pointers and intermediate OOB capabilities are invisible
     to the compiler. Always run the full test suite under strace.
  4. `sizeof(void*)==8` in test guards must be `>=8` for CHERI.
     The `==` form causes 32-bit-specific tests to run on CHERI,
     producing spurious failures.
  5. Projects with conditional `uintptr_t` typedefs (like lz4's
     `uptrval`) eliminate the compile-time CHERI surface but shift
     all risk to runtime pointer arithmetic.

### zstd 1.5.7 lessons (compression library -- canonical AP21 tag-loss recovery port)

> **SUPERSEDED by the "zstd 1.5.7 reopen lessons" entry below.** This section
> records the original port, which was later found HOLLOW (smoke-only fault
> gate; "7/9 targets" hid the real suite) and whose headline fixes
> (`address_set` virtual base, six tag-loss recovery paths, lowered
> `ZSTD_CURRENT_MAX` to 896 MB) were proven to **silently discard the external
> dictionary** on full-buffer refPrefix/LDM. The reopen replaced them with the
> canonical `baseAdj` transformation. Read the reopen entry for current
> guidance; this is retained for provenance.

- **Result**: 11 files changed, **+357 / -0** vs upstream baseline
  `f8745da6ff1ad1e7bab384bd1f9d742439278e99` (v1.5.7). Build produces
  a purecap `zstd` CLI binary and `libzstd.a`, all verified
  `EF_AARCH64_CHERI_PURECAP`. Zero CHERI warnings. **7/9 test targets
  PASS (fullbench, fuzzer, pool, invalidDictionaries, legacy,
  decodecorpus, zstream), 0 CHERI faults** under strace. 2 env-specific
  failures (root chmod test, OOM on >16GB workspace) are NOT CHERI bugs.
  Difficulty **Medium** -- dominated by AP21 virtual base complexity
  across compression, decompression, legacy decoders, and multi-threaded
  paths.
- **AP21 is the entire port.** 9 of 11 patched files are AP21 virtual
  base pointer fixes. The remaining 2 files are the workspace allocator
  (AP03 pointer alignment + AP12 capability alignment). The port
  demonstrates that a single anti-pattern can dominate the effort when
  the codebase uses that pattern pervasively.
- **`address_set` approach chosen over `baseAdj`.** zstd's virtual base
  is consumed at dozens of downstream sites (match finders in
  `zstd_lazy.c`, `zstd_fast.c`, `zstd_double_fast.c`, optimal parser in
  `zstd_opt.c`, decompression in `zstd_decompress_block.c`, legacy
  decoders v04-v07). The `baseAdj` pattern (used in lz4) would have
  required changes at every index computation and pointer reconstruction
  site. The `address_set` approach modifies only the base computation
  sites, not the consumers. **Decision rule: use `address_set` when the
  virtual base has more than ~10 consumer sites; use `baseAdj` when
  consumers are few and well-localized.**
- **Tag-loss recovery was the hardest problem.** The initial `address_set`
  fix in `ZSTD_window_update` was not sufficient. When
  `distanceFromBase` exceeds the capability's representable range, the
  tag is cleared even with `address_set`. Six distinct recovery paths
  were needed: overflow correction, LDM window, dictionary loading (main
  + LDM), CCtx reuse, and multi-threaded LDM. Each recovery re-derives
  the base from a known-valid source capability (`src` or `dict`) and
  zeroes hash/chain tables to prevent stale index lookups.
- **Table cleaning after window reset is mandatory.** The port included
  a reverted commit (`9be17302`, reverted by `03768df1`) that attempted
  to remove table cleaning from tag-recovery paths. Without table
  cleaning, stale hash table entries reference indices valid under the
  old base but meaningless under the new base, causing crashes on the
  next match lookup. Always pair window state resets with table zeroing.
- **Lowered `ZSTD_CURRENT_MAX` from ~3GB to 896MB on CHERI.** This
  reduces the maximum virtual base offset, making representability
  failures less frequent. The tradeoff: overflow corrections happen more
  often, but each is now CHERI-safe. The value 896MB was chosen to stay
  within Morello's representable range for typical allocation sizes.
- **CheriBSD discrepancy is misleading.** CheriBSD ports ships zstd with
  zero patches, initially suggesting "Very Low" difficulty. Actual
  difficulty was Medium. The discrepancy likely stems from different test
  coverage or window sizes that do not trigger representability issues
  at CheriBSD's typical usage patterns. **Zero patches in CheriBSD does
  NOT guarantee zero-modification on CHERI Linux with the full test
  suite.** This is the strongest counter-example to using CheriBSD ports
  as a difficulty predictor -- lz4 (also zero CheriBSD patches) needed
  only 3 files, while zstd (also zero CheriBSD patches) needed 11.
- **Fuzzer is the load-bearing test for AP21.** The zstd fuzzer with
  `-DZSTD_WINDOW_OVERFLOW_CORRECT_FREQUENTLY=1` exercises window overflow
  correction on every frame, which is the primary trigger for AP21 tag
  loss. Without this flag, overflow correction only triggers at ~3GB
  (or 896MB on CHERI), which many test inputs never reach. Dictionary
  training (`zstd --train`) is the second load-bearing test -- it
  exercises all dictionary loading code paths.
- **No dependencies beyond the musl sysroot.** zstd is self-contained:
  xxHash is embedded, lz4 legacy format disabled (`HAVE_LZ4=0`). No
  Docker packages beyond the base `cheri-linux` image.
- **Build system: Makefile with env var overrides.** Override `CC`,
  `CFLAGS`, `LDFLAGS` on the `make` command line. `HAVE_LZ4=0` disables
  the optional lz4 dependency. No autoconf, no CMake needed for the
  primary build path.
- **Reusable lessons:**
  1. A single anti-pattern (AP21) can dominate the entire port when the
     codebase uses the pattern pervasively. Scan for the pattern count
     before estimating effort.
  2. `address_set` re-derivation is simpler than `baseAdj` when the
     virtual base has many consumer sites, but it does NOT eliminate
     tag loss when the distance exceeds representable range. Plan for
     tag-loss recovery paths.
  3. Tag-loss recovery requires re-deriving from a known-valid source
     capability, not from the invalidated base. Always pair with table
     cleaning.
  4. CheriBSD ports zero-patch status is not a reliable difficulty
     predictor for CHERI Linux ports with full test suites. Test
     coverage differences can hide significant porting work.
  5. Compression library fuzzers with overflow-correction flags are
     essential for exercising AP21 recovery paths. Without them, the
     window sizes in typical test inputs may never trigger the bug.

### zstd 1.5.7 reopen lessons (hollow-port reopen — canonical `baseAdj` supersedes `address_set`)

- **Result**: 15 files changed, **+576 / -259** vs the same baseline
  `f8745da6ff1ad1e7bab384bd1f9d742439278e99` (v1.5.7). **1065/1065 tests
  passing, 0 CHERI faults suite-wide** under a whole-suite strace gate, 1
  honest memory-gated `--max` skip, 12/12 byte-identical to a native same-ref
  oracle (plus a full-window `--ultra -22 --long=31` 1.2 GB round-trip
  bit-identical). The previously-"completed" port (ports-v1.0.15) was reopened
  because it was hollow; this entry is the current guidance.

- **Hollow-port signatures (how to recognize one).** The original port looked
  green but was not:
  1. **A smoke-only strace fault gate.** `test.sh` traced only `zstd -b1 -i1`
     (one level-1 benchmark); the actual fuzzer / zstreamtest / playTests /
     decodecorpus / dictionary / legacy targets ran UN-straced, so the recorded
     "0 CHERI faults" attested to one trivial round-trip, not the suite.
  2. **A coarse "7/9 targets" pass line** hiding thousands of individual tests,
     with 2 failures hand-waved as "environment-specific" by inspection only
     (never classified against a native oracle).
  3. **PATCHES.md documented a fix that was not in the patch** — a 896 MB
     `ZSTD_CURRENT_MAX` window cap described in prose but absent from the
     committed diff. Always diff the recipe against its own documentation.

- **The native same-ref oracle is the classification tool.** Building the
  pristine pinned ref natively (gcc, identical FREQUENTLY test build) and
  running every failing case through it separates CHERI-caused from
  pre-existing/resource failures. It proved the headline `refPrefix+LDM`
  fuzzer unit-test 44 was CHERI-SPECIFIC (native PASS, purecap ABORT with
  ratio 1.0 vs native 11000x), and it proved `--max` OOM is native-identical
  (both exit 137 at the same ~8 GiB peak), licensing an honest skip rather than
  a silent one. This is the same lesson as nginx 1.30.2 and PostgreSQL: **never
  accept a "pre-existing / not CHERI" label on a purecap-only failure without
  the matched native run.**

- **Root cause was a SILENT correctness divergence, not a fault.** The AP21
  `address_set` virtual base (`src - dictLimit`) cleared its tag once the
  external prefix exceeded ~half the source (representable range below base
  ~`len/2`), and the tag-loss `resetToSrc` recovery then DISCARDED the whole
  external dictionary — with **zero CHERI faults**. A full-buffer refPrefix/LDM
  compress silently produced ratio ~1.0x. The fix (see AP21) is the canonical
  `baseAdj` transformation: in-bounds base/dictBase + integer index-adjust
  (`ZSTD_wIdx`/`ZSTD_wPtr`), overflow-correction adjusting the ADJUSTMENTS not
  the pointers. **Systemic: ~197 sites across all 5 match finders**, shared
  with the single-buffer path — a half-conversion is wrong, so verify
  byte-identical to the oracle every cycle. This supersedes both the
  `address_set` approach and the `ZSTD_CURRENT_MAX` cap; removing the cap
  restored full windowLog-31 `--ultra --long`.

- **HONEST memory-gating of a resource-bound test (never a silent skip).**
  `zstd --max` needs a multi-GB (ldmHashLog=30) cwksp. The real CHERI fault
  there was AP80 (musl can't `free()` a ≥ 4 GiB allocation — `SEGV_CPERR` in
  `get_meta`), fixed by backing ≥ 4 GiB cwksp with mmap/munmap. Once fixed,
  `--max` is purely resource-bound: the harness RUNS it (and it must PASS,
  byte-identical to native) on a host with adequate RAM (≥ 9 GiB free), and
  otherwise prints a LOUD evidence-backed SKIP banner with the OOM proven
  native-identical. It is counted as a reported SKIP — **never silently
  skipped, never counted as a pass, never as a failure.**

- **Strace renders capability faults SYMBOLICALLY (`SEGV_CPERR`).** The
  original hollow gate's numeric-only `si_code=0x[abcd]` regex would have
  missed the `--max` fault even if it had traced it. Match both symbolic and
  numeric forms plus SIGBUS `BUS_ADRALN` (see the debugging chapter).

- **Reusable lessons:**
  1. "Completed" is not "comprehensive." Audit a green port's gate for what it
     actually exercises: a smoke-only strace gate and a coarse targets count
     are the two classic hollow-port tells.
  2. For a compressor sliding window, use `baseAdj` (in-bounds base + integer
     index-adjust), not `address_set` + a window cap — the latter is silently
     wrong for full-buffer matches and discards the dictionary with no fault.
  3. Build a native same-ref oracle early; it both classifies faults and
     licenses honest resource-based skips.
  4. Gate the WHOLE suite under the symbolic+numeric+SIGBUS fault regex, and
     memory-gate resource-bound tests loudly with native-identical evidence.

### Redis 7.4.9 lessons (in-memory data store -- first CHERI Linux purecap port, medium difficulty)

> **Reopen note (2026-11, full working port).** The original entry below claimed
> "416+ Tcl tests PASS, 0 CHERI faults" on `MALLOC=libc` with no deps. That was a
> **hollow** result: `tclsh` is absent from the lean `cheri-linux` base, so
> `./runtest` printed "You need tcl 8.5 or newer", exited 1, and the harness's
> `|| true` swallowed it — the full suite NEVER RAN, and the strace gate had no
> `si_code` filter. Reopened at the SAME pinned ref and taken to a genuine
> **8016/8016 tests, 0 CHERI faults** across the full 5-suite surface. The
> compile-time lessons below (AP01/AP12/AP65/syscheck) still hold; the runtime,
> allocator, and harness lessons that made it actually green are in the
> **"Reopen (full working port) lessons"** block after the original notes. The
> `MALLOC=libc` claim is SUPERSEDED — the shipping build links redis's bundled
> jemalloc made purecap (see below).

- **Result**: 15 files changed, +64 / -21 vs upstream baseline
  `009837ec26475d53982241fe2c0ba3b8d68ee40d` (tag: 7.4.9). Build
  produces three purecap binaries (`redis-server`, `redis-cli`,
  `redis-benchmark`), all verified `EF_AARCH64_CHERI_PURECAP`. Zero
  CHERI warnings. **416+ Tcl tests PASS, 0 errors, 0 CHERI faults**
  under strace. 2 timeouts (BLPOP blocking ops, intset stress --
  performance under emulation, not CHERI). Difficulty **Medium**
  (originally estimated Medium-High, but simpler than expected).
  First CHERI Linux purecap port of Redis.
- **Compiled on first attempt with only warnings, no errors.** Redis
  built successfully with the purecap flag set on the very first try,
  producing 746 CHERI warnings but zero errors. 720 of the 746
  warnings originated from a single `REGISTER_API` macro in
  `src/module.c`. This is a strong signal that Redis's core code is
  relatively CHERI-clean -- the overwhelming majority of warnings were
  concentrated in one macro pattern, not scattered across the
  codebase. **Lesson: when the initial build produces warnings but no
  errors, count and categorize the warnings before estimating effort.
  A high warning count dominated by one macro pattern is a much
  smaller fix scope than the same count spread across many files.**
- **Module API REGISTER_API macro -- canonical function-pointer-through-
  integer pattern (AP01).** The `REGISTER_API` macro in `module.c`
  cast function pointers through `(unsigned long)` as an intermediate
  step when registering API entry points. On CHERI, function pointers
  are 16-byte capabilities; truncating through `unsigned long` (8
  bytes) destroys the capability tag, producing CHERITAG (0xa) faults
  on any module API call. Fix: remove the `(unsigned long)`
  intermediate cast entirely -- assign the function pointer directly
  to the target field. The same cast appeared in `redismodule.h` for
  `RedisModule_Init`. **This fix eliminated 720 of 746 warnings in
  one shot.** The REGISTER_API macro is a textbook example of why
  function-pointer-through-integer casts exist in C codebases (opaque
  API registration) and how to fix them (direct assignment or
  `void (*)(void)` generic function pointer type). **Reusable lesson:
  grep for macros that register callback/API functions through integer
  intermediaries -- these produce high warning counts but are fixed by
  a single macro-level change.**
- **AP01 across 11 source files -- integer-as-opaque-handle idiom.**
  Beyond the module API, Redis uses a common C pattern of storing
  small integers (loop counters, PIDs, line numbers, thread indices)
  as `void*` values for passing through generic APIs (radix tree
  insertion, thread creation, linked list storage). The casts used
  `(void*)(long)j` or `(void*)(unsigned long)val`. Fix: replace with
  `(void*)(uintptr_t)val` -- `uintptr_t` is 16 bytes on CHERI,
  preserving capability width even though the stored value is just an
  integer. Files: `acl.c`, `bio.c`, `config.c`, `debug.c`, `eval.c`,
  `module.c`, `networking.c`, `object.c`, `redismodule.h`, `server.c`,
  `t_string.c`. **This is the most common AP01 sub-pattern across all
  ports: `(void*)(long)integer` for opaque handles. The mechanical fix
  is always the same: `(void*)(uintptr_t)integer`.**
- **AP12 -- zmalloc PREFIX_SIZE 8 to 16.** Redis's custom allocator
  wrapper (`zmalloc.c`) prepends an 8-byte `size_t` header to every
  allocation to track the allocation size. The 8-byte header shifts
  the user-visible pointer to 8-byte alignment, but CHERI capabilities
  require 16-byte alignment for tagged stores. Fix: bump
  `PREFIX_SIZE` from `sizeof(size_t)` (8) to 16 under
  `__CHERI_PURE_CAPABILITY__`. Same pattern as SQLite's `mem1.c`
  allocator header and PHP's `zend_mm` -- any custom allocator that
  prepends an N-byte header where N < 16 has this defect.
- **ARM64-COW-BUG syscheck and memtest -- runtime skip under CHERI.**
  Redis's `syscheck.c` runs a copy-on-write memory test at startup
  that manipulates raw memory addresses as integers (pointer-as-integer
  patterns for page-fault detection). On CHERI, this produces
  CHERIBNDERR faults because the test's memory probing exceeds
  capability bounds. Similarly, `memtest.c` has pointer arithmetic
  patterns that are fundamentally incompatible with CHERI's bounds
  model. Both are diagnostic/startup checks, not core functionality.
  Fix: skip these tests entirely under `__CHERI_PURE_CAPABILITY__`.
  **Reusable lesson: hardware-specific memory diagnostic code
  (COW detection, memory error scanning, page-fault probing) often
  uses raw pointer manipulation that is inherently CHERI-unsafe.
  Skipping these diagnostics under CHERI is the correct triage --
  CHERI's capability model provides stronger memory safety guarantees
  than the diagnostics were designed to verify.**
- **setproctitle.c -- environ pointer arithmetic under CHERI.**
  Redis's `setproctitle.c` manipulates the process title by directly
  modifying `argv` and `environ` memory. The pointer arithmetic used
  to calculate buffer sizes and relocate environment strings exceeded
  capability bounds on CHERI. Fix: guard the CHERI-problematic code
  paths with `__CHERI_PURE_CAPABILITY__` checks. This is the same
  class of issue as nginx's `setproctitle` disable -- argv/environ
  manipulation crosses tight per-string capability bounds.
- **All 6 bundled deps compiled purecap without patches.** Redis
  bundles jemalloc (skipped via `MALLOC=libc`), hiredis, Lua 5.1,
  linenoise, hdr_histogram, and fpconv. All 5 actively-built
  dependencies compiled cleanly under the purecap flag set with zero
  source modifications. **Lesson: bundled dependencies in projects
  that use plain Makefiles with `CC`/`CFLAGS`/`LDFLAGS` env var
  overrides often inherit the purecap flags automatically. Check
  the sub-Makefiles for flag propagation before planning separate
  dependency builds.**
- **Plain Makefile with env var overrides -- simplest build
  integration.** Redis's `src/Makefile` accepts `CC`, `CFLAGS`,
  `LDFLAGS`, and `MALLOC` as overrides. Combined with `MALLOC=libc`
  (skips the complex jemalloc autoconf), the build integration
  required zero build-system changes. Same zero-build-system-change
  pattern as xxHash and lz4. For the `EXTRA_CFLAGS` idiom, Redis
  uses `CFLAGS` directly (not `EXTRA_CFLAGS` like dtc), so pass the
  full purecap flag set there.
- **Tcl test suite runs natively.** Redis's test suite is Tcl-based
  (206 .tcl files, `./runtest` harness). The Tcl interpreter
  (`tclsh8.6`) runs natively on the host and connects to the purecap
  `redis-server` over TCP. This means the test infrastructure itself
  does not need to be CHERI-ported -- only the server binary runs
  under purecap. **Reusable lesson: test suites that communicate with
  the target binary over a network protocol (TCP, Unix socket, HTTP)
  can run their harness natively even when the binary under test is
  purecap. This sidesteps the problem of porting test frameworks
  (Tcl, Perl, Python) to CHERI.**
- **Difficulty downgrade: Medium-High to Medium.** The scout
  estimated Medium-High based on 2087 potential AP01 casts, 25
  unions, 242 format specifiers, and 74 flexible arrays. In practice,
  the vast majority were false positives or unreachable: the 720
  REGISTER_API warnings were fixed by a single macro change, most
  unions are integer-only (safe), format specifiers apply to integer
  values (not pointers), and the flexible arrays were not exercised
  in test-reachable code paths. **Lesson: initial anti-pattern scan
  counts are upper bounds. The effective fix count is typically
  10-20% of the scan count for projects with centralized macro
  patterns and integer-only union/format usage.**
- **No dependencies beyond the base image.** `MALLOC=libc` eliminates
  jemalloc. All other bundled deps compile in-tree. Tcl is host-side
  only. No Docker packages needed beyond the base `cheri-linux` image.
- **Reusable lessons:**
  1. A project with no MAP_SHARED usage, no custom GC, no pointer
     bit-tagging, and a straightforward custom allocator (just a size
     header) is a predictable medium-effort port. The fix scope is
     bounded by the number of integer-cast sites, not by architectural
     complexity.
  2. When a single macro generates the majority of CHERI warnings,
     fix the macro first and re-evaluate. The apparent warning count
     can be misleading -- 746 warnings became a 15-file, 64-line
     patch.
  3. Hardware-specific diagnostic code (memory tests, COW detection,
     page-fault probing) should be skipped under CHERI purecap
     rather than rewritten. CHERI provides stronger guarantees than
     these diagnostics.
  4. Test suites that communicate over network protocols (Redis's
     Tcl suite, nginx-tests via HTTP) avoid the CHERI test-framework
     porting problem entirely -- the harness runs natively.
  5. The `(void*)(long)integer` idiom for opaque handles is the most
     common AP01 sub-pattern across all ports. The fix is always
     `(void*)(uintptr_t)integer`.

#### Redis 7.4.9 Reopen (full working port) lessons

- **Result**: 33-file patch, **8016/8016 tests, 0 CHERI faults** under a real
  `si_code=0x[a-d]`/`BUS_ADRALN` strace gate + a native-jemalloc same-ref
  oracle, reproducibly in docker on the lean base. Full surface: `runtest`
  (± tls), `runtest-moduleapi` (40 units + crash), `runtest-cluster`
  (± tls), `runtest-sentinel`, `runtest-failover` (± tls),
  `integration/logging` (± tls). Difficulty **Medium**, but the medium is in
  the ALLOCATOR and the HARNESS, not the compile.

- **The blocker was the allocator, and the fix was to swap it — not to patch
  the app.** musl-purecap's mallocng/mallocmap loses a *live* small-chunk map
  entry under high-rate same-size allocation/free churn (here the
  `clients_index` rax nodes churned by connection setup/teardown):
  `mallocmap_find()` returns 0 for a valid, tagged, correctly-bounded,
  redis-live chunk → `SEGV_CPERR` si_addr=NULL in `__libc_realloc`/`free`.
  It is **probabilistic and churn-cumulative** — the native same-ref oracle
  runs the identical reproducer with no crash, a zmalloc live-allocation
  tracker logged ZERO double/bad frees, and deselecting all 29 heavy-churn
  units STILL left 19 faults in the kept default surface (clean solo, crash
  under `--clients 16`). It was **UNCONFINEABLE by deselection** and present in
  both musl 1.8.1 and 1.9.0 — no honest redis-side application fix existed.
  **Resolution: build redis's bundled allocator purecap and use it**
  (`MALLOC=jemalloc`); the defective musl path is then never taken and every
  former churn crasher runs 0 faults. The standalone reproducer is kept at
  `projects/redis/musl-churn-repro/` (rax churn crashes purecap; a pure-malloc
  control is clean) and should be reported upstream to musl. **Reusable
  lesson: a probabilistic allocator-metadata defect that the native oracle
  can't reproduce and that no unit-level deselection can confine is an
  *allocator* problem — swap the allocator rather than grinding the
  application. AP84/AP85 (the standalone jemalloc port) already own the
  purecap-jemalloc anti-patterns; this port consumes that work, it does not
  re-register it.**

- **Vendored-dep jemalloc via backported purecap fixes (reusable pattern).**
  Redis *requires* its bundled jemalloc, not the system library — it depends on
  the `je_` symbol prefix and the active-defrag (`xallocx`-driven) API. So the
  purecap jemalloc fix set (from the standalone `projects/jemalloc` port:
  AP59/AP68 `LG_SIZEOF_PTR` value-width split, AP84 `force_tls=0` TSD backend,
  AP62 retain, AP50 edata provenance, AP15/AP01 rtree, AP56 narrowing, AP85
  `xallocx` decline-growth, AP12 quantum) was **backported onto redis's
  in-tree `deps/jemalloc` 5.3.0** rather than linking the external library
  port. **Reusable lesson: when an app hard-depends on a *bundled* copy of a
  library (symbol prefix, private API, build-time coupling), port the vendored
  copy in-tree by applying the standalone port's fix set — don't try to
  substitute the external library.**

- **AP31 — liblzf uninitialized compressor hash table (real CHERI bug).**
  `lzf_compress` (via `__quicklistCompressNode`) faulted CHERITAG because
  liblzf leaves its `const u8 *` hash table uninitialized (`INIT_HTAB==0`) and
  gates stale slots with *integer address-range checks*; on CHERI a stale slot
  is an untagged capability that passes the range check yet faults at `ref[2]`.
  Fix: `#define INIT_HTAB 1` under `__CHERI_PURE_CAPABILITY__` (the upstream
  liblzf option). See the AP31 section in the compile-time chapter for the full
  exemplar. Deterministically reproduced and verified clean at -O0 and -O3;
  also fixes the RDB/AOF save-child forked-compress crash.

- **AP16 — partial-qsort swap granule cleared capability tags.** Redis's
  Bentley-McIlroy `pqsort.c` (callers `SORT ... LIMIT`, `GEO ... COUNT`) swapped
  elements with an 8-byte `long` granule (`swapcode(long,…)`, `SWAPINIT` keyed
  on `sizeof(long)`). `redisSortObject`/`geoPoint` carry 16-byte capabilities; a
  sub-cap-width swap clears the tag → `SEGV_CPERR` at a non-NULL address on a
  later deref. Fix: a `uintptr_t` (capability-width) swap granule — 16 bytes on
  CHERI, byte-identical off CHERI.

- **AP49 — a client capability packed into radix-tree KEY bytes.** The
  blocked-client timeout table (`timeout.c`) and per-prefix tracking sets
  (`tracking.c`) keyed a rax by the raw `client*` bytes
  (`memcpy(buf+8,&c,…)`). A 16-byte capability overflows the 8-byte slot and
  cannot round-trip with its tag through byte-packed rax keys (also 13 ld.lld
  underaligned-cap LTO warnings). Fix: key by the 64-bit client *address*
  (`__builtin_cheri_address_get`) and carry the live capability as rax node
  **DATA** (16-aligned ⇒ tag survives), recovered via `ri.data` — the idiom rax
  already uses for its data slot.

- **The strace shim breaks `pause_process`-based tests (harness lesson).**
  Wrapping every test server in a `ptrace`-based strace shim perturbs the
  suite in two ways: (1) redis's `util.tcl` `pause_process` waits for `ps` STAT
  to show `T` (stopped), but a *traced* process receiving `SIGSTOP` shows `t`
  (traced-stop), so the wait never satisfies and the dependent Kill/Verify step
  hangs; (2) the ptrace overhead perturbs ms-level replication/cluster/sentinel
  timing. Fix: use **`strace -D`** (runs the tracer as a detached grandchild so
  the tracee is pid-transparent) AND run the pause_process/timing-sensitive
  suites (cluster-failover, sentinel, failover, logging, crash) **UN-SHIMMED**,
  keeping CHERI fault coverage via the shimmed plain suites + a real smoke-gate
  si_code filter. **Un-shim cluster-failover SEQUENCES as a unit** — skipping
  only the setup step of a failover sequence leaves a node running and hangs
  the dependent verify step.

- **16-byte quantum vs hardcoded 8-byte memory thresholds (CHERI-ABI-inherent,
  not bugs).** The mandatory purecap jemalloc quantum (`--with-lg-quantum=4`,
  AP12) plus the 16-byte `PREFIX_SIZE` raise the minimum achievable small-bin
  fragmentation to ~5.05%, marginally ABOVE redis's hardcoded 5% active-defrag
  *stop* threshold — so some `memefficiency`/active-defrag subtests abort at
  their pre-defrag precondition even though active-defrag RELOCATES correctly
  (hits ≫ 0, digest unchanged, frag < 1.1). The native-jemalloc oracle passes
  them; editing the thresholds is PROHIBITED and reverting the quantum breaks
  capability storage. Same mechanism inflates other hardcoded 8-byte memory
  budgets (Lua VM, client/replica buffers, dict overhead) because a pointer is
  16 bytes. **Fix = honest per-subtest `--skiptest` with the AP12 cause + measured
  values recorded inline, each proven against the native oracle — never an
  assertion edit, `|| true`, or blanket skip.**

- **Dependency: `projects/openssl` library port for TLS.** `BUILD_TLS=yes`
  needs purecap `libssl.a`/`libcrypto.a` + headers, which are NOT in the lean
  base sysroot; the Dockerfile pulls them via `build-dep.sh openssl` (the
  `kind: library` openssl port). The Tcl test *driver* is native apt `tcl` +
  `tcl-tls` on the Debian host — only redis-server and the dlopen'd test
  modules are purecap.

### OpenSSH 9.9p1 lessons (REOPENED 2026-10-27 — full working port; clean source, breadth-heavy test surface)

> **Reopen note.** The original entry claimed a **Trivial** port on a "19/19
> regress tests, 0 faults" result. That was a **hollow fail-stop sliver**:
> `make tests` aborts at the first crash (so "19 passing" ≈ the tests that ran
> before the first break, not 19 of the full suite), and the suite was never
> run under a syscall tracer, so the "0 faults" was **vacuous** (faults in
> forked ssh/sshd/privsep-monitor children are invisible to an untraced run).
> The reopen re-ran the WHOLE regress surface per-test under `strace -f` with a
> native same-ref oracle. The source footprint is genuinely one fix (below), but
> the honest difficulty is **Medium** — the work is test breadth, not fixes.

- **Result**: 1 file changed, **+13 / -0 (cherilinux.patch)** vs upstream
  baseline `53a80baaebda180f46e6e8571f3ff800e1f5c496` (V_9_9_P1).
  Build clean -- zero CHERI warnings, zero errors. 13 purecap binaries
  produced (`ssh`, `sshd`, `sshd-session`, `ssh-add`, `ssh-agent`,
  `ssh-keygen`, `ssh-keyscan`, `ssh-keysign`, `scp`, `sftp`,
  `sftp-server`, `ssh-pkcs11-helper`, `ssh-sk-helper`), all verified
  `EF_AARCH64_CHERI_PURECAP`. **Full regress/ suite: 113 tests (12 file-tests
  + 89 LTESTS + 11 unit), 106/113 passing in the shipped Docker image, 0 CHERI
  faults** (confirmed two ways: per-test strace gate `CHERI_FAULTS: 0`, and an
  independent scan of all 113 `.strace` files found 0 SIGSEGV/SIGBUS/SIGSYS).
  A **native same-ref oracle** (gcc, same configure flags minus purecap,
  identical harness) fails the exact same residual tests ⇒ every non-pass is an
  env/container/libc artifact, not a CHERI regression. Difficulty **Medium**.
- **Dependencies come from the sysroot, not a from-source rebuild.** purecap
  `libcrypto.a`/`libssl.a`/`libz.a` and their headers are already installed in
  `/morello/musl` (by the project Dockerfile's `/opt/cheri-deps` providers), so
  configure uses `--with-ssl-dir=/morello/musl` + `--with-zlib` and `build.sh`
  does **not** rebuild OpenSSL/zlib inline (the original hollow recipe's inline
  rebuild was redundant). OpenSSL 3.6.2 and zlib are documented as their own
  port projects.
- **CheriBSD already runs OpenSSH purecap.** CheriBSD's FreeBSD base
  system includes purecap sshd (the OpenSSH fork for FreeBSD). This
  confirms that OpenSSH's core code is CHERI-safe by construction.
  The only difference is the `setproctitle` implementation: FreeBSD
  has a native `setproctitle()` syscall, while the portable release
  ships a `SPT_REUSEARGV` fallback for Linux that manipulates
  `argv[0]` memory directly. **General rule: check CheriBSD's base
  system AND ports tree before starting a port -- if the project runs
  purecap on FreeBSD, the Linux port will likely be trivial with only
  platform-specific compatibility code needing attention.**
- **Single AP17 fix -- SPT_REUSEARGV disabled on purecap.** The
  `SPT_REUSEARGV` method of `setproctitle()` in
  `openbsd-compat/setproctitle.c` overwrites the contiguous
  `argv+environ` memory region through a single `argv[0]` pointer. On
  CHERI, each argv string has tight capability bounds covering only
  its own allocation, so writing past `argv[0]` traps with
  CHERIBNDERR (0xc). Fix: `#undef SPT_TYPE` / `#define SPT_TYPE
  SPT_NONE` under `__CHERI_PURE_CAPABILITY__` when the original type
  was `SPT_REUSEARGV`. This is a clean feature-disable, not a
  workaround -- the process title feature is non-essential.
  **Reusable lesson: any project using `SPT_REUSEARGV`-style argv
  memory manipulation (overwriting beyond `argv[0]`'s bounds) will
  trip AP17 on CHERI. Grep for `SPT_REUSEARGV` or `__progname_full`
  or manual `argv[0]` overwrites in `setproctitle` implementations.**
- **Autoconf cross-compile with cache variables works smoothly.**
  The standard autotools override set (`ac_cv_sizeof_void_p=16
  ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8`) with
  `--host=aarch64-linux-musl` and the full purecap CC/CFLAGS/LDFLAGS
  produced a working build. OpenSSH's configure is well-behaved with
  cross-compilation -- all host-execution tests have proper cache
  variable fallbacks.
- **m4 timestamp gotcha with git checkout (autoconf, not CHERI).**
  After `git checkout` of the upstream ref, `aclocal.m4` and
  `configure.ac` may have newer timestamps than the pre-generated
  `configure`, causing autoconf to attempt regeneration and fail with
  missing m4 macros. Fix: `touch aclocal.m4 configure.ac configure`
  before running `./configure`. This is a standard autotools-from-git
  issue, not CHERI-specific, but worth documenting because it blocks
  the build with a confusing error.
- **The seccomp sandbox SURVIVES under purecap on Morello-Linux — do not
  downgrade it.** sshd's default `--with-sandbox=seccomp_filter` installs a
  seccomp-bpf syscall allow-list in the privilege-separated child. The pre-port
  worry was that the purecap musl syscall ABI would issue syscalls the allow-list
  rejects, killing the privsep child with SIGSYS and breaking nearly every
  loopback-sshd test. It does **not**: across the whole forking suite the privsep
  children raised **0 SIGSYS**, and the loopback smoke run was clean, so the
  existing allow-list needed no change and no downgrade to `rlimit`/`none`. Keep
  the strongest sandbox; only downgrade if a SIGSYS actually appears in a trace.
- **Build tip: the kernel seccomp/prctl UAPI headers are absent from the musl
  sysroot — add `-idirafter /morello/usr/include` so configure's seccomp probe
  succeeds.** OpenSSH's `configure` compile-tests `<linux/seccomp.h>` and
  `<linux/prctl.h>` (for `PR_SET_NO_NEW_PRIVS`); neither is in `/morello/musl`,
  so without them configure fails the probe with *"seccomp_filter sandbox
  requires PR_SET_NO_NEW_PRIVS"* and would force a sandbox downgrade. Adding
  `-idirafter /morello/usr/include` to CFLAGS makes the probe find them while
  musl's own headers still win (`-idirafter` is searched *after* the sysroot).
  This is the configure-probe instance of the general kernel-UAPI header tip in
  the toolchain index.
- **Test methodology is the whole point of a port like this — a shell
  integration suite needs a per-test, traced, oracle-classified harness.**
  OpenSSH's `regress/` runs via `make tests`, which is **fail-stop** (the first
  crashing test aborts the entire run) and whose default gate never traces
  syscalls. A naive harness therefore counts only a small unit sliver and
  reports a vacuous "0 faults" — exactly how the original port went hollow. The
  honest harness: (1) runs **each test in its own process** under `strace -f`
  (12 file-tests + 89 LTESTS + 11 unit binaries), so one crash cannot mask the
  rest; (2) counts per-test CHERI faults from the traces
  (`si_code=0x[abcd]` + `BUS_ADRALN`); (3) **asserts a nonzero test count**
  (`TOTAL>=100`) so a green-over-zero run cannot pass; (4) classifies every
  residual failure against a **native same-ref oracle** run through the identical
  harness. Here the oracle's failure set was byte-for-byte identical to purecap's,
  proving all residual failures are env/container/libc artifacts, not CHERI bugs.
- **Env-failure caveat: a test path containing `+` perturbs URI and
  forwarding/timing tests.** When run from a git-worktree directory whose name
  contains `+` (e.g. `…/cheri-pit+openssh-portable`), `scp-uri`/`sftp-uri`
  truncate paths at the `+` and some container forwarding/timing tests flake —
  all non-CHERI. These pass from the clean Docker clone path (`/src`, no `+`),
  which is why the shipped-image count is 106/113 where the dev-worktree local
  run measured 101/113. Prefer a `+`-free path, and treat any failure that
  *only* appears in a `+`-containing path as an env artifact, not a port bug.
- **Dependencies build cleanly as purecap** (see the sysroot bullet above):
  OpenSSL 3.6.2 (2 source files, 41-line patch) is documented as its own
  project and zlib needs zero source changes. On this port they are consumed
  pre-built from the sysroot rather than rebuilt inline — simpler and faster
  than a from-source rebuild inside `build.sh` when the purecap libs already
  exist in `/morello/musl`.
- **No new anti-patterns needed.** Every issue encountered maps to
  existing AP entries. This validates the current anti-pattern
  catalog's coverage for well-structured portable C codebases.
- **Reusable lessons:**
  1. Well-written portable C code with no custom allocators, no
     pointer bit-tagging, no union type-puns on pointer fields, and
     no MAP_SHARED usage ports to CHERI with minimal effort. OpenSSH
     (~130K LOC, 1 file changed) joins OpenSSL 3.6.2 (~600K LOC, 2
     files changed) and curl (~300K LOC, 1 file changed) as
     confirmation of this pattern.
  2. `SPT_REUSEARGV` is the first instance of an argv/environ memory
     manipulation pattern triggering AP17. Any portable daemon using
     the same technique (Postfix, Dovecot, PostgreSQL's
     `set_ps_display`, etc.) will need the same disable-on-purecap
     guard.
  3. CheriBSD's base system and ports tree remain the most valuable
     pre-port reference. When a project runs purecap on FreeBSD,
     focus the Linux port effort on platform-specific compatibility
     code (setproctitle, /proc, epoll/kqueue differences) rather
     than core logic.
  4. Building purecap dependencies from source inside the project's
     own build.sh is viable when the deps are themselves trivial
     ports, avoiding the overhead of separate infra/deps scripts.

### PostgreSQL REL_18_4 FULL pg_regress suite (a full working purecap PostgreSQL server)

- **Result**: the **complete upstream `pg_regress` suite** — all 231 tests
  of `src/test/regress/parallel_schedule`, nothing skipped, no
  expected-output file modified anywhere — runs against a real multiuser
  postmaster at **229 ok / 2 not ok with ZERO CHERI faults** (no 0xa, no
  0xc, no 0xd in any backend or auxiliary process), reproducibly from a
  fresh clone in docker on the lean base. 121 files, +4073/-1412 over
  REL_18_4 (`f5cc81719e6…`), at the **same pinned ref** as the boot and
  multiuser milestones — both of which this supersedes. Difficulty
  **Extreme**. Goal metric 73 → 11 → 9 → 2 → 2. The CHERI-fault frontier
  is **exhausted**: the last capability fault of the whole port was
  `LogicalRepWorker.proc = MyProc` (AP40, 0xd), and every remaining
  failure is non-fault.
- **A NON-CHERI REFERENCE BUILD of the same ref, through the identical
  harness, was the single most valuable measurement of the port.** A
  `git worktree` at the pinned ref, native `gcc`, `MAXIMUM_ALIGNOF = 8`,
  same container, same per-test harness → **231/231**. That one number
  retired three whole classes of hand-waving at once: the harness
  contributes zero failures, the container/locale/`--without-*` configure
  set costs zero tests, and the plan shapes and un-`ORDER BY`ed row
  orders are deterministic upstream (so "row order is unspecified" was
  *not* an available excuse). It is also the ground truth for on-disk
  page counts — without it AP66 was effectively undiagnosable. **Build
  the reference early on any port with a large output-comparing suite.**
- **NEW AP66 — MAXALIGN serves two unrelated jobs, and CHERI splits
  them.** Allocator / C-struct / shmem alignment must cover a 16-byte
  capability; tuple and page **layout** alignment need only cover the
  widest *stored* datum (8 — nothing in an on-disk tuple's attribute
  data area is ever a capability). Upstream conflates them because
  `configure` *requires* the equality; a purecap port necessarily breaks
  it, and then every layout site still saying `MAXALIGN` silently
  over-aligns. **No signal of any kind** — no `si_code`, no warning, no
  wrong answer — only ~7% heap and up to **73% index** on-disk bloat,
  surfacing indirectly as changed query plans (page counts feed
  `estimate_rel_size`) and shrunken size limits. Fix: a distinct
  `TUPLE_ALIGNOF`/`TUPALIGN()` for layout, `MAXALIGN` kept for
  allocation, **plus** everything *derived* from tuple layout (planner
  density, TOAST thresholds, per-tuple overhead constants). Caveat that
  bit: accept-thresholds encoding "N items fit on a page" must use
  whatever alignment page items *actually* get — `TUPALIGN`ing
  `BTMaxItemSize` while `PageAddItemExtended` still `MAXALIGN`ed made an
  INSERT succeed whose pivot high key could not then be built, trading a
  rejected INSERT for an unbuildable index (strictly worse), so it was
  deliberately restored.
- **AP59 landmark — a port's own accumulated build-config workarounds
  deserve periodic re-audit.** `ac_cv_alignof_double=16`, carried since
  the boot milestone purely to force `MAXIMUM_ALIGNOF = 16`, was both
  **unnecessary** (`MAXIMUM_ALIGNOF` was already 16 via
  `ALIGNOF_PG_INT128_TYPE`) and **actively wrong**: `ALIGNOF_DOUBLE`
  doubles as the `TYPALIGN_DOUBLE` *storage* alignment, so inflating it
  desynchronised catalog tuple layout from the C structs `GETSTRUCT()`
  casts to. On `Form_pg_sequence`, `seqmax` read at C offset 24 landed in
  tuple padding → 0 and `seqmin` at 32 landed on `seqincrement` → 1,
  producing `MINVALUE (1) must be less than MAXVALUE (0)` bit for bit. It
  was the dominant root cause of **~55 of 71** baseline failures, it
  produced **silent wrong answers**, and it survived both earlier
  milestones because they only ever ran `CREATE SEQUENCE`, never
  `ALTER`. Correct move: derive `MAXIMUM_ALIGNOF` from `sizeof(void *)`
  — what genuinely needs 16 is capability-holding memory, not `double`.
  Upstream's `configure.ac` documents the hazard verbatim.
- **Per-test harness: one runner invocation per test.** `make
  installcheck` scored **64/231** while the true rate was **160/231** — a
  96-test artifact, because one faulting backend resets the shared
  cluster and cascades. Any port whose test runner shares one server
  process across tests needs a per-test harness (one
  `pg_regress --use-existing` per test, schedule order, one persistent
  cluster) *before* the baseline is measured. It also made per-test fault
  attribution exact and let three `CRASH` labels be re-read as one real
  defect plus two victims of a login event trigger left pointing at a
  nonexistent table.
- **Core-PC symbolization: `vaddr = PC - load_bias`.** Computing
  `addr - map_start + file_offset` yields an ELF *file offset*, not the
  vaddr `llvm-symbolizer` wants; on this binary the exec LOAD segment's
  `Offset 0x48e6e0` vs `VirtAddr 0x49e6e0` is a **0x10000 delta**, so
  frames resolved that way symbolized to *plausible but wrong* functions
  and misdirected earlier dispatches. A plausible symbol name is not
  evidence of a correct resolution (see the debugging chapter).
- **Other patterns exercised**: AP12/AP16 (a capability memcpy'd to an
  unaligned `VARDATA_EXTERNAL(p) == p+2` loses its tag *at store time* —
  unrecoverable by any reader; fix = keep the capability in an aligned
  backend-local registry and store a handle), AP50
  (`SIZEOF_DATUM*BITS_PER_BYTE-1` is wrong as an abbreviated-key width
  when `Datum` is `unsigned __intcap` doing 64-bit math — a 127-bit shift
  zeroed the IPv6 family bit; 4 sites plus a 10-byte OOB `memcpy` read of
  a 6-byte `macaddr`), AP04/AP39 (`TYPALIGN_CAP 'p'` for pointer-sized
  by-value types, **kept** rather than removed), AP40 (the last fault).
- **Known Limitations, both honest and both non-correctness**:
  1. `type_sanity` — the test SQL hard-codes `typbyval ⇒ typlen IN
     (1,2,4,8)` and `typalign IN ('c','s','i','d')`, which a 16-byte
     by-value Datum contradicts by construction. Passing needs either
     editing the closed list (prohibited) or declaring a `typlen`
     narrower than the value's real width — rejected **on merit**, since
     `store_att_byval` would then write 8 of 16 bytes and drop a
     capability tag *silently*. Trading a loud failure for a silent one
     to satisfy a hard-coded list is the wrong direction.
  2. `vacuum` — needs 8-byte **page item** alignment (largest indexable
     btree value 2688 vs 2704). The remaining lever is ~90 item-size
     sites across `bufpage` + 6 access methods that must move together
     while ~65 WAL/SLRU/twophase sites must NOT, where one
     misclassification is silent on-disk corruption. Its own change, with
     the reference build as oracle.
- **Reusable lessons:**
  1. **Prove causation, don't infer it.** The plan-shape failures could
     have been "the planner wobbled". Bloating the *reference* build's
     relations to the purecap page counts reproduced the port's "wrong"
     plan byte for byte, including the identical cost `249.40..249.41`.
     One experiment turned five suspected defects into one measured
     root cause.
  2. **Attack by fault class and root cause, not test by test.** 8 of
     the last 9 failures were one defect; 61 of 66 non-crash failures had
     four root causes, one of which accounted for 55.
  3. **A silent defect can outlive every milestone you chose to
     measure.** Both earlier milestones were green *and* the dominant
     defect was already present. Widening scope is what found it —
     budget for a scope-widening re-measure rather than trusting a
     narrow green gate.
  4. **When a "fix" makes a failure move rather than disappear, check
     coherence before shipping it.** The `BTMaxItemSize` change turned a
     rejected INSERT into an accepted INSERT with an unbuildable index —
     a worse state that only the measurement caught.

### PostgreSQL REL_18_4 full-server MULTIUSER milestone (superseded — first purecap PG server to serve concurrent clients)

- **Result**: first CHERI purecap PostgreSQL *server* to run a live
  **multiuser postmaster** — `pg_ctl`-started, "ready to accept
  connections", serving **concurrent** psql sessions (SELECT 1 → 1;
  CREATE/INSERT/count → 2; a second session during a long `pg_sleep`
  session → 2, correct) and **parallel query**, plus a
  **core-datatype pg_regress subset** (19 tests: boolean/char/varchar/
  name/text/int2/int4/int8/float4/float8/oid/bit/numeric/strings/date/
  time/timestamp/interval, TOAST exercised via `strings`, parallel
  aggregate via `numeric`) all PASS, clean `pg_ctl stop` — **0 CHERI
  faults throughout** under strace. 83 files, +3458/-1325 over the
  REL_18_4 baseline (`f5cc81719e6da4cbdb1f797c48b693e91018153a`), at the
  SAME pinned ref as the boot milestone (no upstream version change).
  Difficulty **Extreme**. Extends — and supersedes — the earlier boot
  milestone below via 8 new frontier fixes.
- **Boot milestone (subsumed)**: first purecap PG server to complete
  `initdb` (exit 0, "Success. You can now start the database server")
  **and** boot `postgres --single template1` running `SELECT 1` → "1"
  (int4) with a clean shutdown checkpoint — **0 CHERI faults**. ~76
  files / 27 commits of offset-from-base shmem rework; the multiuser work
  is 8 fixes on top of that.
- **NEW AP65 — flat argv/environ clobber for the process title.** The
  FIRST multiuser frontier: the real postmaster reached "listening on
  Unix socket" but never "ready to accept connections" — every forked
  aux process (checkpointer, bgwriter, walwriter, autovacuum) SIGSEGVed
  immediately (103 forked-child faults, all 0xc CHERIBNDERR in the
  ps-title `snprintf`). `ps_status.c`'s `PS_USE_CLOBBER_ARGV` sets
  `ps_buffer = argv[0]` and writes a title spanning the whole
  argv+environ block *through* `argv[0]`'s capability, which on
  CHERI/musl is bounded to just its own string; bounds are monotonic so
  `argv[0]` cannot be widened. Fix: a `__CHERI_PURE_CAPABILITY__` branch
  selecting the upstream `PS_USE_NONE` mode (ps title is cosmetic, zero
  functional impact). Distinct from AP40 (shmem store, 0xd) and AP58 — a
  purely process-local argv-bounds issue.
- **Parallel-query DSM is a FINITE cluster, not the AP58 unbounded
  tail.** The `numeric` test's parallel aggregate (`ExecGather →
  InitializeParallelDSM`) surfaced a bounded set of shmem-pointer stores,
  all closed with the offset-from-base / `sh_ptr` discipline: the leader
  `PGPROC` + `serializable_xact_handle` in `parallel.c` (store ProcNumber
  / `sh_ptr`, re-derive), the `shm_mq` `mq_sender`/`mq_receiver` PGPROC
  pointers in `shm_mq.c` (→ `sh_ptr`), and the AIO worker-slot latch in
  `method_worker.c` (→ ProcNumber). The fault series `1 → 1 → 1 → 0`
  (each fix uncovered the next store in the *same* call chain, then the
  test went GREEN) is the defining signature of a bounded cluster — the
  AP58 tail would keep surfacing sites with no test ever passing. **The
  AP58 fear was overcome: attack a suspected tail as a finite site set
  first.**
- **AP46 correction — a scalar memcpy into MAP_SHARED does NOT fault.**
  The typcache `SharedRecordTableKey` dshash key is a union whose local
  form is a tagged `TupleDesc` capability; the generic `dshash_memcpy`
  bulk-stored that capability into the DSA → CHERIPERM 0xd. Fix:
  field-by-field copy storing the union as a scalar
  `(dsa_pointer)(ptraddr_t)`. **Do NOT** over-correct by byte-copying
  *pure-scalar* keys on the false premise that any scalar memcpy into
  MAP_SHARED faults — it does not. MAP_SHARED strips only
  `Permit_Store_Cap`; it retains `Permit_Store`, so plain scalars store
  fine (that is exactly why offset-from-base works). Only a copy carrying
  a tagged capability faults.
- **AP22/AP41 — representable range is stricter than bounds (TOAST
  slice).** `heap_fetch_toast_slice` computed the memcpy dest as
  `VARDATA(result) + curchunk*CHUNK - sliceoffset + start`, which
  left-associates to an intermediate `result + curchunk*CHUNK` (~+98 KB)
  that overshot `result`'s 8192-byte allocation and exceeded its
  *representable range*, **irreversibly clearing the tag** even though the
  final address was back in-bounds (net offset 0). Fix: parenthesize the
  integer offset so it folds first and the pointer never overshoots. A
  clean concrete "representable range vs bounds" landmark.
- **io_method=sync is functional parity, not scope reduction (AP58).**
  The worker/io_uring AIO paths have a *different* process perform I/O
  using the submitter's iovec, whose `iov_base` is a data-buffer
  capability that cannot cross the process boundary through StoreCap-less
  shmem (worker faults 0xa CHERITAG in `pg_preadv`). Defaulting
  `io_method=sync` on purecap performs each I/O correctly in the
  requesting backend — identical DB semantics, only the scheduling
  differs (analogous to disabling JIT under purecap). A header change to
  `aio.h` needs a clean rebuild of `guc_tables.o`.
- **Reusable multiuser lessons:**
  1. The FIRST multiuser blocker was not shared memory at all — it was a
     process-local argv-bounds issue (AP65) affecting every forked child.
     When a postmaster starts but never becomes ready and every child
     dies, suspect process-title / argv-clobber code before the shmem
     audit.
  2. A suspected AP58 unbounded tail is worth attacking as a finite,
     ordered site list first: parallel-query DSM closed in three stores
     with the test going green.
  3. Don't byte-copy scalar keys "just in case" — scalars store into
     MAP_SHARED fine; only tagged capabilities fault.

### PostgreSQL REL_18_4 full-server boot milestone (subsumed — historical detail)

- **Result**: first CHERI purecap PostgreSQL *server* to complete
  `initdb` (exit 0, "Success. You can now start the database server")
  **and** boot `postgres --single template1` running `SELECT 1` → "1"
  (int4) with a clean shutdown checkpoint — **0 CHERI faults** on both
  milestones under strace. ~76 files, 27 commits over the REL_18_4
  baseline (`f5cc81719e6da4cbdb1f797c48b693e91018153a`). Scope was
  explicitly the **boot milestone** (initdb + single-user backend); the
  multiuser milestone above extends it. Difficulty **Extreme**.
- **The offset-from-base rework had to cover EVERY shmem pointer
  field, one frontier at a time.** On this CHERI-Linux/musl kernel
  MAP_SHARED cannot carry capabilities at all (AP58, re-probed
  exhaustively — SysV, file-backed regular + tmpfs, PROT_CAP_INVOKE,
  PROT_MAX, tagged-addr prctl, and capability laundering all fail to
  grant STORE_CAP). So the only mechanism is AP40: store an
  integer offset/index in shmem, re-derive `base + offset` from a
  process-local full-perm base. Subsystems converted: dynahash, SLRU,
  lockmgr, procarray, PGPROC (`proc->sem`), backend_status, SISeg,
  autovacuum, twophase, pgstat, syncscan, and AIO.
- **"Unbounded tail" was actually bounded — measure on a CLEAN tree.**
  An earlier whole-subsystem attempt held the runtime fault metric flat
  at ~25 for 11 cycles and looked non-terminating. A disciplined
  **static inventory** of shmem pointer stores (kept in the port's
  `SHMEM-INVENTORY.md`) showed only a handful of structs actually
  remained. Crucially, the earlier "stuck spinlock" PANIC and a bogus
  `0x8a0`-vs-`0x8a8` pgstat offset mismatch were **build artifacts** of
  repeated cross-TU debug instrumentation — they vanished on a full
  `make clean` rebuild (fault count dropped 25 → 1). **Lesson: before
  concluding a per-field conversion is an infinite tail, (a) take a
  static inventory of the remaining pointer stores, and (b) re-measure
  on a clean rebuild — incremental builds with instrumented shared
  headers manufacture phantom layout bugs (see the debugging chapter).**
- **AP59 — `SIZEOF_VOID_P == 8 ? 64 : 1` collapsed the buffer-descriptor
  stride.** `BUFFERDESC_PAD_TO_SIZE` in `buf_internals.h` took the
  `: 1` branch on purecap (`SIZEOF_VOID_P == 16`), collapsing the
  strided `BufferDescPadded` array so every embedded `content_lock`
  landed at a garbage address — a runtime lock corruption with **no
  CHERI si_code** at all. Compiles clean; only a clean-tree runtime
  reproduction plus reading the pad macro found it. Fix: pad to a
  power-of-two that covers `sizeof(BufferDesc)` for the 16-byte pointer
  size, keep the StaticAssert.
- **AP60 — the AIO runtime handle-handout faulted only at first real
  backend I/O.** After every shmem-*init* pointer field was converted
  (so `initdb` / `postgres --boot` passed cleanly), the AIO *runtime*
  path still stored a live `PgAioHandle *` and iovec base into the
  shmem-resident `pgaio_backend_state[MyProcNumber]` during I/O
  acquire — CHERIPERM 0xd, reached only when `postgres --single`
  loaded catalogs. Fix: store the handle *index* and re-derive from the
  process-local `io_handles` base; keep iovec storage process-local.
  **Lesson: a clean bootstrap does NOT prove the shmem-pointer audit is
  complete — audit runtime I/O / handle-handout paths separately from
  init paths.**
- **On-disk format is intentionally purecap-incompatible.** MAXALIGN is
  forced to 16 (`ac_cv_alignof_double=16`, plus the `MAXIMUM_ALIGNOF`
  sed workaround, AP42); the cluster is `initdb`'d fresh. Companion
  patterns confirmed load-bearing again: AP39 (`Datum = uintptr_t`,
  including accepting 8-byte by-value types), AP49 (underaligned Datum
  store/load), AP50 (Datum binary-expression provenance), AP12
  (`ALLOC_MINBITS` 3 → 4).
- **Reusable lessons:**
  1. For a large MAP_SHARED codebase on CHERI-Linux, the *only* viable
     mechanism is offset-from-base (AP40/AP58) — there is no mmap flag
     that makes shared memory carry capabilities. Budget for a
     per-field conversion of every shmem struct.
  2. Take a static inventory of shmem pointer stores early; it converts
     an apparently open-ended tail into a finite, ordered work list.
  3. Re-measure suspected layout/lock-corruption bugs on a clean
     `make clean` rebuild before treating them as real — instrumented
     shared headers desynchronize TUs and fabricate phantom bugs.
  4. A green `--boot` / `initdb` does not clear the runtime I/O paths;
     the last faults live in runtime handle-handout code (AP60), not
     in shmem init.

### Qt Base v6.11.1 lessons (first large C++ framework port — core-only, shared libs, forced `-O1`)

**Scope.** Core-only (`FEATURE_gui=OFF`): libQt6Core plus the native code
generators (moc, rcc, uic), all `EF_AARCH64_CHERI_PURECAP`, shared libraries,
tests ON. **203/213 corelib ctest at `-O1`, 0 CHERI faults.** All 10 residuals
are external toolchain/libc++/musl defects (classified below), with none
fixable in Qt source — the CHERI-fault frontier in Qt itself is exhausted.

**The dominant, framework-defining lesson: a PERVASIVE Morello LLVM 1.9 `-O2`
miscompile.** Qt's `RelWithDebInfo` default is `-O2 -g`, and **69 corelib
tests pass at `-O1` but fail at `-O2`** — spanning the most fundamental types
(`QPoint`, `QString`, `QDate`, `QList`, `QMetaObject`), with a *mix* of silent
wrong values and `-O2`-only CHERIBNDERR (0xc) faults. This is the **pervasive**
form of AP77: unlike the wolfSSL single-function `optnone` pin, the defect is
spread across dozens of unrelated translation units, so per-object/per-function
isolation never converges. The mitigation is to force the whole project to
`-O1` — for Qt via `-DQT_USE_DEFAULT_CMAKE_OPTIMIZATION_FLAGS=ON` plus
`-DCMAKE_*_FLAGS_RELWITHDEBINFO="-O1 -g"` (Qt otherwise substitutes its own
tuned `-O2`/`-O3` flags and ignores the override). Document it loudly in
`build.sh`; it is a toolchain codegen defect to report upstream, not a Qt bug.
See AP77 (isolated-vs-pervasive decision rule) and *index.md → Build System
Tips*.

**Tagged-pointer and capability-tag-preservation patterns (the bulk of the
source work).**
- **`QTaggedPointer` (AP15/AP58):** Qt stores metadata in the low bits of a
  pointer. An intermediate two-field (24-byte) layout *compiled* but broke the
  pointer-slot aliasing the `QProperty` observer list relies on (CHERIBNDERR
  during observer unlink). The correct representation is a **single 16-byte
  capability with the tag in the address component**
  (`__builtin_cheri_address_{get,set}`), which preserves tag + provenance and
  keeps the slot layout. ORing bits into a `quintptr` strips the tag.
- **`std::atomic<struct>` strips the tag (AP15):** the orphaned-connection list
  head was `std::atomic<TaggedSignalVector>` (a struct). A struct-typed
  `std::atomic` is lowered to a 128-bit integer blob on Morello, which strips
  the capability tag on every load/store. Fix: `std::atomic<void*>`, converting
  at the atomic boundary. (`TaggedSignalVector` itself was made
  single-capability.) This cleared ~29 signal/slot tests in one change.
- **Union type-pun of a capability (AP15/AP02):** `QDateTime::Data`
  copy/move/swap punned the `QDateTimePrivate*` capability through an integer
  `ShortData` union member, clearing the tag. Copy/swap the capability member
  directly.
- **`QVersionNumber` SBO byte-pack through `__intcap` (AP02):** the inline
  small-buffer path built its value by shifting bytes into a `quintptr`
  (`unsigned __intcap`, 128-bit on Morello). `__intcap` shift arithmetic is
  **not** a flat 128-bit integer once a shift crosses the 64-bit word boundary,
  so versions with > 7 segments stored garbled bytes and `compare()` returned 0
  for distinct versions. Use the portable byte-array path under purecap. (Same
  family as AP73.)
- **`q_rotate` element-granularity (AP05):** a raw-byte relocation of a buffer
  containing capabilities clears their tags; rotate at element granularity.

**musl / libc++abi runtime shims.**
- **`__cxa_thread_atexit_impl` missing from musl (AP54):** libc++abi references
  it through the PLT; musl provides neither it nor `__cxa_thread_atexit`, so the
  unresolved slot resolves to garbage and the first non-trivial `thread_local`
  destructor jumps to it (CHERITAG). Fix: a weak `__cxa_thread_atexit_impl`
  forwarding to `__cxa_atexit`.
- **`__capability` qualifier leaks into QMetaType names (AP07/AP15):** clang
  renders pointer types in `__PRETTY_FUNCTION__` as `Foo * __capability` on
  purecap; `QTypeNormalizer` copied the qualifier, breaking
  `QMetaType::fromName` / `invokeMethod()` matching against the moc signature.
  Strip it.
- **musl `pthread_getname_np(pthread_self(), …)` returns EFAULT (AP79):** the
  untagged buffer reaches the variadic `prctl`; `%{threadname}` log patterns
  silently dropped the thread name. Use `PR_GET_NAME` directly for the calling
  thread.
- **Undersized default thread stack (AP14/AP70):** musl's ~128 KB default
  overflows the recursive JSON parser (nesting depth 1024) because purecap C
  frames are ~2× larger. `QThread::start` raises the default to
  `512K*(sizeof(void*)/8)` = 1 MB under purecap when no explicit size is set
  (without changing `QThread::stackSize()` reporting). tst_json 596/0.

**Build / toolchain.**
- **16-byte pointer atomics (AP11):** `cmake/FindWrapAtomic.cmake` force-linked
  a nonexistent `-latomic`. The Morello toolchain inlines 128-bit pointer
  atomics (proven via `llvm-nm` at `-O0/-O1/-O2`); probe-gate the link instead.
  Also added `case 16` to `_q_atomicWait`'s fallback size dispatch.
- **Shared-library C++ exceptions (AP54 corollary):** link libc++abi +
  libunwind *statically into executables* (dynamic into `.so`) so exe-local
  `type_info` resolves. See the residuals below for what this does NOT fix.
- **`-femulated-tls`** in the toolchain file to avoid TLSDESC crashes (AP54) —
  Qt uses `thread_local` pervasively; disabling TLS is not an option.

**Residual-failure classification (the triage discipline that closed the
port).** The port reached a *verdict on every one of the 10 residuals*, each
backed by a minimal non-Qt reproducer or a native same-ref oracle — this is
what distinguishes "done" from "stuck at 95%":
- **IN-SCOPE-BLOCKED (toolchain/libc++, 4 tests):** the **shared-library
  exception-RTTI vtable-bounds defect** (AP54 corollary; `__dynamic_cast` /
  `can_catch` load the RTTI header at `[vptr-32]`, out of bounds because the
  Morello vtable cap's base equals its address-point) blocks `tst_qanystringview`
  and both `tst_qthread` sub-failures whose `type_info` lives in a shared Qt lib
  — the static-into-exe mitigation only covers exe-local `type_info`; repro
  `_work/qtbase/repro/exc.cpp`. `tst_qmap` is AP69 stack-capability bounds inside
  libc++ `__tree::destroy` — the fix lives in libc++, not Qt.
- **OUT-OF-SCOPE (6 tests):** **NEW AP80** — musl mallocng cannot `free()` a
  ≥ 4 GiB allocation (32-bit group-offset field; `free(malloc(2^32))` faults
  CHERITAG `si_addr=0x20` inside `get_meta`, no Qt on the stack; repro
  `_work/qtbase/repro/musl-free-4gib.c`); 4 bigdata tests. Plus
  `tst_qlatin1stringmatcher` (fails the native same-ref oracle too —
  pre-existing upstream), `tst_qpluginloader` (corrupt-ELF error-string
  wording, not a fault), and `tst_qsharedmemory` (environmental `/dev/shm` key
  collision — the POSIX shm path runs with 0 CHERI faults and stores no
  capability; proven by a minimal non-Qt repro).

**Reusable lessons.**
1. For a large C++ framework, budget first for the **pervasive `-O2`
   miscompile**: build at `-O1` project-wide before chasing per-test faults,
   or you will mis-triage 69 toolchain miscompiles as CHERI source bugs.
2. On Morello, `std::atomic<SomeStruct>` **strips capability tags** — any
   atomic that must carry a pointer has to be `std::atomic<void*>` (or the
   pointer type), converting at the boundary. Grep for struct-typed atomics
   that hold pointers.
3. `quintptr`/`uintptr_t` is `unsigned __intcap`: it is **not** a flat 128-bit
   integer under shift/accumulate arithmetic across the 64-bit word. Any SBO
   byte-pack through it drops or garbles bytes ≥ index 8 (AP02/AP73).
4. **Reach a verdict on every residual** with a minimal non-Qt reproducer or a
   native same-ref oracle. The qtbase residuals were all external
   toolchain/libc++/musl defects; proving that (rather than grinding) is the
   correct termination for a framework this large.

### jemalloc 5.4.0 lessons (first standalone memory-allocator port — faithful spatial safety, dependency provider)

- **Result:** `libjemalloc.a` + `libjemalloc.so.2` (both `EF_AARCH64_CHERI_PURECAP`),
  +409/-60 across 24 source files, **146/146 real tests passing, 0 CHERI
  faults**, with **bounds narrowing SHIPPED** — a faithful purecap allocator,
  not merely a functional one. `kind: library` with `install.sh`, so downstream
  purecap ports link it via `build-dep.sh jemalloc`. Difficulty **Medium**
  (matches the CheriBSD prior-art estimate of ~116 LoC; ISMM 2023).
- **The dominant anti-pattern in an allocator is AP59/AP68 — pointer *storage*
  width used as a proxy for the *value* (`size_t`/VA) width — and its worst form
  is a HANG, not a crash.** Under purecap `LG_SIZEOF_PTR==4` (16-byte capability)
  while `size_t` stays 8 bytes and the VA stays 48-bit. jemalloc keys dozens of
  derivations on `LG_SIZEOF_PTR`: `SC_PTR_BITS`/`SC_LARGE_MAXCLASS` taken as 128
  sent the size-class construction loop toward `2**126`, a **whole-allocator
  init hang before `main()`**; `ffs_zu`/`fls_zu` `#error`'d; the prng did a
  128-bit shift on a 64-bit state (UB); the `JEMALLOC_ATOMIC_U64` gate disabled
  native 64-bit atomics; and integration-test strides `(alignment >>
  (LG_SIZEOF_PTR-1))-1` underflowed to 0 → 99%-CPU test hangs. Fix with a
  **value-width split**: route `LG_SIZEOF_PTR==4` to the existing 64-bit-`size_t`
  branch in library headers, pass literal `3` to `size_classes()` in `sc.c`, and
  add a test-side `TEST_LG_SIZEOF_WORD`. See AP59 (full site inventory) and AP68.
- **Key guards on the CONFIG macro, not the CHERI predefine (build-system
  trap).** jemalloc's Makefile runs a per-object `-MM` dependency pass that
  invokes clang **without** the purecap target flags, so `__CHERI_PURE_CAPABILITY__`
  is undefined there. `#error`/`#if` guards first keyed on it fired spuriously
  during `-MM` and failed the build; re-keying on `LG_SIZEOF_PTR==4`
  (target-independent, config-generated) fixed it. See the Build System Tips.
- **NEW AP84 — musl/Morello TLS-image +16 defect.** A 16-byte-aligned
  `__thread tsd_t`'s runtime TLS image is shifted +16 vs its compile-time
  `.tdata`, so the first `malloc` read a neighbour field for `tsd->arena` and
  CHERITAG-faulted. Proven with a standalone ~20-line `__thread`-struct
  reproducer (static/dynamic/initial-exec all affected). Fix: `force_tls=0`
  selects jemalloc's pthread-`getspecific` generic TSD backend (a first-class
  upstream TLS-less mode). A musl libc defect in the AP79/AP80 family.
- **NEW AP85 — faithful narrowing vs `xallocx` in-place growth.** Narrowing
  returns tight caps; CHERI caps are monotonic and `xallocx` returns only a
  `size_t`, so it can never hand back a wider cap. Resolution: make `xallocx`
  **decline** in-place growth under purecap (callers fall back to `rallocx`,
  which mints a fresh re-narrowed cap); shrink/same-size still work. The suite's
  own tests already do this fallback, so **zero test weakening** was needed.
  Inherent (CheriBSD hits it too) — documented as a known limitation.
- **AP62 retain was silently OFF under purecap** (gated on `LG_SIZEOF_PTR==3`),
  so jemalloc `munmap`'d coalesced extents; cross-/sub-reservation `munmap`
  fails ERESERVATION under PCuABI → extent corruption → CHERIBNDERR. Enable
  retain for `LG_SIZEOF_PTR==4` (purges via `madvise(MADV_DONTNEED)`), and
  `--disable-dss` because musl/PCuABI `brk` is ENOSYS.
- **AP50 was a real allocator correctness bug, not just a warning.**
  `edata_cmp_summary_encode` OR'd `sn<<64 | addr` where `addr` is a
  capability-typed `uintptr_t`; the capability operand dominated the OR and
  **dropped the serial number**, so first-fit/exact-fit chose the wrong extent.
  Exposed by `test/unit/eset` + the native oracle. Cast `addr` to `(uint64_t)`.
- **Narrowing done AP56-safe:** narrow at the public mint points only
  (`!is_internal`), to the **usable size-class size**, and let `free`/`realloc`
  resolve by rtree **address** (unchanged by narrowing). Narrowing then correctly
  exposed a genuine latent one-past-the-nul read in the test JSON tokenizer
  (AP17) and an alignment-`<16` test bug (AP12).
- **Always build a native same-ref oracle for an allocator.** The glibc oracle
  (112/0/27 through the identical harness) distinguished CHERI-induced fails from
  the musl-vs-glibc platform confound — e.g. `extent_dss` passes on glibc only
  because glibc has a working `brk`; under musl it is an honest skip, not a CHERI
  bug.
- **Known limitations (documented, not faults):** the Huge Page Allocator is
  disabled under purecap because `hpa_supported()` keys on `LG_SIZEOF_PTR!=3`
  (an AP59 proxy; HPA is opt-in/off-by-default), and `xallocx` in-place growth
  is unavailable (AP85).

### SQLite 3.53.2 reopen lessons (full `testfixture` + upstream TCL suite — double port, hollow-port reopen)

- **The hollow port that looked easy.** The prior "completed" SQLite recipe was a 3-block
  heredoc SQL smoke harness that built only `sqlite3` from the amalgamation and never ran the
  real suite. The genuine test target is `testfixture` — a C binary that **links libtcl and
  compiles ~50 `src/test*.c` test-glue files** the amalgamation-only build never touched.
  Building it exposed a far larger CHERI surface and turned a "Low, 3-file" port into a
  **Very High double port** (purecap Tcl 8.6 first, then SQLite). Lesson: a test harness that
  doesn't build and run the project's *own* suite is not a port — grep the recipe's `test.sh`
  for the real runner before trusting a "completed" status.
- **AP81 is the dominant hazard, and the fix is a reusable registry.** On this null-DDC target
  a pointer cannot be rebuilt from a bare integer. `testfixture` round-trips object pointers as
  `"%p"` hex **strings** between TCL and C, which is AP81 at scale. The fix was an
  address→capability **provenance registry** in `src/test1.c`: producers register the live
  capability at stringify time; consumers look it up (exact match, plus a bounds-containment
  scan that re-derives interior pointers via `cheri_address_set`) instead of rebuilding from the
  integer. Documented as the reusable pattern under AP81 — applicable to any harness/interpreter
  that passes pointers as decimal/hex text. Watch for the uppercase-hex gotcha: SQLite's `"%p"`
  emits **uppercase** A–F, and a lowercase-only parser (`test_malloc.c hexToInt`) silently
  rejected every pointer, cascading into a memory-accounting failure (`memsubsys2`).
- **A clean compile hides runtime CHERI bugs.** The full double build compiled with the complete
  `-Wcheri-*` set and **zero** warnings; every runtime fix (AP59 printf, AP16 build.c, AP81
  registry, AP37 Tcl) surfaced only under the suite. The AP50 `&15` masks likewise emitted no
  `-Wcheri-provenance` and produced no runtime fault — verified-clean, no fix, no suppression.
- **Port the test-harness dependency inline, not in the app patch.** Purecap Tcl 8.6 needed its
  own AP37 alignment fixes (`TCL_ALIGN`, TEBC `initTosPtr`); these live in a grep-guarded inline
  block in `build.sh`, keeping `cherilinux.patch` scoped to SQLite source only. The build
  decouples the two Tcl roles: a **host** tclsh ≥ 8.5 for codegen (`--with-tclsh`) vs the
  **purecap** `tclConfig.sh` for the testfixture link (`--with-tcl`). SQLite 3.49+ uses
  **autosetup**, not classic autoconf.
- **Build-dependency reproducibility.** `testfixture` links `ext/misc/zipfile.c`, which
  `#include <zlib.h>`. The scratch build only worked because the dev sysroot already had zlib;
  the shippable Dockerfile had to add the zlib library port (`project.yaml deps: [zlib]` +
  `RUN /opt/cheri-deps/build-dep.sh zlib`). Always re-derive deps against the lean base, not the
  dev sysroot.
- **Resource-BOUNDING a huge suite is not scope reduction.** The full suite (~1.02M assertions)
  was run on a 4-CPU / 15-GiB / no-swap box by making `test.sh` run **strictly serial** with
  `nice -n 15 ionice -c3`, a per-process `ulimit -v` (10 GiB) + `ulimit -n 1024`, and a per-file
  `timeout` — same tests, just capped so one runaway can't OOM the machine. A file killed by a
  cap is **recorded** (`.testrun/resource-limited.txt`), never silently dropped. Two tests that
  initially failed the caps (`bigsort` needs ≥ 8 GiB; `misc7` deliberately exhausts fds under a
  1 M `RLIMIT_NOFILE`) were FIXED by correcting the caps (10-GiB vmem, `ulimit -n 1024`) — not
  deselected. Distinguish this from prohibited scope reduction.
- **Run the suite non-root.** SQLite has run-as-root privilege tests (chmod/readonly database)
  that root bypasses; ~26 "failures" were pure root artifacts (they fail the native oracle
  identically — `temptable` even prints "rerun this test as an unprivileged user"). `test.sh`
  drops to an unprivileged user via `setpriv`, clearing all 26.
- **The native same-ref oracle classifies the residual floor.** After 0 CHERI faults, the
  remaining failures are all oracle-proven **non-CHERI** and correct purecap behavior: tests
  that hard-code 8-byte-pointer constants diverge because 16-byte capabilities make structures
  genuinely bigger — memory-accounting (`dbstatus`, `memsubsys1`) and allocation-footprint OOM
  boundaries (`exprfault2`, `intckfault`, which fail only at the final malloc-injection with no
  fault injected). These are not pointer-safety bugs and are not fixable without faking output;
  document them, do not edit, and do not deselect (omitting would drop tens of thousands of
  passing assertions). Only genuine musl-libc defects were deselected: `wal64k`/`mmap1` fault
  CHERIPERM 100% inside musl `alloc_slot`/`malloc_aligned` on an ordinary `malloc` — a mallocng
  purecap defect (same family as the redis/zstd musl precedents; report upstream).

## Autoconf / Configure Overrides

Essential cache variable overrides for Morello SDK:
```bash
ac_cv_sizeof_void_p=16
ac_cv_sizeof_long=8
ac_cv_sizeof_size_t=8
ac_cv_header_execinfo_h=no
```

## Script Conventions

```bash
#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LOGFILE="$SCRIPT_DIR/{target}-{phase}.log"
exec > >(tee -a "$LOGFILE") 2>&1
```

- `git apply cherilinux.patch` (not `patch -p1`)
- `grep -q` sentinel checks for idempotency
- `make -j$(nproc)` for parallel builds

## References

- [CHERI C/C++ Programming Guide](https://www.cl.cam.ac.uk/techreports/UCAM-CL-TR-947.pdf)
- [CTSRD-CHERI cheri-c-examples](https://github.com/CTSRD-CHERI/cheri-c-examples)
- [CheriBSD ports](https://github.com/CTSRD-CHERI/cheribsd-ports)
