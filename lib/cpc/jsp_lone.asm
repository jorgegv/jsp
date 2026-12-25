;; CPC jsp_lone — JSP_LONE_SPRITES (CPC_MODE1_MONO, pixel cells): a sprite that
;; moved is drawn in one go, only its own lines; sprites that touch each other,
;; together.
;;
;; jsp_move_sprite() does not mark cells: it keeps the position the sprite was
;; drawn at (oldx, oldy) and sets flags.moved.  lo_pass, at the start of
;; jsp_redraw(), takes every moved sprite.  Its box is the lines and the cell
;; columns of the old and the new position together (whole cells if it is or was
;; not MASK2: such a sprite writes the padding too).  The sprite is lone if
;;   - no cell is dirty when the redraw starts;
;;   - the box touches the box of no other active sprite, moved or not;
;;   - the box is on the screen and in the clip rectangle, with no foreground
;;     cell, 8 cells wide at most;
;;   - it is MASK2 and moved less than 16 pixels in x and in y.
;; A lone sprite is composited over the tiles straight to the screen, a strip
;; one cell wide at a time: the lines of the box, each byte written once with
;; its final value.
;;
;; The sprites whose boxes touch another one, moved or not, are the group; all of
;; them together, if there are several knots.  Its strips are composited in a
;; buffer (lg_group); a strip that no moved sprite is or was in is right as it is.
;; Each of its sprites has to be as a lone one but for the touching; two of them in
;; the same column must touch, or a strip would have a gap that is not theirs to
;; draw; and a strip is LG_LINES lines at most.
;;
;; For any other moved sprite, and for all the group's if one fails, jsp_sprite_flush
;; marks the old and the new footprint, as jsp_move_sprite() does without the
;; option, and the walk draws it.  The walk is left out if there is nothing for it.
;;
;; The pass never clears a dirty bit: a cell that an interrupt routine marks
;; meanwhile stays dirty, for the walk or for the next redraw.
;;
;; The strip at cell column p of the sprite (p = 0: the column of its first
;; pixel) shows the source columns p (this) and p - 1 (left), shifted right by
;; s = xpos & 7, xrot = s & 3 with the rotation table and 4 by exchanging
;; nibbles:  R = this >> s | left << ( 8 - s );  screen = ( tile & Rm ) | Rg, a
;; column outside the sprite being transparent.
;;
;; JSP_MONO_PENS: the sprite's pen (its color & 3, 0: pen 1) decides what goes
;; to the two bit planes of the pens, as in lib/cpc/jsp_mono_pens.inc:
;;   P0 = ( tile & Rm ) | Rg, then ^ Rg if the pen is 2;  P1 = Rg, 0 if it is 1
;; and a screen byte is a nibble of P0 and, below it, the same one of P1.  The
;; kernels are the same for the three pens: lo_sprite patches their LO_PEN.
;; JSP_MONO_SECOND_PEN: a pixel with mask 1 and graph 1 is in the second pen; the
;; rule of the planes and mp_ops are in lib/cpc/jsp_mono_pens.inc too.

	IFDEF JSP_TARGET_CPC
	IFDEF JSP_LONE_SPRITES

	INCLUDE "jsp_cpc_geom.inc"

	extern _jsp_sprite_registry
	extern _jsp_sprite_registry_count
	extern _jsp_frame_sprites	; (its 16-byte entries hold the boxes here)
	extern _jsp_dtt
	extern _jsp_ftt
	extern _jsp_btt
	extern _jsp_rottbl
	extern _JSP_TYPE_MASK2
	extern _jsp_sprite_flush	; lib/cpc/jsp_sprite_defer.asm

	public lo_pass

	IFDEF JSP_MONO_SECOND_PEN
	extern mp_pens			; lib/cpc/jsp_mono_pens.inc
	extern mp_ops
;; HL, DE = the instructions of planes 0 and 1, to a kernel
	MACRO LO_PATCH op, op2, lines, odd
	ld (op),de
	ld (op + 8 + 4 * odd),hl
	IF lines = 2
	ld (op2),de
	ld (op2 + 8 + 4 * odd),hl
	ENDIF
	ENDM
	defc LO_LINES_1 = 1
	ELSE
	IFDEF JSP_MONO_PENS
;; the two bytes at a kernel's LO_PEN, by pen (A = P0, B = Rg)
	defc LO_PEN_1 = 0x06		; LD B,0
	defc LO_PEN_2 = 0xA8		; XOR B, NOP
	defc LO_PEN_3 = 0		; NOP, NOP
	MACRO LO_PATCH op, op2, lines
	ld (op),hl
	IF lines = 2
	ld (op2),hl
	ENDIF
	ENDM
;; lines a turn of the kernels that gain little from two (one column) or are
;; rare (s = 0, s = 4)
	defc LO_LINES_1 = 1
	ELSE
	defc LO_LINES_1 = 2
	ENDIF
	ENDIF

	section code_compiler

;; a box: +0 first line  +1 last line  +2 first cell column  +3 last one
;; +4 sprite(w)  +6 flags: bit 0: moved, bit 1: not to be drawn here, bit 2: it
;; touches another box
	defc LG_LINES = 64		; lines of a group's strip, at most
	IFDEF JSP_MONO_PENS
	defc LG_PLANES = 2
	ELSE
	defc LG_PLANES = 1
	ENDIF

