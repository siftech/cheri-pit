---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: "1284d059e417308158be7594be7b14d321a2ac61"
version: "2.4.67"
upstream_repo: "https://github.com/apache/httpd.git"
guide_version: "1.0.52"
difficulty: "high"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 0
test_fixer_dispatches: 2
finalizer_dispatches: 2
convergence:
  build:
    series: [0]
    last_dispatch: 0
  test:
    series: [0, 0]
    last_dispatch: 2
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 9459
  total: 9459
  faults: 0
plugin_version: "0.3.15"
---
<!--
  This YAML header is the machine-read state bus. It is validated against
  projects/schema/port-notes.schema.json at write time (hook), at finalize, and in CI.
  Enums are hyphenated: status {not-started,in-progress,blocked,completed,failed};
  build_status/test_status {not-started,in-progress,success,failed[,skipped]}.
  `pinned_ref` is the fully-resolved 40-char SHA and MUST equal project.yaml upstream.ref.
  `version` is the human tag/branch (provenance only). `guide_version` is guide/VERSION at
  setup, copied to project.yaml. Prose below is for humans; agents and
  the supervisor read structured state from this header and from the *.json handoff files,
  never by parsing the prose.
-->

<!--
  Structured build/test results (authoritative, from verify-*.sh — not agent self-report) are
  added to the header by the supervisor as the port progresses, e.g.:
    build: { errors: 0, cheri_warnings: 0, binaries_verified: 1, purecap_verified: true }
    test:  { passing: 44, total: 44, faults: 0 }
  The finalizer copies test.{passing,total,faults} straight into project.yaml metrics.
-->


# httpd CHERI Linux Port — Working Notes

> **REOPEN of a HOLLOW port.** A committed httpd port already existed (status: ported,
> "12/12 tests") but was hollow. This reopen rebuilds it as a genuine full port on the
> SAME pinned ref (1284d059…, tag 2.4.67), building ON TOP of the existing known-good
> APR/httpd CHERI fixes (which applied cleanly — see Session Log).

## Project Info
- **Upstream repo**: https://github.com/apache/httpd.git
- **Pinned ref / version**: 1284d059e417308158be7594be7b14d321a2ac61 / 2.4.67 (the SHA cherilinux.patch applies to)
- **Build system**: GNU autoconf + libtool + make. No `configure` checked in — `./buildconf`
  bootstraps it from `configure.in`/`acinclude.m4` (needs Python, autoconf, and the `libtool`
  binary from Debian `libtool-bin`, not just `libtoolize`). `./configure --with-included-apr`
  builds in-tree `srclib/apr` (1.7.5) + `srclib/apr-util` (1.6.3); `make -j`; `make install` is
  **mandatory** (the pytest suite runs against the INSTALLED tree). Pre-seed
  `ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8` for BOTH APR and APR-util
  configure (AP11).
- **Test suite**: TWO real suites at this ref — see the "Test Suite Analysis" section. Canonical
  choice (pytest vs Perl Apache::Test) is a Phase 2 user question.
- **Test framework**: in-tree **pytest** (`test/pyhttpd`, 73 files / 538 `def test_`) OR the
  classic **Perl Apache::Test** (separate repo `apache/httpd-tests`, not bundled).
- **Test runner command**: pytest — `pytest` (or `pytest test/modules/core` etc.) from the source
  checkout against the installed httpd. Perl — `cd test/perl-framework; perl Makefile.PL -apxs
  $PREFIX/bin/apxs; make test` (TAP).
- **Binary path**: `httpd` in source root (also `.libs/httpd`); installed to `$PREFIX/bin/httpd`.
- **Dependencies**: APR 1.7.5 + APR-util 1.6.3 bundled in srclib/ (`--with-included-apr`); pcre2,
  openssl, zlib (in sysroot); expat (built inline by build.sh). See Dependency Assessment.
- **Difficulty**: high
- **Existing CHERI patches**: prior port's cherilinux.patch (9 files) re-applied as reopen baseline — see below

## Why this is a REOPEN (hollow-port context)
The prior committed port was HOLLOW — the reopen exists to make it a genuine full port:

- **Test harness was hollow.** The prior `test.sh` counted 6 `httpd -V/-t/-M/-S/-l/DUMP_CONFIG`
  smoke invocations as always-pass, plus 6 hand-rolled curl GETs. The real Apache::Test Perl
  suite was gated behind `perl -e 'use Apache::Test'` (CPAN unavailable → skipped), and even
  when reached it ran `make test … || echo WARNING` — swallowed, uncounted, and NOT under
  strace. Real CHERI faults in the server could not be observed.
- **Build was scope-reduced.** The prior `build.sh` used `--disable-so --disable-dso` (no DSO),
  `--disable-http2 --disable-lua --disable-ldap --disable-brotli`, prefork-only MPM. It
  *configured* MAP_SHARED modules (proxy / slotmem-shm / socache-shmcb / watchdog / cgid) but
  port-notes claimed AP40 was "mitigated by disabling" them — i.e. they were never exercised at
  runtime.

### Reopen goal
A genuine full port: **broaden the module set** (restore DSO/http2/lua/ldap/brotli and the
MAP_SHARED modules where feasible) and **run the REAL Apache::Test Perl suite under a strace
fault gate** (zero CHERI faults). Reuse the SAME pinned ref and build on top of the existing
known-good APR fixes.

## Valuable prior-art to preserve
The prior port's real work is almost entirely in **APR** (APR is the whole port). The reopen
baseline re-applies these known-good fixes (cherilinux.patch applied cleanly):

| Fix | File | AP | Note |
|-----|------|----|------|
| `%p` pointer formatting | srclib/apr/strings/apr_snprintf.c | AP01 | capability-correct pointer printing |
| hash table pointer handling | srclib/apr/tables/apr_hash.c | AP50 | |
| DBM pointer round-trip | modules/dav/fs/dbm.c | AP01 | |
| `APR_ALIGN_DEFAULT` alignment | srclib/apr/include/apr_general.h, apr.h.in | AP36 | capability-sized alignment |
| (also touched) | modules/aaa/mod_auth_digest.c, modules/dav/fs/repos.c, modules/dav/main/liveprop.c, modules/generators/mod_cgid.c | — | from prior patch |

The 9 baseline files, +103/-27, all root-cause, no suppressions (from PATCHES.md):
- `srclib/apr/include/apr.h.in` (AP01/AP11) — `__CHERI_PURE_CAPABILITY__` branch makes
  `apr_uintptr_t` equal `uintptr_t` (was falling through to `apr_uint64_t`, 8 bytes).
- `srclib/apr/include/apr_general.h` (AP36) — `APR_ALIGN_DEFAULT` 8→16 (load-bearing; without it
  httpd BUS_ADRALNs at startup).
- `srclib/apr/strings/apr_snprintf.c` (AP01) — `%p` handler extracts address via `(ptraddr_t)`.
- `srclib/apr/tables/apr_hash.c` (AP50) — hash-seed XOR operands cast to `ptraddr_t`.
- `modules/generators/mod_cgid.c` (AP01) — 6 FD casts `(void*)(long)` → `(void*)(intptr_t)`.
- `modules/dav/fs/dbm.c` (AP01) — 3 namespace-ID casts via `(uintptr_t)`.
- `modules/dav/fs/repos.c` (AP01) — 2 boolean/rollback casts via `(intptr_t)`.
- `modules/dav/main/liveprop.c` (AP01) — 1 counter cast via `(intptr_t)`.
- `modules/aaa/mod_auth_digest.c` (AP40) — shm client hash table pointer fields → `apr_rmm_off_t`
  offsets + accessor macros via APR RMM.

**Carry-forward items NOT in the 9-file baseline (may resurface in a FULL port)** — see Active
Anti-Patterns for detail:
- **AP40 proc_pthread serialization** (`srclib/apr/include/apr.h.in`): APR 1.7.6 disabled
  `APR_HAS_PROC_PTHREAD_SERIALIZE` under purecap (pthread mutexes in MAP_SHARED carry capability
  fields), switching to POSIX-semaphore serialization. Needed if event/worker MPM + shm accept
  mutex is enabled. The baseline did not touch it (hollow build was prefork + MAP_SHARED disabled).
- **musl `dlsym(NULL)` after `dlclose`** (`srclib/apr/dso/unix/dso.c`): APR behavioral fix (not
  CHERI); matters only if the DSO-unload path is exercised.
- **CWD-dependent APR tests** must run from the `test/` dir — relevant if the APR self-test suite
  (CuTest, 446 tests) is run as a second gate.
- APR fixes are **version-independent** (confirmed across APR 1.7.5, 1.7.6, 2.x — same file paths).

## Dependency Assessment
<!-- Filled by scout (structure) -->
| Dependency | In sysroot (`/morello/musl`)? | infra/deps script? | Needed by | Strategy |
|------------|-------------------------------|--------------------|-----------|----------|
| pcre2 | YES (`libpcre2-8.a`) | `build-pcre2.sh` | core | keep (pcre2-config shim in build.sh — upstream config bakes wrong prefix) |
| openssl | YES (`libssl.a`, `libcrypto.a`) | `build-dep.sh openssl` | mod_ssl | keep, enable SSL |
| zlib | YES (`libz.a`) | — | mod_deflate, http2 | available |
| expat | NO | (infra `build-expat.sh` has a path bug) | apr-util XML | build inline in build.sh (do NOT edit infra) |
| **nghttp2** | **NO** | none | mod_http2, proxy_http2 | **port first OR keep disabled** |
| **lua** | **NO** | none | mod_lua | **port first OR keep disabled** |
| **brotli** | **NO** | none | mod_brotli | **port first OR keep disabled** |
| **libldap/liblber** | **NO** | none | mod_ldap, authnz_ldap | **port first OR keep disabled** |
| sqlite3 | NO (optional) | none | apr-util DBD | optional, stays disabled |
| pebble (ACME) | NO (native tool) | n/a | md pytest suite | let md tests SKIP |

