#!/usr/bin/env python3
# mk_fctest.py <out.bin>: a self-checking code image for the flash cache, 1 Dec 2026.
# Two copies of the same routine, at +0x0000 (flash cache left on, statistics on) and at +0x8000 (the routine switches
# the flash cache off first). Each is called by the monitor as a function ('g <addr>') and returns to the prompt.
#   prologue   CCR (0x01001000) = 0x41 or 0x40, hit and miss counters cleared
#   part 1     12 KB of straight-line code, run 3 times: more than the 8 KB cache holds, so lines are replaced
#   part 2     2 KB of straight-line code, run 50 times: fits, so it is served from the cache RAM after the first pass
#   epilogue   the 64-bit checksum goes to 0x80001000, return
# Every instruction pair is  add x0,x0,#k ; ror x0,x0,#r  with a different k, so one wrong, missing or repeated
# 16-byte line changes the checksum. Prints the expected checksum.
import sys, struct
M = (1 << 64) - 1
def ror(v, r): return ((v >> r) | (v << (64 - r))) & M
def movz(rd, imm, w=False): return (0x52800000 if w else 0xD2800000) | (imm << 5) | rd
def movk16(rd, imm): return 0xF2A00000 | (imm << 5) | rd
def add_i(imm): return 0x91000000 | (imm << 10)
def ror_i(r): return 0x93C00000 | (r << 10)
SUBS = 0xF1000421
def bne(off): return 0x54000001 | (((off >> 2) & 0x7FFFF) << 5)
def routine(ccr):
    w = [movz(2, 0x1000), movk16(2, 0x0100), movz(3, ccr, True), 0xB9000043, 0xB900145F, 0xB900185F, movz(0, 0)]
    x0 = 0
    def block(npairs, passes, rot, seed):
        nonlocal x0
        w.append(movz(1, passes)); top = len(w); ks = []
        for i in range(npairs):
            k = ((i * 2654435761 + seed) >> 7) & 0xFFF; ks.append(k)
            w.append(add_i(k)); w.append(ror_i(rot))
        w.append(SUBS); w.append(bne((top - len(w)) * 4))
        for _ in range(passes):
            for k in ks: x0 = ror((x0 + k) & M, rot)
    block(1536, 3, 1, 12345)     # 12 KB
    block(256, 50, 3, 999)       # 2 KB
    w += [movz(2, 0x1000), movk16(2, 0x8000), 0xF9000040, 0xD65F03C0]
    return w, x0
a, ea = routine(0x41); b, eb = routine(0x40)
assert ea == eb and len(a) * 4 <= 0x8000
img = struct.pack("<%dI" % len(a), *a); img += b"\xff" * (0x8000 - len(img)); img += struct.pack("<%dI" % len(b), *b)
img += b"\xff" * ((-len(img)) % 16)
open(sys.argv[1], "wb").write(img)
print("words per routine %d, image %d bytes, expected checksum %016X" % (len(a), len(img), ea))
