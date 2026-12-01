#!/usr/bin/env python3
# bootloop.py <label> <count> <outdir> [stop after N exceptions]   (haps-dev, 27 Nov 2026)
# Boots the image that is already in the flash <count> times: reset request, monitor prompt, Winbond boot 'n'.
# The flash is not reprogrammed between the boots. Every run's console text is kept in <outdir>/<label>_<i>.log.
import sys, os, time
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
label, count, outdir = sys.argv[1], int(sys.argv[2]), sys.argv[3]
stop = int(sys.argv[4]) if len(sys.argv) > 4 else 0
os.makedirs(outdir, exist_ok=True)
fd = H.open_port(H.PORT)
class Sink:
    def __init__(self): self.b = b""
    def write(self, x): self.b += x
exc = npass = 0
for i in range(1, count + 1):
    s = Sink()
    if not H.wait_reset_then_prompt(fd, s, 60.0):
        print(f"{label} {i} NO-PROMPT", flush=True); continue
    log = Sink(); t0 = time.time()
    txt, d = H.winbond_boot(fd, log, 120, "sdio")
    dt = time.time() - t0
    res = "NO-BOOT" if d is None else ("PASS" if "TEST PASSED" in txt else "FAIL" if "TEST FAILED" in txt else "HANG")
    if "exception" in txt: res += "+EXC"; exc += 1
    if res == "PASS": npass += 1
    open(os.path.join(outdir, f"{label}_{i:03d}.log"), "wb").write(log.b if log.b else txt.encode(errors="replace"))
    cntl = [l for l in txt.replace("\r", "").split("\n") if l.startswith("#CNT") or l.startswith("Unexpected") or l.startswith("#DUMP")]
    print(f"{label} {i} {res} {dt:.1f}s {' | '.join(cntl)[:200]}", flush=True)
    if stop and exc >= stop: break
print(f"{label} SUMMARY boots={i} pass={npass} exceptions={exc}", flush=True)
