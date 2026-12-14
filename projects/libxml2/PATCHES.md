# libxml2 — CHERI Linux (Morello) Port Patches

**Project**: libxml2 v2.15.3
**Total files changed**: 1
**Lines added/removed**: +17 / -1
**Patch file**: `cherilinux.patch`

## Summary

libxml2 v2.15.3 is almost CHERI-clean out of the tree: the upstream realloc-relocation
rework (MR 200, merged into this baseline) already derives all relocated/offset-rebased
pointers from live capabilities (`ctxt->input->base + offset`) rather than from bare
integers, and the `XML_INT_TO_PTR`/`XML_PTR_TO_INT` hash-slot idiom uses `intptr_t`
(16 bytes on purecap) for integer-only values that are never dereferenced. A full-feature
purecap build — shared library + threads + TLS + zlib + modules/dlopen — compiles and links
with **zero** CHERI warnings.

The one genuine CHERI defect is in thread-local global state. With `LIBXML2_WITH_TLS=ON`,
`globals.c` selects a `_Thread_local xmlGlobalState` aggregate. That aggregate is full of
capability members (the `malloc`/`free`/`genericError`/`structuredError` function pointers, an
embedded `xmlError lastError` with pointer fields, the generic/structured error contexts, and
`treeIndentString`). On this Morello-Linux/musl host the runtime TLS image of a 16-byte-aligned
`__thread` aggregate is shifted +16 from where `&globalState` resolves (AP84), and TLSDESC
symbol resolution inside the shared library returns an untagged pointer (AP54). Either way a
capability member loads its neighbor's bytes with the tag cleared, faulting
`SIGSEGV si_code=SEGV_CPERR` (CHERITAG) at the first access — reproduced: the smoke
`xmllint --xpath` run faulted with `si_addr=NULL` before any parsing.

The fix gates the `USE_TLS` definition off under `__CHERI_PURE_CAPABILITY__`, selecting the
already-present `pthread_key_t` per-thread backend, which heap-allocates the per-thread state
(a heap allocation carries correct capability bounds) and installs it via `pthread_setspecific`.

## Design Decisions

- **Full feature set, not a reduced subset.** `BUILD_SHARED_LIBS=ON` + modules (dlopen) +
  threads + TLS + zlib are all enabled, so the port exercises the DSO-relocation (AP54), TLS
  aggregate (AP84), and cross-module capability paths. zlib is a real purecap dependency
  (`deps: [zlib]`, provider `projects/zlib`); iconv/pthreads/libdl come from musl.
  ICU/lzma/readline/python are OFF (no purecap provider).
- **Fix the TLS path rather than disable TLS.** Keeping `LIBXML2_WITH_TLS=ON` and routing
  purecap to the pthread_key backend preserves the feature while avoiding the capability-unsafe
  TLS aggregate. No `#ifdef` wraps a whole function; the gate only chooses between two backends
  upstream already ships.
- **Native same-ref oracle to classify failures.** A pristine v2.15.3 built with host gcc
  (glibc) through the identical `test.sh` harness gives 7656/7656; purecap gives 7632/7632. The
  24-test delta is entirely `runtest` skipping two encoding-gated documents
  (`ebcdic_566012.xml`, `icu_parse_test.xml`) because musl's iconv lacks EBCDIC/IBM1141 and
  EUC-JP that glibc provides — environmental (libc), not a CHERI regression. Zero
  pass-native/fail-purecap failures.

## Changed Files

### `globals.c`

**Change type**: pointer safety fix — thread-local storage backend selection (AP84, AP54)

**What**: Added `&& !defined(__CHERI_PURE_CAPABILITY__)` to the `#if` that defines `USE_TLS`
(around line 97–100, with an explanatory comment block). Under purecap, `USE_TLS` is no longer
defined, so `globals.c` uses its existing `pthread_key_t`/`pthread_setspecific` per-thread-state
backend instead of the `_Thread_local xmlGlobalState` aggregate.

**Why**: The `_Thread_local` aggregate holds capability members. On Morello/musl the TLS image
is offset +16 from `&globalState` (AP84) and TLSDESC resolution in the shared library yields an
untagged pointer (AP54); a capability member then reads mis-tagged bytes and faults
`SEGV_CPERR`/CHERITAG. The pthread_key backend heap-allocates the per-thread state, so every
capability member is stored at a correctly-bounded, correctly-tagged address.

## Test Harness Note (not a source change)

`projects/libxml2/test.sh` broadens the strace fault-count regex from the hex-only
`si_code=0x[abcd]` to `si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|BUS_ADRALN`. On this Morello-Linux/musl
host strace renders CHERITAG (`0xa`) *symbolically* as `SEGV_CPERR`, so a hex-only gate is blind
to the single most common CHERI fault — it is exactly what the prior hollow port's gate missed.
The broadened regex only *adds* matches (it can never create a false negative) and is what caught
the TLS fault above. `test.sh` also runs the full 11-binary suite plus the vendored W3C
conformance set and asserts a nonzero test count — no scope reduction, no `|| true`.

## Disabled Features

- **ICU, lzma, readline**: no purecap provider in the sysroot — kept OFF (would need their own
  ports first). Core XML features (html/xpath/xinclude/schemas/schematron/relaxng/catalog/c14n/
  regexp/valid/reader/writer/pattern/push) are all ON.

## Known Limitations

- **Python bindings: OUT OF SCOPE.** Attempted best-effort against the ported purecap CPython
  3.13.3. The CHERI dimension *works* — a purecap dlopen'd C extension linking the built
  `libxml2.so` imports and does real cross-module capability work (2000× node create/accessor/
  serialize) with **0 CHERI faults**, empirically disproving the AP54 concern for a dlopen'd
  purecap CPython extension reaching libpython + libxml2 globals/TLS on this host (a positive
  finding worth a guide note). The blocker is **non-CHERI**: libxml2's doxygen-driven
  `python/generator.py` emits a drastically incomplete binding (~75 wrappers vs ~1500) because
  `doc/Doxyfile`'s `PREDEFINED=XML_TREE_INTERNALS` excludes feature-gated APIs and the doxygen
  1.9.8 output format differs from the generator's expectations. Completing it is disproportionate
  non-CHERI build-tooling with no CHERI risk left to retire, so Python bindings are excluded from
  the shippable recipe.
- Tests were run on this Morello-Linux host; `runtest` correctly skips the two musl-unsupported
  encoding documents noted above (environmental, not CHERI).
