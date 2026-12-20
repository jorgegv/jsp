;; CPC jsp_draw_direct — a dirty cell covered by exactly one sprite, drawn
;; straight to the screen (assembly).
;;
;; CPC port of lib/zx/jsp_draw_direct.asm (T10, doc/CPC-SPEED-OPTIMIZATION.md
;; stage C4).  The usual covered cell has one sprite on it: it needs no
;; compositing scratch.  One of the unrolled kernels below reads the
;; background from the BTT tile (MASK2 / IMASK only: LOAD1 never reads it)
;; and writes each finished byte to the screen, once.  In a cell with two or
;; more sprites (T11, stage C5) they draw the top sprite, with the scratch
;; where lib/cpc/jsp_covered.asm composited the ones below it as the
;; background (dc_top, dc_single_bg).  MONO has its own kernels, which
;; expand its 1bpp bytes as they draw (lib/cpc/jsp_draw_mono.asm, X5).
;;
;; The kernels compute, byte for byte, what the scratch kernels
;; (lib/cpc/jsp_draw_*.asm) leave in a scratch seeded with the background.  A screen cell's 8 lines are 0x800 apart: the screen pointer is
;; BC and the next line is ld a,b / add a,8 / ld b,a (the IMASK kernels: SET /
;; RES of one bit of B where they can, DK_STEPN, dk_imask_b).
;;
;; Frame entry fields (lib/cpc/jsp_frame.asm), offsets used here:
;;   +4 cmin  +5 ncols  +8 kind  +9 rowgraph(w)
;;   +11 dj (one byte column per cell) / c0 (pixel cell, M1 / M0)
;;   +12 w  +13 page  +14 rowstride(w)
;;
;; C reference, one byte column of the cell (the byte-cell model and Mode 2
;; pixel have one per cell; the pixel model in M1 / M0 has COLBYTES of them,
;; the ones the sprite does not reach are the tile's columns, copied):
;;
;;   // scr: line 0 of the byte column (line n: scr + 0x800 * n)
;;   // bg:  its 8 background bytes (the tile's column)
;;   // j:   the sprite column of the byte column (col - cmin + dj, or
;;   //      bc - c0 in the pixel model)
;;   // IN( page, v ) = jsp_rottbl page `page`, entry v; CARRY( page, v ) =
;;   // page `page + 1`: what the rotation pushes into the next byte
;;   // MASKOF( v ) = jsp_imask_tbl[ v ] (_IMASK: keep the background under pen 0)
;;   void direct_column( f, j, scr, bg ) {
;;       uint8_t *g, *left, n, border;
;;       if ( !( f->kind & 0x40 ) ) {                   // x-aligned (and FAST)
;;           g = f->rowgraph + j * f->rowstride;
;;           for ( n = 0; n < 8; n++ )
;;               scr[ 0x800 * n ] =
;;                   LOAD1 ? g[ n ]
;;                 : IMASK ? ( bg[ n ] & MASKOF( g[ n ] ) ) | g[ n ]
;;                 :         ( bg[ n ] & g[ 2 * n ] ) | g[ 2 * n + 1 ];   // MASK2
;;       } else if ( j == 0 || j == f->w ) {            // left / right border
;;           uint8_t page = f->page;
;;           g = f->rowgraph;
;;           if ( j ) {                                 // right border: what the
;;               g += ( f->w - 1 ) * f->rowstride;      // last column pushes out
;;               page++;
;;           }
;;           border = ~IN( page, 0xFF );               // MASK2: the pixels the
;;                                                      // column does not reach
;;           for ( n = 0; n < 8; n++ )
;;               scr[ 0x800 * n ] =
;;                   LOAD1 ? IN( page, g[ n ] )
;;                 : IMASK ? ( bg[ n ] & MASKOF( IN( page, g[ n ] ) ) ) | IN( page, g[ n ] )
;;                 :         ( bg[ n ] & ( IN( page, g[ 2 * n ] ) | border ) )
;;                           | IN( page, g[ 2 * n + 1 ] );
;;       } else {                                       // middle
;;           left = f->rowgraph + ( j - 1 ) * f->rowstride;
;;           g = left + f->rowstride;
;;           for ( n = 0; n < 8; n++ ) {
;;               uint8_t G = IN( f->page, g[ n ] ) | CARRY( f->page, left[ n ] );
;;               scr[ 0x800 * n ] =
;;                   LOAD1 ? G
;;                 : IMASK ? ( bg[ n ] & MASKOF( G ) ) | G
;;                 :         ( bg[ n ] & ( IN( f->page, g[ 2 * n ] ) | CARRY( f->page, left[ 2 * n ] ) ) )
;;                           | CARRY( f->page, left[ 2 * n + 1 ] ) | IN( f->page, g[ 2 * n + 1 ] );
;;           }
;;       }
;;   }
;;
;; All the pointer products are 16-bit (repeated additions).  The page of an
;; x-aligned sprite is not a table page and is never used.
;;
;; Registers: IX and IY are used (jsp_redraw saves and restores IX; IY is
;; not preserved); the IMASK middle kernel uses BC', DE' and HL'.  Stack: the
;; loop's BC; the pixel model also keeps a graphic or the screen pointer
;; there across a kernel call.

	IFDEF JSP_TARGET_CPC
	IFNDEF CPC_MODE1_MONO

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES / CELLSHIFT

	extern _jsp_btt
	extern rd_row_cell		; lib/cpc/jsp_redraw.asm
	extern rd_byte_done
	extern rd_spr_bits		; lib/cpc/jsp_covered.asm
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	extern _jsp_imask_tbl
	ENDIF

	public dc_single
	IF JSP_GEOM_COLBYTES > 1
	public dc_single_bg		; the top sprite of a cell with more (T11)
	ELSE
	public dc_top
	extern cc_scratch		; (lib/cpc/jsp_covered.asm)
	ENDIF
	;; and, declared at their labels, the hot internal entry points: map-based
	;; profilers book an address under the public label at or below it

	section code_compiler

;; ---- the next pixel line of the byte column: + 0x800 ----
	MACRO DK_STEP
	ld a,b
	add a,8
	ld b,a
	ENDM

;; ---- the end of a kernel ----
;; One byte column per cell: the cell is done, back to the row's sprite loop
;; (rd_spr_bits: the background loop never reaches a sprite cell).  Pixel
;; model: back to the column loop of the cell.
	MACRO DK_END
	IF JSP_GEOM_COLBYTES > 1
	ret
	ELSE
	pop bc				; the loop's B and C
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_spr_bits		; dirty cells left in this byte
	jp rd_byte_done
	ENDIF
	ENDM

;; ====================================================================
;; The kernels: 8 lines unrolled, BC = the screen line 0 of the byte column
;; ====================================================================

;; ---- LOAD1, no rotation.  In: HL = graphic ----
	public dk_load1_n
dk_load1_n:
	REPT 7
	ld a,(hl)
	ld (bc),a
	inc hl
	DK_STEP
	ENDR
	ld a,(hl)
	ld (bc),a
	DK_END

	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	ELSE
;; ---- LOAD1, left / right border.  In: HL = graphic, D = rotation page ----
	public dk_load1_b
dk_load1_b:
	REPT 7
	ld e,(hl)
	inc hl
	ld a,(de)
	ld (bc),a
	DK_STEP
	ENDR
	ld e,(hl)
	ld a,(de)
	ld (bc),a
	DK_END

;; ---- LOAD1, middle.  In: DE = graphic of this column, IX = graphic of the
;; column on its left, H = rotation page ----
	public dk_load1_m
dk_load1_m:
	REPTI n, 0, 1, 2, 3, 4, 5, 6
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; this column, rotated right
	inc h
	ld l,(ix+n)
	or (hl)				; what the left column pushes in
	dec h
	ld (bc),a
	DK_STEP
	ENDR
	ld a,(de)
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+7)
	or (hl)
	ld (bc),a
	DK_END
	ENDIF

	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