;; ====================================================================
;; lo_pass.  Out: Z: the redraw is done, NZ: there are cells for the walk.
;; Uses everything but the alternate AF
;; ====================================================================
lo_pass:
	ld a,(_jsp_sprite_registry_count)
	or a
	jp z,lo_scan			; (no boxes)
	ld b,a				; B = sprites left
	ld c,0				; C = boxes
	ld hl,_jsp_sprite_registry
	ld ix,_jsp_frame_sprites
lo_box:
	ld e,(hl)
	inc hl
	ld d,(hl)
	inc hl
	ld iyl,e
	ld iyh,d			; IY = the sprite
	ld a,(iy+5)
	and 3
	cp 3
	jp nz,lo_box_next		; not initialized or not active
	push hl
	push bc
	ld (ix+4),e
	ld (ix+5),d
	ld b,(iy+4)			; B, C = first and last ypos
	ld c,b
	ld l,(iy+2)
	ld h,(iy+3)
	ld e,l				; DE, HL = first and last xpos
	ld d,h
	ld (ix+6),0
	bit 3,(iy+5)
	jr z,lo_box_size
	inc (ix+6)
	ld a,(iy+16)			; oldy
	cp b
	jr nc,lo_box_y
	ld b,a
	jr lo_box_dy
lo_box_y:
	ld c,a
lo_box_dy:
	ld a,c
	sub b
	cp 16
	call nc,lo_not_lone
	ld l,(iy+14)			; oldx
	ld h,(iy+15)
	or a
	sbc hl,de
	add hl,de
	jr nc,lo_box_dx
	ex de,hl			; oldx is the first one
lo_box_dx:				; DE, HL = first and last xpos
	push hl
	or a
	sbc hl,de
	ld a,l
	and 0xF0
	or h
	pop hl
	call nz,lo_not_lone
lo_box_size:
	ld (ix+0),b
	call lo_height
	dec a
	add a,c
	jr nc,lo_box_y1
	ld a,0xFF
lo_box_y1:
	ld (ix+1),a
	cp 200
	call nc,lo_not_lone
	ld a,(iy+1)			; cols
	ld b,0
	REPT 3
	add a,a
	rl b
	ENDR
	ld c,a
	dec bc
	add hl,bc			; HL = the last pixel column
	ld bc,-320
	add hl,bc
	jr nc,lo_box_x
	ld e,0				; not all on the screen: any column
	call lo_not_lone
	ld a,0xFF
	jr lo_box_x1
lo_box_x:
	ld bc,320			; HL = last - 320: + 320, >> 3
	add hl,bc
	srl h
	ld a,l
	rra
	srl a
	srl a
	srl d
	rr e
	srl e
	srl e
lo_box_x1:
	ld (ix+2),e
	ld (ix+3),a

	;; a sprite that is not MASK2, or that was not at the last redraw
	;; (flags.solid): it writes the whole of its cells
	ld a,(iy+5)
	res 4,(iy+5)
	and 0x10
	ld b,a
	ld a,(iy+8)
	cp _JSP_TYPE_MASK2 % 256	; (the tags are a few bytes together)
	jr z,lo_box_mask
	set 4,(iy+5)
	call lo_not_lone
	inc b
lo_box_mask:
	inc b
	djnz lo_box_whole
	jr lo_box_lines
lo_box_whole:
	ld a,(ix+0)
	and 0xF8
	ld (ix+0),a
	ld a,(ix+1)
	or 7
	ld (ix+1),a
lo_box_lines:
	ld a,(ix+6)
	dec a
	call z,lo_test			; the clip rectangle, foreground cells
	ld de,16
	add ix,de
	pop bc
	inc c
	pop hl
lo_box_next:
	dec b
	jp nz,lo_box

	;; ---- is any cell dirty? ----
	ld a,c
lo_scan:
	ld (lo_boxes),a
	ld hl,_jsp_dtt
	ld b,25
	xor a
lo_scan_row:
	REPT JSP_GEOM_DTT_ROWBYTES
	or (hl)
	inc l
	ENDR
	djnz lo_scan_row
	ld (lo_walk),a			; not 0: the walk has cells
	ld (lo_dirty),a
	ld c,a

	;; ---- boxes that touch each other: the group ----
	ld a,(lo_boxes)
	or a
	jp z,lo_end
	ld a,c
	or a
	jr nz,lo_draw_all		; a dirty cell: none is drawn here
	ld (lg_turn),a
lo_pairs:
	ld a,(lo_boxes)
	ld b,a				; B = boxes left
	ld ix,_jsp_frame_sprites
	ld de,16
	dec b
	jr z,lo_draw_all
lo_pair_i:
	push bc
	push ix
	pop iy
lo_pair_j:
	add iy,de
	ld a,(iy+3)
	cp (ix+2)
	jr c,lo_pair_no
	ld a,(ix+3)
	cp (iy+2)
	jr c,lo_pair_no
	ld a,(ix+6)
	and (iy+6)
	ld c,a				; C, bit 2: both are in the group
	ld a,(iy+1)
	cp (ix+0)
	jr c,lo_pair_apart
	ld a,(ix+1)
	cp (iy+0)
	jr c,lo_pair_apart
	bit 2,c
	jr nz,lo_pair_no
	set 2,(ix+6)
	set 2,(iy+6)
	ld a,2
	ld (lg_turn),a
	jr lo_pair_no
	;; one above the other and apart: in the group, a strip would have a gap
	;; that is not theirs to draw
