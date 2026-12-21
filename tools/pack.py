"""Packs the assembled game with Exomizer: tools/pack.py RAW.prg LABELS OUT.prg

The packed file decrunches to $1004-$1FFF and jumps to init. Exomizer copies the
crunched data slightly below where it decrunches to (its "safety offset"), and an
unexpanded VIC-20 has no RAM below $1001, so this fails the build if that copy
would start below $1001 (raise PACK_GAP in game.asm if it does).
Interrupts stay off while it decrunches, as the cursor blink would write into the
blocks staged in screen RAM, and afterwards.
"""
import re
import subprocess
import sys

EXOMIZER = r"C:\app\exomizer\win32\exomizer.exe"


def pack(raw, labels, out):
    init = int(re.search(r"^\s*init\s*=\s*\$([0-9a-fA-F]+)", open(labels).read(), re.M).group(1), 16)
    r = subprocess.run([EXOMIZER, "sfx", hex(init), "-t20", "-n", "-Di_irq_during=0", "-Di_irq_exit=0",
                        "-o", out, raw], capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    m = re.search(r"Crunched data\s*\|\s*\$([0-9A-Fa-f]+)\|\s*\$([0-9A-Fa-f]+)\|", r.stdout)
    if not m:
        sys.exit("pack.py: couldn't read Exomizer's memory layout\n" + r.stdout)
    lo, hi = int(m.group(1), 16), int(m.group(2), 16)
    if lo < 0x1001:
        sys.exit(f"pack.py: Exomizer puts crunched data at ${lo:04X}, below RAM; raise PACK_GAP in game.asm by {0x1001 - lo}")
    if hi > 0x1E00:
        sys.exit(f"pack.py: crunched data reaches ${hi:04X}, into screen RAM, which BASIC writes over before RUN")
    return lo, hi


if __name__ == "__main__":
    lo, hi = pack(*sys.argv[1:4])
    print(f"packed: crunched data ${lo:04X}-${hi:04X}")
