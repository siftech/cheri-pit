---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: a05f34973e6c4bb629d018f7cb51487be1c904d8
version: 8.20.0
upstream_repo: https://github.com/curl/curl.git
difficulty: "medium"
cross_compile: false
last_agent: "cheri-scribe"
build_fixer_dispatches: 1
test_fixer_dispatches: 1
finalizer_dispatches: 1
convergence:
  build:
    series: [0]
    last_dispatch: 1
  test:
    series: [0]
    last_dispatch: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
  binaries_verified: 4
test:
  passing: 1527
  total: 1527
  faults: 0
---

# curl CHERI Linux Port — Working Notes

## Reopen Scope (2026-11-10)
This port is being **reopened and scope-expanded**. The originally-committed recipe (status:
completed, difficulty: trivial) was a **hollow HTTP-only static build**: all TLS and compression
disabled (no OpenSSL, no zlib, no nghttp2, no c-ares) and only 13 of curl's ~2000+ tests ran.
The memory audit flagged it hollow.

This reopen rebuilds curl **comprehensively**:
- **OpenSSL TLS** + **zlib compression** enabled (providers exist via `infra/deps/build-dep.sh`).
- The **real `runtests.pl` suite**, gated by a **strace CHERI-fault check** and a **native
  same-ref oracle** (classify CHERI faults vs. pre-existing/upstream failures).
- nghttp2 (HTTP/2) and c-ares (async DNS) have **no provider yet** — out of scope unless a
  provider is added.

The pinned ref is **unchanged** (`a05f34973e6c4bb629d018f7cb51487be1c904d8`, curl 8.20.0), so the
existing AP01 baseline in `lib/mprintf.c` is retained. The HTTP-only decisions recorded below
(Architectural Decisions, User Decisions) are **superseded** by this comprehensive scope and will
be revised by the scout/planner for this reopen.

## Project Info
- **Upstream repo**: https://github.com/curl/curl.git
- **Pinned ref / version**: a05f34973e6c4bb629d018f7cb51487be1c904d8 (tag: curl-8_20_0)
- **Build system**: CMake (primary, 92KB CMakeLists.txt); Autoconf (alternative)
- **Source layout**: lib/ (libcurl, ~120K lines), src/ (CLI tool), include/curl/ (public headers), tests/ (test suite)
- **Test suite**: Custom Perl-based (runtests.pl) with protocol test servers (HTTP, FTP, etc.)
- **Test framework**: Perl (runtests.pl)
- **Test runner command**: `perl tests/runtests.pl`
- **Smoke test** (must exercise EVERY enabled module, per MEMORY smoke-gate-hollow lesson): `./src/curl --version` (expect `OpenSSL/3.x` + `zlib` + `aarch64-linux-musl_purecap` in output) plus local-server exercises of HTTP/FTP/IMAP/POP3/SMTP + an HTTPS (stunnel) + a gzip path
- **Binary under test**: `build/src/curl` (static CLI). `servers` bundle at `build/tests/server/servers`.
- **Dependencies (comprehensive reopen scope)**: ENABLE OpenSSL TLS + zlib (both already purecap-static in `/morello/musl`, providers `infra/deps/build-dep.sh {openssl,zlib}`, repo ports `projects/openssl/` + `projects/zlib/`); keep OFF (no provider): nghttp2/HTTP2, c-ares, brotli, zstd, libssh2, libpsl, gsasl/GSSAPI, LDAP, libbacktrace (musl-incompatible, CURLDEBUG off)
- **No dlopen/dlsym**: All backends are compile-time linked (no AP08/AP54 from curl)
- **No inline assembly issues**: easy_lock.h asm is correctly arch-guarded (not AP10)
- **Cross-compilation**: CMake toolchain file (purecap); native mode here (Morello host runs purecap test servers)
- **Difficulty (comprehensive)**: UNDER REASSESSMENT by planner. Source side is LOW (curl near CHERI-clean per prior art + scan: 2 real warning-only fixes); the real work is runtime CHERI-fault coverage across newly-enabled TLS/protocol paths + the real runtests.pl suite. (Prior HTTP-only rating "trivial" is SUPERSEDED.)
- **Existing CHERI patches / awareness**: None in curl source (no `__CHERI__`, `__CHERI_PURE_CAPABILITY__`, `cheriintrin.h`, `ptraddr_t`, `cheri_*`). See "Existing CHERI Work (prior art)" below.

## Existing CHERI Work (prior art)
<!-- From Phase 1 research scout (curl-scout-research.md) -->
- **Headline: curl is near CHERI-clean at the source level.** Mainline cheribuild
  (`CTSRD-CHERI/cheribuild` → `pycheribuild/projects/cross/curl.py`) builds curl purecap for
  Morello/CheriBSD with **no CHERI source patches** — only configure flags + `autoreconf -fi`. No
  curl-specific CHERI source patch found anywhere (CTSRD-CHERI, CheriBSD ports) → no reusable diff,
  but the *absence* is itself the key signal. Treat as prior-art hint, not a guarantee — verify via
  our own preflight/triage. (NB: CheriBSD = FreeBSD libc; build-system glue differs, but source-level
  CHERI fixes transfer; our target is CHERI-Linux + Morello + musl via `/morello/llvm`.)
- **Transferable cheribuild config**: TLS via `--with-openssl`; `--without-libpsl`;
  `--with-ca-path=/etc/ssl/certs` (cross builds disable CA auto-detect); `autoreconf -fi` first.
  Do NOT copy `-femulated-tls` (obsolete CheriBSD TLS-ABI workaround; Morello LLVM TLS is supported).
  zlib not flagged in the recipe (relied on CheriBSD base) — we handle zlib ourselves.
- **Deps already ported in THIS repo (link, don't re-port)**: `projects/openssl/` (MAXIMAL: QUIC +
  shared + AF_ALG + KTLS, 4531/4531 tests 0 faults) and `projects/zlib/` (static-only), both
  `kind: library, status: ported`, self-registering providers. Also `projects/wolfssl/` (ported) —
  fallback only; hint requires OpenSSL. The whole TLS stack must be purecap (no mixing non-cap libssl
  with cap curl) — satisfied by linking our purecap openssl static libs.
- **runtests.pl under purecap: prior art is thin** — no direct reports found. Structural risks flagged:
  the C test servers (sws/sockfilt/tftpd/rtspd…) are purecap and could surface the same cap bugs as
  curl (must build purecap); stunnel/perl/nghttpx run native, missing ones skip tests (not CHERI
  failures); expect many auto-skips → the native same-ref oracle must classify skip-vs-fault.
- **Sources**: cheribuild curl.py; CheriBSD 26.07 release notes (OpenSSL purecap asm); Linaro
  linux-morello-distros purecap OpenSSL recipe; Arm Morello forum threads. (Full URLs in
  `_work/curl/curl-scout-research.md`.)

## Dependency Assessment
Resolved by Phase 1 scouts (comprehensive reopen). OpenSSL + zlib are ALREADY purecap-static in the
dev sysroot `/morello/musl` (`libssl.a`/`libcrypto.a`/`libz.a` members verified
`EF_AARCH64_CHERI_PURECAP`); the lean `cheri-linux` base may lack them, so the Dockerfile installs
them via providers. Both are also committed repo ports (`kind: library, status: ported`).

| Dependency | In sysroot (purecap)? | Provider | Can disable? | Strategy |
|------------|-----------------------|----------|--------------|----------|
| OpenSSL 3.6.2 | YES (libssl.a + libcrypto.a, STATIC only) | `infra/deps/build-dep.sh openssl` → `projects/openssl/` (MAXIMAL port, 4531/4531, 0 faults) | — (ENABLE: hint requires TLS) | `CURL_USE_OPENSSL=ON OPENSSL_USE_STATIC_LIBS=ON OPENSSL_ROOT_DIR=/morello/musl` |
| zlib | YES (libz.a, STATIC only) | `infra/deps/build-dep.sh zlib` → `projects/zlib/` (static-only port) | — (ENABLE) | `CURL_ZLIB=ON` (+ `ZLIB_USE_STATIC_LIBS=ON` if needed) |
| nghttp2 (HTTP/2) | NO | **none** | Yes | Keep `USE_NGHTTP2=OFF` → ~18 HTTP/2 + 10 http/2-feature tests auto-skip |
| c-ares (async DNS) | NO | **none** | Yes | Keep `ENABLE_ARES=OFF` → threaded resolver |
| brotli / zstd / libssh2 / libpsl / gsasl / GSSAPI | NO | none | Yes | Keep OFF (SFTP/SCP/brotli tests auto-skip) |
| libbacktrace | NO (musl-incompatible) | none | Yes | Keep `ENABLE_CURLDEBUG=OFF` |

