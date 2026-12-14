# ncurses — CHERI Linux (Morello) Port Patches

**Project**: ncurses
**Total files changed**: 2
**Lines added/removed**: +5 / -5
**Patch file**: `cherilinux.patch`

## Summary

This is a **full working port** of ncurses to CHERI purecap (Morello Linux): wide-char SHARED
libraries (`libncursesw`/`libformw`/`libmenuw`/`libpanelw`/`libncurses++w`) plus the real
programs (`progs/`: `tic`, `infocmp`, `tput`, `toe`, `tabs`, `clear`, `tset`), the `test/` demos,
and the C++ binding and demo. (It replaces a prior hollow recipe that built libraries only with
`--without-progs --without-tests` and tested a self-authored 67-`TEST()` C program under a
hex-only strace gate blind to symbolic `SEGV_CPERR`.)

The ncurses source is almost entirely CHERI-clean. Once the wide-char `cchar_t` paths and the
C++ binding actually compiled under purecap (neither built in the prior port), they produced
**zero** new `-Wcheri`/`-Wformat` diagnostics. Only **two** source sites needed patching, both
pointer/integer-width issues the purecap `sizeof(void*) != sizeof(long)` invariant exposes:

- **AP01 / AP81** — `test/ncurses.c`: an `int ↔ pointer` round-trip through the opaque FIELD
  `void*` userptr slot, which drew `-Wcheri-capability-misuse` and would truncate/strip a
  capability if the slot ever held a real pointer.
- **AP07** — `ncurses/tinfo/comp_parse.c`: a DEBUG trace that printed a function pointer via
  `%#PRIxPTR` on a 16-byte `__intcap` argument, a width mismatch (`-Wformat`).

The CHERI-critical `tparm` variadic path is neutralized **by build configuration**, not a source
patch: `--with-abi-version=6 --with-tparm-arg=intptr_t` makes `NCURSES_TPARM_ARG` resolve to
`intptr_t` (`__intcap`, 16 bytes, capability-capable) instead of the inert `long` (8-byte)
fallback, so a pointer passed through `tparm` survives rather than being truncated (AP15/AP39).

## Design Decisions

- **Shared, wide-char, with the C++ binding** (user decisions). `--with-shared --with-cxx-shared
  --without-normal --enable-widec --with-cxx-binding` build the `*w` shared libraries and
  `libncurses++w.so`. This exercises the musl purecap dynamic linker and the C++ runtime —
  surface the prior libraries-only static port never touched.
