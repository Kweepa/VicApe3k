# VicApe3k: plan

A four-screen ape platformer for the **unexpanded VIC-20, PAL (6561) only**, built from the layouts in `screens.json`. Joystick only.

## What the layouts give us

| Screen | Set piece | Static tiles used | Ape |
|---|---|---|---|
| 1 | Barrels: flat girder floors, oil drum with fireball, barrel stack, 2 hammers | 10 | front (3×3) |
| 2 | Conveyors: 3 red belts with ends, central oil drums over the oven, pies (spawned), hammer | 14 | front |
| 3 | Elevators: ropes at x3 and x9 between blue-girder pulleys, broken platforms | 9 | front |
| 4 | Rivets: blue girders, 8 rivets, ropes holding the top deck, 2 hammers | 10 | front |

Each screen has Pauline with a heart above her, and her items: hat, parasol and handbag.

- **Colours:** all four screens use border red and aux yellow, and every tile fits that pair. Blue is the usual own colour; purple is used for the Pauline items, cyan for rivets, white for the hammer. Jumpman, barrels, pies, fireballs and elevators are blue-or-nothing, so sprites over girders rarely clash. The real clashes are the hammer (white) over Jumpman (blue) and sprites over the Pauline items: the sprite's colour wins in that cell.
- **Object size:** every object is one cell (4×8 fat pixels), so a moving object covers at most 2×2 cells.
- **The side ape is no longer placed on any screen.** It stays out of the build (saving 80 B) unless it comes back.

## Decisions

- **HUD** (inside the layouts; rows 0–1 are free in those spots on all four screens):
  - score at the top left, row 0, x0–4
  - bonus at the top right, row 0, x17–19
  - `L03` under the bonus, row 1, x17–19

  HUD glyphs are hi-res white: digits 0–9 and `L`, 11 chars.
- **Score:** 2 bytes of BCD (4 digits) plus a fixed trailing 0, shown as 5 digits, maximum 99990. All points are multiples of 10. BCD means `SED`/`ADC` and nibble printing, with no binary-to-decimal code.
- **Bonus:** 1 byte of BCD (2 digits) plus a fixed trailing 0, shown as 3 digits, maximum 990. It starts at a per-level value (about 500 on the first loop) and drops by 10 every 2 s or so. At 0 Jumpman dies.
- **Lives:** 1 byte of BCD, shown as `L03`.
- **Rules (looser than the arcade):**

  | Event | Points |
  |---|---|
  | Jump a barrel or pie | 100 |
  | Smash with the hammer | 300 |
  | Collect an item | 300 |
  | Pull a rivet | 100 |
  | Finish a screen | remaining bonus |

  The hammer lasts **8 s** (400 frames), with no warning flash before it runs out. With the hammer Jumpman can't jump or climb. A fall taller than about 1½ cells kills.
- **Elevators (screen 3):** one Girder A car per rope, moved as a sprite so it can sit halfway between rows. The x3 car goes up and the x9 car goes down. A car leaving the top or bottom pulley comes back at the other end. Jumpman rides a car by standing on it; being carried into a pulley kills.
- **Conveyors (screen 2):** all three belts reverse every few seconds. Belts carry Jumpman and pies, and pies fall off the belt ends.
- **Rope and Oven:** both are decoration.

## Memory budget (the main constraint)

| Area | Use |
|---|---|
| `$1001-$1BFF` (≈3070 B) | BASIC `SYS` stub, code, all game data |
| `$1C00-$1DFF` (512 B) | 64 user-defined chars (`$9005 = $FF`) |
| `$1E00-$1FDF` (480 B) | screen, 20×24 |
| `$9600` | colour RAM (bit 3 = multicolour) |
| zero page, `$0200-$03FF` (cassette buffer, input buffer) | variables, sprite save-unders. Usable once we run our own IRQ and never return to BASIC |

Rough data estimate:

| Item | Bytes |
|---|---|
| tile glyphs | 184 |
| front ape | 72, plus ~100 for chest-beat and throw frames |
| sprite frames | ~160 |
| HUD glyphs | 88 |
| layouts | ~4 × 80 |

