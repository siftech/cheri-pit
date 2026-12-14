#!/bin/bash

#
# Copyright (c) 2026 Smart Information Flow Technologies, LLC
# SPDX-License-Identifier: MIT
#
# This material is based upon work supported by DARPA and NIWC PAC under Contract
# No. N66001-25-C-4001.
#
# Disclaimer: Any opinions, findings and conclusions or recommendations expressed in
# this material are those of the author(s) and do not necessarily reflect the views of
# DARPA and NIWC PAC.
#

# cpython -- Configure + build for CHERI purecap (Morello). REOPEN: full working port.
# Run from the upstream source root (with cherilinux.patch already applied).
#
# Strategy:
#   * CPython 3.13 build tools (Argument Clinic, freeze_module) use 3.10+ syntax, so we build a
#     NATIVE (non-purecap) host Python 3.13 from THIS source tree into build-host/ first, used
#     both as --with-build-python for the cross-build AND as the native same-ref ORACLE in test.sh
#     (classify CHERI-caused failures vs pre-existing/musl). The host build therefore does NOT pass
#     --disable-test-modules, so the oracle has _testcapi/_testinternalcapi like the target.
#   * ctypes needs libffi, which is NOT in the purecap musl sysroot. We build a purecap static
#     libffi into deps-purecap/ and point CPython's configure at it (--with-system-ffi + LIBFFI_*).
#   * multiprocessing/_posixshmem and ctypes are RE-ENABLED (removed from the prior disable list).
#   * The adaptive specializer remains ENABLE_SPECIALIZATION=0 (AP12) pending a user decision on an
#     architectural inline-cache redesign (see plan.json needs_user_decision / port-notes).
set -euo pipefail

LOGFILE="build.log"
exec > >(tee -a "$LOGFILE") 2>&1

NPROC="$(nproc)"
PURECAP_FLAGS="-march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt --target=aarch64-linux-musl_purecap"
CHERI_WARN="-Wcheri -Wcheri-capability-misuse -Wcheri-provenance"
DEPS_PREFIX="$PWD/deps-purecap"

