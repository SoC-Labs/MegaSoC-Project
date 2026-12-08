#!/usr/bin/env python3
# lr_run.py <outdir> <part>...   Linux reboot through the SoC's reset controller, 8 Dec 2026, HAPS-SX build 69.
#  C        control: the kernel that is on the SD card today (no reset driver). Boot it unattended, 'reboot -f':
#           the SoC must NOT reset. This run shows that the script tells a reset from no reset.
#  N        the new kernel and device tree, loaded over the UART (ld2, 1 Mbaud) from ~/linux_reboot:
#           read the reset cause with devmem, 'reboot', expect the boot ROM monitor banner, read the cause from the
#           monitor: 00000001.
#  S<n>     the kernel that the SD card boots, n times in a row with no help from the host: 'reboot', the monitor
#           starts the SD loader by itself, Linux comes up again and reads cause 0x00000001.
# Linux console input is sent one byte every 10 ms (the CMSDK UART has no FIFO).
import sys, os, time, select, termios, re
sys.path.insert(0, os.path.expanduser("~/script"))
import haps_qspi as H
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
fd = H.open_port(H.PORT)
D = os.path.expanduser("~/linux_reboot")
BANNER = (b"press any key", b"[mon] JEDEC=", b"[mon] build")
res = []
class Sink:
    def __init__(self): self.b = b""
    def write(self, x): self.b += x
def say(t): print(t, flush=True)
def verdict(name, ok, text): res.append((name, ok)); say("%s %s: %s" % (name, "PASS" if ok else "FAIL", text))
def save(log, name): open(os.path.join(out, name + ".log"), "wb").write(log.b)
def typ(line):                                  # paced typing into the Linux shell
    for ch in (line + "\n").encode(): H.write_all(fd, bytes([ch])); time.sleep(0.010)
def sh(log, line, t=10.0):
    typ(line); buf, ok = H.read_until(fd, b"# ", t); log.write(buf)
    txt = buf.decode(errors="replace").replace("\r", "")
    return "\n".join(txt.split("\n")[1:]).rsplit("\n", 1)[0].strip() if ok else "[no prompt] " + txt[-120:]
def wait_linux(log, t):
    t0 = time.time(); buf, ok = H.read_until(fd, b"is up after", t); log.write(buf)
    more, _ = H.read_until(fd, b"# ", 10.0); log.write(more)
    line = "".join(l for l in (buf + more).decode(errors="replace").replace("\r", "").split("\n") if "is up after" in l).strip()
    return ok, time.time() - t0, line
def monitor_prompt(log):
    end = time.time() + 12.0; ok = False
    while time.time() < end and not ok:
        H.write_all(fd, b"\n"); buf, ok = H.read_until(fd, b"> ", 0.3); log.write(buf)
    return ok
def mon(log, line):
    try: txt = H.cmd(fd, line, timeout=6.0, show=False)
    except Exception: txt = "[no prompt]"
    log.write(txt.encode()); m = re.search(r"^[0-9A-F]{8}: ([0-9A-F]{8})", txt.replace("\r", ""), re.M)
    return m.group(1) if m else "????????"

def part_C():
    log = Sink()
    H.request_reset(fd)                                           # unattended boot from the SD card: send nothing
    up, dt, line = wait_linux(log, 90.0)
    if not up: verdict("C", False, "Linux did not come up from the SD card"); save(log, "C"); return
    ver = sh(log, "uname -r; ls /dev/mem /sbin/reboot")
    typ("reboot -f")
    buf, seen = H.read_until_any(fd, BANNER, 12.0); log.write(buf)
    tail = buf.decode(errors="replace").replace("\r", "").strip().split("\n")[-2:]
    verdict("C", seen, "kernel of the SD card (%s): 'reboot -f', monitor banner within 12 s: %s; last lines %r" % (line[-40:], seen, tail))
    save(log, "C")

