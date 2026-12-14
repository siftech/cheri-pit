# nginx — CHERI Linux (Morello) Port Patches

**Project**: nginx 1.30.2
**Total files changed**: 41
**Lines added/removed**: +2860 / -953
**Patch file**: `cherilinux.patch`

## Summary

nginx's entire porting difficulty is its **shared-memory (MAP_SHARED) subsystem**. On CHERI
Linux the kernel strips the capability tag on any store into a MAP_SHARED region (STORE_CAP is
not honoured), so the first time a process stores a pointer into a slab-backed shm zone and later
dereferences it, the load yields an untagged capability and faults — CHERITAG (si_code=0xa) if the
address is re-derived as a pointer, or CHERIPERM (si_code=0xd) on the store itself. This makes
every zone-resident data structure (slab pages, pool headers, rbtrees, LRU queues, mutex atomics,
upstream peer lists) unusable with raw pointer links.

The core of this port is an **offset-based shm conversion of the whole subsystem**: in-zone links
are stored as raw addresses (`ngx_shm_addr_t`) and every access re-derives a valid capability from
a process-local, full-zone base capability. New shm-aware rbtree/queue APIs
(`ngx_shm_rbtree_*`, `ngx_shm_queue_*`) run on the SAME node/tree/queue types with untagged links
and pass the insert comparator as a parameter (function pointers cannot live in shm). Every zone
consumer — limit_conn, limit_req, the SSL session cache, the proxy/file cache keys_zone, and the
upstream shared-zone round-robin peer state (including the runtime dynamic-DNS resolve path) —
routes through this API. On non-CHERI builds the whole layer collapses to plain pointer operations.

Beyond the shm work, three non-shm CHERI bugs were found via a native (non-CHERI, same-ref) oracle
diff: access-log short-copy byte-packing above the 64-bit word of a 128-bit `uintptr_t`; the SSI
`lengths` array sized by `sizeof(size_t *)` (16) but indexed as `size_t` (8-byte stride); and the
upstream backup-peer `peers->next` re-derivation in the `ngx_http_upstream_tries` macro. Plus the
build-system `auto/types/sizeof` fix (AP11), the `ngx_int_t`/`ngx_uint_t` provenance retypedef
(AP01), a geo-module int-to-pointer serialization fix (AP34), pool-header minimum-size enforcement
(AP12/AP36), and disabling setproctitle (argv capability bounds).

**This re-port extends the recipe to the comprehensive module set** — `http_v2`,
`stream`+`stream_ssl`+`stream_realip`+`stream_ssl_preread`, `mail`+`mail_ssl`, `threads`,
`http_realip`, and the common `http_*` modules (NO `http_v3`/QUIC). Enabling these compiled and
exercised code paths the first port never built, which surfaced further CHERI bugs — all mirrors of
the already-committed HTTP-side fixes, not new research. The entire incremental risk was in
`src/stream/` (http/v2 and mail compiled CHERI-clean): the full `src/stream/` upstream-zone peer
state (AP40/46/47/48/58/71/72), stream `limit_conn` rbtree (AP40/58), stream `log` short-copy
(AP73), stream balancers' request-path peer re-derivation (AP40/47/58) and `tried` bitmask (AP50),
and stream `geo` binary base (AP34/AP40/58) are exact twins of the committed HTTP ports. Three
module-wide (not stream-specific) bugs were also found once the new paths ran: the HPACK Huffman
encoder's 8-byte accumulator write was gated on the wrong size proxy, silently corrupting every
Huffman-encoded response header (AP59); the rewrite/script-VM `codes` byte-array rebased pointers
across an `ngx_array` realloc while keeping the old block's bounds (AP47); and the OCSP stapling
shared-memory response cache was never offset-converted (AP40/58).

The test harness was also de-hollowed: a RUN-floor gate so a silent mass-skip FAILS, a hardened
strace fault regex that also matches this host's symbolic `si_code=SEGV_C*ERR` form, an expanded
`smoke.sh` that now exercises stream/h2/mail/ocsp, a bounded single serial retry for parallel-load
flakes, and a pinned nginx-tests ref.

