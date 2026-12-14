
; DRAW MASK SPRITE 2 BYTE DEFINITION ROTATED
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFDEF JSP_TARGET_CPC		; CPC shift kernel (shared by all CPC shifting modes) - port of lib/zx/jsp_draw_mask2.asm. Table-driven via jsp_rottbl, so the pixel encoding lives in the table, not here: identical for M2 (1bpp linear) and M1 (nibble-plane). plan section 5
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST || CPC_MODE0_IMASK || CPC_MODE1_IMASK || CPC_MODE1_MONO
	; FAST (byte-aligned) build: this rotating kernel is unused — the
	; covered-cell compositor calls the no-rotate kernel directly, so no
	; shift kernel (or its redirect prologue) is linked into a FAST binary.
	; MONO draws with its own kernels (lib/cpc/jsp_draw_mono.asm, stage C5).
	ELSE

	section code_compiler

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES

	public _JSP_DRAW_MASK2

	extern cc_scratch		; Model A / M2: fixed buffer, absolute (13T).
					; Model B M1/M0: per-column slot in BC -> IY (19T).

;; Register entry (the only one; the redraw calls it for a rotated sprite):
;;  A = rotation page, HL = graph, DE = graph of the column on the left
;;  (both (mask, graph) pairs), BC = dst
_JSP_DRAW_MASK2:


	push ix	; save

	push de
	pop ix

	ex de,hl
	ld h,a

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

	ENDIF			; CPC_MODE*_FAST (rotating kernel skipped)
	ENDIF			; JSP_TARGET_CPC
