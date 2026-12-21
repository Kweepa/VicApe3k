; VicApe3k - unexpanded VIC-20, PAL. ACME 0.97.
; build.bat: python tools/build_data.py, then acme -f cbm -o vicape3k.prg game.asm
;
; Image $1001-$1FFF, packed with Exomizer (build.bat), which starts it at $1001:
;   $1004  the game (code and tables), up to $1BFF
;   $1C00  static characters: blank, the tiles on the screens, the ape
;   after  start-up code, overwritten by sprite characters once the game runs
;   $1E00  blocks staged in screen RAM, copied by init to page 3 (tables),
;          page 2 (setup_screen) and page 1 (decode, apply_pending)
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

J_UP = $04
J_DOWN = $08
J_LEFT = $10
J_FIRE = $20
J_RIGHT = $80

JS_WALK = 0
JS_CLIMB = 1
JS_JUMP = 2
JS_FALL = 3

GS_DIE = 1
GS_WIN = 2
GS_OVER = 3

SFX_JUMP = 0                    ; die and win share their game-state numbers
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
t0 = $02
t1 = $03
t2 = $04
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
shift = $1a
cx = $1b
cy = $1c
sy = $1d
vpart = $1e
hpart = $1f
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
joyold = $2b
jnew = $2c
scrn = $2d
lives = $2e
score = $2f                     ; 2 bytes BCD, in tens
sv = $31
sfx_reg = $32
sfx_val = $33
sfx_step = $34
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
; Of those, some are kept for the hammer and Jumpman: 6 with a hammer on the
; screen, 4 without (scr_rsv, less 1). build_data.py checks each screen's worst case.
rsv = $25                       ; this screen's scr_rsv
slim = $24                      ; chars below this may be taken by the object being drawn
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
; No BASIC stub: the packed file has its own, and jumps to init. Exomizer copies
; its crunched data a few bytes ahead of where it decrunches to, and there is no
; RAM below $1001: tools/pack.py checks that this gap is enough.
PACK_GAP = 3
* = $1001 + PACK_GAP

!zone main
new_game
        lda #0
        sta score
        sta score+1
        lda #G_JM               ; the first lap's speeds: spd_tab row 0, read backwards
        sta loop
        lda #START
        sta scrn
        lda #3
        sta lives
start_screen
        jsr setup_screen
        ldx scrn
        lda scr_rsv,x
        sta rsv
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
        jsr update_jumpman
        jsr update_objects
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
        sed
        lda lives
        sec
        sbc #1
        sta lives
        cld
        bne start_screen
        lda #GS_OVER
        sta gstate
        ldx #NOBJ-1             ; clear the board of sprites
        lda #0
-       sta otype,x
        dex
        bpl -
        jmp main_loop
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
+       jmp start_screen
.over   ldx #9                  ; every frame, after clean_old has put cells back
-       lda over_txt,x
        sta SCREEN + OVER_POS,x
        lda #1                  ; white, hi-res
        sta COLOUR + OVER_POS,x
        dex
        bpl -
        lda jnew
        and #J_FIRE
        bne +
        jmp main_loop
+       jmp new_game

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
        rts

tick_bonus
        dec bontick
        bne +
        lda #100
        sta bontick
        sed
        lda bonus
        sec
        sbc #1
        sta bonus
        cld
        bne +
        jmp die
+       rts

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
.swap   lda setlo
        sta prevlo
        lda nslot
        sta prevend
        lda setlo
        eor #SET_A XOR SET_B
start_set
        sta setlo
        sta nslot
        clc
        adc #HALF
        sta sethi
        sbc rsv                 ; C clear: hazards stop rsv + 1 chars short
        sta slim
        rts

!zone drawall
draw_all
        ldx #NOBJ-1             ; Jumpman last, so he wins shared cells
-       cpx #2                  ; the hammer and Jumpman get the chars held back
        bcs +
        lda sethi
        sta slim
+       lda otype,x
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
+       dex
        bpl -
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
        and #$aa
        lsr
        ora bl,x
        sta ml,x
        lda bl,x
        and #$55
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
        lda #0
        sta vpart