lo_pair_apart:
	bit 2,c
	call nz,lo_not_lone
lo_pair_no:
	djnz lo_pair_j
	pop bc
	add ix,de
	djnz lo_pair_i
	ld hl,lg_turn			; a group: one more turn, for the pairs apart that
	ld a,(hl)			; were in it only later
	srl a
	ld (hl),a
	jr nz,lo_pairs
	call c,lg_group

	;; ---- draw the lone ones, mark the others ----
lo_draw_all:
	ld a,(lo_boxes)
	ld b,a
	ld ix,_jsp_frame_sprites
lo_draw_next:
	push bc
	ld a,(ix+6)
	rra
	jr nc,lo_draw_skip
	ld l,(ix+4)
	ld h,(ix+5)
	push ix
	rra
	jr c,lo_draw_flush		; not lone
	ld a,(lo_dirty)
	or a
	jr nz,lo_draw_flush
	call lo_sprite
	jr lo_draw_done
lo_draw_flush:
	ld a,1
	ld (lo_walk),a
	call _jsp_sprite_flush
lo_draw_done:
	pop ix
lo_draw_skip:
	ld de,16
	add ix,de
	pop bc
	djnz lo_draw_next
lo_end:
	ld a,(lo_walk)
	or a
	ret

;; a sprite is not to be drawn here.  In: IX -> its box.  Keeps all
lo_not_lone:
	set 1,(ix+6)
	ret

;; ---- lo_test: what a box needs to be drawn here, whatever the others are.
;; In: IX -> the box, IY = the sprite ----
lo_test:
	ld a,(ix+0)			; lines to rows: B = the first, C = the last
	rrca
	rrca
	rrca
	and 0x1F
	ld b,a
	ld a,(ix+1)
	rrca
	rrca
	rrca
	and 0x1F
	ld c,a
	ld d,(ix+2)			; D, E = the columns
	ld e,(ix+3)
	ld l,(iy+12)
	ld h,(iy+13)
	ld a,h
	or l
	jr z,lo_test_fg			; no clip rectangle
	ld a,b
	cp (hl)
	jr c,lo_not_lone
	ld a,(hl)
	inc hl
	inc hl
	inc hl
	add a,(hl)			; the row after its last one; 0: none is in it
	cp c
	jr c,lo_not_lone
	jr z,lo_not_lone
	dec hl
	dec hl
	ld a,d
	cp (hl)
	jr c,lo_not_lone
	ld a,(hl)
	inc hl
	add a,(hl)
	cp e
	jr c,lo_not_lone
	jr z,lo_not_lone
lo_test_fg:
	ld a,e
	sub d
	cp 8
	jr nc,lo_not_lone		; more than 8 columns
	ld l,a
	ld a,c
	sub b
	inc a
	ld c,a				; C = rows
	ld a,b
	add a,a
	add a,a
	add a,b				; row * 5
	ld h,a
	ld a,d
	rrca
	rrca
	rrca
	and 0x1F
	add a,h
	add a,_jsp_ftt % 256
	ld h,a				; H = the low byte of the FTT byte
	ld a,d
	and 7
	ld b,l				; the bits of the box in two FTT bytes: DE
	ld de,1
	jr lo_test_ones
lo_test_one:
	scf
	rl e
lo_test_ones:
	dec b
	jp p,lo_test_one
	or a
	jr z,lo_test_row
	ld b,a
lo_test_shift:
	sla e
	rl d
	djnz lo_test_shift
lo_test_row:
	ld l,h
	ld h,_jsp_ftt / 256
lo_test_rows:
	ld a,(hl)
	and e
	ld b,a
	inc l
	ld a,(hl)
	and d
	or b
	jp nz,lo_not_lone
	ld a,l
	add a,JSP_GEOM_DTT_ROWBYTES - 1
	ld l,a
	dec c
	jr nz,lo_test_rows
	ret

;; ====================================================================
;; lo_sprite: draw a lone sprite.  In: HL = the sprite, IX -> its box
;; ====================================================================
lo_sprite:
	push hl
	pop iy
	res 3,(iy+5)			; not moved any more
	ld b,(iy+4)
	ld a,b
	sub (ix+0)
	ld (lo_top),a			; lines of the box above the sprite
	call lo_height
	ld (lo_lines),a			; its own
	add a,b
	ld b,a
	ld a,(ix+1)
	inc a
	sub b
	ld (lo_bottom),a		; below it
	ld a,(ix+1)
	inc a
	sub (ix+0)
	ld (lo_all),a
	call lo_rowstride
	ld (lo_stride),hl
	ld a,(iy+1)
	ld (lo_cols),a
	ld l,(iy+6)
	ld h,(iy+7)
	ld (lo_this),hl			; the graphic of its column 0

	IFDEF JSP_MONO_SECOND_PEN
	;; the pens, patched in the kernels if they are not the last sprite's
	ld a,(iy+10)			; color
	call mp_pens
	ld hl,lo_pens
	cp (hl)
	jr z,lo_pens_done
	ld (hl),a
	call mp_ops
	LO_PATCH lp_n, lp_n2, LO_LINES_1, 0
	LO_PATCH lp_e1, lp_e12, LO_LINES_1, 0
	LO_PATCH lp_e2, lp_e22, 2, 0
	LO_PATCH lp_h1, lp_h12, LO_LINES_1, 1
	LO_PATCH lp_h2, lp_h22, LO_LINES_1, 1
	LO_PATCH lp_o1, lp_o12, LO_LINES_1, 1
	LO_PATCH lp_o2, lp_o22, 2, 1
	LO_PATCH lp_o3, lp_o32, LO_LINES_1, 1
