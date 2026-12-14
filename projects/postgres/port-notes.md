---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: "f5cc81719e6da4cbdb1f797c48b693e91018153a"
version: "REL_18_4"
upstream_repo: "https://github.com/postgres/postgres.git"
difficulty: "high"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 0
test_fixer_dispatches: 23
finalizer_dispatches: 3
convergence: { build: { series: [0] }, test: { series: [25, 25, 1, 0, 103, 2, 1, 3, 0, 73, 11, 9, 2, 2] } }
build: { errors: 0, cheri_warnings: 0, binaries_verified: 25, purecap_verified: true }
# test: STAGE convention (== project.yaml metrics, which the finalizer copies from here):
#   4 multiuser server + 231 pg_regress (229 pass + 2 documented XFAIL) + 10 client smoke = 243/245.
#   pg_regress-only headline is 229 ok / 2 notok / 231. faults: 0 across every stage.
test: { passing: 243, total: 245, faults: 0 }
---
<!--
  ============================================================================
  CURRENT STATE (2026-07-30) — read this block first; everything below it is
  retained history, some of it explicitly SUPERSEDED.
  ============================================================================
  SCOPE (user decision 2026-07-30): a FULL WORKING postgres port — the FULL upstream
  pg_regress suite (231 tests, parallel_schedule) against a real multiuser postmaster with
  ZERO CHERI faults. This SUPERSEDES both the boot milestone (2026-07-21) and the multiuser
  milestone (2026-07-29); those are now the floor, not the goal.

  RESULT: 229 ok / 2 notok / 231 tests, ZERO CHERI faults. Goal metric 73 -> 11 -> 9 -> 2 -> 2.
  As GATED STAGES (the header `test:` object and project.yaml `metrics`, one convention, so the two
  can never disagree): 243/245 = 4 multiuser server + 231 pg_regress (229 pass + 2 documented XFAIL)
  + 10 client smoke, 0 CHERI faults in every stage. The pg_regress headline is 229/231.
  Measured from `regress-artifacts/final1/` after a full `make distclean` + reconfigure +
  rebuild + `make install` + FRESH initdb. Phase 5 CLOSED at its practical ceiling by explicit
  user decision; the 2 residual failures ship as documented Known Limitations (type_sanity,
  vacuum — see the 2026-07-30 14:30 supervisor log entry).

  SCRATCH TREE: /workspace/_work/postgres-server @ branch `multiuser-push`, HEAD fb6e522a59f,
  tracked tree CLEAN. NO open runtime frontier — the CHERI fault tail is EXHAUSTED for the full
  suite (0 faults across all 231 tests).

  NON-CHERI REFERENCE BUILD (the ground truth for page counts / plan shapes / incidental row
  orders): /tmp/pg-ref + /tmp/pgref-install, same pinned ref, native gcc, MAXIMUM_ALIGNOF=8 —
  `regress-artifacts/ref1/` = 231 ok / 0 notok. Rebuild recipe in FINAL-TAIL-NOTES.md §6.

  ============================================================================
  TEST FRONTIER LEDGER (schema keeps convergence.test.series numeric-only; the named-frame
  frontier lives here). Append-only; nothing removed.
  ============================================================================

  --- PHASE A: boot milestone, 7 frontiers (2026-07-21) — ALL DONE, SUPERSEDED as a target ---
    1. InitProcGlobal/proc->sem                     DONE
    2. ProcArrayShmemInit                           DONE
    3. BackendStatusShmemInit                       DONE
    4. SharedInvalShmemInit/sinvaladt.c:264 SISeg.pgprocnos   DONE e4e408fef78
    5. autovacuum / twophase / pgstat / syncscan    DONE df53e822315
    6. AioShmemInit/aio_init.c:185 dclist_init(&bs->idle_ios) -> dlist_init ilist.h:316
       self-referential capability into shmem-resident PgAioBackend   DONE (clean-tree: passes)
    7. postgres --single: pgaio_io_acquire_nb / aio.c:252:28
       `pgaio_my_backend->handed_out_io = ioh;` stores a PgAioHandle* CAPABILITY into the
       shmem-resident PgAioBackend (pgaio_backend_state[MyProcNumber]). CHERIPERM 0xd.
       DONE — commits a2fe8de904b (AIO runtime handle-handout offset-from-base),
       c65dbf92b76 (AIO iovec/handle process-local re-derivation), 1528d52e18e (AP39 accept
       8-byte by-value types when Datum is 16-byte capability). This was the LAST frontier
       OF PHASE A.

  MILESTONE REACHED [SUPERSEDED as a target — retained as provenance] (2026-07-21, HEAD
  1528d52e18e): initdb COMPLETES (exit 0, "Success") with
  0 CHERI faults, AND `postgres --single template1` boots + runs `SELECT 1` -> "1" (typeid=23)
  + clean shutdown checkpoint, 0 CHERI faults. Both boot-milestone targets PASS. Test frontier
  is EXHAUSTED for this scope. test.series 25 -> 25 -> 1 -> 0.

  --- PHASE B: multiuser milestone, 8 frontiers (2026-07-29) — ALL DONE, SUPERSEDED as a target ---
    B1. ps_status.c PS_USE_CLOBBER_ARGV argv-clobber          DONE 53ec6f27286 (0xc; -> AP65)
    B2. method_worker.c AIO worker slot latch                 DONE 7f766626c9a (AP40, 0xd)
    B3. aio.h default io_method=sync on purecap               DONE 9cd9a92baa9 (AP58/AP60, 0xa)
    B4. expandeddatum.c DatumGetEOHP re-derive                DONE 958a8c04aae (AP49, 0xa)
    B5. typcache.c SharedRecordTableKey DSA copy              DONE 9bd8960c985 (AP40/AP46, 0xd)
    B6. parallel.c leader PGPROC + SSI handle                 DONE 2741e0d5efb (AP40, 0xd)
    B7. shm_mq.c mq_sender/mq_receiver as sh_ptr              DONE b8764aa994d (AP40, 0xd)
    B8. heaptoast.c TOAST slice-dest pointer arith            DONE 09d846b4ceb (AP22/AP41, 0xa)
  MULTIUSER MILESTONE REACHED [SUPERSEDED as a target] (2026-07-29, HEAD 64e0e3b2b1d): real
  postmaster "ready to accept connections", two concurrent psql sessions correct, parallel query
  works, 19-test core-datatype pg_regress subset all pass, clean stop — 0 CHERI faults
  throughout. Committed as ports-v1.0.32 / guide-v1.0.32. test.series ... 103 -> 2 -> 1 -> 3 -> 0.

  --- PHASE C: FULL pg_regress, 231 tests (2026-07-30) — CURRENT SCOPE, CLOSED at 229/231 ---
  Attacked by FAULT CLASS and ROOT CAUSE, not test-by-test. Baseline 160 ok / 71 notok / 2 faults
  (goal metric 73) from `regress-artifacts/unmask1/`, measured with a per-test UNMASK harness
  (each test in its own `pg_regress --use-existing` invocation) because the parallel schedule's
  raw 64/167 was a crash-cascade artifact — one faulting backend resets the cluster and fails
  every concurrent/subsequent test.
    C1. create_function_sql + indirect_toast: indirect TOAST pointer capability memcpy'd to an
        UNALIGNED VARDATA_EXTERNAL(p)==p+2, losing its tag at store time
                                                              DONE 395e246d4f9 (AP12/AP16, 0xa)
    C2. int2vector/oidvector values[] at offsetof 24 while every generic array consumer reads at
        ARR_OVERHEAD_NONULLS(1)==MAXALIGN(24)==32 -> fetch_att out of bounds
                                                              DONE 7383bafb285 (AP59, 0xc)
    C3. SortSupport abbreviated keys sized by SIZEOF_DATUM (16) instead of their 64-bit payload;
        4 sites + a 10-byte OOB READ of a 6-byte macaddr; `1 << (SIZEOF_DATUM*8-1)` = a 127-bit
        shift -> 0, so the IPv6 family bit never set     DONE 727736a7f54 + ab854a5816d (AP50)
    C4. `internal`/`pg_ddl_command` are typlen=16 typbyval=true -> "unsupported byval length: 16";
        new TYPALIGN_CAP 'p' + whole-capability case in fetch_att/store_att_byval
                                                              DONE c75afb7c2ed (AP04/AP39)
    C5. LogicalRepWorker.proc = MyProc stored into shmem — a newly-EXPOSED frontier reached only
        once C1/C4 landed and `subscription` got as far as launching a worker. THE LAST CHERI
        FAULT OF THE WHOLE PORT                               DONE 4332b33b091 (AP40, 0xd)
    C6. MAXIMUM_ALIGNOF was being forced to 16 by INFLATING ALIGNOF_DOUBLE to 16. ALIGNOF_DOUBLE
        is what DOUBLEALIGN() — hence every TYPALIGN_DOUBLE tuple attribute — uses, so catalog
        tuple layout desynchronised from the C structs GETSTRUCT() casts to. Silent WRONG ANSWER,
        no fault. THE DOMINANT ROOT CAUSE (of 62 flipped tests)
                                                              DONE 29922b6b620 (AP59)
    C7. MAXALIGN conflates allocator alignment (16, must hold a capability) with tuple/page
        LAYOUT alignment (8, never holds one). New TUPLE_ALIGNOF/TUPALIGN() split them. No fault
        of ANY kind — only 8 bytes on every heap/index tuple, hence shifted page counts, shifted
        planner cost crossovers and shrunken size limits. 7 more tests
                                              DONE 81027caeb90 + f7e74506878 (AP59; -> new AP)
    C8. Coherence boundary: BTMaxItemSize/BTMaxItemSizeNoHeapTid RESTORED to MAXALIGN — page
        ITEM placement is still 16-aligned, and TUPALIGNing the accept-threshold produced an
        accepted 2704-byte leaf whose mandatory pivot high key (2720) then cannot be built
                                                              DONE fb6e522a59f (AP59 boundary)
  PHASE C CLOSED (2026-07-30, HEAD fb6e522a59f): 229 ok / 2 notok / 231, ZERO CHERI faults, from
  a full distclean rebuild + fresh initdb (`regress-artifacts/final1/`). Goal metric
  73 -> 11 -> 9 -> 2 -> 2. Final-cluster page counts MATCH the non-CHERI reference EXACTLY
  (tenk1 345, tenk1_thous_tenthous 30, pg_cast 2, tenk1_hundred 11) — the tuple-layout root cause
  is addressed, not masked. Residual 2 = type_sanity + vacuum, Known Limitations by user decision.
  The CHERI-fault frontier is EXHAUSTED: there is NO open runtime frontier at any scope.

  CLEAN-TREE MEASUREMENT (2026-07-21, HEAD 60b79b7200f, full `make clean` rebuild + reinstall):
  VERDICT = the earlier "stuck spinlock" PANIC and the 0x8a0-vs-0x8a8 pgstat offset mismatch were
  BUILD ARTIFACTS of repeated cross-TU debug instrumentation — GONE on the clean tree. No SIGABRT,
  no "stuck spinlock", no PANIC anywhere in initdb output. It was NOT a real layout bug.

  MASSIVE FRONTIER ADVANCE vs prior (faults 25 -> 1):
    - ALL of CreateSharedMemoryAndSemaphores now completes: `ad_ShmemInit_done` REACHED (was NOT
      reached before — AioShmemInit dclist heads now pass).
    - `postgres --boot` (BKI bootstrap) COMPLETED successfully.
    - Fault now in the `postgres --single ... template1` backend (stage-2 milestone stage!) while
      loading catalogs (opened global/1260 = pg_authid), in the AIO handle-handout path.
  Raw fault count dropped 25 -> 1 because the prior 25 was retry-count of ONE bootstrap backend
  looping on the AioShmemInit dclist fault; that whole class is fixed, leaving a SINGLE new
  downstream 0xd site (all si_code=0xd; no 0xa/0xc). SP=0x…c67b0f00, PC ELF vaddr 0x7dc048.

  ============================================================================
  SUPERSEDED HISTORY (retained per the port-notes contract — never delete). The scope, isolation
  paths and goal metric below describe the 2026-07-21 BOOT-MILESTONE effort and are NO LONGER
  the state of this port. Current state is the CURRENT STATE block at the top of this comment.
  ============================================================================

  [SUPERSEDED] SERVER-EFFORT STATE BUS (was: separate from the then-committed CLIENT-ONLY
  `projects/postgres/` deliverable — that client-only port was itself superseded on 2026-07-24
  and `projects/postgres-server/` was renamed to `projects/postgres/`).

  [SUPERSEDED SCOPE] (user decision 2026-07-21): "Push to a boot milestone" — resume the preserved full-server
  branch and drive the AP40 offset-from-base rework past the initdb/InitProcGlobal frontier toward
  a concrete, demonstrable target: `initdb` completes AND `postgres --single` boots a backend.
  NOT open-ended full-multiuser + pg_regress (accepted as implausible in-session). Escalate to the
  user on a genuine goal-stall.

  ISOLATION: worktree /workspace-pg-server (branch cheri-pit/postgres-server); scratch tree
  _work/postgres-server @ backend-ap40-wip (ebbb7211c01) — the 56-file AP40 conversion, last
  clean-building 0 err / 0 CHERI-warn / verified purecap ELF.

  AP58 CEILING RE-CONFIRMED (2026-07-21, projects/postgres/AP58-REPROBE.md): SysV shmat,
  file-backed MAP_SHARED (regular + tmpfs), PROT_CAP_INVOKE/PROT_MAX, tagged-addr prctl, and
  capability laundering ALL fail to grant STORE_CAP on cross-process-shareable memory. No header
  flag, no shm object. => offset-from-base per-field conversion is the ONLY mechanism. VERDICT:
  CEILING-CONFIRMED.

  Goal metric (test): CHERI-fault count in `initdb` under strace (`grep -c si_code=0x[acd]`).
  Baseline from prior session = 25 (all si_code=0xd CHERIPERM), frontier at InitProcGlobal
  `proc->sem = PGSemaphoreCreate()` (PGSemaphore capability stored into a shmem PGPROC). Prior
  measured finding: blockers are SCATTERED individual pointer fields (~one per shmem struct) — an
  unbounded tail; whole-subsystem conversion held the metric flat at ~25 across 11 cycles. This
  effort attacks the SCATTERED per-field tail one frontier at a time.
-->

# postgres CHERI Linux Port — Working Notes (FULL pg_regress scope)