# ============================================================
# Phase 1: Build native host Python (non-purecap) -- build tool AND native oracle
# ============================================================
# The host build must be a COMPLETE interpreter with its stdlib C extensions: it is the
# native same-ref ORACLE in test.sh. A host python that cannot `import math` makes
# `-m test` die instantly and leaves native-failed.txt empty, which silently mislabels
# EVERY purecap failure as "CHERI-only". The out-of-tree build-host/ gets its OWN empty
# Modules/Setup.local, so the root static-module list does not apply to it and (combined
# with a previously interrupted make) it ended up with only the ~33 core builtins and no
# stdlib extensions. Fix: seed build-host/Modules/Setup.local from the root list BEFORE
# configure so the host builds the SAME modules statically (an oracle that mirrors the
# purecap module set), and gate the "already built" skip on an actual C-extension import.
HOST_OK() { [ -x build-host/python ] && ./build-host/python -c "import _struct, math, array, _socket" >/dev/null 2>&1; }
if ! HOST_OK; then
    echo "=== Building native host Python 3.13 (build tool + native oracle) ==="
    rm -rf build-host
    mkdir -p build-host/Modules
    # NOTE: do NOT seed build-host/Modules/Setup.local with the purecap static list -- that
    # makes _freeze_module link _sha2's Modules/_hacl/libHacl_Hash_SHA2.a before it is built
    # (link error). The host build uses its DEFAULT module config (stdlib extensions as
    # shared .so), which imports fine on the glibc host. The real failure mode we are fixing
    # is an INTERRUPTED host make that left only the ~33 core builtins; the check-clean-src
    # handling below plus the HOST_OK import gate ensure the host build actually completes.

    # The out-of-tree host build runs `check-clean-src`, which REFUSES to build if the
    # source tree already contains in-tree build artifacts. On a FRESH build the host is
    # built first (tree clean) so this is a no-op; but on a REBUILD the purecap in-tree
    # build has already dirtied the tree (python, Programs/python.o, frozen_modules/*.h),
    # and check-clean-src would abort the host build -- which is exactly how the oracle
    # ended up as a bare 33-builtin interpreter. Temporarily hide the three trigger files
    # for the duration of the host build, then restore them (the host build writes only
    # into build-host/ and never reads these from srcdir). A trap guarantees restore.
    CCS_FILES=(python Programs/python.o Python/frozen_modules/importlib._bootstrap.h)
    CCS_STASH="$(mktemp -d)"
    restore_ccs() {
        for f in "${CCS_FILES[@]}"; do
            if [ -e "$CCS_STASH/$(basename "$f")" ] && [ ! -e "$f" ]; then
                mkdir -p "$(dirname "$f")"; mv "$CCS_STASH/$(basename "$f")" "$f"
            fi
        done
        rm -rf "$CCS_STASH"
    }
    trap restore_ccs EXIT
    for f in "${CCS_FILES[@]}"; do
        [ -e "$f" ] && mv "$f" "$CCS_STASH/$(basename "$f")"
    done
    (
        cd build-host
        ../configure \
            --prefix="$PWD/install" \
            --without-ensurepip \
            --without-doc-strings \
            --without-mimalloc \
            --disable-ipv6
        # The shared _sha2.so link recipe uses Modules/_hacl/libHacl_Hash_SHA2.a but lists only
        # sha2module.o as a prerequisite; in the host's SHARED config the .a is never a
        # prerequisite of anything that gets built, so it is never built and _sha2.so always
        # fails to link (upstream Makefile quirk; the purecap build dodges it because _sha2 is
        # static there and the .a is a prerequisite of the final python link). The oracle does
        # NOT need _sha2/hashlib to classify CHERI vs pre-existing failures -- it needs the core
        # extensions (math/_struct/array/_socket). Build the HACL lib explicitly if we can, then
        # `make -k` (keep-going) so one module's link failure does not abort the whole host build.
        # The authoritative gate is the HOST_OK import check after this block.
        make -j"$NPROC" Modules/_hacl/libHacl_Hash_SHA2.a || true
        make -k -j"$NPROC" || make -k -j1 || true
        # The `sharedmods` target (which symlinks the built Modules/*.so into the pybuilddir on
        # sys.path) is SKIPPED under `make -k` when any one module (here _sha2, see above) fails
        # to link, leaving python unable to import the ~65 modules it actually built. Create those
        # symlinks directly so the oracle interpreter can import math/_struct/array/_socket/etc.
        pybd="$(cat pybuilddir.txt 2>/dev/null || echo build/lib.linux-aarch64-3.13)"
        mkdir -p "$pybd"
        for so in Modules/*.so; do [ -e "$so" ] && ln -sf "../../$so" "$pybd/$(basename "$so")"; done
    )
    restore_ccs
    trap - EXIT
    echo "=== Host Python built ==="
    build-host/python --version
    if ! HOST_OK; then
        echo "ERROR: host python cannot import core C extensions -- oracle would be broken"
        ./build-host/python -c "import _struct, math, array, _socket" || true
        exit 1
    fi
    echo "=== Host oracle verified: imports _struct, math, array, _socket ==="
else
    echo "=== Host Python already built and imports C extensions, skipping ==="
    build-host/python --version
fi

# ============================================================
# Phase 1b: Build purecap static libffi for ctypes (not in the sysroot)
# ============================================================
# libffi is a reusable purecap dependency (see "Infra Suggestion" in port-notes). It is built
# project-locally here so the Dockerfile reproduces it with no infra/ edit. Static, so ctypes links
# it directly into the interpreter (consistent with the all-static module policy, AP54).
#
# IMPORTANT: upstream libffi's src/aarch64/sysv.S is plain-aarch64 assembly that does NOT assemble
# under -mabi=purecap (AP10). We use the CHERI-aware fork CTSRD-CHERI/libffi @ v3.4.4-cheriabi,
# which carries Morello capability assembly for ffi_call + closures. It targets CheriBSD, so minor
# Linux/musl build adjustments may be required; the capability asm itself transfers to Morello.
LIBFFI_REPO="https://github.com/CTSRD-CHERI/libffi.git"
LIBFFI_REF="cafc784af4911edb8ea5796b296ec5d25c2d2be5"   # v3.4.4-cheriabi
if [ ! -f "$DEPS_PREFIX/lib/libffi.a" ]; then
    echo "=== Building purecap libffi (CTSRD-CHERI v3.4.4-cheriabi) into $DEPS_PREFIX ==="
    FFI_TMP="$(mktemp -d)"
    git clone "$LIBFFI_REPO" "$FFI_TMP/libffi"
    git -C "$FFI_TMP/libffi" checkout --quiet "$LIBFFI_REF"
    (
        cd "$FFI_TMP/libffi"

        # --- CHERI purecap closure enablement (inline libffi source edits) ---------------
        # ctypes (CFUNCTYPE callbacks) REQUIRE libffi closures. The CTSRD-CHERI fork ships a
        # fully purecap-ported closure path (src/aarch64/ffi.c + capability-register static
        # trampoline asm in src/aarch64/sysv.S, which uses c-registers under purecap), BUT:
        #   1) src/aarch64/ffitarget.h hard-disables it with `#define FFI_CLOSURES 0` for
        #      purecap ("Not implemented yet"), so ffi.h never declares `ffi_closure` and
        #      _ctypes fails to compile (unknown type `ffi_closure`). The guard is stale --
        #      the implementation IS present. Enable it.
        #   2) The purecap-correct closure mechanism is the STATIC trampoline (tramp.c +
        #      trampoline_code_table); the fork's DYNAMIC trampoline writes plain-aarch64
        #      `br x16` code that cannot branch to a capability. So we must NOT disable static
        #      trampolines (drop --disable-exec-static-tramp below).
        #   3) tramp.c calls open_temp_exec_file() but no header declares it in this fork
        #      (a CheriBSD-path omission), so the static-tramp build fails with an implicit-
        #      declaration error on Linux/musl. The function IS defined in closures.c (the
        #      FFI_MMAP_EXEC_WRIT path, which auto-enables on __linux__). Add the prototype.
        # These are DEPENDENCY (libffi) source edits, applied inline here per the
        # build-expat.sh pattern -- they do NOT belong in CPython's cherilinux.patch.
        python3 - <<'PY'
from pathlib import Path

# (1) Enable closures for purecap: the implementation exists; the guard is stale.
ft = Path('src/aarch64/ffitarget.h')
t = ft.read_text()
old = ('#if defined(__CHERI_PURE_CAPABILITY__)\n'
       '/* Not implemented yet for purecap. */\n'
       '#define FFI_CLOSURES 0\n'
       '#else\n'
       '#define FFI_CLOSURES 1\n'
       '#endif')
