# px4-autopilot — CHERI Linux (Morello) Port Patches

**Project**: px4-autopilot (PX4-Autopilot flight-control stack, POSIX/SITL platform, board `px4_sitl_cheri`)
**Upstream**: https://github.com/PX4/PX4-Autopilot.git
**Pinned ref**: `d6f12ad1c4f70ad3230afd7d86e971421e02fef4` (tag v1.17.0)
**Total files changed**: 27 (3 new: `boards/px4/sitl/cheri.px4board`, `boards/px4/sitl/src/i2c.cpp`, `boards/px4/sitl/src/spi.cpp`)
**Lines added/removed**: +193 / -25
**Patch file**: `cherilinux.patch` (`git diff d6f12ad1c4..HEAD` of the scratch tree, i.e. scratch commits 97872150dc board config, 0ed29dada0 build fixes, ab5fd19e77 prctl naming)

## Summary

This is a fresh port of v1.17.0. It replaces the earlier v1.16.2 recipe, which had 12/15 in-binary
tests passing and 3 tests written off as environment-excluded. On Morello purecap the port builds
with 0 compile errors and 0 CHERI warnings. **All 29 tests in upstream's own SITL harness
(`platforms/posix/cmake/sitl_tests.cmake`), plus `i2c_spi_cli`, pass with 0 CHERI faults**
(strace `si_code=0xa-0xd` and `BUS_ADRALN` = 0 across every test).

The core CHERI problems addressed:

- **ioctl argument width (AP78, with AP01 at the call sites).** PX4's character-device
  layer (`px4_ioctl`, `cdev::CDev::ioctl`, `device::CDev::ioctl`, the uORB `DeviceNode` and every
  override) declares the ioctl argument as `unsigned long`. That type is 8 bytes. A 16-byte
  capability passed through it loses its tag, and the handler's `*(T *)arg` then faults with
  CHERITAG. The whole chain is widened to `uintptr_t`, and the callers now pass `(uintptr_t)ptr`
  with no `unsigned long` narrowing.
- **Pointers passed to kernel ioctls as integers (AP01).** `ioctl(fd, X, (unsigned long)&v)`
  sends an untagged integer into the variadic ioctl, which a PCuABI kernel rejects with EFAULT.
  These call sites now pass the pointer itself.
- **poll() EFAULT on syscall restart (AP51).** This is a Morello kernel artifact. The px4 daemon
  server gets a capability-validated retry.
- **musl purecap thread naming (AP79).** `pthread_setname_np`/`pthread_getname_np` on the calling
  thread return EFAULT, because this libc passes the name buffer to `prctl` as an integer. This
  is a libc defect, not a PX4 bug. Each site calls `prctl(PR_SET_NAME/PR_GET_NAME, ptr)`
  directly under `__CHERI_PURE_CAPABILITY__`.
- **Small fixes**: AP07/AP01 casts in `tasks.cpp`, and a musl header gap in `sbus.cpp`.

The build configuration (toolchain file, link flags, board) is in `build.sh` and the new board
file. That recipe material is not in the patch except for the board file.

## Design Decisions

- **Board `px4_sitl_cheri`** (`boards/px4/sitl/cheri.px4board`, new). This is a delta merged on
  top of `default.px4board`, and it mirrors upstream's `test.px4board`, the config upstream's
  SITL harness runs on. It sets `CONFIG_BOARD_NOLOCKSTEP=y` because under lockstep
  `simulator_mavlink start` blocks until a simulator sends HIL_SENSOR. It also sets
  `LIGHTWARE_LASER_SERIAL=y`, which the `lightware_laser_test` needs. It disables only
  `UXRCE_DDS_CLIENT` and `SIMULATION_GZ_{MSGS,BRIDGE,PLUGINS}`. Those need external non-purecap
  stacks (Micro-XRCE-DDS, Gazebo) and no test uses them. `COMMON_SIMULATION`, `GYRO_FFT`,
  `SYSTEMCMDS_DYN`/`DYN_HELLO` and `BOARD_TESTING` stay enabled.
- **Test suite (user decision)**: the full upstream harness, re-implemented in `test.sh` without
  ctest. It uses the same templates, argv, working directories and PASS/FAIL regex semantics.
  `i2c_spi_cli` is added, for 29 tests in total. No test is skipped or modified.
  `CMAKE_TESTING=OFF` is required: with BUILD_TESTING on, v1.17.0 pulls in fuzztest, abseil and
  forced ASAN, and those are not purecap-viable.