def part_N():
    log = Sink()
    s = Sink(); ok = H.wait_reset_then_prompt(fd, s, 60.0); log.write(s.b)
    if not ok: verdict("N", False, "no monitor prompt"); save(log, "N"); return
    c0 = (H.cmd(fd, "w 4000B004 1F", show=False), mon(log, "r 4000B004"))[1]
    t0 = time.time()
    if not H.load_progress(fd, D + "/ld2.bin", H.LD2_ADDR, "ld2"): verdict("N", False, "ld2 did not verify"); return
    H.write_all(fd, ("g %x\n" % H.LD2_ADDR).encode())
    buf, ok = H.read_until(fd, b"ld2 ready", 10.0); log.write(buf)
    H.write_all(fd, round(H.PCLK_HZ / 1000000).to_bytes(4, "little"))
    buf, ok2 = H.read_until(fd, b"ok", 5.0); log.write(buf)
    if not (ok and ok2): verdict("N", False, "ld2 did not start"); save(log, "N"); return
    time.sleep(0.05); H.set_baud(fd, 1000000); termios.tcflush(fd, termios.TCIFLUSH)
    good = True
    for name, addr in (("shim_g0.bin", H.SHIM_ADDR), ("megasoc-haps-sx.dtb", H.DTB_ADDR), ("Image", H.KERNEL_ADDR)):
        good = H.ld2_send(fd, addr, H.load_image(D + "/" + name), name) and good
        if not good: break
    if not good: H.set_baud(fd, 115200); verdict("N", False, "a block failed in ld2"); save(log, "N"); return
    H.write_all(fd, H.LD2_MAGIC.to_bytes(4, "little") + H.SHIM_ADDR.to_bytes(4, "little") + (0).to_bytes(4, "little") + (1).to_bytes(4, "little"))
    H.set_baud(fd, 115200)
    say("N loaded in %.0f s; waiting for Linux" % (time.time() - t0))
    up, dt, line = wait_linux(log, 120.0)
    if not up: verdict("N", False, "the new kernel did not come up"); save(log, "N"); return
    say("N " + line)
    info = sh(log, "uname -r; ls /dev/mem; ls /sys/bus/platform/drivers/syscon-reboot/")
    c1 = sh(log, "devmem 0x4000B004 32")
    say("N in Linux: %s | cause read by devmem: %s" % (" ".join(info.split()), c1))
    t1 = time.time(); typ("reboot")
    buf, seen = H.read_until_any(fd, BANNER, 15.0); log.write(buf); dt = time.time() - t1
    txt = buf.decode(errors="replace").replace("\r", "")
    said = "Restarting system" in txt
    pr = monitor_prompt(log) if seen else False
    c2 = mon(log, "r 4000B004") if pr else "--------"
    verdict("N", seen and pr and c2 == "00000001" and c1.strip().upper().endswith("00000000") and c0 == "00000000",
            "cause before the boot %s, in Linux %s; 'reboot': kernel message %s, monitor banner %s after %.1f s, cause read by the monitor %s" % (c0, c1.strip(), said, seen, dt, c2))
    save(log, "N")

def part_S(n):
    log = Sink(); good = 0; times = []
    s = Sink(); ok = H.wait_reset_then_prompt(fd, s, 60.0); log.write(s.b)
    if not ok: verdict("S", False, "no monitor prompt"); return
    H.cmd(fd, "w 4000B004 1F", show=False)
    H.request_reset(fd)                                            # from here on the host sends only shell commands
    up, dt, line = wait_linux(log, 90.0)
    if not up: verdict("S", False, "Linux did not come up from the SD card"); save(log, "S"); return
    say("S first boot: " + line)
    for i in range(n):
        sh(log, "devmem 0x4000B004 32 0x1F")                        # clear the causes
        t1 = time.time(); typ("reboot")
        up, dt, line = wait_linux(log, 90.0)
        c = sh(log, "devmem 0x4000B004 32") if up else "--------"
        okc = up and c.strip().upper().endswith("00000001")
        if okc: good += 1; times.append(time.time() - t1)
        say("S %2d: Linux %s %.1f s after 'reboot', cause read in Linux %s" % (i + 1, "up" if up else "NOT up", time.time() - t1, c.strip()))
        if not up: break
    verdict("S", good == n, "%d of %d reboots came back to Linux with cause 0x00000001; %.1f to %.1f s from 'reboot' to the shell" % (good, n, min(times or [0]), max(times or [0])))
    save(log, "S")

for q in sys.argv[2:]:
    say("=== %s, %s" % (q, time.strftime("%H:%M:%S")))
    try:
        if q == "C": part_C()
        elif q == "N": part_N()
        elif q.startswith("S"): part_S(int(q[1:] or "5"))
    except Exception as e: verdict(q, False, "script error: %r" % (e,))
say("LR SUMMARY: " + " ".join("%s=%s" % (n, "PASS" if k else "FAIL") for n, k in res))
