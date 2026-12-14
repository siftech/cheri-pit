# Qt Base CHERI purecap toolchain file (Morello / CHERI Linux / musl)
# Native build — purecap binaries run via qemu-user, so no cross-compilation
# complexity needed. moc/rcc/uic build and execute as purecap.

set(CMAKE_C_COMPILER /morello/llvm/bin/clang)
set(CMAKE_CXX_COMPILER /morello/llvm/bin/clang++)
set(CMAKE_ASM_COMPILER /morello/llvm/bin/clang)
set(CMAKE_AR /morello/llvm/bin/llvm-ar)
set(CMAKE_RANLIB /morello/llvm/bin/llvm-ranlib)
set(CMAKE_NM /morello/llvm/bin/llvm-nm)
set(CMAKE_STRIP /morello/llvm/bin/llvm-strip)
set(CMAKE_OBJDUMP /morello/llvm/bin/llvm-objdump)

set(CHERI_TARGET "aarch64-linux-musl_purecap")
set(CHERI_PURECAP_FLAGS "--target=${CHERI_TARGET} -march=morello -mabi=purecap --sysroot=/morello/musl -rtlib=compiler-rt -femulated-tls -fno-stack-protector")
set(CHERI_WARN_FLAGS "-Wcheri -Wcheri-capability-misuse -Wcheri-provenance")

set(CMAKE_C_FLAGS_INIT "${CHERI_PURECAP_FLAGS} ${CHERI_WARN_FLAGS} -Wno-error")
set(CMAKE_CXX_FLAGS_INIT "${CHERI_PURECAP_FLAGS} ${CHERI_WARN_FLAGS} -Wno-error")
set(CMAKE_ASM_FLAGS_INIT "${CHERI_PURECAP_FLAGS}")
# AP54: EXECUTABLES link libc++abi + libunwind STATICALLY. The musl purecap
# SHARED libc++abi has a Morello dynamic-linker defect: __dynamic_cast /
# __class_type_info::can_catch walk base-class type_info through a capability
# that the loader does not correctly tag/bound, so catching an exception whose
# type derives from a base (e.g. std::exception) faults with CHERIBNDERR (0xc).
# Minimal non-Qt repro: `struct E:std::exception{}; try{throw E{};}
# catch(const std::exception&){}` crashes with shared libc++abi, works static.
# We scope this to executables (where the catch/landing-pads live): a static
# libc++abi cannot go into a -shared library because its thread-atexit TLS uses
# R_AARCH64_TLSLE relocations invalid in -shared. Shared libs keep dynamic
# libc++abi; the exe's static copy owns the exception runtime at process scope.
set(CHERI_STATIC_CXXABI "-Wl,-Bstatic -lc++abi -lunwind -Wl,-Bdynamic")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld ${CHERI_PURECAP_FLAGS} ${CHERI_STATIC_CXXABI}")
# Shared/module libraries keep the DYNAMIC libc++abi + libunwind (a static
# libc++abi cannot link into a -shared object: its thread-atexit TLS needs
# R_AARCH64_TLSLE relocations that are invalid in -shared).
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld ${CHERI_PURECAP_FLAGS} -lc++abi -lunwind")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld ${CHERI_PURECAP_FLAGS} -lc++abi -lunwind")

set(CMAKE_SYSROOT /morello/musl)

# C++ runtime — needed when skipping compiler detection. Only libc++ is a
# standard library for every target; libc++abi/libunwind are added per link
# type above (static into executables, dynamic into shared/module libs) so the
# executable's static libc++abi wins symbol resolution over the defective
# shared one (see AP54 note on EXE_LINKER_FLAGS).
set(CMAKE_CXX_STANDARD_LIBRARIES "-lc++")

# Skip try-compile probes that may fail on CHERI
set(CMAKE_C_COMPILER_WORKS TRUE)
set(CMAKE_CXX_COMPILER_WORKS TRUE)

set(CMAKE_FIND_ROOT_PATH /morello/musl)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