- **I2C/SPI on SITL (user decision)**: `CONFIG_I2C`/`CONFIG_SPI` are defined in the SITL
  `board_config.h`, as the navio2 and beaglebone-blue Linux boards do. That builds the POSIX
  `I2C.cpp`/`SPI.cpp` drivers and the `-I/-s/-S/-X` bus options of
  `platforms/common/i2c_spi_buses.cpp`. Without them `i2c_spi_cli` fails on stock SITL too (getopt
  returns '?'). The test is unchanged. Empty bus tables (`i2c.cpp`, `spi.cpp`) satisfy the link.
- **Dynamic px4 link (user decision)**: `-rdynamic`, dynamic libc++, and static libc++abi +
  libunwind. The guide says this is the only exception configuration that works on Morello LLVM.
  It lets `dyn` dlopen `examples__dyn_hello.px4mod` (AP08). Without `dyn`, the upstream `dyn`
  test could not run. The binary's RUNPATH is `/morello/musl/lib` (set in `build.sh`), because
  the purecap `libc++.so.1` lives only in the sysroot. The Dockerfile checks the RUNPATH, the
  runtime libraries and the purecap loader `/lib/ld-musl-aarch64_purecap.so.1`.
- **Kernel UAPI headers**: the generated toolchain file passes `-idirafter /morello/usr/include`
  (kernel 6.7 UAPI from the base image) instead of pasted header definitions. With it, `gps.cpp`
  needs no change and `sbus.cpp` needs only a small `TCGETS2` fallback.
- **gold linker**: `-DUSE_LD_GOLD=OFF` on the configure line keeps PX4 from forcing
  `-fuse-ld=gold`, which cannot handle R_MORELLO relocations. The earlier `CMakeLists.txt` guard
  hunk is no longer needed and is gone from the patch.
- **Submodules**: only the four the board needs: mavlink (recursive), libevents, gps/devices and
  heatshrink. Init failures are fatal; there is no `|| true`.

## Changed Files

### `platforms/common/include/px4_platform_common/posix.h`

**Change type**: ioctl ABI width

**What**: `px4_ioctl(int fd, int cmd, unsigned long arg)` becomes `px4_ioctl(int fd, int cmd, uintptr_t arg)`.

**Why**: AP78 (ioctl width chain). Most PX4 ioctls carry a pointer in `arg`. An 8-byte
`unsigned long` cannot hold a 16-byte capability, so the tag was lost at this API boundary.
`uintptr_t` carries the full capability, and an integer argument still converts into it implicitly.

### `src/lib/cdev/CDev.hpp`

**Change type**: ioctl ABI width

**What**: the `cdev::CDev::ioctl` virtual takes `uintptr_t arg`.

**Why**: AP78. This is the base of the POSIX character-device dispatch that `px4_ioctl` calls,
so it must match the widened API.

### `src/lib/cdev/posix/cdev_platform.cpp`

**Change type**: ioctl ABI width + musl purecap thread naming

**What**: the `px4_ioctl` definition takes `uintptr_t arg`. Both `pthread_getname_np(pthread_self(), ...)`
calls (the fd-exhaustion warning path and the `px4_ioctl` debug path) use
`prctl(PR_GET_NAME, thread_name)` under `__CHERI_PURE_CAPABILITY__` instead.

**Why**: AP78 for the signature. For naming: musl purecap `pthread_getname_np` on the calling
thread returns EFAULT, because libc passes the buffer to `prctl` as an integer. `prctl` called
directly receives a real pointer. This was found in Phase 5 (ab5fd19e77).

### `src/lib/drivers/device/CDev.hpp`

**Change type**: ioctl ABI width

**What**: `device::CDev::ioctl` (line 83) takes `uintptr_t arg`.

**Why**: AP78. The v1.16.2 port missed this one. `device::CDev` derives from `cdev::CDev` and
re-declares `ioctl`. With the base widened and this one left as `unsigned long`, it would be a
hiding overload rather than an override, and virtual dispatch would silently skip every driver
built on it.

### `src/lib/drivers/led/led.cpp`

**Change type**: ioctl ABI width

**What**: the `LED::ioctl` declaration and definition take `uintptr_t arg`.

**Why**: AP78. The override must match the widened base signature (`override` would not compile
otherwise). This driver is not linked on SITL, but the source stays ABI-consistent.

### `src/drivers/px4io/px4io.cpp`

**Change type**: ioctl ABI width

**What**: the `PX4IO::ioctl` declaration and definition take `uintptr_t arg`.

