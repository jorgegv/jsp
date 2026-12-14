
; DRAW LOAD SPRITE 1 BYTE DEFINITION ROTATED
; 01.2006 aralbrec, Sprite Pack v3.0
; sinclair spectrum version
; 12.2024 adapted by zxjogv (zx@jogv.es) for JSP

	IFDEF JSP_TARGET_CPC		; CPC shift kernel (shared by all CPC shifting modes) - port of lib/zx/jsp_draw_load1.asm. Table-driven via jsp_rottbl, so the pixel encoding lives in the table, not here: identical for M2 (1bpp linear) and M1 (nibble-plane). plan section 5
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST || CPC_MODE1_MONO
	; FAST (byte-aligned) build: this rotating kernel is unused — the
	; covered-cell compositor calls the no-rotate kernel directly, so no
	; shift kernel (or its redirect prologue) is linked into a FAST binary.
	; MONO draws with its own kernels (lib/cpc/jsp_draw_mono.asm, stage C5).
	ELSE

	section code_compiler

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES

	public _JSP_DRAW_LOAD1

	extern cc_scratch		; Model A / M2: dst is the fixed 8-byte buffer,
					; written absolutely (13T).  Model B M1/M0: dst is
					; a per-byte-column slot passed in BC -> IY (19T).

;; Register entry (the only one; the redraw calls it for a rotated sprite):
;;  A = rotation page, HL = graph, DE = graph of the column on the left,
;;  BC = dst
_JSP_DRAW_LOAD1:

	push ix	; save

	push de
	pop ix

	ex de,hl

	ld h,a

	;; Looped (stage C4, T15): only a cell with two or more sprites is
	;; composited in the scratch.  IY = dst (both cell models), B = lines
	;; left.  Per line: IN(g) | CARRY(lg)
	push bc
	pop iy
	ld b,8
_JSPLoad1Loop:
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; this column, rotated right
	inc h
	ld l,(ix+0)
	or (hl)				; | what the left column pushes in
	dec h
	ld (iy+0),a
	inc ix
	inc iy
	djnz _JSPLoad1Loop
	pop ix	; restore
	ret

	ENDIF			; CPC_MODE*_FAST (rotating kernel skipped)
	ENDIF			; JSP_TARGET_CPC
