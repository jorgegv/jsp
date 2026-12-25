;; CPC jsp_draw_mono — MONO (CPC_MODE1_MONO): the cells sprites cover, drawn
;; straight to the screen with the 1bpp -> Mode-1 expansion in the kernels
;; (assembly; X5, doc/CPC-SPEED-OPTIMIZATION.md stage C5).
;;
;; MONO draws plain 1bpp sprites and tiles (the Mode-2 / SP1 format) on a
;; Mode-1 screen: a source pixel is a pen 0 / pen 1 Mode-1 pixel, so a Mode-1
;; byte shows 4 source pixels in its high nibble (its low nibble is 0).  A
;; 1bpp source byte spans two Mode-1 byte columns: sprite column j (its
;; Mode-1 byte columns from c0) shows nibble j & 1 (0: the high one) of
;; source column q = j >> 1, shifted right by xrot (0..3) pixels.  The
;; rotation tables of a MONO build are the 1bpp ones (IN( s, v ) = v >> s,
;; CARRY( s, v ) = v << ( 8 - s ), s = 1..3; include/jsp_rottbl_formula.h),
;; so the 4 pixels of column j are a nibble of the 1bpp rotated byte
;;
;;     R( q ) = IN( s, b[ q ] ) | CARRY( s, b[ q - 1 ] )
;;
;; the high nibble for j even, the low one for j odd (whose left pixels come
;; from b[ q ] itself: CARRY( s, b[ q - 1 ] ) only reaches the high nibble,
;; so R = IN( s, b[ q ] ) there).  b[ -1 ] and the spill column b[ cols ] are
;; transparent: a dummy column (MASK2: (0xFF, 0) pairs, LOAD1: 0), which
;; gives what the border kernels give because CARRY( s, 0xFF ) =
;; ~IN( s, 0xFF ) and IN( s, 0 ) = CARRY( s, 0 ) = 0.  The background G is a
;; byte of the 1bpp tile, whose high nibble (pb = 0) or low nibble (pb = 1)
;; the cell shows, or a byte of a Mode-1 scratch (lib/cpc/jsp_covered.asm,
;; pb = 0: its high nibble).  Everything is computed in the nibble the
;; sprite's column takes (ps = j & 1) and the result moved to the high one:
;;
;;   // one byte column, line n; Rm, Rg: R() of the mask and graph bytes
;;   // (no rotation: the bytes themselves), ALIGN( v, p ) = p ? v << 4 : v
;;   MASK2: scr = ( ( ALIGNED( G, pb, ps ) & Rm ) | Rg ) aligned from ps
;;          = ( ( ( pb ? G << 4 : G ) & Rm ) | Rg ) & 0xF0          (ps = 0)
;;          = ( ( ( pb ? G : G >> 4 ) & Rm ) | Rg ) << 4            (ps = 1)
;;   LOAD1: scr = ps ? Rg << 4 : Rg & 0xF0
;;
;; which is byte for byte what the C4 MONO compositor wrote: the selected
;; nibbles expanded to Mode-1 bytes (graph g & 0xF0 / g << 4, mask both
;; planes), shifted with the Mode-1 tables and composited over the expanded
;; tile (tests/cpc/shift_test_mode1_mono.c checks the identity).
;;
;; Frame entry fields (lib/cpc/jsp_frame.asm), from IX -> +4:
;;   (ix+4) kind  (ix+5) rowgraph(w)  (ix+7) dj / c0  (ix+8) w  (ix+9) page
;;   (ix+10) rowstride(w)
;;
;; C reference of one byte column (dc_col):
;;
;;   void mono_column( f, j, scr, G, pb ) {
;;       uint8_t *p = f->rowgraph + ( j >> 1 ) * f->rowstride;   // 16-bit
;;       if ( f->page == NOROT )                     // xrot 0
;;           kernel_nr[ type ][ j & 1 ][ pb ]( p, G, scr );
;;       else if ( j & 1 )
;;           kernel_r1[ type ][ pb ]( p, G, scr, f->page );
;;       else {
;;           // (computed as left = rowgraph + ( q - 1 ) * rowstride, p = left
;;           // + rowstride: the same 16-bit values)
;;           left = j ? p - f->rowstride : dummy;
;;           if ( ( f->kind & 0x40 ) && j == f->w )   // the spill column
;;               p = dummy;
;;           kernel_r0[ type ][ pb ]( p, left, G, scr, f->page );
;;       }
;;   }
;;
;; Registers: IX and IY are used (jsp_redraw saves and restores IX; IY is
;; not preserved); the alternate set is not.  Stack: the loop's B and C, the
;; rotation page and the left column in DC_R0; the pixel model also saves IX
;; and DE around the cell's first byte column.
;;
;; With JSP_MONO_PENS all of this is replaced by lib/cpc/jsp_mono_pens.inc.

	IFDEF JSP_TARGET_CPC
	IFDEF CPC_MODE1_MONO

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLBYTES / CELLSHIFT

	extern _jsp_btt
	extern _jsp_rottbl
	extern rd_row_cell		; lib/cpc/jsp_redraw.asm
	extern rd_byte_done
	extern rd_spr_bits		; lib/cpc/jsp_covered.asm
	extern cc_scratch

