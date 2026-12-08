#!/usr/bin/env python3
# wrl_run.py <outdir> <image_flash.bin> [total timeout s]   8 Dec 2026, haps-dev, HAPS-SX build 69.
# Runs warm_reset_load_tests from the flash. The program resets the SoC once per iteration; after every reset this
# script takes the monitor's key window and starts the image again with 'n 6 1' (flash start-up, CPU caches on).
# That keeps the session host-attended, so the board's periodic boot-retry reset stays off during a long run.
# No output for HANG_T seconds counts as a hang: the board is reset by the host request, the program's state block is
# dumped ('x 80C000 10') and the image is started again; the program then counts that iteration as a hang.
import sys, os, time, select, io, contextlib
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
out, img = sys.argv[1], sys.argv[2]
TOTAL = float(sys.argv[3]) if len(sys.argv) > 3 else 1800.0
HANG_T = 40.0
os.makedirs(out, exist_ok=True)
fd = H.open_port(H.PORT)
log = open(os.path.join(out, "console.log"), "wb")
ev = open(os.path.join(out, "events.log"), "w")
def say(t):
    print(t, flush=True); ev.write("%s %s\n" % (time.strftime("%H:%M:%S"), t)); ev.flush()
def prompt_after_banner(t=12.0):
    end = time.time() + t; ok = False
    while time.time() < end and not ok:
        H.write_all(fd, b"\n"); buf, ok = H.read_until(fd, b"> ", 0.3); log.write(buf)
    return ok
def board_reset():
    ok = H.wait_reset_then_prompt(fd, log, 60.0)
    if not ok: say("NO PROMPT after the board reset")
    return ok
def boot():
    H.write_all(fd, b"n 6 1\n")

if not board_reset(): sys.exit(1)
b = io.StringIO()
with contextlib.redirect_stdout(b): okp = H.program(fd, img, 0)
log.write(b.getvalue().encode())
if not (okp and "verify via XIP window: OK" in b.getvalue()):
    say("PROGRAMMING FAILED: " + b.getvalue()[-200:]); sys.exit(1)
say("programmed and verified: %s (%d bytes)" % (os.path.basename(img), os.path.getsize(img)))
H.cmd(fd, "w 80C000 0", show=False)                      # no run in progress: the program starts from scratch
boot()
t0 = t_last = time.time(); buf = b""; restarts = 0; hangs = 0; done = False; t_banner = []
while True:
    r, _, _ = select.select([fd], [], [], 0.05)
    now = time.time()
    if r:
        try: chunk = os.read(fd, 4096)
        except BlockingIOError: chunk = b""
        if chunk: log.write(chunk); buf += chunk; t_last = now
    if b"\x04" in buf: done = True; break
    if b"press any key" in buf:                           # the monitor is back after a reset
        restarts += 1; t_banner.append(now - t0); buf = b""
        if prompt_after_banner(): boot()
        else: say("restart %d: no monitor prompt after the banner" % restarts)
        t_last = time.time()
    elif now - t_last > HANG_T:
        hangs += 1
        say("HANG %d: no output for %.0f s after %d restarts, %.0f s into the run; last bytes %r" % (hangs, HANG_T, restarts, now - t0, buf[-80:]))
        if not board_reset(): break
        try: say("state block: " + " ".join(H.cmd(fd, "x 80C000 10", show=False).replace("\r", "").split()[:40]))
        except Exception as e: say("state block not read: %r" % (e,))
        buf = b""; boot(); t_last = time.time()
    if now - t0 > TOTAL:
        say("TOTAL TIMEOUT after %.0f s, %d restarts" % (now - t0, restarts)); break
log.flush()
dt = time.time() - t0
txt = open(os.path.join(out, "console.log"), "rb").read().decode(errors="replace").replace("\r", "")
lines = [l for l in txt.split("\n") if l.startswith("WRL") or l.startswith("Total warm") or "TEST PASSED" in l or "TEST FAILED" in l or l.startswith("ERROR") or l.startswith("retained") or l.startswith("sd:") or l.startswith("entry")]
import re
its = [l for l in lines if re.match(r"WRL +\d+ m\d", l)]                       # one line per iteration
bad = [l for l in its if ("state 0 retain 0 path 0 sd 0" not in l) or ("BOARD RESET" in l) or ("WRONG CAUSE" in l) or ("NO RESET" in l)]
for l in [l for l in lines if not l.startswith("WRL")][:3]: say(l)
for l in its[:5]: say(l)
say("iteration lines: %d; with an error or a hang: %d" % (len(its), len(bad)))
for l in bad[:20]: say("  " + l)
for l in [l for l in lines if l.startswith("WRL SUMMARY") or l.startswith("WRL   mode") or l.startswith("WRL   errors") or l.startswith("Total warm") or "TEST " in l]: say(l)
say("WRL-RUN %s: %d restarts seen by the host, %d hangs, %.0f s, %.2f s per restart" % ("ENDED" if done else "NOT ENDED", restarts, hangs, dt, dt / max(restarts, 1)))
