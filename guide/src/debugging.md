# Debugging Workflow

Step-by-step debugging for CHERI purecap runtime faults.

---

## Step 1: Build and Identify Compile Errors

Start with `-Wno-error` + CHERI warning flags to see all warnings. Common warnings:
- `format specifies type 'unsigned long' but argument has type 'unsigned __intcap'` → use `%p` or `%tx`
- `cast from provenance-free integer type to pointer type` → need capability derivation
- `incompatible pointer types` → pointer size mismatches
- `inefficient capability load/store to underaligned destination`
  (`-Wcheri-inefficient`) → **not a perf hint**. Treat as candidate
  AP46/AP49: align the destination, use `__builtin_assume_aligned`
  if provably aligned at runtime, or replace typed store/load with
  `memcpy` (accepting tag-strip if writing into a serialisation buffer).
- `expected expression` / `expected ';'` near a `pthread_t` /
  `pthread_key_t` declaration on musl → likely **parameter-name
  shadowing**. The inner local shadows a same-named function
  parameter (commonly `self`, `time`, `index`, `wait`); the musl
  header chain injects macros that collide. Rename the inner local.
  Seen in CPython `Modules/timemodule.c`.

## Step 2: Run and Interpret Crashes

```sh
# Get signal information (-f traces ALL threads, essential for multi-threaded)
strace -f -e trace=none -o /tmp/trace.log ./program 2>&1
grep "SIGSEGV" /tmp/trace.log
```

**Always use `-f`** — without it, CHERI faults in worker threads are invisible.

### Interpret `si_code`:
- **`0xa` (CHERITAG):** Pointer lost its tag. Look for: union type-punning, kernel data paths, integer reconstruction, MAP_SHARED stores, custom byte-copy.
- **`0xc` (CHERIBNDERR):** Accessing outside bounds. Look for: sub-object bounds, buffer overruns, struct layout changes (8→16 byte pointers).
- **`0xd` (CHERIPERM):** Capability lacks permission. Look for: MAP_SHARED writes of pointer data, execute permission issues.

> **strace renders some `si_code` values SYMBOLICALLY, not as hex — a
> hex-only fault gate silently misses them.** On the CHERI-Linux/Morello
> host, strace prints `0xa` (CHERITAG) as **`si_code=SEGV_CPERR`** while
> `0xc` (CHERIBNDERR) and `0xd` (CHERIPERM) still print as hex
> `si_code=0xc`/`0xd` (nginx 1.30.2 full-port, measured). A gate matching
> only `si_code=0x[abcd]` therefore misses the single most common CHERI
> fault — tag violations — which in a respawn-tolerant daemon (master
> restarts the worker, the smoke driver still exits 0) is a silent
> false-negative pass. **Harden the regex to match both forms:**
> `si_code=0x[abcd]|si_code=SEGV_C[A-Z]+ERR`. `SEGV_C[A-Z]+ERR` covers
> `SEGV_CPERR`/`SEGV_CAPTAGERR`/`SEGV_CAPSEALEDERR`/`SEGV_CAPBOUNDSERR`
> and cannot match the non-CHERI `SEGV_MAPERR`/`SEGV_ACCERR` (those begin
> `SEGV_M`/`SEGV_A`). The change only ADDS matches (hex preserved) so it
> can never create a false negative on a hex-rendering host.

**Second confirmation (zstd v1.5.7 reopen).** The symbolic-rendering hazard
recurred on an unrelated project: the original zstd `test.sh` counted faults
with a numeric-only `si_code=0x[abcd]` regex, so the `zstd --max` capability
fault — which this host renders as **`SEGV_CPERR`** (AP80) — was a HOLLOW GATE
that reported `0 faults` while a real fault went by. A whole-suite gate with
the broadened regex caught it. **A capability-fault gate must match BOTH
forms, and also count SIGBUS capability-alignment faults** — the complete
pattern a shipped `test.sh` should encode is:
```
SIGSEGV .*(si_code=0x[abcd]|SEGV_CPERR|SEGV_CHERI)   # tag/bounds/perm/seal
SIGBUS  .*BUS_ADRALN                                 # 16-byte cap misalignment
```
Match the first anchored on `SIGSEGV` and the second on `SIGBUS`, sum both,
and fail the gate on a nonzero total. A gate that omits either form, or that
traces only a smoke driver instead of every enabled path, is vacuous (see the
whole-suite-coverage rules below).

**Third confirmation (ArduPilot Copter-4.6.3 reopen — a C++ project).** The same
symbolic-rendering hazard sank a third, unrelated port's gate. ArduPilot's `test.sh`
`FAULT_RE` matched only the numeric `si_code=0x[a-d]` form, so the first honest
full-suite run reported `unit-suite=0 faults` **while `test_ring_buffer` was actually
`SEGV_CPERR`-crashing mid-run** (the AP43/AP87 uninitialised-operator-new fault). The
numeric-only matcher was blind to every CHERITAG on this host, exactly as on nginx and
zstd — this is a CROSS-PROJECT platform fact, not a per-project quirk, so **audit every
existing port's fault gate for a numeric-only regex.** After broadening the matcher to
`SEGV_CPERR|SEGV_CHERI[A-Z]*|si_code=0x[a-d]|BUS_ADRALN`, the gate caught the real
fault; the 0-fault result is only trustworthy *after* that fix. ArduPilot's final
shipped `FAULT_RE` matches `SEGV_CPERR` + `SEGV_CHERI*` + numeric `0x[a-d]` +
`BUS_ADRALN`.

