# httpd — CHERI Linux (Morello) Port Patches

**Project**: httpd (Apache HTTP Server 2.4.67)
**Total files changed**: 13
**Lines added/removed**: +156 / -29
**Patch file**: `cherilinux.patch`

> **Committed test metric** = the reproducible Docker/CI figure (9459/9459 passing, 0 CHERI faults
> on the lean `cheri-linux` base), not the fuller dev-container run (9529/9529); the ~70-test delta
> is one optional env-skipped Perl client test file. See port-notes "Test Results" / "VALIDATION
> NOTES" for the full reconciliation.

## Summary

Apache HTTPD itself is almost entirely CHERI-clean; the port is overwhelmingly a port of its
bundled **APR 1.7.5** (with APR-util 1.6.3) plus a handful of mechanical integer-as-`void*` casts
in modules. The core CHERI problems addressed:

- **Pointer ↔ integer round-trips (AP01)** — APR and several modules stored/rebuilt pointers
  through `long`/`uint64_t`, which on purecap is 8 bytes and cannot hold a 16-byte capability
  (truncates / clears the tag). Fixed with `uintptr_t`/`intptr_t` round-trips and `ptraddr_t`
  address extraction.
- **Pointer-width configuration probes (AP11)** — APR derives its `apr_uintptr_t` type from
  `sizeof(void*)`; under purecap `sizeof(void*) == 16 != sizeof(long)`, so the legacy fallthrough
  picked an 8-byte type. Fixed in `apr.h.in`, and the autoconf `sizeof` probes are pre-seeded in
  `build.sh`.
- **Capability alignment (AP36)** — `APR_ALIGN_DEFAULT` was 8; capability loads/stores require
  16-byte alignment or httpd `BUS_ADRALN`s at startup.
- **Hash-seed pointer arithmetic (AP50)** — XOR of a pointer into the hash seed must operate on
  `ptraddr_t`, not the whole capability.
- **Capabilities in MAP_SHARED shared memory (AP58 / AP46)** — the worker scoreboard stored a
  `pthread_t` (a 16-byte capability on Morello) into a MAP_SHARED region, faulting CHERIPERM
  (si_code 0xd) at thread start; the whole `worker_score` is also bulk-`memcpy`'d (AP46).
- **Thread-id string formatters (AP59)** — APR's `%pT`/`%pt` punned `pthread_t` through a
  `u64`/`u32` union plus a `switch(sizeof)`, which matches neither case at `sizeof==16` and
  silently prints `0`.
- **Shared-memory pointer fields (AP40)** — mod_auth_digest's shm client hash table stored raw
  pointers; converted to APR RMM relocatable offsets (the sanctioned shm pattern).

One non-CHERI **musl behavioral** fix in `dso.c` is also carried (unloaded-handle `dlsym`).

## Design Decisions

- **Full, real DSO build (AP54 de-risked — the headline finding of this reopen).** The user chose
  the harder path: build `--enable-so` with the broad feature-module set as loadable `.so`
  (`--enable-mods-shared`) and all three MPMs, rather than static linking. At runtime **all ~89
  shared feature modules `dlopen` and serve with 0 CHERI faults under both the event and prefork
  MPMs** — the musl purecap dynamic linker does NOT mis-tag the cross-module symbol/TLS references
  for this module set. **No static fallback (`--enable-mods-static`) was needed.** AP54 therefore
  required no source change; it is recorded here because the DSO path was the central runtime risk
  and is now proven to work on musl purecap.
- **APR is the whole port.** All substantive defects live under `srclib/apr/`; httpd application
  code needed only mechanical `(void*)(long)` → `(void*)(intptr_t)` cast repairs in a few modules.
- **AP40 via APR RMM, not a bespoke shm-pointer layer.** mod_auth_digest reuses APR's relocatable
  memory manager (`apr_rmm_off_t` offsets converted at access via `apr_rmm_offset_get`/
  `apr_rmm_addr_get`), which is cleaner than a custom offset scheme and lets the MAP_SHARED
  modules stay enabled.