**Why**: AP78. This override of `device::CDev::ioctl` must match the widened base. It is a
NuttX-only driver, kept consistent so the chain is widened everywhere.

### `src/drivers/telemetry/iridiumsbd/IridiumSBD.h`, `src/drivers/telemetry/iridiumsbd/IridiumSBD.cpp`

**Change type**: ioctl ABI width

**What**: `IridiumSBD::ioctl` takes `uintptr_t arg` in the header and the definition.

**Why**: AP78. Same as above: it overrides the widened `device::CDev::ioctl`. The driver is not in
the SITL board.

### `platforms/common/uORB/uORBDeviceNode.hpp`, `platforms/common/uORB/uORBDeviceNode.cpp`

**Change type**: ioctl ABI width

**What**: `DeviceNode::ioctl` takes `uintptr_t arg`. `ORBIOCSETINTERVAL` passes
`(unsigned)arg` explicitly to `set_interval_us()`. `ORBIOCISADVERTISED` writes through
`*(unsigned *)arg` instead of `*(unsigned long *)arg`.

**Why**: AP78. The uORB node is the main ioctl handler on SITL. `ORBIOCSETINTERVAL` carries an
integer, so the explicit extraction from `uintptr_t` makes the value-versus-pointer intent clear.
The `ORBIOCISADVERTISED` store width now matches the `unsigned` its callers pass.

### `platforms/common/uORB/uORBManager.cpp`

**Change type**: pointer-to-integer cast fix

**What**: `ORBIOCGADVERTISER` (`orb_advertise_multi`), `orb_check` (`ORBIOCUPDATED`, ~:400) and
`orb_get_interval` (`ORBIOCGETINTERVAL`, ~:410) pass `(uintptr_t)ptr` instead of
`(unsigned long)ptr` / `(unsigned long)(uintptr_t)ptr`.

**Why**: AP01 / AP78. Casting through `unsigned long` strips the tag, and `DeviceNode::ioctl` then
dereferences `*(bool *)arg` / `*(unsigned *)arg` and faults with CHERITAG. `orb_check` is
SITL-reachable through DatamanClient (navigator/dataman), `test_rc` and the parameters code. The
`sitl-dataman` test exercises it, fault-free under strace.

### `src/modules/mavlink/mavlink_shell.cpp`

**Change type**: pointer-to-integer cast fix

**What**: `ioctl(_from_shell_fd, FIONREAD, (unsigned long)&ret)` becomes `ioctl(_from_shell_fd, FIONREAD, &ret)`.

**Why**: AP01. The variadic libc `ioctl` must receive a capability. An integer-cast address reaches
the PCuABI kernel untagged and fails with EFAULT. `mavlink_main.cpp:710` (FIONSPACE) is
NuttX-only and is unchanged.

### `src/lib/drivers/device/posix/I2C.cpp`

**Change type**: pointer-to-integer cast fix

**What**: `::ioctl(_fd, I2C_RDWR, (unsigned long)&packets)` becomes `::ioctl(_fd, I2C_RDWR, &packets)`.

**Why**: AP01. Same as `mavlink_shell.cpp`. This file is built because CONFIG_I2C is now enabled
on SITL (user decision).

### `platforms/posix/src/px4/common/tasks.cpp`

**Change type**: pointer/integer cast fix + format fix + musl purecap thread naming

**What**: `pthread_exit((void *)(unsigned long)ret)` becomes `pthread_exit((void *)(uintptr_t)ret)`.
The `px4_show_tasks` pid print casts the `pthread_t` through `(unsigned long)(uintptr_t)`.
`entry_adapter` and `px4_prctl(PR_SET_NAME)` call `prctl(PR_SET_NAME, name)` under
`__CHERI_PURE_CAPABILITY__`.

**Why**: AP01: an integer becomes a pointer only through `uintptr_t`. AP07: musl `pthread_t` is a
pointer (a capability), so a direct `(unsigned long)` cast is a capability-to-integer conversion.
Going through `uintptr_t` takes the address explicitly for the `%lu` print. Naming: see the musl
purecap EFAULT note in the Summary.

### `platforms/posix/src/px4/common/px4_posix_impl.cpp`

**Change type**: musl purecap thread naming

**What**: `init()` names the main thread with `prctl(PR_SET_NAME, app_name)` under
`__CHERI_PURE_CAPABILITY__`, and includes `<sys/prctl.h>`.

**Why**: AP79. musl purecap `pthread_setname_np(pthread_self(), ...)` returns EFAULT (libc defect, see
Summary).