### Host-side test-harness tools (NOT purecap — run native on host)
- **perl** — present (`/usr/bin/perl`); only core modules used (Cwd, Digest::*, IO::Socket, POSIX, Time::HiRes…).
- **stunnel** — **MISSING** on this box; **REQUIRED for HTTPS/FTPS tests** (secureserver.pl wraps sws with stunnel). Dockerfile must `apt-get install stunnel4` or the ~139 SSL tests silently skip → hollow TLS again. Highest-value harness dep.
- **openssl CLI** — present; used by `tests/certs/genserv.pl` to generate test CA/server certs at test time.
- **nghttpx/nghttpd** — MISSING (out of scope, no HTTP/2).
- **impacket** (Python) — only for SMB server tests; optional, skips without it.

## Recommended Configure Flags
Comprehensive reopen (HTTP-only flags below are SUPERSEDED). Build system: CMake + purecap toolchain file.
Flip the prior hollow `HTTP_ONLY=ON / CURL_ENABLE_SSL=OFF / CURL_ZLIB=OFF` to:
- **Remove `-DHTTP_ONLY=ON`** → enables FTP/IMAP/POP3/SMTP/TFTP/DICT/TELNET/FILE/MQTT (all served by local pure-Perl/`servers` servers, no extra deps).
- `-DCURL_ENABLE_SSL=ON -DCURL_USE_OPENSSL=ON -DOPENSSL_USE_STATIC_LIBS=ON -DOPENSSL_ROOT_DIR=/morello/musl`
- `-DCURL_ZLIB=ON` (+ `-DZLIB_USE_STATIC_LIBS=ON` if needed; sysroot find mode already LIBRARY=ONLY)
- Keep OFF (no provider): `USE_NGHTTP2=OFF, ENABLE_ARES=OFF, CURL_BROTLI=OFF, CURL_ZSTD=OFF, CURL_USE_LIBSSH2/LIBSSH=OFF, CURL_USE_LIBPSL=OFF, CURL_USE_GSASL/GSSAPI=OFF, CURL_DISABLE_LDAP=ON, LDAPS=OFF, ENABLE_CURLDEBUG=OFF`.
- Keep `BUILD_TESTING=ON, BUILD_SHARED_LIBS=OFF` (static), `CURL_WERROR=OFF`.
- After the main build, still build the `servers` bundle: `cmake --build build --target servers` (output `build/tests/server/servers`).
- Prior-art (cheribuild) autoconf equivalents, if autoconf path used: `--with-openssl=/morello/musl --with-zlib --without-libpsl --with-ca-path=/etc/ssl/certs`, `autoreconf -fi` first. Do NOT copy `-femulated-tls` (obsolete CheriBSD workaround).

## Anti-Pattern Scan Results
**SUPERSEDED:** the HTTP-only-subset scan below (4 AP23 sites + 1 union + libbacktrace note) is kept
for provenance but replaced by the comprehensive whole-`lib/`+`src/` scan (OpenSSL + zlib + HTTP2 in
scope) in the table that follows it.

_Prior HTTP-only scan (superseded):_
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| lib/asyn.h:254 | `char hostname[1]` flexible array | C89 flexible array [1] | AP23 |
| lib/hsts.h:41 | `char host[1]` flexible array | C89 flexible array [1] | AP23 |
| lib/dnscache.h:53 | `char hostname[1]` flexible array | C89 flexible array [1] | AP23 |
| lib/http.h:209 | `char method[1]` flexible array | C89 flexible array [1] | AP23 |
| lib/mprintf.c:102 | Union with `void *ptr` and numeric members | Union type-pun (discriminated) | AP02 |
| lib/memdebug.c:35-169 | `<backtrace.h>` / libbacktrace usage | musl incompatibility (debug-only) | N/A |

_Comprehensive scan (Phase 1 reopen — authoritative):_

CHERI support check: NO existing CHERI awareness anywhere. `CURL_UNCONST` macro (curl_setup.h:866)
round-trips through `uintptr_t` (16-byte cap) — CHERI-SAFE (would be AP04 if it used `unsigned long`).
No AP10/AP08/AP54/AP59/AP15/AP39/AP48. OpenSSL glue (lib/vtls/openssl.c), zlib glue
(lib/content_encoding.c), http2.c all re-scanned CHERI-CLEAN.

| File:line | Pattern Found | Category | AP ID | Scope / severity |
|-----------|--------------|----------|-------|------------------|
| lib/mprintf.c:930 | `size_t num = (size_t)ptr;` in `out_pointer()` — truncates cap to 8-byte addr | ptr→int truncation for `%p` | AP01/AP07 | CORE, always compiled — **must fix in patch** (warning-only, display correct) |
| lib/formdata.c:313 | `form_int_arg`: `(t)(uintptr_t)avalue` narrows cap addr to long/int | ptr→int narrowing (legacy form ABI) | AP01-class | In scope unless `--disable-form-api` — warning-only, low severity |
| lib/mprintf.c:100-109 | `union { const char*str; void*ptr; int64_t nums; ... }` | Union, TYPE-DISCRIMINATED by `type` | AP02 | CORE — **benign** (each slot same-type read/write, 16-byte union, no punning); no change expected |
| lib/bufq.h:39, hash.h:50, headers.h:36, http.h:209, conncache.c:66, dnscache.h:53, cf-dns.c:50, asyn.h:254, asyn-thrdd.c:124, socks.c:112 | `char/uint8_t X[1]` C89 struct-hack flexible arrays (CORE) | C89 `[1]` flexible array | AP23 | WIDESPREAD; runtime risk ONLY if `-cheri-bounds=subobject` enabled — with default conservative bounds these do NOT fault (no-op) |
| src/var.h:32, lib/smb.c:178, lib/vquic/curl_quiche.c:1228 | `char X[1]` flexible arrays (CONDITIONAL: tool/SMB/QUIC) | C89 `[1]` flexible array | AP23 | Out of scope unless those features enabled (QUIC is out of scope) |
| lib/memdebug.c:343,378; src/tool_cfgable.c:286,297 | `(void*)((char*)ptr - offsetof(...))` container_of back-pointer | offsetof back-pointer (char* arith, provenance-safe) | AP18/AP25 | DEBUG-only (CURLDEBUG); low risk — pointer has full malloc bounds, stays in-bounds |
| lib/memdebug.c:35-169 | `<backtrace.h>` / libbacktrace usage | musl incompatibility (debug-only) | N/A | Keep CURLDEBUG OFF |

## Active Anti-Patterns
Re-baselined for the comprehensive reopen. UPDATE (Phase 5 complete, 2026-11-10): the status column
now reflects the scratch tree through BOTH the build-fixer (CHERI-WIP f2be7c4: AP01 re-applied in
lib/mprintf.c + AP01-class fix in tests/libtest/lib650.c; verify-build.sh VERDICT: SUCCESS, 9/9
checks, 0 CHERI warnings) AND the test-fixer (CHERI-WIP 809db8d: AP81 ×5 in tests/server + unit3214
CHERI-ABI budgets; verify-test.sh VERDICT: SUCCESS, 1527/1527, 0 CHERI faults whole-suite). All
active CHERI anti-patterns are RESOLVED; the remaining rows are dormant/benign/out-of-scope.

| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01/AP07 | lib/mprintf.c:930 | RESOLVED (2026-11-10) | Fixed: `(size_t)__builtin_cheri_address_get(ptr)` under `__CHERI_PURE_CAPABILITY__` in `out_pointer()`. Build-fixer dispatch 1. |
| AP01-class | lib/formdata.c:313 | NO ACTION (no warning) | `form_int_arg` `(t)(uintptr_t)avalue` already routes through `uintptr_t` (capability-carrying) — emits NO CHERI warning in this build config (confirmed by triage + build-fixer). No change made (would be unnecessary churn). |
| AP01-class | tests/libtest/lib650.c:92 | RESOLVED (2026-11-10) | Legacy form-array ABI stored an int length into a `char *` slot via `(char *)(size_t)contentlength` → `-Wcheri-capability-misuse`. Fixed: route through `uintptr_t` under `__CHERI_PURE_CAPABILITY__`. Read back as integer by form_int_arg, never dereferenced. Build-fixer dispatch 1. |
| AP86 (reclassified from AP81, Phase 8) | tests/server/{util.c:807, sws.c:2189, rtspd.c:1148, dnsd.c:870, tftpd.c:1153} | RESOLVED (2026-11-10, Phase 5) | Purecap IPv6 test-server startup crash (SEGV_CPERR). Struct-copy `X.sa6.sin6_addr = in6addr_any;` from the musl const global `in6addr_any`, which resolves to an UNTAGGED capability on this NULL-DDC Morello-Linux target → `memcpy` tag-fault. Fixed with a guarded explicit field `memset` (identical to all-zero in6addr_any). 5 near-identical copy-paste sites, all resolved; NOT an architectural wall. Whole-suite strace fault surface 8→0. **AP86** (reading a libc const global aggregate whose static capability image is untagged under NULL-DDC) is the authoritative id coined by the Phase 8 guide-updater; these sites were provisionally AP81 during Phase 5 (AP81 requires an int round-trip, which this fault has none of). |
| CHERI-ABI | tests/unit/unit3214.c | RESOLVED (2026-11-10, Phase 5) | `struct size checks` — purecap-only failure (NOT a capability fault; clean exit). MAX_* struct-size budgets assumed 8-byte pointers; 16-byte capabilities inflate pointer-bearing structs. Made budgets capability-ABI-aware under `__CHERI_PURE_CAPABILITY__`. |
| AP02 | lib/mprintf.c:100-109 | benign (no change) | Type-discriminated union (tag field `type`); each slot same-type read/write, 16-byte union — no tag destruction, no warning. Reviewed, keep as-is. |
| AP23 | CORE: bufq.h:39, hash.h:50, headers.h:36, http.h:209, conncache.c:66, dnscache.h:53, cf-dns.c:50, asyn.h:254, asyn-thrdd.c:124, socks.c:112 | dormant | C89 `[1]` struct-hack flexible arrays (char/uint8_t only). Faults ONLY with `-cheri-bounds=subobject`; default conservative bounds → no-op. Act only if subobject bounds enabled. |
| AP23 (conditional) | src/var.h:32, lib/smb.c:178, lib/vquic/curl_quiche.c:1228 | out-of-scope | Only compiled with tool-vars / SMB / QUIC (QUIC out of scope). |
| AP18/AP25 | lib/memdebug.c:343,378; src/tool_cfgable.c:286,297 | dormant (debug-only) | `offsetof` container_of back-pointers via char* arith (provenance-safe, full malloc bounds). Only compiled with CURLDEBUG (kept OFF). |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
- Phase 4: cheri-triage dispatched, build succeeded on first attempt. No build-fixer dispatch needed.
- verify-build.sh: 8/8 checks pass, VERDICT: SUCCESS
- Binary at build/src/curl verified with EF_AARCH64_CHERI_PURECAP
- Phase 5: cheri-test-fixer dispatched (test_fixer_dispatches: 1). verify-test.sh VERDICT: SUCCESS, CHERI_PIT_TESTS 1527/1527, METRIC_TEST_GOAL 0. Full `runtests.pl` suite: 1962 considered, 1527 executed, 1518 passed, 9 failing (ALL oracle-allowlisted pre-existing, non-CHERI), 0 CHERI faults across the whole suite. Source fixes required: AP81 ×5 (tests/server IPv6 in6addr_any) + unit3214 CHERI-ABI struct-size budgets. (The earlier "13/13, no source modifications" note was the prior hollow HTTP-only run — superseded.)

## Architectural Decisions
<!-- Record every decision and why -->
> **[SUPERSEDED 2026-11-10 by comprehensive reopen]** The HTTP-only architectural decisions below
> were made for the prior hollow port and no longer hold. The reopen ENABLES OpenSSL TLS + zlib
> (purecap-static deps already available via providers), runs the REAL runtests.pl suite (1968 test
> definitions, not 13), and will re-record its decisions after the Phase 2-3 planner pass. Retained
> below for provenance only — do not act on them.

- **HTTP-only static build**: All optional dependencies disabled to produce a minimal, self-contained purecap binary. This avoids the need for purecap builds of OpenSSL, zlib, nghttp2, and c-ares.
- **CMake over Autoconf**: CMake was chosen as the build system because it supports toolchain files natively, simplifying CHERI purecap cross-compilation.
- **Dormant anti-patterns left unfixed**: AP23 (C89 flexible arrays) and AP02 (discriminated union) exist in source but produce no warnings or runtime faults in the HTTP-only configuration. Fixing them would be unnecessary churn for this build scope.
- **Single source fix (AP01)**: cherilinux.patch contains 1 file change (lib/mprintf.c, 4 insertions) -- the `(size_t)ptr` cast in `out_pointer()` was replaced with `__builtin_cheri_address_get(ptr)` under a `__CHERI_PURE_CAPABILITY__` guard to preserve capability tags. The Dockerfile applies the patch unconditionally.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
> **[SUPERSEDED 2026-11-10 by comprehensive reopen]** These were the prior port's user answers.
> The reopen's feature scope (OpenSSL TLS + zlib ON, full runtests.pl suite) directly contradicts
> them. New user decisions will be collected by the Phase 2-3 planner and recorded here. Retained
> for provenance only.

- **Feature Scope**: Core HTTP only — no TLS, no compression. All optional dependencies disabled (no OpenSSL, no zlib, no nghttp2, no c-ares). Plain HTTP/FTP only.
- **AP23 Fix Strategy**: Convert to C99 flexible array members (`char hostname[]` instead of `char hostname[1]`).
- **Test Strategy**: Targeted test subset — run a subset of runtests.pl covering core HTTP without TLS.

### User Decisions — Comprehensive Reopen (2026-11-10)
<!-- Written by supervisor from AskUserQuestion responses. These GOVERN the reopen. -->
- **TLS tests**: Install native `stunnel4` in the Dockerfile so the ~139 HTTPS/FTPS tests actually RUN under the CHERI-fault gate (secureserver.pl wraps the test server with it). Not installing it would re-hollow the TLS port.
- **SMB tests**: Let SMB tests SKIP — do NOT install Python impacket. Minor surface, no purecap provider involved.
- **HTTP/2 scope**: Keep nghttp2 (HTTP/2) and c-ares (async DNS) OUT of scope — no purecap provider exists; those ~28 tests auto-skip and curl uses the threaded resolver.
- **Build system**: CMake with a purecap toolchain file (flip HTTP_ONLY off, enable SSL+zlib, build the `servers` bundle target).
- **Form API**: stays ENABLED (full port), so the lib/formdata.c:313 AP01-class fix is applied alongside the mandatory lib/mprintf.c:930 AP01/AP07 fix.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
> **Reopen state (2026-11-10, Phase 4 build complete):** the build-fixer (dispatch 1, CHERI-WIP
> commit f2be7c4 in the scratch tree) **re-applied** the AP01 fix in lib/mprintf.c and **added** the
> new AP01-class fix in tests/libtest/lib650.c. The lib/formdata.c:313 site emitted no warning and was
> left unchanged (no churn). The projects/curl/build.sh row is a build-system (not source) fix. The
> table below is the regenerated, current set of changes; verify-build.sh VERDICT: SUCCESS, 9/9 checks,
> 0 CHERI warnings, 4 purecap binaries verified.