new = ('#if defined(__CHERI_PURE_CAPABILITY__)\n'
       '/* Closures ARE implemented for purecap in this fork: src/aarch64/ffi.c has the\n'
       ' * capability-aware ffi_prep_closure_loc, and src/aarch64/sysv.S emits the static\n'
       ' * trampoline table with c-registers. Enable it so ffi.h declares `ffi_closure`\n'
       ' * and ctypes (CFUNCTYPE callbacks) can be built. */\n'
       '#define FFI_CLOSURES 1\n'
       '#else\n'
       '#define FFI_CLOSURES 1\n'
       '#endif')
if old not in t:
    raise SystemExit('ffitarget.h: expected FFI_CLOSURES purecap guard not found')
ft.write_text(t.replace(old, new, 1))

# (3) Declare open_temp_exec_file() so the static-trampoline path (tramp.c) compiles on
#     Linux/musl. tramp.c includes <tramp.h> (NOT ffi_common.h), so the prototype must live
#     there. open_temp_exec_file() is defined in closures.c under the FFI_MMAP_EXEC_WRIT path
#     (auto-enabled on __linux__); this fork omits the prototype (CheriBSD never takes the
#     static-tramp temp-file path), which breaks the Linux/musl build with an implicit-
#     declaration error (a hard error in clang's default C mode).
th = Path('include/tramp.h')
t = th.read_text()
anchor = 'void ffi_tramp_free (void *tramp);\n'
decl = ('void ffi_tramp_free (void *tramp);\n\n'
        '/* Return a file descriptor of a temporary zero-sized file in a writable and\n'
        '   executable filesystem. Defined in closures.c (FFI_MMAP_EXEC_WRIT path). */\n'
        'int open_temp_exec_file (void);\n')
if anchor not in t:
    raise SystemExit('tramp.h: ffi_tramp_free anchor not found')
if 'open_temp_exec_file (void);' not in t:
    th.write_text(t.replace(anchor, decl, 1))

# (4) Align `ffi_closure` to 16 under purecap (AP37/AP49 root cause).
#     The struct carries capability members -- the leading `void *ftramp`
#     union arm plus `ffi_cif *cif`, the `fun` function pointer, and
#     `void *user_data` -- but the fork hard-codes
#     `__attribute__((aligned (8)))`. On purecap that is a SUB-capability
#     alignment, so clang (a) warns at ffi.h that the type's alignment (8)
#     is less than the required capability alignment (16)
#     [-Wcheri-capability-misuse], and (b) flags EVERY capability store/load
#     through an `ffi_closure *` as underaligned (non-tag-preserving)
#     [-Wcheri-inefficient]: ffi_prep_closure_loc (src/aarch64/ffi.c) and
#     ffi_closure_alloc / ffi_data_to_code_pointer / ffi_closure_free
#     (src/closures.c). Widening the DECLARED alignment to 16 removes both
#     warning classes at the single root cause. Member offsets are unchanged
#     (the cap-sized union is the first member), so the static-trampoline
#     table layout (FFI_TRAMPOLINE_CLOSURE_OFFSET) and the ABI are unaffected;
#     the struct size merely rounds up to a 16-multiple. libffi backs closures
#     with dlmalloc; edit (5) below raises its MALLOC_ALIGNMENT to 16 under
#     purecap so the stronger alignment actually holds at runtime. Dependency
#     source edit (build-expat.sh pattern) -- NOT part of CPython's cherilinux.patch.
fh = Path('include/ffi.h.in')
t = fh.read_text()
old = ('} ffi_closure\n'
       '#ifdef __GNUC__\n'
       '    __attribute__((aligned (8)))\n'
       '#endif\n'
       '    ;')
new = ('} ffi_closure\n'
       '#if defined(__CHERI_PURE_CAPABILITY__)\n'
       '    __attribute__((aligned (16)))\n'
       '#elif defined(__GNUC__)\n'
       '    __attribute__((aligned (8)))\n'
       '#endif\n'
       '    ;')
if old not in t and '#if defined(__CHERI_PURE_CAPABILITY__)\n    __attribute__((aligned (16)))' not in t:
    raise SystemExit('ffi.h.in: ffi_closure aligned(8) attribute not found')
