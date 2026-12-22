# VicApe3k

A carpenter in a red cap (that hasn't aged well) vs a big fat ape
(biting the hand?) on a pile of girders; rolling barrels, fireballs,
conveyor belts, elevators, a bouncing girder, rivets.

For the **unexpanded VIC-20**.

| | |
|---|---|
| ![Title screen](shots/title.png) | ![Screen 1: girders and barrels](shots/screen1.png) |
| ![Screen 2: conveyor belts and pies](shots/screen2.png) | ![Screen 3: elevators and the bouncing girder](shots/screen3.png) |
| ![Screen 4: rivets and fireballs](shots/screen4.png) | ![How high he's got: 25M and 50M](shots/height50.png) |

## 3.5K

The VIC-20 boots with 3583 bytes free. VicApe3k fits in that: four screens,
software sprites, sound, and an ape.

How it fits:

- **Packed.** The game is compressed in a ZX0-style format, with a
  134-byte unpacker that runs in zero page. After RUN it unpacks over
  all of $101D–$1FFF, screen memory included.
- **Low memory is fair game.** The KERNAL is switched off once the game starts,
  so the stack page, page 2 and page 3 hold code and tables. Those blocks are
  unpacked into screen RAM first, then copied down before the screen is cleared.
- **Software sprites.** Every moving thing is drawn into spare characters of a
  64-character set, double-buffered between two halves of it so nothing tears.
- **The levels are data.** Screens are stored as compact draw lists, built from
  the layouts in `screens.json`.

## Playing

PAL VIC-20, no expansion, joystick in the control port or keyboard.

| Joystick | Keyboard | |
|---|---|---|
| Left / right | Z / X | run |
| Up / down | U / J | climb a ladder |
| Fire | SPACE | jump; a direction pushed with fire, or just after, sets which way |

On a real machine:

```
LOAD"VICAPE3K",8
RUN
```

In VICE:

```
xvic -pal -memory none -autostart vicape3k.prg
```

`run.bat` builds the game and starts it in VICE. The keys above work
as they are; to use a joystick, set one up in VICE's settings.

## Building

Needs, at these paths (change them in `build.bat`, `run.bat` and `tools/` if
yours differ):

- Python 3, with numpy
- ACME 0.97: `C:\app\acme\acme.exe`
- VICE 3.10: `C:\app\vice3.10\bin\xvic.exe` (for `run.bat` and the tests)

Then:

```
build.bat
```

The build goes in three steps:

1. `tools/build_data.py` turns `screens.json` into the character set, draw
   lists and tables in `gen/`, and checks each screen's sprite budget.
2. ACME assembles `game.asm` into `gen/vicape3k.raw.prg`.
3. `tools/pack.py` packs it, with the unpacker in `tools/unpack.asm`,
   into `vicape3k.prg`.

The packing step is required. The unpacked file can't simply be loaded, because
BASIC writes READY and RUN over the screen memory the game uses for staging.

There's about a byte to spare, so an edit can easily make the game too big;
`tools/pack.py` stops the build if it does. Repeated tiles pack best, and a strip
alternating Girder A and Girder B counts as a single run.

## Editing

Open `editor.html` in Chrome or Edge. It saves straight to `screens.json` in
this folder.

- **Screens:** paint tiles and place the ape. Colours show what the VIC can
  really display. The fifth screen, **Title**, is the title screen. It can
  only use tiles the four game screens already use. Keep the middle of its
  bottom row clear, since PRESS FIRE goes there.
  Every screen, Title included, needs the ape, the same way round, with his
  top left cell in the first 256: one routine draws him everywhere, and stacks
  him up on the 25M/50M/75M/100M screens.
- **Tiles:** draw the 8×8 tiles and sprites, and set what each tile does:
  floor, ladder, conveyor, hazard and so on.
- **Gameplay:** Jumpman's speed, and how fast barrels, fireballs and belts
  go on each lap. The jump is set as a rise, a hang time and a mirrored fall,
  with previews of it over a barrel, across a gap, and onto a step up or down.

A few positions are set in `tools/build_data.py`, not the editor:

- `FIRE_START`: where fireballs start on screen 3.
- `FIRE_ENDS`: where they start on screen 4, at the ends of the four girders
  above the bottom one.
- `EXTEND_LADDERS`: the tops of screen 2's extending ladders.

If you move those floors or ladders, change these to match.

Run `build.bat` after saving.

## Testing

`tools/test_run.py` builds a debug version, plays a scripted input sequence in
VICE, then saves a screenshot and a memory dump. For example:

```
python tools/test_run.py shot.png --screen 2 --frames 100 --script "100:U" --dump mem.bin
```
