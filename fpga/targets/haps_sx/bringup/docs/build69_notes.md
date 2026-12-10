# Build 69 - the upstream reset controller on the FPGA, 8 December 2026

**Build 69 = build 68 + the reset controller of MegaSoC-Tech (megasoc_reset_ctrl, with the DRAM quiesce state of #36)
+ the QSPI controller sources at the commit MegaSoC-Tech now pins (04c798c) + the banner "build 69".**

`haps_top_build69_reset_ctrl_20261208.bit`, md5 21b3bb07739c41d577b7abfe70ce6e83, 199,112,105 bytes, written 15:05 UTC.
**Result: built first pass, timing met, on the board since 15:09 UTC. The reset controller works: 7 of 7 monitor-level
tests and 3 of 3 MegaSoC-Tech test programs pass, the board regression is unchanged from build 68.**
Capture and log names below are files on the SoC Labs build server. The scripts and sources are in this contribution.

## 1. Why this content

The plan was a build 69 with the MegaSoC-Tech changes merged since build 68 (#34, #35, #36). Checked against the FPGA
tree, none of the three changes the FPGA hardware by itself:

| MegaSoC-Tech change | In the FPGA tree | Effect on the FPGA netlist |
|---|---|---|
| #34, two-stage synchroniser on the GIC SPI inputs | The FPGA copy of `megasoc_irq_sync.v` has had its own two-stage synchroniser, with `ASYNC_REG`, since 30 September 2026 | none, already there |
| #35, `sl_ahb_qspi` 6d3cab5 to 04c798c: `start_req` without a static hazard on `QSPI_nCS` | one line of `qspi_controller.sv` | none, section 2 |
| #36, DRAM quiesce before a warm reset | lives in `megasoc_reset_ctrl`, its hook-up and the LPDDR4 path. The FPGA tree had no `megasoc_reset_ctrl` (work record row 75) and has no LPDDR4 | needs the reset controller |

The FPGA project compiles its own copies of the integration files (`patches/megasoc_tech/`). Its peripheral subsystem
was closest to the upstream file of October 2025 (b4147eb), before the reset controller existed. So a build with only
the three changes would have been build 68 again, and build 69 ports the reset controller instead. That is what puts
#36 on the board. The README of 1 December said that #34 was not in build 68; that line is corrected there.

## 2. The chip select in the build 68 netlist (#35)

Upstream 04c798c writes `QSPI_enable_sync & QSPI_enable_sync_prev & armed` in place of
`QSPI_enable_sync & ~QSPI_enable_sync_rise & armed`. Same function; the old form could pulse for zero time in gates.
In build 68, after synthesis and after routing, the pad buffer of
`QSPI_nCS` is driven by one LUT6, INIT `0001010101010101`, whose inputs are register outputs (`QSPI_enable_sync`,
`QSPI_enable_sync_prev`, `armed`, `QSPI_SCLK_e`, state bit 1) and one LUT2 that ORs state bits 0 and 2. The INIT value
is the 04c798c form: `QSPI_enable_sync` enters once. Vivado had already reduced the old text to the new function.

Build 69 compiles the variant regenerated from 04c798c all the same (`rtl/qspi_fpga/`, only the `start_req` line and the
header lines differ from build 68). Benches on it (`scripts/qspi_variant_benches_20261208.log`): 6 of 6, 21 of 21, 64 of 64,
monitor replay "raw, read-back correct, 14 transactions" with 0 and with 40 idle cycles.

## 3. The port

`megasoc_reset_ctrl.sv` is compiled in place from `megasoc_tech/logical/reset_controller/`, unmodified (md5 0162e855,
MegaSoC-Tech main 65d8aba). `scripts/apply_build69_resetctrl.py` edits the project's own copies of five integration
files by fixed text edits, each asserted. The five changes are also in `patches/megasoc_tech/*.build69.diff`.

| Project copy | Change | Upstream source of the change |
|---|---|---|
| `megasoc_peripheral_subsystem.sv` | reset controller on APB slot 11 (0x4000_B000), ports, watchdog `WDOGRES` to it | abe858e, 5feda65, 65d8aba (#36 ports) |
| `megasoc_tech_wrapper.sv`, live module | `SYS_RESETn_int`, `SYS_HRESETn`, `SYS_PRESETn` and their synchronisers; who takes which reset | abe858e, 5feda65, f76c23c, 65d8aba |
| `megasoc_power_control.sv` | `WARM_RESETn`: ROM and SRAM PPU and LPD also reset on a warm reset | f76c23c (#17) |
| `megasoc_ROM_power_control.sv`, `megasoc_SRAM_power_control.sv` | `PPU_RESETn` for the PPU and the LPD; the PCSM stays on the power-on reset | f76c23c (#17) |

Who takes which reset, as upstream:

| Reset | Blocks |
|---|---|
| `SYS_RESETn`, the board reset of `haps_reset_ctrl` = power-on reset of the SoC | reset controller, QSPI controller, power control and PCSMs, CPU power-on reset, the debug taps of the wrapper |
| `SYS_RESETn_int` = `SYS_RESETn` and no warm reset in progress | CPU warm and L2 resets (ANDed with the power control outputs), GIC and CPU debug APB, NIC-400, SD controller and its bridge, ROM and SRAM PPUs, the DRAM port |
| `SYS_HRESETn`, `SYS_PRESETn`, staged | peripheral subsystem (AHB side first, APB side four cycles later) |

FPGA differences from upstream:

- **DRAM port.** Upstream without LPDDR4 leaves its DRAM model on the power-on reset. Here the DDR4 bridge takes
  `SYS_RESETn_int`: its two AXI converters and the IP's AXI shim then reset together with the NIC-400, which is what
  every board reset has done since build 58. The DDR4 IP itself is reset from PB1 only, so the DRAM keeps its contents.
- **Quiesce.** No LPDDR4, so the acknowledge follows the request, as in upstream's non-LPDDR4 branch. The QUIESCE
  state of #36 is passed in one cycle.
- **Not taken:** the PL031 reset change (#31), the DRAM PPU (#24), the AHB default slave and APB slots C to F (#20).
  The FPGA peripheral subsystem is otherwise unchanged.

After a warm reset the CPU restarts in the boot ROM. The QSPI controller keeps its registers, as upstream, because
the flash chip has no reset pin.

## 4. Simulation before the build

`scripts/run_tb_reset_glue.sh` (Vivado simulator) cuts the reset glue out of the edited wrapper and runs it with the
upstream controller in `scripts/tb_reset_glue.sv`. Log `scripts/tb_reset_glue_20261208.log`: 21 checks, 0 errors.

| Event | What the resets do (20 MHz clock cycles) |
|---|---|
| Board reset released | `SYS_RESETn_int` high for 3 cycles, low for 12, released at +15. AHB reset released at +6, APB at +10. Cause 0x10 |
| Software reset, write 1 to RESET_REQ | quiesce request at +6, resets fall at +9, AHB released at +13, APB at +17, system at +22: 13 cycles in reset. Cause 0x01 |
| Watchdog request (level until the APB reset) | one reset, cause 0x02, the request clears with the APB reset |
| Debug request held high for 100 cycles | one reset, the system is released while the request is still high. Cause 0x04 |
| RESET_REQ bits 1 and 2; bit 3 | one reset each with causes 0x02 and 0x04; bit 3 does nothing |
| Board reset in the middle of a warm reset | clean restart, cause 0x10 only |

Not simulated: the SoC. The first instruction fetch after a warm reset, with the ROM PPU sequencing again, was
verified upstream in simulation; here it is tested on the board.

## 5. Build script and board tests

- `scripts/rebuild_bitstream69.tcl`: the contributed build 68 script with new names, commit and md5 values, the reset
  controller source, and its checks (source md5, compile order, the instance in the elaborated design, registers in the
  netlist). The inherited post-synthesis checks were dry-run on the finished build 68 synthesis before the build: all
  pass.
- `host/rc_test.py`: the reset controller through the boot ROM monitor. `host/rc_all.sh`: that script, then three
  MegaSoC-Tech test programs from the flash (reset_controller_tests, watchdog_tests, sram_warm_reset_retention_tests,
  built from MegaSoC-Tech 65d8aba with the FPGA console setting), then restore. `rc_all.sh b68 control` is the control
  run on build 68, where the tests must fail. `host/one_flash.sh` runs one flash image and restores.
- `host/b69_test.sh`: the build 68 board test script with new names; its flash cache part uses the corrected
  `cacheon.py`.
- Two bench facts from the control run. The monitor prints the id of the W25Q32FW as `JEDEC=1660EF`. After the
  monitor's `n` command its erase and program commands do nothing until a board reset, so a script must leave the chip
  in SPI mode before the next image is programmed.

## 6. Build

Launched 12:01 UTC, one run of `scripts/rebuild_bitstream69.tcl` from sources to bitstream, no stop.
Synthesis until 13:00, placed 14:00, routed 14:55, bitstream 15:05 UTC.

| Stage | Build 69 | Build 68 |
|---|---|---|
| Placed, WNS | +0.537 ns | +0.572 ns |
| Routed first pass, WNS | +0.596 ns | +0.551 ns |
| Routed first pass, WHS | +0.010 ns, 0 failing endpoints | +0.010 ns, 0 failing endpoints |
| LUTs | 310,094 | 310,092 |
| Registers | 115,886 | 115,834 |
| DRC | 20 warnings, 0 errors | 20 warnings, 0 errors |

Netlist checks: 39 registers under the reset controller, the wrapper's reset synchroniser flops present, the QSPI
marks as in build 68 (431 controller registers, 1283 register clock pins all on HAPS_CLK), no latch, 2 GIC clock-gate
buffers, 6 SD ports.

The warm reset in the routed design: the flop `sys_reset_req_sync2` drives five LUTs, one per
group of loads. The largest group goes through a global buffer to 5022 reset pins. Slack of the paths through that
flop: 44.1 ns of the 50 ns period, hold-type 0.250 ns. Worst recovery 2.776 ns and removal 0.062 ns of the design are
in the DDR4 bridge, as before.

## 7. On the board, 15:06 to 15:55 UTC

Programmed over JTAG, DDR4 calibration without error. Banner `[mon] build 69 QSPI/flash monitor v6.0`.
The first boot after programming went to Linux from the SD card with no host input.

**Reset controller** (`host/rc_all.sh`; the same scripts on build 68 are the control):

| Test | Build 69 | Build 68, control |
|---|---|---|
| M1 cause register after a board reset, clear, software reset by a write of 1 to 0x4000_B000 | PASS: 00000010, 00000000, banner 0.01 s after the write, cause 00000001 | FAIL: reads 00000000, no reset |
| M2 watchdog, 0.5 s load, INTEN and RESEN, not served | PASS: reset after 1.01 s, cause 00000002, watchdog control back at 0 | FAIL: no reset |
| M3 RESET_REQ bits 1 and 2, bit 3 | PASS: causes 00000002 and 00000006, bit 3 no reset | FAIL |
| M4 three DRAM words over a software reset; flash id and window words after it | PASS: words kept, id and words equal | FAIL: no reset |
| M5 software reset with the flash chip in continuous read | PASS: the new monitor identifies the chip, the window reads the same words | FAIL: no reset |
| M7 20 software resets in a row | PASS: 20 of 20 | not run |
| M6 software reset, then no host input | PASS: monitor banner, then Linux up 27.9 s after the write | not run |
| `reset_controller_tests` from the flash (MegaSoC-Tech) | PASS: entry cause 0x10, after the reboot 0x01 | FAIL: entry cause 0x00 |
| `watchdog_tests` from the flash (MegaSoC-Tech) | PASS: cause 0x02 after the watchdog reset | not run |
| `sram_warm_reset_retention_tests` from the flash (MegaSoC-Tech) | PASS: 256 of 256 words retained | not run |

The three programs have two phases. The program asks for the reset; the boot ROM monitor starts it again from the
flash without help from the host; the second phase reads the cause.

**Board regression** (`host/b69_test.sh`, the build 68 script):

| Test | Build 69 | Build 68 |
|---|---|---|
| 10 proven regression images from the flash | 10 PASS, 286 s | 10 PASS, 287 s |
| ddr4_fpga_tests from the flash | PASS, 0 errors | PASS, 0 errors |
| sdio_tests, the unpatched image that aborted on 26 November | PASS, 0 errors | PASS, 0 errors |
| sdio_tests, the image of 25 November | PASS, 0 errors | PASS, 0 errors |
| Multi-block SD write stress, 4-bit, 10 MHz | PASS, 0 of 101 runs failed | PASS, 0 of 101 |
| RAM mode from the DDR4, 8 images | 8 PASS, 70 s | 8 PASS, 70 s |
| Program the flash, then boot: SD test runs that aborted | 0 of 13 | 0 of 13 |
| Boot only: boots that failed | 0 of 300 | 0 of 300 |
| Flash cache on, 3 images (corrected script) | 3 PASS | 13 of 13 on 1 December |
| SD loader version 3 to Linux, after a reset request | 28 s, five times | 28 to 29 s |

**uart_tests with its software reset sub-test** (work record row 75), `host/one_flash.sh`: on build 69 the reset now
happens. The program then starts from its beginning, reaches the same sub-test and resets again: 20 starts in 60 s, no
end. The sub-test expects to run on after `system_sw_reset()`; with the present controller the CPU restarts. That is a
property of the test, not of the hardware. The regression keeps the image built with `-DSKIP_SWRESET_TEST`;
`reset_controller_tests` covers the function.
**10 December:** Jira MBT-77, and MegaSoC-Tech PR #38 does the part in two passes. The corrected test passes 3 runs
of 3 on the board (`followup_20261210.md`).
**10 December, later:** PR #38 is merged as 259a525. The regression runs uart_tests with its reset part, 10 of 10
images in 290 s (`followup_20261210.md`, section 5).

## 8. State and what is not done

- The board runs build 69 with SD loader version 3 in the flash, console daemon running, Linux up since 15:55 UTC.
  Build 68 ended its Linux run at 6 days 19 h 40 min (589,237 s, 12:15 UTC), taken for the control run.
- Fallback: the build 68 bitstream.
- Records: Jira MGSOC-18 (the FPGA implementation task) and this contribution.
- Tested later on 8 December: a warm reset in the middle of DRAM or SD traffic, section 9. Not tested: the debug reset
  request input (tied to 0, as upstream); a long run on build 69. 10 December: the Linux run of 8 December was
  ended for control runs after 1 d 14 h 4 min without a reset.
- Linux cannot ask for the reset yet: the kernel has no driver entry for the controller (`reboot` does nothing).
  Done later on 8 December, section 10: the board now runs SD loader version 4 and a kernel with that entry.
- Not in this build: the repair of the monitor's `i` command, the stock boot ROM, the PL031 reset change (#31), the
  AHB default slave and APB slots C to F (#20).
- Not run, as before: SoC-level simulation, netlist simulation, CDC check, formal proof.

## 9. Warm reset under load (8 December, 16:55 to 17:46 UTC)

`warm_reset_load_20261208.md`. A flash image asks for a reset while the DRAM port or the SD controller is busy, and
checks the cause, the DRAM and the card after every restart.

| Mode | Resets in three runs | Came back by themselves | Errors |
|---|---|---|---|
| Idle, software reset | 700 | 700 | 0 |
| DRAM loop, software reset in the middle | 700 | 700 | 0 |
| DRAM loop, watchdog reset | 700 | 700 | 0 |
| SD reads by DMA, watchdog reset | 700 | 700 | 0 |
| SD writes by DMA, watchdog reset | 700 | 700 | 0 |

In the 3000-reset run the evidence read back after each restart shows the reset in mid-traffic in 600 of 600 software
resets in the DRAM loop, 571 of 600 watchdog resets in the DRAM loop, 528 of 600 during SD reads and 441 of 600 during
SD writes. The control, 10 idle resets with the same program, passes. Linux boots from the card afterwards.

## 10. Linux reset through the controller (8 December, 18:00 to 20:22 UTC)

`linux_reboot_20261208.md`. The kernel gets the reset controller as a syscon with a syscon-reboot node, and `reboot` in
the shell now resets the SoC. The new kernel and device tree were written to the SD card through the SoC as a second
set (`MEGASOC2.DTB`, `IMAGE2`); the first set is untouched. The loader in the flash is sdboot version 4, which uses
the second set when it is complete and falls back to the first.

| Test | Result |
|---|---|
| Old kernel, `reboot -f` (control) | no reset |
| New kernel over the UART, `reboot` | monitor banner 0.3 s later, cause 0x01 |
| New kernel from the card, reboots in a row | 25 of 25 back to Linux, 28.9 s each |
| Loader fallback with the second set missing | the old kernel comes up |

The older bench scripts restore sdboot version 3 at their end, which boots the old kernel. `host/loader_swap.sh` puts
version 4 back. **Corrected 10 December:** the scripts read `host/loader.env`, which names version 4.

## 11. Follow-up, 10 December 2026

`followup_20261210.md`.

- sdboot version 4 and sdput are proposed to MegaSoC-Tech as PR #37.
- The bench scripts take the loader to put back from `host/loader.env`, which names sdboot version 4. Control runs
  with the changed scripts gave the results of 8 December, and the board ended on version 4 and the new kernel each
  time.
- uart_tests: Jira MBT-77 and MegaSoC-Tech PR #38. The corrected test passes 3 runs of 3 on the board.
- The Linux run of 8 December was ended for the control runs at 1 d 14 h 4 min, with no reset.
- Afternoon: MegaSoC-Tech PRs #37 and #38 are merged. The `megasoc_tech` pointer moves to 259a525, the regression
  runs uart_tests with its reset part, and MBT-77 is closed (`followup_20261210.md`, section 5).
