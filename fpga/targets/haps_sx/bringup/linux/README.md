# Linux on the MegaSoC HAPS-SX prototype: sources and tools

**Result: Linux 6.6.161 boots from the SD card to a BusyBox shell with no host, 27.5 s after the boot ROM banner, and
`reboot` resets the SoC through its reset controller.** This folder holds what is needed to build and boot it. It
holds no Arm-licensed source and no binaries. Jira MGSOC-39.

The history is in `../docs/`: `build64_notes.md` (boot without a host), `build65_notes.md` (CPU caches on, 27.5 s),
`sdboot_v2_profile_20261123.md` (where the boot time went) and `linux_reboot_20261208.md` (`reboot`).

## Files

| File | What |
|---|---|
| `shim/shim_g0.S`, `shim.ld`, `Makefile` | The EL3 boot shim in use. `shim_g0.bin` is `SHIM.BIN` on the SD card |
| `shim/shim.S` | The first shim, which put every interrupt in Group 1. Not used; kept because the notes refer to it |
| `shim/ld2.S`, `ld2.ld` | A 1 KB loader for the UART path: the boot ROM monitor loads it, and it then takes the images at 1 Mbaud |
| `megasoc-haps-sx.dts` | The device tree |
| `megasoc_fragment.config` | The kernel configuration fragment, applied on `allnoconfig` |
| `kernel.config` | The full configuration of the kernel that runs, as the build wrote it |
| `init`, `rootfs/initramfs_list.txt`, `rootfs/passwd`, `rootfs/group` | The initramfs: the `init` script, and the list that the kernel build packs |
| `build_linux.sh` | The build: checksums, toolchain, static BusyBox, initramfs, kernel `Image` |
| `downloads.sha256` | The three source archives with their addresses and SHA-256 |
| `sdcard/README.txt`, `sdcard/MD5SUMS.TXT` | What is on the SD card, with checksums |
| `linux_changes_20261208.diff` | The changes of 8 December to the device tree, the fragment and `init` |

Host tools are in `../host/`: `haps_qspi.py` (verbs `linux`, `linux2`, `linuxterm`), `sdconsole.py`, `sdsay.py`,
`linux_say.sh`, and for the reboot work `lr_run.py`, `lr_all.sh`, `sdput_run.py`, `sdput_all.sh`, `loader_swap.sh`.
The SD loader and the card writer are in MegaSoC-Tech: `software/src/sdboot/` and `software/src/sdput/`.

## Boot flow

```
reset
  boot ROM monitor      waits about 3 s for a key, then starts the flash image with the CPU caches on
  sdboot (flash)        mounts the FAT32 partition of the SD card and copies three files into the DRAM
  shim_g0 (EL3)         prepares the CPU for the kernel and returns to EL2
  Linux 6.6.161 (EL2)   console on UART0, initramfs inside the Image, BusyBox shell
```

| File on the card | Loaded at | Content |
|---|---|---|
| `SHIM.BIN` | 0x8000_0000 | `shim/shim_g0.bin` |
| `MEGASOC2.DTB`, else `MEGASOC.DTB` | 0x8080_0000 | the device tree |
| `IMAGE2`, else `IMAGE` | 0x8100_0000 | the kernel with its initramfs |

`sdboot` version 4 takes the second pair when both files exist and carry the right magic words, and the first pair
otherwise. The second pair is the kernel in which `reboot` works.

Without a card the same three files go over the console UART:

```
python3 haps_qspi.py linux  shim_g0.bin megasoc-haps-sx.dtb Image            # about 10 KB/s, 11 minutes
python3 haps_qspi.py linux2 ld2.bin shim_g0.bin megasoc-haps-sx.dtb Image    # 80 to 100 KB/s
```

## What the shim does

The kernel expects EL3 firmware to have done a short list of things. The shim does them and nothing else. It uses no
stack and touches only UART0 and the GIC.

