"""screens.json (+ the ape art in editor.html) -> gen/data.a for the VIC-20 game.

python tools/build_data.py

Character codes are fixed for the whole game:
  0           blank
  1..         every tile placed on any screen, then the ape cells
  DYN_BASE..  free for software sprites, up to code 63
Their bitmaps are written straight into char RAM ($1C00) as part of the PRG.
The HUD uses codes 128+, which the VIC reads from the character ROM.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
COLS, ROWS = 20, 24
KINDS = ["decor", "floor", "conveyor", "rivet", "ladder", "hazard", "hammer", "item", "goal"]
KIND_BY_NAME = {"girder a": "floor", "girder b": "floor", "blue girder": "floor", "girder": "floor",
                "oil drum": "floor", "conveyor end": "floor", "red girder": "conveyor", "ladder": "ladder",
                "rivet": "rivet", "fireball": "hazard", "hammer": "hammer", "parasol": "item", "handbag": "item",
                "hat": "item", "pauline": "goal"}
SPRITES = [("SPR_JM", "Jumpman", 0), ("SPR_JM_L", "Jumpman", 1), ("SPR_HAM", "Hammer", 0),
           ("SPR_BARREL", "Barrel", 0), ("SPR_FIRE", "Fireball", 0), ("SPR_PIE", "Pie", 0),
           ("SPR_CAR", "Girder A", 0), ("SPR_SPRING", "Spring", 0),
           ("SPR_JM_B", "Jumpman B", 0), ("SPR_JM_B_L", "Jumpman B", 1),           # pairs from an even
           ("SPR_CLIMB", "Jumpman climbing", 0), ("SPR_CLIMB_L", "Jumpman climbing", 1),   # number: see game.asm
           ("SPR_SPRING_SQ", "Spring, squashed", 0),
           ("SPR_HAMD", "Hammer down", 0), ("SPR_HAMD_L", "Hammer down", 1)]
# Stand-ins for sprite tiles not drawn yet (8 rows of fat pixels; 3 = the sprite's own colour).
PLACEHOLDER = {"spring": "33333333 00003300 00330000 00003300 00330000 00003300 00330000 33333333",
               "spring, squashed": "00000000 00000000 00000000 33333333 00333300 33000033 00333300 33333333"}
HUD_POS = [(x, 0) for x in range(5)] + [(x, y) for x in (17, 18, 19) for y in (0, 1)]
SPAWN = "jumpman"     # this tile on a screen marks where Jumpman starts; it isn't drawn
FIRE_START = {3: (6, 9)}   # screen: the cell its fireballs start in, in place of the computed spots
# Screen 4's fireballs start at the outer end of one of four girders, at random: the cell on
# the top one when Jumpman is on the left (mirrored when he's on the right). Each girder is
# 4 rows below the last and a cell wider at each end (game.asm: new_fire).
FIRE_ENDS = {4: (15, 6)}
# screen: the top cells of its extending ladders, blanked and redrawn on the belts' timer.
# game.asm: screen 2 only (the belt screen), both cells in the screen's first 256.
EXTEND_LADDERS = {2: ((1, 8), (18, 8))}
SPRING_SPREAD = 7     # the spring starts 0 to this many fat pixels right of the ape (game.asm: rnd & 7)
HEART = "heart"       # drawn at Pauline's top right when the screen is won


def fail(msg):
    sys.exit("build_data: " + msg)


def px_list(s):
    s = s.replace(" ", "")
    return [int(c, 16) for c in s]


def flip_x(px):
    return [px[y * 8 + 7 - x] for y in range(8) for x in range(8)]


def own_colour(px, hires, border, aux):
    s = set(px) - {0}
    if not hires:
        s -= {border, aux}
    if len(s) > 1 or (s and max(s) > 7):
        return None
    return min(s) if s else 0


def encode(px, hires, border, aux, what):
    """8 bytes of VIC char data and the colour-RAM value."""
    own = own_colour(px, hires, border, aux)
    if own is None:
        fail(f"{what} can't be shown with border {border} and aux {aux}")
    out = []
    for y in range(8):
        row = px[y * 8:y * 8 + 8]
        b = 0
        if hires:
            for x in range(8):
                b = b << 1 | (1 if row[x] else 0)
        else:
            for x in range(0, 8, 2):
                c = row[x]
                b = b << 2 | (0 if c == 0 else 1 if c == border else 3 if c == aux else 2)
        out.append(b)
    return out, (own if hires else own | 8)


def load_apes():
    html = open(os.path.join(ROOT, "editor.html"), encoding="utf-8").read()
    block = re.search(r"const APES = \[(.*?)\n\];", html, re.S).group(1)
    apes = {}
    for m in re.finditer(r'\{id:(\d+), name:"([^"]+)", w:(\d+), h:(\d+), cells:\[(.*?)\]\}', block, re.S):
        cells = re.findall(r'"([0-9a-f ]*)"', m.group(5))
        apes[int(m.group(1))] = dict(name=m.group(2), w=int(m.group(3)), h=int(m.group(4)),
                                     cells=[px_list(c) if c else None for c in cells])
    return apes


def ape_cells(a, ape):
    out = []
    for y in range(ape["h"]):
        for x in range(ape["w"]):
            sx = ape["w"] - 1 - x if a["f"] & 64 else x
            sy = ape["h"] - 1 - y if a["f"] & 128 else y
            px = ape["cells"][sy * ape["w"] + sx]
            if px:
                if a["f"] & 128:
                    px = [px[(7 - r) * 8 + c] for r in range(8) for c in range(8)]
                if a["f"] & 64:
                    px = flip_x(px)
                out.append((a["x"] + x, a["y"] + y, (a["id"], sx, sy, a["f"]), px))
    return out


def ape_cells_of(a):
    return [(a["x"] + x, a["y"] + y, None, None) for y in range(3) for x in range(4)]


def next_code(c):
    """The code after c in a run counting up. Girder B goes back to A: see decode in game.asm."""
    return 1 if c == 2 else c + 1


def row_runs(xs, todo, y):
    """Commands for the cells at xs in row y: runs of one code, runs counting up, single cells."""
    cmds, xs, done = [], set(xs), set()
    for x in sorted(xs):
        if x in done:
            continue
        c = todo[(x, y)]
        same = 0
        while x + same in xs and todo[(x + same, y)] == c:
            same += 1
        inc, up = 0, c
        while x + inc in xs and todo[(x + inc, y)] == up:
            inc, up = inc + 1, next_code(up)
        if inc >= 2 and inc > same:
            cmds.append((y * COLS + x, 3, c, inc, None))
            n = inc
        elif same >= 2:
            cmds.append((y * COLS + x, 1, c, same, None))
            n = same
        else:
            cmds.append((y * COLS + x, 0, c, 1, None))
            n = 1
        done.update(range(x, x + n))
    return cmds


def list_bytes(cmds):
    return sum(3 if kind else 2 for _, kind, _, _, _ in cmds)


def encode_drawlist(cells):
    """cells: {(x, y): code} -> bytes, the shorter of two ways. See decode in game.asm."""
    return min((encode_drawlist_by(cells, span) for span in (False, True)), key=len)


def encode_drawlist_by(cells, span):
    todo = dict(cells)
    cmds = []
    if span:
        # vertical runs of a code that has no neighbour of its own on its row, passing
        # over other cells (redrawn after it, by their rows' commands, which start later)
        alone = lambda x, y, c: todo.get((x - 1, y)) != c and todo.get((x + 1, y)) != c
        for x in range(COLS):
            y = 0
            while y < ROWS:
                c = todo.get((x, y))
                if c is None or not alone(x, y, c):
                    y += 1
                    continue
                n = last = count = 0
                while (x, y + n) in todo:
                    if todo[(x, y + n)] == c:
                        if not alone(x, y + n, c):
                            break
                        last, count = n + 1, count + 1
                    n += 1
                if count < 2:
                    y += 1
                    continue
                cmds.append((y * COLS + x, 2, c, last, None))
                for i in range(last):
                    if todo[(x, y + i)] == c:
                        del todo[(x, y + i)]
                y += last
    # vertical runs of 3+ (ladders, ropes)
    for (x, y), c in sorted(cells.items(), key=lambda k: (k[0][1], k[0][0])):
        if (x, y) not in todo or (x, y - 1) in todo and todo[(x, y - 1)] == c:
            continue
        n = 0
        while todo.get((x, y + n)) == c:
            n += 1
        if n >= 2:
            cmds.append((y * COLS + x, 2, c, n, None))
            for i in range(n):
                del todo[(x, y + i)]
    for y in range(ROWS):
        x = 0
        while x < COLS:
            if (x, y) not in todo:
                x += 1
                continue
            end = x                      # a stretch of cells to draw, unbroken
            while (end, y) in todo:
                end += 1
            xs = list(range(x, end))
            best = row_runs(xs, todo, y)
            # or: one run of a code from its first cell to its last, and the other
            # cells inside it drawn over it afterwards (they start later)
            for c in {todo[(q, y)] for q in xs}:
                at = [q for q in xs if todo[(q, y)] == c]
                a, b = at[0], at[-1] + 1
                if b - a >= 3:
                    over = [(y * COLS + a, 1, c, b - a, None)] + row_runs([q for q in xs if not (a <= q < b and todo[(q, y)] == c)], todo, y)
                    if list_bytes(over) < list_bytes(best):
                        best = over
            # or the same with a run of alternating girders
            at = [q for q in xs if todo[(q, y)] in (1, 2)]
            if at:
                a, b, c = at[0], at[-1] + 1, todo[(at[0], y)]
                under = lambda q: a <= q < b and todo[(q, y)] == (c if (q - a) % 2 == 0 else 3 - c)
                over = [(y * COLS + a, 3, c, b - a, None)] + row_runs([q for q in xs if not under(q)], todo, y)
                if list_bytes(over) < list_bytes(best):
                    best = over
            cmds += best
            x = end
    cmds.sort(key=lambda t: (t[0], -t[3]))   # a run before what's drawn over it
    out, pos = [], 0
    for start, kind, c, n, c2 in cmds:
        while start - pos > 31:           # long gap: step forward by drawing the cell there now
            pos += 31
            out += [cells.get((pos % COLS, pos // COLS), 0), 1 << 5 | 31]
        out += [kind << 6 | c, (n if n < 8 else 0) << 5 | start - pos]
        if n >= 8:
            out.append(n)
        pos = start
    out.append(0xFF)
    return out


def decode_drawlist(data):
    cells, i, pos = {}, 0, 0
    while data[i] != 0xFF:
        kind, c = data[i] >> 6, data[i] & 63
        pos += data[i + 1] & 31
        n, c2, i = data[i + 1] >> 5, None, i + 2
        if not n:
            n, i = data[i], i + 1
        p, cur = pos, c
        for _ in range(n):
            cells[(p % COLS, p // COLS)] = cur
            if kind == 3:
                cur = next_code(cur)
            p += COLS if kind == 2 else 1
    return {k: v for k, v in cells.items() if v}


# The jump (the editor's Gameplay tab): "rise" is lines up each frame, "hang" the frames
# at the top, and the way down mirrors the rise. "every": he moves a fat pixel
# every that many frames, walking, climbing and across in a jump (2 = every other).
DEFAULT_JUMP = {"rise": [2, 2] + [1] * 8, "hang": 4, "every": 2}


def jump_spec(doc):
    j = doc.get("jump", DEFAULT_JUMP)
    if isinstance(j, list):     # older files: the whole curve, lines down a frame (or [dy, dx])
        dys = [t[0] if isinstance(t, list) else t for t in j]
        rise = []
        while dys and dys[0] < 0:
            rise.append(-dys.pop(0))
        hang = 0
        while dys and dys[0] == 0:
            dys.pop(0)
            hang += 1
        j = {"rise": rise, "hang": hang, "every": 2}
    rise, hang, every = j.get("rise"), j.get("hang", 0), j.get("every", 2)
    if (not isinstance(rise, list) or not 1 <= len(rise) <= 32 or any(not isinstance(v, int) or not 1 <= v <= 8 for v in rise)
            or not isinstance(hang, int) or not 0 <= hang <= 32 or not isinstance(every, (int, float)) or not 1 <= every <= 8):
        fail("bad jump in screens.json (rise: 1-32 steps of 1-8 lines, hang: 0-32 frames, every: 1-8)")
    return rise, hang, every


def jump_table(doc):
    rise, hang, every = jump_spec(doc)
    curve = [-v for v in rise] + [0] * hang + rise[::-1]
    return ["; the jump, lines down a frame, from screens.json (see jump_tab in game.asm)",
            f"; rise {rise}, hang {hang}, then the rise mirrored"] + \
        [f"        !byte {dy & 255:3}             ; tick {i:2}: {dy}" for i, dy in enumerate(curve)] + \
        ["        !byte $80               ; end"]


def move_speed(every):
    """Added to an 8-bit sum every frame; it moves on the frames that carries: 256 / every."""
    return min(255, round(256 / every))


DEFAULT_MAXFALL = 21     # lines of drop that kill (the editor's Gameplay tab)


def max_fall(doc):
    v = doc.get("maxfall", DEFAULT_MAXFALL)
    if not isinstance(v, int) or not 1 <= v <= 200:
        fail("bad maxfall in screens.json (1-200 lines)")
    return v


# Hazards (the editor's Gameplay tab): "every N frames" they move a step, on the
# 1st, 2nd and 3rd-and-later times round the four screens.
SPEED_GROUPS = ("barrel", "fire", "belt", "spring")    # game.asm G_BARREL, G_FIRE, G_BELT, G_SPRING
DEFAULT_SPEEDS = {"barrel": [2, 1, 1], "fire": [4, 2, 2], "belt": [4, 2, 2], "spring": [2, 1, 1]}


# A barrel at a ladder down takes it this often (percent): "aimed" per lap when
# Jumpman is above it or behind it the way it rolls, "base" otherwise.
DEFAULT_LADDER = {"base": 25, "aimed": [50, 50, 75]}


def chance(pc):
    """rnd gives 1-255; the game takes the ladder when rnd < this."""
    return min(255, round(pc * 255 / 100))


def ladder_spec(doc):
    lad = {**DEFAULT_LADDER, **doc.get("ladder", {})}
    base, aimed = lad["base"], lad["aimed"]
    if (not isinstance(base, (int, float)) or not 0 <= base <= 100 or not isinstance(aimed, list) or len(aimed) != 3
            or any(not isinstance(v, (int, float)) or not 0 <= v <= 100 for v in aimed)):
        fail("bad ladder chances in screens.json (base and three laps, 0-100 percent)")
    return base, aimed


def speed_table(doc):
    sp = {**DEFAULT_SPEEDS, **doc.get("speeds", {})}
    base, aimed = ladder_spec(doc)
    every = jump_spec(doc)[2]
    rows = []
    for lap in range(3):
        for g in SPEED_GROUPS:
            v = sp[g]
            if not isinstance(v, list) or len(v) != 3 or any(not isinstance(e, (int, float)) or not 1 <= e <= 8 for e in v):
                fail(f"bad speeds for {g} in screens.json (three laps, every 1-8 frames)")
            rows.append(move_speed(v[lap]))
        rows.append(move_speed(every))              # G_JM: the same every lap
        rows.append(chance(aimed[lap]))             # G_LAD
    return rows + [chance(base)]


TITLE_TEXT = [(x, 23) for x in range(5, 15)]    # where the game prints PRESS FIRE


def ape_offset(s, name, ape):
    """Where the game's draw_ape puts this screen's (first) ape."""
    if not s["apes"]:
        fail(f"{name} needs an ape: the game draws one on every screen")
    a = s["apes"][0]
    if (a["id"], a["f"]) != (ape["id"], ape["f"]):
        fail(f"{name}'s ape must be the same ape, the same way round, as screen 1's")
    pos = a["y"] * COLS + a["x"]
    if not 0 <= pos <= 255:
        fail(f"{name}'s ape is too low: his top left cell must be in the first 256")
    return pos


def without_ape(cells, s, apes):
    """The cells a draw list has to cover: draw_ape does the screen's first ape."""
    his = {(x, y) for x, y, _, _ in ape_cells(s["apes"][0], apes[s["apes"][0]["id"]])}
    return {p: c for p, c in cells.items() if p not in his}


