#!/bin/bash
# mk_dump_image.sh <in image.bin> <in image.elf> <out image.bin> [brk]
# Appends the diagnostic stub at 0x00413000 and points the synchronous and the SError vector of the image at it.
# With "brk" the instruction after the first call of sdio_send_op_cond() in sdio_init() is replaced by BRK #1, so that
# the diagnostics run right after the first ACMD41 of a normal run. No other byte of the image changes.
set -eu
in=$1; elf=$2; out=$3; mode=${4:-}
here=$(cd "$(dirname "$0")" && pwd); cd "$here"
command -v armclang > /dev/null || { echo "armclang not on PATH"; exit 1; }
sym() { fromelf --text -s "$elf" | awk -v n="$1" '$2==n {print $3; exit}'; }
ORIG=$(sym sync_abort_handler); CPR=$(sym c_print); VEC=$(sym monitor_vectors); SOC=$(sym sdio_send_op_cond)
SITE=$(printf '0x%08x' $(( SOC + 0x34 )))        # the cache line that holds the second call and the return address
BRKA=$(fromelf --text -c "$elf" | awk '/BL +sdio_send_op_cond/ {sub(":","",$1); print $1; exit}'); BRKA=$(printf '0x%08x' $(( BRKA + 4 )))
echo "sync_abort_handler=$ORIG c_print=$CPR monitor_vectors=$VEC sdio_send_op_cond=$SOC site=$SITE brk address=$BRKA"
F="--target=aarch64-arm-none-eabi -mcpu=cortex-a53 -mgeneral-regs-only"
armclang $F -DORIG_HANDLER=$ORIG -c dump_stub.S -o dump_stub.o
armclang $F -O1 -ffreestanding -fno-builtin -ffunction-sections -fno-pic -DC_PRINT_ADDR=${CPR}UL -DSITE=${SITE}UL -DSOC=${SOC}UL -c dump_c.c -o dump_c.o
armlink --scatter stub.scat --entry dump_entry --no_scanlib --map --symbols --list stub.map dump_stub.o dump_c.o -o stub.elf
fromelf --bin --output stub.bin stub.elf
fromelf --text -c -s stub.elf > stub.dis
python3 - "$in" "$out" "$VEC" "$ORIG" "$BRKA" "$mode" <<'PY'
import sys, struct
inp, out, vec, orig, brka, mode = sys.argv[1:7]
vec, orig, brka = int(vec, 16), int(orig, 16), int(brka, 16)
BASE, STUB = 0x00400000, 0x00413000
img = bytearray(open(inp, 'rb').read()); stub = open('stub.bin', 'rb').read()
assert len(img) <= STUB - BASE, "image reaches the stub address"
n = 0
for slot in (0x200, 0x380):                      # current EL with SPx: synchronous, SError. Both went to the same handler.
    voff = vec + slot - BASE
    old = struct.unpack_from('<I', img, voff)[0]
    want = 0x14000000 | (((orig - (vec + slot)) >> 2) & 0x3FFFFFF)
    assert old == want, "vector word %08x, expected %08x" % (old, want)
    struct.pack_into('<I', img, voff, 0x14000000 | (((STUB - (vec + slot)) >> 2) & 0x3FFFFFF)); n += 1
if mode == 'brk':
    o = brka - BASE
    print("brk replaces %08x at %08x" % (struct.unpack_from('<I', img, o)[0], brka))
    struct.pack_into('<I', img, o, 0xd4200020); n += 1                     # BRK #1
img += b'\xff' * (STUB - BASE - len(img)) + stub
open(out, 'wb').write(img)
print("%s: %d bytes, %d words patched, stub %d bytes at %08x" % (out, len(img), n, len(stub), STUB))
PY