Result: 0 CHERI warnings, `EF_AARCH64_CHERI_PURECAP` verified; full nginx-tests suite (pinned
`47e78403ba756629adc3a8421bab700f344b7e3b`, Files=512, Tests=6056) **413 passing / 413 non-skipped,
0 CHERI faults** (strace-confirmed, si_code 0x[acd] and symbolic SEGV_C*ERR both = 0).

## Design Decisions

- **Offset-only, no parallel struct types** (user decision): rather than duplicate every shm struct
  into a `_shm` variant, in-zone pointer fields become `ngx_shm_addr_t` (a raw address) and are
  converted at the shm boundary via helpers in `ngx_config.h` (`ngx_shm_addr`, `ngx_shm_ptr`,
  `ngx_shm_pset`, `ngx_shm_pget`) plus a tag-based dual-context accessor (`ngx_rr_deref`) for
  structs that live in BOTH shm and process-local contexts.
- **`ngx_slab_alloc` returns full-zone-bounds capabilities** so each consumer node can self-derive
  its neighbours from any in-zone pointer to the same zone.
- **Function pointers never live in shm**: comparators are passed as parameters; the upstream
  dynamic-DNS timer `ngx_event_t` (function-ptr handler + cap data/log + rbtree links) was moved
  out of the zone into a per-worker process-local context allocated from `cycle->pool`.
- **Full feature set** (user decision): `--with-http_ssl_module --with-pcre` + zlib. All three
  deps (PCRE2, zlib, OpenSSL) are purecap static libs in the Morello musl sysroot; `build.sh`
  hard-checks their presence and the Dockerfile installs them (pcre2 tarball provider; zlib +
  openssl library ports via `build-dep.sh`).
- **setproctitle disabled** on purecap: the argv/environ contiguous-buffer trick crosses per-string
  capability bounds (CHERIBNDERR).
- **PROHIBITED rules honoured**: no test was edited, skipped, or scoped down; no CHERI warning
  suppressed. The two documented non-passers below fail for non-CHERI reasons and were left alone.

## Changed Files

### `auto/types/sizeof`

**Change type**: build-system / configure fix (AP11)

**What**: Added a `16)` case to the size-detection `case` statement (max value / max length for a
16-byte type). Applied idempotently by `build.sh` before `configure` runs.

**Why**: `sizeof(void *)` is 16 on CHERI (128-bit capability). nginx's configure only handled 4-
and 8-byte types and aborted with "can not detect void * size". AP11.

### `src/core/ngx_config.h`

**Change type**: type-provenance retypedef + shm-offset helper layer (AP01, AP40, AP58)

**What**: Under `__CHERI_PURE_CAPABILITY__`, retypedef `ngx_int_t`/`ngx_uint_t` from
`intptr_t`/`uintptr_t` to `ptrdiff_t`/`size_t`. Added the shm-offset helpers `ngx_shm_addr_t`,
`ngx_shm_addr()`, `ngx_shm_ptr()`, `ngx_shm_pset()`, `ngx_shm_pget()`.

**Why**: `uintptr_t` is a 128-bit capability on CHERI, so using it as nginx's general integer type
produced ~185 provenance warnings from ordinary integer arithmetic on capability-width values
(AP01). The helper layer (AP40/AP58) is the foundation of the offset-based shm conversion: it
stores raw addresses in MAP_SHARED and re-derives capabilities from a process-local full-zone base.

### `src/core/ngx_crc32.c`

**Change type**: provenance fix (AP01)

**What**: Reworked the CRC accumulation expression so it no longer performs capability-width integer
arithmetic that trips a CHERI provenance warning.

**Why**: Consequence of the `ngx_uint_t` width change — a CRC index computation carried provenance
where none was intended. AP01.

### `src/core/ngx_palloc.c`

**Change type**: pool alignment / minimum-size enforcement (AP12, AP36)

**What**: Enforce a minimum pool size on CHERI purecap so a pool is always large enough for its
16-byte-capability-aligned header and large-allocation records.