def title_list(title, tiles, code_of, apes, ape_code):
    """The title screen's draw list. It can only use characters the game screens already have."""
    if title is None:
        return [0xFF]
    cells = {}
    for i, v in enumerate(title["cells"]):
        if not v or tiles[v & 63]["name"].lower() == SPAWN:
            continue
        if v & 192:
            fail("the title has a flipped tile; the game can't show those")
        if v & 63 not in code_of:
            fail(f"the title uses tile {tiles[v & 63]['name']}, which no game screen uses; "
                 "every character is spoken for, so the title can only reuse game tiles")
        cells[(i % COLS, i // COLS)] = code_of[v & 63]
    for a in title["apes"]:
        for x, y, key, px in ape_cells(a, apes[a["id"]]):
            if key not in ape_code:
                fail("the title's ape isn't one of the game screens' apes (same ape, same way round)")
            cells[(x, y)] = ape_code[key]
    hidden = [p for p in TITLE_TEXT if p in cells]
    if hidden:
        print(f"note: PRESS FIRE covers title cells {hidden}")
    cells = without_ape(cells, title, apes)
    dl = encode_drawlist(cells)
    if decode_drawlist(dl) != cells:
        fail("title: draw list round trip failed")
    return dl


# Fireballs on a screen at once (the editor's Gameplay tab); by default one on the
# elevator screen (it has the spring) and two elsewhere.
DEFAULT_FIRES = [2, 2, 1, 2]
NOBJ = 10        # game.asm: 0 Jumpman, 1 hammer, the rest hazards and cars


def fire_counts(doc):
    v = doc.get("fires", DEFAULT_FIRES)
    if not isinstance(v, list) or len(v) != 4 or any(not isinstance(n, int) or not 0 <= n <= 8 for n in v):
        fail("bad fires in screens.json (four screens, 0-8 each)")
    return v


def main():
    doc = json.load(open(os.path.join(ROOT, "screens.json"), encoding="utf-8"))
    if (doc["cols"], doc["rows"]) != (COLS, ROWS):
        fail("screens.json is not 20x24")
    tiles = {int(k): v for k, v in doc["tiles"].items()}
    for t in tiles.values():   # same defaults as the editor, for files saved before behaviours existed
        t.setdefault("kind", KIND_BY_NAME.get(t["name"].lower(), "decor"))
    by_name = {t["name"].lower(): i for i, t in tiles.items()}
    apes = load_apes()
    screens = doc["screens"]
    for s in screens:
        s["cells"] = [v for row in s["cells"] for v in row]
    title = screens[4] if len(screens) > 4 else None    # the fifth: the title, shown once at power-on
    screens = screens[:4]
    border, aux = screens[0]["border"], screens[0]["aux"]
    for i, s in enumerate(screens + [title] if title else screens):
        if (s["border"], s["aux"]) != (border, aux):
            fail(f"{'the title' if i == 4 else f'screen {i + 1}'} has a different border/aux; tile glyphs are shared, so all must match")

    # ---- character set
    glyphs = [([0] * 8, 0, 0, "blank")]                       # (bytes, colour, kind, label)
    heart = by_name.get(HEART)
    if heart is None:
        fail("no tile named Heart")
    used = sorted({v & 63 for s in screens for v in s["cells"] if v and tiles[v & 63]["name"].lower() != SPAWN}
                  | {heart})
    if any(v & 192 for s in screens for v in s["cells"] if v):
        fail("flipped tiles on screens aren't supported by the game yet")
    code_of = {}
    for tid in used:
        t = tiles[tid]
        data, col = encode(px_list(t["px"]), t["hires"], border, aux, t["name"])
        kind = t.get("kind", "decor")
        if kind not in KINDS:
            fail(f"tile {t['name']} has unknown behaviour {kind}")
        code_of[tid] = len(glyphs)
        glyphs.append((data, col, KINDS.index(kind), t["name"]))
    ape_code = {}
    for s in screens:
        for a in s["apes"]:
            for x, y, key, px in ape_cells(a, apes[a["id"]]):
                if key not in ape_code:
                    data, col = encode(px, False, border, aux, apes[a["id"]]["name"])
                    ape_code[key] = len(glyphs)
                    glyphs.append((data, col, KINDS.index("hazard"), apes[a["id"]]["name"]))   # touching him kills
    # One ape, drawn by the game's draw_ape on every screen and on the height screen
    if not screens[0]["apes"]:
        fail("screen 1 needs an ape")
    the_ape = screens[0]["apes"][0]
    ape_pos = [ape_offset(s, "the title" if i == 4 else f"screen {i + 1}", the_ape)
               for i, s in enumerate(screens + [title] if title else screens)]
    if not title:
        ape_pos.append(ape_pos[0])
    ape_dl = encode_drawlist({(x, y): ape_code[key] for x, y, key, _ in
                              ape_cells({**the_ape, "x": 0, "y": 0}, apes[the_ape["id"]])})
    dyn_base = len(glyphs)
    if dyn_base > 32:
        fail(f"{dyn_base} static chars; the sprite code assumes at most 32")
    if 64 - dyn_base < 16:
        fail(f"only {64 - dyn_base} char codes left for sprites")

    # ---- sprites
    sprites = []
    for label, name, fx in SPRITES:
        if name.lower() in by_name:
            t = tiles[by_name[name.lower()]]
        elif name.lower() in PLACEHOLDER:
            print(f"note: no tile named {name}; using placeholder art (draw one in the editor)")
            t = {"px": PLACEHOLDER[name.lower()], "hires": False}
        else:
            fail(f"no tile named {name} for sprite {label}")
        px = px_list(t["px"])
        if t["hires"]:
            fail(f"sprite tile {name} must be multicolour")
        data, col = encode(flip_x(px) if fx else px, False, border, aux, name)
        sprites.append((label, data, col))

    # ---- screens
    recs = []
    for si, s in enumerate(screens):
        grid, starts = {}, []
        for i, v in enumerate(s["cells"]):
            if v and tiles[v & 63]["name"].lower() == SPAWN:
                starts.append((i % COLS, i // COLS))
            elif v:
                grid[(i % COLS, i // COLS)] = v & 63
        if len(starts) != 1:
            fail(f"screen {si + 1} needs exactly one {SPAWN} tile to mark the start ({len(starts)} found)")
        start = starts[0]
        kind_at = lambda x, y: tiles[grid[(x, y)]].get("kind", "decor") if (x, y) in grid else None
        name_at = lambda x, y: tiles[grid[(x, y)]]["name"].lower() if (x, y) in grid else None
        cells = {p: code_of[t] for p, t in grid.items()}
        for a in s["apes"]:
            for x, y, key, px in ape_cells(a, apes[a["id"]]):
                cells[(x, y)] = ape_code[key]
        for p in HUD_POS:
            if p in cells:
                fail(f"screen {si + 1}: cell {p} is under the score/bonus/lives display")
        listed = without_ape(cells, s, apes)
        dl = encode_drawlist(listed)
        if decode_drawlist(dl) != listed:
            fail(f"screen {si + 1}: draw list round trip failed")
        belts, x = [], 0
        for y in range(ROWS):
            x = 0
            while x < COLS:
                if kind_at(x, y) == "conveyor":
                    x0 = x
                    while kind_at(x, y) == "conveyor":
                        x += 1
                    belts.append((y, x0, x - 1))
                else:
                    x += 1
        ropes = []
        for x in range(COLS):
            y = 0
            while y < ROWS:
                if name_at(x, y) == "rope":
                    y0 = y
                    while name_at(x, y) == "rope":
                        y += 1
                    # an elevator rope: 8+ long, a floor at both ends
                    if y - y0 >= 8 and kind_at(x, y0 - 1) == "floor" and kind_at(x, y) == "floor":
                        ropes.append((x, y0, y - 1))
                else:
                    y += 1
        rivets = sum(1 for p in grid if kind_at(*p) == "rivet")
        drum = [p for p in grid if name_at(*p) == "oil drum"]
        barrels = not belts and not ropes and not rivets and bool(drum) and bool(s["apes"])
        fires = sorted(p for p in grid if name_at(*p) == "fireball")
        if barrels:
            dx, dy = min(drum, key=lambda p: p[1] * 100 - p[0])
            spawn = [((dx + 1) * 4, dy * 8)] * 2
        elif fires and not ropes:
            spawn = [(x * 4, y * 8) for x, y in fires[:2]] * (2 if len(fires) == 1 else 1)
        else:   # the two places to stand that are farthest from Jumpman's start
            ape_area = {(x, y) for a in s["apes"] for x, y, _, _ in ape_cells_of(a)}
            stand = [(x, y) for (x, y) in grid if kind_at(x, y) in ("floor", "conveyor") and y > 0
                     and kind_at(x, y - 1) in (None, "decor", "ladder") and (x, y - 1) not in ape_area
                     and (x, y - 1) not in HUD_POS and y - 1 > max((p[1] for p in ape_area), default=0)]
            far = sorted(stand, key=lambda p: -(abs(p[0] - start[0]) + 2 * abs(p[1] - 1 - start[1])))
            first = far[0]
            second = next((p for p in far if abs(p[0] - first[0]) >= 4), first)
            spawn = [(x * 4, (y - 1) * 8) for x, y in (first, second)]
        if si + 1 in FIRE_START:
            fx, fy = FIRE_START[si + 1]
            if kind_at(fx, fy + 1) not in ("floor", "conveyor", "rivet"):
                fail(f"screen {si + 1}: no floor under the fireball start {fx},{fy}")
            spawn = [(fx * 4, fy * 8)] * 2
        # new_fire: entry 0 when Jumpman is on the left half, so put the right-hand point first
        spawn = sorted(spawn, key=lambda p: -p[0])
        if si + 1 in FIRE_ENDS:
            ex, ey = FIRE_ENDS[si + 1]
            for m in range(4):
                for fx, fy in ((ex + m, ey + 4 * m), (COLS - 1 - ex - m, ey + 4 * m)):
                    if kind_at(fx, fy + 1) not in ("floor", "conveyor", "rivet"):
                        fail(f"screen {si + 1}: no floor under the fireball start {fx},{fy}")
            spawn = [(ex * 4, ey * 8), ((COLS - 1 - ex) * 4, ey * 8)]
        # new_fire keeps one point a screen, and mirrors it on screens 2 and 4
        (ax, ay), (bx, by_) = spawn
        if by_ != ay or bx != ((COLS - 1) * 4 - ax if si & 1 else ax):
            fail(f"screen {si + 1}: the fireball starts must be "
                 + ("mirror images on the same row" if si & 1 else "the same cell"))
        if kind_at(start[0], start[1] + 1) not in ("floor", "conveyor", "rivet"):
            fail(f"screen {si + 1}: no floor under the start position")
        goal = [p for p in grid if kind_at(*p) == "goal"]
        if len(goal) != 1:
            fail(f"screen {si + 1} needs exactly one goal (Pauline) tile")
        gx, gy = goal[0]
        if gy < 1 or gx > COLS - 2 or (gx + 1, gy - 1) in cells:
            fail(f"screen {si + 1}: no room for the heart at Pauline's top right")
        goal_y = gy * 8 + 1                     # up at Pauline's height
        full = [y for y in range(ROWS) if all(kind_at(x, y) == "conveyor" for x in range(COLS))]
        if full:                                # conveyors: standing on the top full-width belt row will do
            goal_y = max(goal_y, (full[0] - 1) * 8 + 1)
        ape = s["apes"][0] if s["apes"] else {"x": 0, "y": 0}
        hammer = any(kind_at(*p) == "hammer" for p in grid)
        flags = (1 if barrels else 0) | (2 if belts else 0) | (4 if ropes else 0) | (8 if rivets else 0) \
            | (16 if hammer else 0)
        # Elevator screens get a spring, from the ape's right, on the floor he stands on.
        spring_x = spring_y = 0
        if ropes:
            if not s["apes"]:
                fail(f"screen {si + 1}: the spring needs an ape to come from")
            a = s["apes"][0]
            w, h = apes[a["id"]]["w"], apes[a["id"]]["h"]
            for dx in range(SPRING_SPREAD // 4 + 2):   # it starts up to SPRING_SPREAD fat pixels along
                if kind_at(a["x"] + w + dx, a["y"] + h) not in ("floor", "conveyor", "rivet"):
                    fail(f"screen {si + 1}: the spring starts up to {SPRING_SPREAD} fat pixels right of the ape; "
                         f"it needs floor under cells {a['x'] + w}-{a['x'] + w + SPRING_SPREAD // 4 + 1}")
            spring_x, spring_y = (a["x"] + w) * 4, (a["y"] + h - 1) * 8
        ext = None
        if si + 1 in EXTEND_LADDERS:
            tops = EXTEND_LADDERS[si + 1]
            if si != 1 or not belts:
                fail("extending ladders work on screen 2, the belt screen, only")
            for lx, ly in tops:
                if kind_at(lx, ly) != "ladder" or kind_at(lx, ly - 1) not in ("floor", "conveyor"):
                    fail(f"screen {si + 1}: the extending ladder top {lx},{ly} must be a ladder under a floor")
                if ly * COLS + lx > 255:
                    fail(f"screen {si + 1}: the extending ladder top {lx},{ly} must be in the top {255 // COLS} rows")
            if len(tops) != 2 or tops[0][1] != tops[1][1] or cells[tops[0]] != cells[tops[1]]:
                fail(f"screen {si + 1}: the two extending ladder tops must be the same tile on the same row")
            ext = dict(a=tops[0][1] * COLS + tops[0][0], b=tops[1][1] * COLS + tops[1][0], code=cells[tops[0]], row=tops[0][1])
        recs.append(dict(ext=ext, paul_x=gx * 4, fires=fire_counts(doc)[si], jm_cells=6 if hammer else 4, spring_x=spring_x, spring_y=spring_y,
                         dl=dl, flags=flags, rivets=rivets, belts=belts, ropes=ropes, spawn=spawn,
                         start_x=start[0] * 4, start_y=start[1] * 8, goal_y=goal_y,
                         heart=0x1E00 + (gy - 1) * COLS + gx + 1,
                         ape_x=(ape["x"] + 3) * 4, ape_y=(ape["y"] + 2) * 8))
    def only(key, what):
        found = [(i, r) for i, r in enumerate(recs) if r[key]]
        if len(found) > 1:
            fail(f"only one {what} screen is supported")
        return found[0] if found else (None, None)
    _, bs = only("belts", "conveyor")
    _, rs = only("ropes", "elevator")
    _, vs = only("rivets", "rivet")
    bi, brec = None, None
    for i, r in enumerate(recs):
        if r["flags"] & 1:
            if brec:
                fail("only one barrel screen is supported")
            bi, brec = i, r
    belts = bs["belts"] if bs else []
    # Sprite chars a frame: hazards keep to rows or columns (2 cells), the spring hops
    # diagonally (4), as does a barrel falling off a floor's end (one at a
    # time is allowed for; without the hammer out there's room for two); Jumpman takes
    # 4, 6 with the hammer.
    half = (64 - dyn_base) // 2
    for i, r in enumerate(recs):
        f = r["flags"]
        cells = 2 * (r["fires"] + (3 if f & 1 else 0) + (4 if f & 2 else 0)
                     + (2 * len(r["ropes"]) if f & 4 else 0)) + (4 if f & 4 else 2 if f & 1 else 0) + r["jm_cells"]
        slots = r["fires"] + (3 if f & 1 else 0) + (4 if f & 2 else 0) + (2 * len(r["ropes"]) + 1 if f & 4 else 0)
        if slots > NOBJ - 2:
            fail(f"screen {i + 1} can need {slots} hazard slots; there are {NOBJ - 2} (fewer fireballs in the Gameplay tab)")
        if cells > half:
            fail(f"screen {i + 1} can need {cells} sprite chars a frame; there are {half} "
                 f"(fewer fireballs in the Gameplay tab: each takes 2)")
    ropes = rs["ropes"] if rs else []
    if len(belts) > 8 or len(ropes) > 2:
        fail("at most 8 belts and 2 elevator ropes")
    cars = []   # (x, y, dir, top, bottom): two per rope, the first rope going up
    for i, (x, y0, y1) in enumerate(ropes):
        for y in (y0 * 8, (y0 + y1) // 2 * 8):
            cars.append((x * 4, y, 0xFF if i == 0 else 1, y0 * 8, y1 * 8))
    top = min(range(len(belts)), key=lambda i: belts[i][0]) if belts else 0
    others = [i for i in range(len(belts)) if i != top] or [0]
    pie_belt = (others * 4)[:4]

    # ---- write
    os.makedirs(os.path.join(ROOT, "gen"), exist_ok=True)
    head = "; generated by tools/build_data.py from screens.json - do not edit"
    by = lambda v: "!byte " + ",".join("$%02x" % b for b in v)
    springs = [r for r in recs if r["ropes"]]
    if len(springs) > 1:
        fail("only one screen can have elevators: the game keeps one spring start")
    ext = next((r["ext"] for r in recs if r["ext"]), None)
    consts = [head, f"EXT_LADDERS = {1 if ext else 0}"]
    if ext:   # Jumpman touching the floor over them (y in EXT_LO..EXT_HI-1) can always climb up
        consts += [f"LAD_A = {ext['a']}", f"LAD_B = {ext['b']}", f"LAD_CODE = {ext['code']}", f"LAD_COL = {glyphs[ext['code']][1]}",
                   f"EXT_LO = {(ext['row'] - 1) * 8 - 7}", f"EXT_HI = {ext['row'] * 8}"]
    consts += [f"SPRING_X = {springs[0]['spring_x'] if springs else 0}", f"SPRING_Y = {springs[0]['spring_y'] if springs else 0}",
              f"DYN_BASE = {dyn_base}", f"APE_W = {apes[the_ape['id']]['w']}", f"APE_H = {apes[the_ape['id']]['h']}", f"BORDER = {border}", f"AUX = {aux}", f"MAXFALL = {max_fall(doc)}", 
              f"NBELTS = {len(belts)}", f"NCARS = {len(cars)}", f"NRIVETS = {vs['rivets'] if vs else 0}",
              f"BAR_X = {brec['ape_x'] if brec else 0}", f"BAR_Y = {brec['ape_y'] if brec else 0}",
              f"HEART = {code_of[heart]}", f"HEART_COL = {glyphs[code_of[heart]][1]}"]
    for i, (label, _, _) in enumerate(sprites):
        consts.append(f"{label} = {i}")
    L = [head, "code_info  ; behaviour << 4 | colour RAM"]
    L += [by([k << 4 | c for _, c, k, _ in glyphs[i:i + 16]]) for i in range(0, dyn_base, 16)]
    L += ["spr_data"] + [by(d) + f"   ; {lab}" for lab, d, _ in sprites]
    L += ["spr_col", by([c for _, _, c in sprites])]
    T = [head]
    for key in ("flags", "start_x", "start_y", "goal_y", "fires"):
        T += [f"scr_{key}", by([r[key] for r in recs])]
    if any(r["heart"] >> 8 != 0x1E for r in recs):
        fail("Pauline must be in the top half of the screen (the heart's address is assumed to be $1Exx)")
    T += ["scr_heart_lo", by([r["heart"] & 255 for r in recs])]
    L, T = T, L
    L += ["scr_spawn_x", by([r["spawn"][0][0] - r["spawn"][0][1] // 8 & 255 for r in recs]) + "   ; less y / 8: see new_fire"]
    L += ["scr_spawn_y", by([r["spawn"][0][1] for r in recs])]
    L += ["scr_dl_lo", "!byte " + ",".join(f"<dl{i}" for i in range(4))]
    L += ["!if DEBUG = 0 { !byte <title_dl }"]    # the title, set up as a fifth screen
    L += ["scr_dl_hi", "!byte " + ",".join(f">dl{i}" for i in range(4))]
    L += ["!if DEBUG = 0 { !byte >title_dl }"]    # the title, set up as a fifth screen
    L += ["scr_ape", by(ape_pos[:4]), f"!if DEBUG = 0 {{ !byte {ape_pos[4]} }}"]
    T[1:1] = ["ape_dl", by(ape_dl)]     # first in page 3: high_dl in game.asm runs on into it
    L += ["belt_y", by([(y - 1) * 8 for y, _, _ in belts] or [0]),
          "belt_c0", by([x0 for _, x0, _ in belts] or [0]),
          "belt_c1", by([x1 for _, _, x1 in belts] or [0]),
          "belt_flip", by([0 if i % 2 == 0 else 0xFE for i in range(len(belts))] or [0]),
          "pie_belt", by(pie_belt)]
    for j, name in enumerate(("car_x", "car_y", "car_dir")):
        T += [name, by([c[j] for c in cars] or [0])]     # page 3
    if len({(c[3], c[4]) for c in cars}) > 1:
        fail("the elevator ropes must all run between the same two rows (the game keeps one top and one bottom)")
    consts += [f"CAR_TOP = {cars[0][3] if cars else 0}", f"CAR_BOT = {cars[0][4] if cars else 0}"]
    L += ["spd_tab", by(speed_table(doc)) + "   ; per lap: barrels, fireballs, belts, spring, Jumpman, ladder when aimed; then the base ladder chance"]
    L += ["scr_paul_x", by([r["paul_x"] for r in recs])]   # he turns to her when the screen is won
    lists = [head] + [f"dl{i}  " + by(r["dl"]) for i, r in enumerate(recs)]
    title_dl = title_list(title, tiles, code_of, apes, ape_code)
    title_lines = [head, "title_dl " + by(title_dl)]
    chars = [head] + [by(d) + f"   ; {i} {lab}" for i, (d, _, _, lab) in enumerate(glyphs)]
    for name, lines in (("data.a", T), ("tables.a", L), ("consts.a", consts), ("lists.a", lists),
                        ("chars.a", chars), ("jump.a", jump_table(doc)),
                        ("title.a", title_lines)):
        with open(os.path.join(ROOT, "gen", name), "w", encoding="ascii", newline="\n") as f:
            f.write("\n".join(lines) + "\n")
    print(f"chars {dyn_base} static, {64 - dyn_base} for sprites; draw lists "
          + "/".join(str(len(r["dl"])) for r in recs) + f" = {sum(len(r['dl']) for r in recs)} bytes; title {len(title_dl)}")
    for i, r in enumerate(recs):
        print(f"  screen {i + 1}: flags {r['flags']}, rivets {r['rivets']}, belts {len(r['belts'])}, ropes {len(r['ropes'])}, spawn {r['spawn']}")


if __name__ == "__main__":
    main()
