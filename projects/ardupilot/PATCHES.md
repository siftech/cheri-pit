# ardupilot — CHERI Linux (Morello) Port Patches

**Project**: ardupilot (Copter-4.6.3, pinned ref `92b0cd788ec29406f26c6f9c31d5ceedbd1cc538`)
**Total files changed**: 16
**Lines added/removed**: +316 / -69
**Patch file**: `cherilinux.patch`

## Summary

ArduPilot is a very large C++ autopilot built with the `waf` build system. This port targets the
SITL (software-in-the-loop) simulator built for CHERI purecap (Morello) as a new `morello` waf
board class. The core CHERI problems addressed are:

1. **AP_Param pointer provenance (AP01/AP02/AP03).** The parameter subsystem (used by 503 files)
   stored object/group bases as `ptrdiff_t` and reconstituted pointers by integer round-trip. Under
   purecap a pointer is a 128-bit capability and `sizeof(void*) != sizeof(long)`; an int round-trip
   destroys the tag. Reworked to carry a provenance-preserving `char*` base + byte offset.

2. **PACKED structs that hold capabilities (AP12).** `AP_FWVersion` and `AP_Param::param_save`
   were `PACKED`, which forces a 16-byte capability member onto a non-16-byte boundary; a
   capability stored/loaded at a misaligned address loses its tag. The `PACKED` attribute is
   dropped under `__CHERI_PURE_CAPABILITY__` so the capability members stay naturally aligned.

3. **The systemic operator-new invariant (AP43) — the headline fix.** ArduPilot deliberately
   backs `operator new`/`new[]` with `calloc` (AP_Common/c++.cpp) so every object's pointer members
   read as NULL until set. The initial static morello board dropped `-Wl,--wrap,malloc`, which left
   `c++.o` with an unresolved `__real_malloc`; the linker then excluded the whole translation unit,
   and libc++abi's weak **non-zeroing** `operator new` was used instead. Every class with an
   uninitialised pointer member that is `free()`d or dereferenced in a destructor then faulted
   `SEGV_CPERR` on CHERI (the tag of a garbage capability is invalid). Restored the
   calloc-backed-operator-new invariant across three files plus the link line.

4. **varargs / sizeof / bounds portability in HAL + tests (AP59/AP11/AP17/AP80-family).** `%p` in
   the vprintf implementation truncated a capability; several test files encoded `sizeof(void*)==8`,
   relied on a non-portable `sizeof` of an incomplete array, or re-entered musl's `calloc`.

5. **Static→dynamic conversion to enable AP_Module + networking (Stage C).** Per the user decision,
   the morello board was converted from `-static` to dynamic linking so `dlopen`-based AP_Module
   works under musl purecap (static musl `dlopen` returns NULL), and networking was enabled via the
   SITL host-socket backend (no lwip).

The final build is VERDICT SUCCESS with `accepted_residual=13` benign CHERI warnings (raw count,
nothing suppressed); the full honest gtest suite plus a pymavlink-poked bounded SITL autotest run
**861/861 gated, 0 CHERI faults, 0 CHERI regressions** against a native same-ref oracle.

## Design Decisions

- **New `morello` waf board class**, extending the SITL toolchain with the mandatory purecap flags
  (`--target=aarch64-linux-musl_purecap -march=morello -mabi=purecap --sysroot=/morello/musl
  -rtlib=compiler-rt -fuse-ld=lld`) and `-Wcheri -Wcheri-capability-misuse -Wcheri-provenance`. No
  `-Wno-cheri*` suppression anywhere.
- **Dynamic linking** (`STATIC_LINKING=False`): required for AP_Module `dlopen` to work under musl
  purecap. dlopen/dlsym were proven to resolve with valid tags at runtime, so AP54 (cross-module
  symbol capability corruption) **did not materialize** — a real DSO via registered hooks is safe
  under musl purecap dynamic (matches the httpd AP54 refinement). AP54 is therefore DE-RISKED, not
  an open fault.
- **Networking via the SITL host-socket backend** (`AP_NETWORKING_BACKEND_SITL`, host BSD sockets).
  `AP_NETWORKING_NEED_LWIP` is false for this backend, so no lwip sources/submodule are compiled;
  only the in-tree `libraries/AP_Networking/config` include path (for `lwipopts.h`) is added.
- **`gtest.py` left at upstream (0 diff).** Once the morello board is dynamic the earlier static
  carve-out in gtest.py was unnecessary and was reverted; it is not part of this patch.
- **Lua-VM hardening out of scope.** AP_Scripting is built (`--enable-scripting`) but the Lua VM's
  pristine-baseline CHERI warnings are not a completion gate (no gated test exercises the Lua VM).
