
; DRAW MASK SPRITE 2 BYTE DEFINITION NO ROTATION
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFDEF JSP_TARGET_CPC		; CPC shift kernel (shared by all CPC shifting modes) - port of lib/zx/jsp_draw_mask2nr.asm. Table-driven via jsp_rottbl, so the pixel encoding lives in the table, not here: identical for M2 (1bpp linear) and M1 (nibble-plane). plan section 5
	IFNDEF CPC_MODE1_MONO		; MONO: lib/cpc/jsp_draw_mono.asm (stage C5, X5)
	section code_compiler

	public _JSP_DRAW_MASK2NR

;; Register entry: HL = graph, (mask, graph) pairs; BC = dst
_JSP_DRAW_MASK2NR:

	; hl = sprite def = (mask,graph) pairs
	; bc = bg cell

	push ix	; save!

	push bc
	pop ix	; ix = dst buffer

	;; Looped (stage C4, T15): only a cell with two or more sprites is
	;; composited in the scratch.  Per line: ( dst & mask ) | graph
	ld b,8
_JSPMask2NRLoop:
	ld a,(hl)
	and (ix+0)
	inc hl
	or (hl)
	inc hl
	ld (ix+0),a
	inc ix
	djnz _JSPMask2NRLoop

	pop ix	; restore!
	ret

	ENDIF			; not MONO
	ENDIF			; JSP_TARGET_CPC