lo_pens_done:
	ELSE
	IFDEF JSP_MONO_PENS
	;; the pen, patched in the kernels if it is not the last sprite's
	call lo_pen
	ld a,(lp_n)
	cp l
	jr z,lo_pen_done
	LO_PATCH lp_n, lp_n2, LO_LINES_1
	LO_PATCH lp_e1, lp_e12, LO_LINES_1
	LO_PATCH lp_e2, lp_e22, 2
	LO_PATCH lp_h1, lp_h12, LO_LINES_1
	LO_PATCH lp_h2, lp_h22, LO_LINES_1
	LO_PATCH lp_o1, lp_o12, LO_LINES_1
	LO_PATCH lp_o2, lp_o22, 2
	LO_PATCH lp_o3, lp_o32, LO_LINES_1
lo_pen_done:
	ENDIF
	ENDIF

	;; the kernels and what they take, by s = xpos & 7
	ld a,(iy+2)
	and 7
	ld c,a				; C = s
	and 3
	ld b,a				; B = xrot
	add a,a
	add a,_jsp_rottbl / 256 - 2
	ld d,a				; the table's page, for p = 0 .. cols - 1
	ld e,a				; ... and for p = cols
	ld a,0xFF
	inc b
	jr lo_fill_go
lo_fill:
	srl a
lo_fill_go:
	djnz lo_fill
	ld b,a				; 0xFF >> xrot
	cpl
	ld l,a				; L, H = M's fill for p = 0 and for p = cols
	ld h,b
	ld a,c
	ld bc,lo_kernels_0
	or a
	jr z,lo_phase
	ld bc,lo_kernels_4
	cp 4
	jr z,lo_phase_4
	jr nc,lo_phase_5
	inc e				; s = 1 .. 3: the same kernel for both, with CARRY
	ld bc,lo_kernels_1
	jr lo_phase
lo_phase_4:
	ld hl,0xF00F
	jr lo_phase
lo_phase_5:
	ld bc,lo_kernels_5
	ld a,l
	or 0x0F
	ld l,a
	ld a,h
	and 0xF0
	ld h,a
lo_phase:
	ld (lo_page),de
	ld (lo_mfill),hl
	ld (lo_kernels),bc

	;; the column p of the first strip, 0 or less
	call lo_col
	ld a,(ix+2)
	sub l
	ld (lo_p),a

	;; the first strip: the offset of its row and column, its line
	ld a,(ix+0)
	ld c,(ix+2)
	call lo_start
	ld a,(ix+3)
	sub (ix+2)
	inc a
	ld b,a				; B = strips
lo_strip:
	push bc
	call lo_address
	ld hl,(lo_ofs)
	inc hl
	inc hl
	ld (lo_ofs),hl
	ld hl,lo_p
	ld a,(hl)
	inc (hl)
	or a
	jp m,lo_strip_bg		; left of the sprite
	ld hl,(lo_kernels)		; HL -> the kernel of p = 0
	ld bc,(lo_mfill)		; C, B: M's fill
	ld de,(lo_page)			; D, E: the page
	jr z,lo_strip_first
	inc hl
	inc hl				; of the ones in the middle
	push hl
	ld hl,lo_cols
	cp (hl)
	pop hl
	jr c,lo_strip_kernel
	jr nz,lo_strip_bg		; right of it
	inc hl
	inc hl				; of p = cols
	ld c,b
	ld d,e
lo_strip_first:
lo_strip_kernel:
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	ld (lo_smc_kernel+1),hl
	ld a,h
	or a
	jr z,lo_strip_bg		; s = 0: p = cols shows nothing
	ld a,c
	ld (lo_smc_fill+1),a
	ld a,d
	ld (lo_smc_page+1),a
	ld a,(lo_top)
	or a
	call nz,lo_bg
	ld de,(lo_this)
	ld ix,(lo_left)
	ld a,(lo_p)
	dec a
	ld hl,lo_cols
	cp (hl)
	jr nz,lo_strip_go
	ld de,(lo_left)			; p = cols: that column alone
lo_strip_go:
	ld a,(lo_lines)
	srl a
	ld iyl,a			; two lines a turn
	jp lo_smc_fill
lo_strip_bg:
	ld a,(lo_all)
	call lo_bg
lo_strip_next:
	ld a,(lo_p)
	dec a
	jp m,lo_strip_end
	ld hl,(lo_this)
	ld (lo_left),hl
	ld de,(lo_stride)
	add hl,de
	ld (lo_this),hl
lo_strip_end:
	pop bc
	dec b
	jp nz,lo_strip
	ret