Each of nghttp2/lua/brotli/ldap is a separate purecap-library porting run. Realistic reopen scope:
restore **DSO (mod_so) + mod_ssl + the MAP_SHARED modules (proxy/slotmem-shm/socache-shmcb/
watchdog/cgid)** and run the real pytest core/http1/proxy(+ssl) suites first; treat
http2/lua/brotli/ldap as follow-on once their libs are ported (user scope question).

Test-client deps (run NATIVE/non-purecap, add to `projects/httpd/Dockerfile`): pytest —
`python3-pytest python3-openssl curl nghttp2-client`; Perl — `libwww-perl liburi-perl
libhttp-message-perl libnet-ssleay-perl libio-socket-ssl-perl libhttp-dav-perl` (all
apt-installable on Debian 13, no CPAN). `libtool-bin` is needed at build time (APR buildconf).

## Recommended Configure Flags
<!-- Filled by scout (structure) -->
Reopen starting point: **drop `-static -all-static`** from LDFLAGS if DSO is pursued (musl static
binaries cannot `dlopen`, which the real pytest suite requires); **replace `--disable-so
--disable-dso` with `--enable-so`**. Keep `--with-included-apr`,
`--with-pcre=.cheri-shims/pcre2-config`, `--with-ssl=/morello/musl --enable-ssl=static`,
`--with-expat=/morello/musl`, `--enable-mods-static=most`, and the
proxy/slotmem-shm/socache-shmcb/watchdog/cgid `=static` set. Keep http2/lua/ldap/brotli disabled
until their purecap libs exist. MPM: build `event` (the pytest default); build worker/prefork
loadable if DSO works. Pre-seed the `ac_cv_sizeof_*` values (see Build system) for APR + APR-util.

## Anti-Pattern Scan Results
<!-- Filled by scout (patterns) — files likely to need CHERI changes -->
| File:line | Pattern Found | AP ID | Compile/runtime | Baseline status |
|-----------|---------------|-------|-----------------|-----------------|
| scoreboard.h:92 + worker.c:757 + event.c:2168 | pthread_t (capability) stored into MAP_SHARED `worker_score.tid` | AP58 (AP40) | runtime, CHERIPERM 0xd | NEW — live iff worker/event MPM |
| apr_snprintf.c:486 (`conv_os_thread_t`), :657 (`conv_os_thread_t_hex`) | thread-id `%pT`/`%pt` puns pthread_t through u64/u32 union + `switch(sizeof)` → prints 0 | AP02 / AP59 | compiles clean, SILENT wrong output | NEW — baseline fixed only `%p` conv |
| scoreboard.c:707 | memcpy whole `worker_score` incl cap `tid` | AP46 | runtime (read side of tid) | NEW — resolves with tid fix |
| mod_proxy.h:464 + proxy_util.c:2220 | `void *context` in `proxy_worker_shared`, bulk-memcpy'd into shm | AP40 / AP46 | latent (never assigned a live ptr) | CAUTION — benign now; harden only |
| modules/aaa/mod_auth_digest.c | shm hash-table pointers → apr_rmm_off_t offsets | AP40 | resolved | carried from baseline |
| shm.c, apr_rmm.c | shm/offset layer | AP40 | CLEAN | no work — RMM is the sanctioned fix primitive |
| mod_slotmem_shm.c, mod_socache_shmcb.c | shm-backed, offset-addressed, pointer-free payload | — | CLEAN | no work |
| mod_watchdog.c | callbacks/timers in pools, not shm | AP71/AP72 | N/A | does not apply in httpd |
| mod_cgid.c | pid/fd round-trips; process-local apr_hash, no shm | AP01 | resolved | carried from baseline |
| dso.c + Apache module loading | DSO modules cross-module globals/TLS under musl purecap | AP54 (AP08) | runtime, architectural | NEW RISK — prefer mods-static |
| configure (APR + APR-util) | `sizeof(void*)==16` probes | AP11 | build | pre-seed `ac_cv_sizeof_*` |

**CHERI support check: NONE pre-existing.** httpd + bundled APR/APR-util have ZERO native CHERI
awareness (repo-wide `__CHERI__`/`ptraddr_t`/`cheri` search returns only the baseline-patched
files). APR pointer width is config-driven via `APR_SIZEOF_VOIDP`; under purecap it is 16, so any
`#if APR_SIZEOF_VOIDP == 8/== 4` silently falls through (AP11/AP59 shape). Remaining `==8` sites
are all NOT built on Morello (wrong-arch atomics: os390/ia32/ppc; out-of-scope dbd odbc/oracle).

### Legacy AP ID table (files-only, kept for cross-reference)
<!-- Original scout template rows preserved -->
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP01 | apr_snprintf.c (%p), modules/dav/fs/dbm.c, repos.c, liveprop.c, mod_cgid.c | carried — compiles clean (Phase 4) | re-applied in reopen baseline; full dynamic/DSO build verified 0 errors/0 CHERI warnings |
| AP36 | apr_general.h, apr.h.in (APR_ALIGN_DEFAULT 8→16) | carried — compiles clean (Phase 4) | re-applied in reopen baseline; full dynamic/DSO build verified 0 errors/0 CHERI warnings |
| AP40 | modules/aaa/mod_auth_digest.c | carried — compiles clean (Phase 4) | shm hash-table pointers → apr_rmm_off_t offsets (sanctioned RMM pattern); re-applied in reopen baseline |
| AP50 | apr_hash.c | carried — compiles clean (Phase 4) | hash-seed XOR via ptraddr_t; re-applied in reopen baseline |
| AP58 | include/scoreboard.h:98, server/mpm/event/event.c:2171, server/mpm/worker/worker.c:760 | RESOLVED — RUNTIME fix (Phase 5); 0 faults event+prefork | pthread_t capability stored into MAP_SHARED worker_score.tid → CHERIPERM 0xd. LIVE only under worker/event MPM (prefork never writes tid). FIXED: store tid as non-capability integer `(apr_uint64_t)(ptraddr_t)apr_os_thread_current()`, field re-typed under purecap (tid is status/logging only, never dereferenced). Verified 0 CHERI faults across the full event AND prefork suites (~4612 subtests/MPM). |
| AP02 / AP59 | srclib/apr/strings/apr_snprintf.c:486 (conv_os_thread_t), :666 (conv_os_thread_t_hex) | RESOLVED — RUNTIME (silent) fix (Phase 5) | thread-id `%pT`/`%pt` puns pthread_t through u64/u32 union + switch(sizeof) → prints 0 on purecap. Compiles & runs clean, SILENT wrong output (strace gate will NOT catch). FIXED: `%pT`/`%pt` now extract the cap address via `(apr_uint64_t)(ptraddr_t)*tid` under `__CHERI_PURE_CAPABILITY__`, mirroring baseline %p fix. |
| AP46 | server/scoreboard.c:707 | RESOLVED — resolved by the AP58 fix (Phase 5) | memcpy of whole worker_score incl cap tid (read side of AP58); resolved once tid became an integer. 0 faults. |
| AP40 / AP46 | modules/proxy/mod_proxy.h:464 (`void *context`) + proxy_util.c:2220 | DORMANT — latent/benign, stayed dormant Phase 5 | context field bulk-memcpy'd into shm but NEVER assigned a live pointer; copies NULL/zero → no tag to strip. Not handled by baseline (not needed); not test-blocking. Stayed dormant across the full suite. |
| AP54 (AP08) | srclib/apr/dso/unix/dso.c + Apache mod_so module loading | RESOLVED (DE-RISKED) — Real-DSO works, no static fallback (Phase 5) | Full DSO build compiles clean (all .so modules purecap). DE-RISKED at runtime: all ~89 shared feature modules dlopen + serve with 0 CHERI faults under event AND prefork. musl purecap dynamic linker does NOT mis-tag the cross-module symbol/TLS refs for this module set — the user's Real-DSO decision works; `--enable-mods-static` fallback NOT needed. |
| AP11 | configure (APR + APR-util) | build — mitigated, confirmed Phase 4 (configure dry-run PASS, exit 0) | `sizeof(void*)==16` probes; pre-seed `ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8`. apr.h.in apr_uintptr_t fallthrough fixed in baseline. |
| AP40 (proc_pthread) | srclib/apr/include/apr.h.in | DORMANT — not needed on this build (Phase 5) | APR 1.7.6 disabled `APR_HAS_PROC_PTHREAD_SERIALIZE` under purecap (pthread mutexes in MAP_SHARED carry capability fields), switching to POSIX-semaphore serialization. This build runs `APR_USE_PROC_PTHREAD_SERIALIZE=0`; the carry-forward stayed DORMANT — proc_pthread serialization not needed, 0 faults enabling event/worker. |
| (behavioral) | srclib/apr/dso/unix/dso.c | RESOLVED — NON-CHERI behavioral fix (Phase 5) | musl `dlsym(NULL)` / dlclose-no-op fix: `apr_dso_sym` on an unloaded (NULL) handle returns `APR_ESYMNOTFOUND` instead of a RTLD_DEFAULT global search. Root-cause APR behavioral fix (NOT CHERI); exercised (fixes APR testdso), 0 faults. |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Port complete (Phase 8). Final dispatch focus history is captured per-phase in the Session Log
below; no further dispatches pending.
- Anti-patterns addressed across the port: AP58, AP02/AP59, AP46, AP54 (per-module DSO), plus
  carried baseline AP01/AP36/AP50/AP40.
- Reference chapters used: anti-patterns-compile.md (AP59), anti-patterns-runtime.md (AP58/AP54),
  ap-table.md, project-notes.md.

## Architectural Decisions
<!-- Record every decision and why -->
- Reopen reuses the SAME pinned ref (1284d059…, tag 2.4.67) and builds on top of the prior
  known-good APR/httpd CHERI fixes rather than re-deriving them.