### `platforms/posix/src/px4/common/px4_sem.cpp`

**Change type**: musl purecap thread naming

**What**: the `px4_sem_timedwait` failure diagnostic reads the thread name with
`prctl(PR_GET_NAME, thread_name)` under `__CHERI_PURE_CAPABILITY__`.

**Why**: same musl purecap `pthread_getname_np` EFAULT.

### `platforms/common/px4_work_queue/WorkQueue.cpp`

**Change type**: musl purecap thread naming

**What**: the `WorkQueue` constructor names its thread with `prctl(PR_SET_NAME, _config.name)`
under `__CHERI_PURE_CAPABILITY__`, with a guarded `<sys/prctl.h>` include.

**Why**: same musl purecap `pthread_setname_np` EFAULT. Found in Phase 5 (ab5fd19e77).

### `platforms/common/work_queue/work_thread.c`

**Change type**: musl purecap thread naming

**What**: `work_usrthread` names the "USR" thread with `prctl(PR_SET_NAME, "USR")` under
`__CHERI_PURE_CAPABILITY__`.

**Why**: same musl purecap `pthread_setname_np` EFAULT (ab5fd19e77).

### `src/modules/simulation/simulator_mavlink/SimulatorMavlink.cpp`

**Change type**: musl purecap thread naming

**What**: the `sim_send` (`send()`) and `sim_rcv` (`run()`) threads are named with `prctl(PR_SET_NAME, ...)`
under `__CHERI_PURE_CAPABILITY__`.

**Why**: same musl purecap `pthread_setname_np` EFAULT (ab5fd19e77). `simulator_mavlink` runs in
the upstream harness. Across the run there are 17 `PR_SET_NAME` calls and 0 EFAULT.

### `platforms/posix/src/px4/common/px4_daemon/server.cpp`

**Change type**: kernel syscall-restart workaround

**What**: in `_server_main`, `EINTR` from `poll()` still continues. On purecap, an `EFAULT` is
retried only if the `poll_fds` capability is provably sound: tag set, address within
`[base, base+length)` for the full `nfds * sizeof(pollfd)`, and `PERMIT_LOAD` present. Any other
error is still logged and breaks the loop as before.

**Why**: AP51. Under concurrent signals the Morello kernel can return EFAULT for a valid pollfd
capability when it restarts the syscall (strace: `ERESTARTNOHAND -> EFAULT`). The validation keeps
this from being a blind retry: a really bad pointer still fails. In Phase 5 strace showed
`ERESTARTNOHAND -> EFAULT -> validated retry -> success`. The mavlink receiver's timed `ppoll` hit
the same artifact once. Its loop already treats `ret <= 0` as "no data" and polls again, so it
needs no patch.

### `boards/px4/sitl/cheri.px4board` (new)

**Change type**: build configuration

**What**: the `px4_sitl_cheri` board delta: `CONFIG_BOARD_NOLOCKSTEP=y`,
`CONFIG_DRIVERS_DISTANCE_SENSOR_LIGHTWARE_LASER_SERIAL=y`, and `=n` for `MODULES_UXRCE_DDS_CLIENT` and
`MODULES_SIMULATION_GZ_{MSGS,BRIDGE,PLUGINS}`.

**Why**: this is not a CHERI fix; it is the reproducible test configuration (see Design
Decisions). It is carried in the patch rather than written by a build.sh heredoc, so the shipped
config and the tested config are the same file. The v1.16.2 heredoc also set Kconfig symbols that
v1.17.0 removed.

### `boards/px4/sitl/src/board_config.h`

**Change type**: build configuration (user decision)

**What**: `#define CONFIG_I2C 1` and `#define CONFIG_SPI 1`.

**Why**: this is needed for the `i2c_spi_cli` test to pass unmodified (its bus options are
compiled only under these macros), and it puts the POSIX I2C/SPI drivers, with their CHERI fixes,
in the build. It is not CHERI-specific: the test fails on stock SITL without it.

### `boards/px4/sitl/src/i2c.cpp` (new), `boards/px4/sitl/src/spi.cpp` (new), `boards/px4/sitl/src/CMakeLists.txt`

**Change type**: build configuration (user decision)

**What**: empty `px4_i2c_buses[I2C_BUS_MAX_BUS_ITEMS]` / `px4_spi_buses[SPI_BUS_MAX_BUS_ITEMS]`
tables (all entries bus = -1), added to `drivers_board`.

**Why**: once CONFIG_I2C/CONFIG_SPI are on, the bus iterator code references these board tables.
SITL has no physical buses, so the tables are empty. This follows the existing Linux boards.

