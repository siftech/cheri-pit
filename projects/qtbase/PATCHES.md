# qtbase — CHERI Linux (Morello) Port Patches

**Project**: qtbase
**Total files changed**: 61
**Lines added/removed**: +825 / -64
**Patch file**: `cherilinux.patch`

## Summary

Qt Base v6.11.1 ported to CHERI purecap (ARM Morello / CHERI Linux, musl libc). This recipe
ships a **core-only** build (`FEATURE_gui=OFF`): libQt6Core plus the native code generators
(moc, rcc, uic), all verified `EF_AARCH64_CHERI_PURECAP`. 203 of 213 corelib tests pass; the
10 residuals are external toolchain/libc++/musl defects, fully classified in
`port-notes.md` "## Residual Failures".

The core CHERI problems addressed:

- **Pointer bit-tagging / tagged pointers (AP15, AP58).** Qt stores metadata in the low bits of
  pointers (`QTaggedPointer`, the signal/slot tagged union, the `QProperty` observer list). On
  CHERI a pointer is a 128-bit capability; ORing bits into a `quintptr` and masking them out, or
  type-punning the capability through an integer union member, strips the capability tag and
  yields a non-dereferenceable pointer. These were reworked to single-capability representations
  that keep the tag by masking only the **address component**
  (`__builtin_cheri_address_{get,set}`).
- **Pointer→integer→pointer round-trips and pointer-width integers (AP01, AP02, AP50).** Hashing,
  variant storage, and SBO byte-packing paths that cast capabilities through `quintptr`/`uint64`
  were corrected to extract the address with `ptraddr_t` for arithmetic, and to avoid
  `__intcap` shift arithmetic that is not a flat 128-bit integer across the 64-bit word boundary.
- **Pointer-size assumptions (AP11).** `sizeof(void*) == 16 != sizeof(long)` on CHERI. Size
  dispatch (`QT_POINTER_SIZE`, the `_q_atomicWait` fallback), the static type-size assertions, and
  the `-latomic` force-link were corrected for a 16-byte capability.
- **Capability alignment & provenance in container/text paths (AP03, AP05, AP12, AP41, AP49).**
  Aligned allocation, `q_rotate`, relocatable moves, and `argToQString` were made
  capability-provenance- and alignment-correct so the compiler emits valid inline capability
  loads/stores.
- **Pointer-width overload ambiguity (AP57).** `qPopulationCount`/`qCountTrailingZeroBits`/
  `qCountLeadingZeroBits` were given purecap overloads to disambiguate `unsigned long` vs
  `quintptr`.
- **musl / libc++abi runtime shims (AP07, AP14, AP54, AP70, AP79).** Missing
  `__cxa_thread_atexit_impl`, the `__capability` qualifier leaking into QMetaType names, an
  undersized default thread stack for ~2×-larger purecap frames, and a `pthread_getname_np` EFAULT
  on musl purecap were each addressed at the Qt boundary.

## Design Decisions

- **Core-only scope (`FEATURE_gui=OFF`).** The committed `build.sh` builds libQt6Core and the
  code generators with tests ON. The patch also carries a handful of gui/widgets/network source
  fixes from earlier full-scope cycles; they are harmless no-op-on-core changes and are retained
  so the patch is a faithful record of the source tree.
- **`-O1`, mandatory (AP77).** Morello LLVM 1.9 pervasively miscompiles Qt at `-O2` (69 corelib
  tests). The whole project is built at `-O1`; `build.sh` documents this and must not be reverted.
  This is a toolchain codegen defect to report upstream, not a Qt source bug.
- **Shared libraries, static C++ runtime into executables.** `cheri-purecap-toolchain.cmake`
  links libc++abi + libunwind **statically** into executables (dynamic into `.so`), so that
  exception RTTI whose `type_info` is exe-local resolves correctly (AP54). A static libc++abi
  cannot link into a `-shared` object (its thread-atexit TLS uses `R_AARCH64_TLSLE` relocs invalid
  in `-shared`), so shared libraries keep the dynamic runtime.
- **Bundled 3rdparty.** pcre2, zlib, double-conversion, tinycbor, harfbuzz-ng, and forkfd are
  built from the bundled sources with CHERI flags; no external deps (`deps: []`).

## Changed Files

### `cmake/FindWrapAtomic.cmake`

**Change type**: build / atomics (AP11)

**What**: Probe-gate the `-latomic` link instead of force-linking a nonexistent library.

**Why**: The Morello toolchain inlines 128-bit (capability-width) pointer atomics; force-linking
`-latomic` fails the link. Proven via `llvm-nm` at `-O0/-O1/-O2` that no out-of-line atomic
symbols remain (AP11 pointer-size assumption adjacent).

### `src/corelib/global/qtypes.h`, `src/corelib/global/qtypes.cpp`

