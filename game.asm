; VicApe3k - unexpanded VIC-20, PAL. ACME 0.97.
; build.bat: python tools/build_data.py, then acme -f cbm -o vicape3k.prg game.asm
;
; Image $1001-$1FFF, packed by tools/pack.py; the packed file starts at $1001:
;   $101D  the game (code and tables), up to $1BFF
;   $1C00  static characters: blank, the tiles on the screens, the ape
;   after  start-up code, overwritten by sprite characters once the game runs
;   then   blocks staged up to $1FFF, mostly in screen RAM, copied by init to page 3
;          (tables), page 2 (setup_screen) and page 1 (decode, apply_pending)
; A plain load can't work: BASIC writes READY and RUN over screen RAM.
; Screen $1E00 (20x24), colour RAM $9600. HUD digits are codes 128+, which the
; VIC fetches from the character ROM. Interrupts stay off; the KERNAL is unused.

!cpu 6502
!ifndef DEBUG { DEBUG = 0 }
!ifndef START { START = 0 }
!ifndef STOPAT { STOPAT = 0 }
!source "gen/consts.a"

SCREEN  = $1e00
COLOUR  = $9600
CHARS   = $1c00
CDIFF   = (>COLOUR) - (>SCREEN)
RASTER  = 133                   ; $9004 value just below the 24th row
NOBJ    = 10                    ; 0 Jumpman, 1 hammer, 2.. hazards and elevator cars
; MAXFALL, the lines of drop that kill: gen/consts.a (the editor's Gameplay tab)
DXLATE = 3                      ; frames into a jump that a direction pressed late still sets it
FLOOR_Y = 176                   ; Jumpman's y on the bottom floor
HUD_0   = $b0                   ; '0' in the character ROM
HUD_L   = $8c                   ; 'L'

; object types; from T_HAM up the type is also the sprite number
T_JM = 1
SPAWN_WAIT = 100                ; frames before a screen's first barrel, pie, spring and fireball
T_HAM = 2
T_BARREL = 3
T_FIRE = 4
T_PIE = 5
T_CAR = 6
T_SPRING = 7
!if SPR_HAMD & 1 = 0 | SPR_HAMD_L != SPR_HAMD + 1 { !error "the hammer-down sprites must be odd, then even" }
!if SPR_JM != 0 | SPR_JM_L != 1 | SPR_JM_B != 8 | SPR_JM_B_L != 9 { !error "Jumpman's running sprites must be 0, 1, 8, 9" }
!if SPR_CLIMB & 1 | SPR_CLIMB_L != SPR_CLIMB + 1 { !error "the climbing sprites must be even, then odd" }
!if SPR_HAM != T_HAM | SPR_CAR != T_CAR | SPR_SPRING != T_SPRING { !error "sprite order in build_data.py does not match the types" }

K_FLOOR = 1
K_CONV = 2
K_RIVET = 3
K_LADDER = 4
K_HAZARD = 5
K_HAMMER = 6
K_ITEM = 7
K_GOAL = 8

; joy's bits: see read_joy. Left, right and fire have two each, the joystick's and the
; keyboard's; either will do.
!if DEBUG {                     ; the test scripts' own
J_UP = $04
J_DOWN = $08
J_LEFT = $10
J_FIRE = $20
J_RIGHT = $80
} else {
J_UP = $08
J_DOWN = $10
J_LEFT = $22
J_FIRE = $41
J_RIGHT = $84
}

JS_WALK = 0
JS_CLIMB = 1
JS_JUMP = 2
JS_FALL = 3

GS_DIE = 1
GS_WIN = 2
GS_OVER = 3

SFX_JUMP = 0                    ; (jm_walk: txa); die and win share their game-state numbers
SFX_DIE = 1
SFX_WIN = 2
SFX_PICK = 3
SFX_SMASH = 4
SFX_SCORE = 5

; ---------- zero page ----------
; Speeds (the editor's Gameplay tab): each group adds its speed for this lap
; to a sum every frame, and moves on the frames the sum carries.
G_BARREL = 0                    ; barrels
G_FIRE = 1                      ; fireballs
G_BELT = 2                      ; belts: pies, and Jumpman riding one
G_SPRING = 3                    ; the spring
G_JM = 4                        ; Jumpman: walking, climbing, across in a jump
G_LAD = 5                       ; not a speed: a barrel's chance of a ladder, when it's aimed at him
G_N = 6                         ; bytes a lap: a row of spd_tab (the base chance follows the 3 rows)
hacc = $c0                      ; the sums
hmv = hacc + G_N                ; bit 7 set on the frames that group moves
macc = hacc + G_JM
mvok = hmv + G_JM
jy0 = hmv + G_N                 ; Jumpman's y when he took off
t0 = $02
t1 = $34
t2 = $1a
t3 = $05
t4 = $06
ptr = $08
cptr = $0a
gp = $0c
gp2 = $0e
src = $10
dl = $12
pos = $14
dbg_i = $16
loop = $17                      ; G_JM + G_N x the lap (0-2): this lap's row of spd_tab
dbg_cnt = $18
dbg_joy = $19
shift = $1e
cx = $1b
cy = $1c
sy = $1d
vpart = $04
hpart = $1f                     ; 0 or 8: br and mr follow bl and ml
dcol = $20
flip = $21
roff = $22
cmd = $23
newc = cmd                      ; draw_cell: the cell's char, stored once it's built (decode's, free then)
curcode = $26
len = $27
frame = $28
seed = $29
joy = $2a
jnew = $2c
scrn = $2d
lives = $2e
score = $2f                     ; 2 bytes BCD, in tens
sv = $31
sfx_reg = $32
sfx_val = $33
sfx_step = $03
sfx_len = $35
cur = $36
bdirg = $37                     ; belts: 0 or $fe
dbg_draw = $f0                  ; debug builds: raster time after drawing, and after the frame
dbg_all = $f1
dbg_f = $f2                     ; 2: frames since power-on
bl = $38                        ; sprite rows shifted: left byte
br = $40                        ; right byte
ml = $48                        ; masks
mr = $50
nslot = $07                     ; next free sprite char

CLR = $58                       ; cleared for each screen, up to CLR_END
otype = CLR
ox = otype + NOBJ               ; x in fat pixels, 0..76
oy = ox + NOBJ                  ; y in lines
ospr = oy + NOBJ                ; sprite number, bit 7 = upside down
odir = ospr + NOBJ              ; $01 / $ff
ost = odir + NOBJ               ; state
osc = ost + NOBJ                ; already scored for jumping it
setlo = osc + NOBJ              ; sprite chars in use this frame: setlo..sethi-1
sethi = setlo + 1
prevlo = sethi + 1              ; and the ones drawn last frame: prevlo..prevend-1
prevend = prevlo + 1
pend_n = prevend + 1
pend_lo = pend_n + 1            ; 4
pend_hi = pend_lo + 4           ; 4
gstate = pend_hi + 4
gtimer = gstate + 1
jstate = gtimer + 1
jt = jstate + 1
jdx = jt + 1
fallen = jdx + 1
face = fallen + 1
hamt = face + 1
supk = hamt + 1
rivpos = supk + 1               ; 2
rivleft = rivpos + 2
spawnt = rivleft + 1
fbt = spawnt + 1
sprt = fbt + 1                  ; frames to the next spring
beltt = sprt + 1
bonus = beltt + 1               ; BCD, in tens
bontick = bonus + 1
flags = bontick + 1
CLR_END = flags + 1
!if CLR_END > hacc { !error "zero page overflow" }

HALF = (64 - DYN_BASE) / 2      ; sprite chars per frame; even and odd frames use the two halves
; Jumpman and the hammer are drawn first, so they always get theirs.
; build_data.py checks each screen's worst case.
SET_A = DYN_BASE
SET_B = DYN_BASE + HALF
slot_lo = $0200 - DYN_BASE      ; by sprite char code: the screen cell it is on,
slot_hi = slot_lo + 64 - DYN_BASE
slot_under = slot_hi + 64 - DYN_BASE    ; and the char and colour it covers
slot_col = slot_under + 64 - DYN_BASE
!if slot_col + 64 > $0300 { !error "page 2 overflow" }
rowlo = $0100                   ; 24, low in the stack page
rowhi = $0118
P1 = $0130                      ; code copied to the stack page, up to the stack
P1_TOP = $01e0                  ; the stack keeps the 32 bytes above (no interrupts run)
P2 = slot_col + 64              ; code copied to page 2, after the sprite slot arrays; the
                                ; page 3 block follows straight on (LOW)

; ---------- start ----------
; No BASIC stub: the packed file has its own (tools/unpack.asm), and jumps to init.
; It unpacks downwards from $1FFF, over the packed data, and the last of that is just
; above the stub: the gap keeps the game clear of it until it has been read.
; tools/pack.py checks that this is enough, and says if it could be smaller.
PACK_GAP = 28
* = $1001 + PACK_GAP

!zone main
new_game
        lda #0
        sta score
        sta score+1
!if START { lda #START }
        sta scrn
        lda #G_JM               ; the first lap's speeds: spd_tab row 0, read backwards
        sta loop
        lda #3
        sta lives
; How high he's got: an ape for each screen up to this one, stacked, with its height.
; Shown before each new screen, but not again after losing a life.
next_screen
        jsr clear_screen        ; (leaves X = 0: the place in high_txt)
        lda scrn
        sta t1
        lda #HIGH_POS
.ape    sta sv
        tay
-       lda high_txt,x
        sta SCREEN + HIGH_SKIP + 20 + APE_W + 1,y   ; beside his middle row
        iny
        inx
        txa
        and #3
        bne -
        stx cur
        lda sv
        ldx #<high_dl
        jsr draw_from           ; (leaves C set)
        lda sv
        sbc #APE_H * 20         ; the next one stands on his head
        ldx cur
        dec t1
        bpl .ape
        lda #HIGH_NOTES         ; and a jingle while they're up
.note   tax
        ldy high_tune-1,x       ; the pitch, and how long it lasts:
        sty $900c               ; Y x 128 x 5 cycles, 0.12-0.13 s
-       dex
        bne -
        dey
        dey
        bne -
        sbc #1                  ; (C still set)
        bne .note
start_screen
        jsr setup_screen
!ifdef JMX {                    ; test builds: start somewhere else
        lda #JMX
        sta ox
        lda #JMY
        sta oy
}
main_loop                       ; a frame's work always outlasts this raster line
-       lda $9004
        cmp #RASTER
        bne -
frame_start
!if DEBUG {
        jsr dbg_count
}
        jsr apply_pending
!ifndef CHECK {                 ; (test builds need the room)
        jsr draw_hud
}
        jsr draw_all
        jsr clean_old
!ifdef TIMING {
        ldx #dbg_draw - dbg_draw
        jsr dbg_time
}
        jsr read_joy
        jsr sound_tick
        inc frame
        lda gstate
        bne .ended
        jsr tick_bonus
        ldy loop                ; this lap's speeds, G_JM down to G_BARREL
        ldx #G_JM
-       lda hacc,x
        clc
        adc spd_tab,y
        sta hacc,x
        ror hmv,x               ; the carry: this group moves this frame
        dey
        dex
        bpl -
        jsr update_objects      ; the cars before Jumpman: he keeps level with the one he's on
        jsr update_jumpman
        jsr spawn
        jsr collide
!ifdef TIMING {
        ldx #dbg_all - dbg_draw
        jsr dbg_time
}
        jmp main_loop
.ended  cmp #GS_OVER
        beq .over
        dec gtimer
        bne main_loop
        cmp #GS_WIN
        beq .won
        dec lives               ; (3 at most: BCD and binary agree)
        bne start_screen
        lda #GS_OVER
        sta gstate
        ldx #NOBJ-1             ; clear the board of sprites
        lda #0
-       sta otype,x
        dex
        bpl -
.tomain jmp main_loop
.won    lda bonus
        jsr add_score
        inc scrn
        lda scrn
        and #3
        sta scrn
        bne +
        lda loop                ; the next lap's row of speeds, up to the third
        cmp #G_JM + 2 * G_N
        bcs +
        adc #G_N
        sta loop
+       jmp next_screen
.over   ldx #9                  ; every frame, after clean_old has put cells back
-       lda over_txt,x
        sta SCREEN + OVER_POS,x
        lda #1                  ; white, hi-res
        sta COLOUR + OVER_POS,x
        dex
        bpl -
        lda jnew
        and #J_FIRE
        beq .tomain
        jmp new_game

HIGH_SKIP = 4 * 30              ; cells high_dl steps on before it draws the ape
HIGH_POS = 18 * 20 + 6 - HIGH_SKIP      ; the bottom ape's top left cell, less that: a byte for all four
!if HIGH_POS > 252 | HIGH_POS < 3 * APE_H * 20 { !error "the stack of apes doesn't fit the height screen" }

OVER_POS = 11 * 20 + 5          ; row 11, centred
over_txt !scrxor $80, "game  over"      ; codes 128+: the VIC's character ROM

!zone rnd
rnd     lda seed
        asl
        bcc +
        eor #$1d
+       sta seed
        clc                     ; the carry left by asl always matched bit 0, so
        rts                     ; "and #n / adc" only ever gave even sums

; ---------- HUD ----------
!zone hud
!ifndef CHECK {
draw_hud
        ldx #0
        lda score+1
        jsr put_bcd
        lda score
        jsr put_bcd
        lda #HUD_0
        sta SCREEN,x
        sta SCREEN+19
        ldx #17
        lda bonus
        jsr put_bcd
        lda #HUD_L
        sta SCREEN+37
        ldx #38
        lda lives
put_bcd pha
        lsr
        lsr
        lsr
        lsr
        jsr +
        pla
        and #$0f
+       ora #HUD_0
        sta SCREEN,x
        inx
        rts
}

; A = BCD tens to add. Keeps X.
add_score
        sed
        clc
        adc score
        sta score
        lda score+1
        adc #0
        sta score+1
        cld
.r      rts

tick_bonus
        dec bontick
        bne .r
        lda #100
        sta bontick
        sed
        lda bonus
        sec
        sbc #1
        sta bonus
        cld
        bne .r
        jmp die

; ---------- software sprites ----------
; Each frame draws into one half of the sprite chars while the other half, last
; frame's, is still on screen. A cell flips from old char to new with one store,
; and only cells no sprite covers any more go back to what they covered.

; Put back the cells of last frame's chars that this frame didn't take over,
; then swap halves.
!zone clean
clean_old
        ldx prevlo
-       cpx prevend
        bcs .swap
        lda slot_lo,x
        sta ptr
        lda slot_hi,x
        sta ptr+1
        ldy #0
        txa
        cmp (ptr),y
        bne +
        lda slot_under,x
        sta (ptr),y
        lda ptr+1
        clc
        adc #CDIFF
        sta ptr+1
        lda slot_col,x
        sta (ptr),y
+       inx
        bne -
.swap   lda nslot
        sta prevend
        lda setlo
        sta prevlo
        eor #SET_A XOR SET_B
start_set
        sta setlo
        sta nslot
        clc
        adc #HALF
        sta sethi
        rts

!zone drawall
draw_all
        ldx #0                  ; Jumpman first and the cars soon after, before the beam gets
-       lda otype,x             ; to them: a cell he shares with a car is on screen with only
                                ; one of them in it until the other is drawn
        beq +
        stx cur
!ifdef CHECK {                  ; test builds: note a hazard off both grids (3 cells or more)
        cpx #2
        bcc ++
        lda ox,x
        and #3
        beq ++
        lda oy,x
        and #7
        beq ++
        inc $f9                 ; how many times
        stx $f5                 ; the last one
++
}
        jsr draw_obj
        ldx cur
+       inx
        cpx #NOBJ
        bcc -
        rts

!zone drawobj
draw_obj
        lda ospr,x
        sta flip
        and #$7f
        tay
        lda spr_col,y
        sta dcol
        tya
        asl
        asl
        asl
        adc #<spr_data
        sta src
        lda #>spr_data
        adc #0
        sta src+1
        lda ox,x
        and #3
        asl
        sta shift
        lda ox,x
        lsr
        lsr
        sta cx
        lda oy,x
        and #7
        sta sy
        lda oy,x
        lsr
        lsr
        lsr
        sta cy
        ldx #7                  ; shift the 8 rows and their masks
.row    txa
        bit flip
        bpl +
        eor #7
+       tay
        lda (src),y
        sta bl,x
        lsr                     ; mask: both bits of each fat pixel that isn't 0
        ora bl,x
        and #$55
        sta ml,x
        asl
        ora ml,x
        sta ml,x
        lda #0
        sta br,x
        sta mr,x
        ldy shift
        beq +
-       lsr bl,x
        ror br,x
        lsr ml,x
        ror mr,x
        dey
        bne -
+       dex
        bpl .row
        inx                     ; X = 0
        stx vpart
.v      lda #0
        sta hpart
.h      jsr draw_cell
        lda shift
        beq +
        lda hpart
        bne +
        lda #8
        sta hpart
        bne .h
+       lda sy
        beq +
        lda vpart
        bne +
        inc vpart
        bne .v
+
draw_ret
        rts

; One cell of the sprite: take a free char (copying what was there) or reuse
; the one another sprite took this frame, then mask and OR the rows in.
!zone drawcell
draw_cell
        lda cy
        clc
        adc vpart
        cmp #24
        bcs draw_ret
        tay
        lda hpart
        lsr
        lsr
        lsr                     ; (C clear)
        adc cx
        cmp #20
        bcs draw_ret
        adc rowlo,y
        sta ptr
        sta cptr
        lda rowhi,y
        adc #>SCREEN
        sta ptr+1
        adc #CDIFF
        sta cptr+1
        ldy #0
        lda (ptr),y
        cmp setlo
        bcc +
        cmp sethi
        bcc .have               ; another sprite took this cell already this frame
+       ldx nslot
        cpx sethi
        bcs draw_ret            ; out of chars: this cell goes undrawn
        jsr is_slot
        bcc +
        tay                     ; last frame's sprite: take over what it covered
        lda slot_col,y
        sta slot_col,x
        lda slot_under,y
        bcs ++
+       pha
        lda (cptr),y
        sta slot_col,x
        pla
++      sta slot_under,x
        lda ptr
        sta slot_lo,x
        lda ptr+1
        sta slot_hi,x
        inc nslot
        stx newc                ; on screen only once it's built: until then it holds an old frame's art
        lda slot_under,x        ; a static char, so in the first page (gp2+1 = >CHARS)
        asl
        asl
        asl
        sta gp2
        txa
        jsr glyph_ptr
        ldy #7
-       lda (gp2),y
        sta (gp),y
        dey
        bpl -
        bmi .comb
.have   sta newc
        jsr glyph_ptr
.comb   lda vpart
        beq +
        lda #8
+       sec
        sbc sy
        sta roff
        ldy #0
.rl     tya
        clc
        adc roff
        cmp #8
        bcs .sk
        ora hpart               ; the right half's rows are 8 on
        tax
        lda ml,x
        eor #$ff
        and (gp),y
        ora bl,x
        sta (gp),y
.sk     iny
        cpy #8
        bne .rl
        ldy #0                  ; now show it, so the beam never catches it half drawn
        lda dcol
        sta (cptr),y
        lda newc
        sta (ptr),y
        rts

; A = char code -> gp = its bitmap. Keeps X.
glyph_ptr
        asl
        asl
        asl                     ; codes are under 64: C = bit 8 of code * 8
        sta gp
        lda #>CHARS
        adc #0
        sta gp+1
        rts

; ---------- map queries ----------
!zone cellkind
; X = object, A = y in lines -> the same for the cell in its middle column;
; row_below: 8 lines further down, and t3 = that line
row_below
        clc
        adc #8
        sta t3
row_kind
        lsr
        lsr
        lsr
        tay
        jsr center_col          ; keeps Y; then on into cell_kind
; A = column, Y = row -> A = behaviour of the cell underneath any sprite, ptr = its
; screen address. Off the map reads as nothing. Keeps X.
cell_kind
        cpy #24
        bcs .none
        cmp #20
        bcs .none
        adc rowlo,y
        sta ptr
        lda rowhi,y
        adc #>SCREEN
        sta ptr+1
        ldy #0
        lda (ptr),y
        bmi .none
        jsr is_slot
        bcc +
        tay
        lda slot_under,y
+       tay
        lda code_info,y
        lsr
        lsr
        lsr
        lsr
        rts
.none   lda #0
        rts

; X = object. A = column under its middle. Keeps Y.
center_col
        lda ox,x
        clc
        adc #2
        lsr
        lsr
        rts

; X = object. C set when standing on floor, belt or rivet (supk = which), under
; its middle; sup_col: under column A.
!zone supported
supported
        lda oy,x
        and #7
        bne cant
        lda oy,x
        jsr row_below
        sta supk
        cmp #K_LADDER
        bcs cant
        cmp #K_FLOOR
        rts

; The same under its left edge (supported looks at ox + 2).
sup_left
        dec ox,x
        dec ox,x
        jsr supported
        inc ox,x                ; inc and dec leave C alone
        inc ox,x
        rts

; X = object. C set when it can climb up / down from where it is.
!zone ladders
can_up  lda oy,x
        beq cant                ; top of the screen
!if EXT_LADDERS {
        ldy scrn                ; screen 2: touching the floor over the extending
        dey                     ; ladders, he can always climb on up, in or out
        bne +
        cmp #EXT_HI
        bcs +
        cmp #EXT_LO
        bcs .yes
+
}
        clc
        sbc #0                  ; the line above (not off the top: leaves C set)
        bcs +
can_down
        lda oy,x
+       jsr row_below
        cmp #K_LADDER
        beq .yes
        bcs cant
        cmp #K_FLOOR            ; a floor with a ladder under it: climb through
        bcc cant
        lda t3
        adc #7                  ; (C set)
        jsr row_kind
        cmp #K_LADDER
        beq .yes
cant    clc
.yes    rts                     ; (C set by the compare)

; X = object: a step the way it's going, as move_x.
step_on lda odir,x
; X = object, A = step. Moves it unless that leaves 0..76; C set if it didn't.
move_x  clc
        adc ox,x
        cmp #77
        bcs +
        sta ox,x
+       rts

; A = $01 right, $ff left, 0 neither, from joy. Keeps X.
joy_dx  ldy #0
        lda joy
        and #J_RIGHT
        beq +
        iny
+       lda joy
        and #J_LEFT
        beq +
        dey
+       tya
        rts

; X = object on a belt -> A = belt direction, 0 if none.
!zone belts
belt_dir
        jsr center_col
        sta t2
        ldy #NBELTS-1
-       lda oy,x
        cmp belt_y,y
        bne +
        lda t2
        cmp belt_c0,y
        bcc +
        lda belt_c1,y
        cmp t2
        bcc +
belt_y_dir                      ; Y = belt -> A = its direction
        lda bdirg
        eor belt_flip,y
        ora #1
        rts
+       dey
        bpl -
        lda #0
        rts

; ---------- Jumpman ----------
!zone jumpman
update_jumpman
        jsr .state
        ldx #0
        lda hamt                ; the hammer: 200 x 2 frames
        beq .touch
        lda frame
        lsr
        bcc +
        dec hamt
        bne +
        stx otype+1             ; X = 0
        beq .touch
+       lda #T_HAM
        sta otype+1
        sta ospr+1
        lda oy
        sta oy+1
        lda ox
        sta ox+1
        lda frame               ; raised over his head, then down in front
        and #16
        beq +
        lda oy
        sec
        sbc #8
        sta oy+1
        bcs .touch              ; (he's never above line 8)
+       lda face
        lsr                     ; C = facing left
        lda #SPR_HAMD           ; SPR_HAMD_L = SPR_HAMD + 1
        adc #0
        sta ospr+1
        lsr                     ; SPR_HAMD is odd: C = facing right
        lda #$fc
        bcc +
        lda #3                  ; (and C)
+       adc ox
        sta ox+1
.touch  lda oy                  ; what is Jumpman's middle touching?
        clc
        adc #4
        jsr row_kind
        cmp #K_HAZARD
        bne +
        jmp die
+       cmp #K_HAMMER
        bne +
        lda #200
        sta hamt
        bne .take
+       cmp #K_ITEM
        bne +
        lda #$03                ; 30
        jsr add_score
.take   jsr remove_cell
        lda #SFX_PICK
        jmp sfx
+       ldy scrn                ; up at Pauline's height?
        lda oy
        cmp scr_goal_y,y
        bcs .r
        jmp win
.r      rts

jm_climb
        lda joy                 ; stick level: back to walking if he's on a floor
        and #J_UP | J_DOWN      ; (a touch of up or down by a ladder shouldn't
        beq .chk                ; leave him stuck in the climb pose)
        bit mvok
        bpl .cr
        and #J_UP
        beq .dn
        jsr can_up
        bcc .cr
        dec oy
        bcs .anim
.dn     jsr can_down
        bcc .cr
        inc oy
.anim   lda oy
        lsr
        lsr
        and #1
        ora #SPR_CLIMB          ; and its mirror, every 4 lines
        sta ospr
.chk    jsr supported           ; a step that lands him on a floor ends the climb
        bcc .cr
        lda #JS_WALK
        sta jstate
.cr     rts

.state  ldx #0
        lda jstate
        bne +
        jmp jm_walk
+       cmp #JS_JUMP
        bcc jm_climb
        beq jm_jump
jm_fall lda #2                  ; 2 lines a frame, as the jump's way down
        sta t4
        bne .down

land    lda fallen
        cmp #MAXFALL
        bcs .dead
        lda flags               ; the elevator screen's bottom floor kills too
        and #4
        beq +
        lda oy
        cmp #FLOOR_Y
        bne +
.dead   jmp die
+       lda #0
        sta jstate
        ldy #NOBJ-1             ; everything can be jumped for points again
-       sta osc,y
        dey
        bpl -
        rts

jm_jump lda jy0                 ; the floor he took off from: a rivet he passes over
        jsr rivet_track         ; pops once he's past it, as one he walks off does
        lda jdx                 ; straight up so far: a direction pressed just
        bne +                   ; after fire still counts
        lda jt
        cmp #DXLATE
        bcs +
        jsr joy_dx
        jsr set_jdx
+       ldy jt
        lda jump_tab,y
        cmp #$80
        beq .fall
        inc jt
        sta t4                  ; lines down this frame
        bit mvok                ; across on the frames he walks on
        bpl +
        lda jdx
        jsr move_x
+       lda t4
        bmi .up
        beq .r2
.down   inc oy                  ; down a line at a time: off a lift he isn't on a
        inc fallen              ; floor's line (a multiple of 8), and a bigger
        jsr jm_support          ; step could pass it
        bcs land
        dec t4
        bne .down
.r2     rts
.up     clc
        adc oy
        sta oy
        rts

; A = jump direction ($01, $ff, or 0 for straight up); he turns to face it.
set_jdx sta jdx
        beq +
set_face                        ; A = $01 / $ff: face that way
        asl                     ; left sets C
        lda #0
        rol
        sta face
        sta ospr                ; SPR_JM / SPR_JM_L
+       rts

jm_walk jsr jm_support
        bcs +
        stx fallen              ; X = 0 (jm_support)
.fall   lda #JS_FALL
        sta jstate
        rts
+       jsr rivet_here
        lda supk
        cmp #K_CONV
        bne +
        bit hmv + G_BELT        ; frames it carries him: running against it stands still
        bpl +
        jsr belt_dir
        jsr move_x
+       lda hamt
        bne .horiz
        lda jnew
        and #J_FIRE
        beq .nofire
        lda #JS_JUMP
        sta jstate
        stx jt                  ; X = 0
        stx fallen
        lda oy
        sta jy0
        lda face                ; not mid-stride
        sta ospr
        jsr joy_dx
        jsr set_jdx
        txa                     ; SFX_JUMP (X = 0)
        jmp sfx
.nofire jsr center_col          ; near enough a ladder to climb? t4 = its x
        asl
        asl
        sta t4
        sbc ox                  ; (C clear: one less)
        clc
        adc #2
        cmp #3
        bcs .horiz
        lda joy
        and #J_UP
        beq +
        jsr can_up
        bcs .climb
+       lda joy
        and #J_DOWN
        beq .horiz
        jsr can_down
        bcc .horiz
.climb  lda #JS_CLIMB
        sta jstate
        lda #SPR_CLIMB
        sta ospr
        lda t4
        sta ox
        jmp rivet_here          ; the snap can take him off a rivet: pop it now,
                                ; as climbing doesn't track them
.horiz  bit mvok
        bpl .r3
        jsr joy_dx
        beq .still
        pha
        jsr set_face
        pla
        jsr move_x
        lda ox                  ; running: Jumpman B every other 2 fat pixels
        and #2
        asl
        asl                     ; 2 -> 8, SPR_JM_B
        ora face                ; SPR_JM / SPR_JM_L / SPR_JM_B / SPR_JM_B_L
        sta ospr
        rts
.still  lda face
        sta ospr
.r3     rts

; C set when Jumpman stands on something: the map, or an elevator car. A car
; carried into the top pulley crushes him.
!zone jmsup
jm_support                      ; X = 0 (only Jumpman's code calls it)
        jsr sup_left            ; on the map if either edge is: fat pixel 0
        bcs .r
        inc ox                  ; or fat pixel 3
        jsr supported
        dec ox
        bcs .r
        lda flags
        and #4
        beq .r
        ldy #NCARS+1
.l      lda ox,y
        sec
        sbc ox
        clc
        adc #2
        cmp #5
        bcs .n
        lda oy,y
        sec
        sbc #8                  ; (cars stay below line 8: C stays set)
        sta t1
        sbc oy
        clc
        adc #1
        cmp #4
        bcs .n
        lda t1
        sta oy
        lda #K_FLOOR
        sta supk
        lda odir,y
        bpl +
        lda #CAR_TOP + 6
        cmp oy,y
        bcs die
+       sec
        rts
.n      dey
        cpy #2
        bcs .l
        clc
.r      rts

; Rivets pop once Jumpman has walked off them: one counts as walked on when either edge
; of him is over it, and pops when neither is. (No two are side by side: rivpos is one.)
!zone rivets
rivet_here
        lda oy
rivet_track                     ; A = his oy when on the floor to look at. X = 0, kept
        dec ox                  ; fat pixel 0 (row_kind looks at ox + 2)
        dec ox
        jsr row_below
        inc ox
        inc ox
        cmp #K_RIVET
        beq .on
        inc ox                  ; and fat pixel 3
        lda t3
        jsr row_kind
        dec ox
        cmp #K_RIVET
        bne +
.on     lda ptr
        sta rivpos
        lda ptr+1
        sta rivpos+1
        rts
+       lda rivpos+1
        beq .r
        sta ptr+1
        lda rivpos
        sta ptr
        jsr remove_cell         ; keeps X = 0
        stx rivpos+1
        lda #$01                ; 10
        ldy #SFX_SCORE
        jsr score_sfx
        dec rivleft
        bne .r
        jmp win
.r      rts

; Blank the cell at ptr once the sprites are off it (next frame). Keeps X.
remove_cell
        ldy pend_n
        cpy #4
        bcs +
        lda ptr
        sta pend_lo,y
        lda ptr+1
        sta pend_hi,y
        inc pend_n
+       rts

; Both keep X.
die
!ifdef CHECK {
        rts                     ; test builds: Jumpman can't die
}
        lda ospr
        ora #$80
        sta ospr
        lda #GS_DIE
        ldy #100
        bne end_round
win     ldx scrn
        lda scr_paul_x,x        ; turn to face Pauline
        ldy #SPR_JM
        cmp ox
        bcs +
        iny                     ; SPR_JM_L: she's to his left
+       sty face
        sty ospr
        ldy scr_heart_lo,x      ; the heart at Pauline's top right ($1Exx)
        lda #HEART
        sta SCREEN,y
        lda #HEART_COL
        sta COLOUR,y
        lda #GS_WIN
        ldy #75
end_round
        pha
        lda gstate
        bne +
        pla
        sta gstate
        sty gtimer
        ldy #0
        sty otype+1
        jmp sfx
+       pla
        rts

; ---------- hazards and cars ----------
!zone objects
update_objects
        ldx #NOBJ-1
.l      lda otype,x
        cmp #T_BARREL
        bcc .n
        stx cur
        jsr .go
        ldx cur
.n      dex
        cpx #2
        bcs .l
        rts
.go     cmp #T_FIRE
        bcc .bar
        beq upd_fire
        cmp #T_CAR
        bcc upd_pie
        beq upd_car
        jmp upd_spring
.bar    jmp upd_barrel

!zone pie
; Pies ride the belts and drop off the end.
upd_pie bit hmv + G_BELT
        bpl .r
        jsr supported
        bcc kill_obj
        lda supk
        cmp #K_CONV
        bne kill_obj
        jsr belt_dir
        jsr move_x
        bcs kill_obj
.r      rts

kill_obj
        lda #0
        sta otype,x
        rts


; Elevator cars: a step every other frame, back to the other end of the rope
; when they get to the end.
upd_car lda frame
        lsr
        bcs .r
        lda oy,x
        clc
        adc odir,x
        sta oy,x
        ldy odir,x
        bmi .up
        cmp #CAR_BOT + 1
        bcc .r
        lda #CAR_TOP
        bne .set
.up     cmp #CAR_TOP
        bcs .r
        lda #CAR_BOT
.set    sta oy,x
        rts

; Fireballs wander the floors and now and then take a ladder (ost = 1 down, $ff up;
; 2 falling: the lines to move each step).
!zone fire
upd_fire
        bit hmv + G_FIRE
        bpl .r
        lda ost,x
        beq .walk
        clc
        adc oy,x
        sta oy,x
        jsr supported
        bcc .r
        lda #0
        sta ost,x
        rts
.walk   jsr supported           ; nothing under its middle (a rivet gone from under
        bcs +                   ; it): drop, twice as fast as down a ladder
        inc ost,x               ; (floors are on 8-line rows, so 2 at a time can't
        inc ost,x               ; miss one)
        rts
+       lda ox,x
        and #3
        bne .move
        jsr rnd
        and #7
        bne .move
        jsr can_down
        lda #1
        bcs .cl
        jsr can_up
        lda #$ff
        bcc .move
.cl     sta ost,x
        rts
.move   jsr rnd
        cmp #4
        bcc .turn
        lda supk                ; what it's on now
        sta t4
        jsr step_on
        bcs .turn
        jsr supported
        bcc .back
        lda t4                  ; off a belt onto plain floor: screen 2's oil drums.
        cmp #K_CONV             ; Turn back (the other way is fine: they start there)
        bne .r
        eor supk
        beq .r
.back   lda ox,x
        sec
        sbc odir,x
        sta ox,x
.turn
turn    lda odir,x              ; X = object: turn it round
        eor #$fe
        sta odir,x
.r      rts

; Barrels roll along floors, sometimes take a ladder down, and turn round each time
; they come down. Off the end of a floor they keep going across as they fall, a line
; a step faster each step: a 24-line drop takes them 8 fat pixels on, just to the
; edge of the screen. A barrel that rolls into the oil drum lights a fireball.
; ost: 0 rolling, $ff on a ladder, else falling, the lines to drop next step.
!zone barrel
upd_barrel
        bit hmv + G_BARREL
        bpl .r
        ldy ost,x
        beq .roll
        dey                     ; (it counts down past 0)
        sty t4
        bmi .line               ; on a ladder: one line, straight down
        inc ost,x
        jsr step_on             ; (at the edge of the screen it just drops)
.line   inc oy,x                ; a line at a time, so it can't pass a floor
        jsr supported
        bcs .land
        dec t4
        bpl .line
.r      rts
.land   lda #0
        sta ost,x
        beq turn
.roll   lda ox,x
        and #4
        beq +
        lda #$80
+       ora #T_BARREL
        sta ospr,x
        lda ox,x
        and #3
        bne .move               ; between cells: keep rolling, over an edge too
        jsr supported           ; on a cell boundary: off the end, start to fall
        bcc .off
        lda oy,x
        lsr
        lsr
        lsr
        tay
        lda ox,x
        lsr
        lsr                     ; (C clear: it's on a cell boundary)
        adc odir,x
        jsr cell_kind
        cmp #K_FLOOR
        beq .drum
        jsr can_down
        bcc .move
        ldy #3 * G_N - (G_LAD - G_JM)   ; the base chance, after the table
        lda oy                  ; Jumpman above it, or behind it the way it
        cmp oy,x                ; rolls: this lap's chance (the Gameplay tab)
        bcc .aim
        lda ox                  ; (C set)
        sbc ox,x
        eor odir,x
        bpl +
.aim    ldy loop
+       jsr rnd                 ; keeps Y
        cmp spd_tab + G_LAD - G_JM,y
        bcs .move
        dec ost,x
        rts
.off    inc ost,x
.move   jsr step_on
        bcs .kill
        rts
.drum   jsr new_fire
kill_far
.kill   jmp kill_obj

; Springs hop along the floor they start on, a fat pixel a frame, and drop
; straight down through everything when one lands with no floor under it.
!zone spring
upd_spring
        bit hmv + G_SPRING
        bpl .r
        lda ost,x
        bmi .fall
        cmp #12
        bcs .ground
        tay                     ; in the air
        lda spring_dy,y
        clc
        adc oy,x
        sta oy,x
        jsr step_on             ; (always to the right)
        bcs kill_far
        lda #SPR_SPRING
        bne .next
.ground bne .sq                 ; just landed: still a floor under its left
        jsr sup_left            ; fat pixel? (so it drops before reaching the
        bcc .drop               ; ladder at the end of the floor)
.sq     lda #SPR_SPRING_SQ      ; squashed on the ground for 4 frames
.next   sta ospr,x
        inc ost,x
        lda ost,x
        and #15
        sta ost,x
.r      rts
.drop   lda #$80                ; (its sprite is still SPR_SPRING, from the hop)
        sta ost,x
.fall   inc oy,x
        inc oy,x
        lda oy,x
        cmp #184
        bcs kill_far
        rts
; A hop: lines down a frame (up is negative), 12 frames, ending where it began.
spring_dy !byte -3 & $ff, -2 & $ff, -2 & $ff, -1 & $ff, -1 & $ff, 0, 0, 1, 1, 2, 2, 3

; ---------- spawning ----------
; A = type, Y = how many of it may exist -> C set and X = a new object, with
; sprite, direction right, state and score flag set.
!zone alloc
alloc   sta t0
        sty t1
        lda #0
        sta t2
        ldx #NOBJ-1
-       lda otype,x
        bne +
        stx t2
+       cmp t0
        bne +
        dec t1
        beq .full
+       dex
        cpx #2
        bcs -
        ldx t2
        beq .full
        lda t0
        sta otype,x
        sta ospr,x
        lda #1
        sta odir,x
        lda #0
        sta ost,x
        sta osc,x
        sec
        rts
.full   clc
        rts

!zone spawn
spawn   lda flags
        lsr
        bcc .nobar
        dec spawnt
        bne .r
        jsr rnd
        and #63
        adc #80
        sta spawnt
        lda #T_BARREL
        ldy #3
        jsr alloc
        bcc .r
        lda #BAR_X
        sta ox,x
        lda #BAR_Y
        sta oy,x
.r      rts
.nobar  lsr
        bcc .fire
        dec beltt               ; all belts turn round every 256 frames
        bne +
        lda bdirg
        eor #$fe
        sta bdirg
+
!if EXT_LADDERS {
        lda beltt               ; the extending ladders go in at 128 and come
        asl                     ; out again at 0, as the belts turn
        bne +
        lda #0                  ; (blank)
        bcs ++
        lda #LAD_CODE
++      sta SCREEN + LAD_A      ; a sprite on the cell loses it for this frame, and
        sta SCREEN + LAD_B      ; next frame takes in the new cell (clean_old leaves
        lda #LAD_COL            ; a cell alone once it no longer holds its char),
        sta COLOUR + LAD_A      ; colour too
        sta COLOUR + LAD_B
+
}
        dec spawnt
        bne .fire
        lda #70
        sta spawnt
        lda #T_PIE
        ldy #4
        jsr alloc
        bcc .fire
        jsr rnd
        and #3
        tay
        lda pie_belt,y
        tay
        lda belt_y,y
        sta oy,x
        jsr belt_y_dir
        asl
        lda belt_c0,y
        bcc +
        lda belt_c1,y
+       asl
        asl
        sta ox,x
.fire   lda flags               ; elevators: a spring now and then, one at a time
        and #4
        beq .nospr
        dec sprt
        bne .nospr
        jsr rnd
        and #63
        ora #96
        sta sprt
        lda #T_SPRING
        ldy #1
        jsr alloc
        bcc .nospr
        jsr rnd                 ; a few fat pixels along from the ape's right,
        and #7                  ; so it doesn't always fall down the same column
        adc #SPRING_X           ; (rnd clears the carry: 0-7)
        sta ox,x
        lda #SPRING_Y
        sta oy,x
; and a fireball every 256 frames. On screen 4 it starts at the outer end of one of the
; four girders above the bottom one, picked at random: each is 4 rows lower and a cell
; wider. On screens 2 and 4 it starts on the side away from Jumpman. Keeps X.
; scr_spawn_x is less y / 8, which puts screen 4's a cell further out for each girder.
.nospr  dec fbt
        bne .done
new_fire                        ; (barrels light one at the oil drum too)
        stx sv
        ldx scrn
        ldy scr_fires,x         ; how many this screen has at once
        lda #T_FIRE
        jsr alloc
        bcc +
        ldy scrn
        lda scr_spawn_y,y
        cpy #3
        bne ++
        jsr rnd                 ; (keeps Y, clears C)
        and #$60                ; 0-3 girders down, 32 lines each
        adc scr_spawn_y,y
++      sta oy,x
        lsr
        lsr
        lsr                     ; (C clear: y is on a row)
        adc scr_spawn_x,y
        sta ox,x                ; the right-hand point
        tya
        lsr
        bcc +                   ; screens 1 and 3 have just the one
        lda ox
        cmp #38
        bcc +
        lda #76                 ; Jumpman's on the right half: mirror it
        sbc ox,x
        sta ox,x
+       ldx sv
.done   rts

; ---------- collisions ----------
!zone collide
collide ldx #NOBJ-1
.l      lda otype,x
        cmp #T_BARREL
        bcc .n
        cmp #T_CAR
        beq .n
        ldy #0
        jsr overlap
        bcs .miss
        lda hamt
        bne .smash
        jmp die
.miss   lda hamt
        beq .jump
        ldy #1
        jsr overlap
        bcs .n
.smash  jsr kill_obj
        lda #$03                ; 30
        ldy #SFX_SMASH
        bne .pts
.jump   lda jstate              ; jumped over it?
        cmp #JS_JUMP
        bne .n
        lda osc,x
        bne .n
        lda ox,x
        sec
        sbc ox
        clc
        adc #3
        cmp #7
        bcs .n
        lda oy,x
        sec
        sbc oy
        cmp #24
        bcs .n
        inc osc,x
        lda #$01                ; 10
        ldy #SFX_SCORE
.pts    jsr score_sfx
.n      dex
        cpx #2
        bcs .l
        rts

; C clear when objects X and Y overlap.
overlap lda ox,x
        sec
        sbc ox,y
        clc
        adc #2
        cmp #5
        bcs +
        lda oy,x
        sbc oy,y                ; (C clear: one less)
        clc
        adc #6
        cmp #11
+       rts

; ---------- input ----------
!zone joy
read_joy
!if DEBUG {
        lda dbg_cnt
        bne +
.again  ldy dbg_i
        lda dbg_script,y
        beq .hold
        cmp #$ff                ; loop: carry on from the index that follows
        bne .step
        lda dbg_script+1,y
        sta dbg_i
        bcs .again
.step   sta dbg_cnt
        lda dbg_script+1,y
        sta dbg_joy
        iny
        iny
        sty dbg_i
+       dec dbg_cnt
.hold   lda dbg_joy
} else {
; The joystick and the keyboard at once. init holds keyboard columns 0-6 low, so each
; bit of $9121 is a whole row of keys (low = pressed):
;   0 SPACE Q   1 Z A S   2 X D C   3 U Y H   4 J N M   5 L P   6 / ;   7 RETURN, F1-F5
; Shifted up one, the joystick's up and down land on U's and J's rows, left on L's and
; fire on /'s; right (PB7) goes in with RETURN's.
        lda $911f
        asl
        ora #$87
        and $9121
        bit $9120
        bmi +
        and #$7f
+       eor #$ff
}
        tay                     ; jnew: down now, and not last time
        eor joy
        sty joy
        and joy
        sta jnew
        rts

!if DEBUG {
dbg_count
        inc dbg_f               ; the test runner breaks on dbg_stop
        bne +
        inc dbg_f+1
+       lda dbg_f
        cmp #<STOPAT
        bne +
        lda dbg_f+1
        cmp #>STOPAT
        bne +
dbg_stop
        nop
+       rts
}
!ifdef TIMING {
; acme -DDEBUG=1 -DTIMING=1: keep the most raster time (in units of 2 lines, from RASTER) seen at this point.
dbg_time
        lda $9004
        sec
        sbc #RASTER
        bcs +
        adc #156
+       cmp dbg_draw,x
        bcc +
        sta dbg_draw,x
+       rts
}

; ---------- sound ----------
!zone sound
!if DEBUG {
score_sfx
        jmp add_score
sfx
sound_tick
sound_off
        rts
} else {
; A = BCD tens to add, Y = effect. Keeps X.
score_sfx
        jsr add_score
        tya
; A = effect. Keeps X.
sfx     pha
        jsr sound_off
        pla
        tay
        lda sfx_r,y
        sta sfx_reg
        lda sfx_v,y
        sta sfx_val
        lda sfx_s,y
        sta sfx_step
        lda sfx_l,y
        sta sfx_len
        rts

sound_tick
        lda sfx_len
        beq +
        dec sfx_len
        beq sound_off
        ldy sfx_reg
        lda sfx_val
        sta $900a,y
        clc
        adc sfx_step
        sta sfx_val
+       rts

sound_off
        ldy sfx_reg
        lda #0
        sta sfx_len
        sta $900a,y
        rts
}

; ---------- tables ----------
!source "gen/tables.a"
high_tune                       ; backwards: A - E F# A - B . C#, held, and a rest that turns the voice off.
                                ; Under $80 is silence. All even, as Y goes down in twos
        !byte 0, 0, 0, 0, 0, $e0, $e0, $20, $dc, 0, $d8, $d0, $ca, 0, $d8
HIGH_NOTES = * - high_tune
;             jump die  win  pick smash score
sfx_r   !byte 2,   2,   1,   2,   3,    2
sfx_s   !byte 2,   $ff, 1,   1,   $fe,  1
sfx_l   !byte 12,  50,  50,  14,  10,   8
sfx_v   !byte $c0, $f8, $c8, $e0, $e8,  $e8
!source "gen/lists.a"
!if DEBUG {
!source "gen/script.a"
}

!if * > CHARS { !error "the game runs into the character set by ", * - CHARS, " bytes" }
!warn "free below the character set: ", CHARS - *

; ---------- character set, then start-up code in the sprite characters ----------
* = CHARS
!source "gen/chars.a"
!if * != CHARS + DYN_BASE * 8 { !error "character count does not match DYN_BASE" }

!zone init
init    ldx #$ff                ; (interrupts are off already, by tools/unpack.asm, and decimal mode by the KERNAL)
        txs
        lda #$7f
        sta $911e               ; VIA interrupts off (this also stops RESTORE's NMI)
        sta $912e
        sta $9122               ; joystick right (VIA2 PB7) as input
        inx
        txa
        sta $9120               ; keyboard columns 0-6 low, for good: see read_joy
-       sta 0,x                 ; clear zero page
        inx
        bne -
                                ; (VIA1 port A stays as the KERNAL left it: the joystick bits
                                ; are inputs, and PA7, the serial bus's ATN, an output at 0:
                                ; as an input it floats high, ATN holds, and the 1541's motor
                                ; never stops)
-       lda p1_load,x           ; code and tables staged in screen RAM to pages 1, 2 and 3
        sta P1,x                ; (X = 0. Page 1 gets more than its block: what follows
        lda p2_load,x           ; it is the stack, empty, and the sprite slots, unused yet)
        sta P2,x
        lda p2_load + P23_SIZE - 256,x
        sta P2 + P23_SIZE - 256,x
        inx
        bne -
        ldx #15
-       lda vic_init,x
        sta $9000,x
        dex
        bpl -
        inx
-       lda t1                  ; row address tables
        sta rowhi,x
        lda t0
        sta rowlo,x
        clc
        adc #20
        sta t0
        bcc +
        inc t1
+       inx
        cpx #24
        bne -
        sta seed                ; (A = $e0: anything but 0)
        lda #>CHARS
        sta gp2+1
!if DEBUG = 0 {                 ; (test runs go straight in: their scripts never press fire)
; ---------- the title: the editor's fifth screen, shown once. All of this
; becomes sprite characters as soon as the game starts.
        lda #4                  ; set up like a game screen; new_game clears what that leaves
        sta scrn
        jsr setup_screen
.title  lda $9004
        cmp #RASTER
        bne .title
        inc frame
        jsr rnd                 ; however long they wait stirs the dice
        jsr read_joy
        ldx #9
-       lda press_txt,x
        sta SCREEN + PRESS_POS,x
        lda frame               ; flashes: white, then black on black
        and #$20
        beq +
        lda #1
+       sta COLOUR + PRESS_POS,x
        dex
        bpl -
        lda jnew
        and #J_FIRE
        beq .title
}
        jmp new_game

PRESS_POS = 23 * 20 + 5         ; bottom row, centred (TITLE_TEXT in build_data.py)
!if DEBUG = 0 {
press_txt !scrxor $80, "press fire"
!source "gen/title.a"
}

vic_init
        !byte $0e, $24, $94, $30, 0, $ff, 0, 0, 0, 0, 0, 0, 0, 0
        !byte AUX << 4 | $0f, BORDER | $08

; ---------- staged here and on through screen RAM; init copies these down before the screen is cleared ----------
p2_load
!pseudopc P2 {
p2_start
; ---------- screen set-up ----------
!zone setup
clear_screen                    ; and the variables from CLR on. Leaves X = 0
        ldx #240
-       lda #0
        sta SCREEN-1,x
        sta SCREEN+239,x
        lda #1                  ; white: right for the HUD, and blank cells don't care
        sta COLOUR-1,x
        sta COLOUR+239,x
        dex
        bne -
        txa
        ldx #CLR_END-CLR
-       sta CLR-1,x
        dex
        bne -
        rts

setup_screen
        jsr clear_screen        ; (no effect is still sounding: they're shorter than gtimer)
        lda #SET_A
        jsr start_set
        ldx scrn
        lda scr_dl_lo,x
        sta dl
        lda scr_dl_hi,x
        sta dl+1
        lda #NRIVETS
        sta rivleft
        lda #$50                ; 500
        sta bonus
        lda #SPAWN_WAIT         ; the first hazards come a second in
        sta spawnt
        sta fbt
        sta sprt
        lda #T_JM
        sta otype
        lda scr_start_x,x
        sta ox
        lda scr_start_y,x
        sta oy
        lda scr_flags,x
        sta flags
        and #4
        beq setup_done          ; else on into the page 3 block

p2_end
}
P2_SIZE = p2_end - p2_start

LOW = p2_end                    ; page 3's KERNAL vectors are free: the KERNAL is off
low_load
!pseudopc LOW {
low_start
!zone setup_cars                ; the end of setup_screen, which runs on from page 2
setup_cars
        ldx #NCARS-1
-       lda #T_CAR
        sta otype+2,x
        sta ospr+2,x
        lda car_x,x
        sta ox+2,x
        lda car_y,x
        sta oy+2,x
        lda car_dir,x
        sta odir+2,x
        dex
        bpl -
setup_done
        jsr decode              ; in page 1
        ldx scrn
        lda scr_ape,x
; A = screen offset of the ape's top left cell (in the first 256). Leaves C set.
draw_ape
        ldx #<ape_dl
draw_from
        stx dl
        ldx #>ape_dl
        stx dl+1
        jmp decode_at
high_dl !byte 0, $3e, 0, $3e, 0, $3e, 0, $3e    ; the ape HIGH_SKIP cells on: blanks (black!), 30 apart to miss the heights
!source "gen/data.a"                            ; the ape they lead to, then ape_dl, first in data.a
!if ape_dl != high_dl + 8 | >ape_dl != >high_dl { !error "high_dl must run on into ape_dl, in the same page" }
high_txt !scrxor $80, " 25m 50m 75m100m"        ; 4 characters a screen
; The jump, a byte a frame: lines down (negative is up), $80 to end; then
; falling, 2 lines a frame. Across: a fat pixel on the frames he'd walk on.
; Edited in the editor's Gameplay tab (screens.json "jump": the rise, the hang,
; and the build mirrors the rise for the way down).
jump_tab
        !source "gen/jump.a"    ; the editor's Gameplay tab
low_end
}
LOW_SIZE = low_end - low_start
P23_SIZE = P2_SIZE + LOW_SIZE
!if P23_SIZE < 256 | P23_SIZE > 512 { !error "the page 2 and 3 blocks are ", P23_SIZE, " bytes: init copies 256-512" }
!if low_end > $0400 { !error "the page 2 and 3 blocks run ", low_end - $0400, " bytes past $0400" }

p1_load
!pseudopc P1 {
p1_start
; Draw list: [type<<6 | code] [length<<5 | delta from last start], $ff ends.
; Length 0: the length is 8 or more, in a third byte. Delta is 31 at most.
; type 0 one cell, 1 across, 2 down, 3 across counting up from code, but from 2 (Girder
; B) back to 1 (A): alternating girders.
; decode_at: A = the cell to start from. Both leave C set.
!zone decode
decode  lda #0
decode_at
        sta pos
        lda #0
        sta pos+1
.next   ldy #0
        lda (dl),y
        cmp #$ff
        bne +
        rts
+       sta cmd
        and #$3f
        sta curcode
        iny
        lda (dl),y
        pha
        and #$1f
        clc
        adc pos
        sta pos
        sta ptr
        sta cptr
        lda pos+1
        adc #0
        sta pos+1
        adc #>SCREEN
        sta ptr+1
        adc #CDIFF
        sta cptr+1
        pla
        lsr
        lsr
        lsr
        lsr
        lsr
        bne +
        iny
        lda (dl),y
+       sta len
        iny
        tya
        clc
        adc dl
        sta dl
        bcc .cell
        inc dl+1
.cell   ldy #0
        lda curcode
        sta (ptr),y
        tax
        lda code_info,x
        sta (cptr),y
        lda #1
        bit cmd                 ; N and V: the type's two bits
        bpl ++
        bvc +
        inc curcode
        cpx #2                  ; Girder B: back to A, so a run from either alternates
        bne ++
        lsr curcode             ; (3 to 1)
        bvs ++
+       lda #20
++      clc
        adc ptr
        sta ptr
        sta cptr
        bcc +
        inc ptr+1
        inc cptr+1
+       dec len
        bne .cell
        beq .next

; Cells that waited to be blanked (rivets, pick-ups). Under a sprite, blank
; what the sprite covers instead.
!zone pending
apply_pending
        ldx pend_n
        beq .r
-       dex
        lda pend_lo,x
        sta ptr
        lda pend_hi,x
        sta ptr+1
        ldy #0
        lda (ptr),y
        jsr is_slot
        bcc +
        tay
        lda #0
        sta slot_under,y
        beq ++
+       tya
        sta (ptr),y
++      txa
        bne -
        stx pend_n
.r      rts

; A = char code: C set if it is a sprite char. Keeps A, X and Y.
is_slot cmp #64
        bcs +
        cmp #DYN_BASE
        rts
+       clc
        rts

p1_end
}
P1_SIZE = p1_end - p1_start
!if p1_end > P1_TOP { !error "the page 1 code is ", p1_end - P1_TOP, " bytes too big" }

!if * > $2000 { !error "the staged blocks run past screen RAM by ", * - $2000, " bytes: simplify the title screen, or shorten the jump (Gameplay tab: a byte a frame)" }
!warn "free: pages 2-3 ", $0400 - low_end, ", page 1 ", P1_TOP - p1_end, ", staging and the title's draw list ", $2000 - *