- **Test-file edits are CHERI-UB / portability fixes, never assertion-masking.** See each test
  section below. (These are the source of the verify-test "test tampering" WARN, which is advisory.)

## Changed Files

### `Tools/ardupilotwaf/boards.py`

**Change type**: waf board class / purecap toolchain + link model + AP43 operator-new restoration

**What**: Adds the `class morello` board. Sets the purecap compiler/linker flags and CHERI
warnings; `STATIC_LINKING = False` (dynamic); enables AP_Module by calling `check_libdl`
(`HAVE_LIBDL=1` → `AP_MODULE_SUPPORTED=1`) and networking (`-DAP_NETWORKING_ENABLED=1`); links the
C++ runtime at the END of the link line via `env.LDFLAGS`
(`-Wl,-rpath,/morello/musl/lib -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic -ldl`) plus
`-Wl,-u,_ZnwmRKSt9nothrow_t`; keeps `-Wl,--wrap,malloc` removed.

**Why**: The mandatory purecap flags produce a valid Morello binary. The end-of-line C++-runtime
ordering + `-Wl,-u,_ZnwmRKSt9nothrow_t` force AP_Common's STRONG calloc-backed `operator new` to be
the definition kept over libc++abi's weak non-zeroing one (verified: `_Znwm` tail-calls `calloc`).
This is the link half of the AP43 operator-new invariant — without it, uninitialised pointer
members read garbage capabilities and fault in destructors. Dynamic linking is required for `dlopen`
(AP_Module) to work under musl purecap.

### `Tools/ardupilotwaf/ardupilotwaf.py`

**Change type**: per-vehicle `-rdynamic` for dlopen symbol export (scoped, not on tests)

**What**: Applies `-rdynamic` to **vehicle** binaries only (morello, `vehicle_binary=True`), not to
the gtest test executables.

**Why**: `-rdynamic` exports the vehicle's dynamic symbols so `dlopen`'d AP_Module `.so`s resolve
against the host binary (required for AP_Module; PX4 precedent). A GLOBAL `-rdynamic` breaks the
gtest test link: `--export-dynamic` defeats `-Wl,--gc-sections`, retaining otherwise-dead
per-vehicle `var_info` ctors that are undefined in a test context. Scoping it to vehicles keeps both
the module path and the test link working.

### `libraries/AP_Common/c++.cpp`

**Change type**: AP43 — exclude the dead `__wrap_malloc` under purecap

**What**: Adds `&& !defined(__CHERI_PURE_CAPABILITY__)` to the `__wrap_malloc` `#elif` guard.

**Why**: The morello board drops `-Wl,--wrap,malloc`, so there is no `__real_malloc` for
`__wrap_malloc` to call. Compiling the wrapper would leave `c++.o` with an unresolved
`__real_malloc`, causing the linker to exclude the whole translation unit — and with it the
zeroing `operator new` defined below it — so libc++abi's non-zeroing `operator new` is used and the
"new always zeroes" invariant silently breaks (AP43). Excluding the wrapper lets `c++.o` link
cleanly so the calloc-backed `operator new` is the one used.

### `libraries/AP_HAL/Device.h`

**Change type**: AP43 — value-initialise `_checked{}`

**What**: Changes the `_checked` member aggregate to be value-initialised (`} _checked{};`) so
`_checked.regs` starts as a NULL capability.

**Why**: Defence-in-depth for the operator-new invariant: `~Device()` does `delete[] _checked.regs`.
If `_checked.regs` holds an untagged garbage capability (because the zeroing operator new was not
linked), the delete faults `SEGV_CPERR` in `free()`. Value-initialisation makes the pointer NULL
regardless of allocator behavior.

### `libraries/AP_NavEKF/EKF_Buffer.cpp`

**Change type**: AP43 — initialise `buffer(nullptr)` in `ekf_imu_buffer` ctor

**What**: Adds `buffer(nullptr)` to the `ekf_imu_buffer` constructor initialiser list.

**Why**: `init()` does `if (buffer != nullptr) free(buffer)`. Upstream left `buffer` uninitialised;
on a conventional target a fresh-heap zero usually hides it, but under CHERI a dirty heap yields a
non-zero UNTAGGED capability that passes `!= nullptr` and faults `SEGV_CPERR` inside `free()`.
The sibling `ekf_ring_buffer` constructor already initialises `buffer(nullptr)`. An upstream latent
bug exposed by CHERI.

### `libraries/AP_Param/AP_Param.cpp`

**Change type**: AP01/AP02/AP03 — pointer provenance / byte-offset arithmetic (+ AP49 residual)