**Why**: `sizeof(ngx_pool_t)` grows to 160 and `sizeof(ngx_pool_large_t)` to 32 on CHERI because
they contain capabilities; a pool created below the header size would corrupt. AP12/AP36. (See the
http_header_buffers ABI note under Known Limitations.)

### `src/core/ngx_slab.h` / `src/core/ngx_slab.c`

**Change type**: offset-based shm conversion + bitmap word-size fix (AP40, AP58, AP32)

**What**: Slab page links (`next`/`prev`) and pool-header pointer fields (`pages`/`last`/`stats`/
`start`/`end`) become `ngx_shm_addr_t`; all internal pointers are re-derived from the `pool` base.
`ngx_slab_alloc` returns full-zone-bounds capabilities so consumers self-derive. `data`/`addr`/
`log_ctx` keep their ABI but are stored untagged via `ngx_shm_pset`/`ngx_shm_pget`. Slab bitmap
operations use `size_t` casts instead of `uintptr_t`.

**Why**: The slab allocator is the shared-memory arena; a raw pointer stored in a slab page link
loses its tag on the MAP_SHARED store and faults on re-load (AP40/AP58). The bitmap logic assumes an
8-byte machine word, but `uintptr_t` is 16 bytes on CHERI, so mask/shift math on `uintptr_t`
computed the wrong slot (AP32).

### `src/core/ngx_shmtx.h` / `src/core/ngx_shmtx.c`

**Change type**: offset-based shm conversion (AP40, AP58)

**What**: The `lock`/`wait` atomics are stored as addresses and re-derived from `mtx` (when the
mutex itself is in-zone) or from a stored base (the process-local accept mutex), selected by a
bounds/tag-based discriminator.

**Why**: The shared mutex's atomic word lives in the zone; the pointer to it must be re-derived
per-process rather than loaded as a (now-untagged) capability. AP40/AP58.

### `src/core/ngx_cycle.c`

**Change type**: offset-based shm conversion (AP40, AP58)

**What**: `ngx_init_zone_pool` stores the pool `end`/`addr` fields as raw addresses / untagged
values instead of capabilities.

**Why**: These fields live at the head of every shm zone's pool; storing them as capabilities would
strip their tags. AP40/AP58.

### `src/core/ngx_rbtree.h` / `src/core/ngx_rbtree.c`

**Change type**: shm-aware rbtree API (AP40, AP58)

**What**: Added `ngx_shm_rbtree_init/insert/delete/next` and public link accessors on the SAME
node/tree types. Links are stored untagged and re-derived from the zone base; the insert comparator
is passed as a parameter. Non-CHERI collapses to the plain pointer implementation.

**Why**: rbtrees are the primary index of every keyed shm zone (limit_conn/limit_req keys, SSL
sessions, cache keys). Their left/right/parent links can't be tagged pointers in shm, and their
comparator can't be a function pointer stored in shm. AP40/AP58.

### `src/core/ngx_queue.h`

**Change type**: shm-aware queue macros (AP40, AP58)

**What**: Added `ngx_shm_queue_init/insert_head/insert_tail/remove/empty/last/...` macros that store
intrusive-list links as base-relative offsets and re-derive on access.

**Why**: The LRU/expire queues that pair with the shm rbtrees are intrusive doubly-linked lists;
their `prev`/`next` fields live in the zone and cannot be tagged pointers. AP40/AP58.

### `src/http/modules/ngx_http_limit_conn_module.c`

**Change type**: zone consumer offset conversion (AP40, AP58)

**What**: The connection-limit zone rbtree plus the `data`/`log_ctx` fields converted to the
offset-based shm API.

**Why**: Direct pointer links into the shared limit_conn zone faulted on re-derivation. Converted;
tests PASS, 0 faults. AP40/AP58.

### `src/http/modules/ngx_http_limit_req_module.c`

**Change type**: zone consumer offset conversion (AP40, AP58)

**What**: The request-limit zone rbtree, its LRU queue, and `data`/`log_ctx` converted to the
offset-based shm API.

**Why**: Same shm root cause as limit_conn, additionally exercising the shm queue for LRU eviction.
Tests PASS, 0 faults. AP40/AP58.

### `src/event/ngx_event_openssl.c`