- **APR is the entire port.** All three prior in-repo ports (httpd 2.4.67 + APR 1.x; httpd 2.5-dev
  + APR 2.x; APR 1.7.6 standalone) converge: httpd application code is effectively CHERI-clean;
  nearly all defects live under `srclib/apr/` plus a few mechanical integer-as-void* casts in
  modules. The 9-file baseline (AP01/AP36/AP50/AP40-RMM) already re-applied cleanly.
- **Real pytest suite requires a DYNAMIC purecap binary.** musl *static* binaries cannot `dlopen`;
  pyhttpd compiles + `LoadModule`s `mod_aptest.so` via `apxs` on every setup. So httpd must drop
  `-static -all-static`, build `--enable-so`, and have a working purecap dynamic loader. If purecap
  musl dlopen is not viable, fall back to the Perl framework (which does NOT dlopen a test module).
- **Prefer mods-static for feature modules** to sidestep AP54 (cross-module symbol/TLS tagging);
  only mod_so + the apxs-built mod_aptest.so force DSO. Feature modules may stay static — pyhttpd
  writes a real `LoadModule` only when a `mod_X.so` exists, else a harmless `#built static` comment.
- **Cold-run reproducibility of Gate A (cycle 2).** The suite is correct and passes, but on this
  sandbox a run killed by the watchdog (SIGSTKFLT → exit 144) leaves orphaned installed-httpd
  children bound to the Apache::Test harness ports (8529 + the per-vhost range). A subsequent cold
  run's main server then cannot bind for EITHER MPM and the harness starts ZERO tests — exactly the
  "hollow run" the supervisor's independent verify-test.sh observed. The suite now reaps orphaned
  httpd / stray harness perl and frees the harness port range before each MPM run, so prior-run
  debris can never poison a cold invocation. This is an environmental/harness robustness fix, not a
  CHERI code change. (Separately confirmed: the prefork Gate-A run GENUINELY loads mpm_prefork —
  the sed-patched conf survives `-start-httpd`; error_log shows `[mpm_prefork:notice] AH00163`. The
  earlier "using event MPM" banner was only a cosmetic cached-detection string.)
- **AP40 RMM pattern (reuse verbatim):** mod_auth_digest's shm client hash table uses APR's
  relocatable memory manager — every pointer field became an `apr_rmm_off_t` offset converted at
  access via `apr_rmm_offset_get`/`apr_rmm_addr_get` (macros CLIENT_TABLE/CLIENT_NEXT etc.). The
  guide calls this a cleaner AP40 fix than nginx's custom ngx_shm_ptr: reuse the shm framework's own
  offset/address conversion. This enabler lets the MAP_SHARED modules be turned back ON.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 (2026-11-10, full-port reopen) -->
- **Test Gate**: Perl Apache::Test. Clone apache/httpd-tests at a 2.4.67-compatible ref; run the real suite under strace (local-only core/http1/proxy + ssl/dav), install apt-based client Perl modules (no CPAN), count skips explicitly. This is the primary countable, strace-gated fault gate. (Rejected: in-tree pytest — hard-requires dlopen of mod_aptest.so.)
- **Module Link**: **Real DSO for the module set** (user chose the harder path over static). Build with `--enable-so` and the broad feature-module set as loadable `.so` (`--enable-mods-shared`), and genuinely exercise `mod_so`/LoadModule at httpd startup. AP54 (musl purecap cross-module global/TLS mis-tagging) must be triaged PER MODULE if it faults at startup; it may be a musl-purecap hard limit for some modules — document honestly, do not silently fall back to static without flagging. The Perl suite runs against this dynamically-linked server (it does not itself dlopen a test module), so DSO loading is exercised at LoadModule time and validated over HTTP.
- **MPM**: Build all three (prefork, worker, event). Primary strace gate on **event** (exercises AP58 worker_score.tid + the APR proc_pthread→POSIX-semaphore serialization carry-forward) PLUS a **prefork** run (baseline, no AP58). worker built too.
- **Dep Modules**: Defer http2 (nghttp2), lua, mod_ldap (libldap), brotli (libbrotli) — each needs a separate purecap library port not yet in the sysroot. Build the full no-new-lib set: core http, proxy family, rewrite, headers, dav, ssl, cgi/cgid, slotmem/socache, auth*, filters, deflate (zlib in sysroot), etc. Follow-on ports add the lib-dependent modules.
- **APR Gate**: YES — add APR's own CuTest suite (446 tests, proven green on APR 1.7.6) as a second, independent strace-gated gate on the APR layer, run from srclib/apr. Corroborates the carried + new APR fixes.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| srclib/apr/strings/apr_snprintf.c | carried + NEW (Phase 5) | AP01 %p (carried) + AP59 conv_os_thread_t/_hex thread-id formatters extract cap address instead of union sizeof-switch→0 |
| srclib/apr/tables/apr_hash.c | carried (prior) | AP50 hash table pointer handling |
| srclib/apr/include/apr_general.h | carried (prior) | AP36 APR_ALIGN_DEFAULT |
| srclib/apr/include/apr.h.in | carried (prior) | AP36 APR_ALIGN_DEFAULT |
| modules/dav/fs/dbm.c | carried (prior) | AP01 DBM pointer round-trip |
| modules/aaa/mod_auth_digest.c | carried (prior) | from prior patch |
| modules/dav/fs/repos.c | carried (prior) | from prior patch |
| modules/dav/main/liveprop.c | carried (prior) | from prior patch |
| modules/generators/mod_cgid.c | carried (prior) | from prior patch |
| include/scoreboard.h | NEW (Phase 5) | AP58 — worker_score.tid pthread_t→apr_uint64_t under __CHERI_PURE_CAPABILITY__ (MAP_SHARED scoreboard cannot carry caps) |
| server/mpm/event/event.c | NEW (Phase 5) | AP58 — tid store via (apr_uint64_t)(ptraddr_t)apr_os_thread_current() |
| server/mpm/worker/worker.c | NEW (Phase 5) | AP58 — tid store via (apr_uint64_t)(ptraddr_t)apr_os_thread_current() |
| srclib/apr/dso/unix/dso.c | NEW (Phase 5) | musl behavioral (NOT CHERI) — apr_dso_sym returns ESYMNOTFOUND for an unloaded (NULL) handle instead of dlsym(RTLD_DEFAULT) global search; musl dlclose is a no-op (fixes APR testdso 133/219) |
| projects/httpd/build.sh | NEW (Phase 5) | post-install: enable full built module set in default conf (one MPM); session modules load before test c-modules (DSO symbol dep) |
| projects/httpd/test.sh | NEW (Phase 5) + HARDENED (cycle 2) | Gate A runs as non-root user (Apache::Test refuses root); Test::Harness summary parsing; count-based oracle xfail accounting; Gate B builds full APR helper set; +libdatetime-perl client module. CYCLE 2 reproducibility hardening (root cause of supervisor's cold "ZERO tests"): reap orphaned installed-httpd / stray harness perl + free harness port range (8500-8600) before each MPM run; truncate own log per run (not append); re-pin + re-init perl-framework/Apache-Test submodule and assert t/TEST generated (fail-closed); enforce documented skip-ratio ceiling; dump harness error_log + bind-failure lines when a run reports zero tests |

## Blockers / Open Questions
<!-- Updated at every phase -->
- MAP_SHARED modules (proxy / slotmem-shm / socache-shmcb / watchdog / cgid) were claimed
  "mitigated by disabling" in the prior port — never exercised at runtime. Reopen must exercise
  them; AP40 (permission/shared-memory) may resurface.

### Open questions surfaced for Phase 2 user Q&A
1. **Test framework**: in-tree **pytest** (recommended by structure scout — ships in-tree, pip/apt
   deps on Debian 13) vs the classic **Perl Apache::Test** (separate `apache/httpd-tests` repo +
   client Perl modules, recommended by research scout as the suite all prior ports are measured
   against)? Which `apache/httpd-tests` ref pairs with 2.4.67?
2. **Module linkage**: all-static (`--enable-mods-static`, sidesteps AP54 entirely) vs real DSO
   (per-module AP54 triage). NOTE: pytest HARD-REQUIRES dlopen of `mod_aptest.so`, so even the
   all-static choice needs `--enable-so` + a working purecap `apxs`/dynamic loader for pytest.
3. **MPM**: prefork (no AP58 — never writes `tid`) vs worker/event (activates the live AP58 shm
   `tid` store; event is the pytest default; may also need the APR proc_pthread serialization fix).
4. **Extra-dep module scope**: http2 / lua / ldap / brotli — each needs a separate purecap library
   port (nghttp2 / Lua / libldap / libbrotli). Defer until their libs exist, or block the reopen on
   them?
5. **Second gate (optional)**: also run APR's own CuTest suite (446 tests, proven green in APR
   1.7.6) as a second fault gate?

## Test Results
<!-- COMMITTED/CANONICAL counts = the REPRODUCIBLE Docker/CI artifact (Phase 7). Dev-container
     verify-test observation retained below for honesty. Both are 0-fault, both PASS. -->
- **CHERI faults: 0** (strace, every gate: event, prefork, APR). This is the pass/fail criterion and it is met in BOTH runs below.
- **COMMITTED/CANONICAL (reproducible Docker/CI, Phase 7): 9459/9459 passing, 0 CHERI faults.**
  Header machine state: `test: {passing: 9459, total: 9459, faults: 0}`. This is what SHIPS and what
  CI measures on the lean `cheri-linux` base, so it is the figure committed to project.yaml
  `metrics`. Gate A: **4577 subtests/MPM**, **47 skipped test files/MPM (32%)**, under the 50% ceiling.
- **Dev-container observation (earlier verify-test, for reference only): 9529/9529 passing, 0 CHERI
  faults.** Gate A ~4612 subtests/MPM, **46 skipped test files (31%)**. One ADDITIONAL optional
  Perl client test file ran in the dev container that env-skips in the lean cheri-linux image,
  accounting for the ~70-test (one-file/MPM) delta.
