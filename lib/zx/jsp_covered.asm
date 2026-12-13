;; jsp_covered — sprite loop of a dirty byte and covered-cell compositor
;; (assembly, Task 3.3)
;;
;; The second half of the redraw of a row that sprites cross (the walk is
;; lib/zx/jsp_redraw.asm): the dirty cells of a DTT byte that are not
;; foreground are looked up in the row's sprite list (jsp_zx_row_list, built
;; by jsp_redraw for the row).  A cell that no record of the list holds is a
;; background cell (rd_bg_cell, in jsp_redraw.asm).  A cell that exactly one
;; record holds is drawn straight to the screen (dc_single_ixl, in
;; lib/zx/jsp_draw_direct.asm).  A cell that two or more records hold is
;; composited here:
;;
;;   - seed an 8-byte scratch with the BTT background tile
;;   - composite every covering sprite in z-order (the order of the list),
;;     calling the existing jsp_draw_* rotation kernels at their register
;;     entry points (_JSP_DRAW_*: no arguments on the stack)
;;   - blit the result with one store, then write the cell attribute
;;
;; A record of the row list is 4 bytes:
;;   +0 cmin | L0 base   first visible column of the sprite, on the screen
;;                       low byte of the row's column 0
;;   +1 ncols            number of visible columns
;;   +2 high, +3 low     address of the cell part of the sprite's frame entry
;; and the list ends with [L0 base][0xFF][0]: a record that holds every
;; column of the row and has no frame entry.
;;
;; The cell part of a struct jsp_zx_frame (include/jsp.h), read here in this
;; order through the address of the record:
;;   +0 cm  +1 pre  +2 kind  +3 rowgraph(w)  +5 dj  +6 cols  +7 page
;;   +8 rowstride(w)
;;
;; C reference of what the loop computes (B = L0 of the cell, C = the dirty
;; bits not yet looked at, bit 0 = cell B; never entered with C == 0):
;;
;;   void sprite_row_cell( row, col ) {          // one iteration of rd_sprn_bits
;;       uint8_t L0 = L0_BASE( row ) | col;      // ( row & 7 ) << 5 | col
;;       uint8_t *rec = jsp_zx_row_list;
;;       uint8_t attr, covered = 0;
;;       n = number of records of the list, end marker aside, with
;;           (uint8_t)( L0 - rec[ 0 ] ) < rec[ 1 ];
;;       if ( n == 1 ) {                         // dc_single_ixl: the same cell,
;;           single_sprite_cell( row, col, f, L0 - rec[ 0 ] );  // without the
;;           return;                             // scratch
;;       }
;;       for ( ;; rec += 4 ) {
;;           if ( (uint8_t)( L0 - rec[ 0 ] ) >= rec[ 1 ] )
;;               continue;                       // column not in the record
;;           if ( !rec[ 2 ] )
;;               break;                          // end marker
;;           f = (cell part *)( rec[ 2 ] << 8 | rec[ 3 ] );
;;           if ( !covered ) {                   // first covering sprite
;;               covered = 1;
;;               attr = jsp_bat[ cell ];
;;               memcpy( cc_scratch, jsp_btt[ cell ], 8 );
;;           }
;;           j = (uint8_t)( L0 - rec[ 0 ] ) + f->dj;     // sprite column of the cell
;;           // every covering sprite, in z-order: a lower sprite's colour
;;           // survives under an upper one with colour 0 or a partial mask
;;           attr = ( attr & f->cm ) | f->pre;
;;           mask2 = f->kind & 0x80;             // else LOAD1
;;           if ( !( f->kind & 0x40 ) )          // x-aligned: no rotation
;;               draw_nr( cc_scratch, f->rowgraph + j * f->rowstride );
;;           else if ( j == 0 )                  // left border
;;               draw_lb( cc_scratch, f->rowgraph, f->page );
;;           else if ( j == f->cols )            // right border: last column,
;;               draw_lb( cc_scratch,            // next rotation page
;;                        f->rowgraph + ( f->cols - 1 ) * f->rowstride,
;;                        f->page + 1 );
;;           else {                              // middle
;;               left = f->rowgraph + ( j - 1 ) * f->rowstride;
;;               draw( cc_scratch, left + f->rowstride, left, f->page );
;;           }
;;       }
;;       if ( !covered ) {
;;           background_cell( row, col );        // rd_bg_cell
;;           return;
;;       }
;;       for ( n = 0; n < 8; n++ )
;;           *screen_address( row, col, n ) = cc_scratch[ n ];
;;       *attribute_address( row, col ) = attr;
;;   }

	section code_compiler

	extern _jsp_zx_row_list
	extern _JSP_DRAW_LOAD1
	extern _JSP_DRAW_LOAD1LB_ALT
	extern _JSP_DRAW_LOAD1NR
	extern _JSP_DRAW_MASK2
	extern _JSP_DRAW_MASK2LB_ALT
	extern _JSP_DRAW_MASK2NR
	;; lib/zx/jsp_redraw.asm: the background cell, and the row-dependent
	;; address high bytes it has as operands (patched per dirty row)
	extern rd_bg_cell
	extern rd_smc_btt_hi
	extern rd_smc_scr_hi
	extern rd_smc_attr_hi
	extern rd_smc_bat_hi
	extern dc_single_ixl		; cell with one sprite (lib/zx/jsp_draw_direct.asm)

	public rd_sprn_bits
	public cc_scratch		; compositing buffer; the jsp_draw_* kernels
					; address it absolutely (see those files)

	extern RD_BAT_LO		; low byte of _jsp_bat (lib/zx/jsp_redraw.asm;
					; asserted in lib/jsp_data.c)