;; ---- the IMASK kernels' line step: line n -> n + 1 of the byte column ----
;; The screen is 16 KB aligned and a cell's line 0 is below +0x800, so B's
;; bits 3-5 are the line: from an even line SET 3,B is the + 0x800 (2 NOPs,
;; not 4; A is kept).
	MACRO DK_STEPN n
	IF n & 1
	ld a,b
	add a,8
	ld b,a
	ELSE
	set 3,b
	ENDIF
	ENDM

;; ---- IMASK, no rotation.  In: IY = graphic, DE = background.  Out: DE =
;; background + 7 ----
	public dk_imask_n
dk_imask_n:
	ld h,_jsp_imask_tbl/256		; H = the mask table page
	REPTI n, 0, 1, 2, 3, 4, 5, 6
	ld l,(iy+n)			; L = graph
	ld a,(de)			; background
	inc de				; (a tile may straddle a page)
	and (hl)			; & its mask
	or l
	ld (bc),a
	DK_STEPN n
	ENDR
	ld l,(iy+7)
	ld a,(de)
	and (hl)
	or l
	ld (bc),a
	DK_END

;; ---- IMASK, left / right border.  In: IX = graphic, H = rotation page
;; (right border: the next one), IY = background.  The lines go in Gray-code
;; order, 0 1 3 2 6 7 5 4: each step sets or resets one bit of B (2 NOPs).
;; Out: B = the screen line 4 ----
	MACRO DK_IMB_LINE n
	ld l,(ix+n)
	ld e,(hl)			; E = graph, rotated
	ld a,(de)			; its mask
	and (iy+n)
	or e
	ld (bc),a
	ENDM
	public dk_imask_b
dk_imask_b:
	ld d,_jsp_imask_tbl/256		; D = the mask table page
	DK_IMB_LINE 0
	set 3,b
	DK_IMB_LINE 1
	set 4,b
	DK_IMB_LINE 3
	res 3,b
	DK_IMB_LINE 2
	set 5,b
	DK_IMB_LINE 6
	set 3,b
	DK_IMB_LINE 7
	res 4,b
	DK_IMB_LINE 5
	res 3,b
	DK_IMB_LINE 4
	DK_END

;; ---- IMASK, middle.  In: IY = graphic of this column, IX = graphic of the
;; column on its left, H = rotation page, D = the next page (what a column
;; pushes into the next); alternate set: HL' = background, BC' = screen,
;; D' = the mask table page.  Keeps H, D, IX, IY and main BC ----
	public dk_imask_m
