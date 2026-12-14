# curl — CHERI Linux (Morello) Port Patches

**Project**: curl 8.20.0
**Total files changed**: 8
**Lines added/removed**: +85 / -1
**Patch file**: `cherilinux.patch`

## Summary

curl is near CHERI-clean at the source level: upstream builds purecap with no library-code
capability bugs. This comprehensive port (OpenSSL TLS + zlib compression enabled, the full
`runtests.pl` suite gated by a strace CHERI-fault check and a native same-ref oracle) needed only
three classes of change, all behind `__CHERI_PURE_CAPABILITY__` so the native build is byte-for-byte
unchanged:

1. **Pointer→integer truncation for display/ABI (AP01/AP07).** Two sites cast a pointer to an
   integer: `out_pointer()` in the libcurl `%p` printf path, and a legacy form-array ABI slot in a
   libtest client. On CHERI a plain `(size_t)ptr` cast truncates the 128-bit capability and warns
   `-Wcheri-capability-misuse`. Both are fixed to extract/route the address the way the value is
   actually consumed (as an integer), never losing provenance that is later dereferenced.

2. **Untagged const-global struct-copy in the purecap test servers (AP86).** Five near-identical
   copy-paste sites in the C test servers do `X.sin6_addr = in6addr_any;`. On this Morello-Linux/musl
   NULL-DDC target the libc const global `in6addr_any` resolves to an **untagged** capability, so the
   16-byte struct-copy (a `memcpy`) tag-faults at server startup (`SEGV_CPERR`). This crashed the
   IPv6 test servers and was the entire whole-suite CHERI-fault surface (8 strace faults → 0).
   (AP86 = reading a libc const global aggregate whose static capability image is untagged under
   NULL-DDC. These 5 sites were provisionally labeled AP81 during Phase 5; the Phase 8 guide-updater
   coined AP86 as the authoritative id, since AP81's premise is an integer round-trip, which this
   fault has none of.)

3. **Capability-ABI struct-size budgets (CHERI-ABI, not a fault).** `unit3214` asserts upper bounds
   on public struct sizes; those budgets assumed 8-byte pointers, so under purecap (16-byte
   capabilities) pointer-bearing structs legitimately exceed them. Budgets were made
   capability-ABI-aware, fixing the one purecap-only test failure at the root rather than
   allowlisting it.

## Design Decisions

- **TLS = OpenSSL, compression = zlib**, both linked purecap-static from `/morello/musl` (providers
  `infra/deps/build-dep.sh {openssl,zlib}`, backed by the committed `projects/{openssl,zlib}`
  library ports). nghttp2 (HTTP/2), c-ares (async DNS), brotli, zstd, libssh2, libpsl, GSASL/GSSAPI
  and LDAP stay OFF — no purecap provider exists; their tests auto-skip.
- **Guard everything with `__CHERI_PURE_CAPABILITY__`.** Every change compiles to the original
  upstream code off-CHERI, so the native same-ref oracle build is identical and classification stays
  honest.
- **Root-cause over allowlist.** The only purecap-only failure (unit3214 struct sizes) was fixed by
  adding correct capability-ABI budgets, not by allowlisting. The 9 allowlisted failures are all
  build-config/doc checks proven by the native same-ref oracle to fail identically off-CHERI.
- **No library-code (`lib/`, `src/`) behavior change beyond the `%p` display fix.** All other
  changes are in the test harness (`tests/`), which must itself be purecap to exercise curl.

## Changed Files

### `lib/mprintf.c`

**Change type**: pointer-integer cast fix (AP01/AP07)

**What**: In `out_pointer()` (the `%p` formatter), `size_t num = (size_t)ptr;` becomes
`size_t num = (size_t)__builtin_cheri_address_get(ptr);` under `__CHERI_PURE_CAPABILITY__`.

**Why**: On CHERI purecap a pointer is a 128-bit capability; casting it straight to `size_t`
truncates it and warns `-Wcheri-capability-misuse` (AP01). For `%p` display only the integer address
is needed (AP07 — pointers must be printed via their address, not a truncating integer cast), so the
address is extracted explicitly with `__builtin_cheri_address_get`. Display output is unchanged.

### `tests/libtest/lib650.c`

**Change type**: pointer-integer cast fix, legacy form-array ABI (AP01-class)

**What**: `formarray[1].value = (char *)(size_t)contentlength;` becomes
`(char *)(uintptr_t)contentlength;` under `__CHERI_PURE_CAPABILITY__`.

**Why**: The legacy `curl_formadd` array ABI smuggles an integer length through the `char *value`
slot; libcurl reads it back as an integer via `form_int_arg()` (`(long)(uintptr_t)avalue` in
`lib/formdata.c`) and never dereferences it. A direct `(size_t)`→pointer cast is a provenance-free
integer-to-pointer conversion that warns `-Wcheri-capability-misuse` (AP01). Routing through
`uintptr_t` (a capability-carrying integer) matches libcurl's own `form_int_arg` idiom; the value is
only ever read back as an integer, so the resulting untagged pointer is never used.