if old in t:
    fh.write_text(t.replace(old, new, 1))

# (5) Make libffi's bundled dlmalloc (src/dlmalloc.c, #included by closures.c under the
#     FFI_MMAP_EXEC_WRIT path that Linux/musl selects) usable on CHERI purecap. dlmalloc backs
#     ffi_closure_alloc (closures.c:996 `dlmalloc(size)`), so EVERY CFUNCTYPE callback goes
#     through it. The fork targets CheriBSD (which takes FFI_EXEC_TRAMPOLINE_TABLE, not dlmalloc),
#     so dlmalloc was never exercised on purecap and carries two pointer-width assumptions that
#     are fatal here:
#       (a) init_mparams()'s configuration self-check ABORTs when
#           `sizeof(size_t) != sizeof(char*)`. On purecap size_t=8 and char*=16, so this is TRUE
#           on the FIRST ffi_closure_alloc -> abort() (observed: `import ctypes` + plain FFI work,
#           but `CFUNCTYPE(...)()` aborts in init_mparams). The check is a portability guard;
#           dlmalloc stores sizes in size_t fields and pointers in pointer fields (fd/bk/segment
#           bases), and derives chunk<->mem purely by pointer arithmetic (chunk2mem/mem2chunk =
#           (char*)p +/- TWO_SIZE_T_SIZES), all provenance-preserving. size_t<ptr is therefore
#           safe here -- drop only that one term under purecap, keeping every other sanity test.
#       (b) MALLOC_ALIGNMENT defaults to 8. Returned chunks must be 16-aligned so capability
#           members of the ffi_closure land tag-preserving (AP12 custom-allocator alignment).
#           chunk2mem adds TWO_SIZE_T_SIZES (16) and mmap is page-aligned, so 16 is consistent
#           with all of dlmalloc's offset/mask math (CHUNK_ALIGN_MASK becomes 15).
#     Dependency source edit (build-expat.sh pattern) -- NOT CPython's cherilinux.patch.
dm = Path('src/dlmalloc.c')
t = dm.read_text()
old_align = ('#ifndef MALLOC_ALIGNMENT\n'
             '#define MALLOC_ALIGNMENT ((size_t)8U)\n'
             '#endif  /* MALLOC_ALIGNMENT */')
new_align = ('#ifndef MALLOC_ALIGNMENT\n'
             '#if defined(__CHERI_PURE_CAPABILITY__)\n'
             '/* capabilities require 16-byte alignment to preserve their tag (AP12) */\n'
             '#define MALLOC_ALIGNMENT ((size_t)16U)\n'
             '#else\n'
             '#define MALLOC_ALIGNMENT ((size_t)8U)\n'
             '#endif\n'
             '#endif  /* MALLOC_ALIGNMENT */')
if old_align not in t and 'MALLOC_ALIGNMENT ((size_t)16U)' not in t:
    raise SystemExit('dlmalloc.c: MALLOC_ALIGNMENT default block not found')
if old_align in t:
    t = t.replace(old_align, new_align, 1)
old_chk = '    if ((sizeof(size_t) != sizeof(char*)) ||\n'
new_chk = ('    if (\n'
           '#if !defined(__CHERI_PURE_CAPABILITY__)\n'
           '        /* On purecap size_t(8) != char*(16) by design; dlmalloc keeps sizes in\n'
           '           size_t fields and pointers in pointer fields, so this is safe. */\n'
           '        (sizeof(size_t) != sizeof(char*)) ||\n'
           '#endif\n')
if old_chk not in t and '#if !defined(__CHERI_PURE_CAPABILITY__)\n        /* On purecap size_t' not in t:
    raise SystemExit('dlmalloc.c: init_mparams sizeof sanity check not found')
if old_chk in t:
    t = t.replace(old_chk, new_chk, 1)
#     (c) MCHUNK_SIZE = sizeof(malloc_chunk). On purecap the chunk's two freelist pointer fields
#         (fd, bk) are 16 bytes each (vs 8), so MCHUNK_SIZE is 48, not 32 -- no longer a power of
#         two, which trips init_mparams's `(MCHUNK_SIZE & (MCHUNK_SIZE-1)) != 0` guard -> ABORT.
#         That guard is conservative: MCHUNK_SIZE's only algorithmic use is deriving
#         MIN_CHUNK_SIZE = (MCHUNK_SIZE + CHUNK_ALIGN_MASK) & ~CHUNK_ALIGN_MASK (= 48, 16-aligned);
#         bin indexing keys off MIN_CHUNK_SIZE and MALLOC_ALIGNMENT, never MCHUNK_SIZE's
#         power-of-two-ness. Drop just that term under purecap.
old_mck = '        ((MCHUNK_SIZE         & (MCHUNK_SIZE-SIZE_T_ONE))         != 0) ||\n'
new_mck = ('#if !defined(__CHERI_PURE_CAPABILITY__)\n'
           '        /* sizeof(malloc_chunk) is 48 on purecap (16-byte fd/bk), not a power of two;\n'
           '           MIN_CHUNK_SIZE is still correctly 16-aligned, so skip this guard. */\n'
           '        ((MCHUNK_SIZE         & (MCHUNK_SIZE-SIZE_T_ONE))         != 0) ||\n'
           '#endif\n')