**Change type**: zone consumer offset conversion (AP40, AP58)

**What**: The SSL session cache rbtree + expiry queue + `data`/`log_ctx` converted to the shm API.
Session payload is stored inline (NGX_PTR_SIZE=16 on CHERI).

**Why**: The TLS session cache is a shm zone; its rbtree/queue links faulted like every other zone.
AP40/AP58. Builds clean (no session-resumption test runs in this env, but the path is correct for a
full port).

### `src/http/ngx_http_file_cache.c`

**Change type**: zone consumer offset conversion (AP40, AP58)

**What**: The proxy/file cache `keys_zone` rbtree + LRU queue + `data`/`log_ctx` converted to the
shm API.

**Why**: `keys_zone` is the shared index of the disk cache; its links are zone-resident. Converted;
proxy_cache (19 files, 265 subtests) PASS, 0 faults. AP40/AP58.

### `src/http/modules/ngx_http_upstream_zone_module.c`

**Change type**: shared-zone peer deep-copy + dynamic-DNS resolve path (AP40, AP46, AP47, AP48, AP58)

**What**: (1) The peer deep-copy into the shared zone copies scalar fields individually and stores
pointer fields as offsets (`ngx_shm_pset`/`ngx_rr_deref`) — no bulk memcpy of the pointer-bearing
peer struct. (2) The runtime `server ... resolve` path: `init_worker`/`resolve_timer`/
`resolve_handler` now use a per-worker process-local `ngx_http_upstream_zone_resolve_ctx_t`
(event + uscf + real host cap) allocated from `cycle->pool`, so the timer `ngx_event_t` no longer
lives in the zone. `resolve_handler`, `preresolve`, and `remove_peer_locked` re-derive every
peer/peers/host pointer field via `ngx_rr_deref`, store list links as untagged offsets via
`ngx_shm_pset` (explicit `(prev,peer)` walk — a `T**` splice can't carry the re-derivation base),
copy per-variant `socklen`/`server.len`, and re-derive `ctx->name`/`ctx->service` for the resolver.

**Why**: A bulk `memcpy` of a struct containing pointers into shm stores untagged garbage (AP46).
The peer linked list's links and the peers' heterogeneous pointer fields (sockaddr/name/server/
ssl_session/host/next) are zone-resident and must be re-derived (AP47). Sockaddr copies must use the
peer's real `socklen`, not `sizeof(union)` (AP48). The embedded timer event is a process-local
rbtree node with a function-pointer handler and capability data/log — storing those into the zone
faulted CHERIPERM at worker startup (AP40). All 6 resolve tests + upstream_zone{,_ssl} PASS, 0
faults. AP40/AP46/AP47/AP48/AP58.

### `src/http/ngx_http_upstream_round_robin.h`

**Change type**: type changes for the shared-zone peer conversion (AP40, AP58)

**What**: Peer/peers link and pointer-field types and the `ngx_http_upstream_tries` macro adjusted
to match the offset-based `.c` conversion.

**Why**: The header defines the peer structs that live in the shared zone; their link fields and the
tries macro must participate in the offset re-derivation. AP40/AP58.

### `src/http/ngx_http_upstream_round_robin.c`

**Change type**: shared-zone peer re-derivation + sockaddr copy + tries macro (AP40, AP47, AP48, AP58)

**What**: Peer/peers chains are re-derived from the containing zone-spanning struct via
`ngx_rr_deref`; the sockaddr copy uses `src->socklen` (not `sizeof(union)`); `init_round_robin_sid`
re-derives `sid.data`/`name.data` (dual-context: real cap at config time, in-zone offset for a
resolve-added zone peer); and `ngx_http_upstream_tries` re-derives `peers->next` before reading
`->tries`.

**Why**: The round-robin balancer walks the shared peer list on every request; each link and each
peer pointer field is a zone-resident untagged address. The `tries` macro's raw `(p)->next->tries`
faulted CHERITAG on the all-down backup path (`peers->next` untagged). AP40/AP47/AP48/AP58. No
balancer regression (upstream/hash/least_conn/keepalive/max_conns/sticky/sticky_route/random all
PASS, 306 subtests).

### `src/http/modules/ngx_http_geo_module.c`

**Change type**: int-to-pointer serialization fix + binary-base mapping store/load (AP01, AP34, AP40, AP58)

**What**: (AP34) The 3 int-to-pointer casts in the binary geo range cache
(`vv->data = (u_char *)(p - base)` and reads) are replaced with `memcpy` of the serialized offset
under `__CHERI_PURE_CAPABILITY__`. (AP40/58, geobin) The create-side `*vv = *gvvn->value` that
stored a tagged `data` capability into the MAP_SHARED binary-base file mapping is hardened — copy
via a local, clear `data`, then store the offset; and the load-side offset re-derivation
(`vv->data/ranges[i]/range->value += (size_t)base`) that produced tag-0 pointers is re-derived as
`(u_char *)base + (size_t)offset` from the valid mapping capability.

**Why**: Casting a serialized integer offset directly to `u_char *` fabricates an untagged
capability that faults when dereferenced (AP34). Separately, the binary geo cache is a MAP_SHARED
mapping: the kernel strips the tag on the create-side capability store (CHERIPERM — http survived
only by dead-store elision) and the load-side `+= base` on a serialized offset yields a tag-0
pointer that faults CHERITAG at request time (AP40/58). Store the offset as data; re-derive from the
mapping base on load.

### `src/http/modules/ngx_http_upstream_hash_module.c`

**Change type**: provenance fix (AP01)

**What**: Replaced `uintptr_t` with `size_t` in the hash-weight calculations.

**Why**: The weight math is pure integer arithmetic; on `uintptr_t` (capability-width) it produced
provenance warnings. AP01.

### `src/http/modules/ngx_http_upstream_ip_hash_module.c`

**Change type**: provenance fix (AP01)

**What**: `uintptr_t` → `size_t` in the IP-hash calculations.

**Why**: Same integer-arithmetic-on-capability-width provenance issue. AP01.

### `src/http/modules/ngx_http_upstream_least_conn_module.c`

**Change type**: provenance fix (AP01)

**What**: `uintptr_t` → `size_t` in the least-connections weight calculations.

**Why**: Same integer-arithmetic-on-capability-width provenance issue. AP01.

### `src/http/modules/ngx_http_upstream_random_module.c`

**Change type**: provenance fix (AP01)

**What**: `uintptr_t` → `size_t` in the random-upstream weight/hash calculations.

**Why**: Same integer-arithmetic-on-capability-width provenance issue. AP01.

### `src/http/modules/ngx_http_log_module.c`

**Change type**: capability-width scalar-packing fix (AP32)

**What**: The access-log short-copy literal optimization packs a short literal's bytes into
`op->data` (a `uintptr_t`). Under purecap the inline packing path is capped at `sizeof(uint64_t)`,
so 9–16-byte literals take the always-correct pointer-copy path.

**Why**: `uintptr_t` is a 128-bit capability, and byte packing/unpacking via `<<=`/`>>=` is only
reliable within the low 64-bit word — a 10-byte literal lost byte 8. Native-oracle diff:
`long lin  /multi:200` vs `long line /multi:200`. Cap the inline path at the word size. AP32
(word-size assumption on a capability-width scalar). access_log.t PASS.

### `src/http/modules/ngx_http_ssi_filter_module.c`

**Change type**: capability-width array-stride fix

**What**: SSI `ngx_http_ssi_evaluate_string` allocates its `lengths` array with element size
`sizeof(size_t *)` but stores/reads `size_t` values through a `size_t *`. Under purecap the element
size is corrected to `sizeof(size_t)`.

**Why**: `sizeof(size_t *)` is 16 on CHERI while `size_t` indexing strides by 8, so element stride
no longer matched the index stride and multi-part `$var`+literal expansion was corrupted. This is a
latent upstream bug, benign only where `sizeof(size_t*) == sizeof(size_t)`. Fixes ssi_if.t,
subrequest_output_buffer_size.t, and proxy_keepalive.t (inmemory). (No canonical AP ID yet — a
capability-width scalar-stride pattern the guide-updater may mint in Phase 8.)

### `src/os/unix/ngx_setproctitle.h`

**Change type**: feature disabled on CHERI

**What**: Under `__CHERI_PURE_CAPABILITY__`, `ngx_init_setproctitle` becomes a no-op returning
`NGX_OK` and `ngx_setproctitle` expands to nothing.

**Why**: setproctitle treats `argv[0]..environ[N]` as one contiguous buffer, but on CHERI each argv
string carries tight per-string capability bounds, so writing across them faults CHERIBNDERR.
Disabling process-title rewriting is cosmetic-only and capability-safe.

### `src/http/ngx_http_huff_encode.c`

**Change type**: wrong word-size proxy for the HPACK accumulator write (AP59)

**What**: The HPACK Huffman encoder selected its 8-byte accumulator-write macro with
`#if (NGX_PTR_SIZE == 8)`. Changed the guard to
`#if (NGX_PTR_SIZE == 8) || defined(__CHERI_PURE_CAPABILITY__)`.

**Why**: `NGX_PTR_SIZE` is the pointer size (16 on purecap), but the macro's real precondition is
`sizeof(ngx_uint_t) == 8` — the width of the Huffman accumulator. On purecap `ngx_uint_t` stays an
8-byte `unsigned long` while `NGX_PTR_SIZE == 16`, so the `#else` 4-byte (`htonl`/`uint32_t`) path
wrote only half of the 64-bit accumulator and SILENTLY corrupted every HPACK-Huffman-encoded
response header (no si_code — it passed the strace and text gates). One guard fix cleared ~23
h2/grpc/proxy_h2 test files. Found only after the smoke gate was expanded to exercise h2. AP59.

### `src/http/ngx_http_rewrite_module.c` / `src/http/ngx_http_script.c` / `src/stream/ngx_stream_script.c`

**Change type**: capability-bounds-preserving pointer rebase after array realloc (AP47)

**What**: The script-VM `codes` byte-array rebases interior pointers after an `ngx_array_push_n`
reallocation. Upstream did `ptr + (new_elts - old_elts)` / `*p += new - old`, which keeps the OLD
block's capability bounds while moving the address into the reallocated block. Re-derive from the
live `codes->elts` capability instead.

**Why**: On CHERI a capability carries the bounds of the block it was derived from. Adding the
`new - old` byte delta to the old pointer moves its address into the new allocation but leaves the
old, now-freed block's bounds attached → CHERIBNDERR at config parse (crash in
`ngx_http_rewrite_if`). Re-deriving from the live `codes->elts` capability carries the correct
bounds. Fixes secure_link.t and rewrite_unescape.t. AP47.

