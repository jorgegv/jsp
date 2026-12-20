;; jsp_draw_direct — a dirty cell covered by exactly one sprite, drawn
;; straight to the screen (assembly)
;;
;; The usual covered cell has one sprite on it.  It needs no compositing
;; buffer: its attribute is written first, then one of six unrolled kernels
;; writes the 8 pixel bytes of the cell directly (each byte once, final).
;; The kernels compute, byte for byte, what the looped kernels of
;; lib/zx/jsp_covered.asm leave in its compositing buffer for a buffer
;; seeded with the background tile.  A cell with two or more sprites uses
;; these handlers too, for its top sprite (with that buffer as the
;; background of a MASK2 sprite).
;;
;; The cell part of a struct jsp_zx_frame (include/jsp.h), read here in this
;; order through the address held by the record of the row list:
;;   +0 cm  +1 pre  +2 kind  +3 rowgraph(w)  +5 dj  +6 cols  +7 page
;;   +8 rowstride(w)
;;
;; C reference of what is computed for the cell (row, col), col - cmin being
;; the column of the cell inside the record that holds it:
;;
;;   void single_sprite_cell( row, col, f, uint8_t col_cmin ) {     // dc_single
;;       uint8_t *scr = screen_address( row, col, 0 );  // line n: scr + 256 * n
;;       uint8_t *tile = jsp_btt[ cell ];               // MASK2 only: LOAD1
;;                                                      // never reads it
;;       uint8_t j = col_cmin + f->dj;                  // sprite column
;;       uint8_t *g, *left, n;
;;
;;       *attribute_address( row, col ) = ( jsp_bat[ cell ] & f->cm ) | f->pre;
;;
;;       // IN( page, v ) = jsp_rottbl page `page`, entry v: v >> ( xpos & 7 )
;;       // CARRY( page, v ) = page `page + 1`: the bits of v that the
;;       // rotation pushes into the next cell, v << ( 8 - ( xpos & 7 ) )
;;       if ( !( f->kind & 0x40 ) ) {                   // x-aligned: no rotation
;;           g = f->rowgraph + j * f->rowstride;
;;           for ( n = 0; n < 8; n++ )
;;               if ( f->kind & 0x80 )                  // MASK2: (mask, graph) pairs
;;                   scr[ 256 * n ] = ( tile[ n ] & g[ 2 * n ] ) | g[ 2 * n + 1 ];
;;               else                                   // LOAD1
;;                   scr[ 256 * n ] = g[ n ];
;;       } else if ( j == 0 || j == f->cols ) {         // left / right border
;;           uint8_t page = f->page;
;;           g = f->rowgraph;
;;           if ( j ) {                                 // right border: what the
;;               g += ( f->cols - 1 ) * f->rowstride;   // last column pushes out
;;               page++;
;;           }
;;           // the pixels of the cell that the rotated column does not reach
;;           uint8_t border = ~jsp_rottbl_page( page )[ 0xFF ];
;;           for ( n = 0; n < 8; n++ )
;;               if ( f->kind & 0x80 )
;;                   scr[ 256 * n ] = ( tile[ n ] & ( IN( page, g[ 2 * n ] ) | border ) )
;;                                    | IN( page, g[ 2 * n + 1 ] );
;;               else
;;                   scr[ 256 * n ] = IN( page, g[ n ] );
;;       } else {                                       // middle
;;           left = f->rowgraph + ( j - 1 ) * f->rowstride;
;;           g = left + f->rowstride;
;;           for ( n = 0; n < 8; n++ )
;;               if ( f->kind & 0x80 )
;;                   scr[ 256 * n ] =
;;                       ( tile[ n ] & ( IN( f->page, g[ 2 * n ] ) | CARRY( f->page, left[ 2 * n ] ) ) )
;;                       | CARRY( f->page, left[ 2 * n + 1 ] ) | IN( f->page, g[ 2 * n + 1 ] );
;;               else
;;                   scr[ 256 * n ] = IN( f->page, g[ n ] ) | CARRY( f->page, left[ n ] );
;;       }
;;   }
;;
;; All the pointer products are 16-bit (repeated additions).  The page of an
;; x-aligned sprite is not a table page and is never used.
;;
;; Registers: IX is used (the column of the cell, then the border mask or
;; the left column's graphic): jsp_redraw saves and restores it.  IY is the
;; background tile for the rotated MASK2 kernels.  No alternate register is
;; used.  Stack: the loop's BC, plus 2 bytes in a middle cell of column 2 or
;; more.

	IFNDEF JSP_TARGET_CPC		; ZX-only platform layer (seam, doc/legacy/CPC-TARGET-PLAN.md §5); CPC provides its own

	;; lib/zx/jsp_redraw.asm: the BTT high byte of the row, an operand of
	;; the background cell (patched per dirty row)
	extern rd_smc_btt_hi
	extern rd_bg_cell		; the background cell (lib/zx/jsp_redraw.asm)
	extern rd_bg_tail		; and its patched jump back to the row's loop
	extern _jsp_zx_row_list

	public rd_spr1_bits
	public dc_single_ixl
	;; the row-dependent address high bytes of the cell code below,
	;; patched by jsp_redraw for each dirty row
	public dc_smc_bat_hi
	public dc_smc_attr_hi
	public dc_smc_scr_hi
	;; the top sprite of a cell with two or more sprites (lib/zx/jsp_covered.asm)
	;; is drawn by these handlers, with the compositing buffer as the
	;; background tile of a MASK2 sprite
	public dc_load1_rot
	public dc_load1_nr
	public dc_mask2_rot_iy
	public dk_mask2_n
	;; and, declared at their labels, the hot internal entry points: map-based
	;; profilers book an address under the public label at or below it

	extern RD_BAT_LO		; low byte of _jsp_bat (lib/zx/jsp_redraw.asm;
					; asserted in lib/jsp_data.c)

;; Self-modifying code (section smc_user): the three address high bytes of
;; the cell prologue are operands, patched by rd_walk_dirty
;; (lib/zx/jsp_redraw.asm) with one store each, together with the ones of
;; the background cell.  The handlers and the kernels are plain code.
	section smc_user

;; ---- sprite loop of a row with ONE record in its list ----
;; The loop of the dirty cells that are not foreground, as rd_sprn_bits
;; (lib/zx/jsp_covered.asm) but for a row that one sprite crosses: a cell
;; is the sprite's or a background cell, with no end marker to look for and
;; no second sprite.  jsp_redraw picks the loop per dirty row.
;;
;;   void sprite_row_cell_1( row, col ) {        // one iteration
;;       uint8_t L0 = L0_BASE( row ) | col;      // ( row & 7 ) << 5 | col
;;       uint8_t *rec = jsp_zx_row_list;         // the row's only record
;;       if ( (uint8_t)( L0 - rec[ 0 ] ) < rec[ 1 ] )
;;           single_sprite_cell( row, col, rec[ 2 ] << 8 | rec[ 3 ], L0 - rec[ 0 ] );
;;       else
;;           background_cell( row, col );        // rd_bg_cell
;;   }
;;
;; B = L0 of the cell being looked at, C = dirty bits not yet looked at
;; (bit 0 = cell B); never entered with C == 0.  Exit: POP HL (the DTT
;; pointer) / RET, as the other loops.
rd_spr1_next:
	inc b
rd_spr1_bits:
	srl c				; CY = dirty?
	jp nc,rd_spr1_next
	ld hl,_jsp_zx_row_list
	ld a,b
	sub (hl)			; L0 - (cmin | L0 base) = col - cmin
	inc hl
	cp (hl)				; below ncols?
	jp nc,rd_bg_cell		; no: background cell (back through rd_bg_tail)
	inc hl
	ld d,(hl)
	inc hl
	ld e,(hl)			; DE -> the cell part of the sprite's frame entry

;; ---- the cell: attribute, screen pointer, then the sprite's kind ----
;; In: A = col - cmin (dc_single) or IXL = col - cmin (dc_single_ixl),
;; DE -> the cell part of the sprite's frame entry, B = L0 of the cell,
;; C = the dirty bits not yet looked at (the state of the sprite loop).
;; Ends in DC_DONE, the tail of the kernels, which goes back to the row's
;; sprite loop.
	public dc_single
dc_single:
	ld ixl,a			; col - cmin
dc_single_ixl:
	push bc				; the loop's B and C
	ld c,b				; C = L0: low byte of the cell's screen addresses
	ld a,b
	add a,RD_BAT_LO
	ld l,a
dc_smc_bat_hi:
	ld h,0				; BAT_HI: HL = &jsp_bat[cell]
	ld a,(de)			; cm
	and (hl)
	inc de
	ex de,hl			; HL -> pre
	or (hl)				; attr = (jsp_bat[cell] & cm) | pre
	inc hl				; HL -> kind
dc_smc_attr_hi:
	ld b,0				; ATTR_HI: BC = attribute address
	ld (bc),a
dc_smc_scr_hi:
	ld b,0				; SCR_HI: BC = pixel address of line 0
	ld a,(hl)			; kind
	inc hl				; HL -> rowgraph
	add a,a				; carry = MASK2, sign = rotated
	jp c,dc_mask2
	jp m,dc_load1_rot
	jp dc_load1_nr

	section code_compiler

;; ---- the cell is done: back to the row's sprite loop ----
;; The tail of every kernel (9 bytes, in line: a shared copy would cost a
;; jump per cell).
MACRO DC_DONE
	pop bc				; the loop's B and C
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_bg_tail		; dirty cells left in this byte: that jump is
					; patched with the row's sprite loop, and taken
	pop hl				; HL -> the DTT byte
	ret
ENDM

;; ==== handlers ====
;; In: HL -> rowgraph in the cell part, IXL = col - cmin, BC = pixel address
;; of line 0 (C = L0).  Each one works out which kernel draws the cell and
;; the graphic pointers it needs, and falls or jumps into it.

;; ---- LOAD1, rotated ----
dc_load1_rot:
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph: the graphic of the sprite's
	inc hl				; column 0 for this screen row
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	inc hl				; HL -> cols
	jr nz,dc_load1_notlb
dc_load1_lb:				; j == 0: left border
	inc hl
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	ld d,a

;; kernel LOAD1 left/right border: 31 T per byte
;; In: HL = graphic, D = rotation page, BC = screen
	public dk_load1_b
dk_load1_b:
	REPT 7
	ld e,(hl)
	inc hl
	ld a,(de)
	ld (bc),a
	inc b
	ENDR
	ld e,(hl)
	ld a,(de)
	ld (bc),a
	DC_DONE

dc_load1_rb:				; j == cols: right border.  A = cols,
	dec a				; DE = rowgraph, HL -> page
	jr z,dc_load1_rb1		; a sprite of one column
	ld ixl,a			; cols - 1 columns to step over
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
	jr nz,dc_load1_rb_mul		; HL = rowgraph + (cols - 1) * rowstride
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

dc_load1_notlb:				; A = j, DE = rowgraph, HL -> cols
	cp (hl)				; Z: j == cols
	inc hl				; HL -> page
	jr z,dc_load1_rb
	dec a
	jr nz,dc_load1_midn
dc_load1_mid1:				; middle, j == 1: left = rowgraph
	ld ixl,e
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

;; kernel LOAD1 middle: 69 T per byte
;; In: DE = graphic of this column, IX = graphic of the column on its left,
;; H = rotation page, BC = screen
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
	inc b
	ENDR
	ld a,(de)
	ld l,a
	ld a,(hl)
	inc h
	ld l,(ix+7)
	or (hl)
	ld (bc),a
	DC_DONE

;; ---- LOAD1, x-aligned: graphic = rowgraph + j * rowstride ----
dc_load1_nr:
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	jr nz,dc_load1_nrn
	ex de,hl			; column 0: HL = rowgraph

;; kernel LOAD1 no rotation: 24 T per byte
;; In: HL = graphic, BC = screen
	public dk_load1_n
dk_load1_n:
	REPT 7
	ld a,(hl)
	ld (bc),a
	inc hl
	inc b
	ENDR
	ld a,(hl)
	ld (bc),a
	DC_DONE

dc_load1_nrn:				; A = j >= 1, DE = rowgraph, HL -> dj
	ld ixl,a
	inc hl
	inc hl
	inc hl				; (dj, cols and page)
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

;; ---- MASK2.  Sign = rotated ----
	public dc_mask2
dc_mask2:
	jp p,dc_mask2_nr

;; ---- MASK2, rotated ----
dc_mask2_rot:
	;; the background tile, read by the kernels through IY
	ld a,(rd_smc_btt_hi+1)
	ld d,a
	ld a,c
	add a,a
	ld e,a				; DE = &jsp_btt[cell]: low byte 2 * L0 (even)
	ld a,(de)
	ld iyl,a
	inc e				; no carry: the BTT is 256-aligned
	ld a,(de)
	ld iyh,a			; IY = tile
dc_mask2_rot_iy:			; (entry: IY = the background, cc_scratch)
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	inc hl				; HL -> cols
	jp nz,dc_mask2_notlb
dc_mask2_lb:				; j == 0: left border
	inc hl
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
dc_mask2_border:			; HL = graphic, D = rotation page
	ld e,0xFF
	ld a,(de)
	cpl
	ld ixl,a			; the pixels of the cell that the rotated
					; column does not reach keep the background

;; kernel MASK2 left/right border: 86 T per byte
;; In: HL = graphic, (mask, graph) pairs, D = rotation page, IXL = border
;; mask, IY = background tile, BC = screen
	public dk_mask2_b
dk_mask2_b:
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
	inc b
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
	DC_DONE

dc_mask2_rb:				; j == cols: right border.  A = cols,
	dec a				; DE = rowgraph, HL -> page
	jr z,dc_mask2_rb1		; a sprite of one column
	ld ixl,a			; cols - 1 columns to step over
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
	jr nz,dc_mask2_rb_mul		; HL = rowgraph + (cols - 1) * rowstride
	ld d,ixh
	jp dc_mask2_border
dc_mask2_rb1:
	ld a,(hl)
	inc a				; the next rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	jp dc_mask2_border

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

dc_mask2_notlb:				; A = j, DE = rowgraph, HL -> cols
	cp (hl)				; Z: j == cols
	inc hl				; HL -> page
	jr z,dc_mask2_rb
	dec a
	jr nz,dc_mask2_midn
dc_mask2_mid1:				; middle, j == 1: left = rowgraph
	ld ixl,e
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

;; kernel MASK2 middle: 142 T per byte
;; In: DE = graphic of this column, IX = graphic of the column on its left,
;; both (mask, graph) pairs, H = rotation page, IY = background tile,
;; BC = screen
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
	inc b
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
	DC_DONE

;; ---- MASK2, x-aligned: graphic = rowgraph + j * rowstride ----
	public dc_mask2_nr
dc_mask2_nr:
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,ixl
	add a,(hl)			; j = col - cmin + dj
	jr nz,dc_mask2_nrn
dc_mask2_nr_tile:			; DE = graphic
	ld a,(rd_smc_btt_hi+1)
	ld h,a
	ld a,c
	add a,a
	ld l,a				; HL = &jsp_btt[cell]: low byte 2 * L0 (even)
	ld a,(hl)
	inc l				; no carry: the BTT is 256-aligned
	ld h,(hl)
	ld l,a				; HL = tile
	ex de,hl			; HL = graphic, DE = tile

;; kernel MASK2 no rotation: 50 T per byte
;; In: HL = graphic, (mask, graph) pairs, DE = background tile, BC = screen
dk_mask2_n:
	REPT 7
	ld a,(de)
	and (hl)
	inc hl
	or (hl)
	inc hl
	inc de				; a tile may straddle a page
	ld (bc),a
	inc b
	ENDR
	ld a,(de)
	and (hl)
	inc hl
	or (hl)
	ld (bc),a
	DC_DONE

dc_mask2_nrn:				; A = j >= 1, DE = rowgraph, HL -> dj
	ld ixl,a
	inc hl
	inc hl
	inc hl				; (dj, cols and page)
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
	jp dc_mask2_nr_tile

	ENDIF			; JSP_TARGET_CPC