if old_mck not in t and '/* sizeof(malloc_chunk) is 48 on purecap' not in t:
    raise SystemExit('dlmalloc.c: init_mparams MCHUNK_SIZE power-of-two guard not found')
if old_mck in t:
    t = t.replace(old_mck, new_mck, 1)
dm.write_text(t)

# (6) Fix the aarch64 static-trampoline table (src/aarch64/sysv.S) for purecap (defense in depth;
#     the actual CFUNCTYPE path on this platform is the dynamic trampoline fixed in edit (7) --
#     static-trampoline global init fails here, see edit (7)). The fork ported the trampoline's
#     REGISTER usage to capabilities (x17 -> c17, br x17 -> br c17) but left two constants at their
#     plain-aarch64 (8-byte-pointer) values. The two stale constants:
#       (a) The data slot `struct tramp_parm { void *data; void *target; }` has `target` at
#           offsetof = sizeof(void*) = GP_REG_SIZE: 8 plain, 16 purecap. The trampoline fetches the
#           target (code) capability with `adr c17, #16372`, where 16372 = map_size(16384) - 20
#           (the adr insn's position) + 8 (target offset for 8-byte pointers). On purecap target is
#           at offset 16, so the correct displacement is 16364 + GP_REG_SIZE (= 16380). With the
#           stale #16372 the trampoline loads a capability straddling data/target, then `br`s to a
#           garbage (odd) address -> SIGBUS BUS_ADRALN on the instruction fetch (observed si_addr
#           ending in 1). The data fetch `adr c17, #16376` (= map_size - 8, target offset 0) is
#           pointer-size-independent and already correct.
#       (b) The trampoline frame `sub sp,sp,#16` / `add sp,sp,#16` allocates room for two
#           pointer-sized slots ([sp] = saved c17, [sp,#GP_REG_SIZE] = closure). On purecap two
#           capabilities need 32 bytes, so #16 under-allocates and clobbers the caller's stack.
#     Both fixes are written as `#(16364 + GP_REG_SIZE)` and `#(2*GP_REG_SIZE)` so they stay correct
#     for plain aarch64 (8) and purecap (16) alike -- GP_REG_SIZE is the libffi macro the surrounding
#     code already uses. AARCH64_TRAMP_MAP_SIZE is a fixed 16384 (ffi_tramp_arch), so the literal
#     map_size terms are safe. Dependency source edit (build-expat.sh pattern), NOT cherilinux.patch.
sv = Path('src/aarch64/sysv.S')
t = sv.read_text()
sub_old = '\tsub\tsp, sp, #16\t\t/* Make space on the stack */'
sub_new = '\tsub\tsp, sp, #(2*GP_REG_SIZE)\t/* Make space on the stack (2 cap/ptr slots) */'
adr_old = '\tadr\tGP_REG(17), #16372\t\t/* Get code address */'
adr_new = '\tadr\tGP_REG(17), #(16364 + GP_REG_SIZE)\t/* Get code address (parm->target @ GP_REG_SIZE) */'
add_old = '\tadd\tsp, sp, #16\t\t\t/* Restore the stack */'
add_new = '\tadd\tsp, sp, #(2*GP_REG_SIZE)\t\t/* Restore the stack */'
if sub_old not in t and '#(2*GP_REG_SIZE)\t/* Make space' not in t:
    raise SystemExit('sysv.S: trampoline sub sp,#16 not found')
if adr_old not in t and '#(16364 + GP_REG_SIZE)' not in t:
    raise SystemExit('sysv.S: trampoline adr #16372 not found')
if add_old not in t and '#(2*GP_REG_SIZE)\t\t/* Restore the stack' not in t:
    raise SystemExit('sysv.S: _alt add sp,#16 not found')
t = t.replace(sub_old, sub_new, 1)
t = t.replace(adr_old, adr_new, 1)
t = t.replace(add_old, add_new)   # both _alt entry points
sv.write_text(t)