**Change type**: pointer-size assumption (AP11, AP15)

**What**: Add the CHERI case to `QT_POINTER_SIZE`/type-size handling and replace the
`sizeof(void*)==sizeof(size_t)` static assertions with CHERI-correct invariants.

**Why**: On CHERI `sizeof(void*)==16` while `sizeof(size_t)==sizeof(long)==8`. The upstream
assertions assume a 4-or-8-byte pointer and fail to compile for purecap.

### `src/corelib/thread/qatomicwait.cpp`

**Change type**: pointer-size assumption (AP11)

**What**: Add `case 16` (`sizeof(void*)`) to the `_q_atomicWait` fallback size dispatch (via
`quint128`).

**Why**: The fallback only handled sizes 1/2/4/8 and hit `Q_UNREACHABLE` otherwise;
`atomic_wait` on a pointer (`_voidp` variants) is 16 bytes on CHERI and crashed.

### `src/corelib/global/qmalloc.cpp` *(via `src/corelib/text/qlatin1stringview.h`)* / `src/corelib/text/qlatin1stringview.h`

**Change type**: alignment / pointer safety (AP12)

**What**: Fix the aligned-allocation ctor-init order so capability-alignment arithmetic is
well-defined.

**Why**: Capability loads/stores must be 16-byte aligned; undefined init order left the alignment
computation reading uninitialized state.

### `src/corelib/tools/qtaggedpointer.h`

**Change type**: pointer bit-tagging (AP15, AP58)

**What**: Make `QTaggedPointer` a single 16-byte capability with the tag stored in the **address
component** (masked via `__builtin_cheri_address_{get,set}`), reverting an intermediate two-field
(24-byte) layout.

**Why**: ORing tag bits into a `quintptr` strips the capability tag. The two-field layout broke
the pointer-slot aliasing the `QProperty` observer list relies on (CHERIBNDERR during observer
unlink). Address-component masking preserves tag and provenance while keeping the 16-byte layout.

### `src/corelib/kernel/qpropertyprivate.h`, `src/corelib/kernel/qproperty.h`, `src/corelib/kernel/qproperty_p.h`, `src/corelib/kernel/qproperty.cpp`

**Change type**: pointer bit-tagging / pointer-width arithmetic (AP15, AP50, AP58)

**What**: Adapt the `QProperty` binding/observer machinery to the single-capability tagged pointer
and use `ptraddr_t` address extraction for the bitwise bookkeeping.

**Why**: The observer list depends on tagged-pointer slot aliasing; mixing capability and integer
operands in the bit bookkeeping gives ambiguous provenance (AP50).

### `src/corelib/kernel/qobject_p_p.h`, `src/corelib/kernel/qobject.cpp`

**Change type**: pointer bit-tagging / struct-atomic tag strip (AP15)

**What**: Make `TaggedSignalVector` single-capability, and store the orphaned-connection list head
in `std::atomic<void*>` instead of `std::atomic<TaggedSignalVector>` (a struct), converting at the
atomic boundary.

**Why**: A struct-typed `std::atomic` is lowered to a 128-bit integer blob on Morello, which
strips the capability tag on every load/store; the pointer type preserves it.

### `src/corelib/kernel/qmetatype.h`

**Change type**: type-name normalization (AP07, AP15)

**What**: Strip clang's trailing `__capability` pointer qualifier from QMetaType names in
`QTypeNormalizer`.

**Why**: clang renders pointer types in `__PRETTY_FUNCTION__` as `Foo * __capability` on purecap;
the qualifier is not part of the Qt metatype name and breaks `QMetaType::fromName` /
`invokeMethod()` argument matching against the moc-generated signature.

### `src/corelib/kernel/qvariant.cpp`, `src/corelib/kernel/qvariant.h`, `src/corelib/kernel/qvariant_p.h`

**Change type**: pointer→integer cast in variant storage (AP01)

**What**: Store/retrieve pointers in `QVariant` as capabilities rather than casting through a
pointer-sized integer.

**Why**: A pointer→integer→pointer round-trip destroys the capability tag; the retrieved pointer
is non-dereferenceable.

### `src/corelib/time/qdatetime.cpp`, `src/corelib/time/qdatetime.h`, `src/corelib/time/qtimezone.cpp`, `src/corelib/time/qtimezone.h`

**Change type**: union type-punning of a capability (AP15)

**What**: `QDateTime::Data` copy/move/swap copy the capability member `d`, not the integer
`ShortData` union member.

**Why**: Punning the `QDateTimePrivate*` capability through an integer union slot clears the tag
(AP02-class union-punning); copying the capability member preserves it.

### `src/corelib/text/qstring.cpp`

**Change type**: capability alignment (AP49)

