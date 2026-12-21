"""Debug run: the joystick plays a script, VICE stops after a number of game frames,
saves a screenshot (and optionally a memory dump) through its remote monitor, and quits.

python tools/test_run.py OUT.png [--screen N] [--frames F] [--script "60:R 20:RF 30:-"] [--dump FILE]

Script steps are frames:input, input from U D L R F, '-' for nothing. The last step holds,
unless an @ step marks where to loop back to.
The dump is $0000-$1FFF with no load address.
"""
import argparse
import os
import re
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ACME = r"C:\app\acme\acme.exe"
XVIC = r"C:\app\vice3.10\bin\xvic.exe"
BITS = {"U": 0x04, "D": 0x08, "L": 0x10, "F": 0x20, "R": 0x80, "-": 0}
PORT = 6510


def script_bytes(text):
    out, loop = [], None
    for step in text.split():
        if step == "@":
            loop = len(out)
            continue
        n, keys = step.split(":")
        n, v = int(n), sum(BITS[k] for k in keys)
        while n > 0:
            out += [min(n, 254), v]
            n -= 254
    if len(out) > 254:
        sys.exit("script too long: at most 127 steps")
    return out + ([0xFF, loop] if loop is not None else [0])


DEFINES = []


def build(screen, script, frames, at=None):
    subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build_data.py")], check=True, cwd=ROOT,
                   stdout=subprocess.DEVNULL)
    with open(os.path.join(ROOT, "gen", "script.a"), "w", newline="\n") as f:
        f.write("dbg_script !byte " + ",".join(str(b) for b in script_bytes(script)) + "\n")
    raw = os.path.join(ROOT, "gen", "debug.raw.prg")
    prg = os.path.join(ROOT, "gen", "debug.prg")
    labels = os.path.join(ROOT, "gen", "debug_labels.txt")
    r = subprocess.run([ACME, "-f", "cbm", "-DDEBUG=1", f"-DSTART={screen - 1}", f"-DSTOPAT={frames}"] + ([f"-DJMX={at[0]}", f"-DJMY={at[1]}"] if at else []) + [f"-D{d}" for d in DEFINES] + ["-o", raw, "-l", labels,
                        "game.asm"], cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    r = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "pack.py"), raw, labels, prg],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    lab = open(labels).read()
    return prg, int(re.search(r"dbg_stop\s*=\s*\$([0-9a-fA-F]+)", lab).group(1), 16)


def talk(sock, cmd, wait_for=None, timeout=30):
    if cmd:
        sock.sendall((cmd + "\n").encode())
    buf, end = b"", time.time() + timeout
    while time.time() < end:
        try:
            chunk = sock.recv(4096)
        except socket.timeout:
            chunk = b""
        buf += chunk
        text = buf.decode(errors="replace")
        if wait_for is None and re.search(r"\(C:\$[0-9a-f]{4}\) $", text):
            return text
        if wait_for and wait_for in text:
            return text
    return buf.decode(errors="replace")


def connect():
    for _ in range(200):
        try:
            sock = socket.create_connection(("127.0.0.1", PORT), timeout=1)
            sock.settimeout(0.5)
            return sock
        except OSError:
            time.sleep(0.1)
    sys.exit("no remote monitor")


def frame_count(sock):
    text = talk(sock, "m f2 f3")
    m = re.search(r">C:00f2\s+([0-9a-f]{2})\s+([0-9a-f]{2})", text)
    return int(m.group(1), 16) | int(m.group(2), 16) << 8 if m else -1


def stop_at(frames):
    """Return a monitor connection with the machine stopped on dbg_stop at that frame."""
    for _ in range(50):
        sock = connect()
        try:
            talk(sock, None, timeout=3)
            if frame_count(sock) == frames:
                return sock
            sock.sendall(b"x\n")
            if "#1 (Stop" in talk(sock, None, wait_for="#1 (Stop", timeout=120):
                talk(sock, None, timeout=1)
                if frame_count(sock) == frames:
                    return sock
        except OSError:
            pass
        sock.close()
        time.sleep(0.2)
    sys.exit("never stopped at the frame")


def run(out, screen=1, frames=200, script="1:-", dump=None, at=None):
    prg, stop = build(screen, script, frames, at)
    mon = os.path.join(ROOT, "gen", "mon.txt")
    with open(mon, "w") as f:
        f.write(f"break {stop:04x}\n")
    proc = subprocess.Popen([XVIC, "-default", "-pal", "-memory", "none", "-warp", "+sound", "-silent",
                             "-remotemonitor", "-moncommands", mon, "-autostartprgmode", "1",
                             "-autostart", prg], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    out = os.path.abspath(out).replace("\\", "/")
    if os.path.exists(out):
        os.remove(out)
    try:
        sock = stop_at(frames)
        talk(sock, f'screenshot "{out}" 2')
        if dump:
            dump = os.path.abspath(dump).replace("\\", "/")
            talk(sock, f'bsave "{dump}" 0 0000 1fff')
        sock.sendall(b"quit\n")
        proc.wait(timeout=20)
    finally:
        if proc.poll() is None:
            proc.kill()
    return out if os.path.exists(out) else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--screen", type=int, default=1)
    ap.add_argument("--frames", type=int, default=200)
    ap.add_argument("--script", default="1:-")
    ap.add_argument("--dump")
    ap.add_argument("--define", action="append", default=[], help="NAME=VALUE for acme, more than once if need be")
    ap.add_argument("--at", help="x,y: start Jumpman here instead")
    a = ap.parse_args()
    DEFINES[:] = a.define
    print(run(a.out, a.screen, a.frames, a.script, a.dump,
              tuple(map(int, a.at.split(","))) if a.at else None) or "no screenshot")


if __name__ == "__main__":
    main()