**What**: Reworks the parameter base/offset machinery to carry a provenance-preserving `char*`
base plus byte offsets instead of `ptrdiff_t` integer bases; fixes cast-align and pointer
arithmetic so capabilities are derived from a live base rather than rebuilt from an integer
(largest single-file change, +52/-49).

**Why**: Under purecap, reconstructing a pointer from a `ptrdiff_t` destroys the capability tag
(AP01) and the GroupInfo/Info discriminated storage must be read without integer round-trips
(AP02); alignment must be computed with `__builtin_align_*`-style arithmetic on a live capability,
not an integer mask (AP03). The tag-preserving `char*+offset` loads draw 7 benign
`-Wcheri-inefficient` hints (AP49) — see Accepted Residual; the compiler auto-uses a tag-preserving
`memcpy`, so the loads are correct, just flagged as not maximally efficient.

### `libraries/AP_Param/AP_Param.h`

**Change type**: AP02/AP12 — `get_base` signature + drop PACKED on a capability-bearing struct

**What**: Changes `get_base(const struct Info&, ptrdiff_t&)` to `get_base(..., char*&)`; drops
`PACKED` from `struct param_save { AP_Param *param; bool force_save; }` under
`__CHERI_PURE_CAPABILITY__`.

**Why**: `char*&` carries provenance for the AP_Param.cpp rework (AP02). `param_save` holds an
`AP_Param*` capability and is pushed/popped through an `ObjectBuffer` ring; `PACKED` would force the
16-byte capability onto a non-16-byte boundary and strip its tag on store/load (AP12). Removing
PACKED keeps the capability member naturally aligned. (The ring byte-copy itself was investigated
and proven tag-safe: 32-byte elements, 16-aligned slots, no wrap-split — not a fault source.)

### `libraries/AP_Common/AP_FWVersion.h`

**Change type**: AP12 — drop PACKED on a struct whose fields include capability-sized data

**What**: Compiles `AP_FWVersion` without `PACKED` under `__CHERI_PURE_CAPABILITY__`.

**Why**: PACKED under purecap misaligns 16-byte capability-sized members and destroys tags on
access. The non-packed layout keeps them aligned; the struct is not a wire format so layout change
is safe.

### `libraries/AP_HAL/utility/print_vprintf.cpp`

**Change type**: AP59/AP07 — read `%p` as a pointer-width capability

**What**: The `case 'p'` path consumed `va_arg(ap, unsigned int)` (4 bytes); changed to consume a
real `void*`.

**Why**: Reading a 16-byte capability as a 4-byte `unsigned int` truncates the pointer AND desyncs
the vararg cursor for every following conversion (AP59/AP07). Consuming a `void*` reads the full
capability and keeps the cursor aligned.

### `libraries/AP_HAL_SITL/UART_utils.cpp`

**Change type**: musl / purecap header compatibility guard

**What**: Adds `|| defined(__CHERI_PURE_CAPABILITY__)` to the `USE_TERMIOS` guard so the termios
path (not the Linux `asm/ioctls.h` path) is used under purecap.

**Why**: The Linux `asm/ioctls.h` low-level path is not usable under the purecap musl sysroot;
routing the morello build through the portable termios path avoids the incompatible UAPI header.

### `libraries/AP_Networking/wscript`

**Change type**: Stage C — enable networking on morello via the SITL host-socket backend (no lwip)

**What**: Adds a `morello` branch, before the generic clang early-return, that adds ONLY the
`libraries/AP_Networking/config` include path (for `AP_Networking.cpp`'s `#include <lwipopts.h>`)
and returns without pulling lwip sources.

**Why**: The morello (SITL) board's active backend is `AP_NETWORKING_BACKEND_SITL` (host BSD
sockets); `AP_NETWORKING_NEED_LWIP == (CHIBIOS || PPP)` is false, so lwip is not needed. The only
dependency is the `lwipopts.h` header, whose further includes are board-gated (ChibiOS/Apple only)
and resolve to in-tree AP_HAL headers on morello — so no `modules/lwip` submodule is required.

### `libraries/SITL/tests/wscript`

**Change type**: Stage B — relax the BOARD guard to build 4 SITL/tests cases under purecap

**What**: Changes the guard from `if bld.env.BOARD != 'sitl': return` to exclude only boards not in
`('sitl', 'morello')`.

**Why**: `test_sim_ms5611` and `test_sim_ms5525` (4 gtest cases) were gated to BOARD==sitl only.
Including `morello` builds them as purecap test executables so they are exercised by the gate
(raising the suite from 49 to 51 execs, 857→861 gated cases). No purecap scope reduction; the
cases compile clean (0 CHERI warnings) and link purecap.

### `libraries/AP_Common/tests/test_cpp.cpp` (TEST FILE)

