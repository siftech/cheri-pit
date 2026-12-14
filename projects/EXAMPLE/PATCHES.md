# EXAMPLE — CHERI Purecap Patch Documentation

Human-readable record of every change in `cherilinux.patch`, keyed to anti-pattern IDs from the
[CHERI Porting Guide](../../guide/src/ap-table.md). One section per file (or per logical fix).

## `path/to/file.c`

**What:** Describe the change (e.g. "store the slab free-list link as an integer offset instead
of a raw pointer").

**Why:** The anti-pattern and the fault it caused (e.g. "**AP40** — pointers stored in
`MAP_SHARED` memory lose their tag on read-back, faulting with CHERIPERM (0xd)").

```c
// before
struct slab *next;
// after
ShmemPtr next;   /* integer offset; rederived via ShmemPtrBase */
```

---

_Repeat per changed file. Keep it specific to what this port actually changed._
