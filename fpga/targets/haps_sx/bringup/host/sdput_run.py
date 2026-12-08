#!/usr/bin/env python3
# sdput_run.py <outdir> check|write     8 Dec 2026, haps-dev, HAPS-SX build 69.
# Puts a new kernel set on the SD card through the SoC (firmware sdput). Files in ~/linux_reboot:
#   sdput_v1_flash.bin, ld2.bin, megasoc-haps-sx.dtb -> MEGASOC2.DTB, Image -> IMAGE2, old/{SHIM.BIN,MEGASOC.DTB,IMAGE}
# check = dry run: sdput verifies the payload, the card and the files already on it, and writes no file.
# Steps: program sdput into the flash; load the payload and a descriptor into the DDR4 with ld2 at 1 Mbaud; board
# reset (the DDR4 keeps its contents); start sdput with 'n 6 1'; while it runs send one byte every 20 s, because the
# board's reset policy restarts the SoC after 215 s without a byte from the host.
import sys, os, time, select, struct, zlib, termios, io, contextlib
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
out, mode = sys.argv[1], sys.argv[2]
assert mode in ("check", "write")
os.makedirs(out, exist_ok=True)
D = os.path.expanduser("~/linux_reboot")
fd = H.open_port(H.PORT)
log = open(os.path.join(out, "console.log"), "wb")
def say(t): print(t, flush=True)
DESC, A_DTB, A_IMG = 0x84000000, 0x84010000, 0x85000000
new = [(b"MEGASOC2.DTB", A_DTB, open(D + "/megasoc-haps-sx.dtb", "rb").read()), (b"IMAGE2", A_IMG, open(D + "/Image", "rb").read())]
old = [(n.encode(), open(D + "/old/" + n, "rb").read()) for n in ("SHIM.BIN", "MEGASOC.DTB", "IMAGE")]
d = struct.pack("<IIII", 0x54555053, len(new), len(old), 1 if mode == "check" else 0)
for n, a, b in new: d += struct.pack("<16sIIII", n, a, len(b), zlib.crc32(b) & 0xFFFFFFFF, 0)
d += b"\0" * (32 * (4 - len(new)))
for n, b in old: d += struct.pack("<16sIIII", n, len(b), zlib.crc32(b) & 0xFFFFFFFF, 0, 0)
d += b"\0" * (32 * (4 - len(old)))
d += struct.pack("<I", zlib.crc32(d) & 0xFFFFFFFF)
assert len(d) == 276
for n, a, b in new: say("new  %-12s %8d bytes crc %08x -> DDR4 %08x" % (n.decode(), len(b), zlib.crc32(b) & 0xFFFFFFFF, a))
for n, b in old: say("old  %-12s %8d bytes crc %08x" % (n.decode(), len(b), zlib.crc32(b) & 0xFFFFFFFF))

def prompt():
    ok = H.wait_reset_then_prompt(fd, log, 60.0)
    if not ok: say("NO PROMPT after the board reset")
    return ok
if not prompt(): sys.exit(1)
b = io.StringIO()
with contextlib.redirect_stdout(b): okp = H.program(fd, D + "/sdput_v1_flash.bin", 0)
log.write(b.getvalue().encode())
if not (okp and "verify via XIP window: OK" in b.getvalue()): say("PROGRAMMING sdput FAILED"); sys.exit(1)
say("sdput programmed into the flash and verified")
if not prompt(): sys.exit(1)
t0 = time.time()
if not H.load_progress(fd, D + "/ld2.bin", H.LD2_ADDR, "ld2"): say("ld2 did not verify"); sys.exit(1)
H.write_all(fd, ("g %x\n" % H.LD2_ADDR).encode())
buf, ok = H.read_until(fd, b"ld2 ready", 10.0); log.write(buf)
H.write_all(fd, round(H.PCLK_HZ / 1000000).to_bytes(4, "little"))
buf, ok2 = H.read_until(fd, b"ok", 5.0); log.write(buf)
if not (ok and ok2): say("ld2 did not start"); sys.exit(1)
time.sleep(0.05); H.set_baud(fd, 1000000); termios.tcflush(fd, termios.TCIFLUSH)
good = H.ld2_send(fd, DESC, d, "descriptor")
for n, a, bts in new:
    good = good and H.ld2_send(fd, a, bts, n.decode())
H.set_baud(fd, 115200)
if not good: say("a payload block failed in ld2; nothing was started"); sys.exit(1)
say("payload in the DDR4 after %.0f s" % (time.time() - t0))
if not prompt(): sys.exit(1)
H.write_all(fd, b"n 6 1\n")
t0 = t_ka = time.time(); buf = b""; done = False
while time.time() - t0 < 1200.0:
    r, _, _ = select.select([fd], [], [], 0.1)
    if r:
        try: chunk = os.read(fd, 4096)
        except BlockingIOError: chunk = b""
        if chunk: log.write(chunk); buf += chunk
    if b"\x04" in buf: done = True; break
    if time.time() - t_ka > 20.0: H.write_all(fd, b"\x07"); t_ka = time.time()      # keep the board's reset policy quiet
log.flush()
txt = buf.decode(errors="replace").replace("\r", "")
for l in txt.split("\n"):
    if l.startswith("SDPUT") or "TEST " in l or l.startswith("sdput"): say(l)
res = "PASS" if (done and "TEST PASSED" in txt) else "FAIL"
say("SDPUT-RUN %s (%s): %s after %.0f s" % (mode, "ended" if done else "NOT ENDED", res, time.time() - t0))
open(os.path.join(out, "result.txt"), "w").write(res + "\n")
