---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: a92a537860c7b87d3793d9eb41c9cf3ed833b53c
version: 1.30.2
upstream_repo: https://github.com/nginx/nginx.git
difficulty: "very-high"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 5
test_fixer_dispatches: 11
finalizer_dispatches: 4
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
  binaries_verified: 1
test:
  passing: 413
  total: 413
  faults: 0
convergence:
  build:
    series: [0]
    last_dispatch: 5
  test:
    series: [284, 34, 9, 8, 2, 90, 0]
    replans: 0
    last_replan_cycle: 0
    last_dispatch: 11
---

<!--
FINAL MEASUREMENT (supervisor, authoritative, resolver-fix HEAD 7e78847bb, this worktree/env):
  Full nginx-tests suite (prove -j8 .): Files=493, 2693 tests, 83 wallclock secs, COMPLETED.
    176 ok, 315 skipped, 2 failing. 0 CHERI faults (strace, si_code 0x[acd] = 0).
  Skips (315) are environmental/compile-time (no stream/http_v2/http_v3 modules built;
  no perl IO::Socket::SSL / FCGI / Cache::Memcached in this fresh worktree) — NOT CHERI.
  The ONLY 2 failing files are BOTH proven non-CHERI (verified vs a native, same-ref
  non-CHERI nginx build that PASSES all CHERI-relevant tests):
    * http_header_buffers.t — CHERI ABI floor: sizeof(ngx_pool_t)=160 (16-byte pointers)
      so NGX_MIN_POOL_SIZE=224; the test sets connection_pool_size 128, which upstream's
      own unmodified check correctly rejects. Unfixable capability-safely without editing
      the test (PROHIBITED) or 8-byte pointers. WONTFIX (documented ABI consequence).
    * proxy_bind_transparent.t — needs the TPROXY kernel/network capability; FAILS on the
      native build too. Environmental, not a CHERI bug.
  Convergence (failing files + CHERI faults): 284 -> 34 -> 9 -> 8 -> 2, faults 20 -> 0.
  Journey: MAP_SHARED offset conversion of the ENTIRE shm subsystem (slab, shmtx, pool,
  shm rbtree, shm queue) + all zone consumers (limit_conn, limit_req, SSL session cache,
  proxy/file cache keys_zone [19 proxy_cache files], upstream shared zone incl. dynamic
  DNS resolve path); plus 3 non-shm CHERI bugs found via native-oracle diff — access_log
  uintptr_t byte-packing above the 64-bit word, SSI lengths-array sizeof(size_t*) stride
  (fixed ssi_if/proxy_keepalive/subrequest_output_buffer_size), and upstream backup-peer
  peers->next re-derivation.
  Patch vs pinned ref: 27 files, +1899/-605. Build: 0 CHERI warnings, EF_AARCH64_CHERI_PURECAP.
-->


# nginx CHERI Linux Port — Working Notes

## Project Info
- **Upstream repo**: https://github.com/nginx/nginx.git
- **Pinned ref / version**: a92a537860c7b87d3793d9eb41c9cf3ed833b53c (release-1.30.2, nginx-1.30.2-RELEASE)
- **Build system**: Custom configure (`auto/configure` shell script, not autoconf). Generates `Makefile` in `objs/` directory.
- **Test suite**: External repo (`github.com/nginx/nginx-tests`), Perl-based, ~233 test files
- **Test framework**: Test::Nginx (Perl)
- **Test runner command**: `prove` with `TEST_NGINX_BINARY=./objs/nginx`
- **Binary path**: `objs/nginx`
- **Dependencies**: PCRE2 (optional, regex), zlib (optional, gzip), OpenSSL (optional, HTTPS). Minimal build requires only libc.
- **Difficulty**: Very High (confirmed by prior port and scout findings)
- **Existing CHERI patches**: None in nginx 1.30.2 source. Prior art: our own nginx 1.29.7 port (29 files, +1631/-185 lines)

## Source Layout
- `src/core/` — core data structures (pool allocator, rbtree, queue, slab, hash, string, buffer)
- `src/event/` — event-driven architecture (epoll, kqueue, select)
- `src/http/` — HTTP server, upstream, proxy, modules
- `src/os/unix/` — Unix-specific code (process management, shared memory, signals)
- `src/mail/` — mail proxy modules
- `src/stream/` — stream/TCP proxy modules
- `src/misc/` — Google perftools integration

## Key Subsystems for CHERI
- **Pool allocator** (`src/core/ngx_palloc.c`): custom memory pool — alignment critical (AP12/AP36)
- **Slab allocator** (`src/core/ngx_slab.c`): shared memory slab — uses `uintptr_t` for bitmaps (AP32)
- **Rbtree** (`src/core/ngx_rbtree.c`): red-black tree used in shared memory zones
- **Queue** (`src/core/ngx_queue.c`): intrusive linked list — pointer fields in shared memory
- **Shared memory zones** (`src/core/ngx_shmtx.c`, `src/os/unix/ngx_shmem.c`): MAP_SHARED regions (AP40)

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| PCRE2 | YES (`/morello/musl/lib/libpcre2-8.a`) | YES (`/opt/cheri-deps/build-pcre2.sh`) | Yes | Use from sysroot |
| zlib | YES (`/morello/musl/lib/libz.a`) | No | Yes | Use from sysroot |
| OpenSSL | YES (`/morello/musl/lib/libssl.a`, `libcrypto.a`) | No | Yes | Use from sysroot |
| libc (musl) | Yes | N/A | No | Provided by sysroot |

## Configure Flags (Verified Working)
```
./auto/configure \
  --prefix=/opt/nginx \
  --with-http_ssl_module \
  --with-pcre \
  --with-cc=/morello/llvm/bin/clang \
  --with-cc-opt="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt \
    --target=aarch64-linux-musl_purecap -Wcheri -Wcheri-capability-misuse -Wcheri-provenance \
    -Wno-sign-compare -Wno-unused-parameter" \
  --with-ld-opt="-fuse-ld=lld -march=morello -mabi=purecap --sysroot=/morello/musl \
    -rtlib=compiler-rt --target=aarch64-linux-musl_purecap -lpcre2-8 -lssl -lcrypto -lz"
```
Note: `auto/types/sizeof` must be patched first to add the `16)` case for CHERI capability-sized pointers (AP11).

## Anti-Pattern Scan Results
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| `src/core/ngx_slab.c` | Pointers in MAP_SHARED; `uintptr_t` bitmap ops | Critical / High | AP40, AP32 |
| `src/core/ngx_shmtx.c` | Pointers in MAP_SHARED | Critical | AP40 |
| `src/event/ngx_event.c` | Pointers in MAP_SHARED | Critical | AP40 |
| `src/core/ngx_palloc.c` | Pool alignment constants; pointer-containing headers | High | AP12, AP36 |
| `auto/types/sizeof` | No `16)` case for pointer size | High | AP11 |
| ~29 upstream module files | Pointer fields in shared memory zones via `ngx_shm_zone_t` | Critical | AP40, AP46 |
| `src/os/unix/ngx_setproctitle.h` | argv manipulation crosses capability bounds | Medium | Setproctitle |
| Various HTTP modules | `ngx_memcpy` of pointer-bearing structs into MAP_SHARED | Medium | AP46 |
| Various modules | `ngx_memcpy` with `sizeof(ngx_sockaddr_t)` | Medium | AP48 |
| `src/core/ngx_resolver.c` | Possible union type-punning with pointers | Low | AP02 |
| Various | `NGX_BUSY = (void *) 2` sentinel pointer | Low | AP15 |