.v      lda #0
        sta hpart
.h      jsr draw_cell
        lda shift
        beq +
        lda hpart
        bne +
        inc hpart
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
        lda cx
        clc
        adc hpart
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
        cpx slim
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
        tax
        lda hpart
        bne .rt
        lda ml,x
        eor #$ff
        and (gp),y
        ora bl,x
        sta (gp),y
        jmp .sk
.rt     lda mr,x
        eor #$ff
        and (gp),y
        ora br,x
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
; A = column, Y = row -> A = behaviour of the cell underneath any sprite, ptr = its
; screen address. Off the map reads as nothing. Keeps X.
!zone cellkind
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
        jsr center_col
sup_col pha
        lda oy,x
        and #7
        bne .off
        lda oy,x
        lsr
        lsr
        lsr
        tay
        iny
        pla
        jsr cell_kind
        sta supk
        cmp #K_LADDER
        bcs .no
        cmp #K_FLOOR
        rts
.off    pla
.no     clc
        rts

; X = object. C set when it can climb up / down from where it is.
!zone ladders
can_up  lda oy,x
        beq .no                 ; top of the screen
        clc
        adc #7
        bcc +
can_down
        lda oy,x
        clc
        adc #8
+       lsr
        lsr
        lsr
        sta t3
        jsr center_col
        sta t2
        ldy t3
        jsr cell_kind
        cmp #K_LADDER
        beq .yes
        bcs .no
        cmp #K_FLOOR            ; a floor with a ladder under it: climb through
        bcc .no
        ldy t3
        iny
        lda t2
        jsr cell_kind
        cmp #K_LADDER
        beq .yes
.no     clc
        rts
.yes    sec
        rts

; X = object, A = step. Moves it unless that leaves 0..76; C set if it didn't.
move_x  clc
        adc ox,x
        cmp #77
        bcs +
        sta ox,x
+       rts

; A = $01 right, $ff left, 0 neither, from the joystick. Keeps X.
joy_dx  ldy #0
        lda joy
        bpl +
        iny
+       and #J_LEFT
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
        lda #4
+       clc
        adc ox
        sta ox+1
.touch  lda oy                  ; what is Jumpman's middle touching?
        clc
        adc #4
        lsr
        lsr
        lsr
        tay
        jsr center_col
        jsr cell_kind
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

jm_jump lda jdx                 ; straight up so far: a direction pressed just
        bne +                   ; after fire still counts
        lda jt
        cmp #DXLATE
        bcs +
        jsr joy_dx
        jsr set_jdx
+       ldy jt
        lda jump_tab,y
        cmp #$80
        bne +
        lda #JS_FALL
        sta jstate
        rts
+       inc jt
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
        lda #JS_FALL
        sta jstate
        stx fallen              ; X = 0 (jm_support)
        rts
+       jsr rivet_track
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
        lda face                ; not mid-stride
        sta ospr
        jsr joy_dx
        jsr set_jdx
        lda #SFX_JUMP
        jmp sfx
.nofire jsr center_col          ; near enough a ladder to climb? t4 = its x
        asl
        asl
        sta t4
        sec
        sbc ox
        clc
        adc #1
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
        rts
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
jm_support
        ldx #0
        dec ox                  ; on the map if either edge is: fat pixel 0
        dec ox                  ; (supported looks at ox + 2)
        jsr supported
        inc ox                  ; inc and dec leave C alone
        inc ox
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

; Rivets pop once Jumpman has walked off them.
!zone rivets
rivet_track
        lda supk
        cmp #K_RIVET
        bne +
        lda ptr
        sta rivpos
        lda ptr+1
        sta rivpos+1
        rts
+       lda rivpos+1
        beq .r
        sta ptr+1
        lda rivpos
        sta ptr
        jsr remove_cell
        lda #0
        sta rivpos+1
        lda #$01                ; 10
        jsr add_score
        lda #SFX_SCORE
        jsr sfx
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
        lda scr_heart_lo,x      ; the heart at Pauline's top right ($1Exx)
        tay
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