**Fourth confirmation (libxml2 2.15.3 reopen).** The same numeric-only regex sank a
**fourth** unrelated port — and here it was the *single* defect that let a hollow port
ship. The prior libxml2 `test.sh` counted faults with `si_code=0x[abcd]` only, so the
`_Thread_local xmlGlobalState` TLS-aggregate fault (AP84/AP54), which this host renders
as `SIGSEGV si_code=SEGV_CPERR si_addr=NULL`, was completely invisible: the gate reported
`0 faults` while the shared-library parser crashed before emitting any output. (The hollow
port never even triggered it, because it also reduced scope to a static `TLS=OFF` build —
but had the real full build been run under that regex, the gate would still have passed the
crash silently.) Broadening to `si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|BUS_ADRALN` surfaced the
fault; with the globals.c USE_TLS purecap gate applied, the full 11-binary suite + W3C
runxmlconf ran 7632/7632, 0 faults. This is now a **four-project** platform fact (nginx,
zstd, ArduPilot, libxml2): the numeric-only matcher is blind to every CHERITAG on this
host — audit every port's fault gate for it.

- **SIGSEGV with no `si_code=0x[acd]`:** Not a CHERI fault — typically
  a raw pthread stack overflow. Under CHERI + musl the default pthread
  stack (~128 KB) is easily overrun once every pointer on the stack
  doubles in size. Fix via `pthread_attr_setstacksize()` (see AP14 —
  512 KB to 1 MiB recommended for crypto/TLS workloads). wolfSSL
  `testsuite/testsuite.test` hit this.
- **EFAULT (`errno`, no `si_code` at all):** Not a CHERI fault. A
  blocking pointer-taking syscall (`poll`/`ppoll`/etc.) that returns
  EFAULT on a *provably-valid* capability in a multithreaded daemon is
  the Morello kernel syscall-restart artifact (see AP51). strace tell:
  the `ERESTARTNOHAND → EFAULT → success` triple on the **same** pointer
  argument after an async signal. Confirm by validating the capability
  at the EFAULT instant (`__builtin_cheri_tag_get` + bounds covering the
  buffer + `PERMIT_LOAD`); retry like EINTR only when it validates — a
  blind retry would mask a real defect. PX4-Autopilot `px4_daemon`.

## Step 3: Use GDB to Inspect Capabilities

**Batch mode (recommended for multi-threaded):**
```sh
/morello/gdb/bin/gdb -batch \
  -ex "handle SIG33 nostop noprint pass" \
  -ex "handle SIG34 nostop noprint pass" \
  -ex "set confirm off" \
  -ex "run" \
  -ex "bt 20" \
  -ex "info reg c0 c1 c2 c3 c4 c5" \
  -ex "frame 1" \
  -ex "info locals" \
  --args ./your-binary
```

**Interactive:**
```sh
timeout 60 /morello/gdb/bin/gdb --args ./your-binary
(gdb) handle SIG33 nostop noprint pass
(gdb) handle SIG34 nostop noprint pass
(gdb) run
```

### Inspecting capabilities:
```
(gdb) print ptr
$1 = (void *) 0x40800000 [rwRW,0x40800000-0x40801000]

(gdb) print $c0        # capability register
(gdb) info registers   # all capability registers with tags
```

Display format: `address [permissions, lower_bound-upper_bound]`
- Permissions: `r`=read, `w`=write, `R`=load-cap, `W`=store-cap, `x`=execute
- If register shows `<invalid>` or tag=0 → capability lost provenance (CHERITAG confirmed)

### Common GDB workflows:

1. **SEGV_CHERITAG:** Break before crash, inspect faulting pointer. If tag=0, trace backward to find corruption point (union write? kernel IPC? integer cast?).
2. **SEGV_CHERIBNDERR:** Print capability to see bounds, check if access address falls outside.
3. **SEGV_CHERIPERM:** Check if memory region has `W` (store-cap) permission. Common: MAP_SHARED.

### Resolve crash addresses:
```sh
/morello/llvm/bin/llvm-addr2line -e ./your-binary 0x<crash_pc>
/morello/llvm/bin/llvm-symbolizer -e ./your-binary 0x<crash_pc>
```

### Resolving a CORE DUMP's faulting PC: `vaddr = PC - load_bias`

For a PIE binary the PC recorded in a core's `NT_PRSTATUS` is a
*runtime* address. `llvm-symbolizer` wants a **virtual address**, so the
only correct arithmetic is

```
load_bias = start address of the FIRST NT_FILE mapping of the binary
            whose file offset (fofs) is 0
vaddr     = core_PC - load_bias

/morello/llvm/bin/llvm-symbolizer --obj=<binary> --inlines <vaddr>
```

