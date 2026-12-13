
; DRAW LOAD SPRITE 1 BYTE DEFINITION NO ROTATION
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFNDEF JSP_TARGET_CPC		; ZX-only platform layer (seam, doc/CPC-TARGET-PLAN.md §5); CPC provides its own
	section code_compiler

	public _JSP_DRAW_LOAD1NR
	public _jsp_draw_load1nr

; void jsp_draw_load1nr( uint8_t *dst, uint8_t *graph ) __smallc __z88dk_callee;
_jsp_draw_load1nr: 
	pop de		; save ret addr

	pop hl		; hl = graphic def ptr
	pop bc		; bc = graphic disp

	push de		;; restore ret addr

;; Register entry:
;;   HL = graphic
;;   BC = destination: its 8 bytes are written THROUGH BC.  The rotated
;;        kernels destroy BC, so lib/zx/jsp_covered.asm loads it with
;;        cc_scratch right before every call
;; Destroys F, BC, DE, HL (8 x LDI: BC - 8, DE = destination + 8, HL + 8).
;; No stack; IX, IY and the alternate set are not used.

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

	ENDIF			; JSP_TARGET_CPC
