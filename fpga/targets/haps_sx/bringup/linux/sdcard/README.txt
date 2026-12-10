MegaSoC HAPS-SX: boot Linux from the SD card (12 November 2026)

Copy these three files to the ROOT of the card's FAT32 partition (the SanDisk card in PMOD4 already has one,
partition 1 at LBA 8192), keeping the exact upper-case 8.3 names:

  SHIM.BIN      = linux/shim/shim_g0.bin          (EL3 shim, GIC Group 0 variant)   -> loaded at 0x8000_0000
  MEGASOC.DTB   = linux/dts/megasoc-haps-sx.dtb   (device tree)                     -> loaded at 0x8080_0000
  IMAGE         = linux/build/out/Image           (6.6.161 kernel + initramfs)      -> loaded at 0x8100_0000

Checksums: MD5SUMS.TXT.  The on-board flash must hold sdboot (software/src/sdboot, image
bitstreams/build63_sdio_repo_rtl_20261112/flash_images/sdboot_v1_flash.bin).  On every reset sdboot mounts the card,
copies the three files to DDR4 (~15 s), checks the DTB and Image magics and jumps to the shim; the kernel console is
UART0 as before.  Attach the bench console with keep-alive first (the FPGA top resets the SoC after ~215 s of UART
silence):  python3 build56/haps_qspi.py linuxterm

8 December 2026: second kernel set (FPGA build 69, Linux reboot through the SoC's reset controller)

  MEGASOC2.DTB  = linux/dts/megasoc-haps-sx.dtb   (adds the reset controller as a syscon and a syscon-reboot node)
  IMAGE2        = linux/build/out/Image           (same kernel 6.6.161 with POWER_RESET_SYSCON, MFD_SYSCON, DEVMEM;
                                                   'reboot' in the shell is the direct system call)

These two files were written to the card through the SoC by the sdput tool, not with a card reader; the three files
above were left as they were.  The card also holds WRTEST.BIN (64 KB), the tool's trial file.  The loader sdboot v4
(flash) uses MEGASOC2.DTB and IMAGE2 when both exist and carry the right magics, else MEGASOC.DTB and IMAGE; SHIM.BIN
serves both.  sdboot v3 knows only the first set.  The copies of MD5SUMS.TXT and README.TXT on the card itself are
those of 12 November.  Checksums of all five files: MD5SUMS.TXT in this folder.
