#!/usr/bin/env python3
# rc_test.py <outdir> <part>...   reset controller tests through the boot ROM monitor, 8 Dec 2026, HAPS-SX build 69.
# The reset controller of MegaSoC-Tech (megasoc_reset_ctrl) sits at 0x4000_B000: RESET_REQ +0 (bit 0 software,
# bit 1 watchdog cause, bit 2 debug cause), RESET_STATUS +4 (bit 0 SW, 1 WDOG, 2 DBG, 3 LOCKUP, 4 power-on; write 1 clears).
# Every part starts from a board reset (the host reset request), so the cause register starts at 00000010.
#  M1  cause register after a board reset, clear, software reset by 'w 4000B000 1', cause 00000001, time to the banner
#  M2  watchdog: load 0.5 s, INTEN|RESEN, no service -> reset after two periods, cause 00000002
#  M3  RESET_REQ bits 1 and 2 give a reset with their cause, bit 3 gives none
#  M4  DRAM words survive a software reset; the flash identifies and reads the same words after it
#  M5  software reset with the flash chip in continuous read (after 'n 6 0'): the new monitor identifies the chip and
#      the memory window reads the same words again
#  M7  20 software resets in a row
#  M6  software reset with no host input afterwards: the monitor's own start must bring Linux up (run it last; needs
#      the SD loader in the flash and the card in the slot)
# On a build without the reset controller (68 and older) every part must FAIL: that run is the control of this script.
import sys, os, time, re
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
fd = H.open_port(H.PORT)
BANNER = (b"press any key", b"[mon] JEDEC=", b"[mon] build")
REQ, STS = "4000B000", "4000B004"
res = []
class Sink:
    def __init__(self): self.b = b""
    def write(self, x): self.b += x
def say(t): print(t, flush=True)
def c(log, line, t=6.0):
    try: txt = H.cmd(fd, line, timeout=t, show=False)
    except Exception as e: txt = "  [no prompt after '%s']\n" % line
    log.write(txt.encode()); return txt.replace("\r", "")
def val(txt):
    m = re.search(r"^[0-9A-F]{8}: ([0-9A-F]{8})", txt, re.M); return m.group(1) if m else "????????"
def rd(log, a): return val(c(log, "r " + a))
def words(txt): return " ".join(re.findall(r"\b[0-9A-F]{8}\b", txt.split("\n", 1)[-1]))
def board_reset(log):
    s = Sink(); ok = H.wait_reset_then_prompt(fd, s, 60.0); log.write(s.b)
    if not ok: say("  NO PROMPT after the board reset")
    return ok
def warm(log, line, t_banner=6.0):
    """send a command that must reset the SoC; no reset request from the host. Returns (banner seen, seconds, prompt)."""
    H.write_all(fd, (line + "\n").encode()); t0 = time.time()
    buf, ok = H.read_until_any(fd, BANNER, t_banner); log.write(buf); dt = time.time() - t0
    if not ok: return False, dt, False
    buf, _ = H.read_until(fd, b"press any key", 1.0); log.write(buf)
    end = time.time() + 12.0; okp = False
    while time.time() < end and not okp:
        H.write_all(fd, b"\n"); buf, okp = H.read_until(fd, b"> ", 0.4); log.write(buf)
    return True, dt, okp
def verdict(name, ok, text):
    res.append((name, ok)); say("%s %s: %s" % (name, "PASS" if ok else "FAIL", text))
def save(log, name): open(os.path.join(out, name + ".log"), "wb").write(log.b)

def M1():
    log = Sink()
    if not board_reset(log): verdict("M1", False, "no prompt"); return
    s0 = rd(log, STS); c(log, "w %s 10" % STS); s1 = rd(log, STS)
    seen, dt, pr = warm(log, "w %s 1" % REQ)
    s2 = rd(log, STS) if pr else "--------"
    c(log, "w %s 1" % STS) if pr else None; s3 = rd(log, STS) if pr else "--------"
    verdict("M1", (s0, s1, seen, pr, s2, s3) == ("00000010", "00000000", True, True, "00000001", "00000000"),
            "status after board reset %s, after clear %s; software reset: banner %s after %.2f s, prompt %s, status %s, after clear %s" % (s0, s1, seen, dt, pr, s2, s3))
    save(log, "M1")
def M2():
    log = Sink()
    if not board_reset(log): verdict("M2", False, "no prompt"); return
    c(log, "w %s 1F" % STS); s0 = rd(log, STS)
    c(log, "w 40007000 989680")                          # WDOGLOAD = 10,000,000 clocks = 0.5 s at 20 MHz
    seen, dt, pr = warm(log, "w 40007008 3", 8.0)          # WDOGCONTROL = INTEN | RESEN; reset on the second timeout
    s1 = rd(log, STS) if pr else "--------"; ctl = rd(log, "40007008") if pr else "--------"
    verdict("M2", (s0, seen, pr, s1, ctl) == ("00000000", True, True, "00000002", "00000000") and 0.8 < dt < 1.6,
            "status before %s; watchdog reset: banner %s after %.2f s (expected about 1.0), prompt %s, status %s, WDOGCONTROL after it %s" % (s0, seen, dt, pr, s1, ctl))
    save(log, "M2")
