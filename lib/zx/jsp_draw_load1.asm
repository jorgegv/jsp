
; DRAW LOAD SPRITE 1 BYTE DEFINITION ROTATED
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFNDEF JSP_TARGET_CPC		; ZX-only platform layer (seam, doc/CPC-TARGET-PLAN.md §5); CPC provides its own
	section code_compiler

	public _JSP_DRAW_LOAD1
	public _jsp_draw_load1

	extern _JSP_DRAW_LOAD1NR
	extern _jsp_current_rottbl_msb
	extern _jsp_rottbl
	extern cc_scratch		; dst is always the JSP compositing buffer,
					; so dst bytes are written absolutely (13T)
					; instead of via (iy+d) (19T)

; void jsp_draw_load1( uint8_t *dst, uint8_t *graph, uint8_t *graph_left ) __smallc __z88dk_callee;
; Trashes DE'!
_jsp_draw_load1:
	exx
	pop de		; save ret addr
	exx

	ld a,(_jsp_current_rottbl_msb)		; a = hor rot table

	pop de		; de = left graphic def ptr
	pop hl		; hl = graphic def ptr
	pop bc		; bc = graphic disp

	exx
	push de		;; restore ret addr
	exx

;; Register entry (lib/zx/jsp_covered.asm calls it for a rotated sprite):
;;   A  = rotation table page (high byte of its address)
;;   HL = graphic of this column, DE = graphic of the column on its left
;;   BC = destination (cc_scratch): needed only when A == jsp_rottbl/256 - 2
;;        (x-aligned sprite), which goes to _JSP_DRAW_LOAD1NR and writes
;;        THROUGH BC.  The rotated body below writes to cc_scratch by address.
;; Destroys AF, B, DE, HL (B is its scratch).  IX is saved on the stack; IY
;; and the alternate set are not used.

_JSP_DRAW_LOAD1:

	cp _jsp_rottbl/256 - 2
	jp z, _JSP_DRAW_LOAD1NR

	push ix	; save

	push de
	pop ix

	ex de,hl

	ld h,a

	;  h = shift table
	; de = sprite def (graph only)
	; ix = left sprite def
	; dst = cc_scratch (fixed buffer, written absolutely below)

_JSPLoad1Rotate:

	; 0

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+0)
	or (hl)
	ld (cc_scratch+0),a
	ld l,(ix+1)
	ld b,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	ld a,b
	or (hl)
	ld (cc_scratch+1),a

	; 1

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+2)
	or (hl)
	ld (cc_scratch+2),a
	ld l,(ix+3)
	ld b,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	ld a,b
	or (hl)
	ld (cc_scratch+3),a

	; 2

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+4)
	or (hl)
	ld (cc_scratch+4),a
	ld l,(ix+5)
	ld b,(hl)
	dec h
	ld a,(de)
	inc de
	ld l,a
	ld a,b
	or (hl)
	ld (cc_scratch+5),a

	; 3

	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+6)
	or (hl)
	ld (cc_scratch+6),a
	ld l,(ix+7)
	ld b,(hl)
	dec h
	ld a,(de)
	ld l,a
	ld a,b
	or (hl)
	ld (cc_scratch+7),a

	pop ix	; restore
	ret

	ENDIF			; JSP_TARGET_CPC
