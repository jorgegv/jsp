
; DRAW LOAD SPRITE 1 BYTE DEFINITION ROTATED, ON LEFT BORDER
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFNDEF JSP_TARGET_CPC		; ZX-only platform layer (seam, doc/CPC-TARGET-PLAN.md §5); CPC provides its own
	section code_compiler

	public _JSP_DRAW_LOAD1LB
	public _JSP_DRAW_LOAD1LB_ALT
	public _jsp_draw_load1lb

	extern _JSP_DRAW_LOAD1NR
	extern _jsp_current_rottbl_msb
	extern _jsp_rottbl
	extern cc_scratch		; dst is always the JSP compositing buffer,
					; so dst bytes are written absolutely (13T)
					; instead of via (ix+d) (19T)

; void jsp_draw_load1lb( uint8_t *dst, uint8_t *graph ) __smallc __z88dk_callee;
_jsp_draw_load1lb:
	pop de		; save ret addr

	ld a,(_jsp_current_rottbl_msb)		; a = hor rot table

	pop hl		; hl = graphic def ptr
	pop bc		; bc = graphic disp

	push de		;; restore ret addr

;; Register entries:
;;   _JSP_DRAW_LOAD1LB      A = rotation table page, HL = graphic,
;;                          BC = destination (cc_scratch): needed only when
;;                          A == jsp_rottbl/256 - 2 (x-aligned sprite), which
;;                          goes to _JSP_DRAW_LOAD1NR and writes THROUGH BC
;;   _JSP_DRAW_LOAD1LB_ALT  D = rotation table page (of a rotated sprite: no
;;                          x-aligned test), HL = graphic.  Also draws a right
;;                          border: next page, graphic of the last column.
;;                          The entry lib/zx/jsp_covered.asm calls
;; The rotated body writes to cc_scratch by address.  Destroys AF, E, HL.
;; No stack; BC, IX, IY and the alternate set are not used.

_JSP_DRAW_LOAD1LB:

	cp _jsp_rottbl/256 - 2
	jp z, _JSP_DRAW_LOAD1NR

	ld d,a

_JSP_DRAW_LOAD1LB_ALT:

	;  d = shift table
	; hl = sprite def (graph only)
	; dst = cc_scratch (fixed buffer, written absolutely below)

_JSPLoad1LBRotate:

	; 0

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+0),a

	; 1

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+1),a

	; 2

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+2),a

	; 3

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+3),a

	; 4

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+4),a

	; 5

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+5),a

	; 6

	ld e,(hl)
	inc hl
	ld a,(de)
	ld (cc_scratch+6),a

	; 7

	ld e,(hl)
	ld a,(de)
	ld (cc_scratch+7),a

	ret

	ENDIF			; JSP_TARGET_CPC
