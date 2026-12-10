# Linux reset through the reset controller (8 December 2026, build 69)

**Result: `reboot` in the Linux shell resets the SoC through `megasoc_reset_ctrl`, and the board comes back to Linux by
itself in 28.9 s. 25 of 25 reboots. The new kernel is on the SD card; it was written there through the SoC.
No change to the FPGA design, no new bitstream.**

Capture names below are files on the SoC Labs build server. The sources and the scripts are in this contribution.

Why: build 69 put the reset controller on the board (`build69_notes.md`), and 3500 warm resets under load passed
(`warm_reset_load_20261208.md`). Both notes list the same gap: Linux could not ask for the reset. The kernel had no
entry for the controller, and `reboot` ended in "System halted".

## 1. What changed in Linux

| Part | Change |
|---|---|
| Device tree `linux/megasoc-haps-sx.dts` | The reset controller at 0x4000_B000 as a `syscon`; a `syscon-reboot` node that writes 1 to RESET_REQ (offset 0, bit 0 = software reset) |
| Kernel configuration `linux/megasoc_fragment.config` | `POWER_RESET_SYSCON`, `MFD_SYSCON`; `DEVMEM`, so that the shell can read the cause register with `devmem` |
| Init script `linux/init` | `reboot` is the direct system call (`busybox reboot -f`): PID 1 is the shell, not BusyBox init. The banner says so |

Kernel 6.6.161 as before, same toolchain and BusyBox. Image 6,522,888 bytes (md5 e965b589), device tree 2,736 bytes
(md5 c6ea6ec5). No kernel source is changed: the driver is mainline `syscon-reboot`. `linux/linux_changes_20261208.diff`
is the diff of the three files against the ones behind the kernel that was on the card.

## 2. Tests of the reboot

| Test | Result |
|---|---|
| Control: the kernel that was on the card, `reboot -f` | No reset, as it must: "Reboot failed -- System halted" |
| New kernel and device tree loaded over the UART; `reboot` | The kernel prints "Restarting system"; the monitor banner is back 0.3 s later; cause read by the monitor 00000001 |
| New kernel from the SD card, 20 reboots in a row, no help from the host | 20 of 20 back to Linux, 28.9 s each, cause 0x00000001 read in Linux every time |
| The same with the final loader, 5 reboots | 5 of 5 |

In the new kernel `/dev/mem` exists and the `syscon-reboot` driver is bound to the `reboot` node. After a `reboot` the
boot ROM monitor waits out its key window, starts the loader from the flash, and the loader boots Linux from the card.
The 28.9 s are the normal boot time of the board: 28 s after a host reset request.

The control came first. It shows that the script tells a reset from no reset.

## 3. Getting the kernel onto the SD card

The bench PC has no card reader, so the new files were written through the SoC. Two programs:

- **`sdput`** (`firmware/linux_boot/sdput.c`), a flash image. The host loads the payload and a descriptor into the DDR4
  over the UART; sdput checks them, then writes with FatFs. It never opens an existing file for writing, and every
  transfer is one 512-byte block, the driver path that `sdio_tests` exercises in every regression. Steps: payload
  CRCs; card initialisation and 16 scratch sectors written and read back; mount and the CRC of every file already on
  the card; a 64 KB trial file; the new files, each read back and compared; the old files once more. It stops at the
  first step that fails.
- **`sdboot` version 4** (`firmware/linux_boot/sdboot_v4.c`), the loader in the flash. It uses `MEGASOC2.DTB` and
  `IMAGE2` when both exist and carry the right magics, else `MEGASOC.DTB` and `IMAGE`. `SHIM.BIN` serves both.

| Step | Result |
|---|---|
| Dry run of sdput: everything except creating files | PASS in 38 s. Payload intact in the DDR4 after the board reset; the three files on the card have the expected CRCs; 15,179 MB free |
| The write | PASS in 193 s. `WRTEST.BIN`, `MEGASOC2.DTB` and `IMAGE2` written and read back; `IMAGE2` took 27.6 s to write. The old files have the same CRCs afterwards |
| First boot with sdboot version 4 | "second set found", kernel set 2, Linux up 28 s after the reset request, new banner |
| Fallback: a build of version 4 that looks for a second set that does not exist | It says so, loads the first set, and the old kernel comes up |

