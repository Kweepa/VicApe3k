; The packed file: BASIC line, a loop that copies the unpacker to zero page, the packed
; data, the unpacker. Built by tools/pack.py, which defines ENTRY (where to jump when
; done), IMGEND (the byte after the unpacked image) and gen/packed.bin.
;
; Everything runs downwards: data is read from its end, the image written from its end.
; ZX0-style: runs of literals and matches, lengths in interlaced Elias gamma codes.
;   after literals:  0 length = copy from the last offset again, 1 = new offset
;   after a match:   0 length = literals,                        1 = new offset
;   new offset:      gamma(offset / 128 + 1), a byte: offset & 127, first bit of gamma(length - 1)
;   the end:         a new offset whose gamma is 129 or more
!cpu 6502
* = $1001
        !word $100b, 0          ; (BASIC takes a line whose link has high byte 0 as the end:
        !byte $9e               ; "ldy #0" is that link)
        !text "4107"
        !byte 0
        ldy #0
        sei                     ; for good: the cursor blink would write to the screen
-       ldx unpack_load,y       ; all of zero page
        stx $00,y
        iny
        bne -
        ldy #<(IMGEND - 1)      ; Y: the low byte of where the output goes
        jmp unpack
data
        !bin "gen/packed.bin"
data_end

unpack_load
!pseudopc 0 {
bits    !byte $80               ; bits still to come, then a 1
val     !byte 0
src     !word data_end          ; fetch steps down before it reads
unpack
lit     jsr gamma
        ldx #src
        jsr copy
        jsr getbit
        bcs new
        jsr gamma
        bcs match               ; (gamma leaves C set)
new     jsr gamma
        lda val
        sbc #1
        bmi done
        lsr
        sta offhi+1
        jsr fetch_src
        ror
        sta offlo+1
        lda #1
        sta val
        jsr gamma_bit
        inc val
match   tya                     ; C set: one above the byte to copy, as fetch steps down
offlo   adc #0
        sta from
        lda+1 page
offhi   adc #0
        sta from+1
        ldx #from
        jsr copy
        jsr getbit
        bcc lit
        bcs new
done    jmp ENTRY

; val bytes from the pointer at X to the output, whose low byte is Y. Leaves val 0.
copy    jsr fetch
page = * + 2
        sta (IMGEND - 1) & $ff00,y
        tya
        bne +
        dec+1 page
+       dey
        dec val
        bne copy
        rts

; val must be 0. C set on return.
gamma   inc val
-       jsr getbit
gamma_bit
        bcs .r
        jsr getbit
        rol val
        bne -
getbit  asl bits
        bne .r
        jsr fetch_src           ; (keeps C, the 1 that marks the end)
        rol
        sta bits
.r      rts

fetch_src
        ldx #src
fetch   lda 0,x
        bne +
        dec 1,x
+       dec 0,x
        lda (0,x)
        rts
from                            ; 2 bytes, not in the file
}
