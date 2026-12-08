# Warm reset under load on build 69 (8 December 2026)

**Result: 2800 warm resets in the middle of DRAM traffic or of an SD transfer, and 700 with the SoC idle. Every one
came back by itself. No error in any check, no hang. No design change, no new bitstream.**
Capture names below are files on the SoC Labs build server. The program and the scripts are in this contribution.

Why: the reset tests of build 69 reset an idle SoC (`build69_notes.md`, section 7). A reset that arrives while a
bus transfer is under way was listed there as not tested. On this board that is the case the FPGA build handles in
its own way: the DDR4 bridge resets together with the NIC-400.

## 1. The test

`firmware/reset_tests/warm_reset_load_tests.c`, a flash image (CPU caches on). One iteration is one reset. After the reset the
boot ROM monitor runs; `host/wrl_run.py` takes its key window and starts the image again with `n 6 1`. The state of the
run is kept in the on-chip SRAM at 0x0080_C000, with a copy in the DRAM.

| Mode | What runs when the reset comes | How the reset is asked for |
|---|---|---|
| 0 IDLE_SW | nothing | write to RESET_REQ. The control: known to work |
| 1 DRAM_SW | a read and write loop over 4 MB of DRAM, a new cache line every access | write to RESET_REQ at a random point of the loop; the loop goes on after the write |
| 2 DRAM_WD | the same loop | watchdog, 2 to 52 ms after it is armed |
| 3 SDRD_WD | back-to-back 32-block DMA reads from the card into the DRAM | watchdog, 2 to 102 ms |
| 4 SDWR_WD | back-to-back 32-block DMA writes to the scratch sectors of the card | watchdog, 2 to 102 ms |

After every restart, before anything is written:

- the cause register holds exactly the cause that was asked for;
- the state block in the SRAM has a good checksum and equals its copy in the DRAM;
- 1 MB of pattern in the DRAM, written once at the first start, reads back unchanged;
- 4 MB of the DRAM are written with a new pattern and read back;
- the card initialises and 16 reference sectors give the checksum of the first start; after an SD mode 8 blocks are
  written to the scratch sectors and read back.

A start with the power-on cause while an iteration was armed would mean that the host had to reset the board. The
program counts that as a hang. It did not happen.

The SD modes use four data lines. Only the scratch sectors 0x1040 to 0x105F are written, in the gap before the
partition.

## 2. Control

- `wrl_control_flash.bin` and `wrl2_control_flash.bin`: mode 0 only, 10 resets each. Both pass. Idle software resets
  were already known to work (20 of 20 in the build 69 tests), so this run checks the program and the host script.
- At every first start the program flips one bit of the retained pattern and requires its own check to count exactly
  one bad word.

## 3. Runs

| Run | Resets | Came back by themselves | Hangs | Errors | Time |
|---|---|---|---|---|---|
| Version 1, `wrl_full_flash.bin` | 250, 50 per mode | 250 | 0 | 0 | 179 s |
| Version 2, `wrl2_full250_flash.bin` | 250, 50 per mode | 250 | 0 | 0 | 166 s |
| Version 2, `wrl2_full3000_flash.bin` | 3000, 600 per mode | 3000 | 0 | 0 | 1989 s |

Errors = wrong cause + state block + retained words + path words + SD + no reset within 5 s. All six counters are 0
in every run. One restart takes 0.66 s, of which the DRAM checks take 0.39 to 0.45 s and the SD checks 0.06 to 0.08 s.

Version 2 differs from version 1 only in what it reports: where the reset landed, and the time of the checks.

## 4. Did the resets land in the middle of traffic?

Version 2 reads the evidence back before the checks overwrite it. Numbers of the 3000-reset run; the 250-reset run
agrees.

| Mode | Evidence | Result |
|---|---|---|
| 1 DRAM_SW | lines of the traffic area that the loop had changed in the DRAM, against the loop position of the write | 600 of 600 mid-loop. The DRAM holds the loop position minus 4067 to 4480 lines: one cache-full was still on its way |
| 2 DRAM_WD | lines changed in the DRAM | 571 of 600 with 1 to 19,022 lines. In 29 the reset came before the first line was written back: the loop was still filling the cache |
| 3 SDRD_WD | blocks of the last read that the DMA had put into the DRAM | 528 of 600 between 1 and 31. None in 63, all 32 in 9 |
| 4 SDWR_WD | blocks on the card that carry the sequence number of the last write | 441 of 600 between 1 and 31: the write was cut. All 32 in 159 |

Measured at the first start: a 32-block read takes 3 ms, a 32-block write 4 to 8 ms, the card initialisation 35 ms.

## 5. What it shows

- A warm reset during DRAM traffic leaves nothing stuck in the DDR4 path. The first reads after the reset return the
  right data, and the DRAM keeps what it held. That is the FPGA's own choice of build 69, the bridge on the warm reset.
- A warm reset during an SD transfer leaves the controller and the card usable. A write that was cut leaves each block
  either old or new. The file system on the card was not touched: Linux boots from it after 700 resets during writes to the card.
- The cause register was right 3500 times out of 3500.

## 6. Not tested

- A reset by the debug request input. It is tied off, as upstream.
- A reset while the monitor programs the flash.
- SD transfers on one data line, and a reset during the card's initialisation.
- A reset asked for by Linux. The kernel has no entry for the controller. Done later the same day:
  `linux_reboot_20261208.md`.
- The upstream quiesce of the DRAM. The board has no LPDDR4.

## 7. Building and running

- The program is built in the MegaSoC-Tech software flow like `sd_mbw_tests` (`firmware/sd_tests/`), with the default
  scatter file and these defines: `-DPYNQ_SDIO_ENABLE_4BIT=1 -DPYNQ_SDIO_TARGET_CLK=SDIOCK_50MHZ -DSDIO_DEBUG=0
  -DSDIO_POST_WRITE_STATUS_CHECK=1 -DSDIO_BUSY_TIMEOUT_CYCLES=50000000u`, plus `-DWRL_MODES=<bit mask of modes>` and
  `-DWRL_ITERS=<resets>`. The control is `-DWRL_MODES=0x01 -DWRL_ITERS=10`. Built here from MegaSoC-Tech 65d8aba with the
  FPGA console setting.
- `host/wrl_run.py <folder> <image> <timeout>` programs the image, starts it, answers the monitor after every reset and
  prints the result. `host/wrl_all.sh <tag> <image> <timeout>` wraps it for the bench PC: it stops the console daemon
  first and afterwards puts the SD loader back and boots Linux.
- The program uses the DRAM at 0x8010_0000 to 0x8A40_0000, the SRAM at 0x0080_C000 and the scratch sectors 0x1040 to
  0x105F of the card. It expects the 20 MHz counter of the HAPS-SX build.

Records: Jira MGSOC-18 and this contribution. The board runs build 69 with Linux up after the test.
