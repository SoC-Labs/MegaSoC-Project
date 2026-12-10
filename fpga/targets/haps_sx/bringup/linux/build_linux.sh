#!/bin/bash
# Build the MegaSoC HAPS-SX Linux image: Arm GNU toolchain -> BusyBox (static) -> initramfs -> kernel Image.
# Inputs are the tarballs in ../downloads (checked against their published SHA-256 before extraction).
# Outputs: ../build/out/Image, ../build/out/megasoc-haps-sx.dtb (copied), ../build/out/shim.bin (copied), build.log.
set -euo pipefail
L=${L:-/home/ad1u25/megasoc_project/linux}   # the Linux work folder on the build server; set L for another place
D=$L/downloads
B=$L/build
TC=$B/toolchain
OUT=$B/out
J=${J:-16}
mkdir -p $B $OUT
cd $B
echo "=== $(date) build_linux.sh start ==="

# ---- 1. checksums ----
TCX=arm-gnu-toolchain-14.2.rel1-x86_64-aarch64-none-linux-gnu.tar.xz
want=$(awk '{print $1}' $D/$TCX.sha256asc); got=$(sha256sum $D/$TCX | awk '{print $1}')
[ "$want" = "$got" ] || { echo "toolchain checksum mismatch"; exit 1; }
want=$(grep ' linux-6.6.161.tar.xz$' $D/sha256sums.asc | awk '{print $1}'); got=$(sha256sum $D/linux-6.6.161.tar.xz | awk '{print $1}')
[ "$want" = "$got" ] || { echo "kernel checksum mismatch"; exit 1; }
want=$(awk '{print $1}' $D/busybox-1.36.1.tar.bz2.sha256); got=$(sha256sum $D/busybox-1.36.1.tar.bz2 | awk '{print $1}')
[ "$want" = "$got" ] || { echo "busybox checksum mismatch"; exit 1; }
echo "checksums OK"

# ---- 2. extract (each into its own directory) ----
if [ ! -x $TC/bin/aarch64-none-linux-gnu-gcc ]; then
  mkdir -p $TC && tar -xJf $D/$TCX -C $TC --strip-components=1
fi
export PATH=$TC/bin:$PATH
export CROSS_COMPILE=aarch64-none-linux-gnu-
export ARCH=arm64
aarch64-none-linux-gnu-gcc --version | head -1
[ -d $B/linux-6.6.161 ] || tar -xJf $D/linux-6.6.161.tar.xz -C $B
[ -d $B/busybox-1.36.1 ] || tar -xjf $D/busybox-1.36.1.tar.bz2 -C $B

# ---- 3. BusyBox, static ----
cd $B/busybox-1.36.1
if [ ! -x busybox ]; then
  make defconfig > /dev/null
  sed -i -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
         -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' \
         -e 's/^CONFIG_FEATURE_TC_INGRESS=y/# CONFIG_FEATURE_TC_INGRESS is not set/' .config
  make -j$J > busybox_build.log 2>&1 || { tail -30 busybox_build.log; exit 1; }
fi
file busybox | cut -c1-120
cp busybox $L/rootfs/busybox
[ -f $L/rootfs/passwd ] || printf 'root::0:0:root:/root:/bin/sh\n' > $L/rootfs/passwd
[ -f $L/rootfs/group ]  || printf 'root:x:0:\n' > $L/rootfs/group

# ---- 4. kernel ----
cd $B/linux-6.6.161
make KCONFIG_ALLCONFIG=$B/megasoc_fragment.config allnoconfig > config.log 2>&1
make olddefconfig >> config.log 2>&1
echo "--- key options ---"
grep -E '^CONFIG_(SERIAL_MPS2_UART|SERIAL_MPS2_UART_CONSOLE|SERIAL_EARLYCON|ARM_GIC|ARM_ARCH_TIMER|BLK_DEV_INITRD|INITRAMFS_SOURCE|DEVTMPFS|DEVTMPFS_MOUNT|HZ_100|NET|MODULES|RANDOMIZE_BASE|COMPAT|ARM64_VA_BITS_48|TTY|PRINTK|UNMAP_KERNEL_AT_EL0|ARM_PSCI_FW|SMP)=' .config | sort
make -j$J Image > kernel_build.log 2>&1 || { tail -40 kernel_build.log; exit 1; }
ls -l arch/arm64/boot/Image
cp arch/arm64/boot/Image $OUT/Image
cp vmlinux $OUT/vmlinux
cp .config $OUT/kernel.config
cp System.map $OUT/System.map

# ---- 5. collect ----
cp $L/dts/megasoc-haps-sx.dtb $OUT/
cp $L/shim/shim.bin $OUT/shim.bin
cd $OUT && md5sum shim.bin megasoc-haps-sx.dtb Image > images.md5 && cat images.md5 && ls -l
echo "=== $(date) build_linux.sh DONE ==="
