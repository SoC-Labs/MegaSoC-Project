#!/usr/bin/env python3
# fc1.py <outdir> <seq>...  flash cache probes through the boot ROM monitor, 1 Dec 2026, build 68.
# Each sequence starts from a board reset. Sequences:
#  A  does the 'i' command leave the chip in continuous read?   n 6 0, x, i, x
#  B  do the monitor's own reads use the cache?                 n 6 0, cache on by hand, x, hit/miss counters
#  C  plain jump with the flash cache on                        n 6 0, g
#  D  the 30 Nov probe again                                    n 6 0, x 400000 10, g
#  E  the 30 Nov test again                                     n 6 0, i, g
#  F  jump with the flash cache OFF, CPU caches as the image sets them: n 6 0, m/g cannot do it -> 'n 6 1 0'
import sys, os, time
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
fd = H.open_port(H.PORT)
class Sink:
    def __init__(self): self.b = b""
    def write(self, x): self.b += x
def run(seq):
    log = Sink(); s = Sink()
    def say(t): print(t, flush=True); log.write(("\n## " + t + "\n").encode())
    def c(line, t=10.0):
        try: txt = H.cmd(fd, line, timeout=t, show=False)
        except Exception as e: txt = "  [no prompt after '%s']\n" % line
        log.write(txt.encode()); sys.stdout.write(txt.replace("\r", "")); sys.stdout.flush(); return txt
    def jump(line, t=100.0):
        H.write_all(fd, (line + "\n").encode()); t0 = time.time()
        buf, ok = H.read_until_any(fd, [b"\x04", b"is up after", b"sync exception", b"TEST FAILED"], t)
        more, _ = H.read_until(fd, b"\x00\x00none", 3.0); buf += more
        log.write(buf); txt = buf.decode(errors="replace").replace("\r", "")
        lines = [l for l in txt.split("\n") if l.strip()]
        print("\n".join(l[:160] for l in (lines[:14] + (["  ..."] if len(lines) > 26 else []) + lines[-12:] if len(lines) > 26 else lines)))
        print("  [%s after %.1f s, %d bytes]" % ("marker seen" if ok else "NO marker", time.time() - t0, len(buf)), flush=True)
        return txt
    say("=== sequence %s, %s" % (seq, time.strftime("%H:%M:%S")))
    if not H.wait_reset_then_prompt(fd, s, 60.0): say("NO PROMPT after reset"); return
    if seq == "A":
        c("n 6 0"); c("x 400000 8"); c("i"); c("x 400000 8"); c("x 400100 8")
    elif seq == "B":
        c("n 6 0"); c("r 1001000"); c("r 1001004"); c("r 1001010")
        c("w 1001000 41"); c("r 1001000"); c("r 1001004"); c("r 100100C")
        c("x 400000 10"); c("x 400000 10"); c("x 410000 10"); c("x 400000 10")
        c("r 1001014"); c("r 1001018"); c("r 1001004"); c("w 1001000 0"); c("r 1001004")
    elif seq == "C":
        c("n 6 0"); jump("g")
    elif seq == "D":
        c("n 6 0"); c("x 400000 10"); jump("g")
    elif seq == "E":
        c("n 6 0"); c("i"); jump("g")
    elif seq == "F":
        jump("n 6 1 0")
    elif seq == "G":
        jump("n 6 1")
    open(os.path.join(out, "seq_%s_%s.log" % (seq, time.strftime("%H%M%S"))), "wb").write(log.b)
for q in sys.argv[2:]: run(q)
