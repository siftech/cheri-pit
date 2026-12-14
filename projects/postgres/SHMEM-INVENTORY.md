# Remaining shmem pointer-store sites (static sweep, 2026-07-21)

Read-only inventory of raw pointers still STORED into shmem-resident structs (must become
AP40 offset-from-base). Most subsystems were already converted by the prior whole-subsystem
work or are index/handle-based and safe. Verify at each initdb measure — this sweep reads
excerpts and may miss a site; the initdb bootstrap fault is the authoritative signal.

## REMAINING — needs conversion
### TwoPhase (src/backend/access/transam/twophase.c, twophase.h) — ON BOOTSTRAP CRITICAL PATH
- `GlobalTransactionData.next` (GlobalTransaction = GlobalTransactionData*) — intra-segment list.
  Producer twophase.c:279-280,408,644; consumer :401,407-408,644.
- `TwoPhaseStateData.freeGXacts` (GlobalTransaction) — intra-segment. Producer :266,280,408,645; consumer :401-408,675.
- `TwoPhaseStateData.prepXacts[]` (GlobalTransaction[]) — array of intra-segment ptrs. Producer :416,2551; consumer :388-416,568,637-641,823,864.

### PgStat (src/backend/utils/activity/pgstat_shmem.c, pgstat_internal.h)
- `PgStat_ShmemControl.raw_dsa_area` (void*) — points into same shmem block. Producer pgstat_shmem.c:181.

## IN PROGRESS
- autovacuum.c (AutoVacuumShmemInit) — uncommitted partial conversion (sh_ptr/sh_dlist/sh_dclist).

## VERIFIED SAFE / ALREADY CONVERTED (excerpt sweep)
dynahash, SLRU (CLOG/subtrans/multixact/commit_ts — no shmem ptr fields), shmem index,
predicate.c, syncrep, lock mgr, proc array + PGPROC, deadlock, proc->sem, backend_status,
SISeg.pgprocnos; XLogCtl (pages_off/xlblocks_off already offset), WalSnd (sh_dlist),
WalRcv/Checkpointer/ReplicationSlot (ConditionVariable = proclist indices), PMSignal
(sig_atomic_t/enum only), ProcSignal (ConditionVariable indices), BackgroundWorker (Datum/simple),
ApplyLauncher (DSA/dshash handles), ReplicationStateCtl.states[] (embedded flexible array),
replication origin.

## COUNT: ~2 subsystems + autovacuum, ~4 raw-pointer fields remaining (per this sweep).
