# AP58 Re-Probe: Can any mechanism grant STORE_CAP on cross-process-shareable memory?

**Date:** 2026-07-21
**Kernel:** `Linux cherilinux1 6.7.0-g96c45a786534 #1 SMP PREEMPT Tue Apr 30 17:43:10 UTC 2024 aarch64` (CHERI-Linux / Morello purecap)
**Toolchain:** `/morello/llvm/bin/clang` version 14.0.0 (Morello), target `aarch64-linux-musl_purecap`, `-march=morello -mabi=purecap`
**Probe sources:** `/workspace-pg-server/_work/ap58-probe/probe_*.c` (+ `probe_common.h`)
**Raw logs:** `/workspace-pg-server/_work/ap58-probe/*.strace.log`

## Purpose

AP58 currently states that `MAP_SHARED` mappings cannot carry capabilities on CHERI-Linux.
The original AP58 evidence tested only anonymous `MAP_SHARED|MAP_ANON`. This re-probe tests
**new mechanisms not previously covered** to determine whether any of them opens a
tag-preserving, cross-process-shareable path that grants `STORE_CAP` (permit-store-capability):

1. SysV shared memory (`shmget` + `shmat`)
2. File-backed `MAP_SHARED` on a regular filesystem
3. File-backed `MAP_SHARED` on tmpfs (`/dev/shm`)
4. CHERI-specific `PROT_CAP_INVOKE` (`0x2000`) and `PROT_MAX(...)` on `MAP_SHARED|ANON`
5. `prctl(PR_SET_TAGGED_ADDR_CTRL, ENABLE)` before `MAP_SHARED|ANON`
6. Capability "laundering" — rebuild a full-perm (StoreCap) cap over a shared page's address

Reference (perms word `__builtin_cheri_perms_get`): bit 4 = `PERMIT_LOAD_CAPABILITY`
(`LOADCAP`), bit 5 = `PERMIT_STORE_CAPABILITY` (`STORECAP`). A private full-perm anonymous
mapping on this kernel reports `perms=0x37045` (`STORECAP=1`); every shared mapping reports
`perms=0x30005` (`STORECAP=0`, `LOADCAP=0`).

## Results

| Mechanism | mmap/attach flags | returned perms (hex) | LOADCAP | STORECAP | cap store result | si_code |
|---|---|---|---|---|---|---|
| SysV `shmget`+`shmat` | `IPC_PRIVATE, IPC_CREAT\|0600` | `0x30005` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| File-backed `MAP_SHARED` (regular fs `/tmp`) | `PROT_READ\|PROT_WRITE, MAP_SHARED, fd` | `0x30005` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| File-backed `MAP_SHARED` (tmpfs `/dev/shm`) | `PROT_READ\|PROT_WRITE, MAP_SHARED, fd` | `0x30005` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| `MAP_SHARED\|ANON` + `PROT_CAP_INVOKE` | `PROT_READ\|PROT_WRITE\|0x2000` | `0x30105` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| `MAP_SHARED\|ANON` + `PROT_MAX(rw\|CAP_INVOKE)` | `prot 0x20030000` | `0x30005` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| `MAP_SHARED\|ANON` + `PROT_MAX(rwx)+CAP_INVOKE` | `prot 0x20072000` | `0x38307` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| `prctl(PR_SET_TAGGED_ADDR_CTRL, ENABLE)` then `MAP_SHARED\|ANON` | prctl returned `0`, `MAP_SHARED\|ANON` | `0x30005` | 0 | 0 | **FAULT** | `0xd` (CHERIPERM) |
| Laundered cap (full-perm root, shared-page address) | source `MAP_PRIVATE\|ANON` (`0x37045`) then `cheri_address_set` to `MAP_SHARED\|ANON` addr | laundered word `0x37045`, **tag=0** | (1) | (1) | **FAULT** | `0xa` (CHERITAG) |

Notes:
- Every shared-capable mapping returns a capability with `STORECAP=0` (and `LOADCAP=0`),
  regardless of backing (anon, regular file, tmpfs, SysV). The `PROT_CAP_INVOKE` bit (`0x100`
  in perms, case 0) and the `PROT_MAX`/exec bits (case 2 -> `0x38307`) change *other* permission
  bits but never set `STORECAP` on a shared mapping.
