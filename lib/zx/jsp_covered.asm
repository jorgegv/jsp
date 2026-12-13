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
;;     with four compact looped kernels (below, cc_k_*): a border column is
;;     drawn as a middle one with a dummy neighbour column
;;   - copy the result to the screen, then write the cell attribute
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
;;           // every covering sprite, in z-order: a lower sprite's colour
;;           // survives under an upper one with colour 0 or a partial mask
;;           attr = ( attr & f->cm ) | f->pre;
;;           composite_record( f, (uint8_t)( L0 - rec[ 0 ] ) );   // cc_record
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
;; In: DE -> the cell part of the first covering record, IXL = its col - cmin,
;; HL -> the ncols byte of the second covering record, B = L0 of the cell,
;; C = the dirty bits not yet looked at.
;;
;; The loop's B and C wait on the stack, and above them where the scan of the
;; row list goes on after the record being drawn (the deepest use of the
;; stack: 12 bytes below jsp_redraw's caller).  The attribute is folded in
;; cc_attr.  Each covering record is drawn into cc_scratch by one of four
;; looped kernels; a rotated sprite's left or right border is drawn by the
;; middle-column kernel with a dummy column (cc_dummy_m2, cc_dummy_l1) in
;; place of the missing neighbour:
;;
;;   left border  (j == 0):    left = dummy: CARRY( page, 0xFF ) is exactly
;;                             the border mask ~IN( page, 0xFF ), CARRY( page, 0 ) = 0
;;   right border (j == cols): this = dummy, left = the last column:
;;                             IN( page, 0xFF ) = ~CARRY( page, 0xFF ), IN( page, 0 ) = 0
;;
;; (IN( p, v ) = v >> s and CARRY( p, v ) = ( v << ( 8 - s ) ) & 0xFF, the
;; ZX rotation tables of lib/jsp_init.c, s = 1..7.)  So the bytes are the
;; ones the border kernels of the cell with one sprite give.
;;
;;   void composite_record( f, uint8_t col_cmin ) {     // cc_record
;;       j = col_cmin + f->dj;                            // sprite column of the cell
;;       p = f->rowgraph + j * f->rowstride;              // 16-bit
;;       if ( !( f->kind & 0x40 ) )                       // x-aligned
;;           for ( n = 0; n < 8; n++ )
;;               cc_scratch[ n ] = MASK2 ? ( cc_scratch[ n ] & p[ 2 * n ] ) | p[ 2 * n + 1 ]
;;                                       : p[ n ];
;;       else {
;;           this = ( j == f->cols ) ? dummy : p;
;;           left = ( j == 0 ) ? dummy : p - f->rowstride;
;;           for ( n = 0; n < 8; n++ )
;;               cc_scratch[ n ] = MASK2
;;                   ? ( cc_scratch[ n ] & ( IN( f->page, this[ 2 * n ] ) | CARRY( f->page, left[ 2 * n ] ) ) )
;;                     | CARRY( f->page, left[ 2 * n + 1 ] ) | IN( f->page, this[ 2 * n + 1 ] )
;;                   : IN( f->page, this[ n ] ) | CARRY( f->page, left[ n ] );
;;       }
;;   }
cc_multi:
	push bc				; the loop's B and C
	dec hl				; HL -> the second record: the scan goes on
	push hl				; from there (it holds the cell: found again)
	;; attribute: starts as the BAT one
	ld a,b
	add a,RD_BAT_LO
	ld l,a
	ld a,(rd_smc_bat_hi+1)
	ld h,a				; HL = &jsp_bat[cell]
	ld a,(hl)
	ld (cc_attr),a
	;; scratch: starts as the BTT tile
	ld a,b
	add a,a
	ld l,a
	ld a,(rd_smc_btt_hi+1)
	ld h,a				; HL = &jsp_btt[cell]
	ld a,(hl)
	inc l				; no carry: the BTT is 256-aligned
	ld h,(hl)
	ld l,a				; HL = tile
	push de
	ld de,cc_scratch
	ld bc,8
	ldir
	pop de
	ld a,ixl			; the first record

;; ---- one covering record: composite its sprite's slice into cc_scratch ----
;; In: A = col - cmin, DE -> the cell part of the record's frame entry.
cc_record:
	ex de,hl			; HL -> cm
	ld c,a				; C = col - cmin
	ld a,(cc_attr)
	and (hl)			; cm
	inc hl
	or (hl)				; pre
	inc hl
	ld (cc_attr),a			; attr = (attr & cm) | pre
	ld b,(hl)			; B = kind
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph: the graphic of the sprite's
	inc hl				; column 0 for this screen row
	ld a,c
	add a,(hl)			; j = col - cmin + dj
	inc hl				; HL -> cols
	ld ixl,a			; IXL = j
	ld c,a
	ld a,(hl)
	sub c
	ld ixh,a			; IXH = cols - j
	inc hl
	ld a,(hl)
	ld iyl,a			; IYL = rotation page
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
	ld a,c
	or a
	jr z,cc_p
cc_p_mul:
	add hl,de
	dec a
	jr nz,cc_p_mul
cc_p:					; HL = p = rowgraph + j * rowstride
	ld a,b
	add a,a				; carry = MASK2, sign = rotated
	jp p,cc_nr
	ld bc,cc_dummy_l1
	jr nc,cc_rot
	ld bc,cc_dummy_m2
cc_rot:					; BC = the dummy column of the sprite's kind
	ex de,hl			; DE = this = p, HL = rowstride
	ld a,e
	sub l
	ld l,a
	ld a,d
	sbc a,h
	ld h,a				; HL = left = p - rowstride
	ld a,ixl
	or a
	jr nz,cc_rot_left
	ld h,b				; j == 0: left = dummy
	ld l,c
cc_rot_left:
	ld a,ixh
	or a
	jr nz,cc_rot_this
	ld d,b				; j == cols: this = dummy
	ld e,c
cc_rot_this:
	push hl
	pop ix				; IX = left
	ld a,iyl
	ld iy,cc_scratch
	ld h,a				; H = rotation page
	ld a,c
	cp cc_dummy_m2 & 0xFF		; (the two dummies differ in their low byte)
	ld b,8
	jr z,cc_k_m2r

;; kernel LOAD1 rotated, looped: 110 T per byte
;; In: DE = this column, IX = left column, H = rotation page, IY = cc_scratch,
;; B = 8
cc_k_l1r:
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; this column, rotated right
	inc h
	ld l,(ix+0)
	or (hl)				; what the left column pushes in
	dec h
	ld (iy+0),a
	inc iy
	inc ix
	djnz cc_k_l1r
	jp cc_next

;; kernel MASK2 rotated, looped: 193 T per byte.  The same registers, both
;; columns (mask, graph) pairs
cc_k_m2r:
	ld a,(de)
	inc de
	ld l,a
	ld a,(hl)			; mask, rotated right
	inc h
	ld l,(ix+0)
	or (hl)				; mask pushed in by the left column
	and (iy+0)
	ld l,(ix+1)
	or (hl)				; graph pushed in by the left column
	dec h
	ex de,hl			; (the rotation page waits in D)
	ld e,(hl)
	inc hl
	ex de,hl
	or (hl)				; graph, rotated right
	ld (iy+0),a
	inc iy
	inc ix
	inc ix
	djnz cc_k_m2r
	jp cc_next

;; ---- x-aligned: the graphic is p.  Carry = MASK2 ----
cc_nr:
	ld de,cc_scratch
	jr c,cc_k_m2n
	ld bc,8				; LOAD1: the column's 8 bytes
	ldir
	jp cc_next

;; kernel MASK2 no rotation, looped: 59 T per byte
;; In: HL = graphic, (mask, graph) pairs, DE = cc_scratch
cc_k_m2n:
	ld b,8
cc_k_m2n_loop:
	ld a,(de)
	and (hl)
	inc hl
	or (hl)
	inc hl
	ld (de),a
	inc de
	djnz cc_k_m2n_loop

	;; ---- the other records of the list that hold the cell's column ----
cc_next:
	pop hl				; where the scan goes on
	pop bc
	push bc				; B = L0 of the cell
cc_scan:
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	inc hl
	jr c,cc_hit
	inc hl
	inc hl
	jp cc_scan
cc_hit:
	ld d,(hl)			; high byte of the record's pointer
	inc hl
	ld e,(hl)
	inc hl				; HL -> the next record
	inc d
	dec d
	jr z,cc_blit			; end marker: the cell is composited
	push hl
	jp cc_record

	;; ---- blit the cell + write its attribute ----
cc_blit:
	pop bc				; the loop's B and C
	ld a,(rd_smc_attr_hi+1)
	ld h,a
	ld l,b				; HL = attribute address
	ld a,(cc_attr)
	ld (hl),a
	ld a,(rd_smc_scr_hi+1)
	ld h,a				; HL = pixel address of line 0
	ld de,cc_scratch
cc_blit_loop:
	ld a,(de)
	ld (hl),a
	inc de
	inc h
	ld a,h
	and 7				; SCR_HI is a multiple of 8: 8 lines done
	jr nz,cc_blit_loop

	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_sprn_bits		; dirty cells left in this byte
	pop hl				; HL -> the DTT byte
	ret

;; the dummy columns: a MASK2 column of (mask 0xFF, graph 0) pairs and a
;; LOAD1 column of 0s
cc_dummy_m2:
	defb 0xFF,0,0xFF,0,0xFF,0,0xFF,0,0xFF,0,0xFF,0,0xFF,0,0xFF,0
cc_dummy_l1:
	defb 0,0,0,0,0,0,0,0

	section data_compiler
cc_scratch:		ds 8
cc_attr:		ds 1