## Project Info
- **Deliverable**: `projects/postgres/` (the `postgres-server` effort was renamed into this
  directory on 2026-07-24 and supersedes the former client-only port).
- **Upstream repo**: https://github.com/postgres/postgres.git
- **Pinned ref**: f5cc81719e6da4cbdb1f797c48b693e91018153a (REL_18_4)
- **Scratch tree**: /workspace/_work/postgres-server @ branch `multiuser-push`, HEAD **fb6e522a59f**
  (tracked tree CLEAN; 21 commits past the pinned ref)
- **Monorepo branch**: `cheri-pit/postgres`
- **Scope**: FULL working postgres port — the FULL upstream pg_regress suite (231 tests,
  parallel_schedule) against a real multiuser postmaster, with ZERO CHERI faults.
  **Achieved: 229 ok / 2 notok / 231, 0 CHERI faults.** This scope SUPERSEDES the 2026-07-21 boot
  milestone (initdb + `postgres --single`) and the 2026-07-29 multiuser milestone (33 stages,
  19-test core-datatype subset); both are now the floor, not the goal.
- **Non-CHERI reference build** (ground truth for page counts / plan shapes / row orders):
  /tmp/pg-ref + /tmp/pgref-install, same pinned ref, native gcc, MAXIMUM_ALIGNOF=8 →
  231 ok / 0 notok (`regress-artifacts/ref1/`). Rebuild recipe in FINAL-TAIL-NOTES.md §6.

## Build Recipe (CURRENT — matches the committed `projects/postgres/build.sh`)
```
./configure --host=aarch64-linux-musl \
  --without-icu --without-readline --without-zlib \
  --without-perl --without-python --without-tcl --without-llvm \
  --disable-rpath --enable-debug --prefix=/opt/pg \
  ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8 \
  ac_cv_alignof_double=8 ac_cv_alignof_long=8 ac_cv_alignof_int64_t=8 \
  ac_cv_header_execinfo_h=no
```
Then: `make -j && make install` with the mandatory Morello purecap CC/CFLAGS/LDFLAGS (see
plugins/cheri-pit/rules/cheri-toolchain.md).

**`ac_cv_alignof_double` is 8, NOT 16 — do not "re-force MAXALIGN" with it.** `ALIGNOF_DOUBLE` is
what `DOUBLEALIGN()`, hence every `TYPALIGN_DOUBLE` tuple attribute, uses. Inflating it to 16
desynchronises catalog tuple layout from the C structs `GETSTRUCT()` casts to — a SILENT
wrong-answer bug that was the single dominant root cause of ~55 of the 71 baseline test failures
(see dispatch B's RC1 and dispatch A's fix 1). Instead:
- `MAXIMUM_ALIGNOF` = 16 is derived from `sizeof(void *)` in `configure.ac` (**29922b6b620**) —
  allocator / C-struct / shmem alignment, which genuinely must hold a 16-byte capability.
- Tuple and page **LAYOUT** alignment is a separate axis: `TUPLE_ALIGNOF` / `TUPALIGN()` in `c.h`
  (**81027caeb90**, **f7e74506878**), = 8 on purecap, textually `MAXALIGN` everywhere else.
- `BTMaxItemSize` / `BTMaxItemSizeNoHeapTid` deliberately stay on `MAXALIGN` (**fb6e522a59f**) —
  page *item* placement is still 16-aligned, so an accept-threshold on `TUPALIGN` would admit a
  leaf tuple whose mandatory pivot high key cannot then be built.

On-disk format is purecap-native and NOT compatible with a non-CHERI data directory; a cluster must
be `initdb`'d fresh. (Historical note: the boot/multiuser milestones ran with
`ac_cv_alignof_double=16`; the historical analysis entries in the session log below quote that value
as the FINDING under investigation and are accurate as history.)

## Runtime frontier
**NONE — the CHERI-fault frontier is EXHAUSTED at full-suite scope.** All 231 pg_regress tests run
with zero capability violations of any class (no 0xa CHERITAG, no 0xc CHERIBNDERR, no 0xd
CHERIPERM). The last CHERI fault of the entire port was `LogicalRepWorker.proc = MyProc`
(0xd CHERIPERM at `logicalrep_worker_attach`, launcher.c:743), closed by **4332b33b091** (AP40).
See the PHASE A/B/C frontier ledger in the header comment for all 23 closed frontiers.

The 2 residual test failures are **non-fault, non-correctness** Known Limitations accepted by
explicit user decision (2026-07-30):
1. `type_sanity` — the test SQL hardcodes `typbyval => typlen IN (1,2,4,8)`; on purecap a
   pointer-sized by-value type (`internal`, `pg_ddl_command`) has `typlen` 16 and `TYPALIGN_CAP`.
   Passing needs either editing the test (prohibited) or declaring a `typlen` narrower than the
   value's real width, which would make `store_att_byval` silently drop a capability tag.
2. `vacuum` — needs 8-byte **page item** alignment (largest indexable btree value 2688 vs 2704).
   Raising `BTMaxItemSize` was TRIED and produced an incoherent state (accepted INSERT, unbuildable
   pivot / failing REINDEX), so it was deliberately restored (**fb6e522a59f**). The remaining lever
   is ~90 sites across bufpage + 6 access methods with ~65 adjacent sites that must NOT move.

## Anti-Pattern Resolution Status
Consolidated across all three phases. Every anti-pattern this port exercised is **resolved** —
no active/unresolved anti-pattern remains. Ids are guide ids (`guide/src/ap-table.md`). **Phase 8
is complete: there are no longer any pending candidates.** The MAXALIGN split was assigned **AP66**;
the two tooling lessons (core-PC symbolization, per-test pg_regress harness) landed in
`guide/src/debugging.md` and correctly carry **no APNN** — they are diagnosis pitfalls, not source
anti-patterns, so an APNN row would misfile them.

| AP | Where it bit | Status | Closing commit(s) |
|----|--------------|--------|-------------------|
| AP02 | pointer round-trips through integer types across the backend | resolved | boot-milestone patch |
| AP04 | pointer-sized value in an 8-byte field; `internal`/`pg_ddl_command` as 16-byte by-value Datum | resolved | c75afb7c2ed |
| AP12 | indirect TOAST pointer capability stored at an unaligned address, tag cleared at store time | resolved | 395e246d4f9 |
| AP16 | same site — capability had to be re-derived from an aligned backend-local registry | resolved | 395e246d4f9 |
| AP22 | TOAST slice-dest pointer arithmetic overshooting result bounds (0xa) | resolved | 09d846b4ceb |
| AP39 | accept 8-byte by-value scalar types where `Datum` is a 16-byte capability; `TYPALIGN_CAP` | resolved | 1528d52e18e, c75afb7c2ed |
| AP40 | THE dominant pattern — capability fields in shmem/DSM → offset-from-base re-derivation, across shmem init, AIO, parallel DSM, shm_mq, logical replication | resolved | ~76 files across the boot milestone; 7f766626c9a, 9bd8960c985, 2741e0d5efb, b8764aa994d, **4332b33b091** (last CHERI fault of the port) |
| AP41 | pointer-arith overshoot paired with AP22 | resolved | 09d846b4ceb |
| AP42 | (boot milestone) | resolved | boot-milestone patch |
| AP46 | capability copied into a DSA/dshash key (`SharedRecordTableKey`) | resolved | 9bd8960c985 |
| AP49 | `DatumGetEOHP` re-derive from the tagged datum | resolved | 958a8c04aae |
| AP50 | SortSupport abbreviated keys sized by `SIZEOF_DATUM` (16) not their 64-bit payload — 4 sites, a 10-byte OOB read in mac.c, and a 127-bit shift that zeroed the IPv6 family bit | resolved | 727736a7f54, ab854a5816d |
| AP58 | no shared-memory backing grants STORE_CAP — CEILING-CONFIRMED, worked around by AP40 mechanism throughout | resolved (by design) | AP58-REPROBE.md + offset-from-base substrate |
| AP59 | `sizeof(void*)==8` layout/padding assumptions: BUFFERDESC padding, `int2vector`/`oidvector` element offset, `MAXIMUM_ALIGNOF` via inflated `ALIGNOF_DOUBLE`, tuple/page layout alignment | resolved | 29922b6b620, 7383bafb285, 81027caeb90, f7e74506878, fb6e522a59f |
| AP60 | runtime AIO handle/iovec capability handed into shmem-resident per-backend state | resolved | a2fe8de904b, c65dbf92b76 |
| AP65 | flat argv/environ clobber for the process title (`ps_status`, 0xc) | resolved | 53ec6f27286 |
| **AP66** | "MAXALIGN serves two unrelated jobs, and CHERI splits them" — allocator alignment (16) vs tuple/page LAYOUT alignment (8) | resolved; **assigned AP66 in Phase 8** (`guide/src/anti-patterns-compile.md`) | 81027caeb90, f7e74506878, fb6e522a59f |
| n/a | core-PC symbolization: `vaddr = PC - load_bias`, not a file offset | recorded in Phase 8 as a **tooling lesson in `guide/src/debugging.md`** (no APNN — not a source anti-pattern) | corepc.py fixed in scratch tree |
| n/a | per-test pg_regress harness (one `--use-existing` invocation per test prevents a 96-test crash-cascade artifact) | recorded in Phase 8 as a **tooling lesson in `guide/src/debugging.md`** (no APNN) | `unmask-regress-run.sh` (scratch harness) |

## Session Log
### [2026-07-21] supervisor — Phase 5 (resume)
- User re-scoped from completed client-only port to a SERVER boot-milestone push.
- AP58 ceiling re-confirmed via standalone probes (AP58-REPROBE.md); no cheap path exists.
- Set up isolated worktree + scratch tree from backend-ap40-wip; seeded this state bus.
- Next: dispatch cheri-test-fixer to clean-build, re-measure the initdb frontier, and fix
  `proc->sem` offset-from-base.

### [2026-07-21] test-fixer — Phase 5 (MEASUREMENT-ONLY re-measure)
- Did NOT build (binary already installed at /opt/pg, verified EF_AARCH64_CHERI_PURECAP).
- Created unprivileged `pgtest` user; chowned /opt/pg and /tmp/pgdata_srv. PG refuses to run as root.
- Ran `strace -f -o initdb.trace /opt/pg/bin/initdb -D /tmp/pgdata_srv` as pgtest
  (needed `LD_LIBRARY_PATH=/opt/pg/lib` so initdb finds libpq.so.5).
- OUTCOME: initdb FAULTED (exit 1; bootstrap backend `postgres --boot` SIGSEGV / core dumped).
- Fault count: **25**, all `si_code=0xd` (CHERIPERM). 25 distinct child PIDs = 25 bootstrap
  retries, each faulting once at the SAME frame.
- Checkpoint trace advanced PAST prior baseline: h_InitProcGlobal, h6_ProcArrayShmemInit,
  h7_BackendStatusShmemInit, h8/h9, i_after_procs, j_SharedInvalShmemInit all reached; fault
  occurs at/after j_SharedInvalShmemInit.
- NEW FRONTIER FRAME (core PC 0x…a43c70 -> ELF vaddr 0x803c70, llvm-symbolizer on /opt/pg/bin/postgres):
  **`SharedInvalShmemInit` at src/backend/storage/ipc/sinvaladt.c:264:28**
  `shmInvalBuffer->pgprocnos = (int *) &shmInvalBuffer->procState[i];`
  — same AP40 pattern: a pointer field (`SISeg.pgprocnos`) stored into StoreCap-less shmem.
  DISTINCT NEW SITE vs baseline `proc->sem`.
- Metric MOVED (frontier): baseline 25 @ InitProcGlobal proc->sem -> now 25 @ SharedInvalShmemInit
  (+3 shmem-init frames). Raw fault count unchanged (25) because it is retry-count of one backend,
  not an additive tail — the additional shmem structs are now correctly StoreCap-safe.
- Committed uncommitted AP40 work atomically: scratch-tree SHA **2cdf424d77d**
  (`CHERI-WIP: AP40 proc->sem + backend_status offset-from-base (initdb frontier advance)`),
  11 files: clog.c, posix_sema.c, sysv_sema.c, ipci.c, procarray.c, lwlock.c, proc.c,
  backend_status.c, pg_sema.h, proc.h, backend_status.h.
- test.faults left at measured 25; see convergence_note in header re: frontier-vs-rawcount.

### [2026-07-21] test-fixer — Phase 5 (MEASUREMENT-ONLY: reinstall + re-measure)
- Incremental `make -j` = clean no-op (MAKE_EXIT 0, 0 cheri warnings). `make install` to /opt/pg
  (INSTALL_EXIT 0). Verified BOTH /opt/pg/bin/postgres AND /opt/pg/bin/initdb =
  EF_AARCH64_CHERI_PURECAP; fresh mtimes (1784643901/902). /opt/pg is now current with scratch
  HEAD df53e822315 (3 commits past the previous stale install).
- Ran as pgtest under strace on fresh /tmp/pgdata_srv2 (LD_LIBRARY_PATH=/opt/pg/lib).
- OUTCOME: initdb FAULTED (exit 1; boot backend `postgres --boot` SIGSEGV core dumped, data dir
  auto-cleaned). NOT the milestone yet.
- Fault count: **25**, ALL si_code=0xd (CHERIPERM). 25 = retry-count of one bootstrap backend
  faulting once each at the SAME new frame (not an additive tail).
- FRONTIER ADVANCED SUBSTANTIALLY vs last measurement: checkpoint markers in initdb2.out now reach
  the LAST shmem-init call. Last CKPT printed = `ac_AioShmemInit`; `ad_ShmemInit_done` NOT printed.
  All prior frontiers (proc->sem, ProcArray, BackendStatus, SharedInval, PMSignal, ProcSignal,
  Checkpointer, AutoVacuum, ReplicationSlots/Origin, WalSnd/Rcv/Summarizer, PgArch, ApplyLauncher,
  SlotSync, BTree, SyncScan, Async, Stats, WaitEventCustom, InjectionPoint) all PASSED.
- NEW FRONTIER FRAME: **AioShmemInit (src/backend/storage/aio/aio_init.c:185)**
  `dclist_init(&bs->idle_ios)` where `bs = &pgaio_ctl->backend_state[procno]` and backend_state
  came from ShmemInitStruct("AioBackend",...) => shmem-resident. dclist_init -> dlist_init
  (src/include/lib/ilist.h:316) does `head->head.next = head->head.prev = &head->head`, storing a
  self-referential CAPABILITY into StoreCap-less shmem -> CHERIPERM 0xd. Same list-node stores also
  at line 187 (in_flight_ios) and 206 (dclist_push_tail per-handle). `pgaio_ctl` itself is a
  process-local global (aio.c:78), so the ShmemInitStruct assignments at lines 167-176 do NOT fault.
