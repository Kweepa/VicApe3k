"""Re-extract the two apes from vicmonkey.png / frontape.png into editor.html.

Run after changing the ape art:  python apes_from_png.py
Every other tile lives in the editor (Tiles tab) and in the saved layout file.
Pixels are fitted to the nearest VICE mike-pal colour and stored as one hex digit each.
"""
import os
import re
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
PAL = ["000000", "FFFFFF", "B61F21", "4DF0FF", "B43FFF", "44E237", "1A34FF", "DCD71B",
       "CA5400", "E9B072", "E79293", "9AF7FD", "E09FFF", "8FE493", "8290FF", "E5DE85"]
RGB = [tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) for h in PAL]


def fit(c):
    return min(range(16), key=lambda i: sum((a - b) ** 2 for a, b in zip(c, RGB[i])))


def grab(im, x, y, keep=None):
    rows = []
    for j in range(8):
        row = [fit(im.getpixel((x + i, y + j))) for i in range(8)]
        rows.append("".join("%x" % (p if keep is None or p in keep else 0) for p in row))
    return " ".join(rows)


def main():
    sheet = Image.open(os.path.join(HERE, "vicmonkey.png")).convert("RGB")
    front = Image.open(os.path.join(HERE, "frontape.png")).convert("RGB")
    # The side ape's 32x24 box on the sheet overlaps other art: its two top-left
    # cells belong to other tiles, and only red and yellow pixels elsewhere are ape.
    side = []
    for cy in range(3):
        for cx in range(4):
            side.append("" if cx == 0 and cy < 2 else grab(sheet, 16 + cx * 8, 48 + cy * 8, (2, 7)))
    fr = [grab(front, cx * 8, cy * 8) for cy in range(3) for cx in range(3)]
    out = ["const APES = ["]
    for i, name, w, cells in ((1, "Ape, side", 4, side), (2, "Ape, front", 3, fr)):
        out.append('  {id:%d, name:"%s", w:%d, h:3, cells:[' % (i, name, w))
        out += ['    "%s",' % c for c in cells]
        out.append("  ]},")
    out.append("];")
    path = os.path.join(HERE, "editor.html")
    with open(path, encoding="utf-8") as f:
        html = f.read()
    html, n = re.subn(r"(// APES-BEGIN[^\n]*\n).*?(// APES-END)",
                      lambda m: m.group(1) + "\n".join(out) + "\n" + m.group(2), html, flags=re.S)
    assert n == 1, "ape markers not found in editor.html"
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(html)
    print("2 apes written")


if __name__ == "__main__":
    main()