**What**: Assume-align the arg pointer in `argToQString` so the compiler emits an inline
capability load.

**Why**: An unaligned capability load/store faults (`BUS_ADRALN`); asserting the known alignment
lets codegen use the inline-capability path.

### `src/corelib/text/qlatin1stringview.h`, `src/corelib/thread/qbasicatomic.h`, `src/corelib/tools/qalgorithms.h`

**Change type**: pointer-width overload ambiguity (AP50, AP57)

**What**: Add purecap pointer-width bit-op overloads for `qPopulationCount` /
`qCountTrailingZeroBits` / `qCountLeadingZeroBits`, and extract the address component for the
bitwise ops in the atomic helpers.

**Why**: `quintptr` (16 bytes) and `unsigned long` (8 bytes) are distinct on CHERI, making the
bit-op overload set ambiguous; binary bit ops on two capability operands have ambiguous
provenance (AP50).

### `src/corelib/tools/qalgorithms.h`, `src/corelib/tools/qcontainertools_impl.h`

**Change type**: capability-preserving rotate / relocate (AP05, AP41)

**What**: `q_rotate` and the relocatable fast path move elements at element granularity so
capability tags survive; the raw-byte fast path is gated off on purecap.

**Why**: A `memmove`-style raw-byte relocation of a buffer containing capabilities clears their
tags; element-granularity moves preserve them.

### `src/corelib/tools/qversionnumber.h`

**Change type**: SBO byte-pack through `__intcap` (AP02)

**What**: Use the portable byte-array inline-segment path on `__CHERI_PURE_CAPABILITY__` instead
of shifting bytes into a `quintptr`.

**Why**: `quintptr` is `unsigned __intcap`; `__intcap` shift arithmetic is not a flat 128-bit
integer once a shift crosses the 64-bit boundary, so versions with >7 segments stored garbled
bytes and compared equal when distinct.

### `src/corelib/tools/qarraydata.h`, `src/corelib/tools/qarraydataops.h`

**Change type**: capability alignment / provenance (AP03, AP49)

**What**: Preserve capability provenance in `QArrayData` allocation (`__builtin_align_up`) and
assume-align the inline capability access path in the array-data ops.

**Why**: Address arithmetic via integer round-trips loses provenance; unaligned capability access
faults.

### `src/corelib/global/qglobal.cpp`

**Change type**: musl runtime shim (AP54)

**What**: Provide a weak `__cxa_thread_atexit_impl` that forwards to `__cxa_atexit`.

**Why**: musl provides neither `__cxa_thread_atexit` nor `__cxa_thread_atexit_impl`, yet
libc++abi references the latter through the PLT; the unresolved slot resolves to garbage and the
first non-trivial `thread_local` destructor jumps to it (CHERITAG).

### `src/corelib/global/qlogging.cpp`

**Change type**: musl variadic-syscall EFAULT (AP79)

**What**: `qt_append_thread_name_to` issues `prctl(PR_GET_NAME, name)` directly for the calling
thread under Linux + purecap.

**Why**: musl's `pthread_getname_np(pthread_self(), …)` reaches the kernel's variadic `prctl` with
an untagged buffer pointer and is rejected with EFAULT, silently dropping the thread name from
`%{threadname}` log patterns.

### `src/corelib/thread/qthread_unix.cpp`

**Change type**: undersized thread stack (AP14, AP70)

**What**: `QThread::start` raises the default thread stack to `512K*(sizeof(void*)/8)` = 1 MB under
purecap when the caller sets no explicit size; `QThread::stackSize()` reporting is unchanged.

**Why**: musl's ~128 KB default thread stack overflows the recursive JSON parser (nesting depth
1024) because purecap C frames are ~2× larger than 64-bit frames.

### `src/corelib/global/qrandom.cpp`, `src/corelib/io/qprocess_unix.cpp`, `src/corelib/serialization/qcborstreamreader.cpp`

**Change type**: pointer→integer cast (AP01)

**What**: Extract the address with `ptraddr_t` for the integer-arithmetic uses (entropy mixing,
fd/pointer bookkeeping, CBOR offset math) instead of casting the capability to an integer and back.

**Why**: A pointer→integer→pointer round-trip destroys the tag; `ptraddr_t` is the correct type
for address arithmetic that does not round-trip to a pointer.

### `src/corelib/io/qresource.cpp`, `src/corelib/kernel/qeventloop.cpp`, `src/corelib/thread/qsemaphore.cpp`

**Change type**: pointer-width arithmetic (AP50)

**What**: Use `ptraddr_t` / address extraction for the bitwise and comparison bookkeeping.

**Why**: Bitwise ops on two capability operands have ambiguous provenance; only the address
component is meaningful for these computations.

### `src/testlib/qbenchmark_p.h`