; Fireballs wander the floors and now and then take a ladder (ost = 1 down, $ff up).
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
.walk   lda ox,x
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
        lda odir,x
        jsr move_x
        bcs .turn
        jsr supported
        bcs .r
        lda ox,x
        sec
        sbc odir,x
        sta ox,x
.turn
turn    lda odir,x              ; X = object: turn it round
        eor #$fe
        sta odir,x
.r      rts

; Barrels roll along floors, drop off the ends, sometimes take a ladder down,
; and turn round each time they come down. A barrel that rolls into the oil
; drum lights a fireball.
!zone barrel
upd_barrel
        bit hmv + G_BARREL
        bpl .r
        lda ost,x
        beq .roll
        inc oy,x
        lda oy,x
        cmp #FLOOR_Y + 1
        bcs .kill
        jsr supported
        bcc .r
        lda #0
        sta ost,x
        beq turn
.r      rts
.roll   lda ox,x
        and #4
        beq +
        lda #$80
+       ora #T_BARREL
        sta ospr,x
        lda ox,x
        and #3
        bne .move               ; between cells: keep rolling, over an edge too
        jsr supported           ; on a cell boundary: off the end, drop straight down
        bcc .down
        lda oy,x
        lsr
        lsr
        lsr
        tay
        lda ox,x
        lsr
        lsr
        clc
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
        bcc .down
.move   lda odir,x
        jsr move_x
        bcs .kill
        rts
.down   inc ost,x
        rts
.drum   jsr new_fire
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
        lda #1
        jsr move_x
        bcs .kill
        lda #SPR_SPRING
        bne .next
.ground bne .sq                 ; just landed: still a floor under its left
        lda ox,x                ; fat pixel? (so it drops before reaching the
        lsr                     ; ladder at the end of the floor)
        lsr
        jsr sup_col
        bcc .drop
.sq     lda #SPR_SPRING_SQ      ; squashed on the ground for 4 frames
.next   sta ospr,x
        inc ost,x
        lda ost,x
        and #15
        sta ost,x
.r      rts
.drop   lda #$80
        sta ost,x
        lda #SPR_SPRING
        sta ospr,x
.fall   lda oy,x
        clc
        adc #2
        sta oy,x
        cmp #184
        bcc .r
.kill   jmp kill_obj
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

