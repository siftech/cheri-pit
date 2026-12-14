---
phase: "Phase 8 (Complete)"
status: "completed"
build_status: "success"
test_status: "success"
pinned_ref: "d6f12ad1c4f70ad3230afd7d86e971421e02fef4"
version: "v1.17.0"
upstream_repo: "https://github.com/PX4/PX4-Autopilot.git"
guide_version: "1.0.40"
difficulty: "high"
cross_compile: false
last_agent: "scribe"
build_fixer_dispatches: 1
test_fixer_dispatches: 1
finalizer_dispatches: 1
convergence:
  build:
    series: [0]
    last_dispatch: 1
  test:
    series: [0]
    last_dispatch: 1
build:
  errors: 0
  cheri_warnings: 0
  purecap_verified: true
test:
  passing: 29
  total: 29
  faults: 0
---
<!--
  This YAML header is the machine-read state bus. It is validated against
  projects/schema/port-notes.schema.json at write time (hook), at finalize, and in CI.
  Enums are hyphenated: status {not-started,in-progress,blocked,completed,failed};
  build_status/test_status {not-started,in-progress,success,failed[,skipped]}.
  `pinned_ref` is the fully-resolved 40-char SHA and MUST equal project.yaml upstream.ref.
  `version` is the human tag/branch (provenance only). `guide_version` is guide/VERSION at
  setup, copied to project.yaml. Prose below is for humans; agents and
  the supervisor read structured state from this header and from the *.json handoff files,
  never by parsing the prose.
-->

<!--
  Structured build/test results (authoritative, from verify-*.sh — not agent self-report) are
  added to the header by the supervisor as the port progresses, e.g.:
    build: { errors: 0, cheri_warnings: 0, binaries_verified: 1, purecap_verified: true }
    test:  { passing: 44, total: 44, faults: 0 }
  The finalizer copies test.{passing,total,faults} straight into project.yaml metrics.
-->


# px4-autopilot CHERI Linux Port — Working Notes

> **Live port: v1.17.0** (pinned `d6f12ad1c4f70ad3230afd7d86e971421e02fef4`). Every `##` section from
> here down to `## Session Log` is the current port's state. The v1.16.2 port is archived at the end
> of this file under `## Prior Port (v1.16.2, …) — reference only`. Its sub-headings are demoted to
> `###` and tagged `[v1.16.2]` so they can't be confused with the live sections. Where this file
> says **UNVERIFIED**, a scout did not confirm the item. Both the structure and patterns scouts hit
> their turn limit, so every UNVERIFIED item is open scan work for later phases.
> **Agents: add new session-log entries to the live `## Session Log` (above the Prior Port
> section). Do not add them at the end of the file.**

## Project Info
- **Upstream repo**: https://github.com/PX4/PX4-Autopilot.git
- **Pinned ref / version**: d6f12ad1c4f70ad3230afd7d86e971421e02fef4 (tag v1.17.0, peeled commit; annotated tag object a5eb12d2ab591251faa009f76b2685b8cc64405d). Tag v1.16.2 is available locally in the scratch tree for diffing.
- **Build system**: CMake superbuild driven by Kconfig `.px4board` files. `-DCONFIG=px4_sitl_<label>` selects `boards/px4/sitl/<label>.px4board`. Label boards are **merged on top of `default.px4board`** (`Tools/kconfig/merge_config.py`, `cmake/kconfig.cmake:50`), so a `cheri.px4board` only needs deltas and has to list explicit `=n` lines. Languages are C and C++ plus Python codegen (uORB via empy, Kconfig). Host tools: CMake 3.31.6, ninja 1.12.1. `/morello/llvm/bin/clang --version` reports clang 15.0.0 on the dev host.
- **Test suite**: the in-binary `tests` systemcmd (`src/systemcmds/tests/`, needs `CONFIG_SYSTEMCMDS_TESTS=y`). `tests all` runs 18 tests on POSIX. Upstream's own SITL harness (`platforms/posix/cmake/sitl_tests.cmake`) runs a 19-test per-test list plus cmd tests. **Which suite to use is open: see Blockers / Open Questions.**
- **Test framework**: PX4 `ut_` unit-test macros inside the px4 binary. GoogleTest/fuzztest is not purecap-viable (see Dependency Assessment).
- **Test runner command**: proposed upstream form: `cd <workdir>; px4 -s <startup script> -t <src>/test_data <src>/ROMFS/px4fmu_test`. The startup script runs `param select/load`, `dataman start`, …, then `tests <name>` or `tests all`. The exact `main.cpp` argument parsing is UNVERIFIED.
- **Binary path**: `build/px4_sitl_<label>/bin/px4` (the prior port used label `cheri`, giving `build/px4_sitl_cheri/bin/px4`)
- **Dependencies**: 4 in-tree submodules (mavlink recursive, libevents, gps/devices, heatshrink), host-only Python codegen packages, and kernel UAPI headers. No infra/deps libraries are needed.
- **Difficulty**: high (header). Prior art exists and its patch applies cleanly. The difficulty comes from the 100%-pass developer hint, which needs real fixes for the 3 tests v1.16.2 wrote off.
- **Existing CHERI patches**: none upstream (zero `__CHERI__`/`cheri`/`purecap`/`morello` hits). The in-repo v1.16.2 `cherilinux.patch` (13 files) passes `git apply --check` at the pinned ref. See Existing CHERI Work.
- **Build status (Phase 4, authoritative verify-build.sh)**: SUCCESS. Compile errors: 0. **CHERI warnings: 0** (accepted residual 0, goal metric 0). `px4` and `examples__dyn_hello.px4mod` both EF_AARCH64_CHERI_PURECAP. 1 build-fixer cycle.
- **Suite choice (resolved)**: full upstream harness + `i2c_spi_cli`, 29 tests (see User Decisions). Earlier "open" notes above are kept for history.
- **Recipe (Phase 6, finalizer)**: `projects/px4-autopilot/` regenerated for v1.17.0. project.yaml: status wip, kind application, deps [], anti_patterns [AP01, AP04, AP07, AP08, AP15, AP51], metrics 27 files +193/-25, 29/29 tests, 0 faults. Supervisor gate: validate-port.sh GATE 0, check-patch.sh PATCH_CHECK 0.
- **Recipe (Phase 8, guide-updater relabel)**: project.yaml `anti_patterns` is now [AP01, AP07, AP08, AP15, AP51, AP78, AP79]; the ioctl `uintptr_t` widening formerly labeled AP04 is AP78, and the musl purecap thread-naming EFAULT workaround is AP79. PATCHES.md relabeled AP04→AP78. Metrics unchanged. Phase 7 local validation: SUCCESS (docker build + 29/29, 0 faults). status stays `wip` until CI's validate-port job flips it to `ported`.
- **Pre-flight inventory**: `_work/px4-autopilot/preflight.json` (schema-valid). It lists 5 candidates: AP08 ×2, AP11 ×2, AP12 ×1.

## Build-Relevant Changes v1.16.2 → v1.17.0
<!-- From structure scout. Full diff: 3748 files, +162803/-69183 -->
1. **`.gitmodules` adds 4 submodules**: `test/fuzztest` (it was FetchContent before), `src/lib/tensorflow_lite_micro/tflite_micro`, `src/drivers/ins/microstrain/mip_sdk` and `src/drivers/ins/sbgecom/sbgECom`. The SITL default board needs none of them.
2. **`default.px4board` changed.** It removes `CONFIG_MODULES_FW_POS_CONTROL` and `CONFIG_MODULES_ROVER_POS_CONTROL` and adds `CONFIG_MODULES_FW_MODE_MANAGER`, `CONFIG_MODULES_FW_LATERAL_LONGITUDINAL_CONTROL` and `CONFIG_DRIVERS_GNSS_SEPTENTRIO`. **The prior `cheri.px4board` heredoc in build.sh still sets the removed options, so it must be regenerated as a delta file.** Whether GNSS_SEPTENTRIO compiles purecap is UNVERIFIED.
3. **The top-level `CMakeLists.txt` moved the testing block** so it now runs before the common flags. `cmake/gtest/gtest.cmake` was removed. With `BUILD_TESTING` it calls `add_subdirectory(test)` and `fuzztest_setup_fuzzing_flags()`, which needs the fuzztest submodule. **Keep `-DCMAKE_TESTING=OFF`. Do not use `CONFIG=px4_sitl_test`**, because that forces CMAKE_TESTING=ON.
4. **The gold linker probe is still at `CMakeLists.txt:282-296`** (`USE_LD_GOLD`, `-fuse-ld=gold`). The prior `if(NOT PX4_CHERI_PURECAP)` guard hunk applies. It is UNVERIFIED whether `-DUSE_LD_GOLD=OFF` (a CMAKE_DEPENDENT_OPTION) can be overridden from the command line, which would avoid the patch.
5. **`cmake/px4_add_common_flags.cmake` changed.** It adds `-Wno-vla-cxx-extension` for Clang (harmless, not a CHERI suppression). The `-fno-rtti` condition now keys on `BUILD_TESTING`.
6. **`platforms/posix/CMakeLists.txt` dropped the FuzzTesting build type and `main_fuzztesting.cpp`.** A new `mavlink_fuzz_tests` target is built only under BUILD_TESTING. `sitl_tests.cmake` lost 14 lines.
7. **`Tools/setup/requirements.txt` adds `lark`** and keeps `empy>=3.3,<4`.
8. **Drift in the previously patched areas** (`git diff --stat 54f0455..d6f12ad` over CMakeLists.txt, src/lib/cdev, platforms/posix and platforms/common/uORB): 9 files, +272/-233, mostly `CMakeLists.txt`, `platforms/posix/CMakeLists.txt`, `SerialImpl.cpp` (+62 of new serial code, which still needs a termios/ioctl cast scan) and the fuzz-test files. The patched hunks did not move enough to conflict.

## Dependency Assessment
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| mavlink (recursive), libevents, gps/devices, heatshrink | N/A (in-tree submodules) | No | No | Selective `git submodule update --init`. **Drop the prior `\|\| true`/`2>/dev/null`**, which hides clone failures. The minimal set is inherited from v1.16.2 and not yet re-verified against v1.17.0 (UNVERIFIED). Configure will name any missing submodule. |
| Python codegen: empy 3.3.4, pyros-genmsg, jinja2, kconfiglib, packaging, pyyaml, jsonschema, toml, future, lark | host-only | No | No | `pip3 install` (the base image sets `PIP_BREAK_SYSTEM_PACKAGES=1`). Verified to install and import on Py3.13.5. Whether the SITL codegen actually uses lark is UNVERIFIED, but including it is cheap. |
| Kernel UAPI headers (`linux/i2c-dev.h`, `linux/spi/spidev.h`, `asm-generic/termbits.h`) | No (`/morello/musl/include` has no `linux/` or `asm*/`) | No | N/A | They are present at `/morello/usr/include` (kernel 6.7 UAPI, carried into the base image). A purecap compile with `-idirafter /morello/usr/include` was verified. **Open decision**: use that flag or keep the prior pasted defines. |
| googletest / fuzztest (+ abseil, re2, protobuf, antlr, forced ASAN) | N/A | No | Yes | `CMAKE_TESTING=OFF`. Not purecap-viable, out of scope. |
| libc++ / libc++abi / libunwind | Yes (sysroot) | N/A | No | Static link, as in the prior port. |
| Do NOT init: fuzztest, tflite_micro, mip_sdk, sbgECom, NuttX/apps, cyphal/uavcan, Micro-XRCE-DDS-Client, zenoh-pico, cyclonedds/rosidl, gz/jmavsim/flightgear/jsbsim | — | — | Yes | Not needed for the pruned SITL board. Whether SITL default enables crypto (monocypher/libtomcrypt/libtommath) is UNVERIFIED. |

