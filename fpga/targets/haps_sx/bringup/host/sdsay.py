#!/usr/bin/env python3
"""sdsay.py - send one line to the board console and print what comes back (17 Nov 2026).

  sdsay.py [-p PORT] "<text>" [<listen seconds>]

Used when no console daemon is attached (the daemon only forwards input in its RUN state, which needs the
sdboot banner). Opens the port with sdconsole's settings, sends <text> + newline paced at 10 ms per byte,
then prints everything received for <listen seconds> (default 3). Nothing else is transmitted.
"""
import os, sys, time, select
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sdconsole

def main():
    args = sys.argv[1:]
    port = sdconsole.PORT
    if args and args[0] == "-p":
        port = args[1]; args = args[2:]
    if not args:
        sys.exit(__doc__)
    text = args[0].encode() + b"\n"
    listen = float(args[1]) if len(args) > 1 else 3.0
    fd = sdconsole.open_port(port)
    for b in text:
        sdconsole.write_all(fd, bytes([b])); time.sleep(0.010)
    out, t_end = b"", time.time() + listen
    while time.time() < t_end:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                out += os.read(fd, 4096)
            except BlockingIOError:
                pass
    os.close(fd)
    sys.stdout.write(out.decode("utf-8", "replace").replace("\r", ""))
    sys.stdout.flush()

if __name__ == "__main__":
    main()