;; the rotation tables of a MONO build are the 1bpp ones (the oracle,
;; tools/cpc-oracle/cpco.py, gives this library those)
	public JSP_MONO_ROTTBL_1BPP
	defc JSP_MONO_ROTTBL_1BPP = 1

	IFDEF JSP_MONO_PENS
	INCLUDE "jsp_mono_pens.inc"	; sprites in pens 1-3: its own kernels
	ELSE

	public dc_single
	IF JSP_GEOM_COLBYTES > 1
	public dc_single_bg		; the top sprite of a cell with more (T11)
	ELSE
	public dc_top
	ENDIF
	public mc_col			; (lib/cpc/jsp_covered.asm)
	public mono_dummy_m2
	public mono_dummy_l1
	;; and, declared at their labels, the hot internal entry points: map-based
	;; profilers book an address under the public label at or below it

	defc DC_NOROT = _jsp_rottbl/256 - 2	; the page of an x-aligned sprite

	section code_compiler

;; ---- the next pixel line of the byte column: + 0x800 ----
	MACRO DK_STEP
	ld a,b
	add a,8
	ld b,a
	ENDM

;; ---- the end of a kernel ----
;; JSP_LONE_SPRITES: few cells come here, so the kernels draw the 8 lines in two
;; turns of 4 to be shorter.  IX goes on by step, IY by 4 (step 0: neither).
;; One byte column per cell: the cell is done, back to the row's sprite loop.
;; Pixel model: back to the column loop of the cell.
	MACRO DK_END top, step
	IFDEF JSP_LONE_SPRITES
	bit 5,b				; line 4: the second turn
	ret z
	IF step
	push de
	ld de,step
	add ix,de
	ld e,4
	add iy,de
	pop de
	ENDIF
	jp top
	ELSE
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
	ENDIF
	ENDM

;; nibble moves: the high nibble to the low one (rotate), the low nibble to
;; the high one with the low nibble 0 (shift)
	MACRO NIB_SWAP
	rrca
	rrca
	rrca
	rrca
	ENDM
	MACRO NIB_UP
	add a,a
	add a,a
	add a,a
	add a,a
	ENDM

;; ====================================================================
;; The kernels: 8 lines unrolled, BC = the screen line 0 of the byte column
;; ====================================================================

	IFDEF JSP_LONE_SPRITES
	defc DK_LINES = 4		; lines a turn
	defc DK_LAST  = 4		; the line that does not step on: none
	defc DK_SPAN  = 0x40		; how far a kernel leaves B
	ELSE
	defc DK_LINES = 8
	defc DK_LAST  = 7
	defc DK_SPAN  = 0x38
	ENDIF

;; ---- MASK2, rotated, ps = 0.  In: DE = this column, IX = the column on
;; its left (both (mask, graph) pairs), H = rotation page, IY = background ----
	MACRO KM_M2_R0 pb
	LOCAL dk_top
dk_top:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	IF n < DK_LINES
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; IN( mask )
	inc h
	ld l,(ix+2*n)
	or (hl)				; | CARRY( left mask ): Rm
	IF pb
	NIB_SWAP
	and (iy+n)			; & the tile's low nibble
	NIB_UP
	ELSE
	and (iy+n)			; & G
	ENDIF
	ld l,(ix+2*n+1)
	or (hl)				; | CARRY( left graph )
	dec h
	ex de,hl			; (the rotation page waits in D)
	ld e,(hl)
	IF n < DK_LAST
	inc hl
	ENDIF
	ex de,hl
	or (hl)				; | IN( graph )
	and 0xF0
	ld (bc),a
	IF n < DK_LAST
	DK_STEP
	ENDIF
	ENDIF
	ENDR
	DK_END dk_top, 8
	ENDM