**The trap:** computing `addr - map_start + file_offset` (the natural
thing to write when you are already walking `NT_FILE`) yields an ELF
**file offset**, which is *not* a vaddr. On the PostgreSQL REL_18_4
purecap `postgres` binary the exec `LOAD` segment has
`Offset 0x48e6e0` vs `VirtAddr 0x49e6e0` — a **0x10000 delta** — so
every frame resolved that way is off by 0x10000 and symbolizes to a
**plausible but wrong** function. It does not error; it lies
convincingly, and it silently misdirected several dispatches of that
port:

| core PC | wrong (file-offset) | correct vaddr | real frame |
|---|---|---|---|
| `0xaaaaaf9a6814` | `0xb66814` → `array_cat` | `0xb76814` | `fetch_att` tupmacs.h:64 |
| `0xaaaaaf99d8cd` | `0xb5d8cd` → `has_type_privilege_name_name` | `0xb6d8cd` | `array_iter_next` arrayaccess.h:101 |
| `0xaaaaaf2e3e4c` | `0x4a3e4c` → `brin_bloom_get_ndistinct` | `0x4b3e4c` | `detoast_attr` detoast.c:118 |

**Rule: a plausible symbol name is not evidence of a correct
resolution.** Sanity-check every core-derived frame — does the named
function plausibly appear in this call path, and does the LR resolve to
its caller? If a symbolizer script is used, have it print the load bias
and the raw file offset *labelled as not a vaddr*, and re-resolve any
frame quoted from a run predating the fix. This is the same class of
hazard as the phantom layout bugs from incremental rebuilds (Step 4
below): **the tool lied to you, confidently and without erroring** — in
both cases the defence is to re-derive the measurement by an independent
route before spending a dispatch on the conclusion.

### Known GDB issues on Morello:
- DWARF bug with CHERI function arguments: use `info locals` instead of `info args`
- Stops on SIG33/SIG34 (NPTL threading) — always add `handle` commands
- Batch mode more reliable than interactive for multi-threaded programs

## Step 4: Fallback Approaches

When GDB hangs or is unavailable:
- `write(2, "checkpoint N\n", 14);` — signal-safe debug output
- `fprintf(stderr, ...)` — unbuffered
- Binary search: place prints before/after suspect code
- `strace -f` to identify which thread and si_code

### Beware cross-TU debug instrumentation (phantom layout bugs)

Adding debug fields or prints that change a struct's size/layout in a
**shared header**, then rebuilding **incrementally**, leaves some
translation units compiled against the old layout and others against
the new one. The resulting cross-TU offset disagreement presents *as*
a real layout/ABI bug — a "stuck spinlock", a garbage lock word, or a
struct-offset mismatch — when nothing is actually wrong with the code.

In the PostgreSQL REL_18_4 server port this manifested as a bogus
`0x8a0`-vs-`0x8a8` pgstat offset mismatch and a "stuck spinlock" PANIC.
Both **vanished on a full `make clean` rebuild**: they were artifacts of
repeated incremental rebuilds after instrumenting a shared struct, not a
capability fault at all (the clean-tree fault count dropped from 25 to 1,
and the remaining fault was a genuine, unrelated AP60 store).

**Rule:** before treating a suspected layout / ABI / lock-corruption bug
as real, reproduce it on a **full `make clean` rebuild**. If it
disappears, it was a stale-object-file artifact. Prefer instrumentation
confined to a **single `.c` file**; never edit shared structs or headers
for debugging — a size change there silently desynchronizes every TU that
was not recompiled.

### Test-harness pitfalls when measuring a server under strace

Two harness traps surfaced measuring the PostgreSQL REL_18_4 **multiuser**
milestone under `strace -f`. Neither is a CHERI/port defect — but both
looked like one and cost real diagnosis time.

- **`pg_ctl -w start`/`stop` HANGS under `strace -f` in a rootless / DooD
  container**, even though the postmaster is fully up and serving with
  0 CHERI faults. `pg_ctl -w`'s readiness-probe *fork* never returns
  under the traced, rootless namespace (the postmaster itself was
  confirmed healthy: "ready to accept connections", clean checkpoint,
  0 faults across ~25k trace lines). **Rule for a CHERI server test
  harness:** launch the postmaster **directly** under `strace -f` in the
  background, poll readiness with `pg_isready` or a log-grep for the
  "ready to accept connections" line (bounded loop), and shut down with
  `kill -INT` (fast shutdown) on the real PID — never `pg_ctl -w` under
  strace. Add an exit trap so a mid-run failure never leaves the
  backgrounded server holding the binary (avoids cross-run `Text file
  busy`).
- **`make installcheck TESTS='...'` IGNORES `$(TESTS)`.** PostgreSQL's
  `installcheck` target hard-codes `--schedule=parallel_schedule`, so a
  `TESTS=` list is silently discarded and the *full* 231-test suite runs
  (its out-of-scope failures then masquerade as regressions). Use
  **`make installcheck-tests TESTS='...'`**, which passes exactly the
  named tests to `pg_regress`. Also note pg_regress needs its support lib
  (`regress.so`) installed into `pkglibdir`, and every curated subset must
  include the mandatory `test_setup` prerequisite (it creates `int4_tbl`
  et al.) or dependent tests fail as a harness artifact with 0 CHERI
  faults.

