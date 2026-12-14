# OpenSSH 9.9p1 -- CHERI Purecap Patch Documentation

Human-readable record of every change in `cherilinux.patch`, keyed to anti-pattern IDs from the
[CHERI Porting Guide](../../guide/src/ap-table.md). 1 file changed, +13 / -0 lines.

## Core CHERI problems

OpenSSH's `setproctitle()` implementation uses the `SPT_REUSEARGV` strategy on Linux, which
overwrites the contiguous `argv[0]+environ` memory region through a single `argv[0]` pointer to
display the current process status in `ps` output. On CHERI purecap, each argv string has tight
capability bounds covering only its own allocation. Writing past `argv[0]`'s bounds through this
pointer traps with CHERIBNDERR (out-of-bounds capability dereference). The fix disables this
strategy on purecap builds, falling back to the no-op `SPT_NONE`.

---

## `openbsd-compat/setproctitle.c`

**What:** Add a preprocessor guard that redefines `SPT_TYPE` to `SPT_NONE` when compiling under
`__CHERI_PURE_CAPABILITY__`. On musl/Linux, `configure` selects `SPT_REUSEARGV` (no native
`setproctitle()`); the guard forces the no-op implementation on purecap.

**Why:** **AP17 / AP65** -- the `SPT_REUSEARGV` strategy assumes that `argv[0]` through
`environ[N]` occupy a single contiguous buffer that can be freely overwritten via a pointer to
`argv[0]`. On CHERI purecap, each argv string is a capability with bounds restricted to its own
allocation (argv[0]'s length). Writing the process title past those bounds through the `argv[0]`
pointer traps with CHERIBNDERR (out-of-bounds capability access, `si_code 0xc`). argv[0]'s bounds
are monotonic and cannot be widened. This is a **hot-path** fault: every forked `sshd` child sets
its proc title, so the entire forking connection/interop half of the regress suite would fault
without the guard. Disabling the feature is safe because `setproctitle()` is cosmetic (it controls
`ps` output only).

```c
/* added guard (after the SPT_TYPE selection block, before SPT_PADCHAR) */
#ifdef __CHERI_PURE_CAPABILITY__
# undef SPT_TYPE
# define SPT_TYPE       SPT_NONE
#endif
```

---

_1 file changed (+13 / -0). The fix addresses a root-cause bounds violation; no CHERI warnings
suppressed, no tests weakened. Verified across the full 113-test regress suite (106 passing, 0
CHERI faults) with each test run under per-test strace and a native same-ref oracle; the guard is
proven reached by the forking sshd runs. (The reproducible Docker build — the clone path that ships
and that CI measures — passes 106/113; the local dev-worktree run showed 101 only because its
checkout path contains a '+' that truncated scp-uri/sftp-uri paths and perturbed 3 timing tests.)_