;; ---- MASK2, rotated, ps = 1.  In: IX = this column, H = rotation page,
;; IY = background ----
	MACRO KM_M2_R1 pb
	LOCAL dk_top
dk_top:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	IF n < DK_LINES
	ld a,(iy+n)
	IF pb = 0
	NIB_SWAP			; the high nibble of G to the low one
	ENDIF
	ld l,(ix+2*n)
	and (hl)			; & IN( mask )
	ld l,(ix+2*n+1)
	or (hl)				; | IN( graph )
	NIB_UP
	ld (bc),a
	IF n < DK_LAST
	DK_STEP
	ENDIF
	ENDIF
	ENDR
	DK_END dk_top, 8
	ENDM

;; ---- MASK2, no rotation.  In: IX = this column, IY = background ----
	MACRO KM_M2_N ps, pb
	LOCAL dk_top
dk_top:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	IF n < DK_LINES
	ld a,(iy+n)
	IF ps = 0 && pb = 1
	NIB_UP				; the low nibble of G to the high one
	ENDIF
	IF ps = 1 && pb = 0
	NIB_SWAP			; the high nibble of G to the low one
	ENDIF
	and (ix+2*n)			; & mask
	or (ix+2*n+1)			; | graph
	IF ps
	NIB_UP
	ELSE
	and 0xF0
	ENDIF
	ld (bc),a
	IF n < DK_LAST
	DK_STEP
	ENDIF
	ENDIF
	ENDR
	DK_END dk_top, 8
	ENDM

	public km_m2_r0_0
km_m2_r0_0:	KM_M2_R0 0
	public km_m2_r0_1
km_m2_r0_1:	KM_M2_R0 1
	public km_m2_r1_0
km_m2_r1_0:	KM_M2_R1 0
	public km_m2_r1_1
km_m2_r1_1:	KM_M2_R1 1
	public km_m2_n0_0
km_m2_n0_0:	KM_M2_N 0, 0
	public km_m2_n0_1
km_m2_n0_1:	KM_M2_N 0, 1
	public km_m2_n1_0
km_m2_n1_0:	KM_M2_N 1, 0
	public km_m2_n1_1
km_m2_n1_1:	KM_M2_N 1, 1

;; ---- LOAD1, rotated, ps = 0.  In: DE = this column, IX = the column on
;; its left, H = rotation page ----
	public km_l1_r0
km_l1_r0:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	IF n < DK_LINES
	ld a,(de)
	IF n < DK_LAST
	inc de
	ENDIF
	ld l,a
	ld a,(hl)			; IN( graph )
	inc h
	ld l,(ix+n)
	or (hl)				; | CARRY( left graph )
	dec h
	and 0xF0
	ld (bc),a
	IF n < DK_LAST
	DK_STEP
	ENDIF
	ENDIF
	ENDR
	DK_END km_l1_r0, 4

;; ---- LOAD1, rotated, ps = 1.  In: IX = this column, H = rotation page ----
	public km_l1_r1
km_l1_r1:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	IF n < DK_LINES
	ld l,(ix+n)
	ld a,(hl)			; IN( graph )
	NIB_UP
	ld (bc),a
	IF n < DK_LAST
	DK_STEP
	ENDIF
	ENDIF
	ENDR
	DK_END km_l1_r1, 4

;; ---- LOAD1, no rotation.  In: HL = this column ----
	MACRO KM_L1_N ps
	LOCAL dk_top
dk_top:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	IF n < DK_LINES
	ld a,(hl)
	IF n < DK_LAST
	inc hl
	ENDIF
	IF ps
	NIB_UP
	ELSE
	and 0xF0
	ENDIF
	ld (bc),a
	IF n < DK_LAST
	DK_STEP
	ENDIF
	ENDIF
	ENDR
	DK_END dk_top, 0
	ENDM

	public km_l1_n0
km_l1_n0:	KM_L1_N 0
	public km_l1_n1
km_l1_n1:	KM_L1_N 1