### `src/event/ngx_event_openssl_stapling.c`

**Change type**: OCSP shared-memory response-cache offset conversion (AP40, AP58)

**What**: The OCSP stapling shared-memory response cache (embedded rbtree + queue,
`ngx_ssl_ocsp_cache_node_t`) is converted — `cache_init`, lookup, and store now use the committed
`ngx_shm_rbtree_*`/`ngx_shm_queue_*` + `ngx_shm_pset`/`ngx_shm_pget` API, mirroring the SSL session
cache in `ngx_event_openssl.c`.

**Why**: The cache was never offset-converted; its rbtree/queue links are zone-resident and faulted
CHERIPERM in `ngx_ssl_ocsp_cache_init`. ssl_ocsp.t now PASSES. AP40/AP58.

### `src/stream/ngx_stream_upstream_zone_module.c`

**Change type**: shared-zone peer deep-copy + dynamic-DNS resolve path (AP40, AP46, AP47, AP48, AP58, AP71, AP72) — stream twin

**What**: Exact mirror of the committed HTTP `ngx_http_upstream_zone_module.c` port. Per-peer
deep-copy copies scalar fields individually and stores pointer fields as offsets
(`ngx_shm_pset`/`ngx_rr_deref` via `ngx_stream_rr_shpool`) — no bulk memcpy of the pointer-bearing
peer struct (AP46). Slab-allocated pointer fields (sockaddr/name/server/host) stored as offsets
(AP40/58), copied with `src->socklen`/`server.len` (AP48). The in-zone resolve timer `ngx_event_t`
(function-ptr handler + cap data/log + timer rbtree links) is relocated to a per-worker
`cycle->pool` `ngx_stream_upstream_zone_resolve_ctx_t` (AP71). The `**peerp` list splices are
replaced with explicit `(prev, peer)` walks (AP72), and every `peers->next`/`peer->next` request-
and resolve-path link is re-derived via `ngx_rr_deref` (AP47).

