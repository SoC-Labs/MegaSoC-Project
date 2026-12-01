#!/usr/bin/env python3
# fc2.py <outdir> <part>...   flash cache tests on the board, 1 Dec 2026, build 68 (monitor v6.0).
#  T  the half-programmed image of 30 Nov (first 0xC000 bytes of uart_tests_hw_skipswreset), flash cache off and on
#  X  self-checking code run from the flash through the cache, hit/miss counters read back (fctest.bin at 0x100000)
#     (make the image first: mk_fctest.py ~/sdcon/fctest.bin; it prints the expected checksum 4271D03BF75FC851)
#  R  13 images from the flash with the flash cache on: 'n 6 0', then 'g'.  No 'i' in between (the 30 Nov mistake)
#  B<n> hello_world started n times with the flash cache on
#  V  hello_world built without CPU caches: time with the flash cache off and on
# The cache state before the jump is read with 'r 1001000' / 'r 1001004': APB reads of the cache registers that do
# not touch the flash chip.
import sys, os, time, re
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
fd = H.open_port(H.PORT)
HOME = os.path.expanduser("~")
class Sink:
    def __init__(self): self.b = b""
    def write(self, x): self.b += x
def say(t): print(t, flush=True)
def c(log, line, t=10.0):
    try: txt = H.cmd(fd, line, timeout=t, show=False)
    except Exception as e: txt = "  [no prompt after '%s']\n" % line
    log.write(txt.encode()); return txt.replace("\r", "")
def val(txt):
    m = re.search(r"^[0-9A-F]{8}: ([0-9A-F]{8})", txt, re.M); return m.group(1) if m else "????????"
def reset(log):
    s = Sink(); ok = H.wait_reset_then_prompt(fd, s, 60.0); log.write(s.b)
    if not ok: say("  NO PROMPT after reset")
    return ok
def prog(log, path, off=0):
    import io, contextlib
    b = io.StringIO()
    with contextlib.redirect_stdout(b): ok = H.program(fd, path, off)
    log.write(b.getvalue().encode()); return ok and "verify via XIP window: OK" in b.getvalue()
def save(log, name): open(os.path.join(out, name + ".log"), "wb").write(log.b)
def watch(log, t):
    buf, ok = H.read_until(fd, b"\x04", t); log.write(buf)
    txt = buf.decode(errors="replace").replace("\r", "")
    return txt, ok
def part_T():
    src = HOME + "/abort1/uart_tests_hw_skipswreset_flash.bin"; d = open(src, "rb").read()
    for cut in (0xC000, 0xD000):
        p = os.path.join(out, "trunc_%X.bin" % cut); open(p, "wb").write(d[:cut] + b"\xff" * (len(d) - cut))
        log = Sink()
        if not reset(log): continue
        say("T cut 0x%X: programmed and verified: %s" % (cut, prog(log, p)))
        for mode in ("off", "on"):
            if not reset(log): continue
            if mode == "off": H.write_all(fd, b"n 6 1\n")
            else: c(log, "n 6 0"); c(log, "x 400000 10"); H.write_all(fd, b"g\n")
            txt, ok = watch(log, 15.0)
            tail = txt.split("Booting***")[-1]
            pr = "".join(ch for ch in tail if ch.isprintable() or ch == "\n").strip()
            say("T cut 0x%X flash cache %s: end marker %s, %d bytes after the jump line, printable text: %r" % (cut, mode, ok, len(tail), pr[:120]))
        save(log, "T_trunc_%X" % cut)
def part_X():
    log = Sink()
    if not reset(log): return
    say("X programmed and verified at 0x100000: %s" % prog(log, HOME + "/sdcon/fctest.bin", 0x100000))
    if not reset(log): return
    t = c(log, "n 6 0"); say("X start-up: %s" % ("window MATCHES" if "window MATCHES" in t else "NO XIP"))
    def one(addr, label):
        c(log, "w 80001000 0"); c(log, "w 80001004 0")
        H.write_all(fd, ("g %x" % addr).encode() + b"\n"); t0 = time.time()
        buf, ok = H.read_until(fd, b"\n> ", 180.0); dt = time.time() - t0; log.write(buf)   # the jump line itself holds "-> "
        t = "" if ok else "no prompt"
        lo = val(c(log, "r 80001000")); hi = val(c(log, "r 80001004"))
        ccr = val(c(log, "r 1001000")); sr = val(c(log, "r 1001004")); hit = val(c(log, "r 1001014")); mis = val(c(log, "r 1001018")); irq = val(c(log, "r 100100C"))
        say("X %-28s %6.2f s  checksum %s%s  CCR=%s SR=%s hits=%s (%d) misses=%s (%d) IRQSTAT=%s%s" % (label, dt, hi, lo, ccr, sr, hit, int(hit, 16) if "?" not in hit else -1, mis, int(mis, 16) if "?" not in mis else -1, irq, "  [NO RETURN]" if "no prompt" in t else ""))
    one(0x500000, "cache on, run 1"); one(0x500000, "cache on, run 2"); one(0x508000, "routine turns the cache off")
    one(0x500000, "cache on again, run 3"); one(0x508000, "cache off, run 2"); one(0x500000, "cache on, run 4")
    save(log, "X_fctest")