### `src/lib/rc/sbus.cpp`

**Change type**: musl compatibility

**What**: in the `__PX4_LINUX` branch, define `TCGETS2` / `TCSETS2` (`_IOR`/`_IOW('T', 0x2A/0x2B,
struct termios2)`) only `#if !defined(TCGETS2)`.

**Why**: this is not a CHERI pattern. `struct termios2` now comes from the kernel UAPI
`asm-generic/termbits.h` via `-idirafter /morello/usr/include`. But musl's `<sys/ioctl.h>` does not
include the kernel's `asm/ioctls.h`, so the termios2 ioctl numbers that the non-standard 100 kbaud
SBUS rate needs are missing. The guard makes the fallback a no-op wherever the libc provides them.
This replaces the larger pasted `termios2` struct in the v1.16.2 patch.

### `src/modules/gyro_fft/CMakeLists.txt`

**Change type**: build flag (non-CHERI warning, deliberate)

**What**: upstream already adds `-Wno-asm-operand-widths` for posix builds on Apple arm64 hosts.
The condition is extended to `CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64"`, which covers Linux
aarch64 including Morello purecap.

**Why**: `gyro_fft` compiles CMSIS-DSP, whose `cmsis_gcc.h` contains Cortex-M inline asm that
binds 32-bit `uint32_t` values to `"r"` operands. On any AArch64 target those are 64-bit
registers, so clang warns `-Wasm-operand-widths`. That asm is never used on SITL (AP10-adjacent:
foreign-ISA asm in a portable build), which is the reason upstream suppresses the same warning
for Apple arm64. **This is a clang asm-width warning, not a CHERI diagnostic.** No `-Wno-cheri*`
flag is used anywhere, and `build.sh` fails the build if one reaches the compiler. `-Wcheri*`
stays fully on for this module. The alternative, disabling `GYRO_FFT`, would break the
`imu_filtering` test, which the full upstream harness requires.

## Disabled Features

- `MODULES_UXRCE_DDS_CLIENT`: the Micro-XRCE-DDS client is an external stack that is not ported
  to purecap. No test uses it.
- `MODULES_SIMULATION_GZ_{MSGS,BRIDGE,PLUGINS}`: Gazebo bridge/plugins (non-purecap external
  stack). No test uses them. `simulator_mavlink` and the rest of `COMMON_SIMULATION` stay enabled.
- Lockstep scheduler: `BOARD_NOLOCKSTEP=y`, as in upstream `test.px4board`. With no simulator
  stepping time, lockstep blocks `simulator_mavlink start`.
- GoogleTest/fuzztest unit tests (`CMAKE_TESTING=OFF`): they pull abseil/re2/protobuf/antlr plus
  forced ASAN, which is not purecap-viable. The in-binary SITL harness is the test suite.

## Known Limitations

- **AP15 open: `src/lib/drivers/device/posix/SPI.cpp` :139/:140/:180/:181.**
  `spi_transfer.tx_buf/rx_buf = (uint64_t)ptr` stores a pointer in a u64 kernel ABI field. The
  Morello kernel's spidev UAPI header (`/morello/usr/include/linux/spi/spidev.h`) declares these
  fields `__u64`, so userspace can pass only an address. Whether a PCuABI kernel accepts this for
  `SPI_IOC_MESSAGE` is unknown. It compiles with 0 CHERI warnings. It cannot be reached on SITL (no
  spidev, empty bus table), so the 29 tests do not exercise it. It needs checking on real Linux
  SPI hardware.
- **AP01/AP07 open: `platforms/common/include/px4_platform_common/log.h:161`.**
  `__px4__log_thread_arg` is `(unsigned int)pthread_self()`. musl `pthread_t` is a pointer, so the
  correct form is `(unsigned)(ptraddr_t)pthread_self()`. The macro raised no warning and was not
  reached in any test (that log-format variant is not active on this build), so it was left
  unmodified.
- The logger prints `pthread_setschedparam failed (1)`: EPERM, because the container lacks
  `CAP_SYS_NICE`. This is environmental, not CHERI, and does not affect any test result.
- `param import/export failed (-1)` lines in `cmd_template`/`imu_filtering` output come from the
  upstream scripts, which never `param select`, and the POSIX flash-param stubs. Both tests pass.
- Thread naming uses `prctl` directly only because of the musl purecap libc defect. Once
  `pthread_[gs]etname_np` on the calling thread is fixed in the sysroot, those hunks can be
  dropped.