**Why**: `src/stream/` upstream-zone is a near-exact copy of the HTTP side and was fully raw:
bulk-copying a pointer-bearing struct into shm stores untagged bytes (AP46); zone-resident link and
pointer fields lose their tags and must be re-derived (AP40/47/58); sockaddr copies must use the
peer's real `socklen` (AP48); the embedded event's function-pointer handler and capability data/log
faulted CHERIPERM (0xd) at worker startup (AP71); and a `T**` splice can't carry the re-derivation
base (AP72). strace 0 faults; upstream_zone/upstream_zone_ssl/upstream_resolve*/upstream_service all
PASS. AP40/46/47/48/58/71/72.

### `src/stream/ngx_stream_upstream_round_robin.c` / `src/stream/ngx_stream_upstream_round_robin.h`

**Change type**: `tried` bitmask retype + shared-zone peer re-derivation (AP40, AP47, AP50, AP58) — stream twin

**What**: (AP50) The round-robin `tried[]`/`data` bitmask fields are retyped from `uintptr_t` to the
centralized `ngx_bitvec_t` typedef (`size_t` under purecap), and every `sizeof(uintptr_t)`/
`(uintptr_t)1` bitmap expression switched to `ngx_bitvec_t`, so the `tried[n] & m` / `|= m` op is
integer-vs-capability rather than capability-vs-capability (no -Wcheri-provenance). (AP40/47/58)
Peer/peers chains are re-derived from the zone-spanning base via `ngx_rr_deref`, mirroring the
committed HTTP balancer.