;; ---- sprite loop: dirty cells that are not foreground, row with two or
;; more records in its list (rd_spr1_bits, in lib/zx/jsp_draw_direct.asm, is
;; the loop of a row with one) ----
;; Same B and C as the background loop of jsp_redraw.asm, whose cell comes
;; back here (rd_bg_tail).  Exit as that loop: POP HL (the DTT pointer) / RET.
rd_sprn_next:
	inc b
rd_sprn_bits:
	srl c				; CY = dirty?
	jp nc,rd_sprn_next

	;; first record of the row list that holds the cell's column
	ld hl,_jsp_zx_row_list
	ld a,b
	sub (hl)			; L0 - (cmin | L0 base) = col - cmin
	inc hl
	cp (hl)				; below ncols?
	jp c,cc_first
cc_first_next:
	inc hl				; 16-bit steps: the list is a C array, of any
	inc hl				; alignment
	inc hl
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jp nc,cc_first_next
cc_first:
	inc hl
	ld d,(hl)			; high byte of the record's pointer
	inc d
	dec d
	jp z,rd_bg_cell			; end marker: no sprite covers the cell

	;; ---- covered cell: is there a second sprite on it? ----
	ld ixl,a			; col - cmin of the first covering record
	inc hl
	ld e,(hl)			; DE -> the cell part of its frame entry
cc_second_next:
	inc hl
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jr c,cc_second
	inc hl
	inc hl
	jp cc_second_next
