# Build 68 - the upstream QSPI controller on the FPGA (MBT-69), 30 November 2026

`haps_top_build68_qspi_upstream_20261130.bit`, md5 5e5314c83b7f9fdb5c982b1e3e7470ae, 199,112,105 bytes.
**Build 68 = build 67 with the QSPI controller of the final design, sl_ahb_qspi 6d3cab5, in place of the old FPGA
copy, and the banner "build 68".** The top level, the constraints, the boot ROM monitor and the host tools are unchanged.
Capture and log names below are files on the SoC Labs build server. The scripts and sources are in this contribution.

## 1. Why
Up to build 67 the FPGA compiled a QSPI controller copy based on ahb_qspi a16f13e, with local repairs and the
clocking change of September (`patches/ahb_qspi/`). Upstream moved on: the two 1-bit write fixes, the address-phase fix (2cb3cb5), a reworked clock
crossing, a watchdog with soft reset, a two-cycle ERROR response. On 27 November the old copy turned out to return
stale flash words (`build67_notes.md`, MBT-76). Build 67 repaired that one fault. Build 68 removes the copy, so the
board runs the controller that goes into the ASIC. The only FPGA difference left is the clocking.

## 2. Sources
| File | Where it comes from |
|---|---|
| `ahb_qspi_interface.sv`, `apb_qspi_regs.v` | sl_ahb_qspi 6d3cab5, unmodified, compiled in place from `megasoc_tech/logical/sl_ahb_qspi/` |
| `qspi_controller.sv`, `qspi_controller_mux.v`, `top_ahb_qspi.v` | `rtl/qspi_fpga/`, generated from 6d3cab5 by `scripts/reclock_qspi.py` |
| `qspi_clock_div.v` | `rtl/qspi_fpga/`, the FPGA divider of September, unchanged |
| `cache_subsystem.v`, generic `cache_ram.v` | the project's copies, identical to 6d3cab5 |
| `bootrom.v` | one word changed for the banner |

The six old controller files stay on disk and are disabled in the project. The build 67 change goes with them.

## 3. The FPGA variant
Upstream clocks the controller on both edges of a flash clock that it derives with a counter and a multiplexer. On
this board that clock could not be timed: 901 register pins had no clock, and the worst hold paths of the whole design
ended in the controller (September, build B). Since then the FPGA keeps the flash clock as a registered level,
`QSPI_SCLK_i`, and uses two one-cycle enables on the system clock for its rising and falling edges.

`scripts/reclock_qspi.py <sl_ahb_qspi checkout> <FPGA divider file> <output folder>` makes the variant from upstream
by fixed text edits:

- Each block that upstream clocks on an edge of the flash clock is clocked on HCLK. It keeps its reset branch, and
  one inserted branch holds its registers unless the matching enable is set. Ten blocks in the controller, two in
  the mux.
- The controller and the mux get the enable ports, and `top_ahb_qspi.v` wires them to the divider.
- The divider is the FPGA file. Divide value 0 behaves as 1, so the fastest flash clock is half the system clock.
  Upstream passes the system clock through for 0.

The script checks every edit and stops if upstream no longer has the text it expects. Nothing in the variant is hand
edited. After an upstream change: rerun the script, then the benches of section 4.

## 4. Simulation
`scripts/run_qspi_variant_benches.sh` copies the benches and the RTL of an sl_ahb_qspi checkout into a work folder,
puts the variant over the RTL and runs upstream's own three benches and the monitor replay. One bench instantiates
the controller directly and needs the two enables wired: `scripts/tb_a1_core.v.fpga.diff`, four lines.

| Bench | Upstream 6d3cab5 | Build 68 variant | Build 67 copy | Build 66b copy |
|---|---|---|---|---|
| Standalone interface bench, 6 cases | 6 | 6 | 4 | 2 |
| Controller and flash model, 21 tests | 21 | 21 | 13 | 9 |
| Full controller with the Arm flash cache, 64 tests | 64 | 64 | 61 | 58 |

- **Build 66b copy:** wrong data in every back-to-back read test. This is the fault of MBT-76.
- **Build 67 copy:** no read-data failure. It fails on the one-cycle ERROR response and the missing watchdog, both old
  properties of the copy. With the one-cycle ERROR tolerated it passes 20 of the 21.
- **Lint, 30 November:** Cadence HAL with upstream's rule file on the two old copies and on upstream, Verilator on the
  two old copies: no errors. The variant itself was not linted.

`scripts/monitor_compat.py` replays the flash commands of the boot ROM monitor against the controller and the flash
model: identify, status, write enable, erase, program 16 bytes, write status, then a read through the memory window.
It records every transaction on the flash pins. The build 67 copy and the build 68 variant give the same transactions
and clock counts, with and without idle cycles between the commands. The bytes arrive in the flash in the order
written, which is the monitor's "raw" mapping, and read back correctly. So the monitor ROM needs no change.