### Run each test in its own invocation when the suite shares ONE server

If a test runner drives many tests through **one long-lived server
process**, a single CHERI fault in one backend can reset or kill the
whole cluster and fail every concurrent and subsequent test. The failure
count you measure is then dominated by the cascade, not by the port.

Measured on PostgreSQL REL_18_4 purecap, full pg_regress:

| harness | score |
|---|---|
| plain `make installcheck` (`--schedule=parallel_schedule`) | **64 / 231** |
| one `pg_regress --use-existing` invocation **per test**, same schedule order, against one persistent cluster | **160 / 231** |

A **96-test measurement artifact.** Triaging from the 64/231 run would
have meant chasing ~150 tests that had nothing wrong with them, and the
real root causes (4 defects behind 61 failures) would have been invisible
in the noise.

**Rule:** for any port whose test runner shares one server process
across tests, build a per-test harness first — one runner invocation per
test, in the upstream schedule order, against a single persistent server,
with each test's fault count and artifacts (diff, core, trace) captured
separately. Then measure the baseline. Two further benefits observed:
per-test fault attribution becomes exact, and a `CRASH`-looking label can
be re-checked against that test's own artifacts (three "crashes" turned
out to be one real defect plus two victims of a login event trigger that
the first failure had left pointing at a nonexistent table).

**Corollary — validate the harness against a NON-CHERI reference build
of the same source ref.** Running the pristine, non-CHERI build of the
pinned ref through the *identical* harness scored 231/231, which proved
in one measurement that (a) the harness itself contributes zero
failures, (b) the container/locale/`--without-*` configure set costs
nothing, and (c) the plan shapes and un-`ORDER BY`ed row orders the port
got "wrong" really are deterministic upstream — so "row order is
unspecified" was not an available excuse. It also becomes the ground
truth for on-disk page counts, which is what made AP66 diagnosable at
all. Budget the reference build early on any port with a large,
output-comparing test suite.

**The oracle also RE-CLASSIFIES failures a fixer has mislabeled.** On
nginx 1.30.2 the reference build (a native, non-CHERI build of the same
pinned ref through the *identical* `prove` harness) was run per failing
test file: **pass-native / fail-purecap ⇒ CHERI-caused; fail-both ⇒
pre-existing or environmental.** This single diff overturned four
"pre-existing functional assertion" labels — `access_log.t` and the three
SSI-stride targets (`ssi_if.t`, `subrequest_output_buffer_size.t`,
`proxy_keepalive.t`) — which had *no* `si_code` and *no* warning yet were
genuinely CHERI-caused (AP73 `uintptr_t` byte-packing above the 64-bit
word; AP74 a `sizeof(size_t*)`-vs-`sizeof(size_t)` array stride). It
simultaneously confirmed the two genuine non-CHERI non-passers —
`http_header_buffers.t` (a larger-ABI pool-size floor the config exceeds)
and `proxy_bind_transparent.t` (needs the TPROXY kernel capability) — which
fail on the native build too. **Rule: a silent-corruption failure (no
`si_code`, no warning) is exactly the kind CHERI causes but a human triages
as "pre-existing"; only the native oracle tells them apart. Never accept a
"pre-existing / not CHERI" label on a purecap-only failure without the
matched native run to back it.**

### A CHERI fault gate that does not cover the WHOLE suite is vacuous

The MicroPython port was burned by vacuous gates **three separate times**,
each of which let a broken port be recorded as finished. Every item below
is a rule that a shipped `test.sh` should encode.

- **Gate the whole suite, not a smoke test.** The previous MicroPython
  recipe recorded `faults: 0` from a gate that straced only
  `print(1+1)` — while the `uctypes` tests were dying of CHERITAG and
  *every* `gc.collect()` faulted CHERIBNDERR. A one-line smoke test
  proves the binary starts; it proves nothing else.