- **Why the delta:** the skip-set is environment-sensitive — one optional Perl client module/backend
  differs between the fuller dev container and the lean cheri-linux image, so one extra optional test
  file is counted-skipped in the Docker/CI run. Both are legitimate 0-fault counted-skip runs under
  the enforced 50% skip ceiling; neither is a CHERI regression. **CI's `validate-port` (the Phase 7
  Docker build) is the binding gate**, so the reproducible Docker figure (9459/9459) is the committed
  one; the dev-container outlier is recorded here only for provenance.
- Pre-existing xfail: **141** (oracle-proven non-CHERI, counted + reported separately).
- Gate A (Perl Apache::Test, apache/httpd-tests @ pinned 2879045700cffa0e1041f337083b873ddedaf240): full real suite for **BOTH event and prefork**, 0 CHERI faults. Skip-file ratio **32% (Docker) / 31% (dev container)** (under the enforced 50% ceiling).
- Gate B (APR ABTS/CuTest): **446/446 pass, 0 faults** (full helper/DSO set built; testdso fixed by dso.c).
- **Failure categories:** ALL non-fault failures are oracle-proven PRE-EXISTING (see "Native oracle classification"). 0 CHERI-caused failures, 0 CHERI faults.

## Native oracle classification (Phase 5)
<!-- Written by test-fixer: distinguishes CHERI regressions from pre-existing/upstream/env failures -->
Built a NATIVE (glibc, non-purecap) httpd 2.4.67 + bundled APR from the IDENTICAL sources (the
CHERI edits are `__CHERI_PURE_CAPABILITY__`-guarded, inert natively) with the IDENTICAL 89-module
DSO config, installed to `/usr/local/apache2-native`, and ran the SAME perl-framework (@ pinned
ref 2879045700…) against it. Every file that fails on CHERI fails IDENTICALLY on native — proving
all are upstream/environmental (Apache perl-framework @ this ref on this Debian 13 / OpenSSL / Perl
5.40), NOT CHERI regressions. Count-based baseline (excused as xfail in test.sh `preexisting_xfail`):

| Test file | CHERI fails | Native fails | Nature |
|-----------|-------------|--------------|--------|
| t/apache/acceptpathinfo.t | 7 | 7 (prefork-exact) | content-negotiation PATH_INFO (nondeterministic subtest ids, stable count 7) |
| t/modules/actions.t | 12 | 12 (identical ids) | mod_actions behavior vs test expectations |
| t/modules/include.t | 2 | 2 (tests 23-24) | mod_include SSI (needs libdatetime-perl, now installed) |
| t/modules/info.t | 1 (prefork only) | 1 (native prefork, line 71) | mod_info module-list mismatch under prefork |
| t/modules/rewrite.t | 1 (test 22) | 1 (test 22) | mod_rewrite |
| t/security/CVE-2009-1195.t | 29 | 29 (identical) | Options/AllowOverride semantics |
| t/security/CVE-2009-1890.t | 1 (test 7) | 1 (test 7) | range handling |
| t/ssl/ocsp.t | 1 (test 2) | 1 | OCSP stapling (env) |
| t/ssl/pha.t | 1 (test 4) | 1 | post-handshake auth |
| t/ssl/pr12355.t | 4 | 4 | SSL renegotiation PR |
| t/ssl/pr43738.t | 4 | 4 | SSL PR |
| t/ssl/proxy.t | 8 | 8 | mod_ssl proxy backend |

Oracle artifacts (scratch/ephemeral): native build `/tmp/native-build.sh` → `/usr/local/apache2-native`;
native TAP `/tmp/native-tap.log`. test.sh excuses each file ONLY up to its native count (count-based):
a CHERI build failing MORE subtests in a listed file, or ANY subtest in an unlisted file, fails the gate.

## Test Suite Analysis
<!-- Merged from scout (structure + research). Two real suites at this ref; Phase 2 chooses. -->
At tag 2.4.67 there are TWO real suites. **The dispatch assumed Apache::Test is BUNDLED under
`test/`; it is NOT.** `test/` is the modern pytest framework; Apache::Test lives in a separate repo.

### Option A — in-tree pytest framework (pyhttpd) — structure scout's RECOMMENDED gate
- **Location: IN-TREE** under `test/`: `conftest.py`, `pyhttpd/` (env.py, conf.py, config.ini.in,
  mod_aptest/), `test/modules/{core,http1,http2,md,proxy}`. Documented in `test/README.pytest`.
- Scale: 73 `test_*.py`, **538 `def test_` functions** — core=5, http1=13, http2=207, md=306,
  proxy=6. (Research scout counted 538 the same way.)
- Invocation: `pytest` from the source checkout against the INSTALLED httpd (`make install`
  mandatory). Subsets `pytest test/modules/core`, `pytest -k …`. Counts from the stdout summary
  or `--junit-xml`. NOT TAP. Default MPM `event`; `MPM=worker|prefork pytest …` overrides.
- **dlopen/DSO requirement (critical):** `HttpdTestSetup._add_aptest()` compiles
  `test/pyhttpd/mod_aptest/mod_aptest.c` via `apxs -c` and `LoadModule`s `mod_aptest.so` at runtime
  on EVERY suite setup (env.py:95, :185-198). The server MUST `dlopen` a purecap `.so` → requires
  `--enable-so`, a working purecap `apxs`, and runtime dlopen on Morello/musl. Almost certainly why
  the prior `--disable-so` static build could never run the real suite. Feature modules may stay
  static (env.py:144-150 writes a real `LoadModule` only if `mod_X.so` exists).
- **Offline install:** deps are pip/apt-installable, no CPAN: `apt-get install -y python3-pytest
  python3-openssl curl nghttp2-client` (README.pytest:8-14). Run NATIVE as the test client; add to
  `projects/httpd/Dockerfile`.

### Option B — classic Perl Apache::Test framework (`t/TEST`) — research scout's RECOMMENDED gate
- **Location: SEPARATE repo**, NOT bundled: Apache SVN `httpd-test/perl-framework`, GitHub mirror
  `apache/httpd-tests`. Must be cloned separately (CI does this: `test/travis_before_linux.sh:122`
  clones it into `test/perl-framework`). Apache::Test IS bundled *inside that repo* under
  `Apache-Test/` (`use lib qw(Apache-Test/lib)`), so **no CPAN is needed for Apache::Test itself**;
  its `Makefile.PL` has no `PREREQ_PM` and needs no network at configure time.
- Run path: `make install`, then `cd test/perl-framework; perl Makefile.PL -apxs $PREFIX/bin/apxs;
  make test` → reports **TAP**. The `-apxs` form wants a DSO-capable httpd; `-httpd` works with a
  static server + module config, and this suite does NOT dlopen a test module (the pytest fallback).
- **dlopen/DSO requirement:** does NOT require dlopen of a test module (starts httpd once with all
  modules). This is the fallback IF purecap musl dlopen proves unviable.