**Change type**: feature gate (AP11-adjacent)

**What**: Exclude the Linux perf-events benchmark backend on `__CHERI_PURE_CAPABILITY__`.

**Why**: The perf-events measurement path is not purecap-ready in this sysroot; gating it keeps
the test framework buildable. Not a test-assertion change.

### `src/testlib/qsignaldumper.cpp`

**Change type**: pointer printing (AP07)

**What**: Print caller/addr pointers via `__builtin_cheri_address_get(...)` rather than a
capability-width format.

**Why**: Printing a capability with an integer format (AP07) is wrong-width; the signal dumper
needs only the address for its diagnostic string. Not a test-assertion change.

### `src/corelib/kernel/qeventloop.h`, `src/corelib/kernel/qvariant_p.h`, `src/corelib/serialization/qcborvalue_p.h`, `src/corelib/thread/qatomic_cxx11.h`, `src/corelib/thread/qfutex_linux_p.h`, `src/corelib/thread/qreadwritelock.cpp`, `src/corelib/thread/qreadwritelock.h`, `src/corelib/tools/qhash.cpp`, `src/corelib/tools/qhashfunctions.h`, `src/corelib/time/*` headers, `src/corelib/global/qsimd.cpp`, `src/corelib/io/qfilesystemengine_unix.cpp`

**Change type**: supporting pointer-width / provenance adjustments (AP01, AP11, AP50)

**What**: Companion changes to the above: pointer-width-correct typedefs, address-based hashing,
capability-safe atomic/lock helper signatures, and 16-byte-aware size handling.

**Why**: These are the minimal type/width corrections required so the primary fixes compile and
link cleanly for purecap without suppressing any CHERI warning.

### Bundled 3rdparty — `src/3rdparty/forkfd/forkfd.c`, `src/3rdparty/harfbuzz-ng/src/hb-null.hh`, `src/3rdparty/pcre2/src/config.h`, `src/3rdparty/pcre2/src/pcre2_serialize.c`

**Change type**: purecap build / capability safety in bundled libraries

**What**: Small purecap-build and capability-safety corrections in the bundled dependencies
(pcre2 serialization offset handling, harfbuzz null-object, forkfd, pcre2 config).

**Why**: The bundled libraries are compiled with the purecap toolchain and must be
capability-safe themselves; these are the minimal changes to build and run cleanly.

### gui / widgets / network source fixes (out of core-only scope) — `src/gui/kernel/qwindow.cpp`, `src/gui/painting/qpaintengine_raster.cpp`, `src/gui/painting/qregion.cpp`, `src/network/socket/qsocks5socketengine.cpp`, `src/plugins/platforms/minimal/qminimalbackingstore.cpp`, `src/widgets/kernel/qwidget.cpp`, `src/widgets/widgets/qdockarealayout.cpp`, `src/widgets/widgets/qmainwindowlayout.cpp`

**Change type**: capability alignment / pointer-width (AP03, AP49)

**What**: Capability-alignment and pointer-width corrections from earlier full-scope cycles.

**Why**: Retained in the patch as a faithful record of the tree. They are **not built** in the
shipped core-only configuration (`FEATURE_gui=OFF`) and have no effect on the core-only artifact.

## Disabled Features

- **Gui, Widgets, Network, XML, Concurrent, SQL, DBus, PrintSupport, ICU, OpenSSL** — disabled
  via `FEATURE_*=OFF`. Core-only is the shipped scope; it reduces the port to libQt6Core and the
  native code generators.
- **`-O2` optimization** — forced down to `-O1` project-wide (AP77); see Design Decisions.

## Known Limitations

10 of 213 corelib tests fail at `-O1`. None is a Qt-source CHERI defect; all are classified in
`port-notes.md` "## Residual Failures":

- **IN-SCOPE-BLOCKED (3 — fix lives in the Morello toolchain / libc++):**
  `tst_qanystringview` and both `tst_qthread` sub-failures (shared-Qt libc++abi exception-RTTI
  vtable-bounds defect — repro `_work/qtbase/repro/exc.cpp`); `tst_qmap` (AP69 libc++ `__tree`
  stack-capability bounds).
- **OUT-OF-SCOPE (7):** 4 musl mallocng ≥4 GiB free defect (repro
  `_work/qtbase/repro/musl-free-4gib.c`); `tst_qlatin1stringmatcher` (fails the native same-ref
  oracle too — pre-existing upstream); `tst_qpluginloader` (corrupt-ELF error-string wording);
  `tst_qsharedmemory` (environmental `/dev/shm` key collision — the shm path runs with 0 CHERI
  faults and stores no capability).

No anti-pattern recurs at ≥5 distinct unresolved in-Qt sites; the unresolved faults are
single-site toolchain/libc++/musl defects outside Qt source.