def M3():
    log = Sink()
    if not board_reset(log): verdict("M3", False, "no prompt"); return
    c(log, "w %s 1F" % STS); r = []
    for bit, want in ((2, "00000002"), (4, "00000006")):
        seen, dt, pr = warm(log, "w %s %X" % (REQ, bit)); r.append((seen, pr, rd(log, STS) if pr else "--------", want))
    txt = c(log, "w %s 8" % REQ, 3.0); s8 = rd(log, STS)     # reserved bit: no reset, the prompt comes straight back
    ok = all(a and b and s == w for a, b, s, w in r) and "no prompt" not in txt and "[mon] build" not in txt and s8 == "00000006"
    verdict("M3", ok, "bit 1: reset %s status %s; bit 2: reset %s status %s; bit 3: %s, status %s" %
            (r[0][0], r[0][2], r[1][0], r[1][2], "no reset" if "[mon] build" not in txt and "no prompt" not in txt else "RESET or no prompt", s8))
    save(log, "M3")
def M4():
    log = Sink()
    if not board_reset(log): verdict("M4", False, "no prompt"); return
    c(log, "w 80100000 C0DE0069"); c(log, "w 80100004 0BADF00D"); c(log, "w 80F00000 5A5A69A5")
    jed0 = "".join(l for l in c(log, "i").split("\n") if "JEDEC" in l).strip()
    c(log, "s 0"); w0 = words(c(log, "x 400000 8"))
    c(log, "w %s 1F" % STS)
    seen, dt, pr = warm(log, "w %s 1" % REQ)
    d = [rd(log, a) for a in ("80100000", "80100004", "80F00000")] if pr else []
    jed1 = "".join(l for l in c(log, "i").split("\n") if "JEDEC" in l).strip() if pr else ""
    c(log, "s 0") if pr else None; w1 = words(c(log, "x 400000 8")) if pr else ""
    ok = seen and pr and d == ["C0DE0069", "0BADF00D", "5A5A69A5"] and jed0 == jed1 and "JEDEC" in jed0 and w0 == w1 and len(w0) > 20
    verdict("M4", ok, "DRAM after the reset %s; flash id before '%s' after '%s'; window words equal: %s (%s)" % (d, jed0[-24:], jed1[-24:], w0 == w1, w0[:35]))
    save(log, "M4")
def M5():
    log = Sink()
    if not board_reset(log): verdict("M5", False, "no prompt"); return
    jed0 = "".join(l for l in c(log, "i").split("\n") if "JEDEC" in l).strip()      # before 'n': the chip is in SPI mode
    c(log, "n 6 0"); w0 = words(c(log, "x 400000 8")); c(log, "w %s 1F" % STS)
    seen, dt, pr = warm(log, "w %s 1" % REQ)                # the chip is in continuous read, the controller in its fast mode
    jed = "".join(l for l in c(log, "i").split("\n") if "JEDEC" in l).strip() if pr else ""
    c(log, "n 6 0") if pr else None; w1 = words(c(log, "x 400000 8")) if pr else ""
    s = rd(log, STS) if pr else "--------"
    ok = seen and pr and w0 == w1 and len(w0) > 20 and jed == jed0 and "JEDEC=1660EF" in jed and s == "00000001"       # the monitor prints EF 60 16 as 1660EF
    verdict("M5", ok, "reset from continuous read: banner %s, prompt %s, flash id before '%s' after '%s', window words equal: %s (%s), status %s" % (seen, pr, jed0[-24:], jed[-24:], w0 == w1, w0[:35], s))
    save(log, "M5")
def M7(n=20):
    log = Sink()
    if not board_reset(log): verdict("M7", False, "no prompt"); return
    c(log, "w %s 1F" % STS); good = 0; ts = []
    for i in range(n):
        seen, dt, pr = warm(log, "w %s 1" % REQ)
        s = rd(log, STS) if pr else "--------"
        if pr: c(log, "w %s 1" % STS)
        if seen and pr and s == "00000001": good += 1; ts.append(dt)
        else: say("  M7 run %d: banner %s prompt %s status %s" % (i + 1, seen, pr, s)); board_reset(log); c(log, "w %s 1F" % STS)
    verdict("M7", good == n, "%d of %d software resets came back with cause 00000001; banner after %.2f to %.2f s" % (good, n, min(ts or [0]), max(ts or [0])))
    save(log, "M7")
def M6():
    log = Sink()
    if not board_reset(log): verdict("M6", False, "no prompt"); return
    c(log, "w %s 1F" % STS)
    H.write_all(fd, ("w %s 1\n" % REQ).encode()); t0 = time.time()
    buf, ok = H.read_until_any(fd, BANNER, 6.0); log.write(buf); tb = time.time() - t0
    buf, up = H.read_until(fd, b"is up after", 120.0); log.write(buf); tl = time.time() - t0       # nothing is sent
    more, _ = H.read_until(fd, b"~ # ", 5.0); log.write(more)
    line = "".join(l for l in (buf + more).decode(errors="replace").replace("\r", "").split("\n") if "is up after" in l)
    verdict("M6", ok and up, "software reset, then no host input: monitor banner %s after %.2f s, Linux %s after %.1f s: %s" % (ok, tb, "up" if up else "NOT up", tl, line.strip()[:90]))
    save(log, "M6")
P = {"M1": M1, "M2": M2, "M3": M3, "M4": M4, "M5": M5, "M6": M6, "M7": M7}
for q in sys.argv[2:]:
    say("=== %s, %s" % (q, time.strftime("%H:%M:%S")))
    try: P[q]()
    except Exception as e: verdict(q, False, "script error: %r" % (e,))
if sys.argv[2:] and sys.argv[-1] != "M6":
    # leave the flash chip in SPI mode and the monitor at its prompt: after 'n' the monitor's erase and program
    # commands do nothing (control run of 8 Dec: the next flash programming failed at its first block)
    board_reset(Sink())
say("RC SUMMARY: %d of %d parts PASS (%s)" % (sum(1 for _, k in res if k), len(res), " ".join("%s=%s" % (n, "PASS" if k else "FAIL") for n, k in res)))