cc_second:
	ld a,(hl)
	inc a				; 0xFF columns: the end marker
	jp z,dc_single_ixl		; one sprite: straight to the screen
					; (lib/zx/jsp_draw_direct.asm)

	;; ---- cell covered by two or more sprites: composited in the scratch ----
	;; Back to the first covering record (there is one: no end marker test).
	ld hl,_jsp_zx_row_list
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jr c,cc_multi
cc_multi_next:
	inc hl
	inc hl
	inc hl
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jr nc,cc_multi_next
cc_multi:
	inc hl
	ld d,(hl)			; high byte of the record's pointer
	;; The kernels destroy BC: the loop's B and C wait on the stack.  The
	;; cell's attribute is kept in IYL, which the kernels do not touch.
	push bc
	ld c,a				; C = col - cmin
	ld a,b				; L0
	exx
	;; attribute: starts as the BAT one
	ld c,a
	add a,RD_BAT_LO
	ld l,a
	ld a,(rd_smc_bat_hi+1)
	ld h,a				; HL = &jsp_bat[cell]
	ld a,(hl)
	ld iyl,a
	;; scratch: starts as the BTT tile
	ld a,c
	add a,a
	ld l,a
	ld a,(rd_smc_btt_hi+1)
	ld h,a				; HL = &jsp_btt[cell]
	ld e,(hl)
	inc l				; no carry: the BTT is 256-aligned
	ld d,(hl)			; DE = tile
	ex de,hl
	ld de,cc_scratch
	;; 8-byte contiguous copy: 8x LDI (128 T) beats LDIR (163 T)
	ldi
	ldi
	ldi
	ldi
	ldi
	ldi
	ldi
	ldi
	exx				; nothing stays in the alternate set
	ld a,c

;; ---- one covering record: composite its sprite's slice into cc_scratch ----
;; In: A = col - cmin, D = high byte of the record's pointer, HL -> that
;; byte in the record.
;;
;; The kernels are entered at their register entry points.  What they need
;; (lib/zx/jsp_draw_*.asm):
;;   _JSP_DRAW_x       A = rotation page, HL = graphic of this column,
;;                     DE = graphic of the column on its left
;;   _JSP_DRAW_xLB_ALT D = rotation page, HL = graphic (also the right border:
;;                     next page, last column)
;;   _JSP_DRAW_xNR     HL = graphic, BC = destination (cc_scratch)
;; The rotated kernels write to cc_scratch by themselves and destroy BC, the
;; no-rotation ones write through BC, and MASK2 LB destroys B': BC is loaded
;; right before the call that needs it, and nothing is kept in BC or in the
;; alternate set across a call.  IX and IY survive every kernel.  The first
;; two are only called for a rotated sprite (kind bit 6), so they never
;; branch to the no-rotation code.
cc_record:
	inc hl
	ld e,(hl)
	inc hl				; HL -> the next record
	push hl
	ex de,hl			; HL -> the cell part of the frame entry
	ld c,a				; C = col - cmin
	ld a,iyl
	and (hl)			; cm
	inc hl
	or (hl)				; pre
	inc hl
	ld iyl,a			; attr = (attr & cm) | pre
	ld b,(hl)			; kind
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph: the graphic of the sprite's
	inc hl				; column 0 for this screen row
	ld a,c
	add a,(hl)			; + dj
	inc hl
	ld c,a				; C = j, the sprite column of the cell
	ld a,b
	add a,a				; carry = MASK2, sign = rotated
	jp c,cc_mask2
	jp p,cc_load1_nr

	;; ---- LOAD1, rotated.  HL -> cols, DE = rowgraph, C = j ----
	ld a,c
	or a
	jr z,cc_load1_lb		; j == 0: left border
	sub (hl)			; Z: j == cols, right border
	inc hl
	ld b,(hl)			; B = rotation page (the flags stay)
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride (the flags stay)
	ld a,b				; A = rotation page
	jr z,cc_load1_rb
	;; middle: left = rowgraph + (j - 1) * rowstride, this = left + rowstride
	dec c
	jr z,cc_load1_mid
	ex de,hl
cc_load1_mid_mul:
	add hl,de
	dec c
	jr nz,cc_load1_mid_mul
	ex de,hl
cc_load1_mid:
	add hl,de			; HL = this column, DE = the one on its left
	call _JSP_DRAW_LOAD1
	jp cc_next
cc_load1_lb:
	inc hl
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	call _JSP_DRAW_LOAD1LB_ALT
	jp cc_next
cc_load1_rb:
	inc a				; the next rotation page
	ex de,hl			; HL = rowgraph, DE = rowstride
	dec c
	jr z,cc_load1_rb_last
cc_load1_rb_mul:
	add hl,de
	dec c
	jr nz,cc_load1_rb_mul