# (7) Fix the DYNAMIC closure trampoline for purecap (src/aarch64/ffitarget.h + src/aarch64/ffi.c).
#     This is the closure path actually taken on CHERI-Linux/musl: the static-trampoline table
#     (FFI_EXEC_STATIC_TRAMP) fails its one-time global init here -- ffi_tramp_get_libffi()'s
#     MAP_FIXED remap fails, and the ffi_tramp_get_temp_file() fallback does
#     `write(memfd, tramp_globals.text, 16384)` which returns EFAULT because `&trampoline_code_table`
#     (from ffi_tramp_arch) is a narrowly-bounded code capability that cannot be read for 16 KiB.
#     With ffi_tramp_is_supported()==false, ffi_closure_alloc/ffi_prep_closure_loc use the dynamic
#     trampoline: machine code written into the closure's OWN exec memory (a MAP_PRIVATE RWX page,
#     so it both executes and preserves capability tags), made executable by ffi_clear_cache.
#     The upstream template is plain aarch64 `ldr x16,[tramp+16]; adr x17,tramp; br x16`, which on
#     purecap (a) loads only 8 bytes of the 16-byte target into x16 and (b) `br x16` cannot branch
#     to a capability. TWO deeper purecap facts shape the fix:
#       * `br` must take a CAPABILITY (`br c16`), and the target must be the full 16-byte
#         `ffi_closure_SYSV` sentry -> load it with `ldr c16` from a 16-byte-aligned slot.
#       * ffi_closure_SYSV needs c17 = the closure data pointer to read cif/fn/user_data via
#         `ldp [c17, #FFI_TRAMPOLINE_CLOSURE_OFFSET]`. The upstream trampoline produced c17 with
#         `adr c17,tramp` -- but PC-relative `adr` yields an UNTAGGED capability when PCC is a
#         JIT/mmap'd code region entered by branching to a data/sentry cap (verified empirically on
#         Morello: `adr` inside mmap'd RWX code returns tag=0, len=max, perms=0, even via a sealed
#         sentry). So `adr` cannot be used; c17 must instead be LOADED as a real capability from the
#         trampoline, like the target. The closure's own (writable, tag-preserving) capability is
#         therefore stored in the trampoline and loaded with `ldr c17`.
#     Capability `ldr`-literal requires a 16-byte-aligned PC-relative displacement, and two adjacent
#     4-byte-spaced instructions cannot both reach distinct 16-aligned cap slots -- so the trampoline
#     is widened to 64 bytes (FFI_TRAMPOLINE_SIZE 32 -> 64, which also moves cif to offset 64):
#         +0:  ldr c16, #32      ; target  <- [tramp+32]   (sentry: ffi_closure_SYSV)
#         +4..+12: nop
#         +16: ldr c17, #32      ; closure <- [tramp+48]   (writable closure self-cap)
#         +20: br  c16
#         +32: <ffi_closure_SYSV sentry capability>
#         +48: <closure self capability>
#     `ldr`-literal loads tagged capabilities correctly even in JIT'd code (unlike `adr`), and the
#     closure page is MAP_PRIVATE so the stored caps keep their tags. Morello encodings (verified
#     with clang -mabi=purecap): ldr c16,#32 = 50 00 00 82 ; ldr c17,#32 = 51 00 00 82 ;
#     nop = 1f 20 03 d5 ; br c16 = 00 12 c2 c2. Dependency source edits (build-expat.sh pattern),
#     NOT cherilinux.patch.
#   (7a) ffitarget.h: FFI_TRAMPOLINE_SIZE 32 -> 64 under purecap (FFI_TRAMPOLINE_CLOSURE_OFFSET
#        follows it, moving cif to +64; ffi_closure_SYSV reads via the macro so it tracks automatically).
ftg = Path('src/aarch64/ffitarget.h')
t = ftg.read_text()
ts_old = ('#ifdef __CHERI_PURE_CAPABILITY__\n'
          '#define FFI_TRAMPOLINE_SIZE 32\n'
          '#else\n'
          '#define FFI_TRAMPOLINE_SIZE 24\n'
          '#endif')
ts_new = ('#ifdef __CHERI_PURE_CAPABILITY__\n'
          '/* 64 bytes: 24 of code (two 16-aligned ldr-literal cap loads + br) then two 16-byte\n'
          '   capability slots at +32 (target sentry) and +48 (closure self-cap). See build.sh (7). */\n'
          '#define FFI_TRAMPOLINE_SIZE 64\n'
          '#else\n'
          '#define FFI_TRAMPOLINE_SIZE 24\n'
          '#endif')
if ts_old not in t and '#define FFI_TRAMPOLINE_SIZE 64' not in t:
    raise SystemExit('ffitarget.h: purecap FFI_TRAMPOLINE_SIZE 32 not found')
if ts_old in t:
    ftg.write_text(t.replace(ts_old, ts_new, 1))

#   (7b) ffi.c: purecap trampoline template (24 bytes of code) + store target@+32 and closure@+48.
fc = Path('src/aarch64/ffi.c')
t = fc.read_text()
tramp_old = ('  static const unsigned char trampoline[16] = {\n'
             '    0x90, 0x00, 0x00, 0x58,\t/* ldr\tx16, tramp+16\t*/\n'
             '    0xf1, 0xff, 0xff, 0x10,\t/* adr\tx17, tramp+0\t*/\n'
             '    0x00, 0x02, 0x1f, 0xd6\t/* br\tx16\t\t*/\n'
             '  };')