dk_imask_m:
	REPTI n, 0, 1, 2, 3, 4, 5, 6
	ld l,(iy+n)
	ld e,(ix+n)
	ld a,(de)			; what the left column pushes in
	or (hl)				; | this column, rotated right: G
	exx
	ld e,a				; E' = G
	ld a,(de)			; its mask
	and (hl)			; background
	inc hl
	or e
	ld (bc),a
	DK_STEPN n
	exx
	ENDR
	ld l,(iy+7)
	ld e,(ix+7)
	ld a,(de)
	or (hl)
	exx
	ld e,a
	ld a,(de)
	and (hl)
	or e
	ld (bc),a
	exx
	DK_END

	ELSE
;; ---- MASK2, no rotation.  In: HL = graphic, (mask, graph) pairs,
;; DE = background ----
	public dk_mask2_n
dk_mask2_n:
	REPT 7
	ld a,(de)
	and (hl)
	inc hl
	or (hl)
	inc hl
	inc de				; a tile may straddle a page
	ld (bc),a
	DK_STEP
	ENDR
	ld a,(de)
	and (hl)
	inc hl
	or (hl)
	ld (bc),a
	DK_END

	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	ELSE
;; ---- MASK2, left / right border.  In: HL = graphic, (mask, graph) pairs,
;; D = rotation page (right border: the next one), IY = background ----
	public dk_mask2_b
dk_mask2_b:
	ld e,0xFF
	ld a,(de)
	cpl
	ld ixl,a			; the pixels of the byte that the rotated
					; column does not reach keep the background
	REPTI n, 0, 1, 2, 3, 4, 5, 6
	ld e,(hl)
	inc hl
	ld a,(de)			; mask, rotated
	or ixl
	and (iy+n)
	ld e,(hl)
	inc hl
	ex de,hl
	or (hl)				; graph, rotated
	ex de,hl
	ld (bc),a
	DK_STEP
	ENDR
	ld e,(hl)
	inc hl
	ld a,(de)
	or ixl
	and (iy+7)
	ld e,(hl)
	ex de,hl
	or (hl)
	ld (bc),a
	DK_END

;; ---- MASK2, middle.  In: DE = graphic of this column, IX = graphic of the
;; column on its left, both (mask, graph) pairs, H = rotation page,
;; IY = background ----
	public dk_mask2_m
dk_mask2_m:
	REPTI n, 0, 1, 2, 3, 4, 5, 6
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; mask, rotated right
	inc h
	ld l,(ix+2*n)
	or (hl)				; mask pushed in by the left column
	and (iy+n)
	ld l,(ix+2*n+1)
	or (hl)				; graph pushed in by the left column
	dec h
	ex de,hl			; (the rotation page waits in D)
	ld e,(hl)
	inc hl
	ex de,hl
	or (hl)				; graph, rotated right
	ld (bc),a
	DK_STEP
	ENDR
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+14)
	or (hl)
	and (iy+7)
	ld l,(ix+15)
	or (hl)
	dec h
	ex de,hl
	ld e,(hl)
	ex de,hl
	or (hl)
	ld (bc),a
	DK_END
	ENDIF				; not FAST
	ENDIF				; IMASK / MASK2

	IF JSP_GEOM_COLBYTES = 1
;; ====================================================================
;; One byte column per cell (byte-cell model, Mode 2 pixel)
;; ====================================================================

;; ---- the cell: screen pointer, the tile, the sprite's kind ----
;; In: HL -> the entry's ncols (+5), A = col - cmin, B = col, C = the dirty
;; bits not yet looked at (the state of the sprite loop).  The handlers
;; below work out which kernel draws the cell and jump into it; the kernel
;; goes back to the sprite loop.
dc_single:
	push bc				; the loop's B and C
	ld ixl,a			; col - cmin
	inc hl
	inc hl
	inc hl				; HL -> +8 kind
	ld a,(hl)
	ld ixh,a			; IXH = kind
	inc hl				; HL -> +9 rowgraph
	ex de,hl			; DE -> rowgraph
	ld hl,(rd_row_cell)
	ld c,b
	ld b,0
	add hl,bc			; HL = cell = row * COLS + col (1999 at most)
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld b,a
	ld c,l				; BC = the cell's screen line 0
	ld a,ixh
	add a,a				; carry = MASK2 / IMASK, sign = rotated
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	jp c,dc_mask
	ex de,hl			; HL -> rowgraph
	ELSE
	jp c,dc_mask
	ex de,hl			; HL -> rowgraph
	jp m,dc_load1_rot
	ENDIF

;; ---- LOAD1, x-aligned: graphic = rowgraph + j * rowstride ----
;; In (all handlers): HL -> rowgraph, IXL = col - cmin, BC = screen
	public dc_load1_nr
dc_load1_nr:
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	jr nz,dc_load1_nrn
	ex de,hl			; column 0: HL = rowgraph
	jp dk_load1_n
dc_load1_nrn:				; A = j >= 1, DE = rowgraph, HL -> dj
	ld ixl,a
	inc hl
	inc hl
	inc hl				; (dj, w and page)
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
dc_load1_nrn_mul:
	add hl,de
	dec ixl
	jr nz,dc_load1_nrn_mul		; HL = rowgraph + j * rowstride
	jp dk_load1_n

