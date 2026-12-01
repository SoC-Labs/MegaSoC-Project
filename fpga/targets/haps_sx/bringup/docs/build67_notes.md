# Build 67 - stale flash reads from the FPGA copy of the QSPI controller (MBT-76), 27 November 2026

`haps_top_build67_qspi_hpipe_20261127.bit`, md5 26071494e79c89aa8c2606b10ee5b73b, 199,112,105 bytes.
**Build 67 = build 66b with one change in the AHB front end of the QSPI controller copy, and the banner "build 67".**
Build 66b is build 66 with the boot ROM banner corrected.
Capture and log names below are files on the SoC Labs build server. The scripts and sources are in this contribution.
Build 68 has since replaced the whole controller copy with the upstream controller (`build68_notes.md`).

## 1. The symptom
On 26 November an `sdio_tests` image aborted in "Test1: SDIO initialization" in 2 of 7 runs, with a data abort at
ELR 0x40E694. In both, the first instruction after a function return had had no effect: a register still held the
value the called function had left in it. The image ran from the physical QSPI flash with the CPU caches on.

How often, on build 66b, same image:

| Flow | Runs | Aborted | Failed otherwise |
|---|---|---|---|
| Program the flash, then boot | 12 | 4 | 0 |
| Boot only, flash not reprogrammed | 120 | 0 | 10 |

The ten other failures are SD command time-outs from the first command on. They have the same cause (section 7).

## 2. What the CPU held
A diagnostic stub was appended to the failing image and the exception vectors were pointed at it (section 9). No other
byte of the image moved. At an abort it saves all registers, runs the code again from the cache, reads the cache line
back through the data side, and only then prints.

The cache line 0x40E680 as the CPU held it, in six of six captured aborts:

| Address | In the flash | In the CPU cache | The cached word belongs to |
|---|---|---|---|
| 0x40E680 | AA1303E0 | AA1503E1 | 0x40E9F0 |
| 0x40E690 | F9400268 `LDR x8,[x19]` | AA1303E0 `MOV x0,x19` | 0x40E680 |
| 0x40E6A0 | A9414FF4 | F9400268 | 0x40E690 |
| 0x40E6B0 | A90157F6 | A9414FF4 | 0x40E6A0 |

The other twelve words of the line were correct. The first word of every 16-byte group was one group old.

| Check at the abort | Result |
|---|---|
| The two instructions at the return address, run again from the cache, 8 times | no effect on x8, 8 of 8 |
| The whole sequence run again from the cache, 2000 times | aborts 2000 of 2000 |
| The same after invalidating that one line, 2000 times | correct 2000 of 2000 |
| Cache error registers CPUMERRSR, L2MERRSR | no error recorded |

The processor did nothing wrong. It executed `MOV x0,x19` at 0x40E690 because that is what the flash returned.

## 3. The cause
The FPGA project compiled an old copy of `ahb_qspi_interface.sv`, the AHB front end of the QSPI controller
(`patches/ahb_qspi/ahb_qspi_interface.sv.diff` against ahb_qspi a16f13e). On every completed read it went to IDLE
whatever the bus showed. A read whose address phase was accepted on that same clock edge was answered in the next
cycle, because the ready signal was still set, with the 16-byte line of the previous read.

The flash cache in front of the controller passes one transfer per 32-bit word when it is off, and the monitor's
flash boot leaves it off. So every second word of a line was served from the line still held. That is harmless while
the held line is the wanted line. It stays harmless only as long as the number of back-to-back word reads since the
bus was last idle is even. One idle cycle at an odd position shifts the pattern. From then on the first word of each
16-byte group comes from the group before, until the bus pauses again.

SoC-Labs/AHB-QSPI fixed this on 14 October 2026 (2cb3cb5, "H-PIPE"). MegaSoC-Tech main pins a commit that has the fix.
Only the FPGA project's copy was affected.

**Inferred, not measured:** what puts the idle cycle at an odd position. The data points to an instruction line that
is fetched speculatively while the CPU polls a device register. Line 0x40E680 is first requested when the fetch unit
runs past a call it has not seen before, while the called function already reads the SD status register. When the same
line was fetched on demand it was correct in more than 5000 tries.

## 4. Reproduced in simulation
`scripts/tb_qspi_stale_read.sv` drives the module alone the way the flash cache drives it. Every word reads back as
its own address. `scripts/run_tb_qspi_stale_read.sh` runs it with the Vivado simulator. Output of 1 December in
`scripts/tb_qspi_stale_read_20261201.log`; wrong words per case:

| Bus pattern | FPGA copy | FPGA copy, build 67 | Upstream 6d3cab5 |
|---|---|---|---|
| A. One CPU line, 16 words, from an idle bus | 0 | 0 | 0 |
| B. Two lines back to back | 0 | 0 | 0 |
| C. Two lines, one idle cycle after word 1 | 7 | 0 | 0 |
| D. Two lines, one idle cycle after word 2 | 0 | 0 | 0 |
| E. Two lines, one idle cycle after word 3 | 7 | 0 | 0 |
| F. One word read, then a line, back to back | 4 | 0 | 0 |
| G. Two lines, one idle cycle between them | 0 | 0 | 0 |
| R. 2400 random reads with random gaps | 120 | 0 | 0 |
| 16-byte flash fetches for one CPU line | 8 | 16 | 16 |

Cases C, E and F give the board's picture word for word: the read of 40e680 returns the word of 40e9f0, and 40e690,
40e6a0 and 40e6b0 each return the first word of the group before.

## 5. Ruled out on the way
- An exception that skips an instruction. The library's handler always prints first, and interrupts are masked here.
- A status read overtaking the command write. The status read directly after the write showed "busy" in every probe.
- Cache RAM errors. No ECC or parity error was recorded.
- The bypassed clock gates in the processor. 149 register groups sit on a gated clock without their own enable, and
  that deserves its own review. It is not the cause here: the stale words are explained in value and in position.

## 6. The change of build 67
`patches/ahb_qspi/ahb_qspi_interface.sv.build67.diff`, against the FPGA copy. A read accepted on a completion edge
goes through a new START state, which takes one cycle as IDLE did. IDLE is always ready. Address phases count only
when the bus accepts them. The rest of the controller copy was untouched.

| Stage | Result |
|---|---|
| Placed | WNS +0.577 ns |
| Routed, first pass | WNS +0.591 ns, WHS +0.010 ns, 0 failing hold endpoints |
| DRC | 20 warnings, 0 errors, the same count as build 66 |

## 7. On the board
| Test | Result |
|---|---|
| 10 regression images from the flash | 10 PASS, 283 s |
| ddr4_fpga_tests from the flash | PASS, 0 errors |
| sdio_tests, the image that aborted on 26 November, and the image of 25 November | PASS, PASS |
| Multi-block SD write stress, 4-bit, 10 MHz | 0 of 101 runs failed |
| RAM mode from the DDR4, 8 images | 8 PASS, 70 s |
| SD card loader | Linux 28 to 30 s after the reset request |

The fault, same image and same bench script (`host/rate_test.sh`, `host/boot240_test.sh`):

| Flow | Build 66b | Build 67 |
|---|---|---|
| Program the flash, then boot: SD test runs that aborted | 4 of 12 | 0 of 13 |
| Boot only: boots that failed with command time-outs | 10 of 120 | 0 of 300 |

So the boot-only failures of build 66b had the same cause. They were not aborts because there the stale words landed
in other code. Linux then ran on build 67 for 2 days 21 h 37 min without a reset.

## 8. Cost
The 10-image regression takes 283 s instead of 193 s. Each word read from the flash is now a real 16-byte fetch,
where the old module served every second word from the line it still held. Linux boot time is unchanged. The
controller's own flash cache would cut the fetches by four. The first version of this note said that no image starts
with it on. That was a fault of the test script; the flash cache works (`flash_cache_check_20261201.md`).

## 9. The diagnostic stub
`firmware/abort_stub/`. It needs no rebuild of the image under test, so the code that fails does not move.

- `mk_dump_image.sh <in.bin> <in.elf> <out.bin> [brk]` builds the stub with the Arm compiler, appends it at
  0x00413000 and points the synchronous and SError vectors of the image at it. With `brk` it also places a BRK after
  the first ACMD41, to run the same diagnostics on a run that does not abort.
- `dump_stub.S` saves the registers at 0x0080C000 in the on-chip RAM, switches to a private stack, calls the C part
  and then continues in the image's own abort handler, so the test still ends with its normal abort line.
- `dump_c.c` prints the saved state, reads the faulting cache line back, runs the code again with and without a cache
  invalidate, and reads the cache error registers. It prints through the image's own `c_print()`, whose buffer holds
  160 characters and is not bounds-checked, so every line stays below 130 characters.
- `mk_ctrlC.py` is a control: an image of exactly the original size that only prints the counter at the first ACMD41.

The addresses in the scripts are those of the `sdio_tests` image of 26 November. For another image take them from its
ELF, as `mk_dump_image.sh` does.

## 10. Open
- What puts the idle cycle at an odd bus position is inferred, not measured. A logic analyser on the flash AHB port
  would show it.
- Results from flash execution on builds up to 66b were exposed to this fault. A failure seen there that never
  reproduced is a candidate.
- The processor's clock gates are all bypassed in this build. Not the cause here, not reviewed.