tramp_new = ('#if defined(__CHERI_PURE_CAPABILITY__)\n'
             '  /* purecap: load target (sentry) and closure (data) as CAPABILITIES via ldr-literal;\n'
             '     adr cannot be used in JIT code (it returns an untagged cap). See build.sh (7). */\n'
             '  static const unsigned char trampoline[24] = {\n'
             '    0x50, 0x00, 0x00, 0x82,\t/* ldr\tc16, tramp+32 (target)  */\n'
             '    0x1f, 0x20, 0x03, 0xd5,\t/* nop\t\t\t*/\n'
             '    0x1f, 0x20, 0x03, 0xd5,\t/* nop\t\t\t*/\n'
             '    0x1f, 0x20, 0x03, 0xd5,\t/* nop\t\t\t*/\n'
             '    0x51, 0x00, 0x00, 0x82,\t/* ldr\tc17, tramp+48 (closure) */\n'
             '    0x00, 0x12, 0xc2, 0xc2\t/* br\tc16\t\t*/\n'
             '  };\n'
             '#else\n'
             '  static const unsigned char trampoline[16] = {\n'
             '    0x90, 0x00, 0x00, 0x58,\t/* ldr\tx16, tramp+16\t*/\n'
             '    0xf1, 0xff, 0xff, 0x10,\t/* adr\tx17, tramp+0\t*/\n'
             '    0x00, 0x02, 0x1f, 0xd6\t/* br\tx16\t\t*/\n'
             '  };\n'
             '#endif')
if tramp_old not in t and 'ldr\tc16, tramp+32 (target)' not in t:
    raise SystemExit('ffi.c: dynamic trampoline template not found')
if tramp_old in t:
    t = t.replace(tramp_old, tramp_new, 1)
store_old = '  *(XREG *)(tramp + 16) = (uintptr_t)start;\n'
store_new = ('#if defined(__CHERI_PURE_CAPABILITY__)\n'
             '  *(XREG *)(tramp + 32) = (uintptr_t)start;    /* target: ffi_closure_SYSV sentry */\n'
             '  *(XREG *)(tramp + 48) = (uintptr_t)closure;  /* data: writable closure self-cap  */\n'
             '#else\n'
             '  *(XREG *)(tramp + 16) = (uintptr_t)start;\n'
             '#endif\n')
if store_old not in t and '*(XREG *)(tramp + 48) = (uintptr_t)closure;' not in t:
    raise SystemExit('ffi.c: trampoline start store not found')
if store_old in t:
    t = t.replace(store_old, store_new, 1)
assert_old = '  _Static_assert(FFI_TRAMPOLINE_SIZE == 16 + sizeof(XREG), "");\n'
assert_new = ('#if defined(__CHERI_PURE_CAPABILITY__)\n'
              '  _Static_assert(FFI_TRAMPOLINE_SIZE == 48 + sizeof(XREG), "");\n'
              '#else\n'
              '  _Static_assert(FFI_TRAMPOLINE_SIZE == 16 + sizeof(XREG), "");\n'
              '#endif\n')
if assert_old not in t and 'FFI_TRAMPOLINE_SIZE == 48 + sizeof(XREG)' not in t:
    raise SystemExit('ffi.c: trampoline _Static_assert not found')
if assert_old in t:
    t = t.replace(assert_old, assert_new, 1)
fc.write_text(t)
PY
        # --------------------------------------------------------------------------------

        # A git checkout of the fork has no generated configure; regenerate with autotools.
        [ -x configure ] || ./autogen.sh
        CC=/morello/llvm/bin/clang \
        CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error -O2 -idirafter /morello/usr/include" \
        LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS}" \
            ./configure \
                --host=aarch64-linux-musl \
                --build="$(uname -m)-pc-linux-gnu" \
                --prefix="$DEPS_PREFIX" \
                --disable-shared --enable-static --disable-docs \
                ac_cv_sizeof_void_p=16 ac_cv_sizeof_long=8 ac_cv_sizeof_size_t=8

        # libffi's config-ml.in emits a GNU-multilib WRAPPER Makefile whenever build and host
        # share a CPU (here both aarch64, differing only glibc->musl). That wrapper's default
        # goal is the phantom "all-configured" target, which has no rule in the per-host build
        # subdir and aborts `make` AFTER libffi.a is already built but BEFORE `make install`.
        # The real automake build tree is the per-host subdir; build and install there directly.
        FFI_BUILD_DIR="."
        for d in */; do
            if [ -f "${d}Makefile" ] && [ -f "${d}fficonfig.h" ]; then
                FFI_BUILD_DIR="$d"; break
            fi
        done
        echo "=== libffi build dir: ${FFI_BUILD_DIR} ==="
        ( cd "$FFI_BUILD_DIR" && make -j"$NPROC" && make install )
    )
    rm -rf "$FFI_TMP"
    echo "=== purecap libffi installed ==="
else
    echo "=== purecap libffi already built, skipping ==="
fi
# libffi may install headers under $DEPS_PREFIX/lib/libffi-*/include on some layouts; normalize.
FFI_INC="$DEPS_PREFIX/include"
if [ ! -f "$FFI_INC/ffi.h" ]; then
    FFI_INC="$(dirname "$(find "$DEPS_PREFIX" -name ffi.h | head -1)")"
fi