;; ---- the top sprite of a cell with two or more (T11), MASK2 / IMASK:
;; the background is the scratch where the sprites below it were composited
;; (lib/cpc/jsp_covered.asm).  In: HL -> the entry's ncols (+5), A = col -
;; cmin, B = col; the loop's B and C on the stack ----
dc_top:
	ld ixl,a			; col - cmin
	inc hl
	inc hl
	inc hl				; HL -> +8 kind
	ld a,(hl)
	ld ixh,a			; IXH = kind
	inc hl				; HL -> +9 rowgraph
	ex de,hl			; DE -> rowgraph
	ld hl,(rd_row_cell)
	ld c,b
	ld b,0
	add hl,bc			; HL = cell = row * COLS + col
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld b,a
	ld c,l				; BC = the cell's screen line 0
	ex de,hl			; HL -> rowgraph
	ld de,cc_scratch		; DE = the background
	jp dc_mask_go

;; ---- MASK2 / IMASK: the background tile ----
;; In: HL = cell, DE -> rowgraph, BC = screen.  Out (dc_mask_go): DE = the
;; tile; dc_mask2_rot / dc_imask_rot move it to IY, dc_mask2_nr keeps it on
;; the stack for dk_mask2_n's / dk_imask_n's DE.
	public dc_mask
dc_mask:
	add hl,hl
	ld a,l
	add a,_jsp_btt % 256
	ld l,a
	ld a,h
	adc a,_jsp_btt / 256
	ld h,a				; HL = &jsp_btt[ cell ]
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	ex de,hl			; DE = the tile, HL -> rowgraph
dc_mask_go:				; DE = the background
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	ELSE
	ld a,ixh
	add a,a
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	jp m,dc_imask_rot
	ELSE
	jp m,dc_mask2_rot
	ENDIF
	ENDIF

;; ---- MASK2 / IMASK, x-aligned: graphic = rowgraph + j * rowstride ----
	public dc_mask2_nr
dc_mask2_nr:
	push de				; the background
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	jr nz,dc_mask2_nrn
dc_mask2_nr_go:				; DE = graphic
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ld iyl,e
	ld iyh,d			; IY = graphic
	pop de				; DE = background
	jp dk_imask_n
	ELSE
	ex de,hl			; HL = graphic
	pop de				; DE = background
	jp dk_mask2_n
	ENDIF
dc_mask2_nrn:				; A = j >= 1, DE = rowgraph, HL -> dj
	ld ixl,a
	inc hl
	inc hl
	inc hl				; (dj, w and page)
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
dc_mask2_nrn_mul:
	add hl,de
	dec ixl
	jr nz,dc_mask2_nrn_mul		; HL = rowgraph + j * rowstride
	ex de,hl			; DE = graphic
	jp dc_mask2_nr_go

	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	ELSE
;; ---- LOAD1, rotated ----
	public dc_load1_rot
dc_load1_rot:
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph: the graphic of the sprite's
	inc hl				; column 0 for this screen row
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	inc hl				; HL -> w
	jr nz,dc_load1_notlb
	inc hl				; j == 0: left border
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	jp dk_load1_b

dc_load1_rb:				; j == w: right border.  A = w,
	dec a				; DE = rowgraph, HL -> page
	jr z,dc_load1_rb1		; a sprite of one column
	ld ixl,a			; w - 1 columns to step over
	ld a,(hl)
	inc a
	ld ixh,a			; the next rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
dc_load1_rb_mul:
	add hl,de
	dec ixl
	jr nz,dc_load1_rb_mul		; HL = rowgraph + (w - 1) * rowstride
	ld d,ixh
	jp dk_load1_b
dc_load1_rb1:
	ld a,(hl)
	inc a				; the next rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	jp dk_load1_b

dc_load1_midn:				; middle, j >= 2.  A = j - 1, DE = rowgraph,
	ld ixl,a			; HL -> page
	ld a,(hl)
	ld ixh,a			; rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
dc_load1_midn_mul:
	add hl,de
	dec ixl
	jr nz,dc_load1_midn_mul		; HL = left = rowgraph + (j - 1) * rowstride
	ld a,ixh			; rotation page
	push hl
	pop ix				; IX = left
	add hl,de
	ex de,hl			; DE = this = left + rowstride
	ld h,a
	jp dk_load1_m

dc_load1_notlb:				; A = j, DE = rowgraph, HL -> w
	cp (hl)				; Z: j == w
	inc hl				; HL -> page
	jr z,dc_load1_rb
	dec a
	jr nz,dc_load1_midn
	ld ixl,e			; middle, j == 1: left = rowgraph
	ld ixh,d			; IX = left
	inc hl				; HL -> rowstride
	ld a,(hl)
	add a,e
	ld e,a
	inc hl
	ld a,(hl)
	adc a,d
	ld d,a				; DE = this = rowgraph + rowstride
	dec hl
	dec hl
	ld h,(hl)			; H = rotation page
	jp dk_load1_m

	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
;; ---- IMASK, rotated ----
	public dc_imask_rot
dc_imask_rot:
	ld iyl,e
	ld iyh,d			; IY = the background
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	inc hl				; HL -> w
	jr nz,dc_imask_notlb
	inc hl				; j == 0: left border
	ld a,(hl)			; rotation page
	ld ixl,e
	ld ixh,d			; IX = rowgraph
	ld h,a
	jp dk_imask_b

dc_imask_rb:				; j == w: right border.  A = w,
	dec a				; DE = rowgraph, HL -> page
	ld ixl,a			; w - 1 columns to step over
	ld a,(hl)
	inc a
	ld ixh,a			; the next rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
	inc ixl
	jr dc_imask_rb_next
