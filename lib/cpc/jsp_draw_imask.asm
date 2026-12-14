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
;; free — so the border kernels need no special 0xFF mask seeding (unlike MASK2).
;;
;; Register plan (optimised — avoids per-line page juggling): the rottbl IN page
;; stays in H for the whole kernel (a single inc h / dec h per line reaches the
;; CARRY page); the LUT lookup uses DE (D = LUT page held constant, E = the graph
;; byte), so H never has to be swapped to the LUT page and back.  The graph
;; pointer therefore lives in BC (ld a,(bc)); IX = left graph def, IY = dst slot.
;;
;; Four kernels, entered with registers like the MASK2 family's, so the
;; covered-cell compositor only swaps the call target (BC = dst):
;;   _JSP_DRAW_IMASK    middle column: IN(this)|CARRY(left)
;;   _JSP_DRAW_IMASKNR  no rotation (xrot==0 aligned)
;;   _JSP_DRAW_IMASKLB  left border:  IN(this) only
;;   _JSP_DRAW_IMASKRB  right border: CARRY(this) only

	IFDEF JSP_TARGET_CPC
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK

	section code_compiler

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES
	INCLUDE "jsp_cc_store.inc"	; CC_RD/CC_WR — absolute (Model A/M2) or (iy+n)

	public _JSP_DRAW_IMASKNR
	public _JSP_DRAW_IMASK
	public _JSP_DRAW_IMASKLB
	public _JSP_DRAW_IMASKRB

	extern _jsp_imask_tbl
	extern cc_scratch

;; ---- per-line composite macros --------------------------------------------
;; Shared register state: H = rottbl IN page, D = LUT page, BC = graph ptr,
;; IX = left graph def, dst via CC (iy / absolute).  A/E/L are scratch; E carries
;; the combined graph G into the final OR.

;; MID line n: G = IN(this) | CARRY(left).
	MACRO IMASK_MID n
	ld a,(bc)			; this graph byte
	inc bc
	ld l,a
	ld a,(hl)			; IN(this)        [H = rottbl IN page]
	inc h				; H = CARRY page
	ld l,(ix+n)			; left graph byte (line n)
	or (hl)				; A = G = IN(this) | CARRY(left)
	dec h				; H = rottbl IN page (for next line)
	ld e,a				; E = G           [D = LUT page]
	ld a,(de)			; A = mask = jsp_imask_tbl[G]
	ld l,a				; stash mask in L (CC_RD/WR keep L,E)
	CC_RD n				; A = background
	and l				; bg & mask
	or e				; | graph (E = G)
	CC_WR n				; store
	ENDM

;; BORDER line n: H is set ONCE at entry (IN page for lb, CARRY page for rb), so
;; one rottbl read gives G directly — no per-line page change.
	MACRO IMASK_BORDER n
	ld a,(bc)			; source graph byte
	inc bc
	ld l,a
	ld a,(hl)			; A = G (IN or CARRY half; H constant)
	ld e,a				; E = G
	ld a,(de)			; A = mask
	ld l,a
	CC_RD n
	and l
	or e
	CC_WR n
	ENDM

;; NR line n: H = LUT page (constant), DE = graph ptr, IX = dst.  G = graph.
	MACRO IMASK_NR n
	ld a,(de)			; G = graph (no shift)
	inc de
	ld c,a				; save G
	ld l,a
	ld a,(hl)			; mask = jsp_imask_tbl[G]   (H = LUT page)
	ld l,a
	ld a,(ix+n)			; background
	and l
	or c
	ld (ix+n),a			; store
	ENDM

;; ===========================================================================
;; middle column.  A = rottbl page, HL = graph, DE = left graph, BC = dst
;; ===========================================================================
_JSP_DRAW_IMASK:
	push ix				; save caller's IX (frame sprite)
	push de
	pop ix				; IX = left graphic def
	IF JSP_GEOM_COLBYTES > 1
	push bc
	pop iy				; IY = dst slot
	ENDIF
	ld c,l
	ld b,h				; BC = this graphic def ptr
	ld h,a				; H = rottbl IN page (L set per line)
	ld d,_jsp_imask_tbl/256		; D = LUT page (E set per line)

	IMASK_MID 0
	IMASK_MID 1
	IMASK_MID 2
	IMASK_MID 3
	IMASK_MID 4
	IMASK_MID 5
	IMASK_MID 6
	IMASK_MID 7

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

	IMASK_NR 0
	IMASK_NR 1
	IMASK_NR 2
	IMASK_NR 3
	IMASK_NR 4
	IMASK_NR 5
	IMASK_NR 6
	IMASK_NR 7

	pop ix				; restore caller's IX
	ret

;; ===========================================================================
;; Left border (leftmost column): G = IN(this) only (no left neighbour).
;; A = rottbl page, HL = graph, BC = dst
;; ===========================================================================
_JSP_DRAW_IMASKLB:
	IF JSP_GEOM_COLBYTES > 1
	push bc
	pop iy				; IY = dst slot
	ENDIF
	ld c,l
	ld b,h				; BC = graphic def ptr
	ld h,a				; H = rottbl IN page (constant)
	ld d,_jsp_imask_tbl/256		; D = LUT page

	IMASK_BORDER 0
	IMASK_BORDER 1
	IMASK_BORDER 2
	IMASK_BORDER 3
	IMASK_BORDER 4
	IMASK_BORDER 5
	IMASK_BORDER 6
	IMASK_BORDER 7
	ret

;; ===========================================================================
;; Right border (overflow column): G = CARRY(this) only (last column's spill).
;; A = rottbl page (of the column), HL = the last real column's graph, BC = dst
;; ===========================================================================
_JSP_DRAW_IMASKRB:
	IF JSP_GEOM_COLBYTES > 1
	push bc
	pop iy				; IY = dst slot
	ENDIF
	ld c,l
	ld b,h				; BC = graphic def ptr
	ld h,a
	inc h				; H = rottbl CARRY page (constant)
	ld d,_jsp_imask_tbl/256		; D = LUT page

	IMASK_BORDER 0
	IMASK_BORDER 1
	IMASK_BORDER 2
	IMASK_BORDER 3
	IMASK_BORDER 4
	IMASK_BORDER 5
	IMASK_BORDER 6
	IMASK_BORDER 7
	ret

	ENDIF			; CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ENDIF			; JSP_TARGET_CPC