That is about 0.9 KB of data, leaving about 2 KB for code. The build prints bytes free on every build. Anything over budget gets cut (list at the end), rather than spilling into an expansion.

### 64 char slots per screen

Glyphs are loaded per screen.

| Slots | Use |
|---|---|
| ≤ 23 | static tiles and ape cells used by that screen (screen 2 is the largest) |
| 11 | HUD |
| ~30 | dynamic slots for sprites: Jumpman (+ hammer), up to ~6 hazards, 2 elevator cars |

## How it works

- **Background:** the build tool turns each screen into a short draw list: horizontal runs (girder rows alternate A/B), vertical runs (ladders, ropes), plus single cells. It also emits a per-screen glyph table and a tile → colour-RAM table. Multicolour glyph bytes are produced from `px` using that screen's border and aux. If two screens ever disagree on border or aux, the tool emits separate glyph variants. Today they don't.
- **Software sprites:** each object owns dynamic char slots. To draw one, for each covered cell:
  1. Copy the background glyph into a slot.
  2. Mask and OR the shifted sprite into it: 4 horizontal positions per cell (fat pixels), 8 vertical.
  3. Write the slot to screen RAM and the sprite's own colour to colour RAM.

  The codes underneath are kept in a small save-under list and restored in reverse order. Overlapping objects draw into the slot that is already there.
- **Tile behaviour:** this is added to the editor as a per-tile **Behaviour** field, saved in `screens.json`. The kinds are:
  - solid floor: girders, conveyor belt and ends, blue girder
  - ladder
  - rivet
  - pickup: hammer, hat, parasol, handbag
  - goal: Pauline
  - spawner: the oil drum spawns fireballs
  - decoration: rope, oven, heart, barrel stack

  Placed fireballs (screen 2) become live fireballs at the start of the screen. Markers are only added if something can't be read from the tiles; so far that's Jumpman's start (bottom left).
- **Timing:** sync on raster (`$9004`), 50 Hz. Erase, move, then draw, all inside the frame. The build tracks how many raster lines each object type costs.
- **Collision:** game-unit bounding boxes, not pixels. Floors are flat in every layout, so standing means feet on the top row of a solid cell (or on an elevator car).

## Toolchain

- **ACME** (`C:\app\acme\acme.exe`) for the 6502 source.
- **Python** for `tools/build_data.py`: `screens.json` → `gen/data.a`, plus a size report.
- `build.bat` assembles `vicape3k.prg`.
- `run.bat` starts VICE 3.10 `xvic` as an unexpanded PAL machine with autostart.
- **Checks I can run myself:** `xvic` with a cycle limit and an exit screenshot. After each milestone, compare the boot screen with the editor's rendering of the same screen.

## Milestones

1. **Static screens.** Data pipeline, BASIC stub, VIC set-up (20×24, multicolour, border/aux per screen), draw-list decoder, and the HUD with dummy values. A debug key cycles the four screens. Done when screenshots match the editor and the size report works.
2. **Jumpman.** Joystick, walk, climb (only when lined up with a ladder), jump arc table, fall and fall-death, the sprite engine, and tile behaviours in the editor.
3. **Screen 1, barrels.** The ape throws barrels; they roll along floors, drop at ends and sometimes down ladders; the oil drum spawns fireballs; hammers; points. Reaching Pauline clears the screen.
4. **Screen 2, conveyors.** Reversing belts that carry Jumpman and pies, the central oil drums, fireballs.
5. **Screen 3, elevators.** The two cars, riding them, and pulley deaths.
6. **Screen 4, rivets.** Walking over a rivet removes it, with fireballs and hammers. All 8 gone means the ape falls and the loop is complete.
7. **Game loop.**
   - score, bonus countdown and lives
   - death sequence
   - level order: 1-2-3-4, then repeat faster
   - title screen if it fits
8. **Sound.** Three voices plus noise: walk, jump, hammer loop, death, screen cleared.
9. **Fit and polish.** Squeeze to budget and tune speeds.

### If it doesn't fit, cut in this order

1. Title screen.
2. Ape animation frames.
3. Separate climb frames (use flips instead).
4. Belt reversal.