dc_imask_rb_mul:
	add hl,de
dc_imask_rb_next:
	dec ixl
	jr nz,dc_imask_rb_mul		; HL = rowgraph + (w - 1) * rowstride
	ld a,ixh
	push hl
	pop ix				; IX = the last column
	ld h,a				; H = the next rotation page
	jp dk_imask_b

dc_imask_notlb:				; A = j, DE = rowgraph, HL -> w
	cp (hl)				; Z: j == w
	inc hl				; HL -> page
	jr z,dc_imask_rb
	ld ixl,a			; middle: j - 1 columns to step over
	ld a,(hl)
	ld ixh,a			; rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
	jr dc_imask_mid_next
dc_imask_mid_mul:
	add hl,de
dc_imask_mid_next:
	dec ixl
	jr nz,dc_imask_mid_mul		; HL = left = rowgraph + (j - 1) * rowstride
	ld a,ixh			; rotation page
	push iy				; the background
	push bc				; the screen
	push hl
	pop ix				; IX = left
	add hl,de
	push hl
	pop iy				; IY = this = left + rowstride
	ld h,a				; H = rotation page
	ld d,a
	inc d				; D = the next one
	exx
	pop bc				; BC' = the screen
	pop hl				; HL' = the background
	ld d,_jsp_imask_tbl/256		; D' = the mask table page
	exx
	jp dk_imask_m

	ELSE
;; ---- MASK2, rotated (IY = the background tile) ----
	public dc_mask2_rot
dc_mask2_rot:
	push de
	pop iy				; IY = the background
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	inc hl				; HL -> w
	jp nz,dc_mask2_notlb
	inc hl				; j == 0: left border
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	jp dk_mask2_b			; HL = graphic, D = rotation page

dc_mask2_rb:				; j == w: right border.  A = w,
	dec a				; DE = rowgraph, HL -> page
	jr z,dc_mask2_rb1		; a sprite of one column
	ld ixl,a			; w - 1 columns to step over
	ld a,(hl)
	inc a
	ld ixh,a			; the next rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
dc_mask2_rb_mul:
	add hl,de
	dec ixl
	jr nz,dc_mask2_rb_mul		; HL = rowgraph + (w - 1) * rowstride
	ld d,ixh
	jp dk_mask2_b
dc_mask2_rb1:
	ld a,(hl)
	inc a				; the next rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	jp dk_mask2_b

dc_mask2_midn:				; middle, j >= 2.  A = j - 1, DE = rowgraph,
	ld ixl,a			; HL -> page
	ld a,(hl)
	ld ixh,a			; rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
dc_mask2_midn_mul:
	add hl,de
	dec ixl
	jr nz,dc_mask2_midn_mul		; HL = left = rowgraph + (j - 1) * rowstride
	ld a,ixh			; rotation page
	push hl
	pop ix				; IX = left
	add hl,de
	ex de,hl			; DE = this = left + rowstride
	ld h,a
	jp dk_mask2_m

dc_mask2_notlb:				; A = j, DE = rowgraph, HL -> w
	cp (hl)				; Z: j == w
	inc hl				; HL -> page
	jr z,dc_mask2_rb
	dec a
	jr nz,dc_mask2_midn
	ld ixl,e			; middle, j == 1: left = rowgraph
	ld ixh,d			; IX = left
	inc hl				; HL -> rowstride
	ld a,(hl)
	add a,e
	ld e,a
	inc hl
	ld a,(hl)
	adc a,d
	ld d,a				; DE = this = rowgraph + rowstride
	dec hl
	dec hl
	ld h,(hl)			; H = rotation page
	jp dk_mask2_m
	ENDIF				; IMASK / MASK2
	ENDIF				; not FAST

	ELSE
;; ====================================================================
;; Pixel model, M1 / M0: the cell spans COLBYTES byte columns [B0 ..
;; B0 + COLBYTES - 1], B0 = col << CELLSHIFT; the sprite's footprint covers
;; byte columns c0 .. c0 + w.  The ones of the cell it covers are one range,
;; from lo = max( B0, c0 ) (sprite column j0 = lo - c0, slot lo - B0), n =
;; min( B0 + COLBYTES - 1 - lo, w - j0 ) + 1 of them.  The tile's columns
;; before and after the range are copied to the screen, the range is drawn
;; by the kernels, one byte column at a time.
;;
;; The range is drawn by one loop per kind of sprite (stage C6): the entry's
;; fields are read once, the loop keeps the graphic, screen and background
;; pointers of the byte column in registers (and on the stack across a
;; kernel), and steps them by additions.  A rotated sprite's range is: the
;; left border if it starts at j = 0, the middle columns, the right border if
;; it ends at j = w (and w != 0).  The tile's columns after the range are
;; copied from pointers worked out before it (dcb_after, dcb_scr, dcb_bg).
;; In section smc_user: the rotated loops patch the rowstride and the page
;; into their operands once per cell.
;; ====================================================================

	section smc_user

;; In: HL -> the entry's ncols (+5), B = col, C = the dirty bits not yet
;; looked at
dc_single:
	push bc				; the loop's B and C
	dec hl
	push hl
	pop ix				; IX -> +4: (ix+4) kind, (ix+5) rowgraph,
					; (ix+7) c0, (ix+8) w, (ix+9) page,
					; (ix+10) rowstride
	ld hl,(rd_row_cell)
	ld e,b
	ld d,0
	add hl,de			; HL = cell = row * COLS + col
	push hl
	add hl,hl
	ld de,_jsp_btt
	add hl,de			; HL = &jsp_btt[ cell ]
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = the tile: its byte column 0
	pop hl