;; ---- A = the lines of sprite IY ----
lo_height:
	ld a,(iy+0)			; rows
	add a,a
	add a,a
	add a,a
	ret

;; ---- HL = the bytes of a column of its graphic: its lines and 8 more ----
lo_rowstride:
	ld l,(iy+0)
	inc l
	ld h,0
	REPT 4
	add hl,hl
	ENDR
	ret

;; ---- L = the cell column of sprite IY's first pixel ----
lo_col:
	ld l,(iy+2)
	ld h,(iy+3)
	srl h
	rr l
	srl l
	srl l
	ret

;; ---- the strip that starts at line A, cell column C: lo_ofs, lo_line ----
lo_start:
	ld b,a
	and 7
	ld (lo_line),a
	ld a,b
	and 0xF8
	ld l,a
	ld h,0
	add hl,hl			; row * 16
	ld e,l
	ld d,h
	add hl,hl
	add hl,hl
	add hl,de			; row * 80
	ld b,0
	add hl,bc
	add hl,bc
	ld (lo_ofs),hl
	ret

;; ---- ... its screen address: DE', and its tile: HL' ----
lo_address:
	ld hl,(lo_ofs)
	ld a,(lo_line)
	ld c,a
	add a,a
	add a,a
	add a,a
	or h
	or JSP_CPC_SCREEN_BASE / 256
	ld d,a
	ld e,l
	push de
	ld de,_jsp_btt			; a row of the BTT is 80 bytes too
	add hl,de
	ld e,(hl)
	inc hl
	ld d,(hl)
	ld l,c
	ld h,0
	add hl,de
	push hl
	exx
	pop hl
	pop de
	exx
	ret

	IFDEF JSP_MONO_PENS
	IFNDEF JSP_MONO_SECOND_PEN
;; ---- HL = the LO_PEN of sprite IY ----
lo_pen:
	ld a,(iy+10)			; color
	and 3
	cp 2
	ld hl,LO_PEN_2
	ret z
	ld l,LO_PEN_3
	ret nc
	ld l,LO_PEN_1
	ret
	ENDIF
	ENDIF

	section smc_user
	IFDEF JSP_MONO_SECOND_PEN
lo_pens:	defb 0			; the pens in the kernels
	ENDIF
lo_smc_fill:
	ld b,0				; patched
lo_smc_page:
	ld h,0				; patched
lo_smc_kernel:
	call 0				; patched
	ld a,(lo_bottom)
	or a
	call nz,lo_bg
	jp lo_strip_next

	section code_compiler
;; the kernels for p = 0, 0 < p < cols and p = cols, by s
lo_kernels_0:	defw lk_n, lk_n, 0
lo_kernels_1:	defw lk_e1, lk_e2, lk_e1
lo_kernels_4:	defw lk_h1, lk_h2, lk_h1
lo_kernels_5:	defw lk_o1, lk_o2, lk_o3

;; ====================================================================
;; The kernels: a strip of sprite lines, two a turn.  In: DE = the column's
;; (mask, graph) pairs (this; left if p = cols), IX = left (middle ones), H =
;; the table's page, B = M's fill, IYL = turns; HL' = the tile's line, DE' =
;; the screen.  At 4 pixels and more R is worked out with its nibbles
;; exchanged, so the tile is exchanged too.
;; ====================================================================

	MACRO LO_SWAP
	rrca
	rrca
	rrca
	rrca
	ENDM
	MACRO LO_LEFT_BYTE odd
	IF odd
	add a,a
	add a,a
	add a,a
	add a,a
	ELSE
	and 0xF0
	ENDIF
	ENDM

;; ---- the next line of the strip; the alternate set is in.  From line 7 it
;; goes on in the next row (lo_row) ----
	MACRO LO_STEP
	ld a,d
	add a,8
	ld d,a
	IF JSP_CPC_SCREEN_BASE = 0xC000
	call c,lo_row
	ELSE
	and 0x38
	call z,lo_row
	ENDIF
	ENDM

;; ---- A = the line's 8 pixels, to the screen: from left to right (n = 0) or
;; back (n = 1) ----
	MACRO LO_OUT odd, n
	ld c,a
	LO_LEFT_BYTE ( odd <> n )
	ld (de),a
	IF n
	dec e
	ELSE
	inc e
	ENDIF
	ld a,c
	LO_LEFT_BYTE ( odd = n )
	ld (de),a
	ENDM

	IFDEF JSP_MONO_PENS
;; ---- the same in pens.  In: C = P0, A = B = P1; both with their nibbles
;; exchanged if odd.  Each byte is written once, with its final value ----
	MACRO LO_OUT_PENS odd, n
	IF odd = n
	ld a,b
	LO_SWAP
	xor c
	and 0x0F
	xor c				; P0's high nibble, P1's
	ELSE
	ld a,c
	LO_SWAP
	xor b
	and 0xF0
	xor b				; P0's low nibble, P1's
	ENDIF
	ld (de),a
	IF n
	dec e
	ELSE
	inc e
	ENDIF
	IF odd = n
	xor c
	LO_SWAP
	xor b
	ELSE
	xor b
	LO_SWAP
	xor c
	ENDIF
	ld (de),a
	ENDM
	ENDIF

