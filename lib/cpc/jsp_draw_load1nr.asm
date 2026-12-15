
; DRAW LOAD SPRITE 1 BYTE DEFINITION NO ROTATION
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFDEF JSP_TARGET_CPC		; CPC shift kernel (shared by all CPC shifting modes) - port of lib/zx/jsp_draw_load1nr.asm. Table-driven via jsp_rottbl, so the pixel encoding lives in the table, not here: identical for M2 (1bpp linear) and M1 (nibble-plane). plan section 5
	IFNDEF CPC_MODE1_MONO		; MONO: lib/cpc/jsp_draw_mono.asm (stage C5, X5)
	section code_compiler

	public _JSP_DRAW_LOAD1NR

;; Register entry: HL = graph, BC = dst
_JSP_DRAW_LOAD1NR:

	; hl = sprite def (graph only)

	ld de,bc	; synthetic
	ldi
	ldi
	ldi
	ldi
	ldi
	ldi
	ldi
;	ld a,(hl)
;	ld (de),a
	ldi	; why the previous 2 lines?

	ret

	ENDIF			; not MONO
	ENDIF			; JSP_TARGET_CPC