1. Checks the arm64 `Image` magic and the device tree magic. It stops with a message if either is wrong.
2. Turns the EL3 MMU and both caches off, and invalidates the TLB and the caches.
3. Sets CPUECTLR.SMPEN, which the Cortex-A53 needs before a cache is enabled.
4. Sets CNTFRQ_EL0 to 20 MHz, the clock of the system counter on the FPGA.
5. Leaves every GIC-400 interrupt in Group 0, with the distributor and the CPU interface off.
6. Sets SCR_EL3 (NS, RW, HCE) and returns to the kernel at EL2 with the device tree address in x0.

**Why Group 0.** megaSoC has no TrustZone partitioning (MBT-68): the NIC-400 presents every access as Secure, so the
GIC-400 always shows its Secure view. Linux's GICv2 driver works on that view unchanged when the interrupts stay in
Group 0 and FIQEn stays clear. Firmware that hands a Non-secure kernel Group 1 interrupts, as `shim.S` did, gets no
interrupts on this SoC.

**For another clock:** change `CNTFRQ_HZ` in the shim and the `clock-frequency` values in the device tree.

## The kernel

- Linux 6.6.161, no source change. `megasoc_fragment.config` on `allnoconfig`: one CPU, GICv2, the architected timer,
  the CMSDK UART driver as console, an initramfs built into the `Image`, the syscon reboot driver. No network, no
  modules, no block device.
- Console: UART0, the CMSDK UART at 0x4000_5000, as `ttyMPS0` at 115200. Mainline has the driver as `arm,mps2-uart`.
  It is enabled through `CONFIG_COMPILE_TEST`, with no Kconfig patch.
- Memory: 2 GB at 0x8000_0000. GIC-400 at 0x0110_1000 and 0x0110_2000. Timer interrupts as PPIs, 20 MHz.
- Reset: `megasoc_reset_ctrl` at 0x4000_B000 as a syscon with a `syscon-reboot` node.
- The kernel does not know the SD card. Only the loader reads it.

## Build

`build_linux.sh` is the script as it ran on the build server. `L` is the work folder; its default is the server path.
The script expects the archives of `downloads.sha256` in `$L/downloads`, the fragment in `$L/build`, the files of
`rootfs/` and `init` in `$L/rootfs`, and the device tree binary and the shim in `$L/dts` and `$L/shim`.
`rootfs/initramfs_list.txt` names its files by the server path as well.

| Part | Version |
|---|---|
| Toolchain | Arm GNU Toolchain 14.2.rel1, aarch64-none-linux-gnu |
| Kernel | 6.6.161 |
| BusyBox | 1.36.1, static |
| Device tree compiler | `dtc` of Vivado 2024.1 |

The shim and the loader: `make -C shim`. The three binaries come out byte for byte as the ones in use:

| Binary | md5 |
|---|---|
| `shim_g0.bin`, 856 bytes | 39c250fa2a9b24092b0052e18690e802 |
| `ld2.bin` | 7ceb373f71e1358e0a7555e3c4165ab3 |
| `shim.bin`, not used | 200156462cddfec0abe2d7bbefc2d1b7 |

## Console tools

The FPGA top resets the SoC when the UART has been silent for too long, and the boot ROM monitor stops for a key. A
host that wants Linux to stay up must send a byte now and then, and must be silent around a reset.

- `sdconsole.py` runs without a terminal. It logs everything the board sends, sends a keep-alive byte when the host
  has been silent, forwards the lines appended to a file, and asks for a board reset when a `reset` file appears.
- `linux_say.sh "<command>"` types a command into the running Linux through that file and prints the answer.
- `sdsay.py` sends one line when no daemon is attached.
- `haps_qspi.py linuxterm` attaches an interactive terminal with the same keep-alive.

## Measured

| What | Value |
|---|---|
| Boot ROM banner to the Linux banner, from the SD card | 27.5 s |
| `reboot` to the Linux banner | 28.9 s, 25 of 25 |
| Longest run without a reset, FPGA build 68 | 6 days 19 h 40 min |

## Not done

- `poweroff` only halts. There is no PSCI.
- The watchdog is not a Linux device, so a hung kernel is not reset.
- No MMC driver, no U-Boot (MGSOC-40), no board support package (MGSOC-41).
- One CPU only: the SoC has one.