- **Offline install:** clone `apache/httpd-tests` at a compatible pinned ref; client Perl modules
  the TESTS need at runtime are apt-installable on Debian 13 (NO CPAN, no network): `libwww-perl`,
  `liburi-perl`, `libhttp-message-perl`, `libnet-ssleay-perl` + `libio-socket-ssl-perl` (mod_ssl),
  `libtime-hires-perl`, `libhttp-dav-perl` (mod_dav), `libcrypt-ssleay-perl`. **Hollowing risk:**
  tests SKIP (not fail) when a client module is absent — install the modules backing SSL/DAV and
  COUNT skips, or the suite silently shrinks (the prior port's exact failure).

### Honest scope (BOTH frameworks)
- **core / http1 / proxy: LOCAL-ONLY** — no external host. `core` (5) + `http1` (13) are the best
  first gate; `proxy` (6) spins up a second local backend httpd (proxy_port 5003). All bind local
  TCP 5001-5004/5100, no public net.
- **http2 (207): needs nghttp2** (`nghttp`/`h2load`, pkg `nghttp2-client`) — without it most
  fail/skip; requires a ported purecap nghttp2 lib to build `mod_http2`.
- **md (306): needs the `pebble` ACME server in `$PATH`** — absent → md tests SKIP
  (README.pytest:48-49). Reasonable to let md skip rather than port pebble.
- ldap/auth tests need a running slapd (out of scope unless ldap exercised). http2
  concurrency/timeout and parallel-load tests are timing-sensitive (loaded CI → spurious fails).

### Hollowing to AVOID (the prior port's exact failure)
Counting `httpd -V/-t/-M/-S/-l` smoke invocations as passes; `make test … || echo WARNING`
(swallowed, uncounted, unstraced); gating the real suite behind `perl -e 'use Apache::Test'` that
skipped when CPAN was unavailable. The reopen must (a) actually RUN a real suite, (b) under strace
with a zero-CHERI-fault gate covering EVERY enabled module, (c) count skips explicitly, (d) build
the broad module set so the suite exercises AP40 at runtime. Never edit assertions, never swallow
failures with `|| true`; allow-list only oracle-proven non-CHERI non-passers.

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| libtool-bin (standalone `libtool` binary) | build-time host tool | no (only `libtoolize` present on base) | project Dockerfile — `apt-get install libtool-bin` BEFORE `./buildconf` | APR's `./buildconf` fails with `buildconf: libtool not found` without it; `libtoolize` alone is insufficient. |

**BUILD-SYSTEM NOTE FOR FINALIZER (REQUIRED):** The `projects/httpd/Dockerfile` MUST
`apt-get install libtool-bin` before running `./buildconf` (it already does). `build.sh` now asserts
`command -v libtool` before buildconf so the missing-tool failure is caught early with a clear
message rather than an opaque buildconf error. Keep both in the recipe — this is the one real
build-system finding from Phase 4 triage.

**TEST-CLIENT DEPS AT BUILD TIME (REQUIRED, finalizer):** The `projects/httpd/Dockerfile` MUST
`apt-get install` the Gate-A client Perl modules + `libdatetime-perl` + `fuser` (psmisc) at BUILD
time, NOT rely on `test.sh`'s runtime apt (a cold `docker run` may have no network / apt and would
then SKIP those modules' tests → silent hollowing). The exact set (all Debian 13, no CPAN):
`libwww-perl liburi-perl libhttp-message-perl libnet-ssleay-perl libio-socket-ssl-perl
libtime-hires-perl libhttp-dav-perl libcrypt-ssleay-perl libdatetime-perl psmisc`. `test.sh` keeps
its runtime apt as a best-effort top-up AND keeps a HARD-FAILING per-module verification loop (a
missing required module fails the gate, so a cold run can never silently run zero or shrink). `fuser`
(psmisc) is used by `test.sh`'s orphan/port reaper (see below); if absent the reaper falls back to
killing orphaned httpd by path only.

**cherilinux.patch SOURCE SCOPE (REQUIRED, finalizer):** the patch (vs scratch tree `_work/httpd`
at the pinned ref) must cover the carried 9-file baseline PLUS the 5 new Phase-5 source files:
`include/scoreboard.h`, `server/mpm/event/event.c`, `server/mpm/worker/worker.c`,
`srclib/apr/strings/apr_snprintf.c`, `srclib/apr/dso/unix/dso.c`. The carried 9-file baseline is:
`srclib/apr/strings/apr_snprintf.c` (also AP01 %p — same file, already in the 5), `srclib/apr/tables/apr_hash.c`,
`srclib/apr/include/apr_general.h`, `srclib/apr/include/apr.h.in`, `modules/dav/fs/dbm.c`,
`modules/aaa/mod_auth_digest.c`, `modules/dav/fs/repos.c`, `modules/dav/main/liveprop.c`,
`modules/generators/mod_cgid.c` (see the Files Modified table for the full set). The module-enable
step lives in **build.sh** and the test harness (non-root user, orphan/port reaper, oracle xfail
accounting) lives in **test.sh** — these are RECIPE files, NOT part of the patch. The cloned
`perl-framework/` (Apache-Test submodule) and all build/test `*.log` files MUST NOT enter the patch.

**VALIDATION NOTES (finalizer, Phase 6) — check-patch.sh is structurally N/A for httpd's two-tree
layout.** `check-patch.sh httpd 1284d059…` reports `PATCH_CHECK: 1`, but this is a STRUCTURAL
FALSE-NEGATIVE, not a bad patch. check-patch.sh makes a disposable worktree of the scratch repo at
the pinned ref (1284d059 = the PURE httpd 2.4.67 release, BEFORE APR was force-added in the setup
baseline commit) and runs `git apply` there. At that ref `srclib/` contains only `Makefile.in` — no
`srclib/apr/` tree — so the patch's legitimate `srclib/apr/*` hunks (dso.c, apr.h.in, apr_general.h,
apr_snprintf.c, apr_hash.c) fail with `No such file or directory`. APR is a separately-cloned
bundled dependency, never committed at the httpd release ref. The **authoritative patch gate is the
Phase 7 Docker build**, which clones APR 1.7.5 + APR-util 1.6.3 into `srclib/` BEFORE `git apply`
— exactly as the prior committed httpd port was CI-validated. Finalizer PROVED the Docker flow:
in a throwaway worktree at 1284d059 with APR 1.7.5 + APR-util 1.6.3 freshly `git clone`d (fresh,
not the setup snapshot) into `srclib/`, `git apply --check projects/httpd/cherilinux.patch` returns
**rc=0** (clean), 13 files / +156 / -29, no pristine-APR source / no perl-framework/ / no *.log.

**METRIC RECONCILIATION (finalizer, Phase 6/7 — committed metric = reproducible Docker figure).**
Phase 7 docker validation PASSED (0 CHERI faults, purecap ELF verified, all gates green). The
reproducible Docker run on the lean `cheri-linux` base produced **9459/9459 countable** (Gate A 4577
subtests/MPM, 47 skipped test files/MPM = 32%, 0 faults), whereas the earlier dev-container
verify-test produced **9529/9529** (46 skipped files, ~4612 subtests/MPM, 0 faults). The ~70-test
(one-file/MPM) delta is ONE extra env-skipped optional Perl client test file in the clean image —
both runs are 0-fault and pass under the 50% skip ceiling. The **committed project.yaml `metrics`
(9459/9459/0) and the port-notes header reflect the REPRODUCIBLE Docker/CI artifact** (what ships +
what CI's binding `validate-port` gate measures), NOT the dev-container outlier. The patch is
unchanged (files_changed=13, insertions=156, deletions=29).

## Session Log
<!-- Append-only log of major events -->

### [2026-11-10] Setup — Phase 0 (REOPEN)
- Setup completed. Scratch tree: _work/httpd. Pinned ref: 1284d059e417308158be7594be7b14d321a2ac61 (tag 2.4.67). Cross-compile: no.
- Cloned upstream httpd (full clone), checked out pinned ref.
- Cloned APR 1.7.5 and APR-util 1.6.3 into srclib/ (nested .git removed, force-added since httpd .gitignore ignores srclib/apr*). Recorded pristine baseline commit `682c6e4a68` ("CHERI-WIP: baseline httpd 2.4.67 + APR 1.7.5 + APR-util 1.6.3 (pinned ref)").
- Applied the prior port's cherilinux.patch as the reopen baseline — **applied CLEANLY** (9 files: apr_snprintf.c, apr_hash.c, apr_general.h, apr.h.in, dbm.c, mod_auth_digest.c, repos.c, liveprop.c, mod_cgid.c). Committed as `6eac1bf9ff` ("CHERI-WIP: reopen baseline — prior port APR/httpd CHERI fixes (AP01/AP36/AP50)").
- Created port-notes.md FRESH from template (overwriting the committed hollow one).
- This is a REOPEN of a hollow port: prior test.sh never ran Apache::Test (swallowed/uncounted/unstraced); prior build disabled DSO/http2/lua/ldap/brotli (prefork-only). Reopen goal: real Apache::Test suite under a strace fault gate + broader module set. Prior APR work preserved as reopen baseline.

### [2026-11-10 21:35] Scribe — Phase 1 (Explore)
- Phase 1 (Scout — parallel) completed — merged 3 focused scout temp files (structure, patterns,
  research) into port-notes, then deleted them.
- **Project Info / Build System / Dependency Assessment / Recommended Configure Flags** filled from
  structure scout: autoconf+libtool+make, in-tree APR 1.7.5 / APR-util 1.6.3, `make install`
  mandatory, pre-seed `ac_cv_sizeof_*`, dep table (pcre2/openssl/zlib in sysroot; expat inline;
  nghttp2/lua/brotli/ldap not ported).
- **Anti-Pattern Scan Results + Active Anti-Patterns** merged from patterns scout: NEW AP58
  (worker_score.tid pthread_t in MAP_SHARED; worker/event only), NEW AP02/AP59 (apr_snprintf.c
  thread-id formatters silently print 0), AP46 (worker_score memcpy), AP54 (DSO cross-module
  tagging — the central lever), AP11 (sizeof(void*) probes); CAUTION/latent proxy_worker_shared
  `void *context`; carried baseline AP01/AP36/AP40/AP50. CHERI support check: NONE pre-existing.
- **Valuable prior-art** expanded with the 9-file baseline detail (+103/-27) and carry-forward
  items (AP40 proc_pthread serialization, musl dlsym(NULL)-after-dlclose, CWD-dependent APR tests).
- Added new **## Test Suite Analysis** section covering BOTH candidate frameworks (in-tree pytest
  vs separate-repo Perl Apache::Test), their offline-install facts, the dlopen/DSO requirement, and
  honest scope (core/http1/proxy local-only; http2 needs nghttp2; md needs pebble).
- **Architectural Decisions** recorded: "APR is the entire port", DSO-requires-dynamic-binary,
  prefer mods-static, AP40 RMM offset pattern.
- **Blockers / Open Questions** now lists the 5 Phase-2 user questions (test framework, module
  linkage, MPM, extra-dep scope, optional APR CuTest 2nd gate).
- No source/recipe edits; nothing committed (supervisor/finalizer own commits). Header:
  last_agent=scribe, phase/status unchanged.

### [2026-11-10] Planner — Phase 2 (Plan, MODE: questions)
- Reviewed the merged Phase-1 scout findings (Test Suite Analysis, Dependency Assessment,
  Active Anti-Patterns, Architectural Decisions, Open Questions).
- Formulated 5 structured user questions for the supervisor to present via AskUserQuestion:
  (1) test framework / fault-gate — pytest vs Perl Apache::Test vs both;
  (2) module linkage & DSO scope (AP54) — all-static vs real mod_so DSO vs hybrid;
  (3) MPM set to build/test — prefork vs worker/event vs all three;
  (4) extra-dependency module scope — defer http2/lua/ldap/brotli vs include some;
  (5) optional APR CuTest suite (446 tests) as a second fault gate.
- **STATUS: questions PENDING with the user.** plan.json NOT yet written (that is MODE: plan).
  No source/recipe edits. Header: last_agent=planner.

### [2026-11-10] Planner — Phase 2-3 (Plan, MODE: plan)
- Read all User Decisions (authoritative) and implemented each: Perl Apache::Test gate (clone
  apache/httpd-tests @ pinned trunk 2879045700 + Apache-Test submodule; apt client Perl modules,
  no CPAN; offline bootstrap `perl Makefile.PL -apxs /usr/local/apache2/bin/apxs`; run t/TEST under
  strace for event AND prefork; TAP parsed; executed>0 asserted + skip ratio bounded <=50%);
  real DSO (`--enable-so --enable-mods-shared=most` + explicit `=shared` proxy family/slotmem-shm/
  socache-shmcb/watchdog/cgi+cgid/rewrite/headers/dav/ssl/deflate); all three MPMs loadable
  (`--with-mpm=event --enable-mpms-shared=all`); defer http2/lua/ldap/brotli (explicit `--disable-*`);
  `make install` to /usr/local/apache2; APR ABTS/CuTest (~446) as Gate B from srclib/apr/test.