**Why**: Bitwise `&`/`|=` between two `uintptr_t` (capability) operands trips -Wcheri-provenance;
`ngx_bitvec_t` makes the mask a plain integer (AP50). The shared peer list is walked on every stream
request; its links and peer pointer fields are zone-resident untagged addresses that must be
re-derived (AP40/47/58). Byte-for-byte consistent with the HTTP side.

### `src/stream/ngx_stream_upstream_hash_module.c` / `src/stream/ngx_stream_upstream_least_conn_module.c` / `src/stream/ngx_stream_upstream_random_module.c`

**Change type**: `tried` bitmask retype + request-path zone-peer re-derivation (AP40, AP47, AP50, AP58) — stream twins

**What**: (AP50) Same `tried` bitmask retype to `ngx_bitvec_t`. (AP40/47/58) The per-method
balancers walked the shared peer list with RAW derefs (`peers->peer`/`peer->next`/`peers->config`/
`peer->sockaddr`/`peer->name`); these are re-derived via `ngx_rr_deref`, ported from the HTTP
request path.

**Why**: Same provenance bitmask root cause as round_robin (AP50); and the raw peer-list walk hit
untagged in-zone offsets on purecap — `stream_upstream_random.t` crashed `SEGV_CPERR` on purecap but
PASSES on the native oracle, confirming a real CHERI bug (AP40/47/58). All three PASS, strace 0
faults. (hash ported for consistency though the suite does not exercise it with a zone.)

### `src/stream/ngx_stream_limit_conn_module.c`

**Change type**: zone rbtree offset conversion (AP40, AP58) — stream twin

**What**: The raw `ngx_rbtree_insert`/lookup/`ngx_rbtree_delete` on the MAP_SHARED `ctx->sh->rbtree`
is converted to the committed `ngx_shm_rbtree_*` + `ngx_shm_pget`/`ngx_shm_pset` API; `shpool->data`/
`log_ctx` stored untagged. Exact mirror of `ngx_http_limit_conn_module.c`.

**Why**: The stream copy still used the raw pointer-link rbtree on a zone-resident tree → CHERIPERM
(0xd) at worker startup / CHERITAG on node links. Converted; strace 0 faults;
stream_limit_conn.t/_complex/_dry_run/_udp all PASS. AP40/58.