- **Gate on an explicit `gc.collect()` (or the runtime's equivalent) for
  any garbage-collected language runtime.** Short scripts never allocate
  enough to trigger a collection, so a smoke test cannot distinguish a
  working collector from a completely broken one. Force one.
- **Correctness and fault detection may need SEPARATE runs.** `strace -f`
  latency perturbs timing-sensitive tests: in MicroPython it widened a
  20 ms `select()` gap in `run-tests.py`'s PTY driver and made one REPL
  test intermittently collect a duplicated input echo. The answer is
  **not** to exclude the test — it is to run the suite **twice**: untraced
  for the authoritative pass/fail count, and traced purely as a fault
  gate, with **no test excluded from either**. Note in the recipe that the
  traced pass's pass/fail count is deliberately non-authoritative, and why.
- **A test that fails *because of* a CHERI fault can still be invisible in
  the pass/fail count.** Two real faults in this port produced stdout that
  matched the expected output exactly and betrayed themselves only through
  exit status. The fault gate was the sole detector for both.
- **Also fail on core dumps.** The thread stack-limit race (AP70) produced
  `core` files while the pass/fail count read a clean 934/934. Two stale
  4.6 MB cores were sitting in the tree from earlier crashes and had been
  mistaken for noise. `find . -name core -newer <stamp>` as a gate step.
- **Assert the test count is NONZERO and CORRECT.** Two failure modes seen
  here: a stale scratch directory silently turned two `vfs_posix` tests
  into SKIPs, and `verify-test.sh` once returned SUCCESS having executed
  **nothing**, because the binary path did not resolve from the directory
  the script was invoked from. A gate that runs zero tests passes
  trivially — assert the count and compare it to the recorded baseline.
- **Match upstream CI's environment.** `ulimit -n 1024` is what upstream
  MicroPython CI uses; `extmod/select_poll_fd.py` fails on *any* platform
  without it, CHERI or not. Environment mismatches masquerade as port
  regressions.

### A smoke-only strace gate is blind to every module the smoke driver omits (nginx)

The nginx 1.30.2 comprehensive-module re-open is the sharpest instance of
the vacuous-gate hazard: the previously-committed recipe's `test.sh`
strace fault gate traced **only `smoke.sh`**, and `smoke.sh` exercised
only the handful of modules the shm-only port had built. It reported
**`faults: 0`** — and that was recorded as a capability-clean port. It
was not. Expanding the build to the full module set and gating against a
**native same-ref oracle** over the WHOLE suite revealed **four real
CHERI faults the smoke-only gate had never touched:**

- **HPACK Huffman silently corrupted every HTTP/2 response header** (no
  `si_code`, no warning — AP59; the `#if (NGX_PTR_SIZE == 8)` guard chose
  the 4-byte accumulator-write path on purecap). The old smoke gate never
  drove h2, so it saw nothing.
- **OCSP stapling shared-memory response cache** — CHERIPERM(0xd) in
  `ngx_ssl_ocsp_cache_init`, an un-converted `MAP_SHARED` rbtree+queue
  (AP40/AP58). Never exercised by the smoke driver.
- **Binary `geo` base** — CHERIPERM on the create side, CHERITAG at
  request time on the load side (AP40/AP58). Never exercised.
- The entire **`src/stream/` subsystem** (upstream-zone peers, limit_conn,
  log, balancers) faulted CHERIPERM/CHERITAG at worker startup — a module
  the smoke driver never started.

**Rules this port encodes into a shipped `test.sh`:**

- **The strace fault gate must exercise EVERY enabled module path, not a
  smoke driver.** Never declare a module capability-clean from a gate that
  does not run it. Either strace the whole suite as a fault backstop, or
  expand `smoke.sh` to drive each enabled module (this port expanded it to
  cover h2/grpc/mail/ocsp/stream) — but a smoke driver that lags the build
  flags is a guaranteed blind spot.
- **Add an anti-vacuous RUN-FLOOR gate: skips must not count as passing.**
  `prove`'s `Files=` total includes SKIPPED files, so a "Files≥400 &
  Tests≥2000" floor is met even when the new modules silently don't build
  or a test dependency is missing and everything SKIPs. Assert a floor on
  the number of **RUN (non-skipped, passed)** files (this port finalized
  `PASS_FLOOR` to ~400 from the first real full run), so a silent mass-skip
  FAILS the gate instead of regressing to the old green state.
- **Pin the external test suite.** nginx-tests is cloned `--depth 1` of
  HEAD and grows over time (493→512 files during this port); a
  filename-keyed allowlist rots. Pin it to a specific ref in both the
  Dockerfile and `test.sh` so counts and the allowlist are reproducible.
- **A respawn-tolerant daemon hides faults from an exit-status gate.** The
  master process restarts a crashed worker, so a per-worker CHERI fault
  never changes the smoke driver's exit code — only the strace gate (with
  the symbolic-`si_code` regex above) sees it.

### A fail-stop test runner undercounts faults even over the WHOLE suite (CPython regrtest)

The nginx and MicroPython lessons above are about a gate that *omits* code.
This hazard is subtler: the gate runs the **whole** suite under strace, yet
**still undercounts** — because the test *runner* stops a worker at its
**first** crashing subtest. CPython's `regrtest` runs each test *file* as one
worker process; when a subtest crashes with SIGSEGV, that whole file dies and
the worker stops. A whole-suite strace fault count therefore sees **at most one
crash per file** — every subtest *after* the first in the same file is never
reached.

CPython 3.13.3 was nearly shipped hollow on exactly this: a full-suite strace
pass reported **28 faults**; running each ctypes submodule **in its own
process** and symbolizing each core found **48 port-caused faults** (`test_ctypes`
was one worker that stopped at its first crash, hiding ~20 more). The 28-count
"premise" that an earlier finalize decision rested on was VOID.

**Rules this encodes into a fault gate:**

- **A whole-suite fault *count* is a lower bound when the runner is fail-stop.**
  `regrtest`, `pytest -x`, `prove` stopping a worker on crash, and any
  "one process per test file" harness all share this property. Do not treat the
  first-pass number as the fault surface.
