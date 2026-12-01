#!/usr/bin/env python3
# mk_ctrlC.py <in image> <out image>: same size as the input. BRK after the first ACMD41 call; the synchronous vector
# goes to a 4-instruction stub in the padding of an unused vector slot, which prints the counter and then continues in
# the image's own handler. Purpose: the counter value at the first ACMD41 of an image of exactly the original size.
import sys, struct
BASE, VEC, ORIG, CPRINT, BRKA = 0x400000, 0x400800, 0x40102c, 0x40af6c, 0x40d274
img = bytearray(open(sys.argv[1], 'rb').read())
rd = lambda a: struct.unpack_from('<I', img, a - BASE)[0]
def wr(a, v): struct.pack_into('<I', img, a - BASE, v)
b  = lambda pc, t: 0x14000000 | (((t - pc) >> 2) & 0x3FFFFFF)
bl = lambda pc, t: 0x94000000 | (((t - pc) >> 2) & 0x3FFFFFF)
def adr(pc, t, rd_):
    off = t - pc; return 0x10000000 | ((off & 3) << 29) | (((off >> 2) & 0x7FFFF) << 5) | rd_
S = VEC + 0x404                      # padding of the "lower EL, AArch64, synchronous" slot (its first word is B .)
F = VEC + 0x484                      # padding of the next slot: the format string
assert rd(VEC + 0x200) == b(VEC + 0x200, ORIG) and rd(BRKA) == 0x12112008
for a in list(range(S, S + 16, 4)) + list(range(F, F + 12, 4)): assert rd(a) == 0xd503201f, hex(a)
wr(S, 0xd53be021)                    # mrs x1, cntpct_el0
wr(S + 4, adr(S + 4, F, 0))          # adr x0, fmt
wr(S + 8, bl(S + 8, CPRINT))         # bl c_print
wr(S + 12, b(S + 12, ORIG))          # b sync_abort_handler
fmt = b"#CNT %lX\n\0\0\0"; assert len(fmt) == 12
img[F - BASE:F - BASE + 12] = fmt
wr(VEC + 0x200, b(VEC + 0x200, S)); wr(BRKA, 0xd4200020)
open(sys.argv[2], 'wb').write(img); print(sys.argv[2], len(img), "bytes")