### `tests/server/util.c`

**Change type**: untagged const-global struct-copy fix (AP86)

**What**: In `sockdaemon()`'s `AF_INET6` branch, `listener.sa6.sin6_addr = in6addr_any;` is replaced
under `__CHERI_PURE_CAPABILITY__` by `memset(&listener.sa6.sin6_addr, 0, sizeof(...));`.

**Why**: `in6addr_any` is a libc const global (`IN6ADDR_ANY_INIT`, all-zero). On this
Morello-Linux/musl NULL-DDC target a reference to it resolves to an **untagged** capability (gdb:
`<in6addr_any> (invalid)`), so the 16-byte struct-copy (emitted as `memcpy`) tag-faults with
`SEGV_CPERR` at server startup (AP86 — reading a libc const global aggregate whose static capability
image is untagged under NULL-DDC). The field was already zeroed by the preceding `memset(&listener.sa6, 0, …)`
and `in6addr_any` is all-zero, so an explicit zero of the field is semantically identical and
provenance-safe. This is the common helper every socket-based test server funnels through.

### `tests/server/sws.c`

**Change type**: untagged const-global struct-copy fix (AP86)

**What**: Same guarded `in6addr_any` → `memset` replacement in `test_sws()`'s `AF_INET6` branch.

**Why**: Same AP86 untagged-`in6addr_any` tag-fault as `util.c`; `sws` (the scriptable HTTP/HTTPS
test server) binds its own IPv6 listener and would crash on startup under purecap.

### `tests/server/rtspd.c`

**Change type**: untagged const-global struct-copy fix (AP86)

**What**: Same guarded `in6addr_any` → `memset` replacement in `test_rtspd()`.

**Why**: Same AP86 fault in the RTSP test server's IPv6 bind path.

### `tests/server/dnsd.c`

**Change type**: untagged const-global struct-copy fix (AP86)

**What**: Same guarded `in6addr_any` → `memset` replacement in `test_dnsd()`.

**Why**: Same AP86 fault in the DNS test server's IPv6 bind path.

### `tests/server/tftpd.c`

**Change type**: untagged const-global struct-copy fix (AP86)

**What**: Same guarded `in6addr_any` → `memset` replacement in `test_tftpd()`.

**Why**: Same AP86 fault in the TFTP test server's IPv6 bind path.

### `tests/unit/unit3214.c`

**Change type**: capability-ABI struct-size budgets (CHERI-ABI; not a capability fault)

**What**: Added a `__CHERI_PURE_CAPABILITY__` block of `MAX_*` struct-size budgets (measured on
Morello) alongside the unchanged non-CHERI budgets; the original budgets now sit in the `#else`.

**Why**: `unit3214` asserts upper bounds on public struct sizes to catch accidental bloat. The
budgets assumed 8-byte pointers, but under purecap every pointer is a 16-byte capability, so
pointer-bearing structs are legitimately larger (e.g. `curl_slist` 16→32 = two capabilities). The
test exits cleanly with a count — it is **not** a capability fault — so it was fixed at the root with
correct capability-ABI budgets rather than allowlisted (the native same-ref oracle passes it). The
bloat-guard is preserved; native budgets are untouched.

## Disabled Features

- **HTTP/2 (nghttp2), HTTP/3, async DNS (c-ares), brotli, zstd, libssh2/SFTP/SCP, libpsl,
  GSASL/GSSAPI, LDAP/LDAPS, curl debug (CURLDEBUG/libbacktrace)** — no purecap provider exists for
  these. Their tests auto-skip; curl uses the threaded resolver in place of c-ares. Enabling any of
  them later requires first porting the dependency to purecap and adding a provider.

## Known Limitations

- **Dormant anti-patterns (not fixed, no runtime effect).** AP23 (C89 `char X[1]` struct-hack
  flexible arrays) appears at ~10 CORE sites but only faults under `-cheri-bounds=subobject`; with
  default conservative bounds it is a no-op. AP18/AP25 `offsetof` container_of back-pointers in
  `lib/memdebug.c` / `src/tool_cfgable.c` are debug-only (CURLDEBUG kept OFF). AP02 in `lib/mprintf.c`
  is a type-discriminated union with same-type read/write (benign, no tag destruction).
- **9 allowlisted test failures** (1013/1014/1022/1023 curl-config comparisons; 1139/1140/1173/1177/1477
  man-page/doc sync checks) are build-configuration/documentation checks, proven by the native
  same-ref oracle to fail identically off-CHERI. They are NOT CHERI faults.
- **Test harness requires native host tools** installed by the Dockerfile: `stunnel4` (mandatory —
  without it the ~139 HTTPS/FTPS tests silently skip), the `openssl` CLI (test cert generation),
  `gzip`, and `perl`. SMB tests skip (no Python impacket, by design).