- **C++ purecap runtime wiring (build-script, not a source patch).** The shared C++ build uses
  `-femulated-tls` (musl purecap's native TLSDESC resolution is broken, AP54) and an
  exception-safe runtime split in `CXXLIBS`
  (`-Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic`) threaded onto
  every C++ link line, including the `${CC}`-driven `mk_shared_lib.sh` shared-lib link.
- **Build-system `--prefix=/morello/musl` (build-script, not a source patch).** With the default
  NONE prefix, ncurses's "checking if `$CXX` works" probe force-prepends `-I${includedir}`, and
  its include-dir probe set `includedir=/usr/include` (HOST), injecting `-I/usr/include` ahead of
  `--sysroot=/morello/musl` so `<stdlib.h>` resolved to the host glibc header and the probe
  failed → `CXX=""` → empty `@CXX@` → Error 127. A non-NONE prefix skips that host-include probe,
  so `includedir=/morello/musl/include` (the purecap sysroot's own consistent headers) and
  `clang++` is retained. The build never runs `make install`, so `--prefix` only affects
  compiled-in default paths that `test.sh`/`Dockerfile` override with explicit env.
- **`--with-abi-version=6 --with-tparm-arg=intptr_t`** — the critical CHERI tparm knob (above).
- **`--enable-ext-putwin`** — ABI-independent TEXT format for putwin/getwin screen dumps; the
  legacy binary WINDOW layout is not portable across CHERI (16-byte capability pointers +
  alignment).
- **GPM/dlsym/Ada disabled** (`--without-gpm --without-dlsym --without-ada`) — removes the GPM
  dlopen path (AP08); none of these are in the musl purecap sysroot.
- **Self-contained harness.** `deps: []`; `test.sh` compiles its own terminfo DB with the
  just-built purecap `tic` from in-tree `misc/terminfo.src` (self-hosting), and drives the real
  programs + non-interactive demos + a `-V` load-smoke over every built binary + the C++ demo
  dynamic-load under a SINGLE `strace -f` whose fault gate matches BOTH the hex `si_code`
  (`0x[abcd]`) AND the symbolic `SEGV_CPERR`/`SIGPROT`/`BUS_ADRALN` rendering, asserting a nonzero
  test count before trusting a 0-fault result.

## Changed Files

### `test/ncurses.c`

**Change type**: pointer-integer cast fix (int ↔ pointer round-trip)

**What**: In `edit_secure()`, the per-field editing counter is stashed in the FIELD's opaque
`void*` userptr slot. The read `len = (size_t) (char *) field_userptr(me)` and the write
`set_field_userptr(me, (void *) len)` now round-trip through `uintptr_t`:
`len = (size_t) (uintptr_t) field_userptr(me)` and
`set_field_userptr(me, (void *) (uintptr_t) len)`.

**Why** (AP01 / AP81): On purecap `sizeof(void*) != sizeof(long)`. Casting an integer directly to
`char *`/`void *` (and back) is an integer→pointer→integer round-trip that drew
`-Wcheri-capability-misuse`; a capability rebuilt from a bare integer has no valid tag. Routing
through `uintptr_t` — the pointer-width, capability-capable integer type — is the type-honest
form. The stored value here is an opaque counter that is never dereferenced, so it is
runtime-safe; this matches the Linaro Morello `ncurses-morello` recipe's fix at the same two
sites, but stores an honest `uintptr_t` rather than blanket-suppressing the warning.

### `ncurses/tinfo/comp_parse.c`

**Change type**: pointer-format width fix

**What**: In `_nc_read_entry_source()`, the DEBUG `T_CALLED` trace printed its function-pointer
`hook` argument via `hook=%#"PRIxPTR` with `(intptr_t) hook`. Changed to `hook=%p` with
`(void *) hook`.

**Why** (AP07): Under `--with-tparm-arg=intptr_t`, `intptr_t` is `__intcap` (16 bytes), while
musl's `PRIxPTR` expands to the 8-byte `"lx"` length modifier — a width mismatch that drew
`-Wformat` and would truncate the capability. `%p` with the actual pointer type prints the
pointer at its true width with no widen/truncate.

## Disabled Features

- **GPM mouse support / dlsym** (`--without-gpm --without-dlsym`): removes the libgpm dlopen path
  (AP08); libgpm is not in the musl purecap sysroot.
- **Ada bindings** (`--without-ada`): no purecap Ada toolchain.
- **Narrow (8-bit) libraries**: wide-char only (`--enable-widec`, `--without-normal`), per user
  decision.

## Known Limitations

- ncurses ships no upstream pass/fail test suite. The 117-check harness drives the real programs
  and the **non-interactive** subset of `test/` demos headlessly (the majority of `test/` demos
  are interactive full-screen curses programs needing a PTY and are not automated here). The C++
  demo is driven to completion of the full purecap dynamic-load + libc++ + emulated-TLS +
  static-init path and then given a deterministic Quit keystroke — it is a load-and-run smoke,
  not a scripted-PTY interactive session.
- The `progs/toe.c:298` sentinel compare `(intptr_t)value == (intptr_t)(-1)` (a `const char*` vs
  the terminfo `(char*)-1` "cancelled string" sentinel) emitted no `-Wcheri` warning and is
  address-correct on purecap; left unchanged.