- **For the AUTHORITATIVE per-fault surface, run each crashing subtest in its
  OWN process and core-symbolize each one.** Build a **partitioned,
  isolation-classified** gate: isolate the file → run each subtest alone →
  symbolize the core → attribute it (port-caused / BLOCKED-ON-DEP /
  CHERI-fundamental / pre-existing). CPython's cycle-25 gate does exactly this,
  and it **still FAILS on any new or non-exempted fault** (proven: it reported
  `test_time` PORT-CAUSED on the pre-fix binary) — each exemption is an exact
  per-subtest signature, never a blanket mute.
- **Deselection is the proof tool for a per-subtest classification.** Removing
  exactly the suspect subtest should leave the file CHERI-clean while its
  siblings still PASS; that pins the fault to that subtest (used to prove the
  AP81 CHERI-fundamental bare-int-address residue).

### A signal-driven program can't be traced at all — gate on the fatal-signal property instead (FreeRTOS)

The gate hazards above are about a tracer that *runs* but covers too little.
This one is the opposite: a program the tracer **cannot run at all**, so the
usual "strace the whole workload and count `si_code` faults" gate is
impossible — and reaching for it wastes dispatches.

The FreeRTOS Posix_GCC demo is the FreeRTOS kernel's POSIX simulator: it
delivers the RTOS **tick as a SIGALRM at `configTICK_RATE_HZ`=1000 (1000 Hz)**
and **every context switch as a SIGUSR1**. `strace -f` (and anything built on
ptrace) **stops the tracee on every signal**. Under that load the port
deadlocks: a task thread enters a `rt_sigprocmask(SIG_BLOCK)` critical section
that masks SIGALRM, ptrace suspends it there, the tick thread keeps sending
SIGALRM via `tkill`, and the FreeRTOS tick never advances again (measured:
SIGALRM delivery stops entirely after ~10 s / ~tick 2156, zero health-check
cycles reached in 600 s). It is a livelock/deadlock, **not** slowness — no
timeout tuning fixes it.

**No tick rate escapes it.** Lowering `configTICK_RATE_HZ` to cut the signal
rate breaks the demos instead: at ≤333 Hz many `pdMS_TO_TICKS(small_ms)`
delays round to **0 ticks**, so a busy task never blocks and starves the
scheduler (100/250 Hz livelock at boot, 500 Hz crashes). The demos are tuned
for 1000 Hz; the tick rate is not a usable lever. This generalizes: **any
signal-driven or high-signal-rate program can deadlock under ptrace, and you
cannot always throttle the signals without breaking the program.**

**The sound gate without a tracer = the fatal-signal property.** Check whether
the program installs a SIGSEGV/SIGBUS handler. The FreeRTOS POSIX port installs
handlers ONLY for SIGALRM/SIGUSR1/SIGINT — there is **no** SIGSEGV/SIGBUS
handler anywhere in the build. Therefore any CHERI fault (CHERITAG/CHERIBNDERR/
CHERIPERM, or a SIGBUS `BUS_ADRALN`) is an **unhandled fatal signal** that kills
the process with a non-zero exit before it can finish. So a plain **direct run
(no tracer) of the full workload that reaches its deterministic bounded `exit(0)`
is a conclusive whole-workload proof of 0 CHERI faults** — stronger than a
strace count, because it needs no fault regex and no si_code rendering at all.
(Confirm the premise first: `grep` the sources / check the `man 7 signal`
disposition to prove nothing catches SIGSEGV/SIGBUS. If the program *does*
install a handler that swallows the fault, this property does not hold and you
need a real tracer or a core-dump gate.)

**Ship it as a two-gate harness:**

- **GATE 1 — full-workload fatal-signal gate (the authoritative run).** Run the
  entire workload DIRECTLY (not under strace) to a deterministic bounded exit,
  and assert both a machine-readable success summary **and** `exit 0`. FreeRTOS
  added a `prvCheckTask` bounded exit (count N=3 consecutive fully-healthy check
  cycles, then print `FREERTOS_RESULT: PASS healthy_checks=26 cycles=3` and
  `exit(0)`; `exit(1)` immediately on any error), gated behind a
  `configCHECK_HEALTHY_EXIT_CYCLES` macro so upstream's infinite `for(;;)` is
  unchanged. Derive the check count at runtime (a per-poll-site counter), never
  hand-map it, and fail closed on a non-zero exit, a missing/wrong summary, or a
  wrong count.
- **GATE 2 — a dedicated tracer-survivable smoke as `smoke_command`.** Because
  GATE 1 forgoes the tracer, add a SECOND small program you *can* strace, built
  to emit minimal signal traffic. FreeRTOS's `freertos_smoke` uses a
  **no-scheduler design** — it does the capability work (the AP05/AP16/AP34 AMP
  side-table index/handle round-trip, a capability-pointer queue, a
  pointer-in-struct linked list) **synchronously on the main thread** with
  `vTaskStartScheduler` never called, so there are **zero tick/switch signals**
  and it completes under `strace -f` in ~6 ms. Gate it on 0 CHERI faults with the
  standard regex (`si_code=0x[abcd]` / `SEGV_C[A-Z]+ERR` / `BUS_ADRALN`) plus
  `exit 0`. (The port's critical-section primitives are no-ops off a FreeRTOS
  thread — `vPortDisableInterrupts` only masks signals when `prvIsFreeRTOSThread()`
  is true — which is what makes the no-scheduler path safe. A minimal single-task
  scheduler design was also verified tracer-survivable, but the no-scheduler
  design is strictly safer and orphan-proof.) This is the same short-binary
  `smoke_command` technique as the ArduPilot port.