; A fireball at one of the screen's two spawn points. Keeps X.
new_fire
        stx sv
        ldx scrn
        ldy scr_fires,x         ; one on the spring's screen, else two
        lda #T_FIRE
        jsr alloc
        bcc +
        lda ox                  ; the side away from Jumpman: entry 0 (on the
        cmp #38                 ; right) if he's on the left half, else entry 1
        lda scrn
        rol
        tay
        lda scr_spawn_x,y
        sta ox,x
        lda scr_spawn_y,y
        sta oy,x
+       ldx sv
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
+       dec spawnt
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
.nospr  dec fbt                 ; and a fireball every 256 frames
        bne .r
        jmp new_fire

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
.pts    jsr add_score           ; keeps X and Y
        tya
        jsr sfx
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
        sec
        sbc oy,y
        clc
        adc #5
        cmp #11
+       rts

; ---------- input ----------
!zone joy
read_joy
        lda joy
        sta joyold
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
        lda $9120
        and #$80
        sta t0
        lda $911f
        and #$3c
        ora t0
        eor #$bc
}
        sta joy
        lda joyold
        eor #$ff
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
sfx
sound_tick
sound_off
        rts
} else {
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
init    sei
        cld
        ldx #LOW_SIZE
-       lda low_load-1,x        ; tables to page 3
        sta LOW-1,x
        dex
        bne -
        dex
        txs
        lda #$7f
        sta $911e               ; VIA interrupts off (this also stops RESTORE's NMI)
        sta $912e
        sta $9122               ; joystick right (VIA2 PB7) as input
        inx
        txa
-       sta 0,x                 ; clear zero page
        sta P2 - $100,x         ; and page 2 below its code (the page 3 block starts in it)
        inx
        bne -
        sta $9113               ; VIA1 port A all input
        ldx #P2_SIZE            ; code staged in screen RAM to pages 2 and 1
-       lda p2_load-1,x
        sta P2-1,x
        dex
        bne -
        ldx #P1_SIZE
-       lda p1_load-1,x
        sta P1-1,x
        dex
        bne -
        ldx #15
-       lda vic_init,x
        sta $9000,x
        dex
        bpl -
        inx
-       lda t0                  ; row address tables
        sta rowlo,x
        lda t1
        sta rowhi,x
        lda t0
        clc
        adc #20
        sta t0
        bcc +
        inc t1
+       inx
        cpx #24
        bne -
        lda #$5a
        sta seed
        lda #>CHARS
        sta gp2+1
!if DEBUG = 0 {                 ; (test runs go straight in: their scripts never press fire)
; ---------- the title: the editor's fifth screen, shown once. All of this
; becomes sprite characters as soon as the game starts.
        ldx #240
-       lda #0
        sta SCREEN-1,x
        sta SCREEN+239,x
        sta COLOUR-1,x
        sta COLOUR+239,x
        dex
        bne -
        lda #<title_dl
        sta dl
        lda #>title_dl
        sta dl+1
        jsr decode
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

!if * > SCREEN { !error "start-up code and the title run past the sprite characters by ", * - SCREEN, " bytes: simplify the title screen" }
!if DEBUG = 0 { !warn "free for the title screen's draw list: ", SCREEN - * }

; ---------- staged in screen RAM; init copies these down before the screen is cleared ----------
* = SCREEN
p2_load
!pseudopc P2 {
p2_start
; ---------- screen set-up ----------
!zone setup
setup_screen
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
        jsr sound_off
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
        jmp decode              ; in page 1
!source "gen/data.a"
;             jump die  win  pick smash score
sfx_r   !byte 2,   3,   1,   2,   3,    2
sfx_v   !byte $c0, $f8, $c8, $e0, $e8,  $e8
sfx_s   !byte 2,   $ff, 1,   1,   $fe,  1
sfx_l   !byte 12,  90,  50,  14,  10,   8

; The jump, a byte a frame: lines down (negative is up), $80 to end; then
; falling, 2 lines a frame. Across: a fat pixel on the frames he'd walk on.
; Edited in the editor's Gameplay tab (screens.json "jump": the rise, the hang,
; and the build mirrors the rise for the way down).
jump_tab
        !source "gen/jump.a"    ; the editor's Gameplay tab
low_end
}
LOW_SIZE = low_end - low_start
!if LOW_SIZE > 255 | LOW_SIZE = 0 { !error "page 3 block is ", LOW_SIZE, " bytes" }
!if low_end > $0400 { !error "the page 2 and 3 blocks run ", low_end - $0400, " bytes past $0400" }

p1_load
!pseudopc P1 {
p1_start
; Draw list: [type<<6 | code] [delta from last start] ([length]), $ff ends.
; type 0 one cell, 1 across, 2 down, 3 across counting up from code.
!zone decode
decode  lda #0
        sta pos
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
        lda #1
        sta len
        lda cmd
        cmp #$40
        bcc +
        iny
        lda (dl),y
        sta len
+       iny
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
        and #$0f
        sta (cptr),y
        lda cmd
        cmp #$c0
        bcc +
        inc curcode
+       and #$c0
        ldx #1
        cmp #$80
        bne +
        ldx #20
+       txa
        clc
        adc ptr
        sta ptr
        sta cptr
        bcc +
        inc ptr+1
        inc cptr+1
+       dec len
        bne .cell
        jmp .next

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

!if * > $2000 { !error "the staged blocks run past screen RAM by ", * - $2000, " bytes: a longer jump (Gameplay tab) costs a byte a frame" }
!warn "free: page 3 ", 256 - LOW_SIZE, ", pages 2-3 ", $0400 - low_end, ", page 1 ", P1_TOP - p1_end, ", staging ", $2000 - *