## Recommended Configure Flags
- `-DCONFIG=px4_sitl_cheri`, with `boards/px4/sitl/cheri.px4board` written as a **delta on default.px4board**:
  - `CONFIG_SYSTEMCMDS_TESTS=y` (it defaults to n and is not in default.px4board)
  - `CONFIG_MODULES_GYRO_FFT=n` (CMSIS asm)
  - `CONFIG_MODULES_UXRCE_DDS_CLIENT=n`
  - `CONFIG_COMMON_SIMULATION=n`, `CONFIG_SIMULATION_GZ_MSGS=n`, `CONFIG_SIMULATION_GZ_BRIDGE=n`, `CONFIG_SIMULATION_GZ_PLUGINS=n`, `CONFIG_SIMULATION_SENSOR_AGP_SIM=n` (Kconfig symbol names as given by the scout; check them against Kconfig)
  - Do NOT carry over the removed `FW_POS_CONTROL` / `ROVER_POS_CONTROL` symbols
  - `SYSTEMCMDS_DYN`: pending the AP08 decision (Blockers / Open Questions)
- `-DCMAKE_TESTING=OFF` (required, see Build-Relevant Changes #3)
- A CMake toolchain file carrying the mandatory purecap flags and the `PX4_CHERI_PURECAP` marker. The prior "fresh-clone-only regression" happened when that marker was missing from the build.sh heredoc. Possibly also `-idirafter /morello/usr/include` (open decision).
- `-DUSE_LD_GOLD=OFF`: try it, then fall back to the guard hunk (UNVERIFIED)

## Existing CHERI Work
<!-- From research scout (5 web queries; public sources only) -->
| Source | What it is | Usable for this port? |
|--------|-----------|-----------------------|
| [CHERITech25, D. Ferraro, "Capability Based Isolation for UAV Software Stacks: Porting PX4/NuttX to CHERI"](https://cheri-alliance.org/wp-content/uploads/2025/11/4.2-Donato-Ferraro-Capability-Based-Isolation-for-UAV-Software-Stacks-Porting-PX4NuttX-to-CHERI-CHERITech25.pdf) | Minerva Systems / UNIMORE, Dec 2025. Compartmentalizes PX4 modules on NuttX on CVA6-CHERI (RISC-V, FPGA). Cites CVE-2025-5640. The slides were not text-extracted (no PDF tools). | No patches. Different OS, ISA and goal. Context only. |
| ["Biting the CHERI bullet" (arXiv 2504.17904)](https://arxiv.org/pdf/2504.17904) | Survey that mentions unnamed UAV middleware and flight-control ports to CheriBSD/Morello | No code, no project named. Context only. |
| [Linaro linux-morello list](https://op-lists.linaro.org/archives/list/linux-morello@op-lists.linaro.org/thread/RAKADMW3742DVIO7H2GUSTJGIK4BJ7SU/) | Kernel PCuABI changes `unsigned long arg` to `user_uintptr_t` in ioctl handlers | The same pattern as the prior AP04 userspace CDev fix |
| PX4-Autopilot GitHub issues/PRs | Nothing about CHERI or Morello | No upstream CHERI support |
| Buildroot / Void musl notes ([buildroot](https://lists.buildroot.org/pipermail/buildroot/2017-November/207673.html), [void](https://git.charnock.fr/tomcharnock/void-packages/commit/fc10f2c44627c0b2a867e4c346c4a7cf628b4303)) | Some musl versions have `pthread_setname_np` but not `pthread_getname_np` | Supports the prior switch to `prctl(PR_SET_NAME/PR_GET_NAME)` |

**Conclusion:** there are no external purecap Morello/CheriBSD patches for PX4. The only prior art for a Linux purecap port is the in-repo v1.16.2 recipe.

**In-repo v1.16.2 recipe** (commit 89c7201, demoted to `wip` in e6db010, never passed CI validation):
- Baseline `54f0455ffcd755534539a7cf33a09a20bf71d29d`, 13 files (+90/-13), AP04 + AP51, 12/15 `tests all`, 0 CHERI faults.
- **Metrics disagree.** The guide entry (`kb-query.sh --project px4`) says 23 files, +281/-50, baseline `fd50e04a…`. project.yaml and PATCHES.md say 13 files, +90/-13, baseline 54f0455. Treat the recipe files as authoritative. Part of the gap is fixes generated by build.sh heredocs (toolchain file, `cheri.px4board`) rather than carried in the patch.
- **The whole patch applies cleanly to v1.17.0.** Both the patterns and research scouts confirmed `git apply --check` for all 13 files: `CMakeLists.txt` (gold guard), `src/lib/cdev/CDev.hpp`, `src/lib/cdev/posix/cdev_platform.cpp`, `px4_platform_common/posix.h`, `uORB/uORBDeviceNode.{hpp,cpp}`, `uORB/uORBManager.cpp`, `px4_daemon/server.cpp` (AP51), `px4_posix_impl.cpp`, `tasks.cpp`, `px4_sem.cpp`, `gps.cpp` (spidev defines) and `rc/sbus.cpp` (termbits).

**Lessons that carry over to v1.17.0:**
1. **gold vs lld**: the gold probe overrides lld, and gold rejects R_MORELLO relocs. Keep the guard and keep the toolchain-file marker in sync with build.sh.
2. **CDev ioctl ABI (AP04)**: two CDev bases still declare `unsigned long arg`: `src/lib/cdev/CDev.hpp:149` **and `src/lib/drivers/device/CDev.hpp:83`**. Overriders are `led.cpp`, `px4io.cpp` and `IridiumSBD.cpp`. The NuttX protected-build helpers are `orb_ioctl` (uORBManager.hpp:198), `param_ioctl`, `events_ioctl` and `crypto_ioctl`. The prior patch widened only the `src/lib/cdev` chain and the uORB node (see the gaps in Anti-Pattern Scan Results).
3. **AP51 (poll/ppoll EFAULT on syscall restart)** is a Morello kernel artifact: an errno, not a CHERI si_code. Fix it with a capability-validated retry in `px4_daemon/server.cpp`, never a blind retry. Expect it again, and check strace for `ERESTARTNOHAND -> EFAULT`.
4. **Thread naming**: musl/Morello `pthread_setname_np` fails with EFAULT for the calling thread. Use `prctl` in `tasks.cpp` and `px4_posix_impl.cpp`. This is an environment issue, not a capability bug.
5. **px4::atomic with 16-byte capability atomics is fine**: `__atomic_always_lock_free(16,0)==1` on Morello. Don't spend time on it.
6. **Build methodology**: toolchain file, pruned `cheri.px4board`, minimal submodule set, pip codegen packages. Tighten the `|| true` on submodule init.
7. **Test path**: gtest/fuzztest can't be built purecap. Check whether a standalone gtest path now exists before falling back to in-binary tests. The structure scout found that v1.17 makes fuzztest a submodule that pulls abseil, so the in-binary suite remains the path.
8. **Developer-hint conflict**: v1.16.2 wrote off `i2c_spi_cli`, `sleep` and `parameters` as "env-excluded". Each one now needs a real fix (Test Results, Blockers). The prior test.sh also captured `TEST_RC=$?` under `set -e`, which is wrong.

## Anti-Pattern Scan Results
<!-- Main tree only at the pinned ref. Submodules were NOT initialized or scanned. -->
### Preflight inventory (`_work/px4-autopilot/preflight.json`)
| File:line | Pattern | AP ID | Assessment |
|-----------|---------|-------|------------|
| src/systemcmds/dyn/dyn.cpp:73,80 | dlopen/dlsym | AP08 | `CONFIG_SYSTEMCMDS_DYN=y` in the prior board, but the prior link is `-static`. **Open decision**: keep `dyn` (needs dynamic linking) or drop it from the board. |
| platforms/common/px4_work_queue/WorkQueueManager.cpp:344 | `sizeof(void*)` | AP11 | NuttX-only `#else` branch (`sprintf("%lx", wq)` + strtoul). Benign on POSIX. |
| src/drivers/cyphal/o1heap/o1heap.h:34 | `sizeof(void*)` | AP11 | Cyphal is not in the SITL board. o1heap alignment would become AP12/AP36 if enabled. |
| src/drivers/osd/msp_osd/msp_defines.h:693 | ALIGN 8 | AP12 | Probably a display constant, not memory alignment (UNVERIFIED). MSP_OSD=y in the prior board. |

### Gaps in the prior AP04 ioctl chain (SITL-reachable)
| File:line | Pattern Found | Category | AP ID |
|-----------|--------------|----------|-------|
| platforms/common/uORB/uORBManager.cpp:400 | `orb_check`: `px4_ioctl(handle, ORBIOCUPDATED, (unsigned long)(uintptr_t)updated)` narrows the pointer through an integer, so it arrives untagged. `DeviceNode::ioctl` then does `*(bool *)arg` and faults with CHERITAG. Reachable from DatamanClient.cpp:112/358 (navigator/dataman), test_rc.cpp:73, microbench and parameters_primary/remote. **HIGH** | ioctl ABI / ptr→int | AP04/AP01 |
| platforms/common/uORB/uORBManager.cpp:410 | `orb_get_interval`: `(unsigned long)interval` is a pointer cast straight to an integer, then written through `*(unsigned *)arg` | ioctl ABI / ptr→int | AP04/AP01 |
| platforms/common/uORB/uORBManager.cpp:405 | ORBIOCSETINTERVAL passes an integer value. Fine, but the type becomes uintptr_t. | ioctl ABI | — |
| src/lib/drivers/device/CDev.hpp:83 | `device::CDev` re-declares `virtual int ioctl(file_t*, int, unsigned long)`. Once cdev::CDev takes `uintptr_t` this becomes a hiding overload, not an override, so dispatch silently misses it. Widen it to `uintptr_t`. | ioctl ABI | AP04 |
| src/lib/drivers/led/led.cpp:67,89 | `override` with `unsigned long`. drivers__led is not linked on POSIX (commander has its own led_init), so this only matters if it gets built. Also px4io.cpp and IridiumSBD.cpp override it. | ioctl ABI | AP04 |
| platforms/common/uORB/uORBDeviceNode.cpp:220-233 | ORBIOCSETINTERVAL `set_interval_us(arg)` needs an explicit `(unsigned)`/`(ptraddr_t)` extraction from uintptr_t. ORBIOCGADVERTISER `*(uintptr_t *)arg = (uintptr_t)this` is fine. ORBIOCISADVERTISED is fixed by the prior hunk. | ioctl ABI | AP04 |

Not built on POSIX (NuttX protected build only), so these can be ignored: uORBManagerUsr.cpp (105/180/190; boardctl `reinterpret_cast<unsigned long>` 87/129/153), param_ioctl, events_ioctl (CMake: `nuttx && !BUILD_FLAT`), crypto_ioctl, orb_ioctl, cdev/nuttx/*, and WorkQueueManager.cpp:344.

### Exploratory scan: other findings
| File:line | Pattern Found | Category | AP ID |
|-----------|--------------|----------|-------|
| src/modules/mavlink/mavlink_main.cpp:710, mavlink_shell.cpp:229 | `ioctl(fd, FIONSPACE/FIONREAD, (unsigned long)&x)` passes the variadic ioctl argument as an integer, which gives EFAULT under PCuABI. **Reachable on SITL** (mavlink=y). Pass the pointer. FIONSPACE is NuttX-only, so check its guard. | ptr→int to syscall | AP01 |
| src/lib/drivers/device/posix/I2C.cpp:166 | `::ioctl(_fd, I2C_RDWR, (unsigned long)&packets)`: same issue. The FIONREAD casts in tfmini/thoneflow/sagetech/vertiq/uxrce are the same, but those are not in SITL. | ptr→int to syscall | AP01 |
| src/lib/drivers/device/posix/SPI.cpp:139-181 | `spi_transfer.tx_buf = (uint64_t)send` stores a pointer in a u64 kernel ABI field, but a PCuABI kernel expects a capability. Only matters if Linux SPI is built, which ties into the CONFIG_SPI decision. | ptr in u64 | AP15/AP05 |
| platforms/common/include/px4_platform_common/log.h:161 | `(unsigned int)pthread_self()`. musl pthread_t is a pointer, so this is a capability→int cast warning. Fix with `(unsigned)(ptraddr_t)`. Whether this macro variant is active on POSIX is UNVERIFIED. | ptr→int / format | AP01/AP07 |
| platforms/posix/src/px4/common/tasks.cpp:366 | `(unsigned long)taskmap[idx].pid`, where pid is a pthread_t (pointer). The prior hunk handles it. | format | AP07 |
| src/systemcmds/tests/test_uart_break.c:87,197; serial_test.c:683-703; gpio.cpp:125 | `(unsigned long)&x` / `(int)&x` passed to ioctl. The uart tests are NOALLTEST, and serial_test and gpio are not in the board. | ptr→int to syscall | AP01 |
| src/systemcmds/tests/test_file.c:139, test_mount.cpp:212, sd_bench.cpp:171,295 | `(uintptr_t)ptr & 0x3` / `% 0x1` alignment checks. Prefer `ptraddr_t`, since `-Wcheri` may flag them. | alignment arithmetic | AP03 (minor) |
| src/lib/parameters/param.h:457 | `union param_value_u { void *p; int32_t i; float f; }` grows to 16 bytes. `.p` is unused in src/lib/parameters, so there is no tag issue. Layer arrays double in size. | union pun | AP02 (benign) |
| src/modules/dataman/dataman.cpp:116 | Union of `{int fd}` and `{uint8_t *data, *data_end}`. Each arm is used exclusively. | union pun | AP02 (benign) |
| src/systemcmds/topic_listener/topic_listener.hpp:56 | `alignas(8) char container[]` holds POD uORB messages (no pointers) | alignment | AP12 (benign) |
| platforms/posix/src/px4/common/px4_daemon/* | Bytes only over sockets/pipes. pthread_getspecific holds real pointers. | — | clean |
| src/lib/cdev/CDev.cpp:92,127,205; uORBDeviceNode.cpp:97 | `(void *)this` / f_priv stores real pointers | — | clean |
| src/lib/tinybson/tinybson.cpp | memcpy/realloc on byte buffers. The union holds numbers only. Not deeply reviewed. | — | clean (shallow) |

### UNVERIFIED: open scan work for later phases (patterns scout ran out of turns)
- Intrusive containers (IntrusiveQueue/IntrusiveSortedList/List; include path not located) and their tests. AP26 only matters if subobject bounds are enabled.
- perf_counter.cpp, Ringbuffer/VariableLengthRingbuffer, the logger ring buffer (AP12/AP37 header alignment), mavlink FTP, posix drv_hrt.cpp / lockstep_scheduler, px4_atomic, work_queue/*.c (dq/sq lists), test_bson, test_parameters/params.c, test_perf, test_hrt.
- `platforms/posix/.../SerialImpl.cpp` (+62 new lines in v1.17.0): termios/ioctl casts.
- Inline asm, custom memcpy, and `sizeof(void*)==8` scans beyond preflight.
- Whether `log.h:161` is the active POSIX log-thread macro.
- **Submodules, once initialized**:
  - `src/modules/mavlink/mavlink`: MAVLINK_ALIGNED_FIELDS, `_MAV_PAYLOAD` casts, `mavlink_message_t` alignment
  - `src/lib/events/libevents`
  - `src/drivers/gps/devices`: packed structs, buffer casts, the `void *data1, int data2` callback
  - `src/lib/heatshrink/heatshrink`
  - If enabled: crypto (libtommath `mp_digit` sizing), Micro-XRCE-DDS-Client, zenoh-pico, cdrstream, cyphal/libcanard, tflite_micro

## Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers. "prior fix" = a hunk in the v1.16.2 patch that applies cleanly. Statuses cross-referenced against Files Modified after Phase 4 cycle 1 (scratch commit 0ed29dada0) and Phase 5 cycle 1 (scratch commit ab5fd19e77). "resolved (build)" = fixed at compile time; "resolved (runtime)" = also confirmed fault-free under strace in Phase 5 (verify-test.sh 29/29, 0 faults). -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP78 (labeled AP04 before Phase 8) | src/lib/cdev/CDev.hpp, cdev/posix/cdev_platform.cpp, posix.h, uORBDeviceNode.{hpp,cpp}, uORBManager.cpp | resolved (build) — prior-art hunk applied, 0ed29dada0 | Prior hunk covers the cdev::CDev chain and ORBIOCGADVERTISER |
| AP78 / AP01 (labeled AP04 / AP01 before Phase 8) | uORBManager.cpp:400 (orb_check), :410 (orb_get_interval); uORBDeviceNode.cpp:220-233; src/lib/drivers/device/CDev.hpp:83; led.cpp / px4io.cpp / IridiumSBD.cpp overrides | resolved (runtime) — gap closed, 0ed29dada0 | :400 is HIGH and SITL-reachable (CHERITAG). It may explain v1.16.2 test failures. Phase 5: orb_check (DatamanClient sync) runs in sitl-dataman, which passes with 0 faults. |
| AP51 | platforms/posix/.../px4_daemon/server.cpp | resolved (runtime) — prior-art hunk applied, 0ed29dada0 | Capability-validated poll() EFAULT retry. Phase 5: exercised; server ppoll shows `ERESTARTNOHAND -> EFAULT -> validated retry -> success`. |
| AP01 | mavlink_main.cpp:710, mavlink_shell.cpp:229 | resolved (build) | SITL-reachable. Pass a pointer to ioctl. :229 fixed (`&ret`); :710 FIONSPACE is NuttX-only, so it is not applicable and unchanged. |
| AP01 | src/lib/drivers/device/posix/I2C.cpp:166 | resolved (build) | Only matters if CONFIG_I2C is enabled for i2c_spi_cli. CONFIG_I2C is now enabled (user decision); I2C_RDWR gets `&packets`. |
| AP15 / AP05 | src/lib/drivers/device/posix/SPI.cpp:139-181 | **open (unresolved)** | Only matters if CONFIG_SPI is enabled. CONFIG_SPI is now enabled. Sites :139/:140/:180/:181: the Morello kernel spidev UAPI header declares `spi_ioc_transfer.tx_buf`/`rx_buf` as `__u64`, so only an address can be passed. Compiles with 0 CHERI warnings; runtime behavior unknown (SITL has no spidev). Phase 5: unreachable on SITL (no spidev, empty bus table); i2c_spi_cli passes. Stays open for real Linux SPI hardware only. |
| AP01 / AP07 | px4_platform_common/log.h:161 | open (untouched; no warning, not hit at runtime) | `(unsigned)(ptraddr_t)pthread_self()`. Build-fixer reports the line as `(unsigned int)pthread_self()` and that it raised no warning (macro inactive/unused). Left unmodified. Phase 5: not hit in any of the 29 tests. |
| AP07 | platforms/posix/src/px4/common/tasks.cpp:366 | resolved (build) — prior-art hunk applied | pthread_t printed as an integer; now printed via `(unsigned long)(uintptr_t)`. tasks.cpp:333 `pthread_exit` AP01 (triage finding) also fixed via `(void *)(uintptr_t)ret`. |
| AP08 | src/systemcmds/dyn/dyn.cpp:73,80 | resolved (runtime) — dynamic link | `dyn` under a `-static` link. User chose a dynamic px4 link; examples__dyn_hello.px4mod builds purecap. Phase 5: dyn loads and runs it ("1: PASSED"), 0 faults (AP54 not triggered). Needs RUNPATH `/morello/musl/lib`; see Dependencies. |
| AP03 | test_file.c:139, test_mount.cpp:212, sd_bench.cpp:171,295 | not triggered | Only if `-Wcheri` flags them. Full build: 0 CHERI warnings, so no change made. |
| AP11 | WorkQueueManager.cpp:344, o1heap.h:34 | not applicable | NuttX-only, or not in the board |
| AP12 | msp_defines.h:693, topic_listener.hpp:56 | likely benign | msp_defines UNVERIFIED |
| AP02 | param.h:457, dataman.cpp:116 | benign | No pointer/integer aliasing in use |
| (no AP) gold linker | CMakeLists.txt:282-296 | resolved (no source change) | Guard with `NOT PX4_CHERI_PURECAP`, or try `-DUSE_LD_GOLD=OFF`. `-DUSE_LD_GOLD=OFF` overrides from the command line and lld links (verified), so the prior guard hunk was dropped. |
| AP79 (no AP id before Phase 8) thread naming | tasks.cpp, px4_posix_impl.cpp | resolved (runtime) — prior-art hunk applied (+ px4_sem.cpp) | prctl instead of pthread_setname_np. Phase 5: 17 PR_SET_NAME calls, 0 EFAULT. |
| AP79 (labeled AP01 before Phase 8; musl purecap libc defect) thread naming | WorkQueue.cpp:58, work_thread.c:328, cdev_platform.cpp:228/:357 (getname), SimulatorMavlink.cpp:1027 (sim_send) / :1104 (sim_rcv) | resolved (runtime) — Phase 5, ab5fd19e77 | musl purecap `pthread_[gs]etname_np(self)` returns EFAULT because libc passes the buffer to prctl as an integer. These 6 sites now call `prctl(PR_SET_NAME/PR_GET_NAME, ptr)` under `__CHERI_PURE_CAPABILITY__`. All 6 ap-sites.json entries share this one cause, so it is not an unresolved systemic pattern in PX4. **Guide candidate (toolchain/libc defect)** — added to the guide as AP79 in Phase 8. |
| AP51 family | src/modules/mavlink mavlink receiver (mavlink_rcv timed ppoll) | handled by existing loop (no change) | Phase 5: one restart EFAULT seen; the receiver loop treats `ret <= 0` as no data and polls again, so it recovers without a patch. Note for PATCHES.md / guide. |
| (no AP / AP10) Cortex-M asm widths | src/modules/gyro_fft/CMakeLists.txt (CMSIS cmsis_gcc.h) | resolved (deliberate decision) | Non-CHERI `-Wasm-operand-widths` from unused Cortex-M inline asm. See Architectural Decisions. |
| (no AP) UAPI headers | rc/sbus.cpp (termbits), gps.cpp (spidev) | resolved | Could be replaced by `-idirafter /morello/usr/include`. Adopted in the toolchain file: gps.cpp needs no change; sbus.cpp keeps only a small `#if !defined(TCGETS2)` fallback. |

## Dispatch Context
<!-- Written by supervisor before each dispatch -->
Focus: none (port complete; no further dispatches)
Reference chapters to read: n/a. The last dispatch was the Phase 8 scribe final pass.

## Architectural Decisions
<!-- Record every decision and why -->
- **Plan (planner, Phase 3)**: the authoritative copy is `_work/px4-autopilot/plan.json`. The decisions:
  - Board `boards/px4/sitl/cheri.px4board` is carried in the patch (scratch commit 97872150dc). It is a delta on default that mirrors upstream `test.px4board` (NOLOCKSTEP, LIGHTWARE_LASER_SERIAL) and disables only UXRCE_DDS_CLIENT and SIMULATION_GZ_{MSGS,BRIDGE,PLUGINS}. It keeps COMMON_SIMULATION, GYRO_FFT, DYN/DYN_HELLO and BOARD_TESTING. NOLOCKSTEP is required because under lockstep `simulator_mavlink start` blocks until a simulator sends HIL_SENSOR.
  - The toolchain file is generated by build.sh at `build/cheri-purecap-toolchain.cmake`, which is gitignored and so is not an untracked patch file. It includes `-idirafter /morello/usr/include`.
  - Dynamic px4 link: `-rdynamic -lc++ -Wl,-Bstatic,-lc++abi,-lunwind,-Bdynamic -ldl`. The build targets are `px4` and `examples__dyn_hello`.
  - Configure flags: `-G Ninja -DCONFIG=px4_sitl_cheri -DCMAKE_TOOLCHAIN_FILE=build/cheri-purecap-toolchain.cmake -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_TESTING=OFF -DUSE_LD_GOLD=OFF`. **The configure dry-run has NOT been run** (the coordinator stopped the planner at its turn limit). Triage's first build is the first configure.
  - test.sh re-implements sitl_tests.cmake without ctest: it uses the same templates, argv, working directories and PASS/FAIL regex semantics, adds i2c_spi_cli, and runs every test under strace. That is 29 tests.
  - **`-Wno-asm-operand-widths` on aarch64 (build-fixer, Phase 4; deliberate)**: `src/modules/gyro_fft/CMakeLists.txt` already applies `-Wno-asm-operand-widths` for Apple arm64; the port extends the same condition to `CMAKE_SYSTEM_PROCESSOR aarch64`. Reason: CMSIS `cmsis_gcc.h` contains Cortex-M inline asm that binds `uint32_t` to 64-bit `r` operands; the asm is never used on SITL. This is a clang asm-width warning, **not** a CHERI warning (`-Wno-cheri*` stays forbidden and is not used), and GYRO_FFT stays enabled for `imu_filtering`. **The finalizer must document this in PATCHES.md.**
  - Source work for the fixers: CONFIG_I2C/CONFIG_SPI in board_config.h; the AP04 chain plus the gaps in uORBManager.cpp:400/410, uORBDeviceNode ORBIOCSETINTERVAL, device/CDev.hpp:83 and the overriders; AP01 casts in mavlink_main.cpp:710, mavlink_shell.cpp:229 and I2C.cpp:166; AP15 in SPI.cpp; log.h:161; tasks.cpp; prctl; AP51; and CMSIS/GYRO_FFT (AP10). Watch AP54 for dyn.

- **RUNPATH for the purecap C++ runtime (test-fixer, Phase 5)**: build.sh embeds `-Wl,-rpath,/morello/musl/lib` instead of test.sh setting LD_LIBRARY_PATH, because the verify smoke command would not inherit that variable. The `*_LINKER_FLAGS_INIT` values only seed a FRESH CMake cache.
- **test.sh fidelity (test-fixer, Phase 5)**: checked against `platforms/posix/cmake/sitl_tests.cmake` (templates, argv order, WORKING_DIRECTORY, PASS/FAIL regexes, dyn working dir). It matched, so test.sh was not changed.

## User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Start point** (Phase 0): Fresh port at v1.17.0 (not a resume of the v1.16.2 recipe). Goal: a full working port.
- **Test suite**: Full upstream harness — all 19 per-test SITL scripts (`posix-configs/SITL/init/test/`), the cmd tests, the posix cmd tests, imu_filtering, and dyn, run as upstream does. Requires re-enabling simulator_mavlink, porting GYRO_FFT/CMSIS-DSP to purecap, and the lightware laser driver. Every test must pass (100%), no env-excluded write-offs.
- **I2C/SPI**: Enable I2C/SPI on SITL — define CONFIG_I2C/CONFIG_SPI in `boards/px4/sitl/src/board_config.h` so POSIX I2C.cpp/SPI.cpp compile and their CHERI bugs (AP01 I2C_RDWR ioctl cast, AP15 spi_ioc_transfer u64 buffers) get fixed. The `i2c_spi_cli` test stays unmodified and must pass.
  - *Supervisor interpretation:* the full upstream harness omits i2c_spi_cli, but this answer requires it to pass, so the suite is **full upstream harness + `i2c_spi_cli`** (run via the in-binary `tests` command).
- **dyn / linking**: Dynamic link, keep dyn — link px4 dynamically against purecap musl libc.so/libc++.so with `-rdynamic` so `dyn_hello.px4mod` loads and the upstream dyn test runs. Mind the guide's C++ exception defect (static libc++abi + libunwind with dynamic libc++). The validation image must provide the purecap runtime loader.
- **Planner-settled (no user objection raised)**: `-idirafter /morello/usr/include` instead of pasted UAPI header defs (fallback to pasted defs if unavailable in the Docker base); `CONFIG_BOARD_NOLOCKSTEP=y` only if `sleep` proves lockstep-bound (note: the full harness runs simulator_mavlink, which may supply time); try `-DUSE_LD_GOLD=OFF` before the gold-guard hunk.

## Files Modified
<!-- Updated by build-fixer and test-fixer -->
<!-- Phase 4 cycle 1 total: 24 files (23 in scratch commit 0ed29dada0, +153/-25; plus cheri.px4board in 97872150dc). -->
<!-- Final (Phase 6, cherilinux.patch = git diff d6f12ad1c4..HEAD over 97872150dc + 0ed29dada0 + ab5fd19e77): 27 files, +193/-25, 3 new (cheri.px4board, sitl/src/i2c.cpp, sitl/src/spi.cpp). Table rows group some files, so the row count is lower. -->
| File | Change Type | Reason |
|------|------------|--------|
| platforms/common/include/px4_platform_common/posix.h | AP78 (was AP04) type widen | `px4_ioctl(..., uintptr_t arg)` (prior art) |
| src/lib/cdev/CDev.hpp, src/lib/cdev/posix/cdev_platform.cpp | AP78 (was AP04) type widen | cdev::CDev::ioctl and px4_ioctl take `uintptr_t` (prior art) |
| src/lib/drivers/device/CDev.hpp:83 | AP78 (was AP04) type widen | device::CDev::ioctl to `uintptr_t` so it still overrides (gap in prior fix) |
| src/lib/drivers/led/led.cpp, src/drivers/px4io/px4io.cpp, src/drivers/telemetry/iridiumsbd/IridiumSBD.{h,cpp} | AP78 (was AP04) type widen | overriders match the widened base (NuttX/not-built on SITL, kept ABI-consistent) |
| platforms/common/uORB/uORBDeviceNode.{hpp,cpp} | AP78 (was AP04) | ioctl `uintptr_t`; ORBIOCISADVERTISED writes `unsigned`; ORBIOCSETINTERVAL takes `(unsigned)arg` |
| platforms/common/uORB/uORBManager.cpp | AP01/AP78 (was AP04) | ORBIOCGADVERTISER, orb_check (:400) and orb_get_interval (:410) pass `(uintptr_t)ptr` with no `unsigned long` narrowing |
| src/modules/mavlink/mavlink_shell.cpp:229 | AP01 | FIONREAD gets `&ret` (pointer) instead of `(unsigned long)&ret`. mavlink_main.cpp:710 FIONSPACE is NuttX-only, so it is unchanged |
| src/lib/drivers/device/posix/I2C.cpp:166 | AP01 | I2C_RDWR gets `&packets` |
| platforms/posix/src/px4/common/tasks.cpp | AP01/AP07 + prctl | `pthread_exit((void *)(uintptr_t)ret)`, pid print via `(unsigned long)(uintptr_t)`, prctl PR_SET_NAME (prior art) |
| platforms/posix/src/px4/common/px4_posix_impl.cpp, px4_sem.cpp | AP79 prctl thread naming | PR_SET_NAME / PR_GET_NAME under `__CHERI_PURE_CAPABILITY__` (prior art) |
| platforms/posix/src/px4/common/px4_daemon/server.cpp | AP51 | capability-validated poll() EFAULT retry (prior art) |
| boards/px4/sitl/cheri.px4board (NEW) | plan / user decision | board delta on default (NOLOCKSTEP, LIGHTWARE_LASER_SERIAL; UXRCE_DDS_CLIENT and SIMULATION_GZ_* off). Scratch commit 97872150dc |
| boards/px4/sitl/src/board_config.h | user decision | `#define CONFIG_I2C 1` / `CONFIG_SPI 1` |
| boards/px4/sitl/src/i2c.cpp, spi.cpp (NEW), boards/px4/sitl/src/CMakeLists.txt | user decision | empty `px4_i2c_buses` / `px4_spi_buses` tables (bus = -1), needed to link once CONFIG_I2C/SPI are on |
| src/lib/rc/sbus.cpp | musl compat | `#if !defined(TCGETS2)` fallback for TCGETS2/TCSETS2 (musl's sys/ioctl.h does not pull in asm/ioctls.h). Replaces the prior pasted termios2 struct, because termbits.h now comes from `-idirafter /morello/usr/include` |
| platforms/common/px4_work_queue/WorkQueue.cpp, platforms/common/work_queue/work_thread.c, src/modules/simulation/simulator_mavlink/SimulatorMavlink.cpp (sim_send, sim_rcv), src/lib/cdev/posix/cdev_platform.cpp (x2 getname) | AP79 prctl thread naming (Phase 5, ab5fd19e77) | musl purecap `pthread_[gs]etname_np(self)` returns EFAULT because libc passes the buffer to prctl as an integer. These sites now call `prctl(PR_SET_NAME/PR_GET_NAME, ptr)` under `__CHERI_PURE_CAPABILITY__` |
| projects/px4-autopilot/build.sh (recipe, not patch) | link infra (Phase 5) | `-Wl,-rpath,/morello/musl/lib` on the EXE/SHARED link flags. The purecap libc++.so.1 is only in the sysroot, which is not on the loader's default path, so px4 failed to start ("Error relocating ... symbol not found") |
| src/modules/gyro_fft/CMakeLists.txt | AP10 (asm) | extends upstream's Apple-arm64 `-Wno-asm-operand-widths` to `CMAKE_SYSTEM_PROCESSOR aarch64`. The unused Cortex-M inline asm in cmsis_gcc.h binds uint32 to 64-bit `r` operands. This is NOT a CHERI warning; GYRO_FFT stays enabled |

## Blockers / Open Questions
<!-- Updated at every phase. Open questions from Phase 1 scouts, for the planner/user -->
1. **Test-suite choice.** Options:
   - Upstream's `sitl_tests.cmake` per-test list: atomic_bitset bitset bson dataman file2 float hrt int IntrusiveQueue IntrusiveSortedList List mathlib matrix param parameters perf search_min sleep versioning. It omits i2c_spi_cli and adds the cmd tests controllib_test, lightware_laser_test, rc_tests, uorb_tests, hrt_test, cdev_test, wqueue_test, plus imu_filtering and dyn. It would be driven by a test.sh loop without ctest, with each test passing on "<name> PASSED".
   - `tests all`: 18 tests on POSIX, which includes i2c_spi_cli.
   - Either way the developer hint requires 100% pass, with no env-excluded write-offs.
2. **Enabling CONFIG_I2C / CONFIG_SPI on the SITL board for `i2c_spi_cli`.** This is verified by code reading. The test passes `-I/-s/-S/-X` to `parseDefaultArguments`, but `platforms/common/i2c_spi_buses.cpp:99-192` compiles those only `#if defined(CONFIG_I2C)/CONFIG_SPI`. `boards/px4/sitl/src/board_config.h` defines neither, so getopt returns '?', `verb` is nullptr, and the first assert fails. **This is not CHERI-related; it fails on stock SITL.**
   - (a) Add `#define CONFIG_I2C 1` / `CONFIG_SPI 1` to the SITL `board_config.h` in the patch, as navio2 and beaglebone/blue do. This pulls in the POSIX I2C.cpp and SPI.cpp paths (AP01/AP15 above) and needs the UAPI headers. The compile fallout is UNVERIFIED.
   - (b) Adopt upstream's suite definition, which omits i2c_spi_cli.
   - Editing the test itself is prohibited.
3. **`-idirafter /morello/usr/include` vs pasted header definitions.** Adding the flag (verified to compile) would likely remove the sbus.cpp and gps.cpp source hunks. Decide whether to add it to the toolchain flags or keep the inline defines.
4. **AP08 `dyn` under `-static`.** Keep `CONFIG_SYSTEMCMDS_DYN` (needs dynamic linking, and upstream's cmd-test list includes `dyn`), or drop it from the board. This interacts with question 1.
5. **`sleep` test** (UNVERIFIED). Hypothesis: the lockstep scheduler is active on SITL (`sitl.cmake`, `ENABLE_LOCKSTEP_SCHEDULER yes`) with no simulator advancing time. Check `CONFIG_BOARD_NOLOCKSTEP=y` (as in `test.px4board`) and whether upstream's harness relies on `simulator_mavlink`. The prior test.sh's `-t` flag may also be involved.
6. **`parameters` test** (UNVERIFIED). Hypothesis: export needs a writable param file and a `param select`'d path, plus `-t test_data`. The prior test.sh's malformed `-t -d` and missing `param select parameters.bson` are the prime suspects.
7. **Prior test.sh invocation bug.** `px4 -s /dev/null -t -d build/.../etc tests all`: `-t` consumes `-d`, and rootfs and `tests all` are misused. There is no `param select/load` and no `dataman start`. Mirror upstream (`posix-configs/SITL/init/test/tests_all`: `param load; param set CBRK_SUPPLY_CHK 894281; dataman start; tone_alarm start; ver all; sleep 1; tests all; shutdown`). Also fix the `TEST_RC=$?`-under-`set -e` bug.
8. **18 vs 15 test-count discrepancy** with the prior port is unreconciled (UNVERIFIED). It may come from the argument bug above.
9. **Other UNVERIFIED items:** `-DUSE_LD_GOLD=OFF` overridability; whether GNSS_SEPTENTRIO compiles; whether SITL enables crypto; whether lark is used; the minimal submodule set on v1.17.0; `main.cpp` CLI parsing.

### Phase 5 carry-forward (from Phase 4)
10. **AP15 SPI.cpp :139/:140/:180/:181** unresolved: Morello spidev UAPI `tx_buf`/`rx_buf` are `__u64`; runtime behavior unknown (SITL has no spidev). Must not block i2c_spi_cli.
11. **log.h:161** untouched (no warning raised).
12. **AP51 poll retry** (server.cpp) and **prctl thread naming** compiled but not exercised yet.
13. **orb_check fix at uORBManager.cpp:400** must be confirmed fault-free under strace.
14. **`-Wno-asm-operand-widths` extension to aarch64** in gyro_fft is a deliberate non-CHERI decision; finalizer to document it in PATCHES.md.

**Phase 5 resolution (test-fixer cycle 1):**
- 10 (SPI.cpp AP15): unchanged. It is not reachable on SITL (no spidev, empty bus table), and i2c_spi_cli passes. It stays open for real Linux SPI hardware only.
- 11 (log.h:161): not hit at runtime, so left unchanged.
- 12: the AP51 retry is exercised: the server ppoll shows `ERESTARTNOHAND -> EFAULT -> validated retry -> success`. The mavlink_rcv timed ppoll hit one restart EFAULT; its loop treats `ret <= 0` as no data and polls again, so it recovers on its own. prctl naming: 17 PR_SET_NAME calls, 0 EFAULT.
- 13: orb_check (DatamanClient sync) runs in sitl-dataman, which passes with 0 faults.
- dyn / AP54: examples__dyn_hello.px4mod loads and runs ("1: PASSED") with 0 faults.

**Handoff to Phase 6/8 (from Phase 5):**
- Finalizer/validator: build.sh now embeds RUNPATH `/morello/musl/lib`, so the Docker image must provide that path at runtime (see Dependencies).
- Finalizer (PATCHES.md): document the Phase 5 prctl thread-naming sites (ab5fd19e77) and that the mavlink receiver poll EFAULT is handled by its existing loop (AP51 family, no patch).
- Guide-updater candidate: musl purecap `pthread_setname_np`/`pthread_getname_np` on self return EFAULT (libc passes the name buffer to prctl as an integer). This is a toolchain/libc defect; the workaround is a direct `prctl(PR_SET_NAME/PR_GET_NAME, ptr)` under `__CHERI_PURE_CAPABILITY__`.

**Handoff to Phase 8 (guide-updater), from Phase 6 (supervisor):**
- **AP04 label mismatch (RESOLVED in Phase 8: relabeled to new AP78; PATCHES.md and project.yaml reconciled by the guide-updater).** This recipe labels the ioctl `unsigned long arg` → `uintptr_t` widening as AP04 (carried over from the v1.16.2 port) in PATCHES.md and project.yaml `anti_patterns`. The guide's AP04 is titled "Const-strip via int roundtrip", which does not describe this change. The guide-updater decides whether this is a mislabel for an existing AP (for example the AP15/AP39 pointer-in-narrow-integer family) or needs a new APNN. The PATCHES.md / project.yaml labels then need to be reconciled to match. The scribe does not edit those deliverables.
- **Guide candidate (carried forward; RESOLVED in Phase 8 as AP79):** musl purecap `pthread_[gs]etname_np` on self returns EFAULT (see Handoff to Phase 6/8 above).
- Finalizer handoff items from Phase 5 are done: the Dockerfile checks the purecap loader, `/morello/musl/lib/libc.so`, `libc++.so.1` and px4's RUNPATH. PATCHES.md documents the prctl sites, the mavlink receiver poll EFAULT (no patch) and the gyro_fft `-Wno-asm-operand-widths` extension.

## Test Results
<!-- Updated by test-fixer. Numbers from verify-test.sh (Phase 5, test-fixer cycle 1). -->
- Total tests: 29 (19 upstream per-test SITL scripts + i2c_spi_cli, 4 cmd tests, imu_filtering, dyn, 3 posix cmd tests)
- Passing: 29
- Failing: 0
- Failure categories: none. The first full run, once the binary could load, was already 29/29. The prctl fix only removed warn-level noise.
- CHERI faults (must be 0): 0 (strace -f over every test, plus the smoke command)
- verify-test.sh: VERDICT SUCCESS, METRIC_TEST_GOAL 0
- Log lines reviewed and found NOT CHERI-related: `param importing/export failed (-1)` in cmd_template/imu_filtering (those scripts never `param select`, and the POSIX `flash_param_save/load` stubs return -1); the dataman/i2c_spi_cli ERROR lines are the tests' own negative cases; the uorb_tests "generation should be" line is warn-only upstream (the assertion is commented out); logger `pthread_setschedparam failed (1)` is EPERM because the container lacks CAP_SYS_NICE (host `chrt -f` fails the same way).

## Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
| Dependency | Type | In cheri-linux base? | Goes in project Dockerfile or infra/deps? | Build commands |
|------------|------|----------------------|--------------------------------------------|----------------|
| Python codegen packages (incl. new `lark`) | host build tool | No | project Dockerfile | `pip3 install empy==3.3.4 pyros-genmsg jinja2 kconfiglib packaging pyyaml jsonschema toml future lark` |
| Build/test tools: ninja-build, strace, procps | host tool | No | project Dockerfile | `apt-get install -y --no-install-recommends ninja-build strace procps` (finalizer, Phase 6) |
| Kernel UAPI headers | headers | Yes (`/morello/usr/include`) | neither (flag only) | `-idirafter /morello/usr/include` (adopted in the generated toolchain file) |
| Purecap musl runtime (`libc.so`, `libc++.so.1`) at `/morello/musl/lib` | runtime loader path | Yes (sysroot) | neither, but the image MUST keep `/morello/musl/lib` at runtime | build.sh links with `-Wl,-rpath,/morello/musl/lib` (Phase 5). px4 is dynamic and libc++.so.1 is not on the musl loader's default path. Without it px4 fails at start with "Error relocating ... symbol not found". **Finalizer/validator: check that the Dockerfile's runtime image provides this path.** Done (Phase 6): the Dockerfile checks `/lib/ld-musl-aarch64_purecap.so.1`, `/morello/musl/lib/libc.so`, `libc++.so.1` and px4's `RUNPATH`. |

**Infra suggestions:** none. project.yaml `deps: []`. Every dependency is either a host tool installed in the project Dockerfile or already in the cheri-linux base, so no new `infra/deps/build-<name>.sh` is proposed.

## Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/px4-autopilot. Pinned ref: d6f12ad1c4f70ad3230afd7d86e971421e02fef4 (tag v1.17.0). Cross-compile: no. Fresh port at v1.17.0; prior v1.16.2 port-notes preserved below as reference.

### [2026-10-19] cheri-scout (structure) — Phase 1
- Diffed v1.16.2 to v1.17.0 build files, enumerated the in-binary tests, and analyzed the i2c_spi_cli root cause. Verified that the Python deps install on Py3.13 and that the kernel UAPI headers work via -idirafter.
- Hit the turn limit. sleep/parameters source review, main.cpp CLI, configure run, and the submodule set were not reached (UNVERIFIED).

### [2026-10-19] cheri-scout (patterns) — Phase 1
- No existing CHERI code. The whole prior patch applies at v1.17.0. Found 6 gaps in the prior AP04 chain (uORBManager.cpp:400 is HIGH and SITL-reachable) and SITL-reachable AP01 ioctl casts in mavlink.
- Hit the turn limit. Intrusive containers, ring buffers, hrt/lockstep, SerialImpl and all submodules were not scanned (UNVERIFIED).

### [2026-10-19] cheri-scout (research) — Phase 1
- No external purecap PX4 patches exist (CHERITech25 NuttX/RISC-V talk and arXiv survey are context only). The in-repo v1.16.2 recipe is the only prior art. Its metrics disagree with the guide entry; the recipe is authoritative.

### [2026-10-19] cheri-scribe — Phase 1
- Phase 1 (Scout — parallel) completed. Merged the 3 scout temp files into the live v1.17.0 sections: Project Info, a new Build-Relevant Changes section, Dependency Assessment, Recommended Configure Flags, a new Existing CHERI Work section, Anti-Pattern Scan Results, Active Anti-Patterns (16 rows, 0 resolved), Blockers / Open Questions (9 items), Test Results, and Dependencies & Infra Suggestions. Deleted the temp files.
- Kept every UNVERIFIED marker. The structure and patterns scouts hit their turn limits, so their UNVERIFIED lists are open scan work.
- Demoted the archived v1.16.2 section's headings (`#`/`##` → `### [v1.16.2] …`, `###` → `####`) so the live `##` sections are the only top-level ones. No content removed.

### [2026-10-19] cheri-planner (questions) — Phase 2
- Reviewed the merged scout findings and checked upstream `platforms/posix/cmake/sitl_tests.cmake`. Every upstream per-test script (`test_template.in`) runs `simulator_mavlink start`, so the upstream harness needs the simulation modules that the prior board disabled. `imu_filtering` needs GYRO_FFT (CMSIS), `lightware_laser_test` needs `CONFIG_DRIVERS_DISTANCE_SENSOR_LIGHTWARE_LASER_SERIAL` (set by upstream `test.px4board` along with `CONFIG_BOARD_NOLOCKSTEP=y`), and `dyn` needs a dynamically linked px4. The sysroot ships `libc.so` and `libc++.so`, so purecap dynamic linking is available.
- Returned 3 user questions: test suite, i2c_spi_cli / CONFIG_I2C+SPI, and dyn under static vs dynamic linking. The planner will decide the UAPI-header question itself (default: `-idirafter /morello/usr/include` in the toolchain file, which drops the pasted defines) and will apply NOLOCKSTEP if the `sleep` diagnosis calls for it.

### [2026-10-19] cheri-planner (plan) — Phase 3
- Wrote _work/px4-autopilot/plan.json (schema-valid) and new projects/px4-autopilot/build.sh and test.sh (replacing the v1.16.2 versions). Added cheri.px4board to the scratch tree.
- Assumptions, all UNVERIFIED: configure is not dry-run; -DUSE_LD_GOLD=OFF is overridable; the submodule set is sufficient; CMSIS-DSP availability; ninja is present in the image.

### [2026-10-19] cheri-triage — Phase 4
- First configure + build via triage.sh. Configure SUCCEEDED (cmake/ninja/python/submodules all OK, target px4_sitl_cheri); build failed at ninja step 92/1058.
- Inventory: 1 error, 0 CHERI warnings, 1 file. The total is NOT the real count. PX4 builds with `-Werror -Wfatal-errors`, and ninja stops at the first failed TU, so only ~9% of the build ran. Expect many more errors after each fix.
- platforms/posix/src/px4/common/tasks.cpp:333: `pthread_exit((void *)(unsigned long)ret);` triggers -Wcheri-capability-misuse (int->ptr without provenance). Categorized AP01.
- Strategy: sequential, parallelism 1, no shared headers. Suggestion for fixers: build with `ninja -k 0` (only for discovery; do not change the warning flags) to show more errors per cycle. After that, re-triage could justify a parallel fan-out.

### [2026-10-19] cheri-build-fixer — Phase 4 (cycle 1)
- Applied the v1.16.2 prior-art hunks. Dropped three of them: gps.cpp and sbus.cpp termios2 struct, because `-idirafter /morello/usr/include` supplies the UAPI headers; and the CMakeLists.txt gold guard, because `-DUSE_LD_GOLD=OFF` overrides from the command line and lld links (verified).
- Closed the AP04 gaps: device::CDev.hpp:83, the overriders, uORBManager.cpp:400/410, and the DeviceNode ORBIOCSETINTERVAL arg. Closed the AP01 ioctl pointer args in mavlink_shell.cpp:229 and I2C.cpp:166. Enabled CONFIG_I2C/SPI on SITL with new empty bus tables. Added the sbus TCGETS2 fallback and the gyro_fft aarch64 asm-width exemption (upstream-consistent, not CHERI).
- Discovery used `ninja -k 0` with no flag changes. After the fixes, all 1009 steps build. verify-build.sh: VERDICT SUCCESS, METRIC_BUILD_GOAL 0 (0 errors, 0 CHERI warnings). px4 and examples__dyn_hello.px4mod are both EF_AARCH64_CHERI_PURECAP.
- Scratch commit 0ed29dada0. ap-sites.json: cycle 1.
- Left for the test phase: SPI.cpp spi_ioc_transfer tx_buf/rx_buf are `__u64` in the Morello 6.7 UAPI, so only an address can be passed (AP15, unresolved, unreachable on SITL). log.h:161 `(unsigned int)pthread_self()` raised no warning (that macro is inactive/unused).

### [2026-10-19] cheri-scribe — Phase 4
- Phase 4 (Build) completed — 24 files modified (23 in 0ed29dada0, +153/-25; plus cheri.px4board in 97872150dc), 11 anti-pattern rows resolved (AP04 chain, AP04/AP01 gaps incl. orb_check :400, AP51, AP01 mavlink_shell, AP01 I2C, AP07 tasks.cpp, AP08 via dynamic link, gold linker, prctl naming, UAPI headers, gyro_fft asm widths); 2 open (AP15 SPI.cpp, log.h:161); AP03 not triggered.
- Recorded authoritative verify-build.sh result under Project Info: SUCCESS, 0 errors, 0 CHERI warnings, accepted residual 0.
- Added the `-Wno-asm-operand-widths` aarch64 extension to Architectural Decisions as a deliberate non-CHERI decision for PATCHES.md, and a "Phase 5 carry-forward" list under Blockers.
- Moved the triage entry from the end of the file (after the archived v1.16.2 section) into the live Session Log, unchanged.
- Did not amend scratch commit 0ed29dada0: its message already names each fix, and the hash is referenced by the supervisor and these notes. Monorepo build.sh/test.sh/port-notes edits stay uncommitted until the Phase 8 delivery branch.

### [2026-10-19] cheri-test-fixer — Phase 5 (cycle 1)
- px4 could not start because libc++.so.1 was not on the loader path. Added `-Wl,-rpath,/morello/musl/lib` to the build.sh link flags.
- First full run: 29/29 with 0 CHERI faults. Checked every test log for hidden failures; the leftover ERROR/WARN lines are upstream or environmental.
- Fixed the remaining musl purecap thread-naming EFAULT sites with prctl (6 sites, ab5fd19e77). Ran the AP51 retry, prctl naming, orb_check and dyn under strace.
- verify-test.sh: VERDICT SUCCESS, 29/29, 0 faults, METRIC_TEST_GOAL 0.

### [2026-10-19] cheri-scribe — Phase 5
- Phase 5 (Test) completed — 29/29 tests passing (supervisor's verify-test.sh: VERDICT SUCCESS, METRIC_TEST_GOAL 0, 0 CHERI faults, smoke pass, no test tampering). 1 test-fixer cycle.
- The test-fixer left no session-log entry of its own. Its work, recorded from Files Modified, Test Results and the Phase 5 resolution notes: scratch commit ab5fd19e77 (prctl thread naming at 6 sites for the musl purecap `pthread_[gs]etname_np` EFAULT defect); build.sh `-Wl,-rpath,/morello/musl/lib`; test.sh checked against sitl_tests.cmake and left unchanged.
- Active Anti-Patterns: 5 rows moved from "resolved (build)" to "resolved (runtime)" (AP04/AP01 orb_check, AP51 server.cpp, AP08 dyn, prctl naming); added 2 rows (Phase 5 AP01 thread-naming sites; mavlink receiver poll EFAULT, AP51 family, handled by the existing loop). ap-sites.json: 6 AP01 sites + 1 AP51, all from one musl cause, so not systemic. Still open: AP15 SPI.cpp (unreachable on SITL), log.h:161 (not hit).
- Dependencies: added the `/morello/musl/lib` runtime-path row. Blockers: added a Phase 6/8 handoff list (Docker runtime path, PATCHES.md items, guide candidate).
- Did not amend scratch commit ab5fd19e77: its message already names each site and the cause, and the supervisor references the hash. Monorepo recipe/port-notes edits stay uncommitted until the Phase 8 delivery branch.

### [2026-10-19 15:30] cheri-finalizer — Phase 6
- Regenerated the whole v1.17.0 recipe. Nothing from the v1.16.2 cherilinux.patch, Dockerfile, PATCHES.md or project.yaml was kept.
- cherilinux.patch is `git diff d6f12ad1c4..HEAD`, covering scratch commits 97872150dc, 0ed29dada0 and ab5fd19e77. It has 27 files (3 new: cheri.px4board, sitl/src/i2c.cpp, spi.cpp), with no build artifacts or logs. The scratch tree had no uncommitted tracked changes. check-patch.sh: PATCH_CHECK 0.
- Metrics, from `git diff --numstat`: files_changed=27, insertions=193, deletions=25. tests 29/29 and cheri_faults 0 were copied verbatim from the header `test:` object. Provenance: guide_version 1.0.40, model_versions [claude-opus-5-5]. project.yaml: status wip, kind application, deps [], anti_patterns [AP01, AP04, AP07, AP08, AP15, AP51].
- Dockerfile:
  - `ARG CHERI_LINUX_IMAGE`/`FROM ${CHERI_LINUX_IMAGE}`. It apt-installs ninja-build, strace and procps, and pip-installs the codegen packages (incl. lark).
  - It clones at the pinned SHA, inits the 4 submodules with no `|| true`, applies the patch and runs build.sh.
  - It checks EF_AARCH64_CHERI_PURECAP on px4 and examples__dyn_hello.px4mod. It also checks the purecap loader, /morello/musl/lib/libc.so, libc++.so.1 and px4's RUNPATH.
  - WORKDIR is /src/px4-autopilot, so test.sh runs from the source root with no arguments. The file ends with `COPY test.sh /tmp/test.sh`.
- build.sh and test.sh are unchanged; they already match the Dockerfile layout.
- PATCHES.md has one section per changed file, keyed to AP IDs. It also documents the gyro_fft `-Wno-asm-operand-widths` aarch64 extension (a non-CHERI warning) and the open items AP15 SPI.cpp and log.h:161.
- validate-port.sh: valid (GATE 0). No scout temp files remained.

### [2026-10-19] cheri-scribe — Phase 6
- Phase 6 (Finalize) completed — projects/px4-autopilot/ recipe generated (27 files, +193/-25, 29/29 tests, 0 faults; supervisor gate: validate-port.sh GATE 0, check-patch.sh PATCH_CHECK 0).
- Fixed a misplaced entry. The test-fixer's Phase 5 (cycle 1) entry had been spliced into the middle of the intro blockquote, which broke the intro sentence and made a stray `## Prior Port …` heading. I restored the intro sentence and moved the entry, unchanged, into this log ahead of the Phase 5 scribe entry. So the test-fixer did leave an entry, which corrects the Phase 5 scribe's "left no session-log entry" note.
- Checked the notes against the recipe. Dependencies now has the Dockerfile's apt packages (ninja-build, strace, procps), records that the Dockerfile checks the runtime path, and has an explicit "no infra suggestions" line (deps []). Project Info has a recipe-status line. Files Modified has the final 27-file total.
- Blockers now has a Phase 8 handoff: the AP04 label mismatch for the ioctl `uintptr_t` widening (guide AP04 is "Const-strip via int roundtrip"; the guide-updater decides, then PATCHES.md/project.yaml get reconciled) and the musl `pthread_[gs]etname_np` EFAULT guide candidate.
- Active Anti-Patterns unchanged: everything resolved except AP15 SPI.cpp (unreachable on SITL) and log.h:161 (not hit). Made no commits: the finalizer made no scratch commits, and the monorepo recipe stays uncommitted until the Phase 8 `cheri-pit/px4-autopilot` branch.

### [2026-10-19 17:00] cheri-guide-updater — Phase 8
- AP04 label resolved: the ioctl `unsigned long arg` → `uintptr_t` chain was not AP04 (const-strip). It gets a new id, **AP78** (compile chapter). The section covers the C++ hiding-override hazard, which `-Woverloaded-virtual` in `-Wall` detects (probe-verified). project.yaml `anti_patterns` is now [AP01, AP07, AP08, AP15, AP51, AP78, AP79] (metrics untouched). PATCHES.md is relabeled AP04→AP78. validate-port.sh passes.
- New **AP79** (runtime chapter): musl purecap `pthread_[gs]etname_np(self)` returns EFAULT, so these sites call `prctl` directly. A host probe confirmed it: `prctl(PR_SET_NAME,"..") = -1 EFAULT`, while a direct prctl and naming another thread both work. The patch has 10 such sites in 7 files.
- index.md: added `-Wl,-rpath,/morello/musl/lib` for dynamic C++ (probe reproduced "Error loading shared library libc++.so.1 / Error relocating"), `-DUSE_LD_GOLD=OFF` suffices (no guard hunk), and `-idirafter /morello/usr/include` for kernel UAPI headers.
- project-notes.md corrections: musl UAPI header rows, AP04→AP78 relabels, the wrong v1.16.2 "fewer overrides" explanation, and the GYRO_FFT "must disable" generalization. Rules: added AP78 to the CHERITAG list in cheri-debugging.md.
- NOT done (turn limit): the v1.17.0 row in the Port Difficulty Comparison table and the v1.17.0 lessons subsection (27 files, +193/-25, 29/29; NOLOCKSTEP; CONFIG_I2C/SPI stub bus tables; dyn/dlopen worked). Historic 23-file/13-file rows are left as history and were not rewritten.
- Follow-up (same session): added the v1.17.0 row to the Port Difficulty Comparison table and the "PX4-Autopilot v1.17.0 lessons" subsection to project-notes.md, so the "NOT done" item above is now done. Older PX4 rows are kept as history. Correction to the Phase 1 scout note: `CONFIG_SYSTEMCMDS_TESTS` does not need to be set, because default.px4board's `CONFIG_BOARD_TESTING=y` selects it (Kconfig). No second VERSION bump. check_ap_table.py: OK (79).
- Guide VERSION 1.0.40 → 1.0.41. Dependencies: none new (Dockerfile already carries ninja-build/strace/procps + pip codegen packages). No infra suggestions.

### [2026-10-19] cheri-scribe — Phase 8 (final pass)
- Phase 8 completed — CHERI purecap port finalized. 27 files modified (+193/-25, 3 new), 16/18 Active Anti-Pattern rows resolved or closed (2 open, both unreachable on SITL: AP15 SPI.cpp spidev `__u64` buffers, and log.h:161 not hit); 29/29 tests, 0 CHERI faults; Phase 7 local validation SUCCESS.
- Reconciled the live sections with the guide-updater's relabel: the ioctl `uintptr_t` chain rows in Active Anti-Patterns and Files Modified are now AP78 (old AP04 label kept in each row), and the thread-naming rows are AP79. Marked both Phase 8 handoff items in Blockers as resolved, added a Phase 8 recipe line to Project Info, and filled the Dispatch Context placeholders. Nothing removed; the archived v1.16.2 section still uses its original AP04 labels.
- Header set to `Phase 8 (Complete)`, status completed. Committed the recipe and the guide (incl. cheri-debugging.md AP78 entry) as separate commits with commit-deliverables.sh, tagged locally, not pushed. project.yaml stays `wip`; CI flips it to `ported`.

## Prior Port (v1.16.2, pinned 54f0455f) — reference only
<!--
  Preserved verbatim from the prior v1.16.2 port (pinned_ref 54f0455ffcd755534539a7cf33a09a20bf71d29d)
  per the port-notes contract (never delete). Prior art for scouts/planner only. Its YAML header state
  (Phase 8 (Complete), 12/15 tests, 3 "env-excluded") is SUPERSEDED by the header of this file.
  Developer hint for v1.17.0: every test in the chosen suite must pass — no env-excluded write-offs.
  The other recipe files in projects/px4-autopilot/ (Dockerfile, cherilinux.patch, build.sh, test.sh,
  PATCHES.md, project.yaml) are likewise v1.16.2 prior art until the finalizer regenerates them.
-->

### [v1.16.2] px4-autopilot CHERI Linux Port — Working Notes

### [v1.16.2] Project Info
- **Upstream repo**: https://github.com/PX4/PX4-Autopilot.git
- **Pinned ref / version**: 54f0455ffcd755534539a7cf33a09a20bf71d29d (tag v1.16.2)
- **Build system**: CMake superbuild with .px4board board configs, Kconfig-style board selection
- **Language/LOC**: C/C++, ~1M LOC, ~4,554 source files, 34 submodules
- **Test suite**: In-binary `tests all` systemcmds suite (12/15 pass in prior port, 3 env-excluded)
- **Test framework**: GoogleTest/fuzztest (NOT purecap-compatible; use in-binary test path instead)
- **Test runner command**: `bin/px4 -s etc/init.d-posix/tests/all`
- **Binary path**: `build/px4_sitl_cheri/bin/px4` (static purecap ELF, ~32 MB)
- **Dependencies**: Python codegen: empy, pyros-genmsg, jinja2, kconfiglib, packaging, pyyaml, jsonschema, toml; Submodules: mavlink (recursive for pymavlink), libevents, gps_devices, heatshrink
- **Difficulty**: HIGH (23 files, +281/-50, 683-line patch in prior port)
- **Existing CHERI patches**: Prior complete port in porting guide (baseline fd50e04a, different from current v1.16.2 = 54f0455f); no external CHERI ports exist

### [v1.16.2] Dependency Assessment
<!-- Filled by scout -->
| Dependency | In sysroot? | infra/deps script? | Can disable? | Strategy |
|------------|-------------|--------------------|--------------|----------|
| mavlink (submodule) | N/A | No | No | Selective submodule init (recursive for pymavlink) |
| libevents (submodule) | N/A | No | No | Selective submodule init |
| gps_devices (submodule) | N/A | No | No | Selective submodule init |
| heatshrink (submodule) | N/A | No | No | Selective submodule init |
| empy (Python) | N/A | No | No | pip install |
| pyros-genmsg (Python) | N/A | No | No | pip install |
| jinja2 (Python) | N/A | No | No | pip install |
| kconfiglib (Python) | N/A | No | No | pip install |
| packaging (Python) | N/A | No | No | pip install |
| pyyaml (Python) | N/A | No | No | pip install |
| jsonschema (Python) | N/A | No | No | pip install |
| toml (Python) | N/A | No | No | pip install |
| GoogleTest/fuzztest | N/A | No | Yes | Exclude via pruned board config (not purecap-compatible) |

### [v1.16.2] Recommended Configure Flags
<!-- Filled by scout -->
- CMake superbuild with custom `cheri.px4board` board config (SITL/POSIX platform)
- Selective submodule init: mavlink (recursive for pymavlink), libevents, gps_devices, heatshrink
- DDS + simulation Kconfig disabled
- CHERI toolchain file sets `PX4_CHERI_PURECAP=ON`, CC/CXX/sysroot/lld flags
- No traditional `./configure` flags -- board selection via `cmake -DCONFIG=px4_sitl_cheri`

### [v1.16.2] Anti-Pattern Scan Results
<!-- Filled by scout — files likely to need CHERI changes -->
| File | Pattern Found | Category | AP ID |
|------|--------------|----------|-------|
| platforms/posix/src/px4/common/px4_daemon/pxh.cpp | ioctl arg `unsigned long` | ptr-int width | AP04 |
| src/lib/cdev/CDev.hpp | ioctl virtual `unsigned long arg` | ptr-int width | AP04 |
| src/lib/cdev/posixcdev/CDev.cpp | ioctl `unsigned long arg` | ptr-int width | AP04 |
| platforms/common/uORB/uORBDeviceMaster.hpp | ioctl `unsigned long arg` | ptr-int width | AP04 |
| platforms/common/uORB/uORBDeviceNode.hpp | ioctl `unsigned long arg` | ptr-int width | AP04 |
| src/drivers/px4io/ | ioctl `unsigned long arg` | ptr-int width | AP04 |
| src/drivers/iridiumsbd/ | ioctl `unsigned long arg` | ptr-int width | AP04 |
| src/drivers/lights/led/ | ioctl `unsigned long arg` | ptr-int width | AP04 |
| platforms/posix/src/px4/common/px4_daemon/ | pthread_setname_np EFAULT | env/libc | — |
| CMakeLists.txt / cmake/ | gold linker override | build-system | — |
| platforms/posix/src/px4/common/main.cpp | poll/ppoll EFAULT | syscall restart | AP51 |

### [v1.16.2] Active Anti-Patterns
<!-- Populated by scout, updated by build/test fixers -->
| AP ID | Files | Status | Notes |
|-------|-------|--------|-------|
| AP04 | CDev.hpp, cdev_platform.cpp, uORBDeviceNode.hpp/.cpp, uORBManager.cpp, posix.h | resolved | Widened `unsigned long arg` to `uintptr_t` across CDev ioctl chain (6 files) |
| AP51 | platforms/posix main loop, px4_daemon/server_io.cpp | resolved | poll/ppoll EFAULT: capability-validated retry in server_io.cpp (commit ae1e2815cc) |
| -- | CMakeLists.txt | resolved | Gold linker probe guarded with `if(NOT PX4_CHERI_PURECAP)` |
| -- | tasks.cpp, px4_posix_impl.cpp, px4_sem.cpp | resolved | prctl PR_SET_NAME/PR_GET_NAME under `__CHERI_PURE_CAPABILITY__` |
| -- | sbus.cpp | resolved | Guard asm-generic/termbits.h for musl, provide fallback defines |
| -- | gps.cpp | resolved | Guard SPI ioctl for non-NuttX platforms |

### [v1.16.2] Dispatch Context
<!-- Written by supervisor before each dispatch -->
- Phase 4: AP04 (CDev ioctl unsigned long -> uintptr_t), gold linker guard, musl header gaps, prctl thread-naming
- Phase 5: AP51 (poll EFAULT on capability-validated pollfd), in-binary systemcmds test suite
- Phase 6: Assemble recipe from scratch tree diff; generate PATCHES.md, Dockerfile, project.yaml

### [v1.16.2] Architectural Decisions
<!-- Record every decision and why -->

### [v1.16.2] User Decisions
<!-- Written by supervisor from AskUserQuestion responses during Phase 2-3 -->
- **Re-port Strategy**: Replicate prior port approach — SITL/POSIX platform, new cheri.px4board config, selective submodule init (mavlink recursive, libevents, gps_devices, heatshrink), DDS + simulation Kconfig disabled, in-binary tests all systemcmds
- **CDev ioctl ABI (AP04)**: Same uintptr_t widening — apply unsigned long → uintptr_t across CDev.hpp, CDev.cpp, uORBDeviceMaster, uORBDeviceNode, px4_ioctl, and all overriding driver handlers
- **Test Strategy**: Attempt GoogleTest subset — try building a subset of GoogleTest tests without fuzztest under purecap. Fall back to in-binary systemcmds if not feasible.

### [v1.16.2] Files Modified
<!-- Updated by build-fixer and test-fixer -->
| File | Change Type | Reason |
|------|------------|--------|
| CMakeLists.txt | build-system guard | Guard gold linker probe with `if(NOT PX4_CHERI_PURECAP)` to prevent lld conflict |
| src/lib/cdev/CDev.hpp | AP04 type widen | ioctl virtual method: `unsigned long arg` to `uintptr_t` |
| src/lib/cdev/posix/cdev_platform.cpp | AP04 type widen | px4_ioctl: `unsigned long arg` to `uintptr_t` |
| platforms/common/uORB/uORBDeviceNode.hpp | AP04 type widen | ioctl override: `unsigned long arg` to `uintptr_t` |
| platforms/common/uORB/uORBDeviceNode.cpp | AP04 type widen | ioctl impl + ORBIOCISADVERTISED type fix: `unsigned long` to `uintptr_t` |
| platforms/common/uORB/uORBManager.cpp | AP04 cast fix | ORBIOCGADVERTISER cast to `uintptr_t` for pointer round-trip |
| platforms/posix/include/px4_platform_common/posix.h | AP04 type widen | px4_ioctl signature: `unsigned long` to `uintptr_t` |
| platforms/posix/src/px4/common/tasks.cpp | prctl + cast fix | prctl PR_SET_NAME thread-naming, pthread_exit `uintptr_t` cast, pid format `%d` to `PRId64` |
| platforms/posix/src/px4/common/px4_posix_impl.cpp | prctl thread-naming | Use prctl PR_SET_NAME under `__CHERI_PURE_CAPABILITY__` |
| platforms/posix/src/px4/common/px4_sem.cpp | prctl thread-naming | Use prctl PR_GET_NAME under `__CHERI_PURE_CAPABILITY__` |
| src/lib/rc/sbus.cpp | musl compat | Guard asm-generic/termbits.h for musl, provide fallback BOTHER/NCCS defines |
| src/drivers/gps/gps.cpp | platform guard | Guard SPI ioctl behind `#if defined(__PX4_NUTTX)` for non-NuttX builds |
| platforms/posix/src/px4/common/px4_daemon/server.cpp | AP51 poll() EFAULT fix | Validate pollfd capability (tag, bounds, permissions) on EFAULT and retry like EINTR |

### [v1.16.2] Blockers / Open Questions
<!-- Updated at every phase -->
- No remaining blockers. All identified anti-patterns resolved.
- 3 test exclusions (i2c_spi_cli, sleep, parameters disk-export) are environment/config limitations of SITL, not CHERI issues.

### [v1.16.2] Test Results
<!-- Updated by test-fixer -->
- Total tests: 15 (in-binary systemcmds)
- Passing: 12
- Failing: 3 (env/config-excluded, NOT CHERI issues)
- Failure categories: i2c_spi_cli (registry empty on SITL), sleep (real-time backend), parameters disk-export I/O
- CHERI faults (must be 0): **0** (verified by strace)
- GoogleTest subset: infeasible (fuzztest unconditionally links abseil/re2/protobuf via FetchContent)

### [v1.16.2] Dependencies & Infra Suggestions
<!-- Filled by finalizer/guide-updater -->
<!-- Project-specific deps go in projects/{target}/Dockerfile (via /opt/cheri-deps scripts). -->
<!-- A new COMMON purecap dep worth reusing is recorded here as an infra/deps suggestion. -->
No external purecap library dependencies. PX4 is self-contained via submodules. Python codegen packages (empy, jinja2, kconfiglib, etc.) are host-only tools installed by build.sh via pip and do not need purecap compilation.

### [v1.16.2] Session Log
<!-- Append-only log of major events -->
- Setup completed. Scratch tree: _work/px4-autopilot. Pinned ref: 54f0455ffcd755534539a7cf33a09a20bf71d29d (tag v1.16.2). Cross-compile: no.

#### [2026-06-07] cheri-scout (x3 parallel) — Phase 1
- 3 parallel scouts dispatched: structure, patterns, research
- Research scout found prior complete PX4 CHERI port in porting guide (baseline fd50e04a, 23 files, 683-line patch)
- Same anti-patterns expected: gold-vs-lld, CDev ioctl ABI (AP04), AP51 poll/ppoll, prctl thread-naming
- CHERI-safe subsystems identified: uORB, intrusive containers, flight math, param_value_u, px4::atomic
- Security CVEs identified that CHERI bounds would catch (CVE-2026-32706, GHSA-55wq-2hgm-75m4)
- GoogleTest/fuzztest path not purecap-compatible; use in-binary `tests all` systemcmds suite instead

#### [2026-06-08] cheri-scribe — Phase 4 (Build)
- Phase 4 (Build) completed -- 12 files modified, 5 anti-patterns resolved (AP04 ioctl ABI, gold linker guard, prctl thread-naming, sbus.cpp termbits.h, gps.cpp SPI ioctl)
- 1 anti-pattern remaining: AP51 (poll/ppoll EFAULT guard) -- deferred to test phase
- Build: SUCCESS (0 errors, 0 CHERI warnings), binary verified EF_AARCH64_CHERI_PURECAP
- 2 build-fixer dispatches used; all changes in single scratch-tree commit 73b299254f
- Consolidated Files Modified table (12 entries) and updated Active Anti-Patterns status

#### [2026-06-08] cheri-scribe — Phase 5 (Test)
- Phase 5 (Test) completed -- 13 files modified, 6 anti-patterns resolved
- 1 new file: server.cpp (AP51 poll() EFAULT capability-validated retry; corrected from server_io.cpp)
- 0 anti-patterns remaining -- all identified patterns resolved
- Test results: 12/15 systemcmds passing, 3 env/config-excluded (not CHERI)
- 0 CHERI faults (strace verified)
- GoogleTest subset: infeasible (fuzztest/abseil/protobuf FetchContent dependency)
- Test-fixer commit ae1e2815cc already has descriptive message -- no amendment needed

#### [2026-06-08] cheri-finalizer -- Phase 6
- Generated cherilinux.patch (299 lines, 13 files, +90/-13) from scratch tree diff
- Metrics computed deterministically: files_changed=13 insertions=90 deletions=13
- Test metrics from port-notes test results: tests_passing=12 tests_total=15 cheri_faults=0
- Created project.yaml (validated against schema), Dockerfile, PATCHES.md
- build.sh and test.sh retained from planner/test-fixer (already correct)
- Patch applies cleanly against baseline 54f0455f (verified via disposable worktree)
- Note: port-notes corrected server_io.cpp -> server.cpp (actual file with AP51 fix)

#### [2026-06-08] cheri-scribe -- Phase 8 (Final Pass)
- Phase 8 completed -- CHERI purecap port finalized. 13 files modified, 6/6 anti-patterns resolved
- Port recipe committed to projects/px4-autopilot/ (project.yaml, Dockerfile, cherilinux.patch, build.sh, test.sh, PATCHES.md, port-notes.md)
- Guide updates committed to guide/ (project-notes.md, index.md, VERSION bumped to 1.0.20)
- All port-notes sections verified complete; no placeholder text remaining
- Tagged ports-v1.0.20 and guide-v1.0.20