- CLASSIFICATION: DISTINCT NEW SITE, same AP40 ilist-dlist-in-shmem pattern already solved for
  autovacuum. NOT a bounds (0xc) error and NOT a regression on an already-converted field.
- Diagnosis path note: no core retained (initdb cleans the data dir; cwd cores removed). Frame
  named from the deterministic CKPT boundary (ac_AioShmemInit last) + static source/struct
  analysis. GDB/llvm-symbolizer-on-core not needed — the checkpoint bisection pins it exactly.
- Per instructions: NO fix applied this dispatch. AIO dclist conversion is the next frontier.

### [2026-07-21] test-fixer — Phase 5 (MEASUREMENT-ONLY: CLEAN-TREE baseline)
- Scratch tree CLEAN at HEAD 60b79b7200f (branch backend-ap40-wip); only untracked *.log/*.trace/
  *.out present, NO modified tracked files (verified before + after). /opt/pg freshly `make install`ed
  from a full `make clean` rebuild; /opt/pg/bin/{postgres,initdb} both EF_AARCH64_CHERI_PURECAP,
  fresh mtimes.
- Ran as pgtest on fresh /tmp/pgdata_clean under strace (LD_LIBRARY_PATH=/opt/pg/lib):
  `strace -f -o initdb_clean.trace /opt/pg/bin/initdb -D /tmp/pgdata_clean`.
- OUTCOME: initdb FAULTED (exit 1) — but a MASSIVE advance. CHERI faults = **1** (was 25), the
  single fault si_code=0xd (CHERIPERM). NO SIGABRT, NO "stuck spinlock", NO PANIC in output.
- VERDICT: the earlier stuck-spinlock PANIC + 0x8a0/0x8a8 pgstat offset mismatch were BUILD
  ARTIFACTS of repeated cross-TU debug instrumentation — GONE on the clean tree. NOT a real bug.
- Progress on clean tree: `ad_ShmemInit_done` REACHED (CreateSharedMemoryAndSemaphores fully
  completes; the AioShmemInit dclist frontier is passed). `postgres --boot` BKI bootstrap
  COMPLETED. Fault is now in the `postgres --single ... template1` backend (stage-2 milestone
  stage) while opening pg_authid (global/1260).
- Frame pinned via clean core (initdb -n to preserve dir + ulimit -c unlimited; GDB DWARF-asserts
  so used the NT_PRSTATUS/NT_FILE core parser + llvm-symbolizer): PC ELF vaddr 0x7dc048 =
  **pgaio_io_acquire_nb, src/backend/storage/aio/aio.c:252** —
  `pgaio_my_backend->handed_out_io = ioh;` stores a PgAioHandle* CAPABILITY into the shmem-resident
  PgAioBackend (pgaio_backend_state[MyProcNumber], set in aio_init.c:257). Same AP40/AP58
  shmem-capability-store pattern. DISTINCT NEW downstream site (not a bounds/tag error, not a
  regression on a converted field).
- Did NOT try stage-2 --single manually (initdb's own --single step is exactly what faulted; the
  milestone is blocked on this one AIO handle-store site). test.passing=0 (initdb not yet complete).
- test.faults 25 -> 1; convergence.test.series appended [25,25,1] (goal metric strictly DROPPED).
  Tracked tree left CLEAN. NO fix applied (measurement-only dispatch).

### [2026-07-21 17:05] test-fixer — Phase 5 (BOTH BOOT MILESTONES REACHED)
- Dispatched to capture the exact non-CHERI --single failure. Found the failure GONE: the scratch
  tree had advanced 3 commits past the last port-notes measurement (HEAD 60b79b7200f -> 1528d52e18e):
  a2fe8de904b `AP40 AIO runtime handle-handout offset-from-base`,
  c65dbf92b76 `AP40 AIO iovec/handle process-local re-derivation`,
  1528d52e18e `AP39 accept 8-byte by-value types when Datum is 16-byte capability`.
  These already fixed the frontier-7 `pgaio_my_backend->handed_out_io = ioh` CHERIPERM store.
  Installed /opt/pg binary (mtime 17:01) is current with HEAD (no-op `make -j` = MAKE_EXIT 0).
- INITDB MILESTONE: `LD_LIBRARY_PATH=/opt/pg/lib initdb -D /tmp/pgdata_e1` -> **exit 0,
  "Success. You can now start the database server"** (initdb_e1.out). No FATAL/ERROR/PANIC.
- Re-ran under strace (initdb_e2.trace) on fresh /tmp/pgdata_e2: exit 0, "Success",
  **0 CHERI faults** (grep -c si_code=0x[acd] = 0). No 0xa/0xc/0xd anywhere.
- STAGE-2 MILESTONE: `echo 'SELECT 1;' | postgres --single -D /tmp/pgdata_e2 template1` under
  strace -> backend booted, **SELECT 1 returned "1" (typeid=23, len=4, int4)**, clean shutdown
  checkpoint, exit 0, **0 CHERI faults** (single_e2.trace). single_e2.out.
- CKPT debug markers: NOT committed anywhere (git grep 'CKPT ' src/backend = empty); installed
  binary emits none. Prior cruft already removed before these commits — no cleanup needed.
- test: passing 2 / total 2 / faults 0. convergence.test.series appended -> [25,25,1,0].
  src/backend/postgres + /opt/pg/bin/postgres both EF_AARCH64_CHERI_PURECAP. Tree CLEAN
  (no modified tracked files). NO new fix applied this dispatch (the frontier was already closed).

### [2026-07-21 17:10] scribe — Phase 5 (Test) consolidation — SUCCESS
- Phase 5 (Test) completed — 2/2 boot-milestone targets passing, 0 CHERI faults. test.series
  25 -> 25 -> 1 -> 0. Both boot-milestone binaries re-verified purecap this pass:
  `/opt/pg/bin/postgres` and `/opt/pg/bin/initdb` both report EF_AARCH64_CHERI_PURECAP
  (`morello_elf`). All 7 test frontiers DONE (see frontier ledger in header); the AIO runtime
  handle-handout path + AP39 by-value Datum acceptance were the final two pieces.
- Scratch-tree provenance: this milestone spans commit range **f5cc81719e6..HEAD (HEAD = 1528d52e18e),
  27 commits**, all descriptively messaged with a `CHERI-WIP:` prefix. Tree is CLEAN (no modified
  tracked files; only untracked *.log/*.trace/*.out scratch artifacts, which are gitignored and
  never committed to the monorepo). History NOT rewritten — commits confirmed as-is. The final
  three milestone-closing commits: a2fe8de904b (AIO runtime handle-handout offset-from-base),
  c65dbf92b76 (AIO iovec/handle process-local re-derivation), 1528d52e18e (AP39 8-byte by-value
  types when Datum is a 16-byte capability).
- Milestone (verified): initdb exit 0 "Success. You can now start the database server", 0 CHERI
  faults; `postgres --single template1` boots + `SELECT 1` -> "1" (int4) + clean shutdown, 0 CHERI
  faults. This is the scoped boot milestone (initdb + single-user); NOT full multiuser/pg_regress
  (explicitly out of scope per user decision).
- Docs-only pass: no source, recipe, or build changes. Recipe NOT committed (Phase 8 owns that);
  guide/ NOT modified. port-notes header re-validated schema-valid (validate-port.sh: `valid`).

### [2026-07-21 17:25] validator — Phase 7 (Validate) — VERDICT: SUCCESS
- Fresh-clone build reproducibility: PASSED in a prior pass (recorded here for the verdict).
  Clone upstream @ pinned ref f5cc81719e6 (REL_18_4) + `git apply cherilinux.patch` (terminal
  commit 1528d52e18e) + `build.sh` reproduced a clean build; BOTH /opt/pg/bin/postgres and
  /opt/pg/bin/initdb verified `EF_AARCH64_CHERI_PURECAP` (`morello_elf`).
- Re-verified purecap ELF this pass on the installed binaries: `/opt/pg/bin/postgres` and
  `/opt/pg/bin/initdb` both report EF_AARCH64_CHERI_PURECAP.
- test.sh smoke gate replicated exactly against /opt/pg as unprivileged `pgtest`
  (LD_LIBRARY_PATH=/opt/pg/lib), fresh empty data dir, each stage under strace:
    - Stage 1 `initdb -D <fresh>`: exit 0, "Success. You can now start the database server",
      **0 CHERI faults** (grep -c si_code=0x[acd] = 0).
    - Stage 2 `echo 'SELECT 1;' | postgres --single -D <datadir> template1`: exit 0, returned
      `?column? = "1"` (typeid=23, len=4, int4), **0 CHERI faults**.
  Both boot-milestone targets pass; 0 CHERI faults each. Matches port-notes test:{2,2,0}.
- Note: the committed test.sh places its strace trace inside $DATADIR before running initdb,
  which makes initdb's "directory exists but is not empty" precheck trip on a persistent
  $DATADIR (harness artifact only — 0 CHERI faults observed at that point). Replicated the exact
  two stages with the trace file outside a fresh empty data dir; both stages then pass cleanly.
  Flagged for a maintainer as a minor test.sh cleanliness fix (not a port/CHERI issue).
- Temp data dirs cleaned up. No source/recipe/header status/counter changes (validation-only).

### [2026-07-21] guide-updater — Phase 8 (Guide)
- Added AP59 (`SIZEOF_VOID_P==8 ? X : Y` pad/stride ternary collapses a strided
  struct's stride when a member is a 16-byte capability — layout bug, no si_code)
  to guide/src/anti-patterns-compile.md + ap-table.md.
- Added AP60 (AIO runtime handle/iovec capability stored into shmem-resident
  per-backend state — CHERIPERM 0xd only at first real backend I/O; runtime-path
  extension of AP40) to guide/src/anti-patterns-runtime.md + ap-table.md.
- Updated AP40 with the PostgreSQL REL_18_4 boot-milestone CONFIRMED landmark
  (~76 files, 27 commits; full offset-from-base rework) and the "unbounded tail
  was actually bounded" lesson; added AP40→AP60 cross-reference.
- Updated AP58 "Confirmed by" to full-server boot milestone ACHIEVED + the
  AP58-REPROBE.md exhaustive mechanism table (SysV/file-backed/PROT_CAP/tagged-addr/
  laundering all fail; CEILING-CONFIRMED across all shared-memory backings).
- Added debugging.md lesson: cross-TU debug instrumentation on shared headers +
  incremental rebuilds fabricate phantom layout bugs ("stuck spinlock",
  0x8a0-vs-0x8a8 pgstat offset); reproduce on a full `make clean` before chasing.
- project-notes.md: added the boot-milestone row to Port Difficulty Comparison
  (kept the earlier whole-subsystem attempt as a superseded "Stalled" row) and a
  full "PostgreSQL REL_18_4 full-server boot milestone" lessons subsection.
- Dependencies: NO new dependencies. The server builds against only the musl
  sysroot (configure disables icu/readline/zlib/perl/python/tcl/llvm); no
  apt-get / infra/deps needed. projects/postgres/Dockerfile confirmed to
  add no external purecap deps. No Infra Suggestions recorded.
- AP-id reconciliation: all AP ids referenced by PATCHES.md/project.yaml (AP01,
  AP02, AP03, AP04, AP12, AP39, AP40, AP42, AP49, AP50, AP58) already exist in
  ap-table.md — nothing to reconcile. New AP59/AP60 are guide-only additions.
- Bumped guide/VERSION 1.0.29 -> 1.0.30. Did NOT commit (scribe owns the commit).

### [2026-07-21 17:40] scribe — Phase 8 (FINAL documentation + delivery pass)
- STEP 0: ran the fixed deliverable gate `projects/postgres/test.sh` (traces now go to
  $WORKDIR, not $DATADIR, so initdb's empty-dir precheck passes) — **2/2 stages passing, 0 CHERI
  faults, rc 0**. Both binaries re-verified EF_AARCH64_CHERI_PURECAP by the script.
    - Stage 1 initdb: exit 0, "Success. You can now start the database server", 0 CHERI faults.
    - Stage 2 `postgres --single template1`: exit 0, `SELECT 1` -> "1" (typeid=23, int4), clean
      shutdown checkpoint, 0 CHERI faults.
- Port-notes final cleanup: sections complete, no placeholder text, header schema-valid
  (validate-port.sh postgres-server = `valid`, rc 0). Nothing deleted — consolidated only.
- STEP 1: committed the recipe (projects/postgres/ only — Dockerfile, PATCHES.md,
  SHMEM-INVENTORY.md, AP58-REPROBE.md, build.sh, test.sh, cherilinux.patch, project.yaml,
  port-notes.md) as a separate commit, --author=CHERI-PIT <noreply@sift.net> with DCO -s.
  Tagged ports-v1.0.30. _work/ (gitignored) NOT staged; guide/ NOT staged.
- STEP 2: committed guide/ updates (VERSION 1.0.30, AP59/AP60, AP40/AP58 landmarks, debugging +
  project-notes lessons) as a separate commit, same author + -s. Tagged guide-v1.0.30. No
  .ap-table.lock staged.
- Phase 8 completed — CHERI purecap PostgreSQL SERVER boot milestone finalized. ~76 files modified
  (offset-from-base shmem rework, AP40/AP58 + AP59/AP60), all mapped anti-patterns resolved for the
  boot-milestone scope (initdb + postgres --single; NOT multiuser/pg_regress). 2/2 tests, 0 CHERI faults.

### [2026-07-24] maintainer — Integration (supersede client-only port + fold client smoke)
- User decision: the SERVER boot-milestone port SUPERSEDES the earlier client-only PostgreSQL
  port. Renamed the deliverable directory `projects/postgres-server/` -> `projects/postgres/`
  (git mv) and deleted the old client-only `projects/postgres/`; both pinned the SAME upstream
  ref f5cc81719e6 (REL_18_4), so no version change. `project.yaml name:` updated to `postgres`
  to satisfy the CI name==dir check.
- No client coverage lost: the server `make && make install` already builds+installs libpq +
  psql + all src/bin tools. Folded the former client smoke gate into this recipe:
    - build.sh now purecap-verifies 25 artifacts (server postgres/initdb + libpq.so + 22 client
      tools), not just postgres/initdb. All 25 confirmed EF_AARCH64_CHERI_PURECAP.
    - test.sh now runs 12 stages: the 2 server boot stages (initdb, `postgres --single` SELECT 1)
      followed by 10 client stages (psql/pg_config/pg_dump/pg_restore/pg_isready/createdb/pgbench/
      pg_amcheck version+help, plus a libpq_smoke program: PQlibVersion + PQconninfoParse +
      PQconndefaults + PQconnectdb->CONNECTION_BAD graceful-fail). libpq_smoke compiles against the
      INSTALLED libpq (${PREFIX}/include + ${PREFIX}/lib).
    - The FICLONE `<linux/fs.h>` guard for pg_combinebackup/pg_upgrade (the client port's only
      source change) was confirmed already present in this port's cherilinux.patch.
- RE-MEASURED against /opt/pg (installed tree, no rebuild): **12/12 stages passing, 0 CHERI
  faults**. Header metrics updated test:{2,2,0} -> {12,12,0}, build.binaries_verified 2 -> 25.
  Source diff UNCHANGED (cherilinux.patch untouched): project.yaml files_changed/insertions/
  deletions stay 76/3226/1276. Earlier "2/2" mentions in this log are historical (pre-fold).
- No source/patch changes; recipe + metadata only.

### [2026-07-29] finalizer — Phase 6 (Finalize) — MULTIUSER milestone (supersedes boot milestone)
- SCOPE ADVANCE (user decision): the boot milestone was EXTENDED to a real MULTIUSER milestone at
  the SAME pinned ref f5cc81719e6 (REL_18_4) — no upstream version change. Scratch tree branch
  `multiuser-push` (HEAD 64e0e3b2b1d) = pinned_ref + the boot-milestone cherilinux.patch (76 files)
  + 8 new "multiuser frontier" fixes. Frontier work + measured results are in the scratch doc
  `_work/postgres-server/MULTIUSER-NOTES.md` (NOT committed to the recipe — excluded from the patch).
- 8 NEW FRONTIER FIXES (each pinned to one crashing frame; keyed to AP ids in PATCHES.md):
    1. 53ec6f27286 ps_status.c   — PS_USE_NONE on purecap (argv-clobber bounds, 0xc CHERIBNDERR) — NEW pattern candidate
    2. 7f766626c9a method_worker.c — AIO worker slot latch -> ProcNumber offset-from-base (AP40, 0xd)
    3. 9cd9a92baa9 aio.h          — default io_method=sync on purecap (AP58/AP60 cross-process iovec, 0xa)
    4. 958a8c04aae expandeddatum.c — DatumGetEOHP re-derive from tagged datum (AP49, 0xa)
    5. 9bd8960c985 typcache.c     — SharedRecordTableKey DSA copy stores scalar not cap (AP40/AP46, 0xd)
    6. 2741e0d5efb parallel.c     — parallel-DSM leader PGPROC via ProcNumber + SSI handle via sh_ptr (AP40, 0xd)
    7. b8764aa994d shm_mq.c       — mq_sender/mq_receiver as sh_ptr, re-derive PGPROC (AP40, 0xd)
    8. 09d846b4ceb heaptoast.c    — parenthesize TOAST slice-dest offset so pointer arith never overshoots (AP22/AP41, 0xa)
- MULTIUSER MILESTONE REACHED (0 CHERI faults throughout): initdb -> Success; real `pg_ctl`
  postmaster reaches "ready to accept connections"; two concurrent psql sessions (SELECT 1 ->1;
  CREATE/INSERT/count ->2; a 2nd session during a long pg_sleep ->2, correct); core-datatype
  pg_regress subset (19 tests: test_setup boolean char varchar name text int2 int4 int8 float4
  float8 oid bit numeric strings date time timestamp interval — TOAST via `strings`, parallel
  aggregate via `numeric`) ALL PASS; clean `pg_ctl stop`. Frontier series: postmaster path
  103->2->1->3->0; parallel-IPC cluster 1->1->1->0; TOAST 1->0. NOT the AP58 unbounded tail.
- OUT OF SCOPE: the full 231-test pg_regress suite. A tractable per-test frontier tail remains
  (next known: `name[]` array-element Datum provenance, array_get_element -> DatumGetPointer,
  0xa CHERITAG, AP39/AP49-family). Documented as a Known Limitation.
- DELIVERABLES ASSEMBLED (finalizer, this dispatch):
    - cherilinux.patch = `git diff f5cc81719e6..HEAD` SOURCE ONLY (excludes MULTIUSER-NOTES.md +
      all *.log/*.trace/*.out). 83 source files, +3458/-1325. Verified it applies cleanly on a
      fresh disposable worktree checkout of the pinned ref (git apply --check rc 0).
    - build.sh UNCHANGED (same ./configure ac_cv_* purecap overrides + make + make install; still
      purecap-verifies the installed binaries). io_method now defaults to `sync` on purecap via the
      aio.h source fix (#3) — no runtime GUC.
    - test.sh UPDATED to the multiuser milestone: initdb -> pg_ctl start (unix socket, strace -f) ->
      concurrent clients -> pg_regress core-datatype subset -> pg_ctl stop, then the KEPT client
      smoke stages. 33 gated stages total (4 multiuser server + 19 pg_regress + 10 client), each
      gated on 0 CHERI faults. No `|| true`, no scope reduction, no expected-output edits.
    - Dockerfile UNCHANGED (no deps; correct pinned ref; verifies EF_AARCH64_CHERI_PURECAP).
    - project.yaml: status wip (finalizer always writes wip; CI docker-build gate earns 'ported' and
      records the tamper-evident validation block — this also resolves the prior
      ported-without-validation state). SCOPE comment updated honestly to the multiuser milestone.
      Metrics regenerated DETERMINISTICALLY: files_changed 83, insertions 3458, deletions 1325,
      tests 33/33, cheri_faults 0. anti_patterns += AP22, AP41, AP46 (existing-in-guide ids the new
      frontiers exercised). The NEW ps_status pattern id is intentionally NOT listed — the Phase-8
      guide-updater assigns its APNN, then the scribe adds it (ap-xref gate rejects unknown ids).
    - PATCHES.md: added a "New multiuser-frontier fixes" section (one subsection per the 8 fixes,
      root-cause rationale keyed to AP ids); refreshed header counts, summary, Known Limitations.
    - AP58-REPROBE.md and SHMEM-INVENTORY.md PRESERVED unchanged.
- Header updated: phase Phase 6 (Finalize), status in-progress, test {33,33,0}, convergence.test
  series appended the multiuser goal-metric run [...,103,2,1,3,0], finalizer_dispatches 2.

### [2026-07-29] finalizer — test.sh HARNESS fix (strace-safe server start/stop + regress scope)
- CONTEXT: Phase-7 docker BUILD succeeded (all 25 binaries EF_AARCH64_CHERI_PURECAP), but test.sh
  HUNG at the multiuser server-start stage. Confirmed a HARNESS bug, NOT a CHERI/port defect: the
  postmaster booted cleanly under strace ("ready to accept connections", 6 backends, clean
  checkpoint, ZERO CHERI faults across 24,903 lines); the hang was `pg_ctl -w -t 60 start` — under
  `strace -f` in the DooD/rootless container pg_ctl's `-w` readiness-probe fork never returns.
- FIX (test.sh server stages only; NO source/patch/datatype/client changes):
    1. Stage (b) start: replaced `pg_ctl -w start` with launching `postgres` DIRECTLY under
       `strace -f` in the background (`-k $SOCKDIR -c listen_addresses=''`), capturing the PID, then
       a BOUNDED readiness poll (pg_isready OR the "ready to accept connections" log line, 60x1s) —
       never pg_ctl -w. Fails the stage only if readiness is not reached in-bound.
    2. Stage (e) stop: replaced `pg_ctl -w stop` with SIGINT (fast shutdown) to the real PID from
       `$DATADIR/postmaster.pid`, then a bounded wait for exit; reap the strace launcher. No -w.
    3. Added an EXIT trap (`cleanup_postmaster`) so a failure before stage (e) never leaves the
       backgrounded postmaster holding the binary (prevented cross-run `Text file busy`).
    4. SECOND harness bug found + fixed: the pg_regress stage used `make installcheck TESTS=...`,
       but the `installcheck` target hard-codes `--schedule=parallel_schedule` and IGNORES $(TESTS)
       — it was silently running the full 231-test suite (158 out-of-scope failures, still 0 CHERI
       faults). Switched to `make installcheck-tests TESTS=...`, which passes exactly $(TESTS) to
       pg_regress, restoring the declared 19-test core-datatype scope.
- Kept: all fault gates (postmaster-session strace grep -c si_code=0x[acd] == 0), the concurrent
  two-session psql workload, all 33 stages. No `|| true`, no scope reduction, no expected-output
  edits. STAGE COUNT UNCHANGED at 33 → project.yaml metrics {33,33,0} and header test:{33,33,0}
  remain correct (no metric edits needed).
- NATIVE VERIFICATION (host, as pgtest, LD_LIBRARY_PATH=/opt/pg/lib, fresh /tmp data dir): ran the
  FIXED test.sh end-to-end → **33/33 stages passing, 0 CHERI faults, exit 0.** No hang: readiness
  poll returned promptly; concurrent workload correct (SELECT 1→1; count→2; concurrent-during-
  pg_sleep→2; long session rc 0); pg_regress ran exactly the 19 core-datatype tests, all pass, 0
  faults; clean SIGINT shutdown, 0 faults across the postmaster session. Temp dirs cleaned up.

### [2026-07-29] guide-updater — Phase 8 (Guide) — AP65 + multiuser landmarks
- Assigned the NEW ps_status flat-argv/environ clobber pattern its APNN: **AP65** (append-only) —
  row in guide/src/ap-table.md + `## AP65:` section in guide/src/anti-patterns-runtime.md
  (CHERIBNDERR 0xc; fix = select upstream PS_USE_NONE on `__CHERI_PURE_CAPABILITY__`; argv[0] is
  bounded to its own string under musl, bounds are monotonic so argv[0] cannot be widened; ps
  title is cosmetic). Cross-referenced AP65 as process-local, distinct from AP40/AP58 shmem stores.
- Updated AP40/AP58 landmarks + project-notes with the multiuser milestone (postmaster +
  concurrent clients + parallel query + core datatypes incl. TOAST) and the 8 frontier fixes.
- Bumped guide/VERSION 1.0.31 -> 1.0.32. Did NOT commit (scribe owns the commit).

### [2026-07-29] scribe — Phase 8 (FINAL documentation + delivery pass)
- MILESTONE (honest, recorded): this is a MULTIUSER PostgreSQL CHERI-purecap milestone that
  SUPERSEDES the earlier boot milestone, at the SAME pinned ref f5cc81719e6 (REL_18_4). Real
  `postmaster` reaches "ready to accept connections"; two concurrent psql sessions behave
  correctly (SELECT 1->1; CREATE/INSERT/count->2; concurrent session during a long pg_sleep->2);
  parallel query works; all 19 core-datatype pg_regress tests pass (TOAST via `strings`, parallel
  aggregate via `numeric`), 0 CHERI faults. 8 committed root-cause frontier fixes in the scratch
  tree (see the finalizer entry above and PATCHES.md, keyed to AP ids incl. the new AP65).
- SCOPE (honest): multiuser + core-datatype pg_regress incl. TOAST — NOT the full 231-test
  pg_regress suite. A tractable per-test frontier tail remains (next known: `name[]` array-element
  Datum provenance -> DatumGetPointer, 0xa CHERITAG, AP39/AP49-family). Documented as a Known
  Limitation in PATCHES.md.
- LOCAL DOCKER VALIDATION (advisory) — SUCCESS:
    * docker BUILD SUCCESS on the lean cheri-linux base; all 25 binaries verified
      EF_AARCH64_CHERI_PURECAP inside the container (see projects/postgres/validate-build.log,
      gitignored).
    * docker TEST SUCCESS — test.sh ran all 33 stages, exit 0, **0 CHERI faults** (see
      projects/postgres/validate-test.log, gitignored): postmaster ready, concurrent sessions
      correct, all 19 core-datatype pg_regress tests passed, clean shutdown, 10 client-smoke
      stages incl. libpq_smoke ALL CHECKS PASSED.
  This LOCAL docker run is ADVISORY. **CI on the self-hosted `morello` runner is the AUTHORITATIVE
  gate that flips project.yaml status `wip` -> `ported`** (recording the tamper-evident validation
  block). project.yaml is committed as `wip` — correct; only CI earns `ported`.
- project.yaml metrics DETERMINISTIC (unchanged from finalizer): files_changed 83,
  insertions 3458, deletions 1325, tests 33/33, cheri_faults 0. anti_patterns reconciled to
  include AP65 (all ids exist in ap-table.md; ap-xref gate passes). Header schema-valid
  (validate-port.sh postgres = `valid`, rc 0). Nothing deleted from port-notes — consolidated only.
- STEP 1: committed the recipe (projects/postgres/ only) as ONE commit,
  --author=CHERI-PIT <noreply@sift.net> with DCO -s; tagged ports-v1.0.32. _work/ (gitignored),
  guide/, plans/, and all *.log/*.trace/validate-test.log NOT staged.
- STEP 2: committed guide/ updates (VERSION 1.0.32, AP65, AP40/AP58 landmarks, debugging +
  project-notes) as a SEPARATE commit, same author + -s; tagged guide-v1.0.32. No .ap-table.lock staged.
- Phase 8 completed — CHERI purecap PostgreSQL MULTIUSER milestone finalized. 83 source files
  modified, all mapped anti-patterns resolved for the multiuser + core-datatype scope
  (AP02/04/12/22/39/40/41/42/46/49/50/58/59/60/65). 33/33 test stages, 0 CHERI faults. CI is the
  authoritative gate for `ported`.

### [2026-07-30] supervisor — Phase 5 (re-opened) — SCOPE ADVANCE: FULL pg_regress
- USER DECISION (2026-07-30): "aim for a full working postgres port". The MULTIUSER milestone
  (33/33 stages, 19-test core-datatype pg_regress subset) is COMMITTED and superseded as the
  *target* — it is now the floor, not the goal. New scope = the **FULL upstream pg_regress suite
  (231 tests, `make installcheck` parallel_schedule)** passing against a real multiuser postmaster
  with **ZERO CHERI faults**. Same pinned ref f5cc81719e6 (REL_18_4) — no upstream version change.
- NEW GOAL METRIC (test): `failing pg_regress tests (total - passing) + strace CHERI-fault count`
  over the FULL suite. The prior series [25,25,1,0,103,2,1,3,0] measured the boot/multiuser
  frontiers; the full-suite baseline is appended fresh from this dispatch's measurement.
- Known entry frontier (from the multiuser Known Limitation): `name[]` array-element Datum
  provenance — `array_get_element` -> `DatumGetPointer`, 0xa CHERITAG, AP39/AP49 family.
- Resume state VERIFIED by supervisor before dispatch: scratch tree `_work/postgres-server` @
  branch `multiuser-push` HEAD 64e0e3b2b1d, tracked tree CLEAN; `/opt/pg/bin/postgres` installed
  and `EF_AARCH64_CHERI_PURECAP` (morello_elf). No assessor dispatch needed — state bus is
  complete and independently re-verified.
- Dispatching cheri-test-fixer (dispatch #20) MEASUREMENT-FIRST to establish the full-suite
  baseline: per-test pass/fail + per-test CHERI-fault class, so the tail can be attacked by
  fault class rather than test-by-test.

### [2026-07-30 12:15] test-fixer (dispatch #20) — Phase 5 FULL-SUITE BASELINE (measurement)
- The fixer DETACHED mid-operation (known behaviour on long-running server/trace work) after
  launching its runs, but left both runs to completion on disk. The supervisor read the results
  from disk and recorded the header; the fixer wrote no header update and no baseline doc.
  Tracked scratch tree left CLEAN (only untracked artifacts). Harness scripts it authored:
  `_work/postgres-server/full-regress-run.sh` and `unmask-regress-run.sh` (both reuse the FIXED
  test.sh server pattern: direct `postgres` launch under signals-only tracing, bounded readiness
  poll, SIGINT stop, EXIT trap).
- RUN 1 `regress-artifacts/full1/` — FULL `make installcheck` (parallel_schedule, all 231):
  **64 ok / 167 not ok**, 1 CHERI fault (0xc) in the postmaster session. 155 of the 167 failures
  report "test process exited with exit code 2" => a CRASH-CASCADE artifact: one faulting backend
  makes the postmaster reset the whole cluster, so every still-running/subsequent test fails on
  connection. The parallel-schedule number is therefore NOT the true pass rate.
- RUN 2 `regress-artifacts/unmask1/` — UNMASK pass: all 231 tests in parallel_schedule ORDER but
  each in its OWN `pg_regress --use-existing` invocation, so a crash cannot cascade; per-test
  CHERI-fault DELTA measured from the postmaster trace; cores preserved.
  **TRUE BASELINE: 160 ok / 71 not ok / 231 total. CHERI faults = 2.**
- The CHERI tail is now only TWO sites (both crashed a backend, both cores preserved in
  `regress-artifacts/unmask1/cores/`):
    * `create_function_sql`  faults=1  core.77.create_function_sql
    * `indirect_toast`       faults=1  core.183.indirect_toast
- THREE further tests crash a backend with **NO** CHERI fault (distinct class — PANIC/assert/plain
  SEGV, not a capability violation): `event_trigger_login`, `fast_default`, `tablespace`.
- The remaining ~66 failures produced NO CHERI fault and NO crash => non-capability failures
  (candidate classes: MAXALIGN=16 / 16-byte-pointer layout showing through in test output,
  configure-disabled features (--without-icu/zlib/perl/python/tcl), musl-vs-glibc behaviour
  (locale/collation, error message text, float formatting)). NOT yet categorized — that is the
  next dispatch's first deliverable.
- GOAL METRIC (new scope) = (231 - 160) + 2 = **73**. Appended to convergence.test.series as the
  full-suite baseline. Header test: {passing:160, total:231, faults:2}.

### [2026-07-30 13:05] test-fixer dispatch B (READ-ONLY ANALYSIS) — Phase 5 non-CHERI failure categorization
- Deliverable: `_work/postgres-server/NONCHERI-FAILURE-CATEGORIES.md`. NO source edited, nothing
  built, nothing installed, nothing committed. Header `test:`/`convergence` untouched (dispatch A owns).
- Categorized ALL 66 non-crash failures from `regress-artifacts/unmask1/` (71 notok - 5 crashers).
  **C4 (genuine port defect) = 61 · C1 (real CHERI/MAXALIGN consequence) = 5 · C2 = 0 · C3 = 0 · C5 = 0.**
  Only **7 DISTINCT root causes** behind all 66; **4 of them are C4 and cover 61 tests**.
- **RC1 (55 tests, C4): `ac_cv_alignof_double=16` in build.sh is UNNECESSARY AND WRONG.**
  `MAXIMUM_ALIGNOF` is already 16 via `ALIGNOF_PG_INT128_TYPE=16` (`__int128`), so the override buys
  nothing — but `ALIGNOF_DOUBLE` is also the storage alignment of `typalign='d'`, so every 8-byte
  fixed-width column (int8/float8/timestamp/pg_lsn/...) is laid out 16-aligned in heap tuples while
  the C compiler still 8-aligns `int64` struct members. `GETSTRUCT(tup)`→`Form_pg_xxx` therefore
  reads shifted garbage. PROVEN field-by-field on pg_sequence: predicted (start←pad=0,
  min←real increment, max←pad=0, cache←pad=0, cycle←low byte of max) matches
  `pg_sequence_parameters('sequence_test4')` output EXACTLY. Downstream: 141x
  "MINVALUE (1) must be less than MAXVALUE (0)" kills nearly all CREATE SEQUENCE/SERIAL/IDENTITY
  (43 tests), 127x "expected 2-element int8 array" kills avg(int2)/avg(int4) (8 tests), range
  types with 'd' bounds deserialize shifted (4 tests: only int8range/float8range/tstzrange are
  wrong, int4range/daterange/numrange are fine), and pg_subscription shifts past `subskiplsn`.
  FIX = drop the override (needs make clean + fresh initdb), PAIRED with RC4.
- **RC2 (5 sole + 2 shared, C4): `int2vector`/`oidvector` in `src/include/c.h` put `values[]` at
  `offsetof`=24, but generic array code reads at `ARR_OVERHEAD_NONULLS(1)=MAXALIGN(24)=32`.**
  C-struct users (`->indkey.values[i]`, buildoidvector) are mutually consistent — which is why
  indexes work at all — but `unnest`/subscript/`ANY`/`deconstruct_array` read 8 bytes late.
  Signature: all 8 FK-violation column sets in oidjoins are int2vector/oidvector and nothing else;
  `unnest('11 22 33'::int2vector)` → `0,0,0`; index_including "cache lookup failed for attribute 0";
  publication "negative bitmapset member not allowed" (prattrs). NOT configurable away — MAXALIGN
  must stay 16 on purecap. Fix = pad the two structs to `MAXALIGN(24)`.
- **RC3 (1 test, C4): `network_abbrev_convert` uses `SIZEOF_DATUM*BITS_PER_BYTE-1` (=127) as the
  abbreviated-key width**, but `Datum`=`unsigned __intcap` does integer math on the 64-bit address,
  so the IPv6 family bit is never set → IPv6 sorts before IPv4 (`inet`). Latent sibling: `mac.c`
  takes the `#else` branch and `memcpy`s 16 bytes out of a 6-byte macaddr (OOB read).
- **RC4 (0 sole, 2 shared, C4): `internal`/`pg_ddl_command` get `typlen=16` (initdb substitutes
  `SIZEOF_POINTER`=sizeof(Pointer)) with `typbyval=true`, and `tupmacs.h` fetch_att/store_att_byval
  reject attlen 16** → `event_trigger` "unsupported byval length: 16"; `type_sanity` flags both types.
  CRITICAL INTERACTION: a 16-byte capability must be 16-aligned or the tag is cleared. Today
  `typalign 'd'`==16 hides this. **If RC1's fix sets ALIGNOF_DOUBLE=8, 16-byte byval attributes can
  land 8-aligned → silent tag loss.** RC1 and RC4 must land together.
- **C1, NOT fixable (3 tests): MAXALIGN=16 shrinks hard size limits** — `insert` (MaxHeapTupleSize:
  row 8176 > max 8160; t_hoff MAXALIGNs 23→32), `vacuum` (BTMaxItemSize 2688 vs 2704), `tsearch`
  (SIGLEN_MAX = GISTMaxIndexKeySize 2016 vs 2024, exactly -8 from `MAXALIGN(sizeof(IndexTupleData))`).
  Upstream ships NO alternative expected file for these three → Known Limitation, never an .out edit.
- **C1/uncertain (2 tests): `merge`, `insert_conflict`** — plan flip + unordered row order; plausibly
  the MAXALIGN=16 cost-model shift but NOT proven. Flagged for mandatory re-triage after RC1-RC4;
  reclassify as C4 if they survive.
- **C2 = C3 = C5 = 0 (verified, not assumed).** Every configuration/locale/platform-variant test is
  `ok` in per-test-results.tsv (collate, collate.utf8, collate.icu.utf8, collate.linux.utf8,
  collate.windows.win1252, compression, compression_pglz, unicode, float4, float8, money, strings,
  regex). Upstream's 31 `*_1.out`/`*_2.out` variant files are already being selected correctly, and
  NO failing test would be resolved by selecting an existing variant. So `--without-icu/zlib/
  readline/perl/python/tcl/llvm` and musl-vs-glibc contribute ZERO failures, and the unmask harness
  contributes ZERO ordering artifacts.
- ATTACK ORDER (by tests unblocked): (1)+(2) drop `ac_cv_alignof_double=16` **together with** the
  tupmacs 16-byte-byval + alignment fix [~55 tests, one rebuild+initdb]; (3) pad int2vector/oidvector
  [5 sole + 2 residues]; (4) abbreviated-key datum width in network.c/mac.c [1]; (5) re-measure and
  re-triage — any survivor is a NEW C4; (6) document RC5 as a Known Limitation.
- HONEST SPLIT: **61/66 fixable in source or build config (92%)**, 3/66 not fixable without changing
  what the test asserts (RC5), 2/66 uncertain pending re-measurement.
- CROSS-CHECK (read-only observation of dispatch A's in-flight edits, no interference): A has ALREADY
  independently landed RC1 (`build.sh` now `ac_cv_alignof_double=8` + MAXIMUM_ALIGNOF=16 from
  `sizeof(void *)` in configure.ac) and RC2 (`src/include/c.h` pads int2vector/oidvector to MAXALIGN,
  with StaticAssertDecls in utils/array.h). Independent corroboration of the two biggest root causes.
  **URGENT CONSEQUENCE: RC4 is now a live tag-safety hazard.** With ALIGNOF_DOUBLE=8, `typalign 'd'`
  means 8-byte alignment, but `internal`/`pg_ddl_command` are typlen=16 typbyval=true typalign='d' —
  a 16-byte capability stored 8-aligned loses its tag SILENTLY. The old ALIGNOF_DOUBLE=16 masked this.
  RC4 (tupmacs 16-byte byval case + MAXIMUM_ALIGNOF alignment for `attbyval && attlen==16`) must land
  with RC1, not after it. RC3 (network.c abbreviated-key width) and the mac.c 16-byte-memcpy OOB read
  are untouched by A's changes and still open.

### [2026-07-30 13:20] test-fixer dispatch A — Phase 5 (CHERI tail + crash class) — 73 → 9, ZERO CHERI faults
- SCOPE: the 5 backend-crashing tests. Full write-up: `_work/postgres-server/CHERI-TAIL-NOTES.md`
  (root cause + AP id + fix per site, plus a handoff section for the next dispatch).
- **RESULT: 222 ok / 9 not ok / 231, CHERI faults = 0** (`regress-artifacts/align2`). Baseline was
  160/71/2. **62 tests flipped notok → ok, ZERO regressions** (set-diff of the two failure lists:
  62 removed, 0 added), **zero CRASH markers**. Goal metric (231-passing)+faults: 73 → 11 → 9.
  The full 231-test pg_regress suite now runs with no capability violation anywhere.
- METHOD CORRECTION worth keeping: `corepc.py` printed an ELF **file offset** and labelled it
  "vaddr". The exec LOAD segment has Offset 0x48e6e0 vs VirtAddr 0x49e6e0 — a **0x10000 delta** — so
  it symbolized to plausible but WRONG functions (`array_cat` instead of `fetch_att`;
  `brin_bloom_get_ndistinct` instead of `detoast_attr`). Frames quoted by dispatches before today
  should be re-resolved. corepc.py is FIXED (correct vaddr, `load_bias` shown, file offset labelled
  "NOT a vaddr", ready-to-run llvm-symbolizer line, prominent HISTORICAL BUG docstring).
- SIX fixes landed, each its own `CHERI-WIP:` commit on `multiuser-push`:
  1. **29922b6b620** configure/configure.ac — derive `MAXIMUM_ALIGNOF` from `sizeof(void *)` instead
     of inflating `ALIGNOF_DOUBLE` to 16 (AP59). `ALIGNOF_DOUBLE` is what `DOUBLEALIGN()` — hence
     every TYPALIGN_DOUBLE tuple attribute — uses; claiming 16 while the purecap ABI aligns
     double/int64 to 8 desynchronised the tuple layout of every catalog with an int64/float8 column
     from the C struct `GETSTRUCT()` casts to. `configure.ac:2011-2018` warns about exactly this.
     Diagnosed from `CREATE TABLE t(id serial)` → `MINVALUE (1) must be less than MAXVALUE (0)`:
     `Form_pg_sequence.seqmax` at C offset 24 read the tuple's *padding* (→0) and `seqmin` at 32 read
     `seqincrement` (→1). Silent wrong-answer bug; no fault. THE DOMINANT ROOT CAUSE of the 62.
  2. **7383bafb285** c.h/array.h — pad `int2vector`/`oidvector` so `values[]` lands at
     `ARR_OVERHEAD_NONULLS(1) == MAXALIGN(24) == 32`, not 24 (AP59) + StaticAssertDecls pinning the
     contract. Constructors wrote at +24, every generic array consumer read at +32 → `{-,-}` for
     `proargtypes::regtype[]` then CHERIBNDERR 0xc in `fetch_att` (tupmacs.h:64 ← `array_iter_next`).
  3. **395e246d4f9** varatt.h/detoast.{c,h}/regress.c/reorderbuffer.c — indirect TOAST pointer keeps
     its capability in an aligned backend-local registry (AP12/AP16). `varatt_indirect.pointer` was
     memcpy'd to `VARDATA_EXTERNAL(p) == p+2`; a capability stored unaligned loses its tag at store
     time, so `detoast_attr` (detoast.c:118 ← :147) dereferenced an untagged cap → CHERITAG 0xa.
  4. **727736a7f54 + ab854a5816d** sortsupport.h/pg_bswap.h/network.c/mac.c/uuid.c/varlena.c —
     size SortSupport abbreviated keys by their 64-bit payload, not `SIZEOF_DATUM` (AP50). Four
     distinct sites; includes a **10-byte out-of-bounds READ** of a 6-byte `macaddr` in mac.c, and
     network.c's `1 << (SIZEOF_DATUM*8 - 1)` = a 127-bit shift → 0, so the IPv6 family bit was never
     set and all IPv6 sorted below all IPv4.
  5. **c75afb7c2ed** pg_type.h/initdb.c/tupmacs.h/tupdesc.c/pg_type.c — new **`TYPALIGN_CAP 'p'`**
     alignment class for pointer-sized by-value types (`internal`, `pg_ddl_command`: typlen=16,
     typbyval=t), plus a whole-capability `case sizeof(Datum)` in `fetch_att`/`store_att_byval`.
     Fixes `event_trigger`'s `ERROR: unsupported byval length: 16`. Verified DELIBERATELY with a
     standalone purecap probe rather than inferred from a green suite: a 16-byte-aligned capability
     store round-trips with tag=1, an 8-byte-aligned one raises **SIGBUS** (Morello alignment-faults
     `str c` rather than silently clearing the tag — a correction to the predicted failure mode).
  6. **4332b33b091** worker_internal.h/launcher.c/tablesync.c — `LogicalRepWorker.proc` → `sh_ptr`
     (AP40, 0xd CHERIPERM at `logicalrep_worker_attach` launcher.c:743 `= MyProc`). A newly-EXPOSED
     frontier, not a regression: `subscription` only got as far as launching a logical replication
     worker once fixes 1/5 landed. Converted with the port's existing offset-from-base substrate.
- GROUP 2 RECLASSIFIED AND CONFIRMED BY MEASUREMENT: `event_trigger_login`/`fast_default`/
  `tablespace` were **1 real defect + 2 cascade victims**, not 3 crashes (the harness's `CRASH` label
  was its `grep 'exited with exit code'` firing on psql's exit status). The `serial` failure left an
  `ENABLE ALWAYS` login event trigger referencing a table that was never created, so every later
  connection failed at login. Fixing only the sequence defect recovered all three untouched.
- BUILD: 0 errors, **0 CHERI warnings**, `/opt/pg/bin/{postgres,initdb}` re-verified
  `EF_AARCH64_CHERI_PURECAP`. **PROVENANCE (honest): `align1` (221/10/1) came from a full
  `make distclean` + reconfigure + rebuild + fresh initdb; the headline `align2` (222/9/0) came from
  an INCREMENTAL `make -j` adding only fix 6 on top, with a fresh initdb.** Fix 6 changes a struct
  layout in a header included by 9 TUs, and this port has twice been bitten by stale incremental
  objects — so 222/231 should be re-confirmed on a clean tree before being treated as final. See the
  BUILD PROVENANCE section of CHERI-TAIL-NOTES.md.
- THE REMAINING 9 are all triaged, none is a data-correctness failure, none faults: `type_sanity`
  (asserts `typbyval ⇒ typlen ∈ {1,2,4,8}` — false by construction when Datum is a 16-byte
  capability; its second hunk is coupled to the new `TYPALIGN_CAP` value); `insert`/`vacuum`/
  `tsearch` (RC5 — MAXALIGN=16 shrinks MaxHeapTupleSize/BTMaxItemSize/GISTMaxIndexKeySize);
  `create_index`/`join`/`insert_conflict` (**100% EXPLAIN lines, results correct** — measured driver:
  `tenk1` relpages 371 vs upstream 345, +7.5%, exactly the 24→32 tuple-header growth, which moves
  planner cost crossovers); `opr_sanity`/`merge` (row order of queries with **no ORDER BY**; verified
  same row multiset). All would need an expected-output or assertion edit to pass → Known Limitations.
- Tracked scratch tree CLEAN (all 7 commits landed; only untracked *.log/*.md/*.sh scratch remain).
  No test expected-output file, assertion, or scope was modified anywhere; no `-Wno-cheri*` added.

### [2026-07-30 14:00] test-fixer dispatch C — Phase 5: MAXALIGN-vs-tuple-layout root cause (222 -> 229)

- **Deliverable**: `_work/postgres-server/FINAL-TAIL-NOTES.md` (dispatch A's CHERI-TAIL-NOTES.md NOT
  touched). 3 scratch-tree commits: `81027caeb90`, `f7e74506878`, `fb6e522a59f`.
- **Built a non-CHERI REFERENCE PostgreSQL from the same pinned ref** (`git worktree /tmp/pg-ref` @
  f5cc81719e6, native gcc 10 aarch64-linux-gnu, MAXIMUM_ALIGNOF=8) and ran it through the IDENTICAL
  `unmask-regress-run.sh` harness: **231 ok / 0 not ok** (`regress-artifacts/ref1/`). This converts
  three previously-asserted claims into measured facts: the harness is sound (zero harness-artifact
  failures), the container/locale/configure set costs zero tests, and upstream genuinely DOES depend
  on the plan shapes and un-ORDER-BY'd row orders the port was getting wrong. Reference build and
  artifacts PRESERVED; rebuild recipe in FINAL-TAIL-NOTES.md §6.
- **ROOT CAUSE (8 of the 9 remaining failures were ONE defect)**: `MAXALIGN` serves two unrelated
  jobs. Allocator / C-struct / shmem alignment is genuinely 16 on purecap (capabilities); tuple and
  page *layout* alignment needs only the widest stored datum, `ALIGNOF_DOUBLE` = 8. Upstream may
  conflate them because configure.ac *requires* them equal; FIX A (29922b6b620) correctly broke that
  equality and fixed the `att_align_nominal` side but not the layout side. Result: `t_hoff` 32 vs 24
  and index data offset 16 vs 8 — **8 bytes on every heap and index tuple**, no fault of any kind.
  Measured against the reference: `tenk1` 371 vs 345 pages (+7.5%), `tenk1_thous_tenthous` 52 vs 30
  (+73%), `pg_cast` 3 vs 2, while `tenk1_hundred` is 11 in both because btree deduplication
  amortises the header away — the control that pins the cause to the header, not the keys.
- **Causation PROVEN, not inferred**: bloating the REFERENCE build's `tenk1` to 371 pages and its
  index to 58 via fillfactor + VACUUM FULL/REINDEX made it emit the port's "wrong" `create_index`
  plan byte-for-byte, including the identical cost `249.40..249.41`. Reference restored afterwards.
- **FIX**: new `TUPLE_ALIGNOF` / `TUPALIGN()` in `c.h` (textually MAXALIGN on every non-CHERI
  platform, so zero change elsewhere), applied to `t_hoff` (heaptuple.c x4, heaptoast.c x2,
  expandedrecord.c), `IndexInfoFindDataOffset`, the Max*/BT*/GIST* size limits, and every number
  *derived* from tuple layout: `HEAP_OVERHEAD_BYTES_PER_TUPLE` (the estimated-density input that
  drives every statistics-less table's row estimate, hence the join/merge/insert_conflict plans),
  `estimate_rel_size`, `relation_byte_size`, hashed-subplan and hash-entry sizing, and
  `TOAST_MAX_CHUNK_SIZE` (1988 -> upstream 1996). Probe-verified in the real purecap build: t_hoff 24,
  index offset 8, MaxHeapTupleSize 8160, GISTMaxIndexKeySize 2024, TOAST_MAX_CHUNK_SIZE 1996,
  MaxHeapTuplesPerPage 291 — all equal to upstream.
- **TYPALIGN_CAP (A's c75afb7c2ed) KEPT, fully working — deliberately not removed.** Tuple forming
  uses `TupleDescDataAlignby(tupdesc)` (max over the descriptor's `attalignby`), not `TUPALIGN()`
  blindly, so a cap-bearing tuple still gets `t_hoff = 32` and the capability still lands 16-aligned.
  That removes any need to prove where `internal`/`pg_ddl_command` materialise: the code is correct
  wherever they do. Index tuples are the one place a per-descriptor decision is impossible (readers
  have only `t_info`), so `index_create()` now REJECTS such a column explicitly.
  `MINIMAL_TUPLE_OFFSET` intentionally left on MAXIMUM_ALIGNOF (it is 0 on purecap, keeping the
  heap<->minimal offset a multiple of any attribute alignment).
- **7 TESTS FIXED**: opr_sanity, insert, insert_conflict, create_index, join, merge, tsearch.
  **ZERO regressions.** This OVERTURNS the previous RC5 "not fixable" classification: `insert` and
  `tsearch` were never unfixable — their constants shrank from the same conflation.
- **A coherence bug was introduced and caught by measurement**, then fixed (`fb6e522a59f`): with
  `BTMaxItemSize` on TUPALIGN (2704/2712 = upstream) a 2704-byte leaf index tuple was ACCEPTED while
  the pivot high key `_bt_truncate` must build for it is 2720 > 2712, and three such pivots need
  8224 > BLCKSZ — an INSERT that succeeds and a later REINDEX that fails. Page *item* placement is
  still MAXALIGN'd, so those two limits were restored to MAXALIGN (2688/2704). Verified coherent.
- **FINAL: 229 ok / 2 not ok / 231, CHERI faults = 0** (`regress-artifacts/final1/`), from a FULL
  `make distclean` + configure + make + make install rebuild (0 errors, 0 CHERI warnings; postgres,
  initdb, psql, regress.so all EF_AARCH64_CHERI_PURECAP) and a FRESH initdb. Goal metric 2.
- **TWO Known Limitations, both with a stated mechanism (FINAL-TAIL-NOTES.md §4a/§4b):**
  1. `type_sanity` — asserts `typbyval => typlen IN (1,2,4,8)` in test SQL. `internal` and
     `pg_ddl_command` are `typlen => SIZEOF_POINTER` = **16** on purecap. Passing needs either
     editing the test's closed list (prohibited) or declaring a `typlen` smaller than the value's
     real width, which would silently truncate a capability in `store_att_byval` — trading a loud
     failure for a silent one. Cannot pass; not a defect in the port.
  2. `vacuum` — needs 8-byte **page item** alignment (largest indexable btree value 2688 vs 2704).
     Cannot be done in `bufpage.c` alone: ~90 item-size sites across bufpage + nbtree/brin/gin/
     spgist/gist/hash/heap must move in the same commit while ~65 in WAL/SLRU/twophase/xlogreader
     must NOT, and a bufpage/AM mismatch surfaces as a silent same-page-update failure. Recorded as
     the single remaining lever, out of scope for this dispatch.
- **New anti-pattern candidate for Phase 8**: "MAXALIGN serves two unrelated jobs" — allocator
  alignment (16, holds capabilities) vs tuple/page layout alignment (8, never holds one). Conflating
  them produces **no si_code, no warning and no wrong answer**, only up to 73% on-disk bloat plus
  shifted query plans and shrunken size limits. Diagnosis requires a non-CHERI reference build; the
  giveaway is a heap whose page count grows while a *deduplicated* index on the same table does not.
  Caveat to document: accept-thresholds encoding "N items fit on a page" must use the alignment page
  items actually get (see the coherence bug above).

### [2026-07-30 14:30] supervisor — Phase 5 CLOSED at 229/231, 0 CHERI faults — USER DECISION
- FULL pg_regress scope ACHIEVED to its practical ceiling. Final measured state (dispatch C,
  `regress-artifacts/final1/`, full `make distclean` rebuild + FRESH initdb, tree clean at
  fb6e522a59f): **229 ok / 2 notok / 231, ZERO CHERI faults.** Goal metric 73 -> 11 -> 9 -> 2 -> 2.
- Page counts on the final cluster MATCH the non-CHERI reference build EXACTLY (tenk1 345,
  tenk1_thous_tenthous 30, pg_cast 2, tenk1_hundred 11) — direct confirmation the tuple-layout
  root cause is fully addressed, not merely masked.
- USER DECISION (2026-07-30, AskUserQuestion): **Finalize at 229/231.** The two remaining failures
  ship as documented Known Limitations rather than being chased. The user was presented with the
  alternative (take on the ~90-site page-item alignment change for `vacuum`) and declined it.
- KNOWN LIMITATION 1 — `type_sanity`: the test SQL hardcodes `typbyval => typlen IN (1,2,4,8)` and
  `typalign IN ('c','s','i','d')`. On purecap a pointer-sized by-value type has typlen 16 and
  TYPALIGN_CAP 'p'. Passing it would require editing the test (PROHIBITED) or declaring a typlen
  smaller than the value's real width — REJECTED ON MERIT because `store_att_byval` would then
  write 8 of 16 bytes and drop the capability tag SILENTLY. Upstream ships no variant file.
- KNOWN LIMITATION 2 — `vacuum`: needs 8-byte PAGE ITEM alignment. Raising `BTMaxItemSize` to
  upstream's 2704 was TRIED and produced an INCOHERENT state (an accepted INSERT whose page
  split/REINDEX must then fail: 3*2720 + 48 + 16 = 8224 > BLCKSZ) — strictly worse than rejecting
  the value up front, so it was deliberately restored to MAXALIGN (fb6e522a59f). Cost is
  correctness-neutral: largest indexable btree value 2688 vs 2704. The remaining lever is ~90
  sites across bufpage + 6 access methods with ~65 adjacent sites that must NOT move; a single
  misclassification yields SILENT on-disk corruption. Out of scope by user decision.
- TYPALIGN_CAP (c75afb7c2ed) KEPT and proven correct rather than removed: tuple forming uses
  `TupleDescDataAlignby()` (max over the descriptor's attalignby), so a cap-bearing tuple still
  gets t_hoff=32 and the capability still lands 16-aligned; `index_create()` rejects such a column
  outright since index readers have only `t_info`. No proof-of-a-negative was needed.
- Reference build PRESERVED at /tmp/pg-ref + /tmp/pgref-install (`regress-artifacts/ref1/` =
  231/231): the only ground truth on this machine for upstream page counts, plan shapes and
  incidental row orders. Rebuild recipe in FINAL-TAIL-NOTES.md §6.
- Scratch docs (NOT part of the recipe): CHERI-TAIL-NOTES.md (dispatch A),
  NONCHERI-FAILURE-CATEGORIES.md (dispatch B), FINAL-TAIL-NOTES.md (dispatch C).
- NEXT: Phase 5 scribe consolidation, then Phase 6 finalize (recipe regen: 231-test scope,
  metrics 229/231/0), Phase 7 docker validation, Phase 8 guide (new AP candidate: "MAXALIGN serves
  two unrelated jobs" + the corepc.py file-offset-vs-vaddr debugging lesson).

### [2026-07-30 15:00] scribe — Phase 5 (Test) consolidation — FULL pg_regress scope
- **Phase 5 (Test) completed — 229/231 tests passing, ZERO CHERI faults.** Goal metric
  73 -> 11 -> 9 -> 2 -> 2, closed at its practical ceiling by explicit user decision. Docs-only
  pass: no source, recipe, build, or header-metric changes.
- CONSOLIDATED the stale boot-milestone framing into the current full-pg_regress reality. Nothing
  deleted — superseded content is retained and explicitly LABELLED superseded, per the port-notes
  contract:
    * Title: "postgres-server ... (SERVER boot-milestone effort)" -> "postgres ... (FULL pg_regress
      scope)", matching the `projects/postgres/` deliverable name.
    * Project Info: scratch tree corrected from the stale `/workspace-pg-server/_work/postgres-server
      @ backend-ap40-wip` to **/workspace/_work/postgres-server @ `multiuser-push` HEAD fb6e522a59f**
      (verified clean, 21 commits past the pinned ref); scope rewritten to the 231-test suite; added
      the non-CHERI reference build as a first-class recorded artifact.
    * **Build Recipe: corrected `ac_cv_alignof_double=16` -> `=8`** and replaced the
      "MAXALIGN=16 forced via ac_cv_alignof_double=16" note with the three-axis explanation
      (MAXIMUM_ALIGNOF from `sizeof(void *)` in configure.ac 29922b6b620; TUPLE_ALIGNOF/TUPALIGN
      81027caeb90 + f7e74506878; BTMaxItemSize deliberately left on MAXALIGN fb6e522a59f). The
      recipe block now agrees with the committed `projects/postgres/build.sh`. This was the most
      load-bearing correction in this pass: the stale `=16` was the ROOT CAUSE of ~55 of the 71
      baseline failures, so leaving it in a prescriptive block would actively mislead a future port.
      Historical entries that quote `=16` as the FINDING under investigation (dispatch B RC1,
      dispatch A fix 1) were left untouched — accurate as history.
    * "Runtime frontier (resume point)" (stale `proc->sem`) -> "Runtime frontier: **NONE**", with
      the last CHERI fault of the port named (4332b33b091) and the 2 Known Limitations stated with
      their mechanisms.
    * TEST FRONTIER LEDGER: extended, not replaced. The 7 boot-milestone frontiers are now
      **PHASE A**; added **PHASE B** (8 multiuser frontiers, 2026-07-29) and **PHASE C** (8
      full-pg_regress root causes, 2026-07-30) with commit + AP + si_code per entry. Added a
      CURRENT STATE block at the top of the comment so the live state is readable without parsing
      history, and fenced the 2026-07-21 scope/isolation/goal-metric prose as SUPERSEDED HISTORY.
- NEW "Anti-Pattern Resolution Status" table added (this port-notes had no AP table to consolidate).
  All 16 guide APs this port exercised are **resolved**; **zero active/unresolved anti-patterns
  remain**. APs exercised this phase: AP04, AP12, AP16, AP39, AP40, AP50, AP59.
- TWO new Phase-8 guide candidates recorded, both with the diagnosis method that found them (that
  method is the transferable part): (a) "MAXALIGN serves two unrelated jobs, and CHERI splits them"
  — no si_code/warning/wrong answer, only <=73% bloat + shifted plans + shrunken limits; diagnosis
  REQUIRES a non-CHERI reference build; signature = heap page count grows while a DEDUPLICATED index
  on the same table does not; plus the accept-threshold caveat. (b) core-PC symbolization
  `vaddr = PC - load_bias` — the wrong formula yields an ELF file offset and symbolizes to a
  PLAUSIBLE BUT WRONG function (0x10000 delta on this binary), which is precisely why it silently
  misdirected earlier dispatches.
- **SHA reconciliation (discrepancy confirmed and corrected):** FINAL-TAIL-NOTES.md §4b/§5/§7 cited
  the BTMaxItemSize restore as `03deaa6a0d2`, but the branch carries it as `fb6e522a59f`.
  INVESTIGATED rather than assumed: `03deaa6a0d2` still exists as a dangling object with the SAME
  tree (637bbb6c4a6) and SAME parent (f7e74506878) as fb6e522a59f, committed 16 seconds earlier and
  reachable from NO branch — i.e. it is the pre-amend commit, superseded by an amend. Same content,
  orphaned identity. Corrected the three citations in FINAL-TAIL-NOTES.md to fb6e522a59f with a
  footnote recording the amend, so the provenance chain resolves against the real branch.
- Scratch tree VERIFIED clean and history NOT rewritten: `_work/postgres-server` @ `multiuser-push`
  HEAD fb6e522a59f, no modified tracked files (only gitignored *.log/*.md/*.sh/*.py/cores/
  regress-artifacts scratch). All 21 commits past the pinned ref carry descriptive `CHERI-WIP:`
  messages naming the AP id, the fix, and where applicable the frame + si_code — **confirmed
  adequate as-is; nothing amended.** Nothing from `_work/` staged to the monorepo.
- Recipe NOT committed (Phase 8 owns that); `guide/` NOT touched. Header fields owned by the
  supervisor (`test:`, `convergence`, all three `*_dispatches`) left untouched; header re-validated
  schema-valid.
- **FLAGGED FOR PHASE 6 (finalizer) — recipe metadata is now STALE against this scope:**
    * `project.yaml` metrics still describe the multiuser milestone: files_changed 83 /
      insertions 3458 / deletions 1325 and tests 33/33. Current scratch diff vs the pinned ref is
      **121 files, +4073/-1412** (source only), and the test scope is **229/231, 0 faults**.
      Deterministic regeneration is the finalizer's job — deliberately NOT hand-edited here.
    * `cherilinux.patch` predates the 10 Phase-C commits and must be regenerated.
    * `build.sh` (already `=8`, uncommitted) and `project.yaml` still carry SCOPE comments reading
      "server boot milestone" / multiuser; `test.sh` still runs the 33-stage / 19-test subset.
    * `project.yaml` `anti_patterns:` will need the APNN the Phase-8 guide-updater assigns to the
      "MAXALIGN serves two unrelated jobs" candidate (the ap-xref gate rejects unknown ids, so the
      guide row must land first).

## New Anti-Pattern Candidates (for guide, Phase 8) — ALL RESOLVED

**Status (2026-07-30, Phase 8 CLOSED): every candidate below is dispositioned. Nothing pending.**

| Candidate | Disposition |
|-----------|-------------|
| "MAXALIGN serves two unrelated jobs, and CHERI splits them" | **RESOLVED — assigned AP66** (`guide/src/ap-table.md` row + `## AP66:` section in `guide/src/anti-patterns-compile.md`); `project.yaml anti_patterns += AP66` |
| Core-PC symbolization (`vaddr = PC - load_bias`) | **RESOLVED — no APNN, by design.** A *tooling* lesson, recorded in `guide/src/debugging.md`. Not a source anti-pattern, so it gets no AP id |
| Per-test pg_regress harness (avoids the 96-test crash cascade) | **RESOLVED — no APNN, by design.** Tooling lesson in `guide/src/debugging.md` |
| BUFFERDESC / `SIZEOF_VOID_P==8` conditional | **RESOLVED — assigned AP59** (earlier Phase-8 pass) |
| AIO runtime handle / iovec re-derivation | **RESOLVED — assigned AP60** (earlier Phase-8 pass) |
| Flat argv/environ clobber for the process title (`ps_status`) | **RESOLVED — assigned AP65** (earlier Phase-8 pass) |
| Cross-TU debug instrumentation → phantom layout bugs | **RESOLVED — no APNN, by design.** Tooling lesson in `guide/src/debugging.md` |
| AP39 reinforcement (8-byte by-value types with a 16-byte `Datum`) | **RESOLVED — folded into the existing AP39/AP04 sections** with the `TYPALIGN_CAP` keep-decision |

The full candidate write-ups are retained below as the provenance for those assignments.

### From the FULL pg_regress phase (2026-07-30) — HIGHEST VALUE, add these first

- **"MAXALIGN serves two unrelated jobs, and CHERI splits them"** (**RESOLVED — assigned AP66 in
  Phase 8**, `guide/src/anti-patterns-compile.md` + `ap-table.md`; provenance:
  `_work/postgres-server/FINAL-TAIL-NOTES.md`, commits 81027caeb90 / f7e74506878 / fb6e522a59f).
  A codebase's single `MAXALIGN` covers two axes that are equal on every non-CHERI platform and
  are NOT equal on purecap:
    * **allocator / C-struct / shmem alignment** — must cover a 16-byte capability → 16;
    * **tuple and page LAYOUT alignment** — need only cover the widest *stored datum* → 8.
  Upstream conflates them because `configure` *requires* them equal (PostgreSQL's configure.ac
  even warns about the coupling). A purecap port NECESSARILY breaks that equality, and from that
  moment every layout site still spelled `MAXALIGN` silently OVER-aligns.
  **Failure mode is the reason this is worth a guide entry: there is NO fault of any kind** — no
  si_code, no compiler warning, and no wrong answer. The only symptoms are up to **73% on-disk
  bloat** and, downstream of the resulting page counts, **different query plans** and **shrunken
  size limits**. It is invisible to every gate a port normally trusts.
  **Diagnosis REQUIRES a non-CHERI reference build of the same source** — there is no way to know
  a page count is "wrong" without upstream's number. The giveaway signature: a relation whose page
  count grows while a **DEDUPLICATED index on the same table does not** (measured here: `tenk1`
  345 → 371, but `tenk1_hundred` 11 → 11, because btree deduplication amortises the per-tuple
  header away). That control pins the cost to the per-tuple HEADER rather than to the keys.
  Causation was then PROVEN, not inferred: bloating the reference build's `tenk1` to 371 pages via
  fillfactor + VACUUM FULL/REINDEX made it emit the port's "wrong" plan byte-for-byte, cost
  `249.40..249.41` included.
  Fix shape: introduce a distinct `TUPLE_ALIGNOF`/`TUPALIGN()` (textually the old macro on
  non-CHERI platforms, so zero change elsewhere) and apply it to tuple/page layout AND to every
  number *derived* from tuple layout — per-tuple overhead used in row estimates, `estimate_rel_size`,
  relation byte size, hash/subplan sizing, TOAST chunk size, and the Max*/index-AM size limits.
  **Caveat that MUST be documented with it:** an accept-threshold encoding "N items fit on a page"
  must use the alignment page items ACTUALLY get, not the new layout alignment — otherwise you
  trade a rejected INSERT for an unbuildable index (the coherence bug caught here by measurement,
  §4b of FINAL-TAIL-NOTES.md, restored in fb6e522a59f).

- **Core-PC symbolization: `vaddr = PC - load_bias`, never `addr - map_start + file_offset`**
  (**RESOLVED in Phase 8 — recorded as a tooling lesson in `guide/src/debugging.md`; NO APNN, by
  design**, because it is a *debugging* pitfall, not a source anti-pattern, and an APNN row would
  misfile it among code-level patterns. Provenance:
  `_work/postgres-server/CHERI-TAIL-NOTES.md`; `corepc.py` in the scratch tree is the fixed tool).
  To symbolize a program counter from a core dump, convert with **`vaddr = PC - load_bias`**, where
  `load_bias` is the address of the first binary `NT_FILE` mapping with `fofs == 0`. The natural-looking
  `addr - map_start + file_offset` yields an **ELF FILE OFFSET**, which is NOT a virtual address and
  must never be handed to a symbolizer. The two differ whenever a LOAD segment's `Offset` and
  `VirtAddr` are not congruent: on this binary the exec LOAD segment has `Offset 0x48e6e0` vs
  `VirtAddr 0x49e6e0` — a **0x10000 delta**.
  **Why it earns a guide entry: the wrong conversion does not fail loudly — it symbolizes to a
  PLAUSIBLE BUT WRONG function.** Here it reported `array_cat` instead of `fetch_att`, and
  `brin_bloom_get_ndistinct` instead of `detoast_attr` — both believable neighbours in a
  TOAST/array fault, which is exactly why the error survived. This silently misdirected earlier
  dispatches of this port; frames quoted by dispatches before 2026-07-30 should be re-resolved.
  Guidance to record: print `load_bias` explicitly, label any file offset "NOT a vaddr", and
  sanity-check a resolved frame against an independent signal (a checkpoint bisection, a
  deterministic log boundary, or a second fault at the same site) before acting on it.

### From the Phase-4/5 AP40 offset-from-base tail (earlier phases)
Propose adding in Phase 8 as new APNN rows (append-only) once the guide-updater assigns ids.
NOTE: the first two below were already assigned ids in earlier Phase-8 passes — BUFFERDESC/
`SIZEOF_VOID_P==8` became **AP59** and the AIO runtime handle/iovec pattern became **AP60**; the
ps_status pattern became **AP65**. Retained here as provenance for those assignments:
- **BUFFERDESC_PAD_TO_SIZE / `SIZEOF_VOID_P==8` conditional** — struct-padding macros that assume
  `sizeof(void*)==8` (or hard-code 8 in a "pad to size" computation) under-size a struct once a
  pointer field becomes a 16-byte capability, corrupting subsequent field layout / lock state.
  Fix: make the pad computation capability-width-aware; never assume `sizeof(void*)==8`. Related
  to AP04 (pointer-in-8-byte-field) but manifests as a *layout/padding* bug, not a store.
- **AIO runtime handle / iovec offset-from-base re-derivation** — beyond the shmem-init dclist
  heads (already-covered AP40), the *runtime* AIO path stores live `PgAioHandle*` capabilities and
  iovec base pointers into the shmem-resident `PgAioBackend`. Must store an index/offset and
  re-derive the pointer from a process-local base at use time (same mechanism as AP40, but a
  distinct runtime-handout site worth calling out).
- **Cross-TU debug instrumentation causing phantom layout bugs (build-artifact lesson)** — NOT a
  CHERI anti-pattern in the source, but a diagnosis pitfall worth a guide note: repeated
  incremental rebuilds with cross-translation-unit debug instrumentation produced a phantom
  "stuck spinlock" PANIC and a 0x8a0-vs-0x8a8 pgstat offset mismatch that VANISHED on a clean
  `make clean` rebuild. Lesson: re-measure suspected layout/ABI bugs on a clean tree before
  chasing them as real capability faults.
- **AP39 (existing) reinforcement** — accept 8-byte by-value scalar types where `Datum` is a
  16-byte capability; confirmed load-bearing for the postgres backend. Cross-reference this port
  as a concrete example under the existing AP39 section.
- **Flat argv/environ clobber for the process title (ps_status)** — NEW pattern from the multiuser
  frontier (commit 53ec6f27286). The `PS_USE_CLOBBER_ARGV` technique treats argv+environ as one
  contiguous flat region, sets `ps_buffer = argv[0]`, and writes a title spanning the whole block
  through argv[0]'s capability. On CHERI/musl argv[0] is bounded to its OWN string, so the write
  traps 0xc CHERIBNDERR in every forked child. Fix: on `__CHERI_PURE_CAPABILITY__` select the
  upstream-supported `PS_USE_NONE` mode (ps title is cosmetic; bounds are monotonic so argv[0]
  cannot be widened). Distinct from AP40 (shmem store, 0xd) and AP58 — a process-local argv-bounds
  issue. Phase-8 guide-updater assigns its APNN; the scribe then adds it to project.yaml.

### [2026-07-30 14:45] validator — Phase 7 (Validate) — VALIDATION_VERDICT: SUCCESS
- `docker build` of the COMMITTED `projects/postgres/Dockerfile` on the lean `cheri-linux` base —
  the exact artifact that ships — with `--no-cache` and the base digest pinned. All four gated
  steps PASSED: **schema, ap-xref, build, test**.
- BUILD: `build_rc=0` in **6m06s**. The in-container flow (clone upstream @ pinned ref
  f5cc81719e6 → `git apply cherilinux.patch` → `build.sh`) succeeded end-to-end, so the patch
  applies cleanly from a fresh clone, not just in the scratch tree. **25/25 artifacts verified
  `EF_AARCH64_CHERI_PURECAP`** (server `postgres`/`initdb` + `libpq.so` + 22 client tools);
  **0 CHERI warnings**; no suppression flags.
- TEST: `test_rc=0` in **5m13s**, **GATE: PASS**. Full 231-test pg_regress suite plus the 4
  multiuser server stages and 10 client smoke stages = **243/245 gated stages, ZERO CHERI faults**.
- **XFAIL set equality held in BOTH directions** — exactly `type_sanity` and `vacuum` failed, and
  nothing else did. This is the check that matters: an XFAIL list that only asserts "these may
  fail" would silently absorb a new regression, and a list that only asserts "these do fail" would
  not notice one of them starting to pass. Both directions were asserted.
- `validate-port.sh postgres` → `valid` (rc 0). No fixes applied (validation-only dispatch); no
  source, recipe, or header changes.
- **TESTING LESSON (a real trap the validator caught — record it for future passes):**
  `projects/postgres/validate-*.log` are NOT truncated until the *test* step begins. So a
  **build-phase failure leaves the PREVIOUS run's green test log in place**, and any monitor that
  replays the file from the start will report a **false SUCCESS** for a run that never tested
  anything. It was caught two ways: an **mtime check** on the log versus the run's start time, and
  a grep for the string `19 core-datatype tests`, which exists only in the OLD multiuser-milestone
  test.sh and not in the current one — i.e. the "passing" log was provably from a superseded
  script. **Future validation passes must gate on content written AFTER `BUILD_START`**, never on
  the file as a whole, and must treat log mtime as part of the evidence rather than assuming a
  present log belongs to the current run.

### [2026-07-30] guide-updater — Phase 8 (Guide)
- **NEW AP66 assigned** (atomically via `reserve-ap.sh`; placeholder row filled, no gaps):
  "MAXALIGN serves two unrelated jobs, and CHERI splits them" — allocator / C-struct / shmem
  alignment must cover a 16-byte capability, but tuple and page LAYOUT alignment need only cover
  the widest STORED datum (`ALIGNOF_DOUBLE` = 8). Section added to
  `guide/src/anti-patterns-compile.md` + row in `guide/src/ap-table.md`. Covers: SIGNAL = **none**
  (no `si_code`, no warning, no wrong answer — only ~7% heap / up to 73% index on-disk bloat that
  surfaces as changed query plans via `estimate_rel_size`); the DIAGNOSIS technique (non-CHERI
  reference build of the same ref through the identical harness; the deduplicated-index control
  `tenk1` 345→371 vs `tenk1_hundred` 11→11; causation PROVEN by bloating the reference build to
  reproduce the port's plan byte-for-byte incl. cost `249.40..249.41`); the FIX
  (`TUPLE_ALIGNOF`/`TUPALIGN()` plus everything DERIVED from tuple layout); and the CRITICAL
  CAVEAT (accept-thresholds must use the alignment page items ACTUALLY get — the `BTMaxItemSize`
  attempt traded a rejected INSERT for an unbuildable index, ~90 item-size sites vs ~65 that must
  not move). Cross-referenced to AP59 and AP42.
- **AP59 updated** with this port's sharpest landmark: `ac_cv_alignof_double=16` was both
  unnecessary (`MAXIMUM_ALIGNOF` already 16 via `ALIGNOF_PG_INT128_TYPE`) and actively wrong
  (`ALIGNOF_DOUBLE` doubles as the `TYPALIGN_DOUBLE` storage alignment), with the field-by-field
  `Form_pg_sequence` table, the ~55-of-71 attribution, the silent-wrong-answer signal and why it
  survived the boot + multiuser milestones, upstream's own `configure.ac` warning, the correct
  derivation from `sizeof(void *)`, and the general lesson that **a port's own accumulated
  build-config workarounds deserve periodic re-audit**. Noted that fixing AP59's landmark is what
  CREATES AP66, so both must be planned as one change.
- **AP39/AP04 updated**: `TYPALIGN_CAP 'p'` was **KEPT**, with the no-proof-of-a-negative safety
  argument (`TupleDescDataAlignby()` → `t_hoff = 32` wherever a cap-bearing tuple materialises;
  `index_create()` rejects such a column outright) and the rejected alternative (a `typlen`
  narrower than the value's real width would make `store_att_byval` truncate a capability
  SILENTLY). Also recorded the `-O0`+opaque-barrier probe result: on Morello an unaligned
  capability store raises **SIGBUS**, it is not a silent tag strip.
- **`guide/src/debugging.md`**: two new tooling lessons — (a) core-dump PC resolution
  `vaddr = PC - load_bias` (load_bias = first binary NT_FILE mapping with `fofs == 0`);
  `addr - map_start + file_offset` is an ELF **file offset**, and this binary's 0x10000
  Offset-vs-VirtAddr delta made frames symbolize to plausible-but-wrong functions, with the
  worked example table and the rule that a plausible symbol name is not evidence of a correct
  resolution — cross-referenced to the phantom-layout/incremental-rebuild lesson as the same
  "the tool lied to you" class; (b) the per-test harness technique (`make installcheck` 64/231 vs
  a true 160/231 — a 96-test cascade artifact) plus the non-CHERI reference-build corollary.
- **`guide/src/project-notes.md`**: added the full-pg_regress row to Port Difficulty Comparison
  (121 files, +4073/-1412, Extreme, 229/231 + 243/245 stages, 0 faults) and marked the multiuser
  row SUPERSEDED (kept, not deleted); added a full "PostgreSQL REL_18_4 FULL pg_regress suite"
  lessons subsection (reference build, AP66, the AP59 build-config re-audit lesson, per-test
  harness, core-PC symbolization, both Known Limitations, and 4 reusable lessons).
- **`projects/postgres/project.yaml`**: `anti_patterns += AP66` (id assigned first, so the ap-xref
  gate passes). **Metric reconciliation** to the STAGE convention so the prior milestone's 33/33
  stays comparable: `tests_passing: 229 → 243`, `tests_total: 231 → 245`, `cheri_faults: 0`
  unchanged, with a comment giving the exact composition (4 multiuser server + 231 pg_regress
  [229 pass + 2 documented XFAIL] + 10 client smoke = 245 / 243) and stating BOTH numbers so the
  229/231 pg_regress headline is not hidden. `files_changed: 121`, `insertions: 4073`,
  `deletions: 1412` UNCHANGED (verified against `git diff --numstat`); `status: wip` UNCHANGED
  (only CI earns `ported`). `validate-port.sh postgres` = `valid`;
  `check_ap_table.py` = OK, 66 anti-patterns, contiguous AP01..AP66, table == chapters.
- **Dependencies: NO new dependencies.** All optional features are disabled at configure time
  (`--without-icu/readline/zlib/perl/python/tcl/llvm`), so the server builds against only the
  musl sysroot. `projects/postgres/Dockerfile` confirmed to add no external purecap deps (its
  only additions are the pinned clone, `git apply`, `build.sh`, the purecap ELF re-assert and an
  unprivileged `pgtest` user). No `infra/` files touched. **No Infra Suggestions recorded.**
- Bumped `guide/VERSION` 1.0.32 → 1.0.33. Did NOT commit — the Phase-8 scribe owns the commits.

### [2026-07-30 15:30] scribe — Phase 8 (FINAL documentation + delivery pass)
- **Phase 8 completed — CHERI purecap PostgreSQL FULL-pg_regress port finalized.** 121 files
  modified (+4073/-1412), **all anti-patterns this port exercised resolved (17/17 guide ids:
  AP02 AP04 AP12 AP16 AP22 AP39 AP40 AP41 AP42 AP46 AP49 AP50 AP58 AP59 AP60 AP65 AP66)**, zero
  active/unresolved patterns and **zero remaining Phase-8 candidates**.
- **HEADER RECONCILED TO A SINGLE CONVENTION (the load-bearing fix this pass).** The header
  `test:` object read the pg_regress-only figures `{229, 231, 0}` while the guide-updater had
  already moved `project.yaml metrics` to the STAGE convention `{243, 245, 0}`. Since the finalizer
  copies the header verbatim into project.yaml, leaving them different would guarantee a future
  divergence the next time either is regenerated. Header set to **`test: {passing: 243, total: 245,
  faults: 0}`** with a comment giving the composition (4 multiuser server + 231 pg_regress
  [229 pass + 2 documented XFAIL] + 10 client smoke). The **229 ok / 2 notok / 231 pg_regress
  headline is preserved in prose** — in the CURRENT STATE block, the Project Info scope line and
  the Known Limitations — so the stage number never hides it. `convergence.test.series` left as the
  supervisor-owned pg_regress goal metric (unchanged).
- Terminal header state set: `phase: "Phase 8 (Guide)"`, `status: "completed"`,
  `test_status: "success"`, `last_agent: "scribe"`. Re-validated schema-valid
  (`validate-port.sh --file` → `valid`, rc 0). All three `*_dispatches` counters and the
  `convergence`/`build` objects are supervisor-owned and were **left untouched**.
- Final cleanup pass: **no placeholder text anywhere** (no TODO/TBD/FIXME); all tables
  well-formed; framing throughout matches the DELIVERED full-pg_regress scope. Nothing deleted —
  superseded content (boot milestone, multiuser milestone, the 2026-07-21 scope/isolation prose)
  is retained and explicitly labelled SUPERSEDED, per the port-notes contract.
- "New Anti-Pattern Candidates" section **dispositioned and marked ALL RESOLVED** with a summary
  table: the MAXALIGN split → **AP66**; BUFFERDESC/`SIZEOF_VOID_P==8` → AP59; AIO runtime
  handle/iovec → AP60; `ps_status` argv clobber → AP65; AP39 reinforcement folded into AP39/AP04.
  The three **tooling** lessons (core-PC symbolization `vaddr = PC - load_bias`, the per-test
  pg_regress harness, cross-TU instrumentation → phantom layout bugs) are marked **RESOLVED with
  NO APNN by design** — they live in `guide/src/debugging.md` because they are diagnosis pitfalls,
  not source anti-patterns, and an APNN row would misfile them. The full write-ups are retained
  below the table as the provenance for those assignments.
- Added the **Phase 7 validation result** (VALIDATION_VERDICT: SUCCESS — all four steps,
  build_rc=0 / 6m06s / 25 purecap artifacts / 0 warnings, test_rc=0 / 5m13s / GATE: PASS,
  XFAIL set equality in both directions) and the **stale-validate-log testing lesson** to the
  Session Log as their own entry.
- STEP 1: committed the recipe — **`projects/postgres/` ONLY** (Dockerfile, PATCHES.md,
  SHMEM-INVENTORY.md, AP58-REPROBE.md, build.sh, test.sh, cherilinux.patch, project.yaml,
  port-notes.md), one commit, `--author="CHERI-PIT <noreply@sift.net>"`, DCO `-s`. Tagged
  **ports-v1.0.33**.
- STEP 2: committed **`guide/` ONLY** (VERSION 1.0.33, AP66, the AP59 landmark, AP39/AP04 update,
  two debugging.md tooling lessons, project-notes.md rows) as a SEPARATE commit, same author + `-s`.
  Tagged **guide-v1.0.33**. `guide/src/.ap-table.lock` NOT staged.
- **STAGING DISCIPLINE (explicit, because the repo had unrelated in-flight work):** every path was
  staged EXPLICITLY — no `git add -A`, no `git commit -a`, ever. Deliberately EXCLUDED and verified
  absent from both commits: `projects/ruby/{port-notes.md,project.yaml,test.sh}` (another port's
  in-flight work), `docs/port-quality-audit-2026-07-30.md`, `plans/`, `guide/src/.ap-table.lock`,
  and the gitignored `projects/postgres/validate-{build,test}.log` (confirmed ignored via
  `git check-ignore`, not assumed). Nothing from the gitignored `_work/` scratch tree was staged.
- Scratch tree history NOT rewritten and NOT committed to the monorepo: `_work/postgres-server` @
  `multiuser-push` HEAD fb6e522a59f, clean, 21 descriptive `CHERI-WIP:` commits past the pinned
  ref — reviewed and **confirmed adequate as-is; nothing amended**. The scratch analysis docs
  (CHERI-TAIL-NOTES.md, NONCHERI-FAILURE-CATEGORIES.md, FINAL-TAIL-NOTES.md, MULTIUSER-NOTES.md)
  remain gitignored provenance; their content was distilled into PATCHES.md for delivery.
- **`status: wip` is CORRECT and intentional.** The Phase-7 docker validation is advisory
  fast-feedback only; only CI (`.github/workflows/validate-port.yml`) on the self-hosted `morello`
  runner earns `ported` and records the tamper-evident `validation` block.