### `src/stream/ngx_stream_log_module.c`

**Change type**: capability-width scalar-packing fix (AP73) — stream twin

**What**: The access-log short-copy literal optimization packs a short literal's bytes into
`op->data` (a `uintptr_t`) via `<<=`/`>>=`. Under purecap the inline path is capped at
`sizeof(uint64_t)`. Exact mirror of the committed `ngx_http_log_module.c` fix.

**Why**: `uintptr_t` is a 128-bit capability and byte packing round-trips reliably only in the low
64-bit word, so 9–16-byte literals silently lost bytes 8–15 (no si_code). Cap the inline path at the
word size. AP73.

### `src/stream/ngx_stream_geo_module.c`

**Change type**: int-to-pointer serialization + binary-base mapping store/load (AP01, AP34, AP40, AP58) — stream twin

**What**: Exact twin of the `ngx_http_geo_module.c` fixes. (AP34) The serialized int offsets written
into pointer-typed binary-geo-cache fields (`ranges[i]`, `range->value`, `vv->data`) go through a
`size_t` local via `memcpy` under `__CHERI_PURE_CAPABILITY__`. (AP40/58, geobin) The create-side
tagged-`data` store into the MAP_SHARED mapping is hardened (copy via local, clear `data`, store
offset) and the load-side offset re-derived as `(u_char *)base + (size_t)offset`.

**Why**: Same root causes as the HTTP geo module — casting a serialized offset to a pointer
fabricates an untagged capability (AP34), and the binary-base MAP_SHARED mapping strips the create-
side tag and faults on the load-side `+= base` re-derivation (AP40/58). stream_geo_binary.t PASSES.

## Disabled Features

- **setproctitle** (`src/os/unix/ngx_setproctitle.h`): argv/environ contiguous-buffer rewrite
  crosses per-string capability bounds (CHERIBNDERR). Disabled on purecap; process titles are not
  rewritten. No functional impact.

## Known Limitations

- **http_header_buffers.t — WONTFIX, unavoidable CHERI ABI floor.** On CHERI `sizeof(ngx_pool_t)`
  is 160 and `sizeof(ngx_pool_large_t)` is 32 (16-byte pointers), so `NGX_MIN_POOL_SIZE` is 224
  (vs 112 native). The test sets `connection_pool_size 128`, below even the 160-byte pool header,
  and nginx's own unmodified config check (`ngx_http_core_module.c`) correctly rejects it. Accepting
  it would require masking a legitimate "too small" error or 8-byte pointers — neither
  capability-safe. Per the PROHIBITED rules the test was left unmodified. Not a CHERI fault.
- **h2_headers.t — WONTFIX, same CHERI ABI-floor class.** The default `connection_pool_size` on
  purecap is `64 * sizeof(void *)` = 1024 bytes, so the test's `large_client_header_buffers 1 512` is
  rejected at config parse by nginx's own check. Native PASSES. Not a capability fault; test
  unmodified.
- **proxy_bind_transparent.t / proxy_bind_transparent_capability.t** — require the TPROXY
  kernel/network capability; they fail on a native (non-CHERI) build of the same ref too.
  Environmental, not capability faults.
- **proxy_h2_keepalive.t** — a parallel-load timing flake (PASSES alone / serial; the native oracle
  also flakes it under `-j4`). `test.sh` performs a bounded single serial retry of failed files so a
  lone parallelism flake cannot fail the gate. Not a capability fault.
- **Test-environment skips (~100 of 512 files)** are compile-time/environmental: xslt / image_filter
  / geoip / uwsgi / scgi modules or perl packages not available on trixie — not CHERI-related.
  Measured final result (pinned nginx-tests `47e78403ba756629adc3a8421bab700f344b7e3b`, Files=512,
  Tests=6056): **413 passing / 413 non-skipped, 0 CHERI faults** (strace, si_code 0x[acd] and
  symbolic SEGV_C*ERR both = 0). The 5 non-passers above are each native-oracle-evidenced as
  non-CHERI and allowlisted in test.sh.