;; ---- A = M: C' = the tile through it ----
	MACRO LO_TILE odd
	exx
	IF odd
	ld b,a
	ld a,(hl)
	LO_SWAP
	and b
	ELSE
	and (hl)
	ENDIF
	inc hl
	ld c,a
	exx
	ENDM

;; ---- A = R of the next byte.  kind 0: s = 0; 1, 2: even, one column, two;
;; 3: s = 4, one column, 5: s = 4, two; 6, 7, 8: s > 4, this,
;; two, left ----
	MACRO LO_FETCH kind, ofs
	ld a,(de)
	inc de
	IF kind = 1 || kind = 2 || kind >= 6
	ld l,a
	ld a,(hl)
	ENDIF
	IF kind = 2 || kind = 7
	inc h
	ld l,(ix+ofs)
	or (hl)
	dec h
	ENDIF
	IF kind = 7
	xor (hl)
	and 0xF0
	xor (hl)
	ENDIF
	IF kind = 5
	xor (ix+ofs)
	and 0xF0
	xor (ix+ofs)
	ENDIF
	IF kind = 8
	and 0x0F
	inc h
	or (hl)
	dec h
	ENDIF
	ENDM

	MACRO LO_KERNEL kind, odd, lines, op, op2
	LOCAL lk_turn
	IF lines = 1
	ld a,iyl
	add a,a
	ld iyl,a
	ENDIF
lk_turn:
	REPTI n, 0, 1
	IF n < lines
	LO_FETCH kind, 2*n
	IF kind = 1 || kind = 3 || kind = 6 || kind = 8
	or b
	ENDIF
	IFDEF JSP_MONO_SECOND_PEN
	ld c,a				; M
	ELSE
	LO_TILE odd
	ENDIF
	LO_FETCH kind, 2*n+1
	IF kind = 3
	and ixl
	ENDIF
	IF kind = 6
	and 0xF0
	ENDIF
	IFDEF JSP_MONO_SECOND_PEN
	ld l,a				; Rg
	IF n
op2:
	ELSE
op:
	ENDIF
	defb 0, 0			; patched: plane 1
	exx
	ld b,a
	ld a,(hl)			; the tile
	inc hl
	exx
	IF odd
	LO_SWAP
	ENDIF
	or l
	defb 0, 0			; patched: plane 0
	exx
	ld c,a
	LO_OUT_PENS odd, n
	LO_STEP
	ELSE
	exx
	IFDEF JSP_MONO_PENS
	ld b,a
	or c
	IF n
op2:
	ELSE
op:
	ENDIF
	defb LO_PEN_3, 0		; patched: LO_PEN
	ld c,a
	LO_OUT_PENS odd, n
	LO_STEP
	ELSE
	or c
	LO_OUT odd, n
	LO_STEP
	ENDIF
	ENDIF
	IF lines = 1
	dec e
	ENDIF
	exx
	ENDIF
	ENDR
	IF kind = 2 || kind = 5 || kind = 7
	IF lines = 1
	inc ix
	inc ix
	ELSE
	ld bc,4
	add ix,bc
	ENDIF
	ENDIF
	dec iyl
	jp nz,lk_turn
	ret
	ENDM

	IFDEF JSP_MONO_PENS
	section smc_user
	ENDIF
	public lk_n
lk_n:	LO_KERNEL 0, 0, LO_LINES_1, lp_n, lp_n2
	public lk_e1
lk_e1:	LO_KERNEL 1, 0, LO_LINES_1, lp_e1, lp_e12
	public lk_e2
lk_e2:	LO_KERNEL 2, 0, 2, lp_e2, lp_e22
	public lk_h1
lk_h1:	ld a,b
	cpl
	ld ixl,a			; the pixels that are the sprite's
	LO_KERNEL 3, 1, LO_LINES_1, lp_h1, lp_h12
	public lk_h2
lk_h2:	LO_KERNEL 5, 1, LO_LINES_1, lp_h2, lp_h22
	public lk_o1
lk_o1:	LO_KERNEL 6, 1, LO_LINES_1, lp_o1, lp_o12
	public lk_o2
lk_o2:	LO_KERNEL 7, 1, 2, lp_o2, lp_o22
	public lk_o3
lk_o3:	LO_KERNEL 8, 1, LO_LINES_1, lp_o3, lp_o32

	section code_compiler
;; ---- A lines of the strip without the sprite ----
	public lo_bg
lo_bg:
	ld iyl,a
	exx
lo_bg_line:
	ld a,(hl)
	inc hl
	LO_OUT 0, 0
	LO_STEP
	dec e
	dec iyl
	jp nz,lo_bg_line
	exx
	ret

;; ---- the first line of the next row: DE = the screen, 0x4000 past the
;; screen's lines, in either byte of the cell; HL = its tile.  Uses A, BC ----
	public lo_row
lo_row:
	call lo_row_screen
	ld h,a
	ld a,e
	and 0xFE
	ld l,a
	ld bc,_jsp_btt - JSP_CPC_SCREEN_BASE
	add hl,bc
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	ret

lo_row_screen:				; the screen alone
	ld a,e
	add a,80
	ld e,a
	ld a,d
	adc a,0xC0
	ld d,a
	ret

