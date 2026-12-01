#!/usr/bin/env python3
# cacheon.py <label> <outdir> prog <image>...   program each image, then start it with the controller's flash cache ON
# cacheon.py <label> <outdir> boot <N>          start the image that is in the flash N times, flash cache ON
# 30 Nov 2026, haps-dev. The suite's 'n D 1' boot leaves the CG092 flash cache off. Here the Winbond start-up is done
# without the jump ('n 6 0') and the monitor's 'g' does the jump: it turns the flash cache on first. The images are
# built with the library that turns the CPU caches on itself.
# CORRECTED 1 Dec 2026: the first version sent 'i' between 'n 6 0' and 'g' to log the cache state. 'i' also reads the
# chip's status and JEDEC ID through the command path, which takes a chip in QPI continuous read out of that mode, so
# every image then failed at its first instruction. That was the test, not the flash cache. The cache state is now
# read with 'r 1001000' and 'r 1001004' (APB reads of the cache registers, the chip is not touched).
import sys, os, time, re
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
label, outdir, mode = sys.argv[1:4]
os.makedirs(outdir, exist_ok=True)
fd = H.open_port(H.PORT)
class Sink:
    def __init__(self): self.b = b""
    def write(self, x): self.b += x
def start(name, log):
    txt = H.cmd(fd, "n 6 0", timeout=10.0, show=False); log.write(txt.encode())
    if "window MATCHES" not in txt: return "NO-XIP", ""
    for reg in ("r 1001000", "r 1001004"): log.write(H.cmd(fd, reg, timeout=5.0, show=False).encode())
    H.write_all(fd, b"g\n")
    out, done = H.read_test_output(fd, log, 200, name)
    res = "PASS" if "TEST PASSED" in out else "FAIL" if "TEST FAILED" in out else ("HANG" if not done else "ENDED")
    if "exception" in out: res += "+EXC"
    if "-> 00400000" not in out: res += "+NOJUMPLINE"
    return res, out
tot = {}
def one(name, path, i):
    s = Sink()
    if not H.wait_reset_then_prompt(fd, s, 60.0): r, out = "NO-PROMPT", ""
    else:
        log = Sink(); t0 = time.time(); out = ""
        try:
            if path is not None and not H.program(fd, path, 0): r = "PROG-FAIL"
            else: r, out = start(name, log)
        except Exception as e: r = "ERROR " + str(e)[:80]
        open(os.path.join(outdir, f"{label}_{i:03d}_{name}.log"), "wb").write(log.b)
    tot[r] = tot.get(r, 0) + 1
    extra = [l for l in out.replace("\r", "").split("\n") if re.match(r"Total SDIO errors|Total multi-block|DDR4 total errors|Unexpected abort", l)]
    print(f"{label} {i} {name} {r} {' | '.join(extra)[:150]}", flush=True)
if mode == "prog":
    for i, p in enumerate(sys.argv[4:], 1): one(os.path.basename(p).replace("_flash.bin", ""), p, i)
else:
    for i in range(1, int(sys.argv[4]) + 1): one("boot", None, i)
print(f"{label} SUMMARY " + " ".join(f"{k}={v}" for k, v in sorted(tot.items())), flush=True)