| File | Change Type | Reason |
|------|------------|--------|
| lib/mprintf.c | AP01 fix (RE-APPLIED 2026-11-10) | `out_pointer()`: replaced `size_t num = (size_t)ptr;` with `(size_t)__builtin_cheri_address_get(ptr)` under `__CHERI_PURE_CAPABILITY__` to avoid the `-Wcapability-to-integer-cast` truncation for `%p` display. |
| tests/libtest/lib650.c | AP01-class fix (NEW 2026-11-10) | Legacy form-array ABI at line 92 stored an integer length into the `char *value` slot via `(char *)(size_t)contentlength`, warning `-Wcheri-capability-misuse` (provenance-free int→ptr). Routed through `uintptr_t` (capability-carrying) under `__CHERI_PURE_CAPABILITY__`, matching the library's own `form_int_arg` idiom (lib/formdata.c:313). Value is read back as an integer, never dereferenced. |
| projects/curl/build.sh | Build-script fix (NEW 2026-11-10) — not source | Restrict pkg-config to the purecap sysroot (`PKG_CONFIG_LIBDIR`/`PKG_CONFIG_SYSROOT_DIR`=/morello/musl, `PKG_CONFIG_DIR=`) so CMake's FindOpenSSL stops reading the HOST `openssl.pc` whose `Libs.private` (`-L/usr/lib/aarch64-linux-gnu -lz -lzstd -ldl -pthread`) was leaking a non-existent purecap `-lzstd` into the link (`ld.lld: unable to find library -lzstd`). FindOpenSSL now falls back to `OPENSSL_ROOT_DIR`. |
| tests/server/util.c, sws.c, rtspd.c, dnsd.c, tftpd.c | AP86 CHERI-fault fix (reclassified from AP81 in Phase 8; NEW 2026-11-10, Phase 5) | Purecap IPv6 test-server startup crash (SEGV_CPERR). `X.sa6.sin6_addr = in6addr_any;` is a 16-byte struct-copy (compiled to `memcpy`) from the musl const global `in6addr_any`, which on this Morello-Linux/musl NULL-DDC target resolves to an **untagged** capability (gdb: `$c1 = <in6addr_any> (invalid)`), so the memcpy tag-faults. The field was already zeroed by the preceding `memset(&X.sa6,0,sizeof X.sa6)` and in6addr_any is all-zero, so under `__CHERI_PURE_CAPABILITY__` an explicit `memset(&X.sa6.sin6_addr,0,sizeof ...)` is used (native unchanged). Reproducer 80/80→0/80; whole-suite strace fault surface 8→0. curl proper (lib/,src/) does not use in6addr_any. (Phase 8: authoritative id is **AP86** = reading a libc const global aggregate whose static capability image is untagged under NULL-DDC; AP81 was the Phase 5 provisional label.) |
| tests/unit/unit3214.c | CHERI-ABI budget fix (NEW 2026-11-10, Phase 5) | `struct size checks`: the `MAX_*` budgets assume 8-byte pointers; under purecap every pointer is a 16-byte capability so pointer-bearing structs are legitimately larger (e.g. `curl_slist` 16→32 = two pointers; the test exits cleanly with a count — NOT a capability fault). Added capability-ABI budgets (measured on Morello) guarded by `__CHERI_PURE_CAPABILITY__`; native budgets unchanged; bloat-guard preserved. Purecap-only failure → root-cause FIX, not allowlisted. |
| projects/curl/smoke.sh | Test-harness fix (NEW 2026-11-10, Phase 5) — not source | The gating smoke exercise failed `curl exit=7` because the `/dev/tcp` readiness probe consumed the TLS `openssl s_server`'s single `-naccept 1` slot, so the server exited before curl connected. Made the server persistent (dropped `-naccept 1`) and replaced the probe with a retry loop around the real HTTPS+gzip transfer (exit-7 = not-up-yet). curl's TLS path was never at fault. |
| projects/curl/test.sh | Test-harness finalize (NEW 2026-11-10, Phase 5) — not source | Finalized RUN_FLOOR=1400 / CONSIDERED_FLOOR=1900 (below measured ran=1508 purecap / 1527 native, considered=1962); populated the oracle-proven allowlist (9 both-fail build-config/doc tests); added `src/curlinfo -> build/src/curlinfo` symlink (so compile-time-disabled features like LDAP are detected and their tests don't false-fail); added HTTP to the strace-subset keywords (the server fault surfaced on the HTTP/IPv6 path). |

## Blockers / Open Questions
<!-- Updated at every phase -->

## Test Results
<!-- Updated by test-fixer -->
> **[SUPERSEDED 2026-11-10 by comprehensive reopen]** The results below are the prior hollow port's
> HTTP-only run (13 of ~2000 tests). They are the reason the port was flagged hollow. Retained for
> provenance; the reopen will overwrite this with the full-suite results.

### Comprehensive reopen — AUTHORITATIVE RESULTS (Phase 5 test-fixer, 2026-11-10)
Full `runtests.pl` suite (`-a -n -j4 -c <purecap curl>`), purecap test-server bundles, stunnel4
installed, native same-ref oracle for classification.

- **Considered**: 1962 (stable across purecap and native oracle).
- **Executed (ran)**: ~1508–1527 (SSL-server-start timing variance). **RUN_FLOOR=1400** (below the
  measured count; a mass-skip of a protocol class fails it). Prior hollow port ran 13.
- **Passed (ok)**: 1518 of 1527 on the clean post-fix run (purecap == native oracle).
- **Failing**: 9 — `1013 1014 1022 1023 1139 1140 1173 1177 1477` — **ALL allowlisted**, each proven
  non-CHERI by the native same-ref oracle (fails identically on native): `1013/1014/1022/1023` =
  curl-config vs `--version` comparison; `1139/1140/1173/1177/1477` = man-page/doc sync checks
  (docs disabled in this build). NOT CHERI faults.
- **Skipped**: ~435–454, all legitimate feature-absence (sftp/scp, http/2, http/3, NTLM, crypto,
  Debug, IDN, …). No "lacks SSL" skip — HTTPS/STARTTLS tests (94, 402, 980–986, …) ran.
- **CHERI faults (strace, WHOLE suite -f, true surface)**: **0** (was 8 before the fix). The 8 were
  all the purecap IPv6 test servers (sws/sockfilt via util.c + gopher/rtsp/dns/tftp) tag-faulting
  on the untagged `in6addr_any` global (AP86 — reclassified from the Phase 5 provisional AP81 by the
  Phase 8 guide-updater; AP86 = reading a libc const global aggregate whose static capability image
  is untagged under NULL-DDC) — the harness log undercounted this as 1 "core
  dumped" (fail-stop/undercount lesson); strace `-f` found the real 8. Fixed → 0.
- **Oracle discipline**: the ONLY purecap-only failure was unit3214 (struct-size budgets), fixed at
  the root (capability-ABI budgets), not allowlisted. Everything else that failed on purecap also
  failed on the native same-ref oracle.
- **Goal metric**: `CHERI_PIT_TESTS: good/total` with good==total (all failures allowlisted,
  ran ≥ RUN_FLOOR) ⇒ failing+faults = 0.
- **smoke.sh** (gates every cycle): HTTPS (OpenSSL backend) + gzip inflate + file:// — 0 CHERI faults.

**Comprehensive-scope test target (Phase 1 scout picture — not yet run):**
- **Suite**: the REAL `tests/runtests.pl` — **1968** `tests/data/testNNNN` definitions (range test1..4001, sparse) + 71 unit tests + libtest/tunit clients, all driven by the one Perl runner.
- **Runner** (whole suite, auto-skips unmet feature/server reqs): `perl runtests.pl -a -n -c <abs build/src/curl>` from `tests/`.
- Enabling SSL/zlib auto-un-skips ~139 SSL + ~19 libz tests (feature histogram: SSL 139, libz 19, http/2 10). HTTP/2 + SFTP etc. stay skipped (no provider).
- **Test servers**: built purecap as the `servers` bundle (`build/tests/server/servers`) + pure-Perl FTP/IMAP/POP3/SMTP scripts. ALL bound to **127.0.0.1** — no network egress required.
- **Gating** (per MEMORY lessons): per-test strace CHERI-fault check covering EVERY enabled module (not just `curl --version`) + a **native same-ref curl 8.20.0 oracle** to classify CHERI faults vs. pre-existing/flaky harness failures. HTTPS/FTPS tests REQUIRE `stunnel4` in the Dockerfile or they silently skip.
- **test.sh must be rewritten**: drop the hardcoded `TEST_NUMBERS="1..18"`; run the full suite, parse the `TESTDONE:` summary.

_Prior HTTP-only run (superseded):_
- Total tests: 18 considered, 13 ran
- Passing: 13 (100%)
- Failing: 0
- Skipped: 5 (cookies x2, proxy x2, MIME x1 -- disabled features)
- CHERI faults (strace verified): 0
- `curl --version` output includes: `aarch64-linux-musl_purecap`
- HTTP test server precheck failures occurred (restarted automatically) -- test infrastructure noise, not CHERI issues
- No source modifications needed for test phase

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
> **[UPDATED 2026-11-10 — comprehensive reopen]** The prior "none" row (HTTP-only) is superseded.
> The comprehensive build links purecap OpenSSL + zlib and needs stunnel4 for the TLS test harness.

| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| OpenSSL 3.6.2 | purecap static lib (TLS) | maybe not (present in dev sysroot) | Project Dockerfile via existing provider | `infra/deps/build-dep.sh openssl` (installs libssl.a/libcrypto.a + headers into /morello/musl). Repo port `projects/openssl/`. project.yaml `deps: [openssl]` |
| zlib | purecap static lib (compression) | maybe not | Project Dockerfile via existing provider | `infra/deps/build-dep.sh zlib` (installs libz.a + headers). Repo port `projects/zlib/`. project.yaml `deps: [zlib]` |
| stunnel4 | native host tool (NOT purecap) | likely NOT | Project Dockerfile `apt-get install stunnel4` | Required by secureserver.pl for HTTPS/FTPS tests; without it ~139 SSL tests silently skip |
| openssl CLI | native host tool | likely yes | Project Dockerfile `apt-get install openssl` | Used by tests/certs/genserv.pl to generate test certs at test time |
| gzip | native host tool | likely yes | Project Dockerfile `apt-get install gzip` | Content-Encoding/libz test data + smoke.sh gzip-inflate exercise |
| perl | native host tool | likely yes | Project Dockerfile `apt-get install perl` | runtests.pl and all pure-Perl test servers (FTP/IMAP/POP3/SMTP, secureserver.pl) are Perl |

> **DOCKERFILE REQUIREMENT (Phase 5, confirmed on disk):** the project Dockerfile MUST
> `apt-get install stunnel4 openssl gzip perl` (native host tools, NOT purecap). stunnel4 in
> particular was MISSING from the dev image and had to be installed for the test-fixer run — without
> it secureserver.pl cannot wrap the test server and the ~139 HTTPS/FTPS tests SILENTLY SKIP,
> re-hollowing the TLS coverage. gzip/perl/openssl-CLI are needed by the Perl test harness and the
> smoke exercise. These are build-/test-time native tools and belong in the project Dockerfile, not
> infra/deps.

**Infra suggestions:** No NEW common infra/deps script needed — OpenSSL and zlib already have reusable
providers (`infra/deps/build-dep.sh {openssl,zlib}`) backed by committed library ports. stunnel4 is a
native test-harness tool (apt package), project-specific, so it belongs in the project Dockerfile, not infra/deps.
nghttp2 and c-ares have NO provider yet — if HTTP/2 or async-DNS coverage is later wanted, a new purecap
library port + provider would be the prerequisite (out of scope for this reopen).

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/curl. Pinned ref: a05f34973e6c4bb629d018f7cb51487be1c904d8 (curl-8_20_0). Cross-compile: no.

### [2026-06-06] cheri-scribe — Phase 1
- Phase 1 (Scout -- parallel) completed -- merged structure and patterns scout findings into port-notes
- Build system: CMake (primary), Autoconf (alternative); test suite: Perl-based runtests.pl
- Dependencies: OpenSSL, zlib, nghttp2, c-ares (all optional); no dlopen/dlsym, no inline assembly
- Anti-patterns found: 4x AP23 (C89 flexible array [1]) in lib headers, 1x AP02 (discriminated union) in lib/mprintf.c
- backtrace/memdebug.c uses libbacktrace (debug-only, disable via CURLDEBUG)
- No existing CHERI support found
- Estimated difficulty: Very Low (~5-8 source lines across 4-5 files)

### [2026-06-06] cheri-scribe — Phase 4
- Phase 4 (Build) completed -- 0 files modified, 0 anti-patterns resolved (2 dormant)
- Build succeeded on FIRST attempt with ZERO source modifications
- ZERO CHERI warnings in clean build
- Binary at build/src/curl verified with EF_AARCH64_CHERI_PURECAP flag
- verify-build.sh: 8/8 checks pass, VERDICT: SUCCESS
- No build-fixer dispatches were needed (build_fixer_dispatches: 0)
- AP23 (flexible arrays char[1]) and AP02 (discriminated union) did NOT produce warnings in HTTP-only static build -- marked as dormant
- CMake toolchain file approach worked cleanly for CHERI purecap cross-compilation

### [2026-06-06] cheri-scribe — Phase 5
- Phase 5 (Test) completed -- 13/13 tests passing (100%), 5 skipped (disabled features)
- ZERO CHERI faults verified via strace -- no capability tag violations, no bounds errors, no permission faults
- `curl --version` confirms `aarch64-linux-musl_purecap` target triple
- No source modifications were needed for the test phase (0 additional files modified)
- HTTP test server experienced precheck failures that resolved on restart -- test infrastructure noise, not CHERI-related
- Anti-patterns AP23 and AP02 remain dormant -- not triggered at runtime in HTTP-only configuration
- test_fixer_dispatches: 1 (single dispatch, all tests passed on first attempt)

### [2026-06-06] cheri-finalizer -- Phase 6
- Assembled complete recipe under projects/curl/
- cherilinux.patch: placeholder (comment-only) -- zero source modifications needed
- Dockerfile: FROM cheri-linux, clones curl at pinned ref, builds HTTP-only static purecap binary
- build.sh: reviewed, complete -- CMake with embedded CHERI purecap toolchain file
- test.sh: reviewed, complete -- smoke test + runtests.pl HTTP subset + strace fault check
- PATCHES.md: documents zero-modification port with dormant anti-pattern analysis
- project.yaml: validated against schema -- metrics: files_changed=0, insertions=0, deletions=0, tests=13/13, cheri_faults=0
- Difficulty: trivial (no source changes required)
- Dependencies: none (all optional deps disabled for HTTP-only build)
- Schema validation: PASSED

### [2026-06-06] cheri-scribe -- Phase 6 (1st dispatch)
- Phase 6 (Finalize) completed -- projects/curl/ recipe generated with empty patch
- All 7 recipe files verified present; project.yaml validated against schema
- metrics: files_changed=0, insertions=0, deletions=0, tests_passing=13, tests_total=13, cheri_faults=0
- finalizer_dispatches: 1
- Note: this was superseded by the finalizer re-run after Phase 7 validation discovered AP01 in mprintf.c

### [2026-06-06] cheri-build-fixer -- Phase 4 (validation regression)
- Fixed AP01 in lib/mprintf.c:930 -- `(size_t)ptr` cast in `out_pointer()` destroyed capability tag
- Fix: `__builtin_cheri_address_get(ptr)` under `__CHERI_PURE_CAPABILITY__` guard extracts numeric address from capability
- Build: EXIT 0, CHERI warnings: 0, binary verified EF_AARCH64_CHERI_PURECAP
- Committed as CHERI-WIP in scratch tree (81c947c251)

### [2026-06-06] cheri-finalizer -- Phase 6 (re-run)
- Re-assembled recipe after build-fixer added AP01 fix in lib/mprintf.c
- cherilinux.patch: regenerated from scratch tree, now 16 lines (was empty)
- Metrics updated deterministically: files_changed=1, insertions=4, deletions=0, tests=13/13, cheri_faults=0
- project.yaml: anti_patterns updated to [AP01], metrics refreshed, schema validation PASSED
- PATCHES.md: rewritten with per-file documentation of the mprintf.c change (AP01)
- Dockerfile: updated comments and simplified patch application (removed empty-patch guard)
- build.sh and test.sh: unchanged (already correct)
- Patch applies cleanly against baseline a05f34973e in disposable worktree
- All 7 recipe files verified present and non-empty

### [2026-06-06 HH:MM] cheri-guide-updater — Phase 8
- Updated guide/src/project-notes.md: updated curl entry in Port Difficulty Comparison table (8.19.1 -> 8.20.0, "Very Low" -> "Trivial", corrected patch size and key challenge)
- Added curl 8.20.0 lessons subsection to project-notes.md: single AP01 fix, dormant AP23/AP02, CMake toolchain file approach, test infrastructure notes, reusable lessons
- No new anti-patterns added (AP01 already well-documented in guide)
- No corrections to existing guide content needed
- No new dependencies (HTTP-only static build, all optional deps disabled)
- No infra suggestions
- Bumped guide/VERSION: 1.0.1 -> 1.0.2

### [2026-06-06] cheri-scribe — Phase 8 (Final)
- Phase 8 completed — CHERI purecap port finalized. 1 file modified (lib/mprintf.c), 1 anti-pattern resolved (AP01) out of 3 found (AP23 dormant, AP02 dormant)
- Port-notes YAML header updated: phase="Phase 8 (Complete)", status="completed", last_agent="cheri-scribe"
- Committed projects/curl/ recipe: project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md
- Committed guide/ updates: guide/VERSION bumped to 1.0.2, project-notes.md updated with curl 8.20.0 lessons
- Tagged: ports-v1.0.2 (recipe), guide-v1.0.2 (guide update)
- Final metrics: 1 file changed, 4 insertions, 0 deletions, 13/13 tests passing, 0 CHERI faults, difficulty: trivial

### [2026-11-10] cheri-setup — Phase 0 (Reopen)
- REOPEN of the hollow HTTP-only curl port for a comprehensive (TLS + zlib + full runtests.pl suite) port.
- Re-cloned scratch tree _work/curl at the UNCHANGED pinned ref a05f34973e6c4bb629d018f7cb51487be1c904d8 (curl-8_20_0); tree clean, AP01 baseline retained.
- Reset YAML header: phase="Phase 0 (Setup)", status=in-progress, build_status=not-started, test_status=not-started, last_agent=cheri-setup. Kept pinned_ref/version/upstream_repo/cross_compile and dispatch counters as-is.
- Added "## Reopen Scope (2026-11-10)" prose note explaining the scope expansion; no prose or prior Session Log deleted.

### [2026-11-10 14:46] cheri-scribe — Phase 1 (Explore — parallel scouts)
- Phase 1 (Scout — parallel) completed — merged 3 focused scout temp files into port-notes for the comprehensive reopen: curl-scout-structure.md, curl-scout-patterns.md, curl-scout-research.md.
- Header: phase="Phase 1 (Explore)", last_agent=cheri-scribe (dispatch counters untouched).
- Structure merge: Dependency Assessment (OpenSSL 3.6.2 + zlib ALREADY purecap-static in /morello/musl via providers; nghttp2/c-ares no provider), comprehensive Configure Flags (drop HTTP_ONLY, enable SSL+zlib), real runtests.pl picture (1968 test defs vs 13; servers bundle; 127.0.0.1 only; stunnel4 required for ~139 SSL tests; native same-ref oracle + per-module strace gate).
- Patterns merge: comprehensive whole-lib/src scan supersedes the HTTP-only subset table. Curl near CHERI-clean; 2 real warning-only fixes: AP01/AP07 at mprintf.c:930 and AP01-class at formdata.c:313. AP02 union benign (discriminated). AP23 widespread (10 CORE sites) but dormant unless subobject bounds. No AP10/AP08/AP54/AP59. OpenSSL/zlib/http2 glue re-scanned CHERI-clean.
- Research merge: added "Existing CHERI Work (prior art)" section — cheribuild builds curl purecap with NO source patches; no reusable diff but a strong clean-signal; link repo-ported openssl+zlib; adopt --without-libpsl/--with-ca-path.
- SUPERSEDED (kept for provenance, not deleted): HTTP-only Architectural Decisions, User Decisions, Anti-Pattern Scan Results, Active Anti-Patterns, Test Results, Dependencies & Infra Suggestions "none" row.
- Noted scratch-tree state: HEAD == pinned ref, no WIP commit, so prior AP01 fix is NOT applied in _work/curl yet (lives only in old committed patch) — reopen build-fixer must re-apply.
- Anti-pattern tracking: AP01/AP07 pending (re-apply), AP01-class formdata pending (new in scope), AP02 benign, AP23 dormant (10 CORE + 3 conditional sites), AP18/AP25 dormant (debug-only).

## Porting Plan (Phase 2-3 — comprehensive reopen, planner)
Build system: CMake + purecap Morello toolchain file. Dry-run `cmake` configure PASSED
(CONFIGURE_RC: 0): Protocols dict/file/ftp/ftps/http/https/imap(s)/pop3(s)/smtp(s)/telnet/tftp/ws;
Features include libz + SSL; SSL backend OpenSSL; AsynchDNS = threaded resolver (no c-ares).

Governing user decisions (from "User Decisions — Comprehensive Reopen") and how the plan implements them:
- **TLS tests / stunnel4**: Dockerfile apt-installs native `stunnel4`; test.sh runs the full suite so
  the ~139 HTTPS/FTPS tests execute under the fault gate. RUN-FLOOR guards against a silent skip.
- **SMB tests SKIP**: no impacket installed; those tests auto-skip (not in RUN-FLOOR expectations).
- **HTTP/2 + c-ares OUT**: `USE_NGHTTP2=OFF ENABLE_ARES=OFF` (+ NGHTTP3/NGTCP2 OFF); ~28 tests auto-skip.
- **Build system CMake**: toolchain file, `BUILD_TESTING=ON`, build the `tt` aggregate target
  (servers + libtests + units + curlinfo) so unit/libtest cases do not silently skip.
- **Form API ENABLED**: build-fixer applies lib/formdata.c:313 AP01-class fix + the mandatory
  lib/mprintf.c:930 AP01/AP07 fix.
- **deps openssl+zlib**: linked STATIC from /morello/musl (`OPENSSL_USE_STATIC_LIBS=ON`,
  `OPENSSL_ROOT_DIR=/morello/musl`, `CURL_ZLIB=ON` + `ZLIB_ROOT=/morello/musl`); Dockerfile installs
  them via `/opt/cheri-deps/build-dep.sh {zlib,openssl}` BEFORE build.sh; build.sh hard-checks
  libssl.a/libcrypto.a/libz.a + headers and fails loudly if missing.

Configure flags: recorded verbatim in `_work/curl/plan.json` `configure_flags`.

Binary: `build/src/curl`. Server/client bundles: `build/tests/{server/servers,libtest/libtests,unit/units}`.

Test strategy (test.sh, modeled on nginx's comprehensive harness):
- Runs the FULL `runtests.pl` suite (`perl runtests.pl -a -n -j<nproc> -c <abs curl>`), auto-skipping
  by unmet feature/server. Parses the authoritative TESTDONE/TESTINFO summary for considered/ran/ok/skipped
  and the TESTFAIL list.
- Gate 1 anti-vacuous (considered>=CONSIDERED_FLOOR, ran>=1); Gate 2 RUN-FLOOR (ran>=RUN_FLOOR,
  placeholder 400 — test-fixer finalizes); Gate 3 cheap fault text-grep of the suite log;
  Gate 4 strace smoke.sh (real TLS + gzip + file:// transfer); Gate 5 strace a representative
  protocol subset (FTP/IMAP/POP3/SMTP) of the real suite; Gate 6 allowlist (oracle-proven non-CHERI).
- Goal metric `CHERI_PIT_TESTS: good/total` where good = ok + allowlisted, total = good + offending + run-shortfall.
- **smoke.sh** (new, non-vacuous): generates a self-signed cert, starts a native `openssl s_server -HTTP`
  serving a crafted gzip-`Content-Encoding` HTTP response, and drives the PURECAP curl through an HTTPS
  GET with `--compressed` — exercising BOTH curl's OpenSSL TLS backend and the zlib inflate path in one
  transfer; plus a `file://` transfer and version/linkage asserts.
- **smoke_command** (gates every test cycle via verify-test.sh): `bash projects/curl/smoke.sh _work/curl/build/src/curl`.

Phase 5 ORACLE: the test-fixer MUST build a NATIVE same-ref curl 8.20.0 with the SAME configure
(minus the purecap toolchain file; system clang/gcc + system/static openssl+zlib, same enabled
backends), run the SAME `runtests.pl` invocation, and DIFF the failing-test sets. Tests failing on
BOTH native and purecap = pre-existing/flaky/environment -> allowlist (by test number, with reason).
Tests failing ONLY on purecap = real CHERI faults -> FIX at the root cause. This classifies curl's
known-flaky/server-timing-sensitive tests so they do not masquerade as CHERI regressions.

Difficulty: medium (tiny source delta; large runtime/test surface) — supersedes prior "trivial".

### [2026-11-10] cheri-planner — Phase 2-3 (Plan + Scripts)
- Wrote comprehensive projects/curl/build.sh (OpenSSL TLS + zlib ON, HTTP_ONLY dropped, deps hard-check,
  `tt` test-bundle build, -Wno-cheri integrity check), test.sh (full runtests.pl + 6 gates + oracle allowlist),
  and smoke.sh (TLS+gzip+file non-vacuous strace driver).
- Dry-run `cmake` configure succeeded (CONFIGURE_RC: 0) with OpenSSL + libz + full protocol set.
- Wrote _work/curl/plan.json (valid vs plan.schema.json). Header: phase="Phase 3 (Scripts)", difficulty=medium, last_agent=planner.

### [2026-11-10] cheri-build-fixer — Phase 4 (comprehensive reopen, dispatch 1)
- Build now SUCCEEDS cleanly for CHERI purecap. verify-build.sh: 9/9 checks pass, VERDICT: SUCCESS, METRIC_BUILD_GOAL: 0 (0 errors, 0 CHERI warnings, 0 accepted residual). Deletion ratio 0.0 (additions=18 deletions=0).
- Binary build/src/curl verified EF_AARCH64_CHERI_PURECAP; the `tt` bundles also built purecap: build/tests/server/servers, build/tests/libtest/libtests, build/tests/unit/units (4 purecap binaries total).
- Source fixes (2 AP01 sites, committed CHERI-WIP f2be7c4 in scratch tree):
  - lib/mprintf.c:930 (AP01/AP07): `(size_t)__builtin_cheri_address_get(ptr)` for %p, guarded `__CHERI_PURE_CAPABILITY__`.
  - tests/libtest/lib650.c:92 (AP01-class): legacy form-array int length routed through `uintptr_t`, guarded. Read back as int by form_int_arg (lib/formdata.c:313), never dereferenced — genuine CHERI capability-misuse warning in a compiled libtest client, not a test-assertion change.
- Build-system fix (projects/curl/build.sh, NOT source; left uncommitted for scribe/finalizer): the triage `-lzstd` link error was host-pkg-config contamination — CMake FindOpenSSL read the HOST openssl.pc (`-L/usr/lib/aarch64-linux-gnu … -lzstd …`, visible in CMakeCache `_OPENSSL_STATIC_LDFLAGS`). `-DCURL_ZSTD=OFF` was already correct (HAVE_ZSTD undef). Fixed by restricting pkg-config to the purecap sysroot (`PKG_CONFIG_LIBDIR`/`PKG_CONFIG_SYSROOT_DIR`=/morello/musl, `PKG_CONFIG_DIR=`); FindOpenSSL now falls back to OPENSSL_ROOT_DIR. The sysroot has no openssl.pc, so no bogus deps are appended. Removed the stale build/ cache before the clean reconfigure (Dockerfile always starts fresh).
- formdata.c:313 produced NO warning (confirmed) — left unchanged (no churn).
- AP site inventory: _work/curl/ap-sites.json (phase=build, cycle=1, 2 AP01 sites, NOT systemic).

### [2026-11-10 00:00] cheri-triage — Phase 4 (pre-step)
- First comprehensive build (CMake, OpenSSL+zlib static): BUILD_EXIT 2.
- Compile stage near-clean: 0 compile errors, 1 CHERI warning.
  - lib/mprintf.c:930 — cast `const char *` to `size_t` [-Wcapability-to-integer-cast] -> AP01 (ptr-to-int cast). EXPECTED; prior port fixed this site.
- 1 unattributed link error: `ld.lld: error: unable to find library -lzstd` (CMake auto-detected zstd header but libzstd.a not in sysroot). Build-system/dependency issue, NOT a source AP. Build-fixer/planner must drop -lzstd from link flags or provide a purecap libzstd. OpenSSL+zlib libs present as expected.
- formdata.c:313 (hinted as possible AP01) did NOT emit a warning in this build config.
- STRATEGY: sequential, PARALLELISM 1, SHARED_HEADERS 0.

### [2026-11-10] cheri-scribe — Phase 4 (Build)
- Phase 4 (Build) completed — 3 files modified, 2 anti-patterns resolved (both AP01/AP01-class sites).
- verify-build.sh (authoritative): VERDICT SUCCESS, 9/9 checks pass, 0 CHERI warnings, 0 compile/link
  errors, 4 purecap binaries verified (curl + servers + libtests + units).
- Consolidated the "Active Anti-Patterns" and "Files Modified" intro notes: both still claimed the
  AP01 fix was "not yet applied / must re-apply" — updated to reflect it is now applied in CHERI-WIP
  f2be7c4 (lib/mprintf.c:930 AP01/AP07 re-apply + tests/libtest/lib650.c:92 AP01-class, both guarded
  by `__CHERI_PURE_CAPABILITY__`). lib/formdata.c:313 emitted no warning, left unchanged (no churn).
- Anti-pattern resolution status (already set by build-fixer, verified consistent): AP01/AP07
  mprintf.c:930 RESOLVED; AP01-class lib650.c:92 RESOLVED; AP01-class formdata.c:313 NO ACTION (no
  warning); AP02 benign; AP23 (10 CORE + 3 conditional) dormant; AP18/AP25 dormant (debug-only).
- Build-system hygiene fix recorded in Files Modified: projects/curl/build.sh restricts pkg-config to
  the purecap sysroot so host OpenSSL `Libs.private` (-lzstd etc.) no longer leaks into the link.
- Single build-fixer dispatch → no duplicate "Files Modified" rows to merge.
- Committed the uncommitted monorepo-worktree recipe changes (projects/curl/build.sh pkg-config fix,
  plus the planner's test.sh/smoke.sh and this port-notes update) on branch worktree-curl-fullport as
  a CHERI-WIP commit so nothing is lost. Scratch-tree source changes stay committed in _work/curl
  (f2be7c4); the monorepo recipe patch is regenerated by the finalizer in Phase 6.
- Header: last_agent=cheri-scribe (dispatch counters untouched).

### [2026-11-10] cheri-test-fixer — Phase 5 (comprehensive reopen, dispatch 1)
- Installed native `stunnel4` (was MISSING) so the HTTPS/FTPS test servers (secureserver.pl) run;
  HTTPS/STARTTLS tests execute under the fault gate (no silent SSL skip).
- Built the NATIVE same-ref oracle (`_work/curl-oracle`, host gcc + host OpenSSL/zlib, same CMake
  options minus the purecap toolchain) and ran the SAME full `runtests.pl`. Oracle fails exactly 9
  tests (1013/1014/1022/1023 curl-config, 1139/1140/1173/1177/1477 docs) — these fail identically on
  purecap ⇒ ALLOWLISTED (not CHERI). precheck-FAILED server-restart storm is HARNESS/LOAD noise
  (oracle 1371 vs purecap 1354, near-identical).
- **CHERI faults found + FIXED (AP81, 5 sites):** whole-suite `strace -f` exposed 8 SEGV_CPERR core
  dumps the harness log undercounted as 1 (fail-stop/undercount lesson). All were purecap IPv6 test
  servers tag-faulting on `X.sa6.sin6_addr = in6addr_any;` — the musl const global `in6addr_any`
  resolves to an UNTAGGED capability on this NULL-DDC target (gdb: `$c1 = <in6addr_any> (invalid)`),
  so the struct-copy memcpy faults. Fixed in tests/server/{util,sws,rtspd,dnsd,tftpd}.c with a
  guarded explicit field memset (field already zeroed by the preceding memset; in6addr_any is
  all-zero). Reproducer 80/80 → 0/80; whole-suite strace fault surface 8 → 0.
- **Purecap-only non-fault FIXED at root:** unit3214 `struct size checks` — MAX_* budgets assumed
  8-byte pointers; 16-byte capabilities inflate pointer-bearing structs. Added capability-ABI
  budgets under `__CHERI_PURE_CAPABILITY__`. Not allowlisted (oracle passes it).
- **Harness fixes (not source):** smoke.sh readiness probe consumed the TLS server's single
  `-naccept` slot (curl exit 7) → made server persistent + retry the real transfer; added
  `src/curlinfo` symlink (disabled-feature detection) + HTTP to the strace keywords in test.sh;
  finalized RUN_FLOOR=1400 / CONSIDERED_FLOOR=1900 and the 9-test oracle allowlist.
- **Result:** full suite 1518/1527 OK, 9 allowlisted (purecap == native oracle), 0 CHERI faults
  across the whole suite + smoke (TLS+gzip+file). Scratch commits: f2be7c4 (build-phase AP01),
  809db8d (AP81 + unit3214). AP sites: `_work/curl/ap-sites.json` (phase=test, cycle=1, 5×AP81).

### [2026-11-10] cheri-scribe — Phase 5 (Test) consolidation
Phase 5 (Test) completed — 1518/1527 passing (9 oracle-allowlisted pre-existing, 0 CHERI faults).
- Corrected the stale Phase 5 Dispatch Context line ("13/13 tests passed... no source modifications"
  — that was the prior hollow HTTP-only run) to the authoritative reopen result: verify-test.sh
  VERDICT SUCCESS, CHERI_PIT_TESTS 1527/1527, 1962 considered / 1527 executed / 1518 passed / 9
  allowlisted, 0 CHERI faults, source fixes AP81 ×5 + unit3214 CHERI-ABI budgets.
- Refreshed the Active Anti-Patterns intro to reflect BOTH build-fixer (f2be7c4) and test-fixer
  (809db8d) passes; all active CHERI anti-patterns are RESOLVED (AP81 ×5 + unit3214 added as
  RESOLVED by the test-fixer; verified consistent — no duplicate rows to merge, single test-fixer
  dispatch). Remaining rows are dormant/benign/out-of-scope.
- Dependencies & Infra: added a bolded DOCKERFILE REQUIREMENT — the project Dockerfile MUST
  `apt-get install stunnel4 openssl gzip perl`; without stunnel4 the ~139 HTTPS/FTPS tests silently
  skip (re-hollowing TLS coverage). Added gzip + perl rows to the dependency table.
- Test Results authoritative section (1527 ran, 0 faults, 9 allowlisted) already supersedes the old
  hollow "13/13" block (both the Dispatch-Context note and the prior-run block are marked superseded).
- Committed the monorepo-worktree recipe changes on branch worktree-curl-fullport: projects/curl/
  test.sh (finalized RUN_FLOOR=1400/CONSIDERED_FLOOR=1900 + 9-test oracle allowlist + line-288 bash
  fix), projects/curl/smoke.sh (persistent-server TLS probe fix), and this port-notes update. The
  scratch-tree source fixes stay committed in _work/curl (809db8d) — not touched; the monorepo patch
  is regenerated by the finalizer in Phase 6.
- Header: last_agent=cheri-scribe (dispatch counters untouched).

### [2026-11-10] cheri-scribe — Phase 6 (Finalize) consolidation
Phase 6 (Finalize) completed — projects/curl/ recipe generated (GATE: 0, PATCH_CHECK: 0).
- Verified port-notes is consistent with the finalizer's recipe (no drift found):
  project.yaml `anti_patterns: [AP01, AP07, AP81]` matches the Active Anti-Patterns table
  (AP01/AP07 at lib/mprintf.c + AP81 ×5 tests/server); `deps: [openssl, zlib]`, `kind: application`,
  `difficulty: medium`, `status: wip` match the Dependency Assessment + Dependencies & Infra sections;
  metrics `files_changed=8 insertions=85 deletions=1` and `tests 1527/1527, 0 faults` match the
  Test Results + build/test header blocks.
- Dependencies & Infra Suggestions section confirmed complete and well-formatted: 6-row dependency
  table (OpenSSL/zlib purecap static libs via providers; stunnel4/openssl-CLI/gzip/perl native
  host tools in the project Dockerfile), the bolded DOCKERFILE REQUIREMENT note, and the "no NEW
  common infra/deps script needed" infra-suggestion line. No changes needed.
- Recipe deliverables present in projects/curl/: cherilinux.patch (8 files, +85/-1), Dockerfile
  (build-dep.sh openssl/zlib + apt stunnel4/openssl/gzip/perl + COPY test.sh + COPY smoke.sh),
  project.yaml (kind:application), PATCHES.md (rewritten), build.sh, test.sh, smoke.sh, port-notes.md.
- Committed the finalized recipe on branch worktree-curl-fullport as a CHERI-WIP checkpoint so
  nothing is lost before the Phase 7 docker-build validation (DCO-signed/tagged release commits
  happen in the Phase 8 final pass). No dispatch counters touched; header last_agent=cheri-scribe.

### [2026-11-10] cheri-guide-updater — Phase 8 (Guide Update)
- Added **NEW AP86** — "Reading a libc const global aggregate faults — its static capability image
  is untagged under NULL-DDC (Morello-Linux/musl)". Chose a new AP over extending AP81 because the
  curl `in6addr_any` case has NO integer round-trip (AP81's whole premise and grep); it is the same
  NULL-DDC platform fact on the *read-a-libc-global* side. Row in ap-table.md + `## AP86` section in
  anti-patterns-runtime.md; cross-reference added to the AP81 section. check_ap_table.py: OK, 86
  contiguous, table == chapters.
- The AP01/AP07 `%p` site (lib/mprintf.c:930) is already documented — cited curl as another instance
  in the curl lessons, no new AP.
- The unit3214 CHERI-ABI struct-size-budget pattern recorded as a TEST-SIDE lesson in project-notes
  (curl lessons), cross-referenced to AP59/AP76 — NOT a new AP (clean-exit assertion-vs-ABI mismatch,
  not a capability fault).
- project-notes.md: updated the curl row in Port Difficulty Comparison (8.20.0, Trivial→Medium,
  comprehensive OpenSSL+zlib + full runtests.pl, not HTTP-only; +85/-1, 8 files) and rewrote the
  stale HTTP-only "curl lessons" subsection as the comprehensive-reopen lessons (near-CHERI-clean
  source, test-harness is the work, AP86, unit3214, pkg-config sysroot hygiene, stunnel4, native
  same-ref oracle).
- index.md: added a Build System Tips entry — pin pkg-config to the purecap sysroot so a CMake
  find_package (FindOpenSSL) does not splice the host `.pc` `Libs.private` (`-lzstd`) into the link.
- Dependencies: project deps confirmed in projects/curl/Dockerfile (OpenSSL+zlib via build-dep.sh;
  stunnel4/openssl/gzip/perl via apt-get). No new COMMON infra/deps script needed (openssl+zlib have
  existing providers; stunnel4 is a project-specific native apt package). No infra suggestions.
- Bumped guide/VERSION 1.0.49 → 1.0.51 (1.0.50 skipped — ports-v1.0.50 tag exists).
- Header: last_agent=guide-updater (dispatch counters untouched).