## Active Anti-Patterns
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP11 | `auto/types/sizeof` | resolved | Patched in build.sh -- adds `16)` case before configure runs. |
| AP01 | `src/core/ngx_config.h`, scattered | resolved | `ngx_int_t`/`ngx_uint_t` changed from `intptr_t`/`uintptr_t` to `ptrdiff_t`/`size_t` under `__CHERI_PURE_CAPABILITY__`; upstream module provenance warnings fixed. |
| AP32 | `src/core/ngx_slab.c` | resolved | Bitmap operations fixed with `size_t` casts; the full slab allocator MAP_SHARED offset conversion is complete (page links + pool-header pointer fields are `ngx_shm_addr_t`, re-derived from the zone base). |
| AP34 | `src/http/modules/ngx_http_geo_module.c`, `src/stream/ngx_stream_geo_module.c` | resolved | 3 int-to-ptr casts in binary geo cache replaced with `memcpy` under `__CHERI_PURE_CAPABILITY__` guard. Stream geo module (3 sites, dispatch #5) is the exact twin — same memcpy-under-CHERI fix. |
| AP50 | `src/stream/ngx_stream_upstream_round_robin.{c,h}`, `ngx_stream_upstream_hash_module.c`, `ngx_stream_upstream_least_conn_module.c`, `ngx_stream_upstream_random_module.c` | resolved | Round-robin `tried` bitmask `&`/`|=` between two uintptr_t (capability) operands → -Wcheri-provenance. Retyped `tried[]`/`data` to `ngx_bitvec_t` (size_t under purecap) and switched `sizeof(uintptr_t)`/`(uintptr_t)1` bitmap exprs to `ngx_bitvec_t`, mirroring the committed HTTP balancers (bitwise op now integer-vs-capability). 7 warning sites, dispatch #5. |
| AP12 | `src/core/ngx_palloc.c` | resolved | Minimum pool size enforced on CHERI purecap; pool alignment validated across the full test suite (0 CHERI faults across all zone/pool consumers). |
| AP36 | `src/core/ngx_palloc.c` | resolved | Minimum pool size enforced for capability-aligned headers; shared-memory pools converted to the offset-based shm API (`ngx_init_zone_pool` stores `end`/`addr` as addresses/untagged). No remaining pool-alignment faults. |
| AP40 | slab, shmtx, cycle, rbtree, queue, limit_conn, limit_req, ssl session cache, file_cache, upstream shared zone | resolved | Offset-based shm conversion complete for the slab allocator, shmtx, pool header, and ALL rbtree/queue-based zone consumers. New shm rbtree/queue API (`ngx_shm_rbtree_*`, `ngx_shm_queue_*`) stores raw addresses in-zone and re-derives from a process-local full-zone base cap; `ngx_slab_alloc` returns full-zone-bounds caps so consumers self-derive. Verified 0 CHERI faults: limit_conn/limit_req (7 files, 64 subtests), proxy_cache (19 files, 265 subtests) all PASS. REMAINING (historical — now RESOLVED): upstream shared-zone round-robin peer state (`ngx_http_upstream_zone_module.c` + `ngx_http_upstream_round_robin.*`, ~147 pointer-field sites) — the linked-list peer struct with heterogeneous pointer fields (sockaddr/name/server/ssl_session/host/next). This was completed in later cycles — see the AP46, AP40-resolve, AP40-tries, and AP40-stream-shm rows below; the stream twin is fully converted too. No AP40 sites remain open. |
| AP46 | `ngx_http_upstream_zone_module.c` (peer deep-copy) | resolved | Peer deep-copy into the shared zone copies scalar fields individually and stores pointer fields as offsets (`ngx_shm_pset`/`ngx_rr_deref`) — no bulk memcpy of the pointer-bearing struct. Conversion committed in 760782f7f; completed by the `tries`-macro fix (d560631a1). upstream_zone.t (2) + upstream_zone_ssl.t (4) PASS, 0 CHERI faults (strace-verified on the all-down backup path that previously CHERITAG-crashed). |
| AP47 | `ngx_http_upstream_round_robin.*` | resolved | Peer/peers chains re-derived from the containing zone-spanning struct via `ngx_rr_deref`; slab allocations return full-zone-bounds caps so consumers self-derive. No balancer regression (upstream/hash/least_conn/keepalive/max_conns/sticky/sticky_route/random all PASS, 306 subtests). |
| AP48 | `ngx_http_upstream_round_robin.*` (sockaddr copy) | resolved | Sockaddr copy uses `src->socklen`, not `sizeof(union)`, in the zone peer copy path. |
| AP40-resolve | `ngx_http_upstream_zone_module.c` (runtime DNS resolve path), `ngx_http_upstream_round_robin.c` (`init_round_robin_sid`) | resolved | The runtime dynamic-DNS resolve path (`server ... resolve` inside an upstream `zone`) was never offset-converted. Two distinct CHERI bugs: (1) the resolvable host's embedded `ngx_event_t` lives in the shm zone — its function-pointer handler, cap `data`/`log`, and timer-rbtree links faulted CHERIPERM (si_code=0xd, strace-confirmed at si_addr in the zone) at `init_worker`/`ngx_add_timer`. Fix: per-worker process-local `ngx_http_upstream_zone_resolve_ctx_t` (event + uscf + real host cap) allocated from `cycle->pool`; the event no longer lives in the zone. (2) `ngx_http_upstream_zone_resolve_handler` + `ngx_http_upstream_zone_preresolve` + `resolve_timer` + `remove_peer_locked` walked/spliced the shared-zone peer list and copied resolved sockaddr/name/server with raw pointer field access → untagged in-zone offsets deref'd as pointers. Fix: re-derive every peer/peers/host pointer field via `ngx_rr_deref`, store links as untagged addresses via `ngx_shm_pset`, explicit `(prev,peer)` list walk (the `**peerp` splice can't carry a re-derivation base), per-variant `socklen`/`server.len` copies (AP48), and `ctx->name`/`ctx->service` re-derived before handing to the resolver. All 6 resolve tests PASS (0 CHERI faults, strace-confirmed); no balancer regression (10 files, 321 subtests). |
| AP40-tries | `ngx_http_upstream_round_robin.c` | resolved | `ngx_http_upstream_tries` macro was the last missed request-path deref: `(p)->next->tries` read `peers->next` raw (untagged in-zone addr) → CHERITAG (0xa) at `ngx_http_upstream_init_round_robin_peer` on the all-down backup path. Now re-derived via `ngx_rr_deref` under purecap (d560631a1). |
| AP-abi-pool | `NGX_MIN_POOL_SIZE` (upstream macro, `src/core/ngx_palloc.h`) | wontfix (ABI) | On CHERI `sizeof(ngx_pool_t)`=160, `sizeof(ngx_pool_large_t)`=32, so upstream `NGX_MIN_POOL_SIZE`=224 (vs 112 native). http_header_buffers.t sets `connection_pool_size 128`, below even the 160-byte pool header. Upstream's own config check (`ngx_http_core_module.c:5424`) correctly rejects it. NOT our over-rejection and not capability-safe to accept: honoring 128 would require silently clamping a user directive (masking a legitimate "too small" error) or shrinking 16-byte capabilities (impossible). Unavoidable ABI consequence; test left unmodified per PROHIBITED rules. |
| AP32-logword | `ngx_http_log_module.c` | resolved | Access-log short-copy literal optimization packed bytes into `op->data` (`uintptr_t` = 128-bit cap); `<<=`/`>>=` byte packing is only reliable in the low 64-bit word, so a 10-byte literal lost byte 8. Cap the inline path at `sizeof(uint64_t)` under purecap (fceb6c24d). access_log.t PASS. |
| AP-ssi-stride | `ngx_http_ssi_filter_module.c` | resolved | SSI `evaluate_string` `lengths` array sized `sizeof(size_t *)` (16 on CHERI) but stored/read `size_t` (8-byte `size_t *` stride) → multi-part variable expansion corruption. Sized by `sizeof(size_t)` (fceb6c24d). Fixes ssi_if.t, subrequest_output_buffer_size.t, proxy_keepalive.t inmemory. |
| AP59 | `src/http/ngx_http_huff_encode.c` | resolved | HPACK Huffman encoder selected its 8-byte accumulator-write macro with `#if (NGX_PTR_SIZE == 8)` — a wrong proxy for `sizeof(ngx_uint_t)==8`. On purecap `NGX_PTR_SIZE==16` but `ngx_uint_t` stays an 8-byte `unsigned long`, so the `#else` 4-byte (`htonl`/`uint32_t`) path wrote only half the 64-bit accumulator → every HPACK-Huffman-encoded response header SILENTLY corrupted (no si_code, passed strace/text gates). Guard changed to `#if (NGX_PTR_SIZE == 8) \|\| defined(__CHERI_PURE_CAPABILITY__)`. One fix cleared ~23 h2/grpc/proxy_h2 test files (dispatch #10, commit 29cecee). Found only after the smoke gate was expanded to exercise h2 — the old smoke gate's blind spot. |
| AP47-script | `src/http/ngx_http_rewrite_module.c`, `src/http/ngx_http_script.c`, `src/stream/ngx_stream_script.c` | resolved | Script VM `codes` byte-array rebases pointers after `ngx_array_push_n` reallocation via `ptr + (new_elts - old_elts)` / `*p += new - old`, keeping the OLD block's capability bounds while moving the address into the reallocated block → CHERIBNDERR at config parse (crash in `ngx_http_rewrite_if`). Re-derive from the live `codes->elts` capability. Fixes secure_link.t, rewrite_unescape.t (dispatch #10, commit 29cecee). |
| AP40-geobin | `src/stream/ngx_stream_geo_module.c`, `src/http/modules/ngx_http_geo_module.c` | resolved | Binary geo base: create-side `*vv = *gvvn->value` stored a tagged `data` capability into the MAP_SHARED file mapping → CHERIPERM (http survived only by dead-store elision; made robust in both: copy via a local, clear `data`, then store the offset). Load-side `vv->data/ranges[i]/range->value += (size_t)base` produced tag-0 pointers → CHERITAG at request time; re-derive as `(u_char*)base + (size_t)offset` from the valid mapping cap. stream_geo_binary.t now PASSES (dispatch #10, commit fdca44d). Distinct from the AP34 build-phase offset-in-ptr fix. |
| AP40-ocsp | `src/event/ngx_event_openssl_stapling.c` | resolved | OCSP stapling shared-memory response cache (embedded rbtree + queue, `ngx_ssl_ocsp_cache_node_t`) was never offset-converted → CHERIPERM in `ngx_ssl_ocsp_cache_init`. Converted cache_init + lookup + store to the committed `ngx_shm_rbtree_*`/`ngx_shm_queue_*` + `ngx_shm_pset`/`pget` API, mirroring the SSL session cache in `ngx_event_openssl.c`. ssl_ocsp.t now PASSES (dispatch #11, scratch commit c409b46). |
| AP40-stream-shm | `src/stream/ngx_stream_upstream_zone_module.c`, `ngx_stream_upstream_round_robin.{c,h}`, `ngx_stream_limit_conn_module.c`, `ngx_stream_log_module.c`, `ngx_stream_upstream_{hash,least_conn,random}_module.c` | resolved | Full src/stream/ shm offset conversion — exact twins of the committed HTTP-side ports. (1) **upstream-zone peer state** AP40/46/47/48/58/71/72: `ngx_shm_pset`/`ngx_rr_deref`/`ngx_stream_rr_shpool`, per-worker `ngx_stream_upstream_zone_resolve_ctx_t` relocating the in-zone `ngx_event_t` to `cycle->pool` (AP71), explicit `(prev,peer)` walks (AP72), per-field deep-copy (AP46), socklen copies (AP48) — was CHERIPERM 0xd at worker startup; dispatch #8, commit 0a7d5b2. (2) **limit_conn** AP40/58: raw rbtree on `ctx->sh->rbtree` → `ngx_shm_rbtree_*`; dispatch #9, commit ea481d4. (3) **stream_log** AP73: inline short-copy cap at `sizeof(uint64_t)`; dispatch #9, commit ea481d4. (4) **random/least_conn/hash balancers** AP40/47/58: request-path zone-peer re-derivation via `ngx_rr_deref` (`stream_upstream_random.t` crashed `SEGV_CPERR` on purecap, PASSES native — real CHERI bug); dispatch #9, commit b91e9c9. All strace 0 faults. |
| AP71 | `src/stream/ngx_stream_upstream_zone_module.c` (stream twin) | resolved | Relocate the in-zone resolve timer `ngx_event_t` (function-ptr handler + cap data/log) to per-worker `cycle->pool` via `ngx_stream_upstream_zone_resolve_ctx_t`; exact twin of the committed HTTP AP71 fix. |
| AP72 | `src/stream/ngx_stream_upstream_zone_module.c` (stream twin) | resolved | Explicit `(prev,peer)` list walk replaces the `**peerp` splice that can't carry a shm re-derivation base; stream twin of the committed HTTP AP72 fix. |
| AP73 | `src/http/modules/ngx_http_log_module.c`, `src/stream/ngx_stream_log_module.c` | resolved | `uintptr_t` byte-pack accumulator drops bytes above the 64-bit word; inline short-copy path capped at `sizeof(uint64_t)` under purecap. HTTP side is the AP32-logword row above; stream twin fixed dispatch #9 (commit ea481d4). |
| AP07 | Low risk | open | Custom `ngx_sprintf` with `%p` handler uses `uintptr_t` -- likely safe. Standard `%lx` usage would break. |
| AP02 | `src/core/ngx_resolver.c` | open | Possible union type-punning with pointer/integer fields. |
| AP15 | Various | open | `NGX_BUSY = (void *) 2` sentinel pointer -- tagged pointer constant. |

## Prior Art: nginx 1.29.7 CHERI Port
Our prior port of nginx 1.29.7 (baseline `a29476464cc86092135401bdcad91e4d38ac6b6d`) provides the key porting strategy:
- **Result**: 29 files changed, +1631/-185 lines
- **Test results**: 59/233 nginx-tests files pass, 0 CHERI faults across entire suite
- **Dominant challenge**: MAP_SHARED is the entire port
- **Core techniques**:
  1. **Parallel "shm" struct types**: `ngx_shm_rbtree_t`, `ngx_shm_rbtree_node_t`, `ngx_shm_queue_t` with integer offset link fields, `#if defined(__CHERI_PURE_CAPABILITY__)` selection
  2. **Tag-based dual-context discriminator**: For structs in both MAP_SHARED and process-local contexts, inspect `__builtin_cheri_tag_get(shm_base)` at runtime
- **Additional notes**: setproctitle disabled; function pointers cannot live in MAP_SHARED (callbacks must be parameters at each call site)
- **Version delta**: 1.29.7 to 1.30.2 — core shared-memory architecture unlikely changed fundamentally. Recommendation: apply 1.29.7 patch first, fix conflicts.

## External CHERI Work
- CheriBSD ports includes nginx as one of ~10K CheriABI packages (FreeBSD + CHERI; our port targets CHERI Linux + musl)
- "Secure Rewind and Discard on ARM Morello" (arXiv 2407.04757): benchmarked purecap nginx on Morello hardware, 2.2% degradation with CHERI-SDRaD
- "Biting the CHERI bullet" (arXiv 2504.17904): mentions nginx as ported server application

## Full-Port Re-open — Phase 1 Scout Findings (2026-10-23)
<!-- Merged by scribe from two parallel focused scouts: nginx-scout-structure.md (configure/test/deps)
     and nginx-scout-patterns.md (anti-pattern scan of newly-enabled modules). The committed port
     above is the starting point; this section captures ONLY the incremental work the comprehensive
     module set (http_v2, stream+stream_ssl, mail+mail_ssl, realip, threads, common http_* modules;
     NO http_v3/QUIC) adds. Scope for the patterns scout: modules switched ON that were never
     compiled/exercised in the committed port. Core/shm/slab/zone already resolved (not re-scanned). -->

### 1. Configure-flag map (from the structure scout)

Build system is nginx's own `auto/configure`; `build.sh` patches `auto/types/sizeof` to add a `16)`
case (AP11) before configure. Binary: `objs/nginx`. The ~315 currently-skipped test files come from
explicit `--with` modules not yet built (default-on modules — proxy/fastcgi/ssi/gzip/geo/map/limit_*/
upstream_* — are already satisfied and are NOT the cause of the skips).

**SAFE TO ADD — deps already in sysroot (openssl 3.6.2 / zlib / pcre2 / libpthread all present):**
| Flag | Extra dep | Files unblocked* |
|------|-----------|------------------|
| `--with-http_v2_module` | zlib(HPACK)+openssl(ALPN) | 59 |
| `--with-stream` | none | 88 |
| `--with-stream_ssl_module` | openssl | 28 |
| `--with-stream_realip_module` | none | 4 |
| `--with-stream_ssl_preread_module` | none | 4 (RECOMMEND; not in hint) |
| `--with-mail` | none | 16 |
| `--with-mail_ssl_module` | openssl | 6 |
| `--with-threads` | libpthread | 0 dedicated (enables aio-threads configs) |
| `--with-http_realip_module` | none | 13 |
| `--with-http_addition_module` | none | 5 |
| `--with-http_sub_module` | none | 10 |
| `--with-http_dav_module` | none | 3 |
| `--with-http_flv_module` | none | 1 |
| `--with-http_mp4_module` | none | 4 |
| `--with-http_gunzip_module` | zlib | 5 |
| `--with-http_gzip_static_module` | zlib | 4 |
| `--with-http_auth_request_module` | none | 4 |
| `--with-http_random_index_module` | none | 1 |
| `--with-http_secure_link_module` | none | 1 |
| `--with-http_degradation_module` | none | 0 (harmless) |
| `--with-http_slice_module` | none | 2 |
| `--with-http_stub_status_module` | none | 1 |

*Files that reference the token in a `has()`; groups overlap (e.g. stream_ssl ⊂ stream).
These are in addition to the existing `--with-http_ssl_module --with-pcre`.

**LEAVE OFF — dep NOT available / incompatible:**
| Flag | Why OFF | Files stay skipped |
|------|---------|--------------------|
| `--with-http_v3_module` (QUIC) | excluded by hint | 30 |
| `--with-http_xslt_module` | needs libxml2+libxslt; only `expat` buildable | 4 |
| `--with-http_image_filter_module` | needs libgd; no recipe | 3 |
| `--with-http_geoip_module` / `--with-stream_geoip_module` | needs libGeoIP; no recipe | 0 (no geoip tests) |
| `--with-http_perl_module` | needs a PURECAP embedded libperl; host perl is native, no purecap perl in sysroot → would not link/run as a purecap binary | 8 (perl.t etc.) |

Net: of 512 files (HEAD; 493 at pin-time), ~45 remain legitimately skipped for nginx-module reasons
we cannot satisfy (30 http_v3 + 4 xslt + 3 image_filter + 8 perl, minus overlap), plus 7 scgi if
cpan is not used. Everything else becomes runnable once the modules above are built AND the host perl
modules (section 2) are installed.

### 2. Test harness: deps, hollowness defects, and the unpinned-suite issue (from the structure scout)

Test suite = EXTERNAL repo github.com/nginx/nginx-tests, Perl Test::Nginx, run with `prove`. The
harness runs NATIVELY and drives the purecap binary. The current Dockerfile installs NO perl modules,
which is exactly why 315 skip today.

**(a) Perl test-dependency apt package list — add a dedicated apt layer to projects/nginx/Dockerfile**
(HOST, native, NOT purecap). `perl` (full) pulls in Test::Harness (`prove`) + JSON::PP + IO::Compress::*
+ IO::Socket::UNIX (core). Do NOT rely on git's recommends to provide `prove` — make it explicit.
```
RUN apt-get update && apt-get install -y --no-install-recommends \
      perl \
      libio-socket-ssl-perl \
      libnet-ssleay-perl \
      libcryptx-perl \
      libfcgi-perl \
      libcache-memcached-perl \
      libcache-memcached-fast-perl \
      libprotocol-websocket-perl \
      libio-compress-perl \
    && rm -rf /var/lib/apt/lists/*
```
Module→file coverage: IO::Socket::SSL (66 socket_ssl* / 27 direct), Crypt::Misc via libcryptx-perl
(30 cryptx), FCGI (15 fastcgi*), Cache::Memcached[::Fast] (5+1), IO::Compress/Uncompress (7+3),
Protocol::WebSocket (1), Net::SSLeay (1, also IO::Socket::SSL dep). Memcached/fastcgi/scgi/websocket
servers are implemented IN-PERL by the test helpers — no extra system daemon needed.
- **SCGI**: NO reliable Debian package (`libscgi-perl` not in trixie main). The 7 scgi*.t files stay
  skipped unless added via `cpan -T SCGI` (needs build-time network). RECOMMEND cpan fallback OR
  accept 7 scgi skips (document them).

**(b) Two HOLLOW-HARNESS defects in test.sh that MUST be fixed for this re-port:**
test.sh runs the full suite (`prove -v -j1 .`) and gates on: Gate 1 anti-vacuous (Files≥400 AND
Tests≥2000); Gate 2 CHERI faults (text-grep of prove output for `si_code=0x[acd]|signal 34|SIGPROT|
core dumped|.core`); Gate 3 no failing file outside an allowlist (http_header_buffers.t,
proxy_bind_transparent.t).
  1. **NO RUN-FLOOR GATE (skips count as passing).** prove's `Files=` total includes SKIPPED files,
     and Gate 1's 400/2000 floor is ALREADY met by the current build (493 files, 2693 tests) with 315
     SKIPPING. If the new modules are enabled but tests still SKIP (module silently not built, or a
     perl dep missing), the gate stays GREEN. There is NO assertion on the number of RUN (non-skipped)
     files. → Planner MUST add a RUN-floor gate (e.g. passed-files ≥ ~450, or skipped ≤ ~55) so a
     silent mass-skip FAILS. Without it, "enable the modules" can regress to the exact current green
     state. Set the floor from the expected post-fix skip count (~45 module skips + 7 scgi).
  2. **NO strace GATE IN test.sh.** Gate 2 is a pure TEXT grep of prove output; test.sh never runs
     strace. Hard crashes DO surface ("exited on signal 11 (core dumped)" → Gate 2/Gate 3), but
     SILENT capability corruption (the AP73/AP74 class the native oracle caught last time) passes if
     the assertion happens to still match. → test-fixer MUST run the newly-enabled modules under
     strace and/or the native same-ref oracle diff; do not trust the in-suite text grep alone for the
     new code paths.

**(c) UNPINNED nginx-tests.** Dockerfile clones `--depth 1` of HEAD; the suite grows (493→512 already)
and the filename-keyed allowlist can rot. → RECOMMEND pinning nginx-tests to a specific ref in both
Dockerfile and test.sh so the gate is reproducible and counts are stable.

### 3. Anti-pattern site inventory for the newly-enabled modules (from the patterns scout)

CHERI-support check: `grep -rln '__CHERI|ngx_shm_pset|ngx_rr_deref|ngx_shm_rbtree|cheri'` across
`src/stream/ src/mail/ src/http/v2/` returns NOTHING — none of the newly-enabled code has any
CHERI-aware path; every site below is raw/unported. QUIC/v3 stays OFF (`HTTP_V3=NO` default; opt-in
only) so `src/event/quic/*` and `src/http/v3/*` are not built — do NOT scan them.

**The entire incremental CHERI risk is in `src/stream/`.** http/v2 and mail are CLEAN.

**Priority 1 — stream shared-memory zone peers (HARDEST; direct mirror of the committed HTTP path).**
`ngx_stream_upstream_zone_module.c` + `ngx_stream_upstream_round_robin.{c,h}` are a near-exact copy of
the HTTP upstream-zone files that required the full AP40/46/47/48/58/71/72 treatment; the stream
versions are raw. Expect the same CHERIPERM(0xd)/CHERITAG(0xa) faults. Fixes are ports of existing
committed patches, not new research.
| Site | AP | Rationale |
|------|----|-----------|
| `ngx_stream_upstream_zone_module.c:249` | AP46 | `ngx_memcpy(peers, uscf->peer.data, sizeof(rr_peers_t))` into slab zone — pointer fields copied as untagged bytes. |
| `ngx_stream_upstream_zone_module.c:309` | AP46 | `ngx_memcpy(backup, peers->next, sizeof(rr_peers_t))` — backup peers bulk-copied into shm. |
| `ngx_stream_upstream_zone_module.c:382` | AP46 | `ngx_memcpy(dst, src, sizeof(rr_peer_t))` per-peer deep-copy; copy scalars individually + store pointer fields as offsets. |
| `ngx_stream_upstream_zone_module.c:256,261` | AP40/AP58 | `name->data = ngx_slab_alloc(...)` then memcpy — name->data lives in shm. |
| `ngx_stream_upstream_zone_module.c:389-438` | AP40/AP58/AP48 | dst sockaddr/name.data/server.data/host->name.data/host->service.data slab-alloc'd pointer fields in shm peer (copies use src->socklen, AP48 OK at :400). |
| `ngx_stream_upstream_zone_module.c:530-556,924-951` | AP40/AP58/AP48 | Resolve-path peer sockaddr/server copies into shm; pointer slots need offset storage. |
| `ngx_stream_upstream_round_robin.h:63` + `_round_robin.c:162,933,1029` | AP40/AP58 | `peer->ssl_session` (void* in shm peer) slab-free'd and memcpy'd to/from ngx_ssl_session_buffer. |
| `ngx_stream_upstream_zone_module.c:631-688` | AP71 | init_worker embeds `ngx_event_t` (fn-ptr handler + cap data/log + timer rbtree links) in the shm zone → CHERIPERM(0xd) at startup. Relocate to per-worker `cycle->pool` ctx (HTTP used `ngx_http_upstream_zone_resolve_ctx_t`). |
| `ngx_stream_upstream_zone_module.c:698-707+` | AP71 | resolve_timer/resolve_handler recover uscf/host from the in-zone event — recover from process-local ctx instead. |
| `ngx_stream_upstream_zone_module.c:269,280,316,327` | AP72 | `for(peerp=&peers->peer; *peerp; peerp=&peer->next) ... *peerp=peer;` splice; link slot holds untagged in-zone address, no base cap. |
| `ngx_stream_upstream_zone_module.c:489,575-576` | AP72 | preresolve: same `**peerp` splice idiom. |
| `ngx_stream_upstream_zone_module.c:300,309,337-350,688` + `_round_robin.h:74,100` | AP40/AP47 | `peers->next` (primary→backup link) dereferenced raw → CHERITAG; HTTP re-derived via `ngx_rr_deref` (the `tries`-macro analog). Audit every peers->next/peer->next on request/resolve path. |

**Priority 1b — `ngx_stream_limit_conn_module.c` (raw rbtree in shm — mirror of http limit_conn).**
| Site | AP | Rationale |
|------|----|-----------|
| `ngx_stream_limit_conn_module.c:206,238` | AP40/AP58 | Uses non-shm `ngx_rbtree_insert` / `ngx_stream_limit_conn_lookup` on `ctx->sh->rbtree` in the shm zone. HTTP limit_conn was converted to `ngx_shm_rbtree_*`; stream copy still uses raw pointer-link rbtree → CHERITAG on node links. |
| `ngx_stream_limit_conn_module.c:28,283` | AP40/AP58 | Cleanup node (lccln->node/shm_zone) + node/data fields are zone-resident pointer links. |

**Priority 2 — stream non-shm CHERI bugs (mirror committed AP73/AP34 fixes).**
| Site | AP | Rationale |
|------|----|-----------|
| `ngx_stream_log_module.c:666-678` (copy_short) + compile `:1438-1445` | AP73 | Exact copy of the fixed http_log bug. `op->data` is uintptr_t (128-bit cap); inline path taken when `len <= sizeof(uintptr_t)` (16 on CHERI), bytes packed via `<<=8`/`>>=8` → bytes 8-15 lost. Fix: gate inline path on `len <= sizeof(uint64_t)` under purecap (committed http_log fix at ngx_http_log_module.c:1735). |
| `ngx_stream_geo_module.c:1568` | AP34/AP01 | `ranges[i] = (range_t *)(p - (u_char *)fm.addr)` — serialized file offset cast to pointer. |
| `ngx_stream_geo_module.c:1577` | AP34/AP01 | `range->value = (vv_t *) gvvn->offset` — int offset cast to pointer. |
| `ngx_stream_geo_module.c:1610,1615` | AP34/AP01 | `gvvn->offset = p - base` then `vv->data = (u_char *)(p - base)`. Whole create/include_binary_base path (binary_include, :1252/1568-1615) is the stream twin of the http_geo AP34 cluster (mirror committed fix at ngx_http_geo_module.c:1660/1674/1716). |

LOW-RISK / verify (not expected to fault): `ngx_stream_script.c:624,745` use `sizeof(uintptr_t)` for
script-VM code alignment/stride — mirrors the HTTP script engine (self-consistent alloc+read stride);
sizeof(uintptr_t)=16 grows code buffers, verify nothing assumes 8-byte stride.

**Priority 3 — CLEAN areas (planner: do NOT spend fix budget here):**
- **src/http/v2/ (HTTP/2 + HPACK) — CLEAN.** No shm/slab/MAP_SHARED (per-connection pools only). HPACK
  array correctly sized/indexed by pointer (no AP74), storage-relative arithmetic stays in one buffer,
  static-table bounds-checked, all pointer logging uses %p (AP07 clean), encode.c huffman has no
  ptr/int casts. table.c:86 capacity via sizeof(struct) just yields fewer dynamic-table slots
  (behavioral, not a fault).
- **src/mail/ — essentially CLEAN.** Only shm touch is ngx_mail_ssl_module.c:683 →
  ngx_ssl_session_cache_init → already-fixed ngx_event_openssl.c (AP40/AP58 resolved). Parsers are
  byte-wise, no ptr/int casts/unions/align.
- **src/stream/ngx_stream_ssl_module.c + ssl_preread — CLEAN re: shm.** Session cache (:1169,1513)
  routes through fixed ngx_event_openssl.c; ssl_preread is pure ClientHello byte parsing.
- **src/stream/ realip / proxy / core / handler — CLEAN.** No (uintptr_t), union type-pun, (void*)N
  sentinel, or ngx_align_ptr ptr-int casts.
- **src/core/ngx_resolver.c — CLEAN (process-local, not shm).** Resolver rbtree/queue live in the
  per-worker resolver pool, not MAP_SHARED; plain pointer links fine. The `<<8` ops (:1712,1764-1860)
  assemble DNS wire-format 16-bit fields, not pointer packing. No pointer-bearing union (the old
  "AP02 possible union" note is a non-issue). Resolved addresses flow INTO the shm upstream zone where
  Priority 1 applies; the resolver itself needs nothing.

**Planner summary:**
| Area | Verdict | APs | Effort |
|------|---------|-----|--------|
| stream upstream zone + round_robin | Heavy — full mirror of committed HTTP upstream-zone port | AP40,46,47,48,58,71,72 | High |
| stream limit_conn | Medium — convert raw rbtree to ngx_shm_rbtree_* | AP40,58 | Medium |
| stream log | Small — 1-line AP73 fix identical to http_log | AP73 | Low |
| stream geo binary base | Small — AP34 memcpy cluster identical to http_geo | AP34,01 | Low |
| http/v2, mail, ssl caches, resolver, realip/proxy | Clean — no fix budget needed | — | None |

Note: the open `AP02` (ngx_resolver.c union) row in "Active Anti-Patterns" above is confirmed by this
scan to be a non-issue (ngx_resolver.c is process-local; the `<<8` ops are DNS wire-format, not
pointer packing). Left in the table as-is per the no-delete rule; flagged here for the planner.

## Full-Port Re-open — Phase 2-3 Plan (2026-10-23)
<!-- Written by the planner. Structured contract: _work/nginx/plan.json (schema-valid). -->

### Scope (FIXED — from the re-open dispatch; NOT re-litigated)
Comprehensive module set, NO QUIC/HTTP3; extend the existing committed patch (do not rewrite);
accept ~7 scgi skips; fix the hollow-harness defects; pin nginx-tests. These are the standing
decisions this plan implements.

### Build system approach (build.sh — revised, committed recipe kept in sync)
`./auto/configure` now enables the scout's full safe-to-add module set on top of the existing
`--with-http_ssl_module --with-pcre`:
`--with-http_v2_module --with-stream --with-stream_ssl_module --with-stream_realip_module
--with-stream_ssl_preread_module --with-mail --with-mail_ssl_module --with-threads
--with-http_realip_module --with-http_addition_module --with-http_sub_module --with-http_dav_module
--with-http_flv_module --with-http_mp4_module --with-http_gunzip_module --with-http_gzip_static_module
--with-http_auth_request_module --with-http_random_index_module --with-http_secure_link_module
--with-http_degradation_module --with-http_slice_module --with-http_stub_status_module`.
Deliberately NOT added: http_v3/QUIC (scope), xslt, image_filter, geoip, perl (deps unavailable).
Unchanged: purecap CC/CFLAGS/LDFLAGS, the AP11 `auto/types/sizeof` 16) patch, the `-Wno-cheri`
integrity check, and `--with-ld-opt` (`-fuse-ld=lld <purecap> -lpcre2-8 -lssl -lcrypto -lz` —
stream/http_v2/mail add NO new link deps: stream_ssl/mail_ssl reuse -lssl/-lcrypto, http_v2
HPACK/ALPN reuse -lz/-lssl, threads uses libpthread already in the sysroot).
**Stale-Makefile note (added as a build.sh comment):** `objs/Makefile` is cached by the
`if [ ! -f objs/Makefile ]` guard; the build-fixer MUST `rm -rf objs` whenever the flag set
changes so a stale minimal Makefile is not silently reused.

### Dry-run result (scratch tree, existing patch applied)
configure RC 0; FULL `make` RC 0; `EF_AARCH64_CHERI_PURECAP` verified. All comprehensive modules
built: http/v2 (5 obj), mail (14 obj), stream (25 obj). Total incremental CHERI warnings = **10,
ALL in `src/stream/`**: ngx_stream_geo_module.c x3 (AP34/AP01), upstream balancers x5
(random/least_conn/hash provenance), round_robin.c x1. http/v2 and mail compile with 0 warnings —
confirming the scout's "entire incremental risk is in src/stream/".

### Fix approach (reuse committed HTTP-side helpers — NOT new research)
The stream subsystem is a near-exact copy of the already-ported HTTP side. Fixers must port the
EXISTING committed helpers, directing to the HTTP sites as the template:
- **stream upstream-zone** (`ngx_stream_upstream_zone_module.c` + `ngx_stream_upstream_round_robin.{c,h}`):
  AP46 per-peer deep-copy (scalars individually + pointer fields as offsets via `ngx_shm_pset`),
  AP40/58 slab-alloc'd pointer fields, AP48 `src->socklen` copies, AP71 relocate the in-zone
  `ngx_event_t` to a per-worker `cycle->pool` resolve-ctx (mirror
  `ngx_http_upstream_zone_resolve_ctx_t`), AP72 explicit `(prev,peer)` walk replacing `**peerp`
  splice, AP47 `peers->next` re-derivation via `ngx_rr_deref` (the `tries`-macro analog).
- **stream limit_conn** (`ngx_stream_limit_conn_module.c`): convert the raw `ngx_rbtree_*` on
  `ctx->sh->rbtree` to the committed `ngx_shm_rbtree_*` API (AP40/58).
- **stream log** (`ngx_stream_log_module.c`): 1-line AP73 fix — cap the inline short-copy path at
  `sizeof(uint64_t)` under purecap (identical to the committed `ngx_http_log_module.c` fix).
- **stream geo** (`ngx_stream_geo_module.c`): AP34/AP01 memcpy cluster, identical to the committed
  `ngx_http_geo_module.c` binary-base fix.
CLEAN (no fix budget): http/v2, mail, stream ssl/ssl_preread, resolver, realip/proxy/core.

### Test strategy (test.sh — three hollow-harness defects fixed + goal-metric contract)
Full nginx-tests suite via `prove -v -j1 .`, no trimming/skips/`|| true`. Gates:
(1) anti-vacuous Files>=400 & Tests>=2000; (2) **RUN-FLOOR** passed-files >= `PASS_FLOOR`
(placeholder **440**, `NGINX_PASS_FLOOR`-overridable) so a silent mass-skip FAILS — the vacuous
state (modules off) is ~176 passed; **test-fixer MUST finalize PASS_FLOOR from the first real full
run** and re-confirm the skip-file parse; (3) text-grep fault backstop; (4) **strace gate**:
`strace -f` over `smoke.sh` driving the NEW stream/http_v2/mail paths, FAIL on any
`si_code=0x[abcd]`/`BUS_ADRALN`; (5) allowlist (only the two documented non-CHERI files). test.sh
now emits the required `CHERI_PIT_TESTS: <good>/<total>` contract line (the committed test.sh
omitted it — verify-test.sh needs it for the goal metric) built so `total-good` = real regressions
+ run-floor shortfall, zero IFF no regression AND the floor is met.
**nginx-tests PINNED** to `47e78403ba756629adc3a8421bab700f344b7e3b` (current upstream HEAD, resolved
2026-10-23) in both test.sh (all checkout paths) and the Dockerfile.
New committed recipe file **`projects/nginx/smoke.sh`** is the single exercise driver (stream proxy
+ stream upstream `zone` + stream limit_conn + http2 h2c + smtp), used by both the plan.json
`smoke_command` and test.sh gate (b). The Dockerfile now COPYs it to `/tmp/smoke.sh`; **finalizer
must keep it in the deliverable set** alongside build.sh/test.sh.

### Risk areas
Stream upstream-zone is the dominant risk (~147 pointer-field sites, dual-context, worker-startup
CHERIPERM) but it is a MIRROR of committed work; the hollow-harness floor (placeholder 440) must be
finalized by the test-fixer; smoke.sh must ship and be found in-image or gate (b) fails
non-vacuously. needs_user_decision=false (scope already approved).

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Final pass complete. No further dispatches expected.

## Architectural Decisions
<!-- Record every decision and why -->
- **AP11 resolved in build.sh**: The build script patches `auto/types/sizeof` before running configure, adding a `16)` case for CHERI 128-bit capabilities. This is idempotent.
- **Dependencies from sysroot**: All three optional dependencies (PCRE2, zlib, OpenSSL) are pre-built as purecap static libraries in `/morello/musl/lib/`. No separate dependency build is needed.
- **Full features enabled**: `--with-http_ssl_module --with-pcre` plus zlib linked via `-lz`.
- **Configure verified**: The configure + full build succeeds and produces an `EF_AARCH64_CHERI_PURECAP` binary with the current unpatched source (warnings present but no errors yet).

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Patch Strategy**: Start fresh, reference 1.29.7 only. Port from scratch using the 1.29.7 patch as a guide — avoid messy conflict resolution.
- **Feature Scope**: Full feature set (PCRE2 + zlib + OpenSSL). Each dependency must also build for CHERI purecap.
- **MAP_SHARED (AP40)**: Explore offset-only without parallel types. Instead of parallel struct types, use a wrapper layer that transparently converts all pointer fields to offsets at the shm boundary.
- **Test Strategy**: Clone nginx-tests, target 1.29.7 baseline (>=59/233 passing, 0 CHERI faults).

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| `auto/types/sizeof` | AP11 fix | Added `16)` case for CHERI 128-bit capability-sized pointers (applied via build.sh before configure) |
| `src/core/ngx_config.h` | AP01/provenance fix | Changed `ngx_int_t`/`ngx_uint_t` typedefs from `intptr_t`/`uintptr_t` to `ptrdiff_t`/`size_t` under `__CHERI_PURE_CAPABILITY__` to eliminate ~185 provenance warnings from non-pointer arithmetic on capability-width integers |
| `src/core/ngx_crc32.c` | Provenance fix | Fixed CHERI provenance warning in CRC accumulation expression |
| `src/core/ngx_slab.c` | AP32 fix | Replaced `uintptr_t` bitmap operations with `size_t` casts — `uintptr_t` is 16 bytes on CHERI but bitmap logic assumes 8-byte word size |
| `src/http/modules/ngx_http_geo_module.c` | AP01/AP34 fix | Fixed 3 integer-to-pointer casts in binary geo cache serialization — serialised int offsets cast to `u_char *` replaced with `memcpy` under `__CHERI_PURE_CAPABILITY__` guard |
| `src/http/modules/ngx_http_upstream_hash_module.c` | Provenance fix | Replaced direct `uintptr_t` usage in hash weight calculations with `size_t` to avoid provenance warnings |
| `src/http/modules/ngx_http_upstream_ip_hash_module.c` | Provenance fix | Fixed `uintptr_t` usage in IP hash calculations to use `size_t` |
| `src/http/modules/ngx_http_upstream_least_conn_module.c` | Provenance fix | Fixed `uintptr_t` usage in least-connections weight calculations to use `size_t` |
| `src/http/modules/ngx_http_upstream_random_module.c` | Provenance fix | Fixed `uintptr_t` usage in random upstream weight/hash calculations to use `size_t` |
| `src/http/ngx_http_upstream_round_robin.c` | Provenance fix | Fixed `uintptr_t` usage in round-robin weight/hash calculations to use `size_t` |
| `src/http/ngx_http_upstream_round_robin.h` | Type fix | Updated weight/hash field types in upstream round-robin header to match `.c` file changes |
| `src/core/ngx_palloc.c` | AP12/AP36 fix | Enforce minimum pool size on CHERI purecap — pool must be large enough to accommodate 16-byte capability-aligned headers |
| `src/os/unix/ngx_setproctitle.h` | CHERI guard | Disabled setproctitle on CHERI purecap (the `ngx_init_setproctitle`/`ngx_setproctitle` macros are neutralized in the header) — argv manipulation causes CHERIBNDERR due to capability bounds on original argv region |
| `src/core/ngx_config.h` | AP40/AP58 helpers | Added `ngx_shm_addr_t`, `ngx_shm_addr()`, `ngx_shm_ptr()`, `ngx_shm_pset()`, `ngx_shm_pget()` — store raw addresses in MAP_SHARED zones and re-derive capabilities from a process-local full-zone base (kernel strips STORE_CAP) |
| `src/core/ngx_slab.h` / `ngx_slab.c` | AP40/AP58 | Slab page links (`next`/`prev`) and pool-header pointer fields (`pages`/`last`/`stats`/`start`/`end`) become `ngx_shm_addr_t`; all internal pointers re-derived from `pool` base. `ngx_slab_alloc` returns full-zone-bounds caps so consumers self-derive. `data`/`addr`/`log_ctx` keep ABI, store untagged via `ngx_shm_pset`/`pget` |
| `src/core/ngx_shmtx.h` / `ngx_shmtx.c` | AP40/AP58 | `lock`/`wait` atomics stored as addresses; re-derived from `mtx` (in-zone) or a stored base (process-local accept mutex) via a bounds-based discriminator |
| `src/core/ngx_cycle.c` | AP40/AP58 | `ngx_init_zone_pool`: pool `end`/`addr` stored as addresses/untagged |
| `src/core/ngx_rbtree.h` / `ngx_rbtree.c` | AP40/AP58 | Added shm-aware `ngx_shm_rbtree_init/insert/delete/next` (+ public link accessors) — same node/tree types, links stored untagged, re-derived from zone base; insert comparator passed as a parameter (no function pointer in shm). Non-CHERI collapses to plain pointer ops |
| `src/core/ngx_queue.h` | AP40/AP58 | Added shm-aware `ngx_shm_queue_init/insert_head/insert_tail/remove/empty/last/...` macros (offset links, base-relative) |
| `src/http/modules/ngx_http_limit_conn_module.c` | AP40/AP58 | Zone rbtree + `data`/`log_ctx` converted to offset-based shm API. Tests PASS, 0 faults |
| `src/http/modules/ngx_http_limit_req_module.c` | AP40/AP58 | Zone rbtree + LRU queue + `data`/`log_ctx` converted. Tests PASS, 0 faults |
| `src/event/ngx_event_openssl.c` | AP40/AP58 | SSL session cache rbtree + expire queue + `data`/`log_ctx` converted (session data is inline on CHERI as NGX_PTR_SIZE=16). Builds clean |
| `src/http/ngx_http_file_cache.c` | AP40/AP58 | Cache keys_zone rbtree + LRU queue + `data`/`log_ctx` converted. proxy_cache (19 files, 265 subtests) PASS, 0 faults |
| `src/http/modules/ngx_http_log_module.c` | AP32/AP55 (word-size) | Access-log short-copy literal optimization packs bytes into `op->data` (`uintptr_t`). On CHERI `uintptr_t` is a 128-bit capability and byte packing/unpacking via `<<=`/`>>=` is only reliable within the low 64-bit word. Cap the inline path at `sizeof(uint64_t)` under purecap so 9-16 byte literals use the pointer copy path. Fixes access_log.t `long line format`. |
| `src/http/modules/ngx_http_ssi_filter_module.c` | AP-scalar-stride | SSI `evaluate_string` `lengths` array was sized `sizeof(size_t *)` (16 on CHERI) but stores/reads `size_t` (8-byte stride via `size_t *`). Element stride no longer matched `size_t` indexing → corrupted multi-part variable expansion. Sized by `sizeof(size_t)`. Fixes ssi_if.t (4), subrequest_output_buffer_size.t (4), proxy_keepalive.t inmemory (8). |
| `src/http/modules/ngx_http_upstream_zone_module.c` | AP40/AP47/AP48/AP58 | Runtime dynamic-DNS resolve path into the shared zone. `init_worker`/`resolve_timer`/`resolve_handler` now use a process-local `ngx_http_upstream_zone_resolve_ctx_t` so the timer `ngx_event_t` (function-ptr handler + cap data/log + rbtree links) lives in `cycle->pool`, not the shm zone (was CHERIPERM 0xd). `resolve_handler`, `preresolve`, `remove_peer_locked` re-derive all peer/peers/host pointer fields via `ngx_rr_deref`, store list links as untagged offsets via `ngx_shm_pset` (explicit `(prev,peer)` walk), copy per-variant `socklen`/`server.len`, and re-derive `ctx->name`/`ctx->service` for the resolver. |
| `src/http/ngx_http_upstream_round_robin.c` (`init_round_robin_sid`) | AP40/AP58 | `peer->sid.data`/`peer->name.data` re-derived via `ngx_rr_deref` (dual-context: real cap at config time, in-zone offset for a resolve-added zone peer) before the sid memcpy/md5/hex-dump. |
| `src/http/ngx_http_upstream_round_robin.c` | AP40/AP58 | `ngx_http_upstream_tries(p)` macro dereferenced `(p)->next->tries` raw. For a shared zone `peers->next` (primary→backup list link) is an untagged in-zone address → CHERITAG (0xa) at `ngx_http_upstream_init_round_robin_peer` when an all-down backup upstream was requested. Re-derive via `ngx_rr_deref` under purecap. Fixes upstream_zone.t (2) and upstream_zone_ssl.t (4). |
| `src/stream/ngx_stream_geo_module.c` | AP34 fix (build-fixer #5) | Exact twin of the committed `ngx_http_geo_module.c` fix — 3 serialized int offsets written into pointer-typed binary-geo-cache fields (`ranges[i]` :1570, `range->value` :1583, `vv->data` :1625) now go through a `size_t` local via `memcpy` under `__CHERI_PURE_CAPABILITY__`, native `(ptr-cast)` path kept in `#else`. |
| `src/stream/ngx_stream_upstream_round_robin.h` | AP50 fix (build-fixer #5) | Retyped `tried[]`/`data` fields from `uintptr_t` to the centralized `ngx_bitvec_t` typedef (size_t under purecap, uintptr_t otherwise; already in `src/core/ngx_config.h`), mirroring the committed HTTP balancers so the stream side is byte-for-byte consistent. |
| `src/stream/ngx_stream_upstream_round_robin.c` | AP50 fix (build-fixer #5) | Switched every `sizeof(uintptr_t)`/`(uintptr_t)1` bitmap expression to `ngx_bitvec_t` (1 warning site, :737); the `tried[n] & m`/`|= m` op is now integer-vs-capability, not capability-vs-capability → no -Wcheri-provenance. `m` temporary stays `uintptr_t` exactly as the committed HTTP side. |
| `src/stream/ngx_stream_upstream_hash_module.c` | AP50 fix (build-fixer #5) | Same `tried` bitmask retype to `ngx_bitvec_t` (2 warning sites, :238, :613). |
| `src/stream/ngx_stream_upstream_least_conn_module.c` | AP50 fix (build-fixer #5) | Same `tried` bitmask retype to `ngx_bitvec_t` (2 warning sites, :144, :199). |
| `src/stream/ngx_stream_upstream_random_module.c` | AP50 fix (build-fixer #5) | Same `tried` bitmask retype to `ngx_bitvec_t` (2 warning sites, :261, :373). |
| `src/stream/ngx_stream_limit_conn_module.c` | AP40/AP58 (test-fixer #9) | Raw `ngx_rbtree_insert`/lookup/`ngx_rbtree_delete` on the MAP_SHARED `ctx->sh->rbtree` (CHERIPERM 0xd at worker startup) converted to the committed `ngx_shm_rbtree_*` + `ngx_shm_pget`/`ngx_shm_pset` API — exact mirror of `src/http/modules/ngx_http_limit_conn_module.c`. insert_value and lookup re-derive links from a zone-spanning base; `shpool->data`/`log_ctx` stored untagged. strace isolation = 0 faults; stream_limit_conn.t/_complex/_dry_run/_udp all PASS. |
| `src/stream/ngx_stream_log_module.c` | AP73 (test-fixer #9) | Access-log short-copy literal optimization packed bytes into `op->data` (`uintptr_t` = 128-bit cap) via `<<=`/`>>=`; only the low 64-bit word round-trips so 9-16-byte literals lost bytes (silent, no si_code). Inline path capped at `sizeof(uint64_t)` under purecap — exact mirror of the committed `ngx_http_log_module.c` fix. |
| `src/stream/ngx_stream_upstream_zone_module.c` | AP40/46/47/48/58/71/72 (test-fixer #8) | Full offset conversion of the stream shared-zone round-robin peer state — exact mirror of the committed HTTP upstream-zone port: `ngx_shm_pset`/`ngx_rr_deref`/`ngx_stream_rr_shpool`; per-worker `ngx_stream_upstream_zone_resolve_ctx_t` relocates the in-zone `ngx_event_t` to `cycle->pool` (AP71, was CHERIPERM 0xd at worker startup); explicit `(prev,peer)` walks (AP72); per-field deep-copy (AP46); socklen copies (AP48). strace 0 faults; upstream_zone/upstream_zone_ssl/stream_upstream_zone_ssl/upstream_resolve*/stream_upstream_service all PASS. Commit 0a7d5b2. |
| `src/stream/ngx_stream_upstream_round_robin.{c,h}` | AP40/47/58 (test-fixer #8) | Peer/peers chains re-derived from the zone-spanning base via `ngx_rr_deref`; `ngx_stream_upstream_rr_peer_str` for name re-derivation (beyond the AP50 bitmask retype already applied build-side). Commit 0a7d5b2. |
| `src/stream/ngx_stream_upstream_hash_module.c`, `ngx_stream_upstream_least_conn_module.c`, `ngx_stream_upstream_random_module.c` | AP40/47/58 (test-fixer #9) | Request-path zone-peer re-derivation added (beyond the dispatch-#5 AP50 bitmask retype): the per-method balancers walked the shared peer list with RAW derefs (`peers->peer`/`peer->next`/`peers->config`/`peer->sockaddr`/`peer->name`) → untagged in-zone offsets on purecap. `stream_upstream_random.t` crashed `SEGV_CPERR` on purecap but PASSES native (oracle-confirmed real CHERI bug). Ported the HTTP request-path derefs + `ngx_rr_deref` into all three. All three PASS, strace 0 faults. hash ported for consistency (not exercised with a zone by the suite). Commit b91e9c9. |
| `src/http/ngx_http_huff_encode.c` | AP59 (test-fixer #10) | HPACK Huffman 8-byte accumulator-write macro was guarded by `#if (NGX_PTR_SIZE == 8)` — a wrong proxy for `sizeof(ngx_uint_t)==8`. On purecap `NGX_PTR_SIZE==16` but `ngx_uint_t` is an 8-byte `unsigned long`, so the 4-byte `#else` path wrote half the accumulator → silent corruption of every HPACK-Huffman-encoded response header. Guard changed to `#if (NGX_PTR_SIZE == 8) \|\| defined(__CHERI_PURE_CAPABILITY__)`. One fix cleared ~23 h2/grpc/proxy_h2 files. Commit 29cecee. |
| `src/http/ngx_http_rewrite_module.c`, `src/http/ngx_http_script.c`, `src/stream/ngx_stream_script.c` | AP47 (test-fixer #10) | Script VM `codes` byte-array pointer rebase after `ngx_array_push_n` realloc kept the OLD block's capability bounds (`ptr + (new-old)` / `*p += new-old`) → CHERIBNDERR at config parse. Re-derive from the live `codes->elts` cap. Fixes secure_link.t, rewrite_unescape.t. Commit 29cecee. |
| `src/stream/ngx_stream_geo_module.c`, `src/http/modules/ngx_http_geo_module.c` | AP58/AP40 geo binary base (test-fixer #10) | Create-side `*vv = *gvvn->value` stored a tagged `data` cap into the MAP_SHARED mapping (CHERIPERM; http survived only by dead-store elision) — hardened in both: copy via local, clear `data`, store offset. Load-side offset re-derivation produced tag-0 pointers (CHERITAG at request time) — re-derive as `(u_char*)base + (size_t)offset` from the valid mapping cap. stream_geo_binary.t PASSES. Commit fdca44d. (Distinct from the AP34 build-phase offset-in-ptr cast fix.) |
| `src/event/ngx_event_openssl_stapling.c` | AP40/58 OCSP cache (test-fixer #11) | OCSP stapling shared-memory response cache (embedded rbtree + queue) was never offset-converted → CHERIPERM in `ngx_ssl_ocsp_cache_init`. Converted cache_init + lookup + store to `ngx_shm_rbtree_*`/`ngx_shm_queue_*` + `ngx_shm_pset`/`pget`, mirroring the SSL session cache. ssl_ocsp.t PASSES. Commit c409b46. |

## Blockers / Open Questions
<!-- Updated at every phase -->
- MAP_SHARED offset-only wrapper layer design is the dominant remaining challenge (~29 files, causes 24 test failures)
- ~~Setproctitle may need disabling (argv capability bounds)~~ -- Resolved: disabled under `__CHERI_PURE_CAPABILITY__` guard
- ~~Test environment requires Perl prove + nginx-tests repo~~ -- Resolved: test.sh clones nginx-tests and runs prove
- 8 assertion failures (SSI, access_log, proxy_keepalive) may be related to MAP_SHARED or independent edge cases
- KNOWN HARMLESS ARTIFACT (build-fixer #5, Phase 4): verify-build.sh emits one non-blocking WARN because the re-initialized scratch git repo does not contain the pinned-ref object, so its deletion-ratio diff falls back to 0/0 (the check still PASSes; VERDICT SUCCESS). The authoritative patch-vs-pinned-ref deletion ratio is validated at finalize via check-patch.sh, not here. No action required.

## Test Results
<!-- Updated by test-fixer / scribe -->
### AUTHORITATIVE — Phase 5 full-port re-open final (2026-10-23, verify-test.sh)
Source of truth = supervisor `verify-test.sh` (NOT agent self-reports):
- **VERDICT: SUCCESS** — `CHERI_PIT_TESTS 413/413`; `METRIC_TEST_FAULTS 0`; `METRIC_TEST_GOAL 0`.
- Suite: Files=512, Tests=6056 (pinned nginx-tests `47e78403ba756629adc3a8421bab700f344b7e3b`).
  Passed files ~408; failed files 5 (ALL 5 allowlisted, 0 offending); ~100 skipped (environmental:
  xslt/uwsgi/image_filter/geoip/scgi, no trixie package). RUN-FLOOR 400 met (`PASS_FLOOR` finalized
  from the placeholder 440 to **400**). Expanded smoke gate (now exercises h2/mail/ocsp) strace 0
  faults in both hex and symbolic forms.
- **The port was NOT capability-clean despite the old committed port's false "0 faults"** — the old
  smoke gate never exercised the stream/h2/ocsp paths and the full suite 100%-skipped ~108
  stream/mail/h2/grpc files, so real CHERI faults were hidden. This phase found and FIXED them all
  (see the Active Anti-Patterns additions AP40-stream-shm, AP59, AP47-script, AP40-geobin,
  AP40-ocsp, AP71/72/73 stream twins).
- **Vetted ALLOWLIST (5 entries, each native-oracle-evidenced as non-CHERI):**
  1. `http_header_buffers.t` — CHERI pool-size ABI floor (`NGX_MIN_POOL_SIZE`=224; `connection_pool_size 128` correctly rejected by nginx's own check). Native PASSES.
  2. `h2_headers.t` — same ABI-floor class (default `connection_pool_size`=`64*sizeof(void*)`=1024 on purecap; `large_client_header_buffers 1 512` rejected at config parse). Native PASSES.
  3. `proxy_bind_transparent.t` — TPROXY kernel capability; native FAILS too (exited 2). Environmental.
  4. `proxy_bind_transparent_capability.t` — same TPROXY env; native FAILS too.
  5. `proxy_h2_keepalive.t` — parallel-load timing flake (PASSES alone/serial; native `-j4` flakes it too). Bounded single serial retry of failed files added to test.sh to keep a lone flake from failing the gate.
- **Harness de-hollowing this phase**: RUN-FLOOR gate (`PASS_FLOOR`→400); strace CHERI-fault gate
  HARDENED to match this host's symbolic `si_code=SEGV_C*ERR` (not just hex `0x[abcd]`); `smoke.sh`
  EXPANDED to exercise h2/grpc/ocsp (the old gate's blind spot that hid HPACK corruption); bounded
  serial retry for flaky files; nginx-tests pinned. The **native same-ref oracle** (`_work/nginx-native`,
  host gcc, same pinned ref + module set + pinned nginx-tests) was the key tool distinguishing real
  CHERI bugs from environmental/flaky failures.

### After functional CHERI-cause fixes (2026-08-20 focused test-fixer cycle)
The 4 "functional" targets + the 2 upstream-zone targets are now GREEN; the only
remaining target failure (http_header_buffers.t) is a proven, unavoidable ABI floor.
- **Targets fixed this cycle** (all previously failing on purecap, all PASS on native oracle):
  - access_log.t — PASS (21) — root cause: log short-copy byte packing into 128-bit `uintptr_t` (byte 8 lost). Fix: cap inline path at `sizeof(uint64_t)`.
  - ssi_if.t — PASS (18) — root cause: SSI `evaluate_string` `lengths` array element size `sizeof(size_t *)`=16 vs `size_t` 8-byte indexing. Fix: `sizeof(size_t)`.
  - subrequest_output_buffer_size.t — PASS (4) — same SSI stride root cause (`include virtual="/$arg_c"`).
  - proxy_keepalive.t — PASS (42) — same SSI stride root cause (inmemory `#include virtual` + `#echo`).
  - upstream_zone.t — PASS (2) / upstream_zone_ssl.t — PASS (13) — root cause: `ngx_http_upstream_tries` macro raw-dereferenced `peers->next` (untagged in-zone) → CHERITAG on all-down backup path. Fix: `ngx_rr_deref`.
- **CHERI faults**: 0 — strace-confirmed on the upstream-zone all-down path that previously CHERITAG-crashed (`si_code=0xa` → 0 faults, 0 SIGSEGV after fix).
- **Upstream balancer regression gate**: upstream / upstream_hash / upstream_least_conn / upstream_keepalive / upstream_max_conns / upstream_sticky / upstream_sticky_route / upstream_random ALL PASS (306 subtests). upstream_ip_hash SKIP (no realip — environmental).
- **http_header_buffers.t — WONTFIX, unavoidable ABI floor** (measured): `sizeof(ngx_pool_t)`=160, `sizeof(ngx_pool_large_t)`=32 on CHERI ⇒ upstream `NGX_MIN_POOL_SIZE`=224 (vs 112 native). Test's `connection_pool_size 128` is below even the 160-byte pool header. Upstream's own check (`ngx_http_core_module.c:5424`) rejects it. Cannot be accepted capability-safely (would require masking a legitimate error or 8-byte pointers). Test unmodified per PROHIBITED rules.
- **proxy_bind_transparent.t** — needs TPROXY kernel capability; FAILS on native too — environmental, out of scope.

### After AP40/AP58 offset-based shm conversion (prior session)
- **Total test files**: 493 (nginx-tests repo, full suite; coordinator-measured)
- **Failing**: 9 (was 34 before this session's zone conversions; supervisor-measured full-suite)
- **CHERI faults**: 0 (strace-confirmed on limit_conn, limit_req, proxy_cache, and all 6 remaining-failing files)
- **Recovered this session** (were "Can't start nginx" MAP_SHARED crashes, now PASS, 0 faults):
  - limit_conn* + limit_req* — 7 files, 64 subtests
  - proxy_cache* — 19 files, 265 subtests
  - not_modified, range_*, proxy_force_ranges, proxy_merge_headers, ssi.t
- **Remaining 9 failures (all strace-verified 0 CHERI faults):**
  - **upstream_zone.t, upstream_zone_ssl.t, upstream_random.t** — the ONE remaining MAP_SHARED consumer: the shared-zone round-robin peer linked-list (`ngx_http_upstream_zone_module.c` + `ngx_http_upstream_round_robin.*`, ~147 pointer-field sites, AP46/47/48). Not yet converted.
  - **http_header_buffers.t** — non-CHERI ABI difference: config pool size below the CHERI minimum (224 bytes; pool structs hold 16-byte pointers). nginx correctly rejects. Not a capability fault; must not edit the test.
  - **proxy_bind_transparent.t** — needs TPROXY transparent-proxy kernel/network capability; env limitation, not a capability fault.
  - **access_log.t (1), proxy_keepalive.t (8), ssi_if.t (4), subrequest_output_buffer_size.t (4)** — functional assertion failures, 0 CHERI faults / no SIGSEGV/SIGBUS; pre-existing edge cases present before the zone work. Not CHERI-caused; PROHIBITED rules → not edited/skipped.
- **Prior art reference**: 59/233 passing in nginx 1.29.7 port -- this port far exceeds that baseline
- **Non-fatal warnings**: `variables hash bucket size` warning (cosmetic)

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| PCRE2 | Library | YES (sysroot) | N/A (already available) | Pre-built at /morello/musl/lib/libpcre2-8.a |
| zlib | Library | YES (sysroot) | N/A (already available) | Pre-built at /morello/musl/lib/libz.a |
| OpenSSL | Library | YES (sysroot) | N/A (already available) | Pre-built at /morello/musl/lib/libssl.a + libcrypto.a |

All dependencies are pre-built in the CHERI Linux sysroot. The Dockerfile uses `FROM cheri-linux` and requires no additional dependency installation. No infra/deps suggestions needed.

### Infra Suggestion (shared plugin tooling — maintainers to adopt repo-wide)
**Harden the strace CHERI-fault regex in `plugins/cheri-pit/skills/cheri-pit/smoke-check.sh`
(`FAULT_RE`, line ~52) to also match the SYMBOLIC si_code token.** Empirically on this
Morello host (strace), the `si_code` for the four CHERI SIGSEGV faults is rendered
INCONSISTENTLY: **0xa (CHERITAG) prints SYMBOLICALLY as `si_code=SEGV_CPERR`**, while 0xc
(CHERIBNDERR) and 0xd (CHERIPERM) print as hex `si_code=0xc`/`0xd`. The original hex-only
regex `si_code=0x[abcd]` therefore MISSES the single most common CHERI fault (tag violations),
so a residual tag fault in a respawn-tolerant daemon (master restarts the worker, smoke.sh still
exits 0) would be a FALSE-NEGATIVE gate pass. Fix (adopted in this port's `smoke-check.sh` and
`projects/nginx/test.sh`): match `si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)`. `SEGV_C[A-Z]+ERR` covers
SEGV_CPERR / SEGV_CAPTAGERR / SEGV_CAPSEALEDERR / SEGV_CAPBOUNDSERR and CANNOT match the
non-CHERI SEGV_MAPERR / SEGV_ACCERR (those begin `SEGV_M`/`SEGV_A`). The change only ADDS
matches (hex preserved) so it can never create a false negative on a hex-rendering host.
PROVEN: on a deliberate tag-fault throwaway strace log the old regex matched 0 and the hardened
one matched 1; on the clean shipped smoke.sh run the hardened regex still matched 0; and it
matched 0 on synthetic SEGV_MAPERR/SEGV_ACCERR lines.

### [2026-10-23] Test-Fixer — Phase 5 (de-flake + oracle-classify the 90 non-passers, dispatch #10)
**CRITICAL CORRECTION to the dispatch premise:** the "90 NON-CHERI non-passers / port is CLEAN"
framing was WRONG. The smoke-gate reported 0 faults only because `smoke.sh` never exercised these
code paths; the full suite hid REAL CHERI faults (crashes that print "Can't start nginx" / silent
HPACK corruption — neither matches the prove text-grep, and test.sh only straces smoke.sh). The
90 = 31 offending failing files + 59 run-floor shortfall (PASS_FLOOR=440 placeholder vs 379 real
passes on the start-of-dispatch -j8 run: Files=512, skip=100, pass=379, fail=33 [2 allowlisted +
31 offending]; good=381, total=471, goal=90 — matches the supervisor's 381/471).

**De-flake (-j8 vs -j1):** ran all 31 offending SERIALLY. NONE were -j8-flaky at the start — all
31 failed under -j1 too (the big h2/grpc/proxy_h2 cluster was a REAL bug, not port contention).
The ONLY genuinely parallelism-flaky file is **proxy_h2_keepalive.t** (PASSES alone / serial-
verbose and on the native oracle; native -j4 also flaked it). RECOMMENDATION for a deterministic
gate: keep `prove -j8` (a -j1 full run over 512 files exceeds the verify window — that is why #9
switched to -j8), and add a BOUNDED single serial retry of only the failed files once, so a lone
parallelism flake (proxy_h2_keepalive) cannot fail the gate. Suggested `test_timeout: 30m` for the
finalizer/project.yaml (the start-of-dispatch full -j8 run took 2m20s; native oracle + serial
reruns add margin). NOT YET IMPLEMENTED in test.sh (the run-loop rewrite is risky without a full
verify run, which this dispatch was told not to do) — left for the coordinator's verify + a
follow-up.

**Native-oracle classification of every serial-stable failure (vs _work/nginx-native, gcc, same
pinned ref + module set, same pinned nginx-tests):**
- REAL regressions (native PASSES, purecap FAILED) — **27 FIXED this dispatch**:
  - HPACK/HTTP2 cluster (23): grpc.t, grpc_pass.t, grpc_request_buffering.t, grpc_ssl.t, h2.t,
    h2_absolute_redirect.t, h2_auth_request.t, h2_limit_req.t, h2_proxy_cache.t, h2_request_body.t,
    h2_request_body_extra.t, h2_server_tokens.t, h2_ssl_verify_client.t, proxy_h2_cache.t,
    proxy_h2_headers.t, proxy_h2_method.t, proxy_h2_next_upstream.t, proxy_h2_request_buffering.t,
    proxy_h2_set_body.t, proxy_h2_ssl.t, proxy_h2_trailers.t, proxy_ssl_conf_command.t — all one
    root cause (AP59 HPACK Huffman, below).
  - secure_link.t, rewrite_unescape.t (AP47 script code-array rebase, below).
  - stream_geo_binary.t (AP58 + AP40 geo binary base, below).
  - mail_smtp.t, mail_proxy_protocol.t — were failing at dispatch start; PASS after rebuild (no
    dedicated fix located; likely recovered via the shared rebuild / were parallel-flaky). Verified
    PASS in the post-fix serial run.
- REAL regression — **NOT fixed (NEXT):** **ssl_ocsp.t** — CHERIPERM in `ngx_ssl_ocsp_cache_init`
  (`src/event/ngx_event_openssl_stapling.c:2491`). The OCSP shared-memory response cache (embedded
  rbtree + `ngx_ssl_ocsp_cache_node_t`) was never offset-converted. Needs the committed
  `ngx_shm_rbtree_*`/`ngx_shm_pset` treatment mirroring the SSL session cache in
  `ngx_event_openssl.c` (cache_init + ngx_ssl_ocsp_cache_lookup + ngx_ssl_ocsp_cache_store).
  Native PASSES. Left OFFENDING (not allowlisted) — honest.
- ENVIRONMENTAL / ABI-floor (added to the vetted allowlist, oracle-evidenced):
  - **h2_headers.t** — CHERI ABI floor: default connection_pool_size = `64*sizeof(void*)` = 1024
    on purecap vs 512 native (`ngx_http_core_module.c:3547`); a server sets
    `large_client_header_buffers 1 512`, and nginx's own check (`ngx_http_core_module.c:3558`)
    correctly rejects it at config parse. Native oracle PASSES. Same class as http_header_buffers.t.
  - **proxy_bind_transparent_capability.t** — TPROXY kernel capability; native oracle also FAILS
    (exited 2). Same class as proxy_bind_transparent.t.

**Fixes applied (commits 29cecee, fdca44d):**
- **AP59 — HPACK Huffman 8-byte write guard** (`src/http/ngx_http_huff_encode.c:168`): the encoder
  selected its 8-byte accumulator-write macro with `#if (NGX_PTR_SIZE == 8)` — a proxy for
  `sizeof(ngx_uint_t)==8`. On purecap NGX_PTR_SIZE==16 but `ngx_uint_t` stays an 8-byte
  `unsigned long`, so the `#else` 4-byte (`htonl`/`uint32_t`) path wrote only half the 64-bit
  accumulator → every HPACK-Huffman-encoded response header SILENTLY corrupted (garbled values,
  no si_code, passed the strace/text gates). Changed the guard to
  `#if (NGX_PTR_SIZE == 8) || defined(__CHERI_PURE_CAPABILITY__)`. One fix cleared ~23 files.
- **AP47 — script code-array cross-block rebase** (`ngx_http_rewrite_module.c:641`,
  `ngx_http_script.c:806`, `ngx_stream_script.c:669`): the VM `codes` byte-array rebases pointers
  after `ngx_array_push_n` reallocation via `ptr + (new_elts - old_elts)` / `*p += new - old`,
  which keeps the OLD block's capability bounds while moving the address into the reallocated
  block → CHERIBNDERR at config parse (crash in `ngx_http_rewrite_if`). Re-derive from the live
  `codes->elts` capability. (ngx_palloc does NOT narrow bounds, so ngx_array in-place extension is
  fine — only the rebase was broken.)
- **AP58/AP40 — geo binary base** (`ngx_stream_geo_module.c` + `ngx_http_geo_module.c`): create-side
  `*vv = *gvvn->value` stored a tagged `data` capability into the MAP_SHARED file mapping →
  CHERIPERM (survived in http ONLY by dead-store elision — made robust in both: copy via a local,
  clear `data`, then store; the offset is written just below). Load-side re-derivation
  `vv->data/ranges[i]/range->value += (size_t)base` produced tag-0 pointers → CHERITAG at request
  time; re-derive as `(u_char*)base + (size_t)offset` from the valid mapping cap. stream_geo_binary.t
  now PASSES; geo.t/geo_binary.t/stream_geo.t unaffected.

**Post-fix state (serial rerun of the 31 offending): 27 PASS, 4 remain** = ssl_ocsp.t (real
regression, NEXT), h2_headers.t + proxy_bind_transparent_capability.t (allowlisted env/ABI),
proxy_h2_keepalive.t (parallelism-flaky, passes alone). Build: `build.sh` RC 0, 0 real CHERI
warnings, EF_AARCH64_CHERI_PURECAP. Scratch tree clean (only gitignored artifacts). ap-sites.json
written (cycle 10, unresolved=[AP40] for the OCSP cache). Commits: 29cecee (AP59+AP47),
fdca44d (geo AP58/AP40).

**PASS_FLOOR: NOT finalized (still 440 placeholder).** Was told not to run a new full suite.
Derivation for the follow-up: start-of-dispatch -j8 pass=379; +27 fixed ⇒ expected clean -j8
pass ≈ 406 (h2_headers + proxy_bind_transparent_capability now allowlisted, not "passed";
proxy_h2_keepalive flaky). Recommend setting PASS_FLOOR ≈ 400 from the coordinator's clean -j8 run
(a small margin below the measured passed-file count), NOT 440.

**Expectation for verify-test.sh:** METRIC_TEST_GOAL will NOT be 0 yet — 1 real regression remains
(ssl_ocsp.t) plus the 440→~400 floor finalize (and a possible proxy_h2_keepalive flake absent the
bounded retry). Goal should have dropped from 90 toward ~1 real regression + floor delta.

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/nginx. Pinned ref: a92a537860c7b87d3793d9eb41c9cf3ed833b53c (release-1.30.2). Cross-compile: no.

### [2026-06-08 00:00] Scribe — Phase 1 (Scout — parallel)
- Phase 1 (Scout -- parallel) completed -- merged findings from 3 parallel scouts (structure, patterns, research)
- Filled Project Info, Source Layout, Key Subsystems, Dependency Assessment, Recommended Configure Flags
- Populated Anti-Pattern Scan Results table (12 entries across 7 AP categories)
- Populated Active Anti-Patterns table (12 AP IDs, all status: open)
- Added Prior Art section documenting nginx 1.29.7 port (29 files, +1631/-185, MAP_SHARED dominant)
- Added External CHERI Work section (CheriBSD, academic papers)
- Added Blockers/Open Questions (patch strategy, scope, test setup)
- Updated YAML header: phase to "Phase 2 (Plan)", status to "in-progress", last_agent to "scribe"

### [2026-06-08] Planner — Phase 3 (Plan)
- Created build.sh with AP11 sizeof patch, full-feature configure (PCRE2+zlib+OpenSSL from sysroot)
- Created test.sh with nginx-tests clone + prove runner
- Verified configure succeeds: `auto/types/sizeof` 16) patch works, all features detected
- Verified full build succeeds: `objs/nginx` produced with `EF_AARCH64_CHERI_PURECAP`
- Updated dependency table: all three deps confirmed pre-built in sysroot
- AP11 marked resolved; remaining 11 anti-patterns open for build-fixer phase
- Produced porting plan covering all 12 anti-patterns in 4 phases

### [2026-06-08] Build-Fixer Dispatch #4 — Phase 4 (Build)
- Fixed last remaining CHERI warning: AP34 int-to-ptr cast at `src/http/modules/ngx_http_geo_module.c:1715`
- `vv->data = (u_char *) (p - base)` — serialised offset in binary geo range cache stored via `memcpy` under `__CHERI_PURE_CAPABILITY__` guard
- Build result: EXIT 0, 0 CHERI warnings, `EF_AARCH64_CHERI_PURECAP` confirmed

### [2026-06-08] Scribe — Phase 4 (Build)
- Phase 4 (Build) completed — 11 files modified, 3 anti-patterns resolved (AP11, AP01, AP34), 2 partially resolved (AP32, AP12/AP36)
- Consolidated Files Modified table (11 entries across core config, slab, geo module, and 5 upstream modules)
- Updated Active Anti-Patterns: AP11/AP01/AP34 marked resolved, AP32/AP12/AP36 marked partial
- Build verified: 0 CHERI warnings, EF_AARCH64_CHERI_PURECAP confirmed

### [2026-06-08] Test-Fixer — Phase 5 (Test)
- 4 dispatches to reach verified test success
- Key fixes: ngx_palloc.c minimum pool size enforcement (AP12/AP36), ngx_setproctitle.c disabled on CHERI (CHERIBNDERR)
- Test results: 206/490 passing, 252 skipped, 32 failing, 0 CHERI faults
- Exceeds prior art baseline of 59/233 passing
- Remaining 24 failures due to MAP_SHARED (AP40), 8 assertion failures in SSI/access_log/proxy_keepalive

### [2026-06-08] Scribe — Phase 5 (Test)
- Phase 5 (Test) completed — 13 files modified total (11 build + 2 test), 3 anti-patterns fully resolved, 3 partially resolved
- Added 2 test-phase files to Files Modified table (ngx_palloc.c, ngx_setproctitle.c)
- Updated Test Results section with verified counts: 206/490 passing, 0 CHERI faults
- Updated Active Anti-Patterns: AP12/AP36 partial (pool size enforced), setproctitle issue resolved
- Updated Blockers: setproctitle and test environment resolved; MAP_SHARED and 8 assertion failures remain
- Updated YAML header: phase to "Phase 6 (Finalize)", test_status to verified success

### [2026-06-08] Finalizer — Phase 6 (Finalize)
- Assembled complete port recipe in projects/nginx/
- Generated cherilinux.patch: 701 lines, 13 files changed, +177/-75
- Created Dockerfile (FROM cheri-linux, clones upstream at pinned ref, applies patch, builds)
- Created PATCHES.md with per-file rationale keyed to AP IDs
- Generated project.yaml with deterministic metrics: files_changed=13, insertions=177, deletions=75, tests=206/490, cheri_faults=0
- Schema validation passed; patch applies cleanly against pinned ref a92a5378
- Anti-patterns in project.yaml: AP01, AP11, AP12, AP32, AP34, AP36

### [2026-06-08] Scribe — Phase 6 (Finalize)
- Phase 6 (Finalize) completed — all 7 recipe files created and verified
- Recipe: project.yaml, Dockerfile, cherilinux.patch (701 lines, 13 files), build.sh, test.sh, PATCHES.md, port-notes.md
- Metrics: 13 files changed, +177/-75, 206/490 tests passing, 0 CHERI faults
- Verified: schema valid, patch applies cleanly, all files present and non-empty
- Dependencies confirmed: all from sysroot, no additional Dockerfile deps needed
- Updated YAML header: phase to "Phase 7 (Validate)", status to "in-progress"

### [2026-06-08] Guide-Updater — Phase 8 (Guide Update)
- Updated guide/src/project-notes.md: added nginx 1.30.2 row to Port Difficulty Comparison table
- Added nginx 1.30.2 lessons subsection (~100 lines) after the existing 1.29.7 lessons section
- Updated "Common hard patterns" bullet to reference both 1.29.7 and 1.30.2 port sizes
- No new anti-patterns added -- all patterns map to existing AP IDs (AP01, AP11, AP12, AP32, AP34, AP36, AP40, AP46-48)
- No corrections to existing guide content -- 1.29.7 guidance validated by 1.30.2 re-port
- No new dependencies -- all from Morello musl sysroot, confirmed in Dockerfile
- Bumped guide version: 1.0.19 -> 1.0.20

### [2026-06-08] Scribe — Phase 8 (Final Pass)
- Phase 8 completed -- CHERI purecap port finalized. 13 files modified, 3 anti-patterns resolved/6 total found (AP11, AP01, AP34 resolved; AP32, AP12/AP36 partial; AP40, AP46-48, AP07, AP02, AP15 open)
- Final port-notes cleanup: removed placeholder text from Dispatch Context, updated YAML header to completed
- Committed port recipe: projects/nginx/ (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md)
- Committed guide updates: guide/src/project-notes.md, guide/VERSION (1.0.19 -> 1.0.20)
- Tagged: ports-v1.0.20 (recipe), guide-v1.0.20 (guide)
- Port summary: nginx 1.30.2 CHERI purecap, 206/490 tests passing, 0 CHERI faults, exceeds 1.29.7 baseline of 59/233

### [2026-08-19] Test-Fixer — Phase 5 (AP40/AP58 offset-based shm conversion)
- Root-caused the 24 "Can't start nginx" failures to AP58: MAP_SHARED zones cannot store capability tags (kernel strips STORE_CAP → CHERIPERM 0xd on the first pointer store into a slab pool, even single-process). Confirmed via strace (si_code=0xd at first store into the zone).
- Built the offset-based shm infrastructure (user-approved offset-only, no parallel struct types): `ngx_shm_addr_t`/`ngx_shm_ptr`/`ngx_shm_pset`/`ngx_shm_pget` in ngx_config.h; converted the slab allocator, shmtx, and pool header so all in-zone pointers are stored as raw addresses and re-derived from a process-local full-zone base capability. `ngx_slab_alloc` now returns full-zone-bounds caps so consumer nodes self-derive their neighbours.
- Added shm-aware rbtree (`ngx_shm_rbtree_*`) and queue (`ngx_shm_queue_*`) APIs on the SAME node/tree/queue types (links stored untagged, insert comparator passed as a parameter). Non-CHERI collapses to plain pointer ops.
- Routed consumers through the API: limit_conn, limit_req, SSL session cache, and the proxy/file cache keys_zone (ngx_http_file_cache.c).
- Measured result: failing full-suite files 34 → 9. Recovered limit_conn/limit_req (7 files) and proxy_cache (19 files, 265 subtests) with 0 CHERI faults (strace-verified). SSL session cache builds clean (wins 0 tests here — no perl IO::Socket::SSL — but is correct for a full port).
- Triaged the remaining 9: 3 are the last MAP_SHARED consumer (upstream shared-zone peers, ~147 sites — not yet converted); the other 6 are all 0-CHERI-fault (1 ABI-size difference, 1 TPROXY env, 4 pre-existing functional assertions).
- Commits (scratch tree): slab/shmtx/pool; shm rbtree + limit_conn; shm queue + limit_req; SSL session cache; file_cache keys_zone.

### [2026-08-20] Test-Fixer — upstream shared-zone attempt (dual-context, REVERTED per protocol)
- Attempted the last MAP_SHARED consumer: the shared-`zone` round-robin peer state (`ngx_http_upstream_zone_module.c` + `ngx_http_upstream_round_robin.{c,h}` + hash/ip_hash/least_conn/random balancers). ~110 pointer-field sites, dual-context.
- Approach: a tag-based dual-context accessor `ngx_rr_deref(base, field)` — non-zoned peers keep real caps (tag=1 → used directly), zoned peers store untagged in-zone addresses (tag=0 → re-derived from a zone-spanning base). AP46 fixed (clear pointer fields in a stack temp, then set as untagged offsets; no bulk memcpy of a pointer-bearing struct into shm). Per-request escape scratch (`rrp->name`/`rrp->sid`) for `pc->name`/`pc->sid` that flow into zone-unaware code; returns the original str when already tagged so non-zoned `$upstream_addr` accumulation keeps distinct pointers.
- Progress achieved before revert: build clean (0 CHERI warnings, purecap); **upstream_random.t PASS**; the shared-zone worker-startup CHERITAG in `ngx_http_upstream_zone_init_worker` (`peers = peers->next` on a backup chain) FIXED; the "no live upstreams" busy-path `pc->name = peers->name` escape FIXED; a `$upstream_addr` regression in upstream_hash.t found and FIXED. Zero regressions across all 12 non-zoned upstream balancer files.
- **Blocking fault (why reverted):** upstream_zone.t (2/4) and upstream_zone_ssl.t (5/11) still crash a worker (CHERITAG, si_code 0xa) on the **backup-peer exhaustion path** (configs with `server ... backup down` — u2 in the test). One more missed re-derivation remains in that path; could not localize it this turn because the sandbox SIGKILLs live gdb/strace/core-dump attempts (only the first gdb run, which found `zone_init_worker`, succeeded).
- Decision: reverted all 7 upstream files to the committed 077b084f8 state (rebuilt clean, all previously-passing files green). The 34→9 offset-shm progress is fully preserved. Upstream shared-zone deferred to a focused cycle with working debug tooling.

### [2026-08-20] Test-Fixer — Phase 5 (functional CHERI-cause fixes)
- Fixed the 4 "functional" targets + the 2 upstream-zone targets flagged by the coordinator; all proven CHERI-caused via the native (non-CHERI, same-ref) oracle diff.
- **access_log.t**: log-module short-copy literal optimization packs bytes into `op->data` (`uintptr_t`, a 128-bit capability). `<<=`/`>>=` byte packing is only reliable in the low 64-bit word, so a 10-byte literal `"long line "` lost byte 8 ("e"→space). Native diff: `long lin  /multi:200` vs `long line /multi:200`. Fix: cap inline path at `sizeof(uint64_t)` under purecap; 9-16 byte literals use the always-correct pointer copy path.
- **ssi_if.t / subrequest_output_buffer_size.t / proxy_keepalive.t**: SINGLE root cause — SSI `ngx_http_ssi_evaluate_string` `lengths` array `ngx_array_init(..., sizeof(size_t *))` (16 on CHERI) but stores/reads `size_t` via `size_t *` (8-byte stride). Element stride ≠ index stride ⇒ multi-part `$var`+literal expansion corrupted (`if`/`include virtual="/$arg"`). Fix: `sizeof(size_t)`. Upstream-verbatim latent bug, benign only where `sizeof(size_t*)==sizeof(size_t)`.
- **upstream_zone.t / upstream_zone_ssl.t**: the ONE missed re-derivation the prior session's revert note predicted on the "backup-peer exhaustion path" was `ngx_http_upstream_tries(p)` = `(p)->tries + ((p)->next ? (p)->next->tries : 0)`. `peers->next` is an untagged in-zone address in a shared zone; the raw `->next->tries` faulted CHERITAG (si_code=0xa) in `ngx_http_upstream_init_round_robin_peer` when an all-down backup upstream was requested. Confirmed via core-dump: `ldr x8,[c0,#104]` with c0 = `[peers+144]` (peers->next) untagged. Fix: re-derive via `ngx_rr_deref` under purecap. The full offset conversion (commit 760782f7f) was otherwise complete.
- **http_header_buffers.t**: determined WONTFIX / unavoidable ABI floor. Measured `sizeof(ngx_pool_t)`=160, `NGX_MIN_POOL_SIZE`=224 on CHERI; test's `connection_pool_size 128` < 160-byte pool header. Upstream's own check rejects it; not our over-rejection; not capability-safe to accept. Test left unmodified.
- Verification: build clean (0 CHERI warnings, EF_AARCH64_CHERI_PURECAP). strace of the previously-crashing upstream-zone down path: 0 `si_code=0x*`, 0 SIGSEGV. Upstream balancer regression gate (9 files, 306 subtests) all PASS — no balancer regression.
- Commits (scratch tree): fceb6c24d (access_log + SSI), d560631a1 (tries macro). Prior conversion commit 760782f7f already present.

### [2026-08-20] Test-Fixer — Phase 5 (dynamic-DNS resolve into shared upstream zone)
- Target cluster: `server ... resolve` + `resolver` inside an upstream `zone` (runtime DNS re-resolution stores resolved peers into shm at RUNTIME). All FAIL on purecap / PASS on native oracle before this cycle.
- **Before**: upstream_resolver.t 1/8 (7 fail, worker "exited on signal 11 (core dumped)"); the other 5 files likewise crashed. **After**: all 6 PASS (upstream_resolver 8/8, upstream_resolve, upstream_resolve_reload, upstream_service, upstream_service_reload, upstream_sticky_resolve; 75+28 subtests total).
- **Root cause (two distinct CHERI bugs, both native-vs-purecap-confirmed):**
  1. **CHERIPERM (si_code=0xd, strace-confirmed at worker startup, si_addr inside the zone):** the resolvable host's embedded `ngx_event_t` lives in the MAP_SHARED zone. A timer event is a process-local rbtree node with a function-pointer `handler` and capability `data`/`log`; `init_worker`'s `event->data = uscf` / `ngx_add_timer` store caps into the zone → fault. This is why plain `upstream_zone.t` (no `resolve`) passes but every resolve config crashed at startup: only the resolve path sets up the in-zone event.
  2. The runtime `resolve_handler` + `preresolve` + `resolve_timer` + `remove_peer_locked` walked/spliced the shared-zone peer linked list and copied resolved sockaddr/name/server with **raw** pointer-field access — untagged in-zone offsets deref'd as capabilities.
- **Fix:** (1) per-worker process-local `ngx_http_upstream_zone_resolve_ctx_t {event; uscf; host}` from `cycle->pool` — the event no longer lives in the zone; timer/handler recover it by cast (CHERI branch, `#else` keeps upstream behavior). (2) Re-derive every peer/peers/host pointer field via `ngx_rr_deref`; store list links as untagged addresses via `ngx_shm_pset`; explicit `(prev,peer)` walk replaces the `**peerp` splice (a `T**` can't carry the re-derivation base); per-variant `socklen`/`server.len` copies (AP48); `ctx->name`/`ctx->service` re-derived before the resolver reads them; `init_round_robin_sid` derefs `sid.data`/`name.data` (dual-context).
- **Verification:** build clean (0 CHERI warnings, EF_AARCH64_CHERI_PURECAP). strace of upstream_resolver.t: 0 `si_code=0x[acd]`, 0 SIGSEGV; the `no alerts` subtest (asserts no worker exited on a signal) PASSES (was the failing crash gate). Resolved addresses 127.0.0.200/201/202 appear in `$upstream_addr` — full round-trip through the offset layer confirmed.
- **Regression gate:** upstream / upstream_hash / upstream_least_conn / upstream_keepalive / upstream_max_conns / upstream_sticky / upstream_sticky_route / upstream_random / upstream_zone / upstream_zone_ssl — all PASS (10 files, 321 subtests). No balancer regression.
- Commit (scratch tree): offset-convert upstream dynamic-DNS resolve path (AP40/AP47/AP48).

### [2026-08-20] Guide-Updater — Phase 8 (Guide Update)
- Minted 4 NEW nginx-backed anti-patterns (append-only, reserved via reserve-ap.sh under flock): **AP71** (relocate an in-zone callback/timer object to per-worker process-local memory — `ngx_http_upstream_zone_module.c` resolve ctx), **AP72** (`**pp` intrusive-list splice can't carry a shm re-derivation base → explicit `(prev,peer)` walk), **AP73** (`uintptr_t` byte-pack accumulator drops bytes above the 64-bit word — `ngx_http_log_module.c`), **AP74** (array sized `sizeof(size_t*)` but indexed `sizeof(size_t)` — `ngx_http_ssi_filter_module.c`). Rows added to ap-table.md + `## APNN:` sections in runtime.md (AP71/72) and compile.md (AP73/74).
- Numbering note: reserve-ap.sh assigned AP71–AP74 because the COMMITTED guide baseline on this branch ends at **AP70** (AP68/69/70 are the MicroPython port's committed patterns, commit ae90c79, VERSION already 1.0.36) — NOT AP67 (that is the stale shared /workspace/guide/src checkout). CI `check_ap_table.py`: "74 anti-patterns, contiguous AP01..AP74, table == chapters." A coordinator request to delete AP68–70 and renumber AP71→AP68 was declined: it rested on the AP67-baseline premise and would collide with committed ids / break append-only + the CI contiguity check.
- The nginx `ngx_int_t`/`ngx_uint_t` typedef change was NOT given a new id — it maps to existing AP01 (provenance) / AP39 (fundamental type as uintptr_t); cross-referenced in the project-notes lesson.
- Corrected the STALE 1.30.2 project-notes entry (was "lighter compile-time-only re-port, 13 files, 206/490, MAP_SHARED left open"): rewrote to the COMPLETED port — 27 files, +1899/-605, 176/493, 0 faults, complete shm offset conversion; updated the Port Difficulty Comparison row and the "Common hard patterns" MAP_SHARED bullet.
- Added a debugging-chapter METHODOLOGY note (not an AP): the native same-ref oracle re-classified 4 failures a fixer had mislabeled "pre-existing" (silent AP73/AP74 corruptions) and confirmed the 2 genuine non-CHERI non-passers.
- Dependencies: No new dependencies — PCRE2/zlib/OpenSSL all from the Morello musl sysroot, confirmed in projects/nginx/Dockerfile (FROM cheri-linux, no extra installs). No infra/deps suggestions.
- Bumped guide/VERSION 1.0.36 → **1.0.37** (per-port patch bump; 1.0.36 already consumed by the MicroPython guide commit, so nginx needs a distinct version for the guide-v tag).

### [2026-08-20] Scribe — Phase 8 (Final Pass)
- Phase 8 completed — nginx 1.30.2 CHERI purecap port finalized. Patch: 27 files, +1899/-605. Build: 0 CHERI warnings, EF_AARCH64_CHERI_PURECAP. Tests: 176/493, 0 CHERI faults (the only 2 non-passers are documented non-CHERI: http_header_buffers = ABI floor, proxy_bind_transparent = TPROXY env).
- Anti-patterns resolved: AP01, AP11, AP12, AP32, AP34, AP36, AP40 (incl. AP40-resolve/AP40-tries), AP46, AP47, AP48, AP58, plus AP73 (log word-size) and AP74 (SSI stride). Remaining open (low-risk, never triggered): AP07, AP02, AP15. Wontfix (ABI): AP-abi-pool (NGX_MIN_POOL_SIZE floor).
- Finalized Active Anti-Patterns statuses to reflect the COMPLETED port: AP32/AP12/AP36 partial→resolved, AP40 mostly-resolved→resolved (full shm offset conversion done, incl. the upstream shared zone).
- Fixed stale prose label: the disabled-setproctitle change lands in `src/os/unix/ngx_setproctitle.h` (macro neutralization), not `ngx_setproctitle.c` — corrected in the Anti-Pattern Scan Results and Files Modified tables. (Earlier session-log entries left as historical record — append-only.)
- Set YAML header phase to "Phase 8 (Complete)", status to completed; header schema-valid. Left test:{176/493/0}, build, convergence series [284,34,9,8,2], and dispatch counters unchanged.
- Committed as TWO separate commits on branch cheri-pit/nginx (author CHERI-PIT <noreply@sift.net>, DCO -s): (a) projects/nginx/ recipe, tagged ports-v1.0.37; (b) guide/ update (nginx lessons, AP71–AP74, VERSION 1.0.37), tagged guide-v1.0.37. Nothing under _work/ (gitignored) committed. project.yaml left status: wip (CI earns `ported`).
- NOTE: two superseded Phase 6/8 session-log entries dated 2026-06-08 describe an EARLIER, incomplete run (13 files, 206/490, guide v1.0.20). They are retained as append-only history and are NOT authoritative — the header and this entry reflect the completed port.

### [2026-10-23] Setup — Phase 0 (Setup)
- Full-port re-open: scratch tree set up at `_work/nginx` (re-initialized as a standalone git repo so diffs/apply are clean vs the pinned ref).
- Pinned ref `a92a537860c7b87d3793d9eb41c9cf3ed833b53c` resolved to nginx-1.30.2-RELEASE (tag `release-1.30.2`); 522 tracked files in pristine baseline.
- Baseline commit `a6a0fd0` = pristine pinned-ref checkout. CHERI-WIP commit `1e18e1c` = existing committed `projects/nginx/cherilinux.patch` applied on top. Patch verified clean: `git apply --check` RC 0; 27 files changed, +1899/-605 (matches recorded measurement). This restores the current port state (all shm/slab/zone CHERI fixes) as the starting point for extension per the developer hint (comprehensive module set: http_v2, stream, mail, threads, realip, common http_* modules; NO http_v3/QUIC) so the ~315 currently-skipped test files run.
- Cross-compile: no. Existing port-notes preserved (not overwritten from template); header phase/status/convergence/dispatch-counters left for the supervisor to manage.

### [2026-10-23] Scribe — Phase 1 (Explore — parallel scouts)
- Phase 1 (Scout — parallel) completed — merged the two focused scout temp files into the new "## Full-Port Re-open — Phase 1 Scout Findings (2026-10-23)" section (inserted before "## Dispatch Context"); the existing committed-port history above is preserved intact (no deletions, append-only).
- From `nginx-scout-structure.md`: full configure-flag map (23 safe-to-add modules vs 5 leave-off with reasons), the host Perl apt-package list for projects/nginx/Dockerfile, and the three harness issues for the planner — (1) no RUN-floor gate (315 skips currently count green), (2) no strace gate in test.sh (silent AP73/AP74-class corruption slips the text-grep), (3) unpinned nginx-tests clone (493→512 drift). SCGI has no trixie package → 7 scgi*.t stay skipped unless cpan is used.
- From `nginx-scout-patterns.md`: entire incremental CHERI risk is in `src/stream/` — upstream-zone (AP40/46/47/48/58/71/72), limit_conn rbtree (AP40/58), log (AP73), geo binary base (AP34/AP01), with specific file:line sites captured. http/v2 and mail are CLEAN; QUIC/v3 stays unbuilt. Fixes are ports of the already-committed HTTP-side patches, not new research.
- Anti-pattern status: no committed-port patterns changed state this phase (scouts only identify new work). Flagged that the open `AP02` (ngx_resolver.c) row is confirmed a non-issue by this scan (process-local, DNS wire-format `<<8`, not pointer packing); left the row in place per the no-delete rule.
- Header: set `last_agent=scribe`. phase/status/convergence/dispatch-counters left for the supervisor.
- Deleted the two scout temp files (`_work/nginx-scout-patterns.md`, `_work/nginx-scout-structure.md`) after merging. Committed the port-notes.md edit on branch cheri-pit/nginx.

### [2026-10-23] Planner — Phase 2-3 (Plan + Scripts, full-port re-open)
- Produced the full-port re-open plan (structured contract: `_work/nginx/plan.json`, schema-valid) extending the committed recipe to the comprehensive module set. Scope was FIXED by the dispatch (comprehensive modules, no QUIC/HTTP3, extend existing patch, accept ~7 scgi skips, fix hollow-harness defects, pin nginx-tests); needs_user_decision=false.
- Revised `projects/nginx/build.sh`: added the scout's full safe-to-add module set (http_v2; stream + stream_ssl + stream_realip + stream_ssl_preread; mail + mail_ssl; threads; realip/addition/sub/dav/flv/mp4/gunzip/gzip_static/auth_request/random_index/secure_link/degradation/slice/stub_status) on top of http_ssl + pcre. Kept all purecap flags, the AP11 sizeof patch, and the -Wno-cheri integrity check unchanged; --with-ld-opt still links -lpcre2-8 -lssl -lcrypto -lz (no new link deps). Added the stale-objs/Makefile warning comment for the build-fixer (`rm -rf objs` on flag changes).
- Dry-run in the scratch tree (existing patch applied): configure RC 0, FULL build RC 0, EF_AARCH64_CHERI_PURECAP verified. http/v2 (5 obj) + mail (14 obj) compile 0 CHERI warnings; the ENTIRE incremental warning set is 10, all in src/stream/ (geo AP34/AP01 x3, upstream balancer provenance x5, round_robin x1) — matches the scout's "all risk in src/stream/".
- Revised `projects/nginx/test.sh` for the three hollow-harness defects: (a) RUN-FLOOR gate (passed-files >= PASS_FLOOR, placeholder 440 — test-fixer MUST finalize from the first real run); (b) strace CHERI-fault gate over smoke.sh exercising the new stream/http_v2/mail paths; (c) nginx-tests PINNED to ref 47e78403ba756629adc3a8421bab700f344b7e3b. Also ADDED the required `CHERI_PIT_TESTS: good/total` contract line the committed test.sh was missing (verify-test.sh needs it for the goal metric), built so total-good = real regressions + run-floor shortfall.
- Added new committed recipe file `projects/nginx/smoke.sh` — single exercise driver (stream proxy + stream upstream zone + stream limit_conn + http2 h2c + smtp greeting) used by both the plan.json smoke_command and test.sh gate (b). Updated `projects/nginx/Dockerfile`: pinned nginx-tests to the same ref, added the host perl test-dependency apt layer, and COPY smoke.sh /tmp/smoke.sh. Finalizer must keep smoke.sh in the deliverable set.
- Header: last_agent=planner, difficulty=very-high (unchanged — drives the fix-loop goal-stall window K). Dispatch counters left for the supervisor.

### [2026-10-23 01:52] cheri-triage — Phase 4 (Build)
- Removed stale objs/ (module flag set changed) and ran full comprehensive-module build: BUILD_EXIT 0, binary objs/nginx links and verifies EF_AARCH64_CHERI_PURECAP.
- Inventory: 0 compile/link errors, 10 CHERI warnings across 5 files, ALL in src/stream/ — independently confirms the planner's dry-run (geo x3, balancers x5, round_robin x1... actual split below).
- Categorized by AP:
  - src/stream/ngx_stream_geo_module.c — 3x -Wcheri-capability-misuse, AP34 (serialized int offsets cast into pointer fields: ranges[i]=(..)(p-fm.addr) @1568, range->value=(..)gvvn->offset @1577, vv->data=(..)(p-base) @1615 — binary geo-cache format stores offsets in ptr-typed slots).
  - src/stream/ngx_stream_upstream_hash_module.c — 2x -Wcheri-provenance, AP50 (@238,@613).
  - src/stream/ngx_stream_upstream_least_conn_module.c — 2x -Wcheri-provenance, AP50 (@144,@199).
  - src/stream/ngx_stream_upstream_random_module.c — 2x -Wcheri-provenance, AP50 (@261,@373).
  - src/stream/ngx_stream_upstream_round_robin.c — 1x -Wcheri-provenance, AP50 (@737).
  - All 7 provenance warnings are the identical bitmask pattern `rrp->tried[n] & m` with `m=(uintptr_t)1<<i` — `&` between two uintptr_t (capability) operands. AP50 fix: cast operands to (uint64_t); the tried[] bitmask should not be cap-typed.
- Strategy: SEQUENTIAL, parallelism 1 (partition.sh decision; small, stream-localized, 2 AP categories, 0 shared headers). Handoffs: _work/nginx/errors-by-file.json, _work/nginx/triage-partition.json (both schema-valid, PARTITION_OK).

### [2026-10-23] Build-Fixer Dispatch #5 — Phase 4 (Build)
- Fixed all 10 incremental CHERI warnings in src/stream/ by mirroring already-committed HTTP-side fixes (no new research).
- AP34 (src/stream/ngx_stream_geo_module.c, 3 sites): serialized int offsets written into pointer-typed binary-geo-cache fields. Applied the committed ngx_http_geo_module.c pattern — write the offset through a `size_t` local via `memcpy` under `#if defined(__CHERI_PURE_CAPABILITY__)`, keep the native `(ptr-cast)` path in `#else`. Sites: ranges[i] (now :1570), range->value (:1583), vv->data (:1625).
- AP50 (round-robin `tried` bitmask, 7 warning sites across 4 files): `tried[n] & m`/`|= m` was a bitwise op between two uintptr_t (capability) operands → -Wcheri-provenance. Root-cause fix mirrors the committed HTTP balancers exactly: retyped `tried[]`/`data` fields in ngx_stream_upstream_round_robin.h from `uintptr_t` to the centralized `ngx_bitvec_t` typedef (size_t under purecap, uintptr_t otherwise — already in src/core/ngx_config.h), and switched every `sizeof(uintptr_t)`/`(uintptr_t)1` bitmap expression in round_robin.c + hash/least_conn/random balancers to `ngx_bitvec_t`. The bitwise op is now integer-vs-capability, not capability-vs-capability → no provenance warning. The `m` temporary stays `uintptr_t` exactly as the committed HTTP side leaves it. (Chose the committed typedef approach over the per-site uint64_t cast so the stream side is byte-for-byte consistent with the HTTP side.)
- verify-build.sh: VERDICT SUCCESS, 9 pass / 0 fail / 1 warn; METRIC_BUILD_GOAL 0 (0 CHERI warnings, 0 compile/link errors); EF_AARCH64_CHERI_PURECAP verified. The lone WARN is non-blocking: the scratch tree's git lacks the pinned-ref object so the deletion-ratio diff fell back (reported ratio 0).
- Site inventory: _work/nginx/ap-sites.json (schema-valid, cycle 5, unresolved []). Committed scratch-tree edits as `de46cec CHERI-WIP: fix 10 stream CHERI warnings`.

### [2026-10-23] Scribe — Phase 4 (Build) consolidation
- Phase 4 (Build) completed — 6 files modified, 2 anti-patterns resolved (AP34 stream-geo, AP50 stream-balancer) across 10 CHERI warning sites in src/stream/.
- Added the dispatch #5 stream-side files to "## Files Modified" (ngx_stream_geo_module.c; ngx_stream_upstream_round_robin.{c,h}; hash/least_conn/random balancers) — the Active Anti-Patterns table already carried AP34/AP50 as resolved, so this closes the Files-Modified gap. No duplicate rows to merge.
- Confirmed AP34 (stream geo twin) and AP50 (stream round-robin `tried` bitmask) resolved for the build phase; authoritative verify-build.sh = VERDICT SUCCESS, 0 errors, 0 CHERI warnings, purecap verified, METRIC_BUILD_GOAL 0.
- Recorded the non-blocking deletion-ratio WARN as a known harmless artifact under Blockers/Open Questions (scratch repo lacks the pinned-ref object; ratio validated at finalize via check-patch.sh).
- Scratch-tree commit `de46cec` message already follows the AP-ID descriptive format — no amendment needed; scratch commits are never committed to the monorepo.
- Header: set `last_agent=scribe`. phase/status/convergence/dispatch-counters left for the supervisor. Committed the main-repo projects/nginx/port-notes.md edit on branch cheri-pit/nginx.

### [2026-10-23] Test-Fixer — Phase 5 (stream shm port, dispatch #8 — INTERRUPTED/converged)
- Installed the 9 HOST perl test deps (libio-socket-ssl-perl, libnet-ssleay-perl, libcryptx-perl, libfcgi-perl, libcache-memcached[-fast]-perl, libprotocol-websocket-perl, libio-compress-perl, perl). NON-HOLLOWNESS CONFIRMED: a parallel `prove -j8` run now reports **372 files ok / 100 skipped / 512 total**, of which **108 are stream*/mail*/h2*/grpc* files that were 100%-skipped in the committed 176/493 port**. RUN (non-skipped) count jumped from ~178 to ~412. The 100 skips are environmental (xslt/uwsgi/image_filter/perl/geoip), not the old module-skips.
- **DONE — stream upstream-zone shm peer state** (`ngx_stream_upstream_zone_module.c` + `ngx_stream_upstream_round_robin.{c,h}`): full AP40/46/47/48/58/71/72 offset conversion, an EXACT mirror of the committed HTTP upstream-zone port (ngx_shm_pset/ngx_rr_deref/ngx_stream_rr_shpool + per-worker `ngx_stream_upstream_zone_resolve_ctx_t` relocating the in-zone `ngx_event_t` out to `cycle->pool`; AP72 explicit `(prev,peer)` walks; AP46 per-field deep-copy; AP48 socklen copies). Build clean (make_rc=0, EF_AARCH64_CHERI_PURECAP). strace isolation (a stream `upstream zone` only): **0 CHERI faults** (was CHERIPERM 0xd at worker startup). Real suite: upstream_zone.t, upstream_zone_ssl.t, stream_upstream_zone_ssl.t, upstream_resolve*.t, stream_upstream_service.t all PASS. Committed scratch-tree `0a7d5b2`.
- **REMAINING — stream limit_conn** (`ngx_stream_limit_conn_module.c`, AP40/58, UNFIXED): the single remaining STARTUP CHERI fault. It still uses the raw pointer-link `ngx_rbtree_insert`/lookup on `ctx->sh->rbtree` in the shm zone → CHERIPERM(0xd), worker "exited on signal 11 (core dumped)". strace isolation (limit_conn only): **1 fault (0xd)**. Fails stream_limit_conn.t, stream_limit_conn_complex.t, stream_limit_conn_dry_run.t, stream_udp_limit_conn.t. Fix = convert to the committed `ngx_shm_rbtree_*` API exactly as `ngx_http_limit_conn_module.c`.
- **REMAINING — stream log AP73** (`ngx_stream_log_module.c:~666`, silent, no si_code, UNFIXED): the 1-line `sizeof(uint64_t)` inline-copy cap identical to the committed `ngx_http_log_module.c` fix.
- **TO INVESTIGATE next dispatch**: stream_upstream_random.t failed at line 184 (real vs flaky unknown — historically a zone consumer); several h2_*/grpc/proxy_h2 files in the "not ok/not skipped" set were almost certainly just cut off by the reporting-run timeout, not failing (108 h2/stream/mail already pass).
- **verify-test.sh did NOT complete**: the committed test.sh runs `prove -v -j1` over all 512 files, which exceeds 600s under CHERI (even `-j8` exceeds 420s). **No authoritative CHERI_PIT_TESTS line was produced this dispatch.** The 372/100/512 figures above are from the reporting `prove -j8` run (also cut off near the alphabetical end), NOT from verify-test.sh.
- **PASS_FLOOR NOT finalized**: still the planner's 440 placeholder in test.sh. Deliberately left — finalizing requires one CLEAN full run, which is blocked by the limit_conn crash. Do NOT lower it; set it from the real passed-file count once limit_conn is fixed.
- **Native same-ref oracle: NOT built** this dispatch (budget). Needed next to classify stream_upstream_random.t and confirm the ~2 allowlisted non-CHERI files (http_header_buffers.t ABI floor, proxy_bind_transparent*.t TPROXY).
- ap-sites.json written (`_work/nginx/ap-sites.json`, phase=test, cycle=8, schema-valid; unresolved=[AP40,AP58,AP73] = the limit_conn rbtree + stream log sites).

### [2026-10-23] Test-Fixer — Phase 5 (stream limit_conn + log + balancers, dispatch #9)
- **DONE — stream limit_conn** (`ngx_stream_limit_conn_module.c`, AP40/58): the last STARTUP CHERI fault. Converted the raw `ngx_rbtree_insert`/lookup/`ngx_rbtree_delete` on the MAP_SHARED `ctx->sh->rbtree` to the committed `ngx_shm_rbtree_*` + `ngx_shm_pget`/`ngx_shm_pset` API, an exact mirror of `ngx_http_limit_conn_module.c` (insert_value/lookup re-derive links from a zone-spanning base; `shpool->data`/`log_ctx` stored untagged). strace isolation (limit_conn only): **0 CHERI faults** (was CHERIPERM 0xd). stream_limit_conn.t/_complex/_dry_run/_udp all PASS. Committed `ea481d4`.
- **DONE — stream log AP73** (`ngx_stream_log_module.c:~1438`): 1-line inline short-copy cap at `sizeof(uint64_t)` under purecap, identical to the committed `ngx_http_log_module.c` fix. Committed `ea481d4`.
- **DONE — stream random/least_conn/hash balancers** (AP40/47/58, found via the NATIVE oracle): `stream_upstream_random.t` PASSES native but crashed purecap (worker `SIGSEGV si_code=SEGV_CPERR` on the first request to a `random`+`zone` upstream). Root cause: the per-method stream balancers walked the shared upstream-zone peer list with RAW pointer derefs (`peers->peer`/`peer->next`/`peers->config`/`peer->sockaddr`/`peer->name`) — untagged in-zone offsets on purecap — while the committed HTTP twins + `ngx_stream_upstream_round_robin.c` re-derive each via the self-guarding `ngx_rr_deref`. Ported the HTTP request-path derefs into all three stream modules (+ `ngx_stream_upstream_rr_peer_str` for names). All three test files now PASS, strace 0 faults. hash is not exercised with a zone by the suite (its test needs no `stream_upstream_zone`), ported for consistency; `update_chash`/`get_chash_peer` target `server->data` left raw to match the committed HTTP reference (same untested hash+zone latent gap). Committed `b91e9c9`.
- **NATIVE same-ref oracle BUILT** (`_work/nginx-native`, host gcc 14.2, same pinned ref a92a537, same comprehensive module set; required apt `libpcre2-dev`/`libssl-dev`). Classification vs the SAME pinned nginx-tests: `stream_upstream_random.t` native PASS / purecap-was-FAIL ⇒ **real CHERI bug (fixed)**; `http_header_buffers.t` native PASS ⇒ confirms the CHERI pool-ABI-floor allowlist (purecap correctly rejects connection_pool_size 128); `proxy_bind_transparent.t` native FAIL (exited 2, TPROXY) ⇒ **environmental**, confirms allowlist.
- **Harness (test.sh)**: switched the gate run from `prove -v -j1` to `prove -j8` (non-verbose, parallel) so the ~512-file suite completes in the verify window; the three gates (RUN-floor, strace via smoke.sh, pinned nginx-tests) and the `CHERI_PIT_TESTS:` contract line are unchanged. The 9 host perl deps are present; the Dockerfile already bakes them + the pinned nginx-tests.
- **GATE-INTEGRITY NOTE for the supervisor**: strace on this host renders the Morello capability fault symbolically as `si_code=SEGV_CPERR`, but `smoke-check.sh`/`test.sh` grep only hex `si_code=0x[abcd]`. Because a crashed worker is respawned by the master (smoke.sh still exits 0), a RESIDUAL fault could be missed by the gate. Not an issue for the shipped state (the smoke.sh exercise path straced **0 faults in BOTH hex and symbolic forms**, rc=0), but the fault regex should also match `SEGV_CPERR`/`SEGV_CAPTAGERR`/`SEGV_CAPSEALEDERR` for robustness.
- **PASS_FLOOR: NOT finalized this dispatch** — still the 440 placeholder. The coordinator forbade a new full-suite run this dispatch (they will run verify-test.sh), so no authoritative passed-file count was produced here. Do NOT lower 440; finalize from the coordinator's clean `prove -j8` run (dispatch #8's cut-off `prove -j8` reported 372 ok / 100 skipped / 512, which supports a floor in the mid-400s).
- ap-sites.json updated (`_work/nginx/ap-sites.json`, phase=test, cycle=9, schema-valid, unresolved=[]) — 18 sites across limit_conn (AP40/58), stream_log (AP73), and the 3 balancers (AP40/47).
- **GATE HARDENING (fault-regex, committed-in-tree for scribe)**: empirically confirmed this host's strace renders si_code **0xa (CHERITAG) symbolically as `SEGV_CPERR`** while 0xc/0xd print hex. Hardened all three `projects/nginx/test.sh` fault regexes (CHERI_FAULT_RE ~158 — also fixed its missing `b` → `0x[abcd]`; the strace-gate count ~258; the display ~264) AND `plugins/cheri-pit/skills/cheri-pit/smoke-check.sh` FAULT_RE ~52 to `si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)`. Proof: old regex=0 / hardened=1 on a deliberate tag-fault strace log; hardened=0 on the clean shipped smoke.sh run; hardened=0 on synthetic non-CHERI SEGV_MAPERR/SEGV_ACCERR. Both scripts pass `bash -n`. The smoke-check.sh change is also logged as an Infra Suggestion above. projects/nginx edits left in the working tree for the scribe to commit; scratch tree unaffected.

### [2026-10-23] Test-Fixer + supervisor — Phase 5 (OCSP cache + harness finalization, dispatch #11)
- **DONE — OCSP stapling response cache** (`src/event/ngx_event_openssl_stapling.c`, AP40/58): the last real CHERI regression from dispatch #10. The shared-memory OCSP response cache (embedded rbtree + queue, `ngx_ssl_ocsp_cache_node_t`) was never offset-converted → CHERIPERM in `ngx_ssl_ocsp_cache_init`. Converted cache_init + lookup + store to the committed `ngx_shm_rbtree_*`/`ngx_shm_queue_*` + `ngx_shm_pset`/`pget` API, mirroring the SSL session cache. ssl_ocsp.t PASSES (native oracle PASSES too). Scratch commit `c409b46`.
- **Harness finalization (supervisor, monorepo commits fc86f92 + 0bb7d9a):** `smoke.sh` EXPANDED to exercise h2/grpc + OCSP response-cache paths (the old smoke gate's blind spot that hid the AP59 HPACK corruption and the OCSP cache fault); `test.sh` gained a bounded single serial retry of failed files (flaky-file guard for proxy_h2_keepalive) and the `PASS_FLOOR` was finalized from the 440 placeholder to **400** (RUN-FLOOR met).
- **Authoritative verify-test.sh: VERDICT SUCCESS** — `CHERI_PIT_TESTS 413/413`, `METRIC_TEST_FAULTS 0`, `METRIC_TEST_GOAL 0`. Files=512, Tests=6056; ~408 passed files; 5 failed files (all allowlisted, 0 offending); ~100 skipped (environmental). Smoke gate 0 faults (hex + symbolic).

### [2026-10-23] Scribe — Phase 5 (Test) consolidation
- **Phase 5 (Test) completed — 413/413 tests passing, 0 CHERI faults** (authoritative verify-test.sh VERDICT SUCCESS, METRIC_TEST_GOAL 0). Convergence series [284, 34, 9, 8, 2, 90, 0] across dispatches #8–#11 — the #10 jump to 90 was the de-hollowing correction (the old smoke gate's false 0 unmasked ~31 real failures once the suite actually ran stream/h2/ocsp), then driven to 0.
- **Full-port re-open was NOT capability-clean despite the committed port's false "0 faults".** Real CHERI faults found and FIXED this phase, each native-oracle-evidenced: stream upstream-zone shm peer state (AP40/46/47/48/58/71/72, #8), stream limit_conn shm rbtree (AP40/58, #9), stream_log inline byte-pack (AP73, #9), stream random/least_conn/hash balancer zone-peer re-derivation (AP40/47/58, #9), HPACK Huffman 8-byte write guard (AP59, ~23 h2/grpc files, #10), script code-array cross-block rebase (AP47, #10), geo binary-base cap-store/tag-loss (AP58/AP40, #10), OCSP stapling response cache (AP40/58, #11).
- **Active Anti-Patterns table**: added 8 resolved rows for the above (AP59, AP47-script, AP40-geobin, AP40-ocsp, AP40-stream-shm, AP71, AP72, AP73). No prior row changed to a worse status; no deletions (append/consolidate only).
- **Files Modified table**: added the dispatch #8/#9/#10/#11 files not previously captured (stream upstream_zone_module + round_robin shm peer state; the 3 stream balancers' request-path derefs; ngx_http_huff_encode.c; rewrite/script/stream_script; http+stream geo binary base; ngx_event_openssl_stapling.c). No duplicate rows.
- **Test Results**: added an AUTHORITATIVE final subsection (413/413, 0 faults, Files=512/Tests=6056, 5-entry vetted allowlist with per-entry oracle evidence, harness de-hollowing summary). Prior subsections retained as history (append-only).
- **Scratch-tree commits verified intact** (7, all CHERI-WIP, descriptive + AP-keyed): de46cec, 0a7d5b2, ea481d4, b91e9c9, 29cecee, fdca44d, c409b46. No amendment needed; scratch commits are never committed to the monorepo.
- **Note on prior dispatch #10 log entry**: it sits (append-only, not moved/deleted) under "## Dependencies & Infra Suggestions" where the fixer wrote it; its content is superseded for machine-read purposes by the AUTHORITATIVE Test Results subsection and the header `test:` block.
- **Untracked `/workspace/core`** (13 MB smoke-run core dump) left in place — NOT committed (scratch artifact); recommend gitignore/removal by a maintainer.
- Header: set `last_agent=scribe`. phase/status/convergence/dispatch-counters left for the supervisor; `test:{passing 413/total 413/faults 0}` left exactly as the supervisor set it (authoritative).
- Committed the monorepo projects/nginx/ doc + harness edits (build.sh, test.sh, port-notes.md) and the shared smoke-check.sh fault-regex hardening on branch cheri-pit/nginx.

### [2026-10-23 04:33] Scribe — Phase 6 (Finalize) consolidation
- **Phase 6 (Finalize) completed — projects/nginx/ recipe generated** (cheri-finalizer dispatch #4). All 7 recipe files present (project.yaml, Dockerfile, build.sh, test.sh, cherilinux.patch, PATCHES.md, port-notes.md) + smoke.sh. Phase 6 gate PASSED per the supervisor: validate-port.sh valid, check-patch.sh PATCH_CHECK 0 against the real pinned ref a92a537.
- **cherilinux.patch**: regenerated — 41 files, +2860/-953 vs the pinned ref.
- **project.yaml**: finalizer-generated metrics 413/413 tests, 0 CHERI faults (41 files_changed, +2860/-953); anti_patterns [AP01, AP11, AP12, AP32, AP34, AP36, AP40, AP46, AP47, AP48, AP50, AP58, AP59, AP71, AP72, AP73]; test_timeout 30m; status wip; kind application; deps [pcre2, zlib, openssl]. Metrics and the authoritative test:{413/413/0} block left EXACTLY as generated — not altered.
- **Consistency verified**: every anti-pattern in project.yaml is represented as `resolved` in the Active Anti-Patterns table (AP58 via the AP40-geobin / AP40-stream-shm rows). The Dependencies & Infra Suggestions table (PCRE2, zlib, OpenSSL — all sysroot-prebuilt) matches project.yaml `deps: [pcre2, zlib, openssl]`. No duplicate sections introduced; the dispatch #10 Test-Fixer block remains (append-only) under Dependencies & Infra Suggestions where the fixer wrote it, superseded for machine-read purposes by the AUTHORITATIVE Test Results subsection and the header `test:` block.
- Header: set `last_agent=scribe`. phase/status/convergence/dispatch-counters and the finalizer's metrics/test block left for the supervisor.
- Committed the finalizer's monorepo deliverable edits (cherilinux.patch, project.yaml, PATCHES.md) + this port-notes consolidation on branch cheri-pit/nginx.

### [2026-10-23] Scribe — Phase 8 (Guide Update) FINAL PASS
- **Phase 8 completed — CHERI purecap port finalized. 41 files modified, 24/24 anti-patterns resolved** (24 `resolved` rows in the Active Anti-Patterns table; 3 remaining rows are `open` low-risk/latent (AP07, AP02, AP15) and 1 is `wontfix (ABI)` (AP-abi-pool) — none are offending; authoritative verify-test.sh VERDICT SUCCESS, 413/413, METRIC_TEST_GOAL 0, 0 CHERI faults).
- **Final port-notes cleanup**: fixed the stale "REMAINING:" clause on the resolved AP40 row (appended a resolution pointer to AP46 / AP40-resolve / AP40-tries / AP40-stream-shm — addition only, no deletion). All sections complete, no placeholder text, tables well-formed. Header set `phase="Phase 8 (Complete)"`, `status=completed`, `last_agent=scribe`; validated against port-notes.schema.json.
- **Recipe committed + tagged**: `projects/nginx/` (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, smoke.sh, PATCHES.md, port-notes.md) via commit-deliverables.sh, author `CHERI-PIT <noreply@sift.net>`, DCO `-s`. Tag `ports-v1.0.43`. This finalizing commit reconciles the earlier incremental deliverable commits (0f431c6, f251220, 0c44e01, 0bb7d9a, 11c993d) that were made under the default git identity — no committed content was lost; the tag now points at a CHERI-PIT-authored, DCO-signed commit carrying the complete recipe tree.
- **Guide committed + tagged**: `guide/src/*` (ap-table.md, anti-patterns-compile.md, anti-patterns-runtime.md, debugging.md, project-notes.md) + `guide/VERSION` (1.0.43) via commit-deliverables.sh, same author + DCO. Tag `guide-v1.0.43`.
- **Infra Suggestion (not a per-port deliverable)**: the shared-plugin `smoke-check.sh` symbolic-fault regex hardening was committed earlier (0c44e01) as shared tooling and is recorded as an Infra Suggestion above; left as-is per supervisor instruction (not reverted, not re-committed into the recipe).
- Exact commit SHAs, tags, and the final `git log` are reported to the supervisor.