- Build: DYNAMIC (dropped -static -all-static; kept -fuse-ld=lld), -Wno-error to surface all CHERI
  warnings (never suppress), PCRE2/OpenSSL/zlib from sysroot, expat inline, pcre2-config shim,
  libtool passthrough patch+grep on all three scripts, ac_cv_sizeof_* exported for APR+APR-util
  (AP11). Install prefix /usr/local/apache2 recorded in plan.json. build.sh honors
  CHERI_CONFIGURE_ONLY=1 for a fast configure-only dry-run.
- Scripts written to projects/httpd/{build.sh,test.sh,smoke.sh} and mirrored to _work/httpd/
  (finalizer copies scratch -> recipe). smoke_command = `bash projects/httpd/smoke.sh` (dynamic
  event-MPM httpd, all shared modules LoadModule'd, one request under strace, 0 faults) — catches
  AP54-at-LoadModule + AP58 each cycle.
- plan.json written to _work/httpd/plan.json and VALIDATES against plan.schema.json.
- Anti-patterns to address: AP58, AP02/AP59, AP46, AP54 (per-module DSO), AP40 proc_pthread
  carry-forward; carried AP01/AP36/AP50/AP40-RMM/AP11.
- CAVEAT (noted in plan.json risks + build.sh/test.sh comments): the configure DRY-RUN was NOT
  executed this dispatch (turn-limit pressure) — the build-fixer/triage should run build.sh (or
  CHERI_CONFIGURE_ONLY=1) first to confirm the full flag set configures; a few `--enable-<mod>=shared`
  names and the Apache::Test prefork MPM-swap are best-justified choices to verify at runtime.
- Header: last_agent=planner, phase="Phase 3 (Scripts)", difficulty=high (drives fix-loop
  goal-stall window K). No source/recipe commits (supervisor/finalizer own commits).

### [2026-11-10 22:40] cheri-triage — Phase 4 (Build)
- **Configure dry-run (CHERI_CONFIGURE_ONLY=1): PASS (exit 0).** `./configure` accepts the FULL
  flag set unchanged — no flag rejected, no module name wrong. All 3 MPMs supported
  (event/prefork/worker; event default); mod_ssl / mod_dav{,_fs,_lock} / mod_cgi{,d} / mod_rewrite /
  mod_slotmem_{shm,plain} / mod_socache_shmcb / mod_watchdog / full proxy family all enabled as
  `shared`; disabled set (http2, proxy_http2, lua, ldap, authnz_ldap, brotli, heartbeat,
  heartmonitor, lbmethod_heartbeat) confirmed `no`. CFLAGS carry full purecap flag set +
  -Wcheri*; both APR trees' ac_cv_sizeof_* pre-seeds took. No `--enable-<mod>=shared` was rejected.
  Benign: `configure: WARNING libcurl/libjansson not found` (mod_md path, not in our set).
- **BUILD-SYSTEM FINDING (build-fixer MUST apply to build.sh + Dockerfile):** `./buildconf` fails
  with `buildconf: libtool not found` because only `libtoolize` is present — APR's buildconf needs
  the standalone `libtool` BINARY (Debian `libtool-bin`). build.sh does NOT install it and will
  fail at Phase 4 (buildconf) on a clean base. **Fix:** ensure `libtool-bin` is installed before
  `./buildconf` (apt-get in the Dockerfile; build.sh should assert `command -v libtool`). Triage
  installed libtool-bin to let the dry-run + full build proceed; this must be made reproducible.
- **Full build (triage.sh httpd): BUILD_EXIT 0 — 0 compile/link errors, 0 CHERI warnings, 0 files.**
  Genuine full DSO build verified: installed `/usr/local/apache2/bin/httpd` is
  `EF_AARCH64_CHERI_PURECAP`; 93 `.so` modules built, all three mod_mpm_*.so present; sampled
  mod_ssl.so / mod_mpm_event.so / mod_proxy.so each confirmed purecap ELF. The new dynamic
  DSO/apxs path compiles clean on top of the 9-file known-good baseline patch.
- **Why no compile errors despite anticipated APs:** AP58 (worker_score.tid pthread_t in MAP_SHARED),
  AP02/AP59 (apr_snprintf %pT/%pt), AP46 (worker_score memcpy), AP40 (proc_pthread serialization),
  AP54 (per-module DSO cross-module TLS/global tagging) are all RUNTIME faults (CHERITAG/CHERIPERM/
  CHERIBNDERR) — not observable in a build log. They surface in Phase 5 (test), not here. The
  compile-time baseline (AP01/AP36/AP50/AP40-RMM) was already satisfied by the re-applied patch.
- **Handoffs:** errors-by-file.json (0 errors, files:[]) and triage-partition.json (sequential,
  parallelism 1, no shared headers) written and schema-validated; PARTITION_OK.
- **Strategy:** sequential / parallelism 1 — nothing to fan out at build time. Phase 4 build-fix
  loop has only the libtool-bin build.sh/Dockerfile fix to apply, then re-verify; real CHERI work
  is in Phase 5.

### [2026-11-11] test-fixer — Phase 5 (Test), cycle 1
- **Smoke gate PASSES, 0 CHERI faults.** Root-caused the event/worker startup crash to **AP58**:
  `worker_score.tid` is `apr_os_thread_t` (pthread_t = 16-byte capability) stored into the
  MAP_SHARED scoreboard → CHERIPERM (si_code 0xd) at thread start. Fixed by re-typing the field to
  `apr_uint64_t` under `__CHERI_PURE_CAPABILITY__` and storing `(apr_uint64_t)(ptraddr_t)
  apr_os_thread_current()` (event.c, worker.c). Also fixed the correctness twin **AP59**
  (conv_os_thread_t/_hex in apr_snprintf.c silently printed 0 because sizeof(pthread_t)==16 matched
  neither union case) by extracting the capability address.
- **AP54 de-risked:** all 89 shared feature modules (proxy family, ssl, dav, rewrite, cache,
  socache, deflate, cgi/cgid, session, …) `dlopen` and serve under the event MPM with 0 CHERI
  faults — real DSO (the user's chosen harder path) works on this musl purecap target; no module
  needed a static fallback. APR_USE_PROC_PTHREAD_SERIALIZE=0 here, so the AP40 proc_pthread
  carry-forward stayed dormant (not needed).
- **Gate B (APR CuTest): 446/446, 0 faults.** Fixed 2 testdso failures (musl behavioral, NOT CHERI):
  `apr_dso_sym` on an unloaded (NULL) handle fell through to `dlsym(RTLD_DEFAULT)` (global search);
  musl dlclose is a no-op so the symbol persisted. Now returns APR_ESYMNOTFOUND for a NULL handle.
  Also: Gate B now builds the full APR helper/DSO set (`make all`), fixing testproc/testsock/
  testpipe/testflock/testdso helper-missing failures.
- **Gate A (real Perl Apache::Test) now RUNS** (was 0 tests): (1) run as a non-root user
  (`apachetest`) — Apache::Test hard-refuses root; (2) enable the full built module set in the
  installed default conf so the suite's proxy/ssl/dav/session configs + mod_test_session's DSO
  symbol dep resolve; (3) +libdatetime-perl for include.t; (4) rewrote TAP parsing for the
  Test::Harness summary format. event: 4612 exec / 4542 pass / 70 xfail; prefork: 4612 / 4541 / 71;
  **0 CHERI faults** both MPMs.
- **Native oracle:** built glibc non-purecap httpd+APR from identical sources/89-module config
  (`/usr/local/apache2-native`) and ran the same perl-framework; ALL 12 failing files fail
  IDENTICALLY natively → oracle-proven pre-existing/upstream (not CHERI). test.sh excuses them
  count-based (`preexisting_xfail`), reported as xfail, never silenced; any excess fails the gate.
- **Result: CHERI_PIT_TESTS 9529/9529, 0 CHERI faults, all gates pass.** 141 pre-existing xfail
  (oracle-proven) counted+reported. ap-sites.json written (AP58×3, AP59×2).

### [2026-11-10 23:10] Scribe — Phase 4 (Build)
- Phase 4 (Build) completed — 0 files modified (build was CLEAN; no build-fixer dispatch needed),
  0 anti-patterns resolved at build time (all substantive APs are RUNTIME, deferred to Phase 5).
- **Authoritative build facts (from verify-build.sh / header, not self-report):** build_status=success,
  0 compile/link errors, 0 CHERI warnings, purecap_verified=true. Installed `httpd` + 93 `.so`
  modules all `EF_AARCH64_CHERI_PURECAP`; the binary ELF lives at `_work/httpd/.libs/httpd`
  (source-root `httpd` is a libtool wrapper script). Full dynamic/DSO build with all 3 MPMs
  (prefork/worker/event) + all feature modules as `.so` built with 0 errors/0 warnings.
- **Anti-pattern status updated:** carried baseline AP01/AP36/AP50/AP40-RMM confirmed compile-clean;
  AP11 confirmed mitigated (configure dry-run PASS, exit 0). Substantive APs AP58, AP02/AP59, AP46,
  AP40-proc_pthread, and AP54 (DSO cross-module tagging) are RUNTIME faults — not observable in a
  build log — and are marked deferred to Phase 5.
- **Build-system finding recorded for finalizer:** project Dockerfile MUST `apt-get install
  libtool-bin` before `./buildconf` (it already does); build.sh now asserts `command -v libtool`.
  Added to Dependencies & Infra Suggestions.
- **Scratch-tree commit:** committed the Phase-3/4 working artifacts in `_work/httpd` (build.sh,
  test.sh, smoke.sh, plan.json + triage handoffs) with a `CHERI-WIP:` message. No monorepo recipe
  committed (finalizer/Phase 8 own `projects/httpd/`).
- Header machine fields unchanged (phase="Phase 4 (Build)"); header validates against schema.

### [2026-11-11] test-fixer — Phase 5 (Test), cycle 2 (re-dispatch: cold-run reproducibility)
- **Root cause of the supervisor's "Gate A ran ZERO tests" (both MPMs) + exit 144.** 144 = 128+16
  = killed by SIGSTKFLT, this sandbox's runaway-process watchdog. A prior suite run killed mid-flight
  left ORPHANED installed-httpd children bound to the Apache::Test harness ports (8529 + per-vhost
  range); those have NO pid file for `t/TEST -stop-httpd` to find. The supervisor's next cold run
  then could not bind 8529 for EITHER MPM → the harness started and reported ZERO tests → the
  anti-hollow guard correctly fired. The suite itself is correct and NOT hollow — it was poisoned by
  prior-run debris, not broken.
- **Reproduced BOTH states cleanly.** First I confirmed a single cold `t/TEST <file>` (with and
  without strace-under-runuser) auto-configures and passes (134 tests). Then a full cold
  `verify-test.sh` from the committed state PASSED on the UNHARDENED script in my (clean) env —
  GATE_A[event] 4612/0 faults, GATE_A[prefork] 4612/0 faults, GATE_B 446/446, VERDICT SUCCESS,
  METRIC_TEST_GOAL 0 — proving the zero was transient orphan-port poisoning, not a code or parse bug.
- **Hardened test.sh (no source/code change; harness-only):** (1) reap orphaned
  `$PREFIX/bin/httpd` + stray harness perl and `fuser -k` the harness port range (8500-8600) before
  each MPM run, so prior-run debris can never poison a cold invocation; (2) truncate the suite's own
  log per run (was `tee -a`); (3) re-pin + re-init perl-framework/Apache-Test submodule and
  HARD-FAIL if `t/TEST` / `Apache-Test/lib` is missing (a partial clone would run zero); (4) enforce
  the documented skip-ratio ceiling (fail if > 50% of test FILES wholly skipped); (5) on a
  zero-tests run, dump harness error_log + bind-failure lines for diagnosis instead of a bare ZERO.
- **Confirmed prefork Gate-A genuinely runs mpm_prefork** (sed-patched conf survives `-start-httpd`;
  `[mpm_prefork:notice] AH00163`). The "using event MPM" banner is a cosmetic cached string only.
- **Finalizer requirement recorded:** Dockerfile must install the Gate-A Perl client modules +
  libdatetime-perl + psmisc (fuser) at BUILD time (runtime apt is fragile on a cold `docker run`).
- ap-sites.json written (phase=test, cycle=2, sites[] empty — harness-only fix, no AP recurrence),
  schema-valid. Re-ran hardened verify-test.sh to prove a cold pass (output pasted in handback).

### [2026-11-11] scribe — Phase 5 (Test) consolidation
- **Phase 5 (Test) completed — 9529/9529 tests passing, 0 CHERI faults.** Independently re-verified
  by the supervisor's cold verify-test.sh (VERDICT: SUCCESS). test-fixer ran 2 cycles.
- **Test Results section updated to authoritative counts:** countable total 9529/9529, 0 faults;
  pre-existing xfail 141 (oracle-proven non-CHERI); executed incl. xfail 9670. Gate A (apache/httpd-tests
  @ pinned 2879045700…) full suite for BOTH event and prefork, ~4612 subtests/MPM, 0 faults, skip-file
  ratio 31% (under the 50% ceiling). Gate B (APR ABTS/CuTest) 446/446, 0 faults. Replaced the stale
  cycle-1 figures (146 files / 4513 subtests / 4445-4444 pass).
- **Active Anti-Patterns table reconciled to final Phase-5 status:** AP58 RESOLVED (3 sites:
  include/scoreboard.h:98, server/mpm/event/event.c:2171, server/mpm/worker/worker.c:760 — pthread_t→
  (apr_uint64_t)(ptraddr_t)); AP02/AP59 RESOLVED (apr_snprintf.c:486 conv_os_thread_t / :666
  conv_os_thread_t_hex — %pT/%pt extract cap address); AP46 RESOLVED (by the AP58 fix); AP54 RESOLVED/
  DE-RISKED (all ~89 shared feature modules dlopen + serve 0 faults under event AND prefork — Real-DSO
  works, no static fallback); AP40 proc_pthread DORMANT (APR_USE_PROC_PTHREAD_SERIALIZE=0, not needed);
  AP40/AP46 proxy context DORMANT (latent/benign); dso.c behavioral fix RESOLVED (NULL-handle dlsym →
  APR_ESYMNOTFOUND, non-CHERI root-cause). Carried AP01/AP36/AP50/AP40-RMM/AP11 left intact.
- **Phase-5 anti-pattern resolution count: 5 CHERI/behavioral items resolved** (AP58, AP02/AP59, AP46,
  AP54, dso.c behavioral); 2 dormant (AP40 proc_pthread, AP40/AP46 proxy context).
- **Finalizer notes recorded prominently (Dependencies & Infra section):** (1) BUILD-TIME apt — libtool-bin
  + the Gate-A Perl client modules (libwww-perl liburi-perl libhttp-message-perl libnet-ssleay-perl
  libio-socket-ssl-perl libtime-hires-perl libhttp-dav-perl libcrypt-ssleay-perl libdatetime-perl) +
  psmisc (fuser); runtime apt in test.sh is a fragile fallback with a hard-failing per-module check.
  (2) cherilinux.patch source scope — carried 9-file baseline PLUS the 5 new Phase-5 files; module-enable
  lives in build.sh and the test harness in test.sh (recipe files, not the patch); cloned perl-framework/
  and build/test logs must NOT enter the patch.
- Header: `last_agent=scribe`; phase kept at `Phase 5 (Test)`. Header validates against schema.
- No monorepo recipe deliverables committed (finalizer/Phase 8 own projects/httpd/ patch+Dockerfile+
  project.yaml). This port-notes.md consolidation committed on the worktree branch with a CHERI-WIP: prefix.

### [2026-11-11] finalizer — Phase 6 (Finalize)
- Assembled the `projects/httpd/` recipe. Deliverables written/refreshed: `cherilinux.patch`,
  `Dockerfile`, `project.yaml`, `PATCHES.md`. Confirmed `build.sh`, `test.sh`, `smoke.sh` already
  present and byte-identical to the `_work/httpd` versions (no changes needed). No `install.sh`
  (kind: application).
- **cherilinux.patch regenerated from the PRISTINE baseline** commit 682c6e4a68 → HEAD, filtered to
  SOURCE files only (excluded committed recipe/handoff files: build.sh, test.sh, smoke.sh, plan.json,
  errors-by-file.json, triage-partition.json, .cheri-shims/, ap-sites.json). Result: **13 source
  files, +156 / -29** — the carried 9-file baseline (apr_snprintf.c, apr_hash.c, apr_general.h,
  apr.h.in, dbm.c, mod_auth_digest.c, repos.c, liveprop.c, mod_cgid.c) PLUS the 4 new Phase-5 files
  (include/scoreboard.h, server/mpm/event/event.c, server/mpm/worker/worker.c, srclib/apr/dso/unix/dso.c;
  apr_snprintf.c overlaps). No pristine APR source, no perl-framework/, no *.log in the patch.
- **Patch verified to apply cleanly (git apply --check rc=0) against the pristine baseline**
  (httpd@1284d059 + APR 1.7.5 + APR-util 1.6.3 in srclib/) — i.e. the exact tree the Dockerfile
  produces after cloning APR/APR-util, before `git apply`. NOTE: `check-patch.sh httpd 1284d059…`
  reports PATCH_CHECK:1 because it checks out httpd@ref in a bare worktree WITHOUT cloning APR into
  srclib/, so the srclib/apr/* hunks have no files to apply against — inherent to httpd's two-tree
  layout (same as the prior httpd recipe); the Dockerfile clones APR before `git apply`.
- **project.yaml**: status=wip (CI flips to ported), kind=application, deps=[pcre2 (build-pcre2.sh),
  openssl (library port, build-dep.sh), zlib (library port, build-dep.sh)], anti_patterns=[AP01, AP11,
  AP36, AP40, AP46, AP50, AP58, AP59] (all present in ap-table.md; AP54 de-risked, documented in
  PATCHES.md, no code change). Deterministic metrics: files_changed=13, insertions=156, deletions=29,
  tests_passing=9529, tests_total=9529, cheri_faults=0 (test counts copied verbatim from the header
  test: block). build_timeout=3h, test_timeout=1h. No hand-written validation block.
- **Provenance**: recorded `plugin_version: "0.3.15"` in the header (setup had omitted it — 0.3.15 is
  the installed plugin version that produced this port, matching the same-era sqlite port). provenance.sh
  then emitted ported_with=cheri-pit@0.3.15, guide_version="1.0.50", model_versions=[unknown], pasted
  verbatim into project.yaml.
- **Dockerfile** (ARG CHERI_LINUX_IMAGE + FROM ${CHERI_LINUX_IMAGE}): BUILD-TIME apt — libtool-bin,
  psmisc (fuser), and the Gate-A client Perl modules (libwww/liburi/libhttp-message/libnet-ssleay/
  libio-socket-ssl/libtime-hires/libhttp-dav/libcrypt-ssleay/libdatetime-perl); purecap deps via
  /opt/cheri-deps (pcre2, openssl, zlib); clone httpd@ref then APR 1.7.5 + APR-util 1.6.3 into srclib/;
  COPY+git apply cherilinux.patch; COPY build.sh + smoke.sh; RUN build.sh; verify
  /usr/local/apache2/bin/httpd is EF_AARCH64_CHERI_PURECAP; COPY test.sh /tmp/test.sh (NOT run in build).
- **Gate: `validate-port.sh httpd` PASSES (valid: httpd, rc=0).** Removed no stray scout files (none
  present). Header: last_agent=finalizer, phase "Phase 6 (Finalize)", dispatch counters untouched.

### [2026-11-11 12:43] Scribe — Phase 6 (Finalize)
- Phase 6 (Finalize) completed — projects/httpd/ recipe generated and consolidated in port-notes.
- **Reviewed for consistency with the finalizer's recipe** (cherilinux.patch, Dockerfile, project.yaml,
  PATCHES.md, build.sh/test.sh/smoke.sh). All port-notes sections are coherent with the committed recipe:
  - **Files Modified** (13 source files) matches the patch scope recorded in "cherilinux.patch SOURCE
    SCOPE" (9-file carried baseline incl. apr_snprintf.c + 4 new Phase-5 files: scoreboard.h, event.c,
    worker.c, dso.c) and the finalizer's +156/-29 / 13-file count. build.sh/test.sh listed as RECIPE
    files (not patch). No duplicate rows.
  - **Active Anti-Patterns** cross-references Files Modified; the project.yaml anti_patterns list
    [AP01, AP11, AP36, AP40, AP46, AP50, AP58, AP59] is fully reflected (AP54 documented as
    DE-RISKED/no-code-change, AP02 tracked with AP59). The two AP40 rows and the AP40/AP46 row are
    distinct sites (mod_auth_digest.c RMM; mod_proxy.h/proxy_util.c dormant; apr.h.in proc_pthread
    dormant) — not duplicates, left intact.
  - **Test Results** (9529/9529, 0 CHERI faults) matches the header test: block and the project.yaml
    metrics copied verbatim by the finalizer.
  - **Dependencies & Infra Suggestions** complete and well-formatted: libtool-bin host-tool suggestion
    + the REQUIRED build-time apt sets (Gate-A client Perl modules, libdatetime-perl, psmisc) +
    cherilinux.patch SOURCE SCOPE + VALIDATION NOTES (check-patch.sh structural N/A for httpd's
    two-tree layout; Docker-way `git apply --check` proven rc=0; Phase 7 Docker is the real gate).
- **Scratch tree (_work/httpd): nothing to commit.** No modified tracked files — all Phase-5 source
  work (dso.c, scoreboard.h, event.c, worker.c, apr_snprintf.c) and recipe files (build.sh, test.sh,
  smoke.sh) are already committed (HEAD 00e583c868). The only untracked items are build/test *.log
  files, ap-sites.json, and the cloned perl-framework/ submodule — transient artifacts the finalizer
  excluded from the patch; not committed (per workspace-layout: logs/artifacts are not deliverables).
- **Monorepo recipe deliverables NOT committed here** — projects/httpd/{cherilinux.patch, Dockerfile,
  project.yaml, PATCHES.md, port-notes.md} stay uncommitted on this worktree branch; the Phase 8
  scribe commits them (DCO-signed, CHERI-PIT author) on branch cheri-pit/httpd after Phase 7 Docker
  validation. This port-notes consolidation is the only Phase-6 change and is left for the Phase 8
  commit alongside the rest of the recipe.
- Header: last_agent=scribe (via set-header.sh); phase kept at "Phase 6 (Finalize)"; dispatch counters
  untouched. Header validates against the schema.

### [2026-11-11] Finalizer — Phase 6/7 (metric reconciliation)
- TIGHT metric reconciliation after Phase 7 Docker validation PASSED (0 CHERI faults, purecap ELF
  verified, all gates green). Synced the committed test metric to the REPRODUCIBLE Docker/CI figure.
- project.yaml `metrics`: tests_passing/tests_total 9529→**9459**, cheri_faults=0 (unchanged). Patch
  metrics UNCHANGED (files_changed=13, insertions=156, deletions=29 — the patch did not change).
- Updated port-notes "Test Results" prose + "VALIDATION NOTES" to record BOTH observations honestly:
  reproducible Docker/CI = 9459/9459 (47 skipped files/MPM, 32%, 0 faults) = committed/canonical;
  dev-container verify-test = 9529/9529 (46 skipped, 31%, 0 faults) = one extra env-skipped optional
  Perl client test file. Both are legitimate 0-fault counted-skip runs under the 50% ceiling; CI's
  validate-port (Phase 7 Docker build) is the binding gate, so the Docker figure is committed.
- Added a one-line note in PATCHES.md that the committed metric is the reproducible Docker figure.
- Did NOT change cherilinux.patch, Dockerfile, build.sh, test.sh, smoke.sh, or any dispatch counter.
- Header: last_agent=finalizer; phase kept "Phase 7 (Validate)". Re-ran validate-port.sh httpd — PASS.

### [2026-11-11] guide-updater — Phase 8 (Guide Update)
- Updated the single-source porting guide with lessons from the httpd 2.4.67 full/DSO reopen.
  **No new AP numbers minted** — all content maps to EXISTING append-only APs (AP58, AP59, AP54),
  added as new httpd instances/refinements.
- **anti-patterns-runtime.md**: added an httpd instance to the **AP58** section (scoreboard
  `worker_score.tid` = pthread_t capability in MAP_SHARED → CHERIPERM 0xd; store as
  `(apr_uint64_t)(ptraddr_t)`; resolves AP46 read side; live only under worker/event). Added an
  **AP54 IMPORTANT REFINEMENT** subsection — httpd is a strong counterexample: real DSO with ~89
  `dlopen`'d modules runs 0 faults because cross-module access goes via APR's registered
  hook/optional-function table, not raw cross-module globals/TLS (with a SAFE-vs-FAULTS table).
- **anti-patterns-compile.md**: added an httpd CONFIRMED instance to the **AP59** section —
  `apr_snprintf.c` `%pT`/`%pt` thread-id formatters punned pthread_t through a `switch(sizeof)`
  that matched neither case on purecap (sizeof==16) → silently printed 0; compiles clean, no
  si_code; baseline had fixed only `%p`.
- **ap-table.md**: refined the **AP54** FIX cell (real DSO safe via registered hook/function
  table — Apache httpd, no static fallback). No new rows, no reserved placeholders.
- **project-notes.md**: added the "httpd 2.4.67 full/DSO reopen" row to the Port Difficulty
  Comparison table (High — 13 files +156/-29, 9459/9459 tests 0 faults, full module set + all 3
  MPMs); added a full "Apache httpd 2.4.67 full/DSO reopen lessons" subsection (AP58/AP59/AP54
  counterexample, the non-CHERI `apr_dso_sym` NULL-handle fix, two-tree layout + check-patch
  structural N/A, the real Perl Apache::Test suite + anti-hollow harness lessons, dormant AP40
  proc_pthread, project Docker deps); refined the "Common hard patterns" extension-modules bullet
  with the httpd DSO counterexample.
- **Dependencies (Part 2)**: NO new dependencies and NO new infra suggestions. All project Docker
  deps (libtool-bin, psmisc, and the 9 Perl client modules + libdatetime-perl) are already present
  in `projects/httpd/Dockerfile` (confirmed) — project-specific, correctly NOT in infra/. No new
  COMMON purecap dependency surfaced.
- **Version (Part 3)**: `bump-version.sh` → VERSION_BUMPED: 1.0.50 → 1.0.52 (skipped 1.0.51,
  ports-v1.0.51 tag exists). Header `guide_version` updated to 1.0.52.
- No commit (the Phase 8 final scribe commits + tags guide-v). Header: last_agent=guide-updater.

### [2026-11-11] Scribe — Phase 8 (FINAL PASS — BLOCKED on gate)
- Final documentation pass. Consolidated port-notes: resolved the leftover Dispatch Context
  template scaffolding into a final-state summary; verified all sections complete (no placeholder
  text remains in Project Info / Files Modified / Active Anti-Patterns / Test Results /
  Dependencies & Infra Suggestions).
- Header validate-port.sh --file → rc=0 (header schema valid).
- **BLOCKER: full gate `validate-port.sh httpd` → rc=1** — `guide_version mismatch: port-notes
  '1.0.52' != project.yaml '1.0.50'`. The guide-updater bumped guide/VERSION 1.0.50→1.0.52 in
  Phase 8 (after the finalizer last ran), so project.yaml line 37 `guide_version` is stale.
  project.yaml is a finalizer-owned deliverable the scribe must NOT edit. Per the dispatch step 5,
  STOPPED before committing — did NOT produce the 2-commit delivery and did NOT tag.
- REQUIRED next action: re-dispatch cheri-finalizer to sync project.yaml `guide_version` →
  "1.0.52", re-run the gate (expect rc=0), then re-run this final scribe pass to set the terminal
  header and produce the recipe+guide commits and ports-v1.0.52 / guide-v1.0.52 tags.
- Header left at phase="Phase 8 (Guide Update)", status=in-progress (NOT falsely "completed").
  Dispatch counters UNCHANGED (build_fixer_dispatches=0, test_fixer_dispatches=2,
  finalizer_dispatches=2).

### [2026-11-11] Scribe — Phase 8 (FINAL PASS — delivered)
- Blocker RESOLVED: supervisor synced project.yaml `guide_version` → "1.0.52" (now consistent
  across project.yaml, guide/VERSION, and port-notes header). Full gate
  `validate-port.sh httpd` → rc=0; header `validate-port.sh --file` → rc=0.
- Terminal header set: phase="Phase 8 (Complete)", status=completed, build_status=success,
  test_status=success, last_agent=scribe. Dispatch counters UNCHANGED (build_fixer_dispatches=0,
  test_fixer_dispatches=2, finalizer_dispatches=2).
- Clean 2-commit delivery on branch cheri-pit/httpd (git reset --soft d073a77, no content lost):
  Commit A (recipe, projects/httpd/) tagged ports-v1.0.52; Commit B (guide, guide/) tagged
  guide-v1.0.52. Both authored CHERI-PIT <noreply@sift.net>, DCO signed-off.
- Phase 8 completed — CHERI purecap port finalized. 13 files +156/-29, AP58/AP59 resolved +
  AP54 DSO de-risked; 9459/9459 tests passing, 0 CHERI faults. status wip → CI earns ported.