- **AP40 proc_pthread serialization stayed DORMANT.** This build runs with
  `APR_USE_PROC_PTHREAD_SERIALIZE=0` (POSIX-semaphore serialization), so the APR 1.7.6
  carry-forward (pthread mutexes in MAP_SHARED carry capability fields) was not needed; enabling
  event/worker produced 0 faults without it.
- **CHERI edits are `__CHERI_PURE_CAPABILITY__`-guarded** where they change types/layout
  (`apr.h.in`, `apr_general.h`, `scoreboard.h`, the thread-id formatters), so the identical sources
  build and behave unchanged natively — which is what let the native oracle classify every
  remaining test failure as pre-existing/upstream rather than CHERI.

## Changed Files

### `srclib/apr/include/apr.h.in`

**Change type**: pointer-width type selection (AP01 / AP11)

**What**: Added a `__CHERI_PURE_CAPABILITY__` branch so `apr_uintptr_t` resolves to `uintptr_t`.

**Why**: The legacy selection fell through to `apr_uint64_t` (8 bytes) because it keyed off
`sizeof(long)`; under purecap a pointer-holding integer must be 16 bytes or it truncates the
capability.

### `srclib/apr/include/apr_general.h`

**Change type**: alignment fix (AP36)

**What**: `APR_ALIGN_DEFAULT` changed from 8-byte to 16-byte alignment.

**Why**: Capability loads/stores fault with SIGBUS `BUS_ADRALN` unless 16-byte aligned; APR pool
allocations must be capability-aligned. Load-bearing — without it httpd faults at startup.

### `srclib/apr/strings/apr_snprintf.c`

**Change type**: pointer formatting (AP01) + thread-id formatting (AP59)

**What**: The `%p` handler extracts the address via `(ptraddr_t)` (carried baseline). Additionally,
`conv_os_thread_t` (`%pT`) and `conv_os_thread_t_hex` (`%pt`) now extract the capability address
(`(apr_uint64_t)(ptraddr_t)*tid`) under `__CHERI_PURE_CAPABILITY__` instead of punning `pthread_t`
through a `u64`/`u32` union selected by `switch(sizeof)`.

**Why**: `sizeof(pthread_t) == 16` on purecap matches neither union case, so the formatters
compiled and ran cleanly but silently printed `0` (a correctness bug a strace fault gate cannot
catch). Extracting the address mirrors the `%p` fix.

### `srclib/apr/tables/apr_hash.c`

**Change type**: pointer-integer arithmetic (AP50)

**What**: Hash-seed XOR operands cast to `ptraddr_t`.

**Why**: The seed arithmetic needs the 8-byte address, not the whole capability; XORing a
capability as an integer is a provenance/width error.

### `srclib/apr/dso/unix/dso.c`

**Change type**: musl compatibility (non-CHERI behavioral)

**What**: `apr_dso_sym` on an unloaded (NULL) handle now returns `APR_ESYMNOTFOUND` instead of
falling through to a `dlsym(RTLD_DEFAULT)` global search.

**Why**: musl's `dlclose` is a no-op, so after unload the symbol persisted and the global search
found it, breaking APR's `testdso`. This is a root-cause APR behavioral fix (NOT CHERI), guarded
to the NULL-handle case; it is exercised by Gate B and fixes `testdso`.

### `modules/generators/mod_cgid.c`

**Change type**: pointer-integer cast fix (AP01)

**What**: 6 file-descriptor casts changed from `(void*)(long)` to `(void*)(intptr_t)`.

**Why**: `long` is 8 bytes and cannot hold a capability for the round-trip; `intptr_t` preserves
the full pointer width. (FDs/pids here are process-local; no shm involved.)

### `modules/dav/fs/dbm.c`

**Change type**: pointer-integer cast fix (AP01)