;; ====================================================================
;; dc_col: one byte column of a sprite, to the screen
;; In: IX -> the entry's +4, E = j (the sprite column: 0 .. w), D = pb,
;; IY = background (MASK2), BC = the screen line 0 of the byte column.
;; Jumps into the kernel (byte cell: the kernel goes back to the row's sprite
;; loop; pixel cell: dc_col is called, the kernel returns).  IX is lost.
;; dc_col_m2 / dc_col_l1: the same for a sprite whose kind is known (the
;; byte-cell dc_single tests it to leave the tile out of a LOAD1 cell).
;;
;; A rotated column with ps = 0 takes the column on its left too: the
;; repeated addition stops there (left = rowgraph + ( q - 1 ) * rowstride)
;; and this = left + rowstride (stage C6); each kernel has its own copy of
;; that code (DC_R0), so no kernel address goes through the stack.
;; ====================================================================

;; ---- DC_P: HL = P = rowgraph + q * rowstride, q = E >> 1.  In: HL =
;; rowgraph.  Uses A; keeps DE ----
	MACRO DC_P
	LOCAL p_mul, p_done
	ld a,e
	srl a				; A = q = j >> 1, the source column
	jr z,p_done
	push de
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
p_mul:
	add hl,de
	dec a
	jr nz,p_mul
	pop de
p_done:
	ENDM

;; ---- DC_R0 <kernel>, <dummy>: a rotated column with ps = 0 into its
;; kernel (DE = this, IX = left, H = rotation page).  In: HL = rowgraph,
;; A = rotation page, E = j (even), IX -> the entry's +4 ----
	MACRO DC_R0 kern, dummy
	LOCAL r0_mid, r0_mul, r0_left, r0_lb, r0_w, r0_wmul, r0_wleft
	ld d,a				; D = rotation page
	ld a,e
	or a
	jr z,r0_lb			; j == 0: left = the dummy column
	cp (ix+8)
	jr z,r0_w			; j == w: the spill column?
r0_mid:
	srl a				; A = q >= 1
	push de				; the rotation page
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	dec a
	jr z,r0_left
r0_mul:
	add hl,de
	dec a
	jr nz,r0_mul			; HL = left = rowgraph + ( q - 1 ) * rowstride
r0_left:
	push hl
	add hl,de			; HL = this = left + rowstride
	ex de,hl			; DE = this
	pop ix				; IX = left
	pop hl				; H = rotation page
	jp kern
r0_lb:
	ld ix,dummy			; IX = left = the dummy column
	ex de,hl			; DE = this = rowgraph, H = rotation page
	jp kern
r0_w:
	bit 6,(ix+4)			; kind: a spill column?
	jr z,r0_mid
	srl a				; A = q >= 1
	push de				; the rotation page
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	dec a
	jr z,r0_wleft
r0_wmul:
	add hl,de
	dec a
	jr nz,r0_wmul			; HL = left = the last column
r0_wleft:
	push hl
	pop ix				; IX = left
	pop hl				; H = rotation page
	ld de,dummy			; the spill column: this = the dummy
	jp kern
	ENDM

	;; ---- LOAD1 ----
	public dc_col_l1
dc_col_l1:
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	ld a,(ix+9)			; A = rotation page
	cp DC_NOROT
	jr z,dc_l1_nr
	bit 0,e
	jr nz,dc_l1_r1
	DC_R0 km_l1_r0, mono_dummy_l1

dc_l1_r1:				; ps = 1: this column only
	DC_P
	ld a,(ix+9)			; A = rotation page
	push hl
	pop ix				; IX = this = P
	ld h,a				; H = rotation page
	jp km_l1_r1

dc_l1_nr:				; no rotation: HL = this = P
	DC_P
	bit 0,e
	jp z,km_l1_n0
	jp km_l1_n1

	public dc_col
dc_col:
	bit 7,(ix+4)			; kind: MASK2?
	jp z,dc_col_l1

	;; ---- MASK2 ----
dc_col_m2:
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	ld a,(ix+9)			; A = rotation page
	cp DC_NOROT
	jr z,dc_m2_nr
	bit 0,e
	jr z,dc_m2_r0

dc_m2_r1:				; ps = 1: this column only
	DC_P
	ld a,(ix+9)			; A = rotation page
	push hl
	pop ix				; IX = this = P
	ld h,a				; H = rotation page
	bit 0,d
	jp z,km_m2_r1_0
	jp km_m2_r1_1