**Place the smoke source where a build-glob can't swallow it.** The Posix_GCC
Makefile does `SOURCE_FILES := $(wildcard *.c)`; a `freertos_smoke.c` at the top
level would be swept into `posix_demo` and collide on `main()`. Put it in a
`smoke/` subdir with its own explicit make target linking only kernel + port +
heap_3 (plus the app-hook stubs the config requires).

**Two operational gotchas with a SIGTERM-blocking server:**

- **The FreeRTOS POSIX port BLOCKS SIGTERM**, so a plain `timeout <n> ./demo`
  can never kill a hung run — the hang-guard hangs forever. Use
  **`timeout -s KILL`** (SIGKILL) for every bounded run, and treat rc 137 as a
  hang/failure. (Also `fflush(stdout)` after status prints — musl block-buffers
  stdout, unlike glibc's line-buffering to a terminal, so the summary can be lost
  on a kill.)
- **A disposable-worktree patch check does NOT init git submodules.** FreeRTOS's
  kernel is the `FreeRTOS/Source` submodule, and the AP12/AP13 `portmacro.h`
  hunk lives *inside* it. `check-patch.sh` (and any check that `git apply`s into
  a fresh worktree) reads such a hunk as a false "does not apply" because the
  submodule path is empty. The real deliverable path is correct — the Dockerfile
  runs `git submodule update --init FreeRTOS/Source` **before** `git apply`, so
  all hunks (main-repo + submodule) apply in one shot. Verify the patch against
  a submodule-initialized tree, not the bare worktree check.

### Establish a non-CHERI host baseline with MATCHED flags

Before triaging a failure list, build the **same pinned ref** with the
**same feature flags** using the host compiler and run the **same
harness**. For MicroPython that baseline scored **931/932** against the
purecap build's 878/934 — which established, in one measurement, that
**54 of the 55 failures were genuine CHERI regressions** and that the skip
sets were identical. The single test failing on both (`select_poll_fd`, an
`RLIMIT_NOFILE` environment issue) was the entire "platform difference"
budget.

That number is what justifies **fixing rather than skipping**. Without it,
"this is just a platform difference" is unfalsifiable and every awkward
failure gets waved through. With it, the honest target was 933/934 and the
port reached 934/934.

### Strengthen a test rather than skipping it

When a test hard-codes an assumption that no platform has 16-byte
pointers, the test is *wrong*, not merely incomplete — and the fix can be
**stricter** than what it replaces. MicroPython's
`tests/extmod/uctypes_sizeof_native.py` asserted:

```python
# As if there're no other arch bitnesses
assert uctypes.sizeof(S6) in (4, 8)
```

Replacing the membership test with an equality check against an
**independent oracle** — `struct.calcsize("P")`, which does not go through
`uctypes` — is strictly stronger (membership accepted either of two values;
equality accepts one), verified passing on CHERI (16) *and* on a non-CHERI
host (8), and upstreamable as a portability fix rather than a CHERI hack.
Because the old line was a bare `assert`, its failure had also been killing
the rest of the file; two further cases executed for the first time. No
`.exp` file was touched and no assertion was weakened.

**General pattern:** when a test asserts a hard-coded set of platform
widths, look for a second, independent way to ask the program the same
question, and assert the two agree.

### Beware a runtime's replacement libc when adding diagnostics

MicroPython replaces `snprintf()` with its own `shared/libc/printf.c`,
which does **not** support the `#` flag: `%#lx` prints literally *and*
mis-consumes varargs, silently corrupting every subsequent value in the
same diagnostic. Language runtimes and embedded projects routinely ship
cut-down `printf` implementations. When instrumenting one, format
diagnostic numbers by hand rather than trusting a format flag.

### Isolate a failure that appears only under purecap at `-O2`

A port that builds but fails tests *silently* (wrong result, no CHERI fault) may depend on the
optimization level. Narrow it mechanically before reading code:

1. **Rule out the port and upstream.** Build the same patched tree natively with matched configure
   flags (previous section). Native passes, purecap fails → CHERI-specific.
2. **Check optimization dependence.** Rebuild purecap with `-O1` and `-O0` appended to `CFLAGS`.
   If those pass, the failure needs `-O2`.
3. **Find the file.** Build the library at `-O2` and at `-O1`. For each object, replace only that
   member in a copy of the `-O2` archive (`ar r lib.a obj.o`) with its `-O1` version, relink a minimal
   reproducer, rerun. The member whose swap fixes it is the file.
4. **Find the function.** In that file, prefix one candidate function at a time with
   `__attribute__((optnone))`, rebuild, rerun.