**Change type**: AP11 — `sizeof(void*)` portability (NOT assertion-masking)

**What**: Replaces a hard-coded `sizeof(pointer) == 8` expectation with `sizeof(void*)`.

**Why**: A pointer is 16 bytes under purecap; the literal `8` was the bug, and the CHERI value is
correct. This fixes a portability assumption in the TEST itself — no assertion was changed to match
broken program output.

### `libraries/AP_HAL/tests/test_prescaler.cpp` (TEST FILE)

**Change type**: AP17 — portable one-past-end bounds guard (NOT assertion-masking)

**What**: Replaces a `sizeof()` taken on an incomplete in-class array type with a static element
count defined where the array is complete; keeps the array bounds check.

**Why**: The original `sizeof()` on an incomplete array type is rejected by g++ (the native oracle)
under `-Wfatal-errors`, which BROKE the oracle build; the bounds check (CHERI-relevant, prevents an
out-of-bounds capability deref) is preserved via a portable count. A test-portability/UB fix, not a
weakened assertion.

### `libraries/AP_Common/tests/test_nmea_vaprint.cpp` (TEST FILE)

**Change type**: AP80-family — musl calloc-reentrancy arena (NOT assertion-masking)

**What**: The test's interposed global `malloc()` called `calloc()`; under static musl `calloc()`
re-enters the public `malloc` symbol → infinite recursion / `SEGV_CPERR` in `mallocmap_find`.
Backed `malloc()`+`calloc()` with a 16-byte-aligned static zeroed bump arena, preserving the
failure-injection semantics.

**Why**: glibc's `calloc` never calls the public `malloc`, so the upstream interposer only works on
the gcc oracle; under purecap musl it faults. The arena makes the interposer work on both toolchains
with identical test semantics — a CHERI/musl-portability fix, no assertion changed.

### `libraries/AP_Common/tests/test_expandingstring.cpp` (TEST FILE)

**Change type**: CHERI-detected UB — null-terminate before `%s` (NOT assertion-masking)

**What**: Null-terminates the `long_string[2048]` buffer before passing it to `printf("%s", ...)`.

**Why**: `%s` on a non-NUL-terminated buffer reads past the end — undefined behavior that CHERI
turns into a bounds fault. Terminating the string fixes the TEST's UB; the assertion is unchanged.

## Accepted Residual (13 benign CHERI warnings — raw count, nothing suppressed)

A clean full build reports 13 CHERI warnings, declared as `build.accepted_residual=13` in the
port-notes header (there is no project.yaml field for it; `metrics.cheri_faults` is 0 — these are
warnings, not runtime faults). None are suppressed with `-Wno-cheri*`:

- **7× AP49** `-Wcheri-inefficient` in `AP_Param.cpp` — benign efficiency hints on the correct,
  tag-preserving `char*+offset` loads from the committed fix. The compiler auto-uses a
  tag-preserving `memcpy`; the AP49 memcpy form is the documented alternative, deferred to avoid
  perturbing the test-green hot path.
- **4× AP15** `-Wcheri-capability-misuse` in `SIM_RAMTRON.cpp` / `SIM_JEDEC.cpp` — pristine
  baseline `spi_ioc_transfer` `__u64 tx_buf/rx_buf` casts: the irreducible kernel-UAPI
  address-only ioctl ABI (the PX4-accepted spidev/i2c `__u64` site). Not exercised by the 0-fault
  suite.
- **2× AP01** `-Wcheri-capability-misuse` in Lua `lcode.c` / `lapi.c` — pristine baseline; Lua-VM
  hardening is explicitly out of scope per the user decision.

## Disabled Features

- **lwip TCP/IP stack**: not compiled. The SITL host-socket networking backend does not need it;
  only the in-tree `lwipopts.h` header path is referenced.
- **ChibiOS / ESP32 / QURT HALs**: not built (SITL/morello board only).

## Known Limitations

- **AP54 de-risked, not eliminated by proof-of-absence.** `dlopen`/`dlsym` resolve with valid tags
  under musl purecap dynamic and the full vehicle + autotest run is 0-fault, but AP_Module exercises
  a hook-based registered-module ABI; arbitrary third-party `.so`s are not part of the gate.
- **14 pre-existing non-CHERI failures** (fail BOTH the native oracle and purecap, non-blocking):
  10 `HAL_DEBUG_BUILD`-gated `EXPECT_EXIT` death tests (neither config defines `HAL_DEBUG_BUILD`,
  so the child never aborts) + AP_Baro / `MathTest.Constrain` / `VectorTest.Rotations` clang-vs-gcc
  floating-point codegen divergence. These are not CHERI bugs and cannot be fixed by the port.