The run of 1 December, made for this contribution on a freshly generated variant, is in
`scripts/qspi_variant_benches_20261201.log`.

## 5. Build
`scripts/rebuild_bitstream68.tcl`: the build 67 chain with the QSPI source swap and its guards. The build was made in
two runs. The first stopped after the synthesis at a new guard that compared clock net names per hierarchy level,
which differ for one and the same net. The synthesis was correct. The second run went on from it with the guard
corrected. The contributed script carries the corrected guard; as one piece it has not been run.

| Stage | Build 68 | Build 67 |
|---|---|---|
| Placed, WNS | +0.572 ns | +0.577 ns |
| Routed first pass, WNS | +0.551 ns | +0.591 ns |
| Routed first pass, WHS | +0.010 ns, 0 failing endpoints | +0.010 ns, 0 failing endpoints |
| Flash input path, slack | 12.675 ns | 11.862 ns |
| Flash output path, slack | 31.148 ns | 32.083 ns |
| LUTs | 310,092 | 309,751 |
| Registers | 115,834 | 115,846 |
| DRC | 20 warnings, 0 errors | 20 warnings, 0 errors |

Checked on the synthesised netlist: the upstream request guard register is there, 38 watchdog and soft-reset
registers, 431 controller registers. All 1283 QSPI register clock pins are on the system clock, none without a clock.
No latch in the design.

## 6. On the board
Programmed over JTAG, DDR4 calibration without error. The first boot after programming went to Linux from the SD
card with no host input. Bench script `host/b68_test.sh`.

| Test | Build 68 | Build 67 |
|---|---|---|
| 10 regression images from the flash | 10 PASS, 287 s | 10 PASS, 283 s |
| ddr4_fpga_tests from the flash | PASS, 0 errors | PASS, 0 errors |
| sdio_tests, the image that aborted on 26 November | PASS, 0 errors | PASS |
| sdio_tests, the image of 25 November | PASS, 0 errors | PASS |
| Multi-block SD write stress, 4-bit, 10 MHz | 0 of 101 runs failed | 0 of 101 |
| RAM mode from the DDR4, 8 images | 8 PASS, 70 s | 8 PASS, 70 s |
| SD card loader to Linux, after a reset request | 28, 28 and 29 s | 28 to 30 s |

The fault of 27 November, same images and bench scripts (`host/rate_test.sh`, `host/boot240_test.sh`):

| Flow | Build 66b | Build 67 | Build 68 |
|---|---|---|---|
| Program the flash, then boot: SD test runs that aborted | 4 of 12 | 0 of 13 | 0 of 13 |
| Boot only: boots that failed | 10 of 120 | 0 of 300 | 0 of 300 |

Every image in these tests was programmed and verified by the unchanged monitor. Linux was up 17 h 32 min on
build 68 when this was written, without a reset.

## 7. The controller's flash cache: corrected on 1 December
**The failures below were a fault of the test script, not of the flash cache.** The script sent the monitor's `i`
command between the flash start-up and the jump, and `i` takes the flash chip out of continuous read. Without it,
build 68 passes 13 of 13 images and 100 of 100 starts with the flash cache on. See `flash_cache_check_20261201.md`.
The rest of this section is kept as written on 30 November.

`host/cacheon.py` does the Winbond start-up without the jump (`n 6 0`) and lets the monitor's `g` turn the flash
cache on and jump.

| Build | Images started with the flash cache on | Result |
|---|---|---|
| 66b | 2 | 2 fail at their first instruction |
| 67 | 13 | 13 fail the same way |
| 68 | 3 | 3 fail the same way |

- The CPU takes an undefined-instruction exception at 0x400000, so the first word it fetched was not the code.
- Single word reads through the enabled cache, done by hand in the monitor, return correct data.
- Build 68 fails like the others, so the old controller copy is not the cause.
- In simulation the cache-enabled tests of the 64-test suite pass.
- The boot flow does not use this mode. The stock boot code and the monitor's flash boot both leave the cache off,
  and every result in these notes was taken with it off.

Written on 30 November: "The cause is not established and there is no ticket yet." The cause is the test, see the
top of this section.

## 8. Not run
- SoC-level simulation with the variant, netlist simulation, a CDC check and a formal proof.
- A long Linux soak on build 68. Build 67 ran 2 days 21 h before it was replaced.
- The upstream clocking of the controller has not been on a board. The variant differs from it as section 3 says.

## 9. Also seen
The library routine `CACHE_STARTUP()` waits with `while((CACHE->SR)&0x3 != 2)`. The comparison binds before the mask,
so the loop tests bit 0 only. Nothing calls the routine today.