;; dc_single_bg: the same with another background (T11: the top sprite of a
;; cell with two or more, over the scratch of lib/cpc/jsp_covered.asm).
;; In: IX -> the entry's +4, HL = cell, DE = the background (COLBYTES
;; columns of 8 bytes, as a tile), B = col; the loop's B and C on the stack
dc_single_bg:
	REPT JSP_GEOM_CELLSHIFT
	add hl,hl
	ENDR				; cell << CELLSHIFT = row * 80 + B0
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld h,a				; HL = the screen line 0 of byte column B0

	;; the covered range
	ld a,b
	REPT JSP_GEOM_CELLSHIFT
	add a,a
	ENDR				; A = B0
	sub (ix+7)			; B0 - c0
	jr nc,dcb_lo_b0
	neg				; B0 < c0: lo = c0, the slot c0 - B0
	ld c,a
	xor a				; j0 = 0
	jr dcb_lo
dcb_lo_b0:
	ld c,0				; lo = B0: slot 0, j0 = B0 - c0
dcb_lo:
	ld b,a				; B = j0
	ld a,(ix+8)
	sub b
	ld iyl,a			; IYL = w - j0
	ld a,JSP_GEOM_COLBYTES-1
	sub c				; A = COLBYTES - 1 - slot
	cp iyl
	jr c,dcb_nset
	ld a,iyl
dcb_nset:
	inc a
	ld iyh,a			; IYH = n
	add a,c
	neg
	add a,JSP_GEOM_COLBYTES
	ld (dcb_after),a		; the columns after the range
	ld a,c
	or a
	jr z,dcb_before_done
	ld iyl,a			; the columns before the range: the tile's
	call dcb_copy			; (keeps IYH; uses BC)
	ld b,0				; j0 = 0 when the range starts after B0
dcb_before_done:
	;; HL = the screen line 0 of lo, DE = its tile column
	ld a,(dcb_after)
	or a
	jr z,dcb_no_after
	push hl
	ld a,iyh
	add a,l
	ld l,a				; (a cell never straddles a screen page)
	ld (dcb_scr),hl			; the screen of the first column after
	ld a,iyh
	add a,a
	add a,a
	add a,a				; 8 * n
	add a,e
	ld l,a
	adc a,d
	sub l
	ld h,a
	ld (dcb_bg),hl			; ... and its tile column
	pop hl
dcb_no_after:
	ld c,iyh			; C = n
	ld a,(ix+4)			; kind
	add a,a				; carry = MASK2 / IMASK, sign = rotated
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	jr c,dcb_m2n
	ELSE
	jp c,dcb_mask
	jp m,dcb_l1r
	ENDIF

;; ---- the loops.  In: HL = the screen of lo, DE = its tile column, B = j0,
;; C = n, IX -> the entry's +4 ----

;; ---- LOAD1, x-aligned: G = rowgraph + j * rowstride ----
	public dcb_l1n
dcb_l1n:
	push hl				; the screen
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	inc b
	jr dcb_l1n_g0
dcb_l1n_mul:
	add hl,de
dcb_l1n_g0:
	djnz dcb_l1n_mul		; HL = G = rowgraph + j0 * rowstride
	ld ixl,c			; IXL = columns left
	pop bc				; BC = the screen
dcb_l1n_col:
	push hl
	call dk_load1_n			; (keeps DE and IX)
	pop hl
	dec ixl
	jp z,dcb_range_done
	add hl,de			; G + rowstride
	inc c				; the next screen byte column
	ld a,b
	sub 0x38
	ld b,a				; back to line 0
	jr dcb_l1n_col

	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
;; ---- IMASK, x-aligned ----
	public dcb_imn
dcb_imn:
	push de				; the background
	push hl				; the screen
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	ld (dcb_imn_rs+1),de
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	inc b
	jr dcb_imn_g0
dcb_imn_mul:
	add hl,de
dcb_imn_g0:
	djnz dcb_imn_mul		; HL = G = rowgraph + j0 * rowstride
	ex de,hl
	ld iyl,e
	ld iyh,d			; IY = G
	ld ixl,c			; IXL = columns left
	pop bc				; BC = the screen
	pop de				; DE = the background
dcb_imn_col:
	call dk_imask_n			; DE = background + 7 after it (keeps IX and IY)
	dec ixl
	jp z,dcb_range_done
	inc de				; the next column of the background
	ex de,hl
dcb_imn_rs:
	ld de,0				; patched: rowstride
	add iy,de			; G + rowstride
	ex de,hl			; DE = the background
	inc c
	ld a,b
	sub 0x38
	ld b,a
	jr dcb_imn_col

	ELSE
;; ---- MASK2, x-aligned ----
	public dcb_m2n
dcb_m2n:
	push de				; the background
	push hl				; the screen
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	inc b
	jr dcb_m2n_g0
dcb_m2n_mul:
	add hl,de
dcb_m2n_g0:
	djnz dcb_m2n_mul		; HL = G = rowgraph + j0 * rowstride
	ld iyl,c			; IYL = columns left
	pop bc				; BC = the screen
	pop de				; DE = the background
