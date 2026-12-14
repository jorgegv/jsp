;; jsp_draw_imask — CPC implicit-mask (_IMASK) draw kernels (assembly).
;;
;; The _IMASK sprite modes (CPC_MODE0_IMASK / CPC_MODE1_IMASK) store graph bytes
;; only (8 B/cell, like LOAD1); pen 0 is transparent and the per-pixel mask is
;; derived at composite time from jsp_imask_tbl[256] (built in lib/jsp_init.c
;; from JSP_IMASK()).  The composite per byte is:
;;
;;     screen = ( background & jsp_imask_tbl[ graph ] ) | graph
;;
;; The graph is shifted exactly as LOAD1 shifts it (table-driven via jsp_rottbl:
;; out = IN(this) | CARRY(left)); the only addition is the per-byte LUT lookup
;; for the mask.  Because the LUT maps pen-0 (all-zero) pixels to "keep
;; background", a sprite's vacated/border bits (which are 0) are transparent for
;; free — so a border needs no 0xFF mask seeding (unlike MASK2).
;;
;; Register plan (optimised — avoids per-line page juggling): the rottbl IN page
;; stays in H for the whole kernel (a single inc h / dec h per line reaches the
;; CARRY page); the LUT lookup uses DE (D = LUT page held constant, E = the graph
;; byte), so H never has to be swapped to the LUT page and back.  The graph
;; pointer therefore lives in BC (ld a,(bc)); IX = left graph def, IY = dst slot.
;;
;; Two kernels, entered with registers like the MASK2 family's, so the
;; covered-cell compositor only swaps the call target (BC = dst):
;;   _JSP_DRAW_IMASK    middle column: IN(this)|CARRY(left); a border is a
;;                      middle column next to a zero dummy column
;;   _JSP_DRAW_IMASKNR  no rotation (xrot==0 aligned)

	IFDEF JSP_TARGET_CPC
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK

	section code_compiler

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES

	public _JSP_DRAW_IMASKNR
	public _JSP_DRAW_IMASK

	extern _jsp_imask_tbl

;; ===========================================================================
;; middle column.  A = rottbl page, HL = graph, DE = left graph, BC = dst
;; ===========================================================================
_JSP_DRAW_IMASK:
	push ix				; save caller's IX (frame sprite)
	push de
	pop ix				; IX = left graphic def
	push bc
	pop iy				; IY = dst (cc_scratch or the pixel cell's slot)
	ld c,l
	ld b,h				; BC = this graphic def ptr
	ld h,a				; H = rottbl IN page (L set per line)
	ld d,_jsp_imask_tbl/256		; D = LUT page (E set per line)

	;; looped (stage C4, T15: only a cell with two or more sprites comes
	;; here); B' = lines left
	exx
	ld b,8
	exx
_JSPImaskLoop:
	ld a,(bc)			; this graph byte
	inc bc
	ld l,a
	ld a,(hl)			; IN(this)        [H = rottbl IN page]
	inc h				; H = CARRY page
	ld l,(ix+0)			; left graph byte
	or (hl)				; A = G = IN(this) | CARRY(left)
	dec h				; H = rottbl IN page (for next line)
	ld e,a				; E = G           [D = LUT page]
	ld a,(de)			; A = mask = jsp_imask_tbl[G]
	and (iy+0)			; bg & mask
	or e				; | graph (E = G)
	ld (iy+0),a			; store
	inc ix
	inc iy
	exx
	dec b
	exx
	jr nz,_JSPImaskLoop

	pop ix				; restore caller's IX
	ret

;; ===========================================================================
;; no rotation.  HL = graph, BC = dst
;; ===========================================================================
_JSP_DRAW_IMASKNR:
	push ix				; save caller's IX
	push bc
	pop ix				; IX = dst
	ex de,hl			; DE = graphic def ptr
	ld h,_jsp_imask_tbl/256		; H = LUT page (constant for this kernel)

	;; looped (stage C4, T15): B = lines left
	ld b,8
_JSPImaskNRLoop:
	ld a,(de)			; G = graph (no shift)
	inc de
	ld c,a				; save G
	ld l,a
	ld a,(hl)			; mask = jsp_imask_tbl[G]   (H = LUT page)
	and (ix+0)			; background & mask
	or c
	ld (ix+0),a			; store
	inc ix
	djnz _JSPImaskNRLoop

	pop ix				; restore caller's IX
	ret

	ENDIF			; CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ENDIF			; JSP_TARGET_CPC