dc_m2_nr:				; no rotation
	DC_P
	push hl
	pop ix				; IX = this = P
	bit 0,e
	jr nz,dc_m2_n1
	bit 0,d
	jp z,km_m2_n0_0
	jp km_m2_n0_1
dc_m2_n1:
	bit 0,d
	jp z,km_m2_n1_0
	jp km_m2_n1_1

dc_m2_r0:				; ps = 0, rotated
	bit 0,d
	jr nz,dc_m2_r0_1
	DC_R0 km_m2_r0_0, mono_dummy_m2
dc_m2_r0_1:
	DC_R0 km_m2_r0_1, mono_dummy_m2

	IF JSP_GEOM_COLBYTES = 1
;; ====================================================================
;; One byte column per cell (byte-cell model)
;; ====================================================================

;; ---- a cell one sprite covers.  In: HL -> the entry's ncols (+5),
;; A = col - cmin, B = col, C = the dirty bits not yet looked at ----
dc_single:
	push bc				; the loop's B and C
	dec hl
	push hl
	pop ix				; IX -> +4
	add a,(ix+7)
	ld e,a				; E = j = col - cmin + dj
	ld a,b
	and 1
	ld d,a				; D = pb: the tile's low half in an odd column
	ld hl,(rd_row_cell)
	ld c,b
	ld b,0
	add hl,bc			; HL = cell = row * COLS + col (1999 at most)
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld b,a
	ld c,l				; BC = the cell's screen line 0
	bit 7,(ix+4)			; kind: LOAD1 does not read the background
	jp z,dc_col_l1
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
	push hl
	pop iy				; IY = the tile
	jp dc_col_m2

;; ---- the top sprite of a cell with two or more (T11): the background is
;; the Mode-1 scratch where the sprites below it were composited
;; (lib/cpc/jsp_covered.asm).  In: HL -> the entry's ncols (+5),
;; A = col - cmin, B = col; the loop's B and C on the stack ----
dc_top:
	dec hl
	push hl
	pop ix				; IX -> +4
	add a,(ix+7)
	ld e,a				; E = j
	ld d,0				; D = pb: the scratch shows its high nibble
	ld hl,(rd_row_cell)
	ld c,b
	ld b,0
	add hl,bc			; HL = cell
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld b,a
	ld c,l				; BC = the cell's screen line 0
	ld iy,cc_scratch		; IY = the background
	jp dc_col

	ELSE
;; ====================================================================
;; Pixel model: the cell spans 2 byte columns [B0, B0 + 1], B0 = col << 1,
;; the two nibbles of the 1bpp tile (pb = 0, 1); the sprite covers byte
;; columns c0 .. c0 + w.  The ones of the cell it covers are one range,
;; from lo = max( B0, c0 ) (sprite column j0 = lo - c0, slot lo - B0),
;; n = min( B0 + 1 - lo, w - j0 ) + 1 of them; the cell's other byte column
;; shows the background.  As the cell is covered, c0 <= B0 + 1: j0 = B0 - c0
;; is 0xFF (8 bits) exactly when the sprite starts in byte column B0 + 1.
;;
;; Stage C6: the two byte columns are drawn by straight-line code, one copy
;; for the tile (dc_single: slot k shows nibble k of the same bytes) and one
;; for the scratch (dc_single_bg: slot k at cc_scratch + 8 * k, its high
;; nibble), with the screen, the background and pb in registers (no memory
;; variables).  A kernel leaves B at line 7 (B + 0x38) and keeps IY.
;; ====================================================================

;; ---- the next byte column of the cell: line 0 of byte column B0 + 1 ----
	MACRO DCB_NEXT
	ld a,b
	sub DK_SPAN
	ld b,a				; back to line 0
	inc c				; byte column B0 + 1 (a cell never straddles a
					; 256-byte page of the screen)
	ENDM