**What**: 3 namespace-ID casts routed via `(uintptr_t)`.

**Why**: The IDs round-trip through a pointer-sized integer; `uintptr_t` keeps all 16 bytes.

### `modules/dav/fs/repos.c`

**Change type**: pointer-integer cast fix (AP01)

**What**: 2 boolean/rollback casts routed via `(intptr_t)`.

**Why**: Same pointer-width round-trip requirement on purecap.

### `modules/dav/main/liveprop.c`

**Change type**: pointer-integer cast fix (AP01)

**What**: 1 counter cast routed via `(intptr_t)`.

**Why**: Same pointer-width round-trip requirement on purecap.

### `modules/aaa/mod_auth_digest.c`

**Change type**: shared-memory pointer handling (AP40)

**What**: The shm client hash table's pointer fields became `apr_rmm_off_t` offsets, converted to
addresses at access through APR RMM accessor macros (`CLIENT_TABLE`/`CLIENT_NEXT`, etc.).

**Why**: Pointers stored in MAP_SHARED memory carry a tag that is invalid in another process's
address space; APR's relocatable memory manager stores position-independent offsets and
rematerializes a valid capability at access.

### `include/scoreboard.h`

**Change type**: shared-memory capability field re-type (AP58)

**What**: Under `__CHERI_PURE_CAPABILITY__`, `worker_score.tid` is re-typed from `apr_os_thread_t`
(`pthread_t`, a 16-byte capability) to `apr_uint64_t`.

**Why**: The scoreboard is MAP_SHARED; a capability stored there faults CHERIPERM (si_code 0xd) at
thread start. `tid` is status/logging only (never dereferenced), so storing it as a non-capability
integer is sound.

### `server/mpm/event/event.c`

**Change type**: shared-memory capability store (AP58, resolves AP46 read side)

**What**: The `tid` store writes `(apr_uint64_t)(ptraddr_t)apr_os_thread_current()`.

**Why**: Matches the re-typed scoreboard field — stores the thread-id address, not a live
capability, so the MAP_SHARED write (and the whole-`worker_score` `memcpy`, AP46) carries no tag to
strip.

### `server/mpm/worker/worker.c`

**Change type**: shared-memory capability store (AP58)

**What**: Same `tid` store via `(apr_uint64_t)(ptraddr_t)apr_os_thread_current()`.

**Why**: Same as event.c — the worker MPM also writes `tid` into the shared scoreboard. (prefork
never writes `tid`, so it was never affected.)

## Disabled Features

- **mod_http2 / proxy_http2** — require a purecap nghttp2 library, not yet in the sysroot.
- **mod_lua** — requires a purecap Lua library.
- **mod_ldap / authnz_ldap** — require purecap libldap/liblber.
- **mod_brotli** — requires a purecap libbrotli.

Each is a separate follow-on purecap library port; all are explicitly `--disable-*`'d. The full
no-new-lib module set (core http, proxy family, rewrite, headers, dav, ssl, cgi/cgid,
slotmem/socache, auth*, filters, deflate) is built and exercised.

## Known Limitations

- **Pre-existing (non-CHERI) test failures are oracle-excused.** A native glibc httpd built from
  the identical sources and the identical 89-module config fails the same test files identically;
  `test.sh` excuses each listed file only up to its native fail count (count-based), and any excess
  — or any fault in an unlisted file — fails the gate. 141 subtests across 12 files are so excused
  (OCSP/SSL-PR env, mod_actions/mod_include/mod_rewrite behavior, CVE option-semantics tests).
- **md (ACME) tests SKIP** — need the `pebble` ACME server in `$PATH`; not ported.
- **Latent, dormant AP40/AP46 in `mod_proxy`** — `proxy_worker_shared.context` (`void *`) is
  bulk-`memcpy`'d into shm but is never assigned a live pointer (copies NULL/zero), so it has no tag
  to strip and stayed dormant across the full suite. Left unmodified (hardening only, not needed).