;; ====================================================================
;; The group: the sprites that touch another one, moved or not.  Its strips are
;; composited in lg_buf, the tiles and then the sprites in registry order, and
;; copied to the screen: the lines of its boxes in that cell column, each byte
;; written once.  lg_buf holds a line's bit planes, P0 and with JSP_MONO_PENS P1,
;; together.
;; ====================================================================

;; ---- lg_group: draw the group and mark its sprites as not moved; or, if one of
;; them cannot be drawn here, leave them all to the walk ----
lg_group:
	ld hl,0x00FF
	ld (lg_cols),hl
	ld hl,lg_check
	call lg_each
	ld a,(lg_flags)
	rra
	ret nc				; none, or none moved
	rra
	jp c,lg_undo
lg_strip:
	xor a
	ld (lg_rows+1),a
	ld hl,0xFF00
	ld (lg_moved),hl		; (and lg_rows)
	ld hl,lg_extent
	call lg_each
	ld a,(lg_moved)
	rra
	jr nc,lg_next			; no box here, or none that moved: it is right
	ld hl,(lg_rows)
	ld a,h
	sub l
	cp LG_LINES
	jp nc,lg_undo			; (the walk draws the first strips again)
	inc a
	ld (lo_all),a
	ld iyl,a
	ld a,(lg_cols)
	ld c,a
	ld a,l
	call lo_start
	call lo_address
	ld hl,lg_buf
	exx
	push de
lg_tile:
	ld a,(hl)
	inc hl
	exx
	ld (hl),a
	inc hl
	IFDEF JSP_MONO_PENS
	ld (hl),0
	inc hl
	ENDIF
	exx
	LO_STEP
	dec iyl
	jr nz,lg_tile
	exx
	ld hl,lg_sprite
	call lg_each
	pop de
	ld hl,lg_buf
	ld a,(lo_all)
	ld iyl,a
lg_out:
	IFDEF JSP_MONO_PENS
	ld c,(hl)
	inc hl
	ld b,(hl)
	inc hl
	LO_OUT_PENS 0, 0
	ELSE
	ld a,(hl)
	inc hl
	LO_OUT 0, 0
	ENDIF
	dec e
	ld a,d
	add a,8
	ld d,a
	IF JSP_CPC_SCREEN_BASE = 0xC000
	call c,lo_row_screen
	ELSE
	and 0x38
	call z,lo_row_screen
	ENDIF
	dec iyl
	jr nz,lg_out
lg_next:
	ld hl,lg_cols+1
	ld a,(hl)
	dec hl
	inc (hl)
	cp (hl)
	jp nc,lg_strip
	ld hl,lg_drawn
	jp lg_each

lg_drawn:
	res 0,(ix+6)
	res 3,(iy+5)
	ret

;; what the group is: the flags of its boxes together, its columns
lg_check:
	ld a,(ix+6)
	and 3
	call z,lo_test			; (the moved ones have been tested)
	ld hl,lg_flags
	ld a,(ix+2)
	ld c,(ix+3)
lg_add:					; (HL) = its flags too; the next byte = min( , A ),
	ld b,a				; the one after = max( , C )
	ld a,(ix+6)
	or (hl)
	ld (hl),a
	inc hl
	ld a,b
	cp (hl)
	jr nc,lg_minmax_2
	ld (hl),a
lg_minmax_2:
	inc hl
	ld a,c
	cp (hl)
	ret c
	ld (hl),a
	ret

;; the strip: the flags of its boxes, its lines
lg_extent:
	call lg_holds
	ret c
	ld hl,lg_moved
	ld a,(ix+0)
	ld c,(ix+1)
	jr lg_add

;; CY: the box has not the strip's column, C
lg_holds:
	ld a,(lg_cols)
	ld c,a
	cp (ix+2)
	ret c
	ld a,(ix+3)
	cp c
	ret

;; ---- a sprite of the group in the strip ----
lg_sprite:
	call lg_holds
	ret c
	call lo_col
	ld a,c
	sub l				; p, the source column
	ret c
	ld c,a
	ld a,(iy+1)
	sub c
	ret c
	push af				; Z: p = cols

	;; R's opcodes by s: with the table or not, nibbles exchanged or not
	ld b,(iy+2)
	ld a,b
	and 3
	ld hl,0x007D			; LD A,L; NOP
	ld e,0xAD			; XOR L
	jr z,lg_rot
	ld hl,0xB67E			; LD A,(HL); OR (HL)
	ld e,0xAE			; XOR (HL)
lg_rot:
	add a,a
	add a,_jsp_rottbl / 256 - 2
	ld (lg_smc_page+1),a
	ld a,l
	ld (lg_a0),a
	ld (lg_a1),a
	ld a,h
	ld (lg_b0),a
	ld (lg_b1),a
	ld a,e
	ld (lg_d0),a
	ld (lg_d1),a
	ld d,0xE6			; XOR, AND n
	bit 2,b
	jr nz,lg_half
	ld de,0x0618			; JR over the exchange