def start_cache_on(log, name, tmo=200):
    t = c(log, "n 6 0")
    if "window MATCHES" not in t: return "NO-XIP", ""
    st = "CCR=%s SR=%s" % (val(c(log, "r 1001000")), val(c(log, "r 1001004")))
    H.write_all(fd, b"g\n"); t0 = time.time()
    o, done = H.read_test_output(fd, log, tmo, name)
    r = "PASS" if "TEST PASSED" in o else "FAIL" if "TEST FAILED" in o else ("HANG" if not done else "ENDED")
    if "exception" in o: r += "+EXC"
    if "-> 00400000" not in o: r += "+NOJUMPLINE"
    return r, o, time.time() - t0, st
def part_R():
    R = HOME + "/rebase1/"; A = HOME + "/abort1/"
    imgs = [R + n + "_flash.bin" for n in ("dap_tests", "gic_tests", "hello_world", "low_power_tests", "mem_tests", "neon_tests", "peripheral_test", "pl011_uart_tests", "timer_tests")]
    imgs += [A + "uart_tests_hw_skipswreset_flash.bin", A + "ddr4_fpga_tests_flash.bin", A + "sdio_ticks_flash.bin", R + "sd_mbw_4bit_10mhz_flash.bin"]
    tot = {}; t00 = time.time()
    for i, p in enumerate(imgs, 1):
        name = os.path.basename(p).replace("_flash.bin", ""); log = Sink(); r = "NO-PROMPT"; dt = 0; st = ""; o = ""
        if reset(log):
            if not prog(log, p): r = "PROG-FAIL"
            else:
                res = start_cache_on(log, name); r = res[0]
                if len(res) == 4: o, dt, st = res[1], res[2], res[3]
        save(log, "R_%02d_%s" % (i, name)); tot[r] = tot.get(r, 0) + 1
        extra = [l for l in o.split("\n") if re.match(r"Total SDIO errors|Total multi-block|DDR4 total errors|Unexpected abort", l)]
        say("R %2d %-28s %-6s %5.1f s  before the jump %s  %s" % (i, name, r, dt, st, " | ".join(extra)[:110]))
    say("R SUMMARY " + " ".join("%s=%d" % kv for kv in sorted(tot.items())) + "  total %.0f s" % (time.time() - t00))
def part_B(n):
    log = Sink(); tot = {}; times = []
    if not reset(log): return
    say("B hello_world programmed and verified: %s" % prog(log, HOME + "/rebase1/hello_world_flash.bin"))
    for i in range(1, n + 1):
        l = Sink(); r = "NO-PROMPT"
        if reset(l):
            res = start_cache_on(l, "boot", 60); r = res[0]
            if len(res) == 4: times.append(res[2])
        tot[r] = tot.get(r, 0) + 1
        if r != "PASS": say("B %d %s" % (i, r)); open(os.path.join(out, "B_%03d_%s.log" % (i, r.replace("+", "_"))), "wb").write(l.b)
        if i == 1: open(os.path.join(out, "B_001_first.log"), "wb").write(l.b)
    say("B SUMMARY %d starts: " % n + " ".join("%s=%d" % kv for kv in sorted(tot.items())) + ("  jump to end marker %.2f..%.2f s" % (min(times), max(times)) if times else ""))
def part_V():
    log = Sink()
    if not reset(log): return
    say("V hello_world of 27 Oct (library without CPU caches) programmed and verified: %s" % prog(log, HOME + "/build56/hello_world_flash.bin"))
    for rep in (1, 2):
        for label, how in (("CPU caches off, flash cache off", "n 6 1 0"), ("CPU caches off, flash cache ON", "g"), ("CPU caches on,  flash cache off", "n 6 1")):
            if not reset(log): continue
            if how == "g": c(log, "n 6 0"); H.write_all(fd, b"g\n")
            else: H.write_all(fd, (how + "\n").encode())
            t0 = time.time(); buf = b""
            b1, ok1 = H.read_until(fd, b"Booting***", 15.0); t1 = time.time(); buf += b1
            b2, ok2 = H.read_until(fd, b"\x04", 120.0); t2 = time.time(); buf += b2; log.write(buf)
            txt = buf.decode(errors="replace")
            say("V %d %-34s %s  jump line to end marker %6.2f s" % (rep, label, "PASS" if "TEST PASSED" in txt else "FAIL" if "TEST FAILED" in txt else "NO-END", t2 - t1))
    save(log, "V_speed")
for q in sys.argv[2:]:
    say("=== part %s, %s" % (q, time.strftime("%H:%M:%S")))
    if q == "T": part_T()
    elif q == "X": part_X()
    elif q == "R": part_R()
    elif q.startswith("B"): part_B(int(q[1:] or 100))
    elif q == "V": part_V()
say("=== fc2 done, %s" % time.strftime("%H:%M:%S"))