# ============================================================
# Phase 2: Configure + build purecap CPython
# ============================================================
CC=/morello/llvm/bin/clang
export CC
# -I/-L for libffi are added to the global flags so configure's ffi.h header probe succeeds too.
# -idirafter /morello/usr/include supplies kernel UAPI headers (not in the musl sysroot).
export CFLAGS="${PURECAP_FLAGS} ${CHERI_WARN} -Wno-error -idirafter /morello/usr/include -I${FFI_INC}"
export LDFLAGS="-fuse-ld=lld ${PURECAP_FLAGS} -L${DEPS_PREFIX}/lib"

echo "=== Configuring cpython for CHERI purecap ==="
if [ ! -f Makefile ] || [ ! -f pyconfig.h ]; then
    ./configure \
        --host=aarch64-linux-musl \
        --build="$(uname -m)-pc-linux-gnu" \
        --with-build-python="$PWD/build-host/python" \
        --with-system-ffi \
        LIBFFI_CFLAGS="-I${FFI_INC}" \
        LIBFFI_LIBS="-L${DEPS_PREFIX}/lib -lffi" \
        --without-ensurepip \
        --without-doc-strings \
        --without-mimalloc \
        --disable-ipv6 \
        --without-readline \
        --without-system-expat \
        --without-system-libmpdec \
        ac_cv_sizeof_void_p=16 \
        ac_cv_sizeof_long=8 \
        ac_cv_sizeof_size_t=8 \
        ac_cv_sizeof_ssize_t=8 \
        ac_cv_sizeof_off_t=8 \
        ac_cv_sizeof_pid_t=4 \
        ac_cv_sizeof_int=4 \
        ac_cv_sizeof_short=2 \
        ac_cv_sizeof_float=4 \
        ac_cv_sizeof_double=8 \
        ac_cv_sizeof_fpos_t=16 \
        ac_cv_sizeof_long_long=8 \
        ac_cv_sizeof_long_double=16 \
        ac_cv_sizeof_wchar_t=4 \
        ac_cv_sizeof_uintptr_t=16 \
        ac_cv_sizeof_time_t=8 \
        ac_cv_sizeof_pthread_t=8 \
        ac_cv_sizeof_pthread_key_t=4 \
        ac_cv_header_execinfo_h=no \
        ac_cv_file__dev_ptmx=yes \
        ac_cv_file__dev_ptc=no \
        ac_cv_broken_sem_getvalue=no \
        ac_cv_working_tzset=yes \
        ac_cv_func_lchmod=no \
        py_cv_module__uuid=n/a
fi

# CHERI purecap: disable the perf stack trampoline (-Xperf /
# sys.activate_stack_trampoline("perf")).  It is a JIT feature: it mmaps a copy
# of the asm trampoline and branches into it.  On Morello Linux userspace mmap
# cannot grant the capability Executive permission, so the JIT code runs in
# Restricted mode where `csp` resolves to a null RCSP and the trampoline faults
# with a capability tag fault at its very first stack store (verified under
# gdb: $rcsp = 0x0).  This is the same fundamental Morello-Linux JIT-execution
# limitation as the external libffi closures and cannot be fixed in-tree.
# Undefine CPython's OWN platform support gate (configure sets it from the host
# CPU, unaware of the purecap ABI) so the broken JIT is compiled out and
# Lib/test/test_perf_profiler.py skips exactly as on any platform that lacks
# the feature (sys.activate_stack_trampoline then cleanly raises
# "perf trampoline not available"; -Xperf becomes a no-op).  Edits only the
# purecap pyconfig.h in the source root; the native host build in build-host/
# keeps its own pyconfig.h and perf support.
if [ -f pyconfig.h ] && grep -q '^#define PY_HAVE_PERF_TRAMPOLINE 1' pyconfig.h; then
    sed -i 's|^#define PY_HAVE_PERF_TRAMPOLINE 1|/* PY_HAVE_PERF_TRAMPOLINE disabled for CHERI purecap: unsupportable Morello JIT (Restricted-mode/RCSP), see projects/cpython/port-notes.md */|' pyconfig.h
    echo "=== CHERI: disabled PY_HAVE_PERF_TRAMPOLINE in purecap pyconfig.h ==="
fi

echo "=== Building cpython for CHERI purecap ==="
make -j"$NPROC"

# Integrity check: scan the build log's compiler invocation lines only.
if grep -E '(^|[[:space:]])(/morello/llvm/bin/clang|clang|cc|gcc|c\+\+|g\+\+)[[:space:]](.*[[:space:]])?-Wno-cheri[-[:alnum:]]*([[:space:]]|$)' "$LOGFILE" 2>/dev/null | grep -qv '^ERROR:'; then
    echo "ERROR: CHERI warning suppression flag (-Wno-cheri*) reached the compiler. Warnings must be FIXED, not suppressed."
    exit 1
fi

# Verify binary
BINARY="python"
if [ -f "$BINARY" ]; then
    echo "=== Build succeeded ==="
    /morello/bin/morello_elf "$BINARY"
else
    echo "ERROR: Binary not found at $BINARY"
    exit 1
fi