5. **Do not locate it with debug or trace builds.** `--enable-debug`, extra logging or added `printf`
   change code generation and can hide the failure entirely (seen with wolfSSL's `--enable-debug`
   and `--enable-debug-trace-errcodes`).
6. **Classify.** Read the function for undefined behavior (out-of-bounds pointer creation,
   provenance through integers, aliasing). If it is UB, fix the code. If the C is well-defined, treat
   it as a Morello LLVM code-generation bug: apply `__attribute__((optnone))` to that one function in
   `cherilinux.patch` with a comment naming the symptom, keep the minimal reproducer, and report it
   upstream. Do not lower optimization for the whole library.

Seen in wolfSSL 5.9.1 (`wc_EncryptedInfoParse`; see **AP77** in
`anti-patterns-runtime.md` and the wolfSSL project notes). Caution: debug,
`printf`, or trace builds change code generation and can MASK the failure
entirely — narrow it by optimization level and object/function swaps, never
by adding diagnostics to the hot path.

### Test suites that contact external hosts

Port tests run in the built image (`docker run ... bash /tmp/test.sh`). Some upstream suites contact
external hosts — wolfSSL's `scripts/ocsp-stapling.test` connects to `login.live.com:443` — and fail
with DNS or connection errors when the container has no network (on the rootless Morello runner the
default bridge network has no egress). Validation runs tests with `--network=host`, as it does
builds. If a suite still needs a host that is unreachable, skip that specific test explicitly in
`test.sh` with the reason; never disable the whole suite.

### A pinned-ref test suite can embed data that EXPIRES in wall-clock time

A port pinned to an old upstream ref freezes not just code but **test data** — and
some of that data has an expiry. Embedded certificates, CRLs, OCSP responses, signed
timestamps and license tokens all carry `notAfter` / `nextUpdate` fields. A suite
that passed when the port was validated can start FAILING months later with **no
code or toolchain change at all**, purely because wall-clock time crossed the
embedded expiry. This is a NON-CHERI failure that masquerades as a regression.

Seen in wolfSSL 5.9.1: `test_wolfSSL_CertManagerCRL` (`tests/api/test_certman.c`)
embeds a hardcoded DER CRL (`crl_buff`) whose `nextUpdate` was 2026-10-05. wolfSSL
validates a CRL's date on parse by default (`ASN_AFTER_DATE_E`), so after that date
the `wolfSSL_CertManagerLoadCRLBuffer(...) == 1` assertion fails — on EVERY build,
CHERI or not.

**Classify it the native-oracle way before touching anything.** It is a time-bomb,
not a CHERI fault, when ALL of these hold: zero signals of any kind under
`strace -f` (no `si_code`, no `SEGV_CPERR`, no `BUS_ADRALN`); the failure is a
deterministic value / return-code mismatch on hardcoded data; it fails IDENTICALLY
on a native (non-CHERI) build of the same ref; and it PASSED at an earlier
validation date. (The paired on-disk vectors the build regenerates loading fine
while only the frozen embedded copy fails is the giveaway — in wolfSSL the on-disk
`certs/crl/crl.der` has `nextUpdate` 2028 and loads cleanly.)

**Fix by regenerating the vector, NOT by editing the assertion.** The assertion is
correct; only the data is stale (a prohibited test-data edit is still prohibited —
see `cheri-prohibited-fixes.md`). Regenerate the embedded value bounded by its
SIGNER's own validity — a CRL's `nextUpdate` cannot sensibly exceed the signing CA
cert's `notAfter` (wolfSSL's whole test CA chain at this ref expires Aug 2028, so
the new `nextUpdate` is set to exactly that, not some far-future 2048). Keep every
other field (issuer DN, revoked serial, CRL number) identical so no downstream
assertion shifts.

**Clock-pinning is NOT a viable workaround on purecap musl.** `faketime` /
`LD_PRELOAD` of a time-shimming library cannot cross the musl/purecap ABI boundary,
and overriding the container clock needs privileges that rootless Docker does not
have. Regenerating the data is the only portable fix.

## Step 5: Verify the Fix

After each fix, rebuild and re-test.

**Testing tips:**
- `timeout <seconds>` for long-running programs — exit 124 = clean timeout
- **Output flushing:** Add `fflush(stdout)` under `timeout` / piped stdout (block-buffered, lost on SIGTERM)
- `memcpy` preserves capability tags only when destination is `_Alignof(void *)` (16 bytes) aligned
- Fix one crash at a time — single faults mask others downstream

## CHERI Capability Intrinsics (Runtime)

```c
#include <cheriintrin.h>

size_t len = cheri_length_get(ptr);      // total bounds length
ptraddr_t base = cheri_base_get(ptr);    // lower bound
void *narrow = cheri_bounds_set(ptr, size); // tighten bounds
bool valid = cheri_tag_get(ptr);          // is this a valid capability?
void *pcc = __builtin_cheri_program_counter_get(); // non-sentry PCC
```

Use cases: custom allocators (tight bounds per allocation), runtime bounds validation, code region scanning.