lg_half:
	ld (lg_c0),de
	ld (lg_c1),de

	IFDEF JSP_MONO_SECOND_PEN
	ld a,(iy+10)			; color
	call mp_pens
	call mp_ops
	ld (lg_ops),hl
	ld (lg_ops+6),de
	ELSE
	IFDEF JSP_MONO_PENS
	call lo_pen
	ld (lg_p),hl
	ENDIF
	ENDIF

	;; its first line in lg_buf, its lines
	ld hl,lg_rows
	ld a,(iy+4)
	sub (hl)
	IFDEF JSP_MONO_PENS
	add a,a
	ENDIF
	exx
	ld l,a
	ld h,0
	ld de,lg_buf
	add hl,de
	call lo_height
	IFDEF JSP_MONO_SECOND_PEN
	ex de,hl			; DE' -> lg_buf, H' = lines
	ld h,a
	ELSE
	ld e,a
	ENDIF
	exx

	;; the source columns: this (IY) and left (IX), lo_rowstride bytes each;
	;; outside the sprite a line that is transparent, again and again
	call lo_rowstride
	ex de,hl
	ld l,(iy+6)
	ld h,(iy+7)
	ld b,c
	inc b
	or a
	sbc hl,de
	jr lg_col_go
lg_col:
	add hl,de
lg_col_go:
	djnz lg_col
	ld a,c
	ld bc,2
	or a
	push hl
	pop ix
	jr nz,lg_left
	ld ix,lg_clear
	ld c,b
lg_left:
	add hl,de
	ld de,2
	pop af
	jr nz,lg_this
	ld hl,lg_clear
	ld e,d
lg_this:
	push hl
	pop iy
	jp lg_smc_page

lg_clear:	defb 0xFF, 0

	section smc_user
lg_undo:
	ld hl,lo_not_lone
;; ---- call HL for each box of the group: IX -> it, IY = its sprite.  It may use
;; everything ----
lg_each:
	ld (lg_smc_each+1),hl
	ld a,(lo_boxes)
	ld b,a
	ld ix,_jsp_frame_sprites
lg_each_box:
	bit 2,(ix+6)
	jr z,lg_each_next
	push bc
	push ix
	ld l,(ix+4)
	ld h,(ix+5)
	push hl
	pop iy
lg_smc_each:
	call 0				; patched
	pop ix
	pop bc
lg_each_next:
	ld de,16
	add ix,de
	djnz lg_each_box
	ret

;; ---- the kernel: R of a line's mask (n = 0) or graph, as LO_FETCH; its opcodes
;; are patched ----
	MACRO LG_FETCH n, opa, opb, opc, opd
	ld l,(iy+n)
opa:	ld a,(hl)
	inc h
	ld l,(ix+n)
opb:	or (hl)
	dec h
opc:	xor (hl)
	and 0xF0
opd:	xor (hl)
	LO_SWAP
	ENDM

lg_smc_page:
	ld h,0				; patched
lg_line:
	LG_FETCH 0, lg_a0, lg_b0, lg_c0, lg_d0
	exx
	ld c,a				; C' = M
	exx
	LG_FETCH 1, lg_a1, lg_b1, lg_c1, lg_d1
	add ix,bc
	add iy,de
	exx
	IFDEF JSP_MONO_SECOND_PEN
	ld l,a				; L' = Rg
	ld a,(de)
	or l
lg_ops:	defb 0, 0			; patched: plane 0
	ld (de),a
	inc de
	ld a,(de)
	or l
	defb 0, 0			; patched: plane 1
	ld (de),a
	inc de
	dec h
	ELSE
	ld b,a				; B' = Rg
	IFDEF JSP_MONO_PENS
	cpl				; (a pixel of the graph is the sprite's, whatever
	and c				; its mask is: with pen 1 plane 2 has to know)
	ld c,a
	ENDIF
	ld a,(hl)
	and c
	or b
	IFDEF JSP_MONO_PENS
lg_p:	defb LO_PEN_3, 0		; patched: LO_PEN
	ld (hl),a
	inc hl
	ld a,(hl)
	and c
	or b
	ENDIF
	ld (hl),a
	inc hl
	dec e
	ENDIF
	exx
	jp nz,lg_line
	ret

	section bss_compiler
lg_buf:		ds LG_LINES * LG_PLANES
lg_moved:	ds 1			; the flags of the strip's boxes, together
lg_rows:	ds 2			; its first and last line
lg_turn:				; 2, 1: the group's first turn of lo_pairs, second;
lg_flags:	ds 1			; then the flags of the group's boxes, together
lg_cols:	ds 2			; its first cell column (then the strip's), last one
lo_boxes:	ds 1
lo_walk:	ds 1			; not 0: cells for the walk
lo_dirty:	ds 1			; not 0: a cell was dirty at the start
lo_top:		ds 1			; lines of the box: above the sprite,
lo_lines:	ds 1			; its own,
lo_bottom:	ds 1			; below it,
lo_all:		ds 1			; all of them
lo_line:	ds 1			; the box's first line in its cell
lo_cols:	ds 1
lo_p:		ds 1			; the sprite column of the next strip
lo_stride:	ds 2
lo_this:	ds 2			; the graphic of the strip's column
lo_left:	ds 2			; ... and of the one on its left
lo_ofs:		ds 2			; the next strip: row * 80 + 2 * column
lo_page:	ds 2			; the table's page: p = cols, the others
lo_mfill:	ds 2			; M's fill: p = 0, p = cols
lo_kernels:	ds 2

	ENDIF				; JSP_LONE_SPRITES
	ENDIF				; JSP_TARGET_CPC
