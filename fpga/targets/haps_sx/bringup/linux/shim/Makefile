# EL3 boot shim and stage-2 UART loader for Linux on the MegaSoC HAPS-SX prototype.
#   shim_g0.bin  the shim in use: leaves the GIC-400 in Group 0 (SHIM.BIN on the SD card)
#   shim.bin     the first shim: puts every interrupt in Group 1 (kept for reference, not used)
#   ld2.bin      the fast loader that 'haps_qspi.py linux2' starts through the boot ROM monitor
# Any aarch64 GNU toolchain will do; no C library is needed.
CROSS ?= aarch64-none-linux-gnu-

all: shim_g0.bin shim.bin ld2.bin

shim_g0.elf: shim_g0.S shim.ld
	$(CROSS)gcc -nostdlib -static -Wl,-T,shim.ld -Wl,--build-id=none -o $@ shim_g0.S

shim.elf: shim.S shim.ld
	$(CROSS)gcc -nostdlib -static -Wl,-T,shim.ld -Wl,--build-id=none -o $@ shim.S

ld2.elf: ld2.S ld2.ld
	$(CROSS)gcc -nostdlib -static -Wl,-T,ld2.ld -Wl,--build-id=none -o $@ ld2.S

%.bin: %.elf
	$(CROSS)objcopy -O binary $< $@
	@md5sum $@

clean:
	rm -f *.elf *.bin

.PHONY: all clean
