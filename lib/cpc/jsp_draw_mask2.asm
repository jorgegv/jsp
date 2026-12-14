
; DRAW MASK SPRITE 2 BYTE DEFINITION ROTATED
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFDEF JSP_TARGET_CPC		; CPC shift kernel (shared by all CPC shifting modes) - port of lib/zx/jsp_draw_mask2.asm. Table-driven via jsp_rottbl, so the pixel encoding lives in the table, not here: identical for M2 (1bpp linear) and M1 (nibble-plane). plan section 5
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST || CPC_MODE0_IMASK || CPC_MODE1_IMASK
	; FAST (byte-aligned) build: this rotating kernel is unused — the
	; covered-cell compositor calls the no-rotate kernel directly, so no
	; shift kernel (or its redirect prologue) is linked into a FAST binary.
	ELSE

	section code_compiler

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES
	INCLUDE "jsp_cc_store.inc"	; CC_RD/CC_WR — absolute (Model A/M2) or (iy+n) (Model B)

	public _JSP_DRAW_MASK2

	extern cc_scratch		; Model A / M2: fixed buffer, absolute (13T).
					; Model B M1/M0: per-column slot in BC -> IY (19T).
	IFDEF CPC_MODE1_MONO
	extern _JSP_DRAW_MASK2NR
	extern _jsp_rottbl
	ENDIF

;; Register entry (the only one; the redraw calls it for a rotated sprite):
;;  A = rotation page, HL = graph, DE = graph of the column on the left
;;  (both (mask, graph) pairs), BC = dst
_JSP_DRAW_MASK2:

	IFDEF CPC_MODE1_MONO
	; MONO calls this kernel for x-aligned sprites too: no rotation
	cp _jsp_rottbl/256 - 2
	jp z, _JSP_DRAW_MASK2NR
	ENDIF

	push ix	; save

	push de
	pop ix

	ex de,hl
	ld h,a

	IFNDEF CPC_MODE1_MONO
	;; Looped (stage C4, T15): only a cell with two or more sprites is
	;; composited in the scratch, so the bytes count more than the time.
	;; IY = dst (both cell models), B = lines left, C = what the left column
	;; pushes in.  Per line: ( dst & ( IN(m) | CARRY(lm) ) ) | CARRY(lg) | IN(g)
	push bc
	pop iy
	ld b,8
_JSPMask2Loop:
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; mask rotated right
	inc h
	ld l,(ix+0)
	or (hl)				; | mask rotated from the left column
	and (iy+0)			; background & mask
	ld l,(ix+1)
	or (hl)				; | graph rotated from the left column
	dec h
	ld c,a
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; graph rotated right
	or c
	ld (iy+0),a
	inc ix
	inc ix
	inc iy
	djnz _JSPMask2Loop
	pop ix	; restore
	ret
	ELSE				; MONO: every covered byte column comes here, unrolled
	;  h = shift table
	; de = sprite def (mask,graph) pairs
	; ix = left sprite def
	; dst = cc_scratch (Model A/M2) or BC->IY per-column slot (Model B)
	IF JSP_GEOM_COLBYTES > 1
	push bc				; BC = dst (popped above) -> IY for (iy+n) access
	pop iy
	ENDIF

_JSPMask2Rotate:

	; 0

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)               ; a = spr mask rotated right
	inc h
	ld l,(ix+0)
	or (hl)                 ; or in mask rotated from left
	ld b,a                  ; b = total mask
	ld l,(ix+1)
	ld c,(hl)               ; c = spr graph rotated from left
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 0		; get background graphic
	and b                   ; mask it
	or c                    ; or graph rotated from left
	or (hl)                 ; or spr graph rotated right
	CC_WR 0		; store to current background

	; 1

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+2)
	or (hl)
	ld b,a
	ld l,(ix+3)
	ld c,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 1
	and b
	or c
	or (hl)
	CC_WR 1

	; 2

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+4)
	or (hl)
	ld b,a
	ld l,(ix+5)
	ld c,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 2
	and b
	or c
	or (hl)
	CC_WR 2

	; 3

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+6)
	or (hl)
	ld b,a
	ld l,(ix+7)
	ld c,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 3
	and b
	or c
	or (hl)
	CC_WR 3

	; 4

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+8)
	or (hl)
	ld b,a
	ld l,(ix+9)
	ld c,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 4
	and b
	or c
	or (hl)
	CC_WR 4

	; 5

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+10)
	or (hl)
	ld b,a
	ld l,(ix+11)
	ld c,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 5
	and b
	or c
	or (hl)
	CC_WR 5

	; 6

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+12)
	or (hl)
	ld b,a
	ld l,(ix+13)
	ld c,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	CC_RD 6
	and b
	or c
	or (hl)
	CC_WR 6

	; 7

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+14)
	or (hl)
	ld b,a
	ld l,(ix+15)
	ld c,(hl)
	dec h
	ld a,(de)
	ld l,a
	CC_RD 7
	and b
	or c
	or (hl)
	CC_WR 7

	pop ix	; restore
	ret

	ENDIF				; looped / MONO unrolled

	ENDIF			; CPC_MODE*_FAST (rotating kernel skipped)
	ENDIF			; JSP_TARGET_CPC