cc_load1_rb_last:
	ld d,a				; HL = rowgraph + (cols - 1) * rowstride
	call _JSP_DRAW_LOAD1LB_ALT
	jp cc_next
	;; ---- LOAD1, x-aligned: graphic = rowgraph + j * rowstride ----
cc_load1_nr:
	inc hl
	inc hl				; (cols and page are not needed)
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
	ld a,c
	or a
	jr z,cc_load1_nr_col
cc_load1_nr_mul:
	add hl,de
	dec c
	jr nz,cc_load1_nr_mul
cc_load1_nr_col:
	ld bc,cc_scratch
	call _JSP_DRAW_LOAD1NR
	jp cc_next

	;; ---- MASK2: the same with its kernels.  Sign = rotated ----
cc_mask2:
	jp p,cc_mask2_nr
	ld a,c
	or a
	jr z,cc_mask2_lb		; j == 0: left border
	sub (hl)			; Z: j == cols, right border
	inc hl
	ld b,(hl)			; B = rotation page (the flags stay)
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride (the flags stay)
	ld a,b				; A = rotation page
	jr z,cc_mask2_rb
	dec c
	jr z,cc_mask2_mid
	ex de,hl
cc_mask2_mid_mul:
	add hl,de
	dec c
	jr nz,cc_mask2_mid_mul
	ex de,hl
cc_mask2_mid:
	add hl,de			; HL = this column, DE = the one on its left
	call _JSP_DRAW_MASK2
	jp cc_next
cc_mask2_lb:
	inc hl
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	ld d,a
	call _JSP_DRAW_MASK2LB_ALT
	jp cc_next
cc_mask2_rb:
	inc a				; the next rotation page
	ex de,hl			; HL = rowgraph, DE = rowstride
	dec c
	jr z,cc_mask2_rb_last
cc_mask2_rb_mul:
	add hl,de
	dec c
	jr nz,cc_mask2_rb_mul
cc_mask2_rb_last:
	ld d,a				; HL = rowgraph + (cols - 1) * rowstride
	call _JSP_DRAW_MASK2LB_ALT
	jp cc_next
cc_mask2_nr:
	inc hl
	inc hl				; (cols and page are not needed)
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
	ld a,c
	or a
	jr z,cc_mask2_nr_col
cc_mask2_nr_mul:
	add hl,de
	dec c
	jr nz,cc_mask2_nr_mul
cc_mask2_nr_col:
	ld bc,cc_scratch
	call _JSP_DRAW_MASK2NR

	;; ---- the other records of the list that hold the cell's column ----
cc_next:
	pop hl				; the next record
	inc hl
	ld a,(hl)			; 0xFF columns: it is the end marker (the
	inc a				; usual case: the cell has no other sprite)
	jr z,cc_blit
	dec hl
	pop bc
	push bc				; B = L0 of the cell
	jp cc_more
cc_more_next:
	inc hl
	inc hl
	inc hl
cc_more:
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jp nc,cc_more_next
	inc hl
	ld d,(hl)
	inc d
	dec d
	jp nz,cc_record

	;; ---- end marker: blit the cell + write its attribute ----
cc_blit:
	pop bc				; the loop's B and C
	ld a,(rd_smc_scr_hi+1)
	ld h,a
	ld l,b				; HL = pixel address of line 0
	ld de,(cc_scratch)
	ld (hl),e
	inc h
	ld (hl),d
	inc h
	ld de,(cc_scratch+2)
	ld (hl),e
	inc h
	ld (hl),d
	inc h
	ld de,(cc_scratch+4)
	ld (hl),e
	inc h
	ld (hl),d
	inc h
	ld de,(cc_scratch+6)
	ld (hl),e
	inc h
	ld (hl),d
	ld a,(rd_smc_attr_hi+1)
	ld h,a				; HL = attribute address
	ld a,iyl
	ld (hl),a

	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_sprn_bits		; dirty cells left in this byte
	pop hl				; HL -> the DTT byte
	ret

	section data_compiler
cc_scratch:		ds 8
