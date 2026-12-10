#!/usr/bin/env python3
"""sdconsole.py - unattended console daemon for the MegaSoC HAPS-SX SD-card Linux boot (17 Nov 2026).

  sdconsole.py [-p PORT] [--dir D] [--keepalive S] [--pace MS]

Runs without a terminal (nohup/setsid). Everything received from the board goes to <capture>/console.log,
host-side timestamps and state changes to <capture>/events.log. Control files in D (default ~/sdcon):
  D/current   path of the capture directory of this run
  D/daemon.pid
  D/input     append text here; new bytes are sent to the board, paced (10 ms/byte), only in the RUN state
  D/stop      create it to make the daemon quit cleanly
  D/reset     create it to request a board reset (build 64+: UART_RX low >= 4 ms = one 0x00 at 1200 baud)

State machine (the FPGA top resets the SoC ~215 s after the last UART_RX start bit, and the boot ROM/monitor
auto-boots the flash image unless a byte arrives in its ~3 s key window - so the host must be SILENT around a reset):
  IDLE    nothing is sent; wait for the monitor banner "press any key" = board reset
  WINDOW  still silent: key window + auto_start + flash boot of sdboot
  RUN     entered when "sdboot:" text is seen: keep-alive BEL (0x07) every --keepalive s of host silence (BusyBox's
          line editor discards it) and D/input is forwarded. "** TEST FAILED **" -> back to IDLE (no keep-alive, so the
          board resets itself and retries ~215 s later).
"""
import os, sys, time, select, termios, tty

PORT = "/dev/ttyACM0"

def open_port(dev):
    fd = os.open(dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    tty.setraw(fd)
    attr = termios.tcgetattr(fd)
    attr[4] = attr[5] = termios.B115200
    attr[2] &= ~(termios.PARENB | termios.CSTOPB | termios.CSIZE | termios.CRTSCTS)
    attr[2] |= termios.CS8 | termios.CLOCAL | termios.CREAD
    attr[0] &= ~(termios.IXON | termios.IXOFF | termios.IXANY)
    termios.tcsetattr(fd, termios.TCSANOW, attr)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd

def request_reset(fd):
    """build 64 (haps_reset_ctrl.sv): hold UART_RX low >= 4 ms, then release = SoC reset. One 0x00 at 1200 baud."""
    saved = termios.tcgetattr(fd)
    slow = list(saved); slow[4] = slow[5] = termios.B1200
    termios.tcdrain(fd); termios.tcsetattr(fd, termios.TCSADRAIN, slow)
    write_all(fd, b"\x00"); termios.tcdrain(fd); time.sleep(0.05)
    termios.tcsetattr(fd, termios.TCSADRAIN, saved)

def write_all(fd, data):
    while data:
        try:
            n = os.write(fd, data)
        except BlockingIOError:
            select.select([], [fd], [], 1.0); continue
        data = data[n:]

def main():
    args = sys.argv[1:]
    port, ctl, ka_period, pace = PORT, os.path.expanduser("~/sdcon"), 60.0, 0.010
    it = iter(args)
    for a in it:
        if a == "-p": port = next(it)
        elif a == "--dir": ctl = os.path.expanduser(next(it))
        elif a == "--keepalive": ka_period = float(next(it))
        elif a == "--pace": pace = float(next(it)) / 1000.0
        else: sys.exit(__doc__)
    os.makedirs(ctl, exist_ok=True)
    cap = os.path.expanduser(time.strftime("~/haps_captures/sdboot_%Y%m%d_%H%M%S"))
    os.makedirs(cap, exist_ok=True)
    stop_f, in_f, reset_f = os.path.join(ctl, "stop"), os.path.join(ctl, "input"), os.path.join(ctl, "reset")
    if os.path.exists(stop_f): os.remove(stop_f)
    if os.path.exists(reset_f): os.remove(reset_f)
    t_failed = None
    open(in_f, "ab").close()
    in_off = os.path.getsize(in_f)                       # only text appended after start is sent
    with open(os.path.join(ctl, "daemon.pid"), "w") as f: f.write("%d\n" % os.getpid())
    with open(os.path.join(ctl, "current"), "w") as f: f.write(cap + "\n")
    log = open(os.path.join(cap, "console.log"), "ab", buffering=0)
    evt = open(os.path.join(cap, "events.log"), "a", buffering=1)
    def ev(msg):
        t = time.time()
        evt.write(time.strftime("%H:%M:%S", time.localtime(t)) + ".%03d %s\n" % (int(t * 1000) % 1000, msg))
    fd = open_port(port)
    state, t_state, last_tx, tail = "IDLE", time.time(), time.time(), b""
    ev(f"START port={port} keepalive={ka_period:.0f}s pace={pace*1000:.0f}ms state={state}")
    log.write(f"--- {time.ctime()} sdconsole attach at 115200\n".encode())
    def set_state(s, why):
        nonlocal state, t_state
        if s != state:
            ev(f"STATE {state} -> {s} ({why})"); state, t_state = s, time.time()
    try:
        while True:
            if os.path.exists(stop_f):
                ev("STOP file seen"); break
            r, _, _ = select.select([fd], [], [], 0.25)
            if r:
                try:
                    buf = os.read(fd, 4096)
                except BlockingIOError:
                    buf = b""
                if buf:
                    log.write(buf)
                    ev("RX %d %r" % (len(buf), buf[:60]))
                    probe = tail + buf
                    if b"press any key" in probe or b"[mon] JEDEC=" in probe:   # first lines may be garbled right after a reset request
                        set_state("WINDOW", "monitor banner = board reset")
                    elif b"sdboot:" in probe and state != "RUN":
                        set_state("RUN", "sdboot running, keep-alive on")
                    if b"TEST FAILED" in probe and state == "RUN":
                        set_state("IDLE", "sdboot failed; reset request in 5 s (build 64 does not retry a latched boot)")
                        t_failed = time.time()
                    tail = probe[-64:]
            if os.path.exists(reset_f) or (t_failed is not None and time.time() - t_failed > 5.0):
                try: os.remove(reset_f)
                except OSError: pass
                t_failed = None
                request_reset(fd); last_tx = time.time(); ev("RESET REQUEST sent (0x00 @ 1200 baud)")
                set_state("IDLE", "reset requested")
            if state == "WINDOW" and time.time() - t_state > 40.0:
                set_state("IDLE", "no sdboot banner within 40 s of the reset")
            if state == "RUN":
                try:
                    sz = os.path.getsize(in_f)
                except OSError:
                    sz = in_off
                if sz > in_off:
                    with open(in_f, "rb") as f:
                        f.seek(in_off); data = f.read(sz - in_off)
                    in_off = sz
                    for b in data:
                        write_all(fd, bytes([b])); last_tx = time.time()
                        if pace > 0: time.sleep(pace)
                    ev("TX %d %r" % (len(data), data[:60]))
                if time.time() - last_tx > ka_period:
                    write_all(fd, b"\x07"); last_tx = time.time(); ev("KA 07")
    finally:
        ev("QUIT"); evt.close(); log.close()
        try: os.remove(os.path.join(ctl, "daemon.pid"))
        except OSError: pass
        try: os.remove(stop_f)
        except OSError: pass

if __name__ == "__main__":
    main()
