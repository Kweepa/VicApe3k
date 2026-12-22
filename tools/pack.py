"""Packs the assembled game: tools/pack.py RAW.prg LABELS OUT.prg

A ZX0-style packer with the best possible parse; tools/unpack.asm is the other half
and describes the format. The game is unpacked downwards from $1FFF over the packed
data, which is read downwards too, so this fails the build if the output would
overwrite data not read yet (raise PACK_GAP in game.asm if it does).
"""
import os
import re
import subprocess
import sys

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ACME = r"C:\app\acme\acme.exe"
MAXRUN = 128        # longest run (the unpacker's limit is 255)
INF = 60000


def gamma_len(v):
    return 2 * v.bit_length() - 1


def parse(d):
    """The cheapest list of (literal?, length, offset). Costs in bits, for every offset
    at once: M[i][o] = the first i bytes, ending in a match at offset o; L[i][o] = ending
    in literals, o being the last offset used."""
    n = len(d)
    a = np.frombuffer(d, np.uint8)
    M = np.full((n + 1, n), INF, np.uint16)
    L = np.full((n + 1, n), INF, np.uint16)
    best = [INF] * (n + 1)                      # cheapest way to be at i, any state
    g = [0] + [gamma_len(v) for v in range(1, n + 2)]
    new = np.array([1 + g[(o >> 7) + 1] + 7 for o in range(n)], np.uint16)
    run = np.zeros(n, np.int32)
    for i in range(1, n + 1):
        hit = np.zeros(n, bool)
        hit[1:i] = a[i - 1] == a[i - 2::-1][:i - 1] if i > 1 else False
        run = np.where(hit, run + 1, 0)
        live = np.flatnonzero(hit)
        l = 1
        while len(live) and l <= MAXRUN:
            c = np.minimum(L[i - l][live] + (1 + g[l]), INF).astype(np.uint16)
            if l > 1:
                c = np.minimum(c, np.minimum(best[i - l] + g[l - 1] + new[live].astype(np.int32), INF).astype(np.uint16))
            M[i][live] = np.minimum(M[i][live], c)
            l += 1
            live = live[run[live] >= l]
        lit = L[i]
        for l in range(1, min(i, MAXRUN) + 1):
            if best[i - l] < INF:
                np.minimum(lit, np.minimum(M[i - l], INF - 2000) + np.uint16(1 + g[l] + 8 * l), out=lit)
        if i <= MAXRUN:
            lit[0] = min(int(lit[0]), g[i] + 8 * i)     # the first literals; no offset yet
        best[i] = int(min(M[i].min(), lit.min()))
    # walk back
    out, i = [], n
    lit = L[n].min() < M[n].min()
    o = int((L if lit else M)[n].argmin())
    while i:
        c = int((L if lit else M)[i][o])
        if lit:
            if i <= MAXRUN and o == 0 and c == g[i] + 8 * i:
                out.append((True, i, 0))
                break
            l = next(l for l in range(1, min(i, MAXRUN) + 1) if int(M[i - l][o]) + 1 + g[l] + 8 * l == c)
            out.append((True, l, 0))
            i, lit = i - l, False
            continue
        for l in range(1, MAXRUN + 1):
            assert d[i - l] == d[i - l - o]
            if int(L[i - l][o]) + 1 + g[l] == c:
                out.append((False, l, 0))
                i, lit = i - l, True
                break
            if l > 1 and best[i - l] + g[l - 1] + int(new[o]) == c:
                out.append((False, l, o))
                i -= l
                lit = bool(L[i].min() < M[i].min())
                o = int((L if lit else M)[i].argmin())
                break
    return out[::-1]


def encode(d, ops):
    out, at, left = bytearray(), 0, 0           # bits go into the byte at 'at'

    def bit(b):
        nonlocal at, left
        if not left:
            at, left = len(out), 8
            out.append(0)
        left -= 1
        out[at] |= b << left

    def gamma(v, first=True):
        """Interlaced: 0 and a bit for each bit after the top one, then 1."""
        bits = [x for b in bin(v)[3:] for x in (0, int(b))] + [1]
        for b in bits if first else bits[1:]:
            bit(b)
        return bits[0]

    i = 0
    for lit, l, o in ops:
        if lit:
            if i:
                bit(0)
            gamma(l)
            out += d[i:i + l]
        elif not o:
            bit(0)
            gamma(l)
        else:
            bit(1)
            gamma((o >> 7) + 1)
            out.append((o & 127) << 1 | (l == 2))
            gamma(l - 1, first=False)
        i += l
    bit(1)
    gamma(129)
    return bytes(out)


def decode(p):
    """-> the data, and after each byte written, how many packed bytes had been read."""
    out, used, i, val = bytearray(), [], 0, 0

    def byte():
        nonlocal i
        i += 1
        return p[i - 1]
    buf = []

    def bit():
        if not buf:
            b = byte()
            buf.extend(b >> k & 1 for k in range(7, -1, -1))
        return buf.pop(0)

    def gamma(first=None):
        v = 1
        while not (bit() if first is None else first):
            v, first = v << 1 | bit(), None
        return v
    lit, off = True, 0
    while True:
        if lit:
            for _ in range(gamma()):
                out.append(byte())
                used.append(i)
            new = bit()
        else:
            new = 1
        if new:
            v = gamma()
            if v > 128:
                return bytes(out), used
            b = byte()
            off = (v - 1) << 7 | b >> 1
            n = gamma(b & 1) + 1
        else:
            n = gamma()
        for _ in range(n):
            out.append(out[-off])
            used.append(i)
        lit = not bit()


def pack(raw, labels, out):
    entry = int(re.search(r"^\s*init\s*=\s*\$([0-9a-fA-F]+)", open(labels).read(), re.M).group(1), 16)
    prg = open(raw, "rb").read()
    start = prg[0] | prg[1] << 8
    end = start + len(prg) - 2
    d = prg[:1:-1]                              # backwards
    p = encode(d, parse(d))
    back, used = decode(p)
    if back != d:
        sys.exit("pack.py: the packed data doesn't unpack to the game")
    with open(os.path.join(ROOT, "gen", "packed.bin"), "wb") as f:
        f.write(p[::-1])
    lab = os.path.join(ROOT, "gen", "unpack_labels.txt")
    r = subprocess.run([ACME, "-f", "cbm", f"-DENTRY={entry}", f"-DIMGEND={end}", "-l", lab,
                        "-o", os.path.abspath(out), os.path.join("tools", "unpack.asm")], cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    data = int(re.search(r"^\s*data\s*=\s*\$([0-9a-fA-F]+)", open(lab).read(), re.M).group(1), 16)
    # byte k goes to end - 1 - k; the data still to read ends just below data + len(p) - used[k]
    over = max(data + len(p) - u - (end - 1 - k) for k, u in enumerate(used) if u < len(p))
    if over > 0:
        sys.exit(f"pack.py: unpacking would overwrite packed data by {over} bytes; raise PACK_GAP in game.asm by that")
    file_end = 0x1001 + os.path.getsize(out) - 2
    if file_end > 0x1E00:
        sys.exit(f"pack.py: the packed file loads up to ${file_end - 1:04X}, {file_end - 0x1E00} bytes into screen RAM, "
                 "which BASIC writes over before RUN")
    return len(p), file_end, -over


if __name__ == "__main__":
    size, end, slack = pack(*sys.argv[1:4])
    print(f"packed: {size} bytes of data, file $1001-${end - 1:04X} ({0x1E00 - end} bytes to spare; "
          f"PACK_GAP could be {slack} smaller)")
