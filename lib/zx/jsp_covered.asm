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
;; composited here (cc_multi):
;;
;;   - the attribute is folded over every covering sprite and written
;;   - the top sprite (the last covering record) is drawn straight to the
;;     screen by the handlers of lib/zx/jsp_draw_direct.asm
;;   - if it is MASK2, its background is an 8-byte scratch where the
;;     sprites below it were composited first over the BTT tile, in
;;     z-order (the order of the list), by the kernels cc_k_*; a LOAD1
;;     sprite on top hides everything below it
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
	;; and its kernels, which also draw the top sprite of a cell with more
	extern dc_load1_rot
	extern dc_load1_nr
	extern dc_mask2_rot_iy
	extern dk_mask2_n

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

;; ---- cell covered by two or more sprites ----
;; In: DE -> the cell part of the first covering record, IXL = its col - cmin,
;; HL -> the ncols byte of the second covering record, B = L0 of the cell,
;; C = the dirty bits not yet looked at.
;;
;; First pass over the covering records (cc_pre_*): the attribute is folded
;; over all of them in z-order and written, and the top one (the last in the
;; list) is found.  If the top sprite is LOAD1 it overwrites the whole cell:
;; it is the only one drawn.  If it is MASK2, the sprites below it are
;; composited into an 8-byte scratch, in z-order, by the kernels cc_k_*: the
;; bottom one reads the BTT tile as its background (cc_bg), the others the
;; scratch, so the scratch is not seeded.  The top sprite is then drawn straight to
;; the screen by the kernels of the cells with one sprite
;; (lib/zx/jsp_draw_direct.asm: dk_*), with the scratch as their background
;; tile.  Each screen byte is still written once.
;;
;; A rotated MASK2 sprite below the top one has unrolled kernels, a middle
;; one (cc_k_m2m) and a border one (cc_k_m2b), as the cells with one sprite.
;; A rotated LOAD1 sprite's left or right border is drawn by the looped
;; middle-column kernel (cc_k_l1r) with a dummy column of 0s (cc_dummy_l1)
;; in place of the missing neighbour: CARRY( page, 0 ) = IN( page, 0 ) = 0,
;; so the pixels the column does not reach are 0, as the LOAD1 border
;; kernels of the cells with one sprite give.  (IN( p, v ) = v >> s and
;; CARRY( p, v ) = ( v << ( 8 - s ) ) & 0xFF, the ZX rotation tables of
;; lib/jsp_init.c, s = 1..7.)  In the C reference below a MASK2 dummy is a
;; column of (mask 0xFF, graph 0) pairs: CARRY( page, 0xFF ) is exactly the
;; border mask ~IN( page, 0xFF ), and IN( page, 0xFF ) = ~CARRY( page, 0xFF ).
;;
;; The loop's B and C wait on the stack, and above them where the scan of the
;; row list goes on (the deepest use of the stack: 10 bytes below
;; jsp_redraw's caller).
;;
;;   void multi_sprite_cell( row, col ) {        // L0, the covering records
;;       uint8_t attr = jsp_bat[ cell ], n = 0;
;;       for ( each covering record r, in list order ) {
;;           attr = ( attr & r->f->cm ) | r->f->pre;
;;           top = r; n++;
;;       }
;;       *attribute_address( row, col ) = attr;
;;       if ( top->f->kind & 0x80 ) {            // MASK2 on top
;;           bg = jsp_btt[ cell ];               // cc_bg
;;           for ( the first n - 1 covering records r ) {
;;               composite_record( r->f, L0 - r[ 0 ], cc_scratch );   // into the scratch
;;               bg = cc_scratch;
;;           }
;;       }                                       // LOAD1 on top: nothing below shows
;;       composite_record( top->f, L0 - top[ 0 ], screen );           // the cell itself
;;   }
;;
;;   // dst: cc_scratch (cc_k_* kernels, background bg) or the screen (direct
;;   // kernels, which read the background from bg = cc_scratch)
;;   void composite_record( f, uint8_t col_cmin, dst ) {     // cc_record
;;       j = col_cmin + f->dj;                            // sprite column of the cell
;;       p = f->rowgraph + j * f->rowstride;              // 16-bit
;;       if ( !( f->kind & 0x40 ) )                       // x-aligned
;;           for ( n = 0; n < 8; n++ )
;;               dst[ n ] = MASK2 ? ( bg[ n ] & p[ 2 * n ] ) | p[ 2 * n + 1 ] : p[ n ];
;;       else {
;;           this = ( j == f->cols ) ? dummy : p;
;;           left = ( j == 0 ) ? dummy : p - f->rowstride;
;;           for ( n = 0; n < 8; n++ )
;;               dst[ n ] = MASK2
;;                   ? ( bg[ n ] & ( IN( f->page, this[ 2 * n ] ) | CARRY( f->page, left[ 2 * n ] ) ) )
;;                     | CARRY( f->page, left[ 2 * n + 1 ] ) | IN( f->page, this[ 2 * n + 1 ] )
;;                   : IN( f->page, this[ n ] ) | CARRY( f->page, left[ n ] );
;;       }
;;   }
cc_multi:
	push bc				; the loop's B and C
	dec hl				; HL -> the second record
	push hl
	ld a,b
	add a,RD_BAT_LO
	ld l,a
	ld a,(rd_smc_bat_hi+1)
	ld h,a				; HL = &jsp_bat[cell]
	ld c,(hl)			; C = attr: starts as the BAT one
	pop hl
	ld ixh,0			; IXH = covering records

	;; ---- first pass: attribute, number of records, the top one ----
	;; DE -> the cell part of a covering record, IXL = its col - cmin
cc_pre_rec:
	ld a,(de)
	and c				; cm
	ld c,a
	inc de
	ld a,(de)
	or c				; pre
	ld c,a				; attr = (attr & cm) | pre
	inc de				; DE -> kind
	inc ixh
cc_pre_scan:				; the next record that holds the cell
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	inc hl
	jr c,cc_pre_hit
	inc hl
	inc hl
	jr cc_pre_scan
cc_pre_hit:				; HL -> its pointer, A = col - cmin
	ld iyl,a
	ld a,(hl)
	or a
	jr z,cc_pre_end			; end marker: the record before is the top one
	ld d,a
	inc hl
	ld e,(hl)
	inc hl				; HL -> the next record
	ld a,iyl
	ld ixl,a
	jr cc_pre_rec

	;; DE -> kind of the top record, IXL = its col - cmin, IXH = covering
	;; records (2 or more), C = the attribute
cc_pre_end:
	ld a,(rd_smc_attr_hi+1)
	ld h,a
	ld l,b				; HL = attribute address
	ld (hl),c
	ld a,(de)			; kind of the top record
	dec de
	dec de				; DE -> its cell part
	add a,a				; carry = MASK2
	ld a,ixl
	jr nc,cc_top			; LOAD1 on top: nothing below shows
	;; MASK2 on top: scratch = the BTT tile, then the records below it
	ld a,b
	add a,a
	ld l,a
	ld a,(rd_smc_btt_hi+1)
	ld h,a				; HL = &jsp_btt[cell]
	ld a,(hl)
	inc l				; no carry: the BTT is 256-aligned
	ld h,(hl)
	ld l,a				; HL = tile
	ld (cc_bg),hl			; the background of the bottom record
	ld a,ixh
	dec a
	ld (cc_n),a			; records left below the top one
	pop bc
	push bc				; B = L0
	ld hl,_jsp_zx_row_list
	jr cc_scan

	;; ---- the next record of the list that holds the cell's column ----
	;; (never the end marker: the top record ends the cell)
cc_next:
	ld hl,cc_scratch
	ld (cc_bg),hl			; the background of the records above
	ld hl,cc_n
	dec (hl)
	pop hl				; where the scan goes on
	pop bc
	push bc				; B = L0 of the cell
	jr z,cc_scan_top		; (the flags of dec (hl)) all below done
cc_scan:
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	inc hl
	jr c,cc_hit
	inc hl
	inc hl
	jr cc_scan
cc_hit:					; A = col - cmin
	ld d,(hl)
	inc hl
	ld e,(hl)			; DE -> the record's cell part
	inc hl				; HL -> the next record
	push hl
	jr cc_record			; a record below the top one

	;; the same scan, for the top record
cc_scan_top:
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	inc hl
	jr c,cc_hit_t
	inc hl
	inc hl
	jr cc_scan_top
cc_hit_t:
	ld d,(hl)
	inc hl
	ld e,(hl)
	inc hl
	push hl
	ld c,a
	;; the top one, MASK2: x-aligned through cc_record, rotated by the handler
	inc de
	inc de
	ld a,(de)			; kind
	dec de
	dec de
	and 0x40			; rotated?
	ld a,c
	jr z,cc_record
cc_hit_top:
	pop hl				; (the scan position)
	ld iy,cc_scratch		; the background of the direct kernels

;; ---- the top record, drawn by the handlers of the cells with one sprite ----
;; In: A = col - cmin, DE -> the cell part of the record's frame entry; for
;; a MASK2 sprite (always rotated here), IY = cc_scratch, its background.
;; The attribute is written already.  The loop's B and C on the stack.
cc_top:
	ld ixl,a
	pop bc
	push bc				; B = L0
	ld c,b
	ld a,(rd_smc_scr_hi+1)
	ld b,a				; BC = pixel address of line 0
	ex de,hl
	inc hl
	inc hl				; (cm and pre)
	ld a,(hl)			; kind
	inc hl				; HL -> rowgraph
	add a,a				; carry = MASK2, sign = rotated
	jp c,dc_mask2_rot_iy		; (lib/zx/jsp_draw_direct.asm)
	jp m,dc_load1_rot
	jp dc_load1_nr

;; ---- one covering record below the top one, or the top one if it is an
;; x-aligned MASK2 sprite ----
;; In: A = col - cmin, DE -> the cell part of the record's frame entry, the
;; scan position on the stack.  cc_n != 0: composited into cc_scratch by a
;; looped kernel, then back to the scan (cc_next).  cc_n == 0: the top
;; record, drawn to the screen by the direct kernel, which ends the cell.
cc_record:
	ex de,hl			; HL -> cm
	ld c,a				; C = col - cmin
	inc hl
	inc hl				; (cm and pre: folded by the first pass)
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
	jr c,cc_m2r

	;; ---- LOAD1, rotated: the middle-column kernel, with a dummy column
	;; (cc_dummy_l1) in place of the missing neighbour of a border ----
	ld bc,cc_dummy_l1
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
cc_rot_lb:
	ld h,b				; j == 0: left = dummy
	ld l,c
cc_rot_left:
	ld a,ixh
	or a
	jr nz,cc_rot_this
cc_rot_rb:
	ld d,b				; j == cols: this = dummy
	ld e,c
cc_rot_this:
	push hl
	pop ix				; IX = left
	ld a,iyl
	ld iy,cc_scratch
	ld h,a				; H = rotation page
	ld b,8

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

	;; ---- MASK2, rotated: a border kernel and a middle one, unrolled, as
	;; the cells with one sprite have (lib/zx/jsp_draw_direct.asm), into the
	;; scratch ----
cc_m2r:
	ld a,ixl
	or a
	jp z,cc_m2r_lb			; j == 0: the graphic is p = rowgraph
	ex de,hl			; DE = this = p, HL = rowstride
	ld a,e
	sub l
	ld l,a
	ld a,d
	sbc a,h
	ld h,a				; HL = left = p - rowstride
	ld a,ixh
	or a
	jp z,cc_m2r_rb			; j == cols
	push hl
	pop ix				; IX = left
	ld a,iyl
	ld iy,(cc_bg)
	ld bc,cc_scratch
	ld h,a				; H = rotation page

;; kernel MASK2 middle, into the scratch: 144 T per byte
;; In: DE = graphic of this column, IX = graphic of the column on its left,
;; both (mask, graph) pairs, H = rotation page, IY = background,
;; BC = cc_scratch
cc_k_m2m:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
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
	inc bc
	ENDR
	jp cc_next

cc_m2r_rb:				; right border: what the last column (left)
	ld a,iyl			; pushes out, next rotation page
	inc a
	jr cc_m2r_b
cc_m2r_lb:
	ld a,iyl
cc_m2r_b:				; HL = graphic, A = rotation page
	ld d,a
	ld e,0xFF
	ld a,(de)
	cpl
	ld c,a				; C = the pixels of the cell that the rotated
	ld iy,(cc_bg)			; column does not reach: they keep the background
	ld ix,cc_scratch

;; kernel MASK2 border, into the scratch: 90 T per byte
;; In: HL = graphic, (mask, graph) pairs, D = rotation page, C = border mask,
;; IY = background, IX = cc_scratch
cc_k_m2b:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7
	ld e,(hl)
	inc hl
	ld a,(de)			; mask, rotated
	or c
	and (iy+n)
	ld e,(hl)
	inc hl
	ex de,hl
	or (hl)				; graph, rotated
	ex de,hl
	ld (ix+n),a
	ENDR
	jp cc_next

;; ---- x-aligned: the graphic is p.  Carry = MASK2 ----
cc_nr:
	ld de,cc_scratch
	ld a,(cc_n)
	inc a
	dec a				; (the carry stays)
	jr z,cc_nr_top
	jr c,cc_k_m2n
cc_l1n:
	ld bc,8				; LOAD1: the column's 8 bytes
	ldir
	jp cc_next

	;; the top record, x-aligned MASK2: DE = cc_scratch, the background
cc_nr_top:
	pop bc				; (the scan position)
	pop bc
	push bc				; B = L0
	ld c,b
	ld a,(rd_smc_scr_hi+1)
	ld b,a				; BC = pixel address of line 0
	jp dk_mask2_n			; (lib/zx/jsp_draw_direct.asm)

;; kernel MASK2 no rotation, unrolled: 52 T per byte
;; In: HL = graphic, (mask, graph) pairs, DE = cc_scratch
cc_k_m2n:
	ld bc,(cc_bg)			; the background
	REPT 8
	ld a,(bc)
	and (hl)
	inc hl
	or (hl)
	inc hl
	ld (de),a
	inc de
	inc bc
	ENDR
	jp cc_next

;; the dummy column of LOAD1: 0s
cc_dummy_l1:
	defb 0,0,0,0,0,0,0,0

	section data_compiler
cc_scratch:		ds 8
cc_n:			ds 1		; records left to composite below the top one
cc_bg:			ds 2		; the background of the next record: the BTT tile, then cc_scratch