dcb_m2n_col:
	push hl
	call dk_mask2_n			; DE = background + 7 after it (keeps IX and IY)
	pop hl
	dec iyl
	jp z,dcb_range_done
	inc de				; the tile's next column
	push de
	ld e,(ix+10)
	ld d,(ix+11)
	add hl,de			; G + rowstride
	pop de
	inc c
	ld a,b
	sub 0x38
	ld b,a
	jr dcb_m2n_col
	ENDIF

;; ---- MASK2 / IMASK: x-aligned or rotated ----
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	ELSE
dcb_mask:
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	jp p,dcb_imn
	jp dcb_imr
	ELSE
	jp p,dcb_m2n
	jp dcb_m2r
	ENDIF

;; ---- a rotated sprite: the per-cell constants ----
;; The rotation page and the rowstride go into the operands of the middle
;; loops; dcb_rb = the range ends with the right border (its last column j
;; is w, and not 0), dcb_n = the columns before it.  Out: HL = the screen,
;; DE = the background, B = j0, C = n, flags of dcb_rb (Z: no right border).
	MACRO DCB_ROT_SET pg, rs
	LOCAL rset_no, rset_done
	ld a,(ix+9)
	ld (pg+1),a			; the rotation page
	push de
	ld e,(ix+10)
	ld d,(ix+11)
	ld (rs+1),de			; the rowstride
	pop de
	ld a,b
	add a,c
	dec a				; the range's last j
	jr z,rset_no			; j = 0 is the left border
	cp (ix+8)
	jr nz,rset_no
	dec c				; the right border is drawn after the others
	jr rset_done			; (A = w, not 0)
rset_no:
	xor a
rset_done:
	ld (dcb_rb),a
	ENDM

;; ---- LOAD1, rotated ----
	public dcb_l1r
dcb_l1r:
	DCB_ROT_SET dcb_l1r_pg, dcb_l1r_rs
	ld iyl,c			; IYL = the columns before the right border
	push hl				; the screen
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph = G of column 0
	ld a,b
	or a
	jr z,dcb_l1r_lb
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	dec b
	jr z,dcb_l1r_left
dcb_l1r_mul:
	add hl,de
	djnz dcb_l1r_mul
dcb_l1r_left:				; HL = the column on the left of j0
	pop bc				; BC = the screen
	push hl
	pop ix				; IX = left
	ld a,iyl
	or a
	jr nz,dcb_l1r_col
	jr dcb_l1r_end			; only the right border
dcb_l1r_lb:				; j0 = 0: the left border
	pop bc				; BC = the screen
	ld d,(ix+9)			; D = rotation page
	push hl
	pop ix				; IX = G: the left of the next column
	call dk_load1_b			; (keeps IX and IY)
	inc c
	ld a,b
	sub 0x38
	ld b,a
	dec iyl
	jr z,dcb_l1r_end
dcb_l1r_col:				; a middle column: IX = left, BC = the screen
	ld e,ixl
	ld d,ixh
	ex de,hl
dcb_l1r_rs:
	ld de,0				; patched: rowstride
	add hl,de
	ex de,hl			; DE = this = left + rowstride
	push de
dcb_l1r_pg:
	ld h,0				; patched: rotation page
	call dk_load1_m			; (keeps IY)
	pop ix				; IX = left = this
	inc c
	ld a,b
	sub 0x38
	ld b,a
	dec iyl
	jr nz,dcb_l1r_col
dcb_l1r_end:
	ld a,(dcb_rb)
	or a
	jp z,dcb_range_done
	push ix
	pop hl				; HL = the last column: what it pushes out
	ld a,(dcb_l1r_pg+1)
	inc a
	ld d,a				; D = the next rotation page
	call dk_load1_b
	jp dcb_range_done

	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
;; ---- IMASK, rotated ----
	public dcb_imr
dcb_imr:
	DCB_ROT_SET dcb_imr_pg, dcb_imr_rs
	ld a,c
	ld (dcb_n),a			; the columns before the right border
	ld iyl,e
	ld iyh,d			; IY = the background
	push hl				; the screen
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph = G of column 0
	ld a,b
	or a
	jr z,dcb_imr_lb
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	dec b
	jr z,dcb_imr_left
dcb_imr_mul:
	add hl,de
	djnz dcb_imr_mul
dcb_imr_left:				; HL = the column on the left of j0
	pop bc				; BC = the screen
	push hl
	pop ix				; IX = left
	ld a,(dcb_n)
	or a
	jr nz,dcb_imr_mid
	jr dcb_imr_end			; only the right border
dcb_imr_lb:				; j0 = 0: the left border
	pop bc				; BC = the screen
	ld a,(ix+9)			; rotation page
	push hl
	pop ix				; IX = G: the left of the next column
	ld h,a
	call dk_imask_b			; (keeps IX and IY; B at line 4)
	inc c
	res 5,b				; back to line 0
	ld de,8
	add iy,de			; the tile's next column
	ld hl,dcb_n
	dec (hl)
	jr z,dcb_imr_end
dcb_imr_mid:				; the middle columns: IX = left
	;; IY = this, the screen and the background in the alternate set
	push bc
	push iy
	exx
	pop hl				; HL' = the background
	pop bc				; BC' = the screen
	ld d,_jsp_imask_tbl/256		; D' = the mask table page
	exx
	push ix
	pop iy				; IY = left (+ rowstride: this, in the loop)
	ld a,(dcb_n)
	ld c,a				; C = columns