;; In: HL -> the entry's ncols (+5), B = col, C = the dirty bits not yet
;; looked at
dc_single:
	push bc				; the loop's B and C
	dec hl
	push hl
	pop ix				; IX -> +4
	ld hl,(rd_row_cell)
	ld e,b
	ld d,0
	add hl,de			; HL = cell = row * COLS + col
	ld a,b
	add a,a				; A = B0
	sub (ix+7)
	ld e,a				; E = j0 = B0 - c0, or 0xFF
	push hl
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
	push hl
	pop iy				; IY = the tile (8 bytes: both byte columns)
	pop hl
	add hl,hl			; cell << 1 = row * 80 + B0
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld b,a
	ld c,l				; BC = the screen line 0 of byte column B0
	inc e
	jr z,dcs_c0			; the sprite starts in byte column B0 + 1
	dec e
	ld d,0				; slot 0: pb = 0
	push ix
	push de
	IFDEF JSP_LONE_SPRITES
	push iy
	ENDIF
	call dc_col			; sprite column j0 into byte column B0
	IFDEF JSP_LONE_SPRITES
	pop iy				; (its kernels move it)
	ENDIF
	pop de
	pop ix
	DCB_NEXT
	ld a,e
	cp (ix+8)
	jr z,dcs_last_bg		; j0 == w: the sprite ends in byte column B0
	inc e				; j0 + 1
	ld d,1				; slot 1: pb = 1
	call dc_col
	jr dcb_done
dcs_last_bg:
	call dcb_bg_lo			; byte column B0 + 1: the tile's low nibble
	jr dcb_done
dcs_c0:
	call dcb_bg_hi			; byte column B0: the tile's high nibble
	DCB_NEXT
	ld de,0x0100			; slot 1: pb = 1, j = 0
	call dc_col
dcb_done:
	pop bc				; the loop's B and C
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_spr_bits		; dirty cells left in this byte
	jp rd_byte_done

;; dc_single_bg: the top sprite of a cell with two or more (T11), over the
;; Mode-1 scratch of lib/cpc/jsp_covered.asm (slot k at cc_scratch + 8 * k,
;; its high nibble: pb = 0).  In: IX -> the entry's +4, HL = cell, B = col;
;; the loop's B and C on the stack
dc_single_bg:
	ld a,b
	add a,a				; A = B0
	sub (ix+7)
	ld e,a				; E = j0 = B0 - c0, or 0xFF
	add hl,hl			; cell << 1 = row * 80 + B0
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld b,a
	ld c,l				; BC = the screen line 0 of byte column B0
	ld iy,cc_scratch		; IY = slot 0
	ld d,0				; pb = 0 in both slots
	inc e
	jr z,dcsb_c0			; the sprite starts in byte column B0 + 1
	dec e
	push ix
	push de
	call dc_col			; sprite column j0 into byte column B0
	pop de
	pop ix
	DCB_NEXT
	ld iy,cc_scratch+8		; IY = slot 1
	ld a,e
	cp (ix+8)
	jr z,dcsb_last_bg		; j0 == w: the sprite ends in byte column B0
	inc e				; j0 + 1
	call dc_col
	jr dcb_done
dcsb_last_bg:
	call dcb_bg_hi			; byte column B0 + 1: slot 1
	jr dcb_done
dcsb_c0:
	call dcb_bg_hi			; byte column B0: slot 0
	DCB_NEXT
	ld iy,cc_scratch+8		; IY = slot 1
	ld e,0				; j = 0
	call dc_col
	jr dcb_done

;; ---- dcb_bg_hi / dcb_bg_lo: a byte column that shows the background: the
;; high / low nibble of IY's 8 bytes to the screen at BC.  Keeps IX, IY ----
	IFDEF JSP_LONE_SPRITES		; looped, to be shorter
	MACRO DCB_BG hi
	LOCAL db_line
	push iy
	pop hl
db_line:
	ld a,(hl)
	inc hl
	IF hi
	and 0xF0
	ELSE
	NIB_UP
	ENDIF
	ld (bc),a
	DK_STEP
	and 0x38
	jr nz,db_line
	ret
	ENDM
dcb_bg_hi:	DCB_BG 1
dcb_bg_lo:	DCB_BG 0
	ELSE
dcb_bg_hi:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	ld a,(iy+n)
	and 0xF0			; the high nibble
	ld (bc),a
	IF n < 7
	DK_STEP
	ENDIF
	ENDR
	ret
dcb_bg_lo:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	ld a,(iy+n)
	NIB_UP				; the low nibble
	ld (bc),a
	IF n < 7
	DK_STEP
	ENDIF
	ENDR
	ret
	ENDIF				; JSP_LONE_SPRITES
	ENDIF				; JSP_GEOM_COLBYTES


	section code_compiler