Files on the card now: `SHIM.BIN`, `MEGASOC.DTB`, `IMAGE`, `MD5SUMS.TXT`, `README.TXT` (all of 12 November, unchanged),
`WRTEST.BIN`, `MEGASOC2.DTB`, `IMAGE2`.

While sdput runs the host sends one byte every 20 s. Without it the board's reset policy would restart the SoC after
215 s of silence, in the middle of a write.

## 4. Things to know

- **The older bench scripts restore sdboot version 3.** `b69_test.sh`, `rc_all.sh`, `wrl_all.sh`, `one_flash.sh` and
  the others end by programming the version 3 image. Version 3 knows only the first kernel set, so after such a script
  the board runs the old kernel again. `host/loader_swap.sh <tag> <version 4 image>` puts version 4 back.
  **Corrected 10 December:** the scripts now take the loader from `host/loader.env`, which names version 4
  (`followup_20261210.md`).
- **The fallback was tested for a missing second set only.** A second set with a bad magic takes the same path in the
  code but was not produced on the card.
- **`poweroff` still only halts.** There is no power control to call.
- **The watchdog is not used by Linux.** Its device tree node stays disabled.
- **MegaSoC-Tech still has sdboot version 3** in `software/src/sdboot/`. Version 4 is here only.
  **10 December:** version 4 and sdput are proposed there as MegaSoC-Tech PR #37.
- The first version 4 binary ran the 20-reboot loop. The final one adds one message and the test switch; it ran the
  fallback test and the 5-reboot loop, and is the one in the flash.

## 5. Building and running

- **Linux.** Kernel 6.6.161 with `linux/megasoc_fragment.config` on top of `allnoconfig`, the device tree compiled with
  `dtc`, the initramfs with `linux/init` built into the Image. The fragment names the initramfs list by its path on
  the build server. The EL3 shim, the build script, the initramfs list and the console tools are not in this folder
  yet.
- **sdboot version 4** builds with the makefile of `software/src/sdboot/` in MegaSoC-Tech, unchanged. The fallback
  test is the same build with `APP_TESTDEFINES=-DSDBOOT_SET2_ABSENT_TEST=1`.
- **sdput** builds with a copy of that makefile and three changes: the source name;
  `-DSDIO_BUSY_TIMEOUT_CYCLES=50000u -DSDIO_TIMEOUT_TICKS_PER_MS=20000u` in place of
  `-DSDIO_BUSY_TIMEOUT_CYCLES=5000000u`; `-DSDIO_PROFILE=0`. One data line, 512-byte transfers only. The makefiles are
  not in this folder: they carry an Arm header.
- Both were built from MegaSoC-Tech 65d8aba with the FPGA console setting.
- `host/sdput_run.py <folder> check|write` programs sdput, loads the payload and the descriptor into the DDR4, resets
  the board, starts sdput and keeps the board's reset policy quiet. `check` is the dry run. The descriptor layout is in
  that script and in `sdput.c`. `host/sdput_all.sh check|write` wraps it for the bench PC and puts a loader back.
- `host/lr_run.py <folder> C|N|S<n>` runs the reboot tests: `C` the control, `N` the new kernel over the UART, `S<n>`
  n reboots of the kernel on the card. `host/lr_all.sh <tag> <part>...` wraps it for the bench PC.
- sdput uses the DRAM at 0x8400_0000 for the descriptor and from 0x8401_0000 and 0x8500_0000 for the payload, and the
  scratch sectors 0x1040 to 0x104F of the card. It expects the 20 MHz counter of the HAPS-SX build.

Records: Jira MGSOC-39 and this contribution. The board runs build 69 with sdboot version 4 in the flash and the new
kernel up.