dcb_imr_pg:
	ld h,0				; patched: rotation page (the kernel keeps H)
dcb_imr_col:
dcb_imr_rs:
	ld de,0				; patched: rowstride
	add iy,de			; IY = this = left + rowstride
	ld d,h
	inc d				; D = the next rotation page
	call dk_imask_m			; (keeps BC, H, IX, IY)
	push iy
	pop ix				; IX = left = this
	exx
	inc hl				; the tile's next column
	inc c				; the next screen byte column
	ld a,b
	sub 0x38
	ld b,a
	exx
	dec c
	jr nz,dcb_imr_col
	exx
	push hl
	push bc
	exx
	pop bc				; BC = the screen
	pop iy				; IY = the background
dcb_imr_end:
	ld a,(dcb_rb)
	or a
	jp z,dcb_range_done
	ld a,(dcb_imr_pg+1)		; IX = the last column: what it pushes out
	inc a
	ld h,a				; H = the next rotation page
	call dk_imask_b
	jp dcb_range_done

	ELSE
;; ---- MASK2, rotated ----
	public dcb_m2r
dcb_m2r:
	DCB_ROT_SET dcb_m2r_pg, dcb_m2r_rs
	ld a,c
	ld (dcb_n),a			; the columns before the right border
	push de
	pop iy				; IY = the background
	push hl				; the screen
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph = G of column 0
	ld a,b
	or a
	jr z,dcb_m2r_lb
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	dec b
	jr z,dcb_m2r_left
dcb_m2r_mul:
	add hl,de
	djnz dcb_m2r_mul
dcb_m2r_left:				; HL = the column on the left of j0
	pop bc				; BC = the screen
	push hl
	pop ix				; IX = left
	ld a,(dcb_n)
	or a
	jr nz,dcb_m2r_col
	jr dcb_m2r_end			; only the right border
dcb_m2r_lb:				; j0 = 0: the left border
	pop bc				; BC = the screen
	ld d,(ix+9)			; D = rotation page
	push hl				; G: the left of the next column
	call dk_mask2_b			; (keeps IY; not IXL)
	pop ix				; IX = left
	inc c
	ld a,b
	sub 0x38
	ld b,a
	ld de,8
	add iy,de			; the tile's next column
	ld hl,dcb_n
	dec (hl)
	jr z,dcb_m2r_end
dcb_m2r_col:				; a middle column: IX = left, BC = the screen,
	ld e,ixl			; IY = the background
	ld d,ixh
	ex de,hl
dcb_m2r_rs:
	ld de,0				; patched: rowstride
	add hl,de
	ex de,hl			; DE = this = left + rowstride
	push de
dcb_m2r_pg:
	ld h,0				; patched: rotation page
	call dk_mask2_m			; (keeps IX and IY)
	pop ix				; IX = left = this
	inc c
	ld a,b
	sub 0x38
	ld b,a
	ld de,8
	add iy,de			; the tile's next column
	ld hl,dcb_n
	dec (hl)
	jr nz,dcb_m2r_col
dcb_m2r_end:
	ld a,(dcb_rb)
	or a
	jp z,dcb_range_done
	push ix
	pop hl				; HL = the last column: what it pushes out
	ld a,(dcb_m2r_pg+1)
	inc a
	ld d,a				; D = the next rotation page
	call dk_mask2_b
	jp dcb_range_done
	ENDIF				; IMASK / MASK2
	ENDIF				; not FAST

;; ---- the tile's columns after the range ----
	public dcb_range_done
dcb_range_done:
	ld a,(dcb_after)
	or a
	jr z,dcb_done
	ld iyl,a
	ld de,(dcb_bg)			; DE = the tile's column after the range
	ld hl,(dcb_scr)			; HL = its screen column
	call dcb_copy
dcb_done:
	pop bc				; the loop's B and C
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_spr_bits		; dirty cells left in this byte
	jp rd_byte_done

;; ---- dcb_copy: IYL tile columns to the screen ----
;; In: DE = the tile's column (8 bytes each, column-major), HL = its screen
;; line 0, IYL = columns (not 0).  Out: DE, HL at the next column.  Uses BC.
;; Unrolled per column (X4): the line step is ADD HL,BC, BC = 0x800, and
;; line 7 goes back to line 0 of the next column with SUB 0x38 / INC L.
	public dcb_copy
dcb_copy:
	ld bc,0x0800
dcb_copy_col:
	REPT 7
	ld a,(de)
	ld (hl),a
	inc de				; a tile may straddle a page
	add hl,bc			; next pixel line: + 0x800
	ENDR
	ld a,(de)
	ld (hl),a
	inc de
	ld a,h
	sub 0x38
	ld h,a				; back to line 0
	inc l				; next byte column
	dec iyl
	jr nz,dcb_copy_col
	ret

	section bss_compiler
dcb_n:		ds 1			; rotated: the columns before the right border
dcb_rb:		ds 1			; rotated: not 0 if the range ends with the right border
dcb_after:	ds 1			; the tile's columns after the range
dcb_scr:	ds 2			; the screen line 0 of the first of them
dcb_bg:		ds 2			; ... and its tile column
	ENDIF				; JSP_GEOM_COLBYTES
	ENDIF				; IFNDEF CPC_MODE1_MONO
	ENDIF				; JSP_TARGET_CPC