;; ====================================================================
;; mc_col: one byte column of a sprite composited into a Mode-1 scratch
;; slot (cells with two or more sprites: the ones below the top one;
;; lib/cpc/jsp_covered.asm).  Looped: these cells are rare.
;; In: IX -> the entry's +4, E = j, IY = the slot (8 bytes, high nibbles).
;; Preserves IX.  Uses A, BC, DE, HL, IY.
;;
;;   // this, left: as in dc_col (left = the dummy when not rotated or
;;   // ps = 1, where it does not reach the nibble)
;;   for ( n = 0; n < 8; n++ ) {
;;       m = MASK2 ? R( mask ) : 0; g = R( graph );   // R: as in dc_col
;;       if ( j & 1 ) { m <<= 4; g <<= 4; }
;;       slot[ n ] = ( ( slot[ n ] & m ) | g ) & 0xF0;
;;   }
;; ====================================================================
mc_col:
	push ix
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	ld a,e
	srl a				; A = q
	jr z,mc_col_p
	ld c,(ix+10)
	ld b,(ix+11)			; BC = rowstride
mc_col_mul:
	add hl,bc
	dec a
	jr nz,mc_col_mul
mc_col_p:				; HL = P = rowgraph + q * rowstride
	ld a,e
	and 1
	ld c,a				; C bit 0: ps
	ld a,(ix+4)
	and 0x80
	or c
	ld c,a				; C bit 7: MASK2
	ld b,(ix+9)			; B = rotation page
	push hl
	ld a,b
	cp DC_NOROT
	jr z,mc_col_ldummy		; no rotation: left is not read
	set 6,c				; C bit 6: rotated
	bit 0,c
	jr nz,mc_col_ldummy		; ps = 1: left does not reach the nibble
	ld a,e
	or a
	jr z,mc_col_ldummy		; j == 0: left = the dummy column
	ld a,l
	sub (ix+10)
	ld l,a
	ld a,h
	sbc a,(ix+11)
	ld h,a				; HL = left = P - rowstride
	jr mc_col_left
mc_col_ldummy:
	call mc_col_dummy
mc_col_left:
	ex (sp),hl			; HL = P, left on the stack
	bit 6,c
	jr z,mc_col_this
	bit 6,(ix+4)
	jr z,mc_col_this
	ld a,e
	cp (ix+8)
	jr nz,mc_col_this
	call mc_col_dummy		; the spill column: this = the dummy
mc_col_this:
	ex de,hl			; DE = this
	pop ix				; IX = left
	ld h,b				; H = rotation page
	ld b,8
mc_col_line:
	bit 7,c
	jr z,mc_col_l1
	ld a,(de)			; mask
	inc de
	bit 6,c
	jr z,mc_col_mnr
	ld l,a
	ld a,(hl)			; IN( mask )
	inc h
	ld l,(ix+0)
	or (hl)				; | CARRY( left mask )
	dec h
mc_col_mnr:
	inc ix
	bit 0,c
	jr z,mc_col_m0
	NIB_UP
mc_col_m0:
	and (iy+0)
	ld (iy+0),a			; slot & m
	jr mc_col_g
mc_col_l1:
	ld (iy+0),0			; LOAD1: m = 0
mc_col_g:
	ld a,(de)			; graph
	inc de
	bit 6,c
	jr z,mc_col_gnr
	ld l,a
	ld a,(hl)			; IN( graph )
	inc h
	ld l,(ix+0)
	or (hl)				; | CARRY( left graph )
	dec h
mc_col_gnr:
	inc ix
	bit 0,c
	jr z,mc_col_g0
	NIB_UP
mc_col_g0:
	or (iy+0)
	and 0xF0
	ld (iy+0),a
	inc iy
	djnz mc_col_line
	pop ix
	ret

;; HL = the dummy column of the type (C bit 7: MASK2)
mc_col_dummy:
	ld hl,mono_dummy_m2
	bit 7,c
	ret nz
	ld hl,mono_dummy_l1
	ret

	ENDIF				; JSP_MONO_PENS

	section code_compiler
;; the dummy columns of a border (read only)
mono_dummy_l1:		defs 8, 0	; LOAD1: no graph
mono_dummy_m2:		defb 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0	; MASK2: transparent
			defb 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0

	ENDIF				; CPC_MODE1_MONO
	ENDIF				; JSP_TARGET_CPC