- The store fault on all real shared mappings is **`si_code=0xd` (CHERIPERM)** — the
  capability lacks StoreCap; the CPU rejects the STR of a tagged value. This proves the
  restriction is carried in the returned capability's permissions and enforced at the
  hardware permission level for shared PTEs.
- The laundering attempt faults with a **different** code, **`si_code=0xa` (CHERITAG)**:
  `__builtin_cheri_address_set(priv, addr_of_shar)` moved the private cap's address outside
  its own bounds, so capability monotonicity cleared the tag (`tag=0`). Storing a capability
  *through* an untagged cap is a tag fault, not a perm fault. So laundering cannot even reach
  the shared page: you cannot forge a StoreCap-bearing, in-bounds capability over a shared
  mapping. (Even had bounds allowed it, the perm faults above show a StoreCap restriction on
  shared PTEs would still reject the STR.)

## Header flags found

Search of the musl purecap sysroot headers (`bits/mman.h`, `sys/mman.h`, `sys/prctl.h`, `cheriintrin.h`):

- **`PROT_CAP_INVOKE = 0x2000`** — the only CHERI-specific `PROT_*` flag present. Controls the
  branch/sentry (CAP_INVOKE) permission of the *returned* capability; it does **not** affect
  StoreCap and does **not** unlock cap storage on shared memory (probe case 0/2 confirm).
- **`PROT_MAX(x)` macro** (shifts prot into the upper bits, seen as `0x20030000` / `0x20072000`
  in strace) — sets the maximum protection; does not grant StoreCap on shared mappings.
- **No `PROT_CAP` flag found.** No `MAP_*` flag requesting capability-carrying shared memory
  found (no `MAP_CAP`, no `MAP_SHARECAP`, no `MAP_CHERI*`). `MAP_SHARED`/`MAP_SHARED_VALIDATE`
  exist but neither yields a StoreCap capability.
- **Header verdict: none found** — no `mmap`/`prctl` knob requests tag-preserving shared memory.

## Web findings (recent as of July 2026)

- **Morello Project — CHERI OS-feature matrix.** The published feature matrix for CheriBSD and
  Morello Linux does **not** list any tag-preserving shared-memory / cross-process capability
  feature. Morello Linux is described as an early-stage research fork "focused on building the
  environment," with initial work on the pure-capability kernel-user ABI — i.e. no landed
  general MAP_SHARED cap-carrying path.
- **Morello Linux project overview** (Arm-led, started 2022): still centered on the base
  purecap kernel-user ABI; no announcement of tag-preserving IPC shared memory.
- **General search (2025-2026)** for a landed CHERI-Linux/Morello tag-preserving `MAP_SHARED`
  returned only ARM **MTE** shared-memory tag sharing (a different mechanism — 4-bit allocation
  tags, not CHERI validity tags/capabilities) and CHERI compartmentalization research papers
  (CAP-VMs, co-process sharing). None describe a POSIX `MAP_SHARED` path that preserves CHERI
  capability tags across processes on Linux.
- The only documented CHERI cross-process capability sharing remains **CheriBSD's colocated /
  co-process (compartment) model**, which is BSD-specific and not POSIX `MAP_SHARED` on the
  Linux target used here.

Sources:
- CHERI OS-feature matrix — https://www.morello-project.org/cheri-feature-matrix/
- Sense and Capability: Try Morello on Linux — https://www.morello-project.org/resources/morello-linux-morelloie/
- CAP-VMs: Capability-Based Isolation and Sharing for Microservices — https://arxiv.org/pdf/2202.05732
- Software Compartmentalization Trade-Offs with Hardware Capabilities — https://arxiv.org/pdf/2309.11332

## Conclusion

No tested mechanism — SysV `shmat`, file-backed `MAP_SHARED` (regular or tmpfs),
`PROT_CAP_INVOKE`/`PROT_MAX`, tagged-addr `prctl`, or capability laundering — grants
`STORE_CAP` on cross-process-shareable memory on this CHERI-Linux/Morello kernel. Every real
shared mapping returns `STORECAP=0` and faults `0xd` on a capability store; the forge attempt
faults `0xa`. No header flag requests such a mapping, and no recent (2025-2026) public work
shows a tag-preserving `MAP_SHARED` path landing in the Morello/CHERI Linux kernel. AP58's
guidance (do not store capabilities in shared memory; store offsets/indices and rederive from a
process-local base) stands for **all** shared-memory backings, not just anonymous `MAP_SHARED`.

VERDICT: CEILING-CONFIRMED
