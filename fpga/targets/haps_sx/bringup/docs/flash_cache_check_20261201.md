# Flash cache check (1 December 2026, build 68)

**The controller's flash cache works on the board. The failure reported on 30 November (`build68_notes.md`
section 7, `build67_notes.md` section 8) was a fault of the test script, not of the design.** No design change and no
new bitstream.

## 1. What was wrong with the 30 November test

`host/cacheon.py` sent three monitor commands: `n 6 0` (flash start-up without the jump), `i` (to log the cache
state), then `g` (flash cache on, jump). The `i` in the middle broke it.

- After `n 6 0` the chip is in QPI continuous read: it takes every transaction as address plus mode byte, with no
  command byte. The controller is set to match (No_CMD).
- `i` also reads the chip's status registers and its JEDEC ID through the command path. The JEDEC read is 10 clocks
  on four lines. By the data sheet the chip takes it as address 9FFFFF and mode byte FF. Any mode byte other than Ax ends continuous
  read. The lines float during the read part and keep the last driven value, which is why `i` prints
  `SR1=DD SR2=DD SR3=DD JEDEC=FFFFFF`.
- The controller stays in address-only mode, so from then on the chip takes the first address byte as a command.
  Every read of the flash window returns `CCCCCCCC`.
- The CPU then fetches `CCCCCCCC` at 0x400000, which is not an instruction. That is the exception of 30 November
  (`ESR_EL3=02000000 ELR_EL3=00400000`).

This is the monitor's own exit sequence (`qpi_exit_any()`), done by accident. It does not involve the flash cache:
sequence A below shows it with the cache off.

One start of 30 November gave no output at all, without the `i` (`n 6 0`, `x 400000 10`, `g`, build 66b). The flash
then held a half-programmed image, because the run before it had been stopped during programming (49,152 of 66,704
bytes written). Such an image is silent with the flash cache off as well (part T below).

The statement that single reads through the enabled cache return correct data was right.

## 2. Tests of 1 December on build 68

Flash cache mode in every test: `CCR = 1`, which is what the monitor's `g` writes and what the library routine
`CACHE_STARTUP()` writes. Power-up and invalidation are automatic, prefetch is off.

| Test | Flash cache | Result |
|---|---|---|
| A: `n 6 0`, `x`, `i`, `x` | off | window correct before `i`, `CCCCCCCC` after it |
| E: `n 6 0`, `i`, `g` (the 30 November test) | on | exception at 0x400000, as on 30 November |
| C, D: `n 6 0`, `g`, and with `x 400000 10` in between | on | SD loader runs, Linux up after 27.9 s, 3 of 3 |
| B: 64 word reads by the monitor over 8 lines, counters on | on | data correct, 8 misses, 248 hits |
| X: self-checking code run from the flash, counters on | on | checksum correct, 4 of 4 runs |
| X: the same code, switching the cache off while it runs | off | checksum correct, 2 of 2 runs |
| R: 13 images programmed and started | on | 13 of 13 pass |
| B100: hello_world started 100 times, reset each time | on | 100 of 100 pass |
| T: the half-programmed image of 30 November | off and on | no output in either case |
| corrected `host/cacheon.py`, the 3 images of the 30 November build 68 run | on | 3 of 3 pass |

Details:

- **B.** A 32-bit read of the CPU arrives at the cache as four transfers of one 16-byte line, so 64 reads make 256
  lookups. 8 lines were read, 8 line fills were counted. Reading a line again, also after other lines with the same
  index, was served from the cache RAM.
- **X.** `host/mk_fctest.py` writes 14 KB of straight-line code in which every instruction pair changes a 64-bit
  checksum with a different constant. 12 KB of it run 3 times, which is more than the 8 KB the cache holds, so lines
  are replaced. 2 KB run 50 times from the cache RAM. One wrong, missing or repeated 16-byte line changes the result.
  The monitor calls it at 0x500000 and reads the checksum and the cache registers after it returns.
- **R.** The 10 regression images, the DDR4 test (0 errors), the SD test (0 errors) and the SD write stress (0 of
  101 runs failed). Same images as on 30 November.

| X, per run | Time | Hits | Misses | Status after the return |
|---|---|---|---|---|
| flash cache on | 0.05 s | about 33,340 | about 1,930 | `SR=12` enabled, `IRQSTAT=0` |
| flash cache off | 0.36 s | 6 | 1 | `SR=0` |

| hello_world built without CPU caches, jump to end marker | Time |
|---|---|
| CPU caches off, flash cache off | 0.30 s |
| CPU caches off, flash cache on | 0.02 s |
| CPU caches on, flash cache off | 0.03 s |

## 3. What this means

- The flash cache can be used on this board in the library's mode.
- It matters when the CPU caches are off: code run in place from the flash is then about 15 times faster for
  hello_world and 7 times for the test code. With the CPU caches on there is no measurable gain: Linux is up after
  27.9 s with the flash cache on and after 28 to 29 s without it.
- `build50_notes.md` of 19 October already had a pass: `go 400000 (flash cache ON)`, hello_world passed.
- The boot flow is unchanged. The stock boot code and the monitor's `n D 1` leave the flash cache off.

## 4. Not tested

- Prefetch (`CCR` bit 5). The library says not to use it.
- Manual power and manual invalidation (`CCR` bits 3 and 4), and the cache interrupt.
- Builds 66b and 67 with the corrected test. Both are superseded.
- A long run with the flash cache on. Linux does not execute from the flash, so a soak would not exercise it.
- `CACHE_STARTUP()` itself. The monitor's `g` writes the same two values. Its wait loop still has the precedence
  slip and tests bit 0 only. That ends the loop correctly in this mode, because "enabling" reads 1 and "enabled"
  reads 2.

## 5. The trap in the monitor

`i` must not be used between the flash start-up and a jump or a window read. The same must be assumed for `c` with a
transaction of 8 clocks or more; that was not tried. The monitor source is `software/src/bootloader_monitor/bootloader.c` in MegaSoC-Tech. A fix would
skip the chip reads in `info()` while the controller is in No_CMD mode. Not changed: the monitor is in the boot ROM,
so a fix needs a new bitstream.

## 6. Files

| Path | Content |
|---|---|
| `host/fc1.py` | monitor sequences A to E |
| `host/fc2.py` | parts T, X, R, B, V |
| `host/mk_fctest.py` | writes the self-checking code image, expected checksum 4271D03BF75FC851 |
| `host/cacheon.py` | the 30 November script without the `i` |

Like the other bench scripts in `host/`, these use the folder layout of the bench PC.
