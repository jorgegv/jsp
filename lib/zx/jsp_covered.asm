;; jsp_covered — sprite loop of a dirty byte and covered-cell compositor
;; (assembly, Task 3.3)
;;
;; The second half of the redraw of a row that sprites cross (the walk is
;; lib/zx/jsp_redraw.asm): the dirty cells of a DTT byte that are not
;; foreground are looked up in the row's sprite list (jsp_zx_row_list, built
;; by jsp_redraw for the row).  A cell that no record of the list holds is a
;; background cell (rd_bg_cell, in jsp_redraw.asm).  A covered cell is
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
;; The cell part of a struct jsp_zx_frame (include/jsp.h), offsets from the
;; address in the record:
;;   +0 cs  +1 ismask2  +2 rottbl_msb  +3 cols  +4 color  +5 color_mask
;;   +6 base(w)  +8 rowstride(w)  +10 r0  +11 c0
;; (r0,c0) is the footprint origin; the visible rectangle of the entry is
;; already cut to the screen and to the sprite's clip rectangle.
;;
;; C reference of what the loop computes (B = L0 of the cell, C = the dirty
;; bits not yet looked at, bit 0 = cell B; never entered with C == 0):
;;
;;   void sprite_row_cell( row, col ) {          // one iteration of rd_spr_bits
;;       uint8_t L0 = L0_BASE( row ) | col;      // ( row & 7 ) << 5 | col
;;       uint8_t *rec = jsp_zx_row_list;
;;       uint8_t attr, covered = 0;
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
;;           i = row - f->r0; j = col - f->c0;   // cell of the sprite
;;           pdc = ( j == 0 ) ? 0 : ( j >= f->cols ) ? f->cols - 1 : j;
;;           graph = f->base + pdc * f->rowstride + i * f->cs;
;;           if ( j == 0 )            draw_lb( cc_scratch, graph );
;;           else if ( j >= f->cols ) draw_rb( cc_scratch, graph );
;;           else                     draw( cc_scratch, graph, graph - f->rowstride );
;;           if ( f->color )
;;               attr = ( attr & f->color_mask ) | ( f->color & ~f->color_mask );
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
	extern _JSP_DRAW_LOAD1LB
	extern _JSP_DRAW_LOAD1RB
	extern _JSP_DRAW_MASK2
	extern _JSP_DRAW_MASK2LB
	extern _JSP_DRAW_MASK2RB
	;; lib/zx/jsp_redraw.asm: the background cell, and the row-dependent
	;; address high bytes it has as operands (patched per dirty row)
	extern rd_bg_cell
	extern rd_smc_btt_hi
	extern rd_smc_scr_hi
	extern rd_smc_attr_hi
	extern rd_smc_bat_hi

	public rd_spr_bits
	public cc_row			; row being walked, written by jsp_redraw
	public cc_scratch		; compositing buffer; the jsp_draw_* kernels
					; address it absolutely (see those files)

	defc CC_BAT_LO = 0x40		; low byte of _jsp_bat, asserted in lib/jsp_data.c

;; ---- sprite loop: dirty cells that are not foreground, row with sprites ----
;; Same B and C as the background loop of jsp_redraw.asm, whose cell comes
;; back here (rd_bg_tail).  Exit as that loop: POP HL (the DTT pointer) / RET.
rd_spr_next:
	inc b
rd_spr_bits:
	srl c				; CY = dirty?
	jp nc,rd_spr_next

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

	;; ---- covered cell ----
	;; The kernels destroy BC: the loop's B and C wait on the stack.
	push bc
	push hl				; -> the record's pointer high byte
	ld a,b
	and 31
	ld (cc_col),a
	;; attribute: starts as the BAT one
	ld a,(rd_smc_bat_hi+1)
	ld h,a
	ld a,b
	add a,CC_BAT_LO
	ld l,a				; HL = &jsp_bat[cell]
	ld a,(hl)
	ld (cc_attr),a
	;; scratch: starts as the BTT tile
	ld a,(rd_smc_btt_hi+1)
	ld h,a
	ld a,b
	add a,a
	ld l,a				; HL = &jsp_btt[cell]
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
	pop hl
	ld d,(hl)

;; ---- one covering record: composite its sprite's slice into cc_scratch ----
;; HL -> the record's pointer high byte, D = that byte
cc_record:
	inc hl
	ld e,(hl)
	inc hl
	push hl				; the next record
	push de
	pop ix				; IX = the cell part of the frame entry

	ld a,(ix+4)
	ld (cc_color),a			; color
	ld a,(ix+5)
	ld (cc_cmask),a			; color_mask

	;; i = row - r0 ; j = col - c0  (footprint origin, not the visible one)
	ld a,(cc_row)
	sub (ix+10)
	ld (cc_i),a
	ld a,(cc_col)
	sub (ix+11)
	ld (cc_j),a

	;; pdc = (j==0) ? 0 : (j>=cols) ? cols-1 : j
	or a				; A = j
	jr z,cc_pdc_done		; j==0 -> pdc 0
	cp (ix+3)			; j vs cols: CF if j<cols
	jr c,cc_pdc_done		; pdc = j
	ld a,(ix+3)
	dec a				; pdc = cols-1
cc_pdc_done:
	;; pdc is now in A; the ld r,(ix+d) below do not touch A, so it
	;; stays live straight into the rowstride-add count.

	;; graph = base + pdc*rowstride + i*cs  (repeated addition)
	ld l,(ix+6)
	ld h,(ix+7)			; HL = base
	ld e,(ix+8)
	ld d,(ix+9)			; DE = rowstride
	or a				; A = pdc
	jr z,cc_no_pdc
	ld b,a
cc_pdc_add:
	add hl,de
	djnz cc_pdc_add
cc_no_pdc:
	ld a,(cc_i)
	or a
	jr z,cc_no_i
	ld b,a
	ld d,0
	ld e,(ix+0)			; DE = cs
cc_i_add:
	add hl,de
	djnz cc_i_add
cc_no_i:
	ld (cc_graph),hl

	;; dispatch: j==0 left border, j>=cols right border, else middle
	;;
	;; The kernels are entered at their register entry points:
	;;     A  = rotation table page (rottbl_msb)
	;;     HL = graphic of this column, DE = graphic of the left column
	;;     BC = destination (cc_scratch)
	;; BC is loaded before EVERY call: the no-rotation kernels write through
	;; it, the rotated ones destroy it.  MASK2 LB/RB also destroy B'.  IX
	;; (the frame entry) survives every kernel.
	ld a,(cc_j)
	or a
	jp z,cc_draw_lb
	cp (ix+3)			; j vs cols
	jp nc,cc_draw_rb		; j >= cols

;; ---- middle column: graph_left = graph - rowstride ----
	ld hl,(cc_graph)
	ld e,(ix+8)
	ld d,(ix+9)
	or a				; clear carry
	sbc hl,de			; HL = graph_left
	ex de,hl			; DE = graph_left
	ld hl,(cc_graph)		; HL = graph
	ld bc,cc_scratch		; BC = dst
	ld a,(ix+1)			; ismask2
	or a
	ld a,(ix+2)			; A = rottbl_msb (flags stay)
	jr nz,cc_mid_mask
	call _JSP_DRAW_LOAD1
	jr cc_after_draw
cc_mid_mask:
	call _JSP_DRAW_MASK2
	jr cc_after_draw

;; ---- left border ----
cc_draw_lb:
	ld hl,(cc_graph)		; HL = graph
	ld bc,cc_scratch		; BC = dst
	ld a,(ix+1)
	or a
	ld a,(ix+2)			; A = rottbl_msb (flags stay)
	jr nz,cc_lb_mask
	call _JSP_DRAW_LOAD1LB
	jr cc_after_draw
cc_lb_mask:
	call _JSP_DRAW_MASK2LB
	jr cc_after_draw

;; ---- right border ----
cc_draw_rb:
	ld hl,(cc_graph)		; HL = graph (last column)
	ld bc,cc_scratch		; BC = dst
	ld a,(ix+1)
	or a
	ld a,(ix+2)			; A = rottbl_msb (flags stay)
	jr nz,cc_rb_mask
	call _JSP_DRAW_LOAD1RB
	jr cc_after_draw
cc_rb_mask:
	call _JSP_DRAW_MASK2RB

;; ---- apply sprite colour (skipped when color == 0) ----
;; SEAM (ZX, doc/CPC-TARGET-PLAN.md §6): ZX attribute colour merge — no-op on CPC (colour is in the pixels).
cc_after_draw:
	ld a,(cc_color)
	or a
	jr z,cc_comp_next
	;; attr = (attr & cmask) | (color & ~cmask)
	ld hl,cc_attr
	ld a,(cc_cmask)
	and (hl)
	ld c,a				; C = attr & cmask
	ld a,(cc_cmask)
	cpl
	ld b,a				; B = ~cmask
	ld a,(cc_color)
	and b
	or c
	ld (hl),a

	;; ---- the other records of the list that hold the cell's column ----
cc_comp_next:
	pop hl				; the next record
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
	ld a,(cc_attr)
	ld (hl),a

	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_spr_bits		; dirty cells left in this byte
	pop hl				; HL -> the DTT byte
	ret

	section data_compiler
cc_row:			db 0
cc_col:			db 0
cc_attr:		db 0
cc_i:			db 0
cc_j:			db 0
cc_color:		db 0
cc_cmask:		db 0
cc_graph:		dw 0
cc_scratch:		ds 8
