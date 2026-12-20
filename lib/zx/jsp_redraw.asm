;; jsp_redraw — flicker-free single-pass recompositing (assembly)
;;
;; jsp_redraw_begin() first precomputes jsp_zx_frames[] for the frame.
;; The dirty table (DTT, 4 bytes per character row) is then walked a row at
;; a time: a row with no dirty cell is skipped with one test of its 4 bytes.
;; For a dirty row, the frame entries that cross it are first collected in
;; the row's sprite list (jsp_zx_row_list).  Then, for every dirty cell:
;;
;;   - foreground cell, or no sprite of the row's list covers it  -> blit
;;     the BTT tile and the BAT attribute straight to the screen (the
;;     common case: the whole initial redraw and every sprite trail)
;;   - covered by one sprite -> drawn straight to the screen by the kernels
;;     of lib/zx/jsp_draw_direct.asm
;;   - covered by two or more -> the sprites under the top one composited
;;     in a scratch buffer, the top one drawn straight to the screen over it
;;     (lib/zx/jsp_covered.asm)
;;
;; Each byte of a cell is written once => flicker-free.  See ENGINE.md.
;;
;; The walk state lives in registers and, around the cell code, on the
;; stack.  IX is saved at entry and restored at exit (the cells with one
;; sprite use it); IY is used (the row list build and the cell code), and
;; JSP does not preserve it.
;;
;; C reference of what the routine computes:
;;
;;   void jsp_redraw( void ) {
;;       jsp_redraw_begin();                 // jsp_zx_frames[], jsp_frame_count
;;       for ( row = 0; row < 24; row++ ) {
;;           uint8_t *d = &jsp_dtt[ 4 * row ];
;;           if ( !( d[ 0 ] | d[ 1 ] | d[ 2 ] | d[ 3 ] ) )
;;               continue;                   // clean row
;;           nrec = build_row_list( row );   // rd_list
;;           for ( k = 0; k < 4; k++ ) {
;;               dirty = d[ k ];
;;               if ( !dirty )
;;                   continue;
;;               d[ k ] = 0;                 // consumed: the DTT ends all 0
;;               // the FTT is not read in a row that no sprite crosses
;;               fg = nrec ? jsp_ftt[ 4 * row + k ] : 0xFF;
;;               for ( b = 0; b < 8; b++ )   // the foreground cells first
;;                   if ( dirty & fg & ( 1 << b ) )
;;                       background_cell( row, 8 * k + b );
;;               for ( b = 0; b < 8; b++ )   // then the other ones
;;                   if ( dirty & ~fg & ( 1 << b ) ) {
;;                       // draws the sprites on the cell, or background_cell()
;;                       // if no record of the list holds its column
;;                       if ( nrec == 1 )    // rd_spr1_bits, lib/zx/jsp_draw_direct.asm
;;                           sprite_row_cell_1( row, 8 * k + b );
;;                       else                // rd_sprn_bits, lib/zx/jsp_covered.asm
;;                           sprite_row_cell( row, 8 * k + b );
;;                   }
;;           }
;;       }
;;   }
;;
;;   // The sprites that cross a row, in registry order (= z-order): one
;;   // 4-byte record each, then an end marker.  L0_BASE( row ) is
;;   // ( row & 7 ) << 5, the screen low byte of the row's column 0.
;;   // Each listed entry also gets its graphic pointer for this row.
;;   uint8_t build_row_list( row ) {
;;       uint8_t *rec = jsp_zx_row_list, n = 0;
;;       for ( i = 0; i < jsp_frame_count; i++ ) {
;;           struct jsp_zx_frame *f = &jsp_zx_frames[ i ];
;;           if ( (uint8_t)( row - f->rmin ) < f->nrows ) {
;;               rec[ 0 ] = f->cmin | L0_BASE( row );
;;               rec[ 1 ] = f->ncols;
;;               rec[ 2 ] = (uint16_t)&f->cm >> 8;       // the entry's
;;               rec[ 3 ] = (uint16_t)&f->cm & 0xFF;     // cell part
;;               rec += 4; n++;
;;               // cs = 16 for MASK2 (kind bit 7), 8 for LOAD1
;;               f->rowgraph = f->gv + row * ( f->kind & 0x80 ? 16 : 8 );
;;           }
;;       }
;;       // end marker: its column test passes for every cell of the row
;;       // (never 0xFF columns), and no frame entry lies in page 0
;;       rec[ 0 ] = L0_BASE( row ); rec[ 1 ] = 0xFF; rec[ 2 ] = 0;
;;       return n;
;;   }
;;
;;   void background_cell( row, col ) {      // rd_bg_cell
;;       cell = 32 * row + col;
;;       for ( n = 0; n < 8; n++ )
;;           *screen_address( row, col, n ) = jsp_btt[ cell ][ n ];
;;       *attribute_address( row, col ) = jsp_bat[ cell ];
;;   }

	section code_compiler

	extern _jsp_redraw_begin
	extern _jsp_frame_count
	extern _jsp_zx_frames
	extern _jsp_zx_row_list
	extern _jsp_dtt
	extern _jsp_ftt
	extern _jsp_btt
	extern _jsp_bat
	;; sprite loop of a dirty byte, for a row with one record in its list
	;; (lib/zx/jsp_draw_direct.asm) and with more (lib/zx/jsp_covered.asm)
	extern rd_spr1_bits
	extern rd_sprn_bits
	;; the cell with one sprite, for the loop of a row whose records share no
	;; column (lib/zx/jsp_draw_direct.asm)
	extern dc_single_ixl
	;; the per-row operands of the cell with one sprite (lib/zx/jsp_draw_direct.asm)
	extern dc_smc_bat_hi
	extern dc_smc_attr_hi
	extern dc_smc_scr_hi

	public _jsp_redraw
	;; for the sprite loop: the background cell and its per-row operands
	public rd_bg_cell
	public rd_bg_tail
	public rd_smc_btt_hi
	public rd_smc_scr_hi
	public rd_smc_attr_hi
	public rd_smc_bat_hi
	;; and, declared at their labels, the hot internal entry points: map-based
	;; profilers book an address under the public label at or below it

	defc ZXF_SIZE = 16		; sizeof( struct jsp_zx_frame ), asserted in lib/jsp_composite.c

;; Layout facts this file relies on, asserted at compile time in
;; lib/jsp_data.c (the table addresses themselves are link-time symbols):
	defc RD_DJ_MAX = 3		; longest list whose records are tested for a
					; shared column (rd_list_moden)
	defc RD_DTT_LO = 0xA0		; low byte of _jsp_dtt: its 96 bytes end their page
	defc RD_BAT_LO = 0x40		; low byte of _jsp_bat
					; and _jsp_btt is 256-aligned
	public RD_BAT_LO		; (jsp_draw_direct.asm and jsp_covered.asm use it)

; void jsp_redraw( void );
_jsp_redraw:
	ld (rd_saved_ix),ix		; IX is used by the cells with one sprite
					; (lib/zx/jsp_draw_direct.asm)
	call _jsp_redraw_begin		; fill jsp_zx_frames[], set _jsp_frame_count

	;; A row that no sprite crosses runs the background loop for every dirty
	;; cell and never reads the FTT; in a row with sprites, every dirty byte
	;; is split with its FTT byte (rd_split1, rd_splitn) and the cells that
	;; are not foreground go through the sprite loop of a row with one
	;; record (rd_spr1_bits) or with more (rd_sprn_bits).  The choice is
	;; patched into the code that starts a dirty byte and into the jump
	;; that ends a background cell: here for a frame without entries (no
	;; row has a list), and by rd_list for each dirty row of a frame with
	;; entries.
	ld hl,rd_bg_bits
	ld (rd_byte_mode+1),hl
	ld (rd_bg_tail+1),hl

	;; A dirty row of a frame with entries sets the row up for both cell
	;; codes and builds its list (rd_walk_dirty); in a frame without entries
	;; only the background cell is set up (rd_walk_bg).  Patched into the
	;; walk's jump once per redraw.
	ld hl,rd_walk_dirty
	ld a,(_jsp_frame_count)
	or a
	jr nz,rd_walk_mode
	ld hl,rd_walk_bg
rd_walk_mode:
	ld (rd_walk_jp+1),hl
	;; no row pair has its high bytes set yet (0: L & 0xF8 is never 0)
	xor a
	ld (rd_smc_pair+1),a
	ld (rd_smc_pair_bg+1),a
	ld (rd_smc_next+1),a		; no row reuses a list yet
	ld hl,rd_map_build
	ld (rd_smc_map+1),hl		; the first row that could reuse a list
					; builds the change map

	ld hl,_jsp_dtt
	jp rd_walk

;; ---- per-row loop: 24 rows of 4 DTT bytes ----
;; The DTT is 96 bytes that end at the last byte of their page (asserted in
;; lib/jsp_data.c): HL is stepped with INC L, and the INC L that leaves the
;; last row wraps L to 0, which ends the walk.
;; (Section smc_user: the jump to a dirty row is patched by jsp_redraw.)
	section smc_user
	public rd_walk
rd_walk:
	ld a,(hl)
	inc l
	or (hl)
	inc l
	or (hl)
	inc l
	or (hl)
rd_walk_jp:
	jp nz,rd_walk_dirty		; some cell of this row is dirty; patched:
					; rd_walk_dirty or rd_walk_bg
rd_walk_next:
	inc l
	jp nz,rd_walk

	;; the DTT is all 0 again: every dirty byte was cleared when it was read
	ld ix,(rd_saved_ix)
	ret

;; (The dirty row code stays in section smc_user: it holds the operand of
;; its row pair test.)

;; ---- dirty row of a frame without entries ----
;; As rd_walk_dirty below, for the background cell only: its four address
;; high bytes (the cell with one sprite is not used in such a frame), then
;; the row's bytes, all through the background loop (rd_byte_mode and
;; rd_bg_tail are set to it for the whole redraw).
	public rd_walk_bg
rd_walk_bg:
	ld a,l
	and 0xF8			; the row pair, as in rd_walk_dirty
rd_smc_pair_bg:
	cp 0				; patched: the pair whose high bytes are set
	jp z,rd_row_bytes
	ld (rd_smc_pair_bg+1),a
	ld a,l
	rlca
	rlca
	rlca
	and 0x07			; L >> 5
	add a,0x58 - ( RD_DTT_LO >> 5 )
	ld (rd_smc_attr_hi+1),a		; ATTR_HI
	add a,a
	add a,a
	add a,a
	xor 0x80
	ld (rd_smc_scr_hi+1),a		; SCR_HI
	ld a,l
	rrca
	rrca
	rrca
	rrca
	and 0x0F			; L >> 4
	add a,_jsp_btt/256 - ( RD_DTT_LO >> 4 )
	ld (rd_smc_btt_hi+1),a		; BTT_HI
	ld a,l
	sub RD_DTT_LO - 8		; 4 * row + 11
	rlca
	rlca
	rlca
	and 0x03			; (row + 2) >> 3
	add a,_jsp_bat/256
	ld (rd_smc_bat_hi+1),a		; BAT_HI
	jp rd_row_bytes

;; ---- dirty row: its 4 DTT bytes of 8 cells ----
;; HL -> the row's last DTT byte: L = RD_DTT_LO + 4 * row + 3.
;;
;; A cell's addresses all share the low byte L0 = ((row & 7) << 5) | col (the
;; BTT entry: 2 * L0, the BAT entry: L0 + RD_BAT_LO), and their high bytes
;; depend on the row only.  They are computed here, once per dirty row, and
;; patched into the operands of the background cell code (rd_bg_cell) and of
;; the cell with one sprite (dc_single, lib/zx/jsp_draw_direct.asm):
;;
;;     ATTR_HI = 0x58 | ( row >> 3 )                // attribute RAM
;;     SCR_HI  = 0x40 | ( row & 0x18 )              // pixel line 0
;;     BTT_HI  = ( jsp_btt >> 8 ) + ( row >> 2 )
;;     BAT_HI  = ( jsp_bat >> 8 ) + ( ( row + 2 ) >> 3 )
;;
;; Each one is derived straight from L (no row counter is kept), using
;; L >> 5 = 5 + (row >> 3), L >> 4 = 10 + (row >> 2) and
;; (L - 0x98) >> 5 = (4 * row + 11) >> 5 = (row + 2) >> 3.
;;
;; The four are the same for rows 2m and 2m + 1 (they change at rows that
;; are multiples of 4 and at rows 8k + 6): a dirty row of the pair whose
;; high bytes are set already skips them.  L & 0xF8 is the pair; the one set
;; is the operand of rd_smc_pair, which jsp_redraw clears.
;;
;;     if ( ( row & ~1 ) != pair ) { pair = row & ~1; ...set the four... }
	public rd_walk_dirty
rd_walk_dirty:
	ld a,l
	and 0xF8			; the row pair: 8 DTT bytes
rd_smc_pair:
	cp 0				; patched: the pair whose high bytes are set
	jp z,rd_walk_list		; this pair: they are set
	ld (rd_smc_pair+1),a
	ld a,l
	rlca
	rlca
	rlca
	and 0x07			; A = L >> 5 = 5 + (row >> 3)
	add a,0x58 - ( RD_DTT_LO >> 5 )
	ld (rd_smc_attr_hi+1),a		; ATTR_HI = 0x58 | (row >> 3)
	ld (dc_smc_attr_hi+1),a
	add a,a
	add a,a
	add a,a				; low byte of ATTR_HI * 8 = 0xC0 | (row & 0x18)
	xor 0x80
	ld (rd_smc_scr_hi+1),a		; SCR_HI = 0x40 | (row & 0x18)
	ld (dc_smc_scr_hi+1),a
	ld a,l
	rrca
	rrca
	rrca
	rrca
	and 0x0F			; A = L >> 4 = 10 + (row >> 2)
	add a,_jsp_btt/256 - ( RD_DTT_LO >> 4 )
	ld (rd_smc_btt_hi+1),a		; BTT_HI
	ld a,l
	sub RD_DTT_LO - 8		; A = 4 * row + 11
	rlca
	rlca
	rlca
	and 0x03			; A = (row + 2) >> 3
	add a,_jsp_bat/256
	ld (rd_smc_bat_hi+1),a		; BAT_HI
	ld (dc_smc_bat_hi+1),a

	;; ---- the row's sprite list (a frame with entries: rd_walk_bg is the
	;; dirty row of a frame without) ----
	;; The registers of the main set keep HL (the DTT pointer), DE = where
	;; the next record goes, C = the row's L0 base and B = 8 * row; IY is
	;; 16 * row.  The frame entries are walked in the alternate set:
	;; HL' = entry, B' = entries left, C' = row, DE' = ZXF_SIZE - 1.
rd_walk_list:
	ld a,l
rd_smc_next:
	cp 0				; patched: L of the row right below the last
					; listed one (0: none)
rd_smc_map:
	jp z,rd_map_build		; patched: rd_map_build, then rd_map_look
	public rd_list_build
rd_list_build:
	ld a,(_jsp_frame_count)
	exx
	ld b,a				; B' = entries left
	exx
	ld a,l
	sub RD_DTT_LO + 3		; A = 4 * row
	ld d,a
	rrca
	rrca				; A = row
	exx
	ld c,a				; C' = row
	ld hl,_jsp_zx_frames
	ld de,ZXF_SIZE - 1
	exx
	ld a,d
	add a,a
	ld b,a				; B = 8 * row (184 at most)
	add a,a				; 16 * row: low byte, and bit 8 in the carry
	ld iyl,a
	ld c,a
	ld a,0
	rla
	ld iyh,a			; IY = 16 * row
	ld a,c
	add a,a
	ld c,a				; C = L0 base = (32 * row) & 0xFF
	ld de,_jsp_zx_row_list
	exx
rd_list_entry:
	ld a,c
	sub (hl)			; row - rmin
	inc hl
	cp (hl)				; below nrows?
	jr c,rd_list_add
	add hl,de			; no: next entry (55 T per entry off the row)
	djnz rd_list_entry
	jp rd_list_end
rd_list_add:
	;; record: [cmin | L0 base][ncols][cell part high][cell part low]
	inc hl
	ld a,(hl)			; cmin
	exx
	or c
	ld (de),a
	inc de
	exx
	inc hl
	ld a,(hl)			; ncols
	inc hl
	exx
	ld (de),a
	inc de
	exx
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE' = gv
	inc hl				; HL' -> the entry's cell part
	ld a,h
	exx
	ld (de),a
	inc de
	exx
	ld a,l
	exx
	ld (de),a
	inc de
	exx
	;; rowgraph = gv + row * cs, cs = 16 for MASK2 and 8 for LOAD1
	inc hl
	inc hl				; (cm and pre)
	ld a,(hl)			; kind
	inc hl				; HL' -> rowgraph
	add a,a				; carry = MASK2
	ld a,e
	jr c,rd_list_mask2
	exx
	add a,b				; + 8 * row
	exx
	ld (hl),a
	inc hl
	ld a,d
	adc a,0
	jp rd_list_rowgraph
rd_list_mask2:
	add a,iyl			; + 16 * row
	ld (hl),a
	inc hl
	ld a,d
	adc a,iyh
rd_list_rowgraph:
	ld (hl),a
	ld de,ZXF_SIZE - 1		; DE' again the step of an entry off the row
	ld a,l				; next entry.  16-bit step: the entries are a
	add a,ZXF_SIZE - 10		; C array, of any alignment
	ld l,a
	jr nc,rd_list_step
	inc h
rd_list_step:
	djnz rd_list_entry
rd_list_end:
	exx
	ld a,l
	add a,4				; L of the row below: if it is dirty, it may
	ld (rd_smc_next+1),a		; reuse this list (rd_walk_list)
	;; end marker: [L0 base][0xFF][0].  Its first byte must be the row's L0
	;; base: the sprite loop tests (L0 - first byte) < second byte, which
	;; then passes for every cell of the row.
	ld a,c
	ld (de),a
	inc de
	ld a,0xFF
	ld (de),a
	inc de
	xor a
	ld (de),a
	;; mode of the row's dirty bytes: background if the list is just its end
	;; marker, split with the FTT otherwise, with the sprite loop of a list
	;; of one record, of a longer list whose records share no column, or of
	;; one where two of them share one
	ld a,(_jsp_zx_row_list + 1)
	inc a				; 0xFF: the end marker comes first
	jp z,rd_list_bg
	ld a,(_jsp_zx_row_list + 5)
	inc a				; 0xFF: the end marker comes second
	jr nz,rd_list_moden
	ld de,rd_split1
	ld (rd_byte_mode+1),de
	ld de,rd_spr1_bits
	ld (rd_bg_tail+1),de
	jp rd_row_bytes
	public rd_list_moden
rd_list_moden:
	;; more than RD_DJ_MAX records: the loop of a list where two records
	;; share a column, without the test (it costs about 100 T per pair of
	;; records).  DE = list + 4 * records + 2, after the end marker:
	;; records > RD_DJ_MAX iff DE >= list + 4 * RD_DJ_MAX + 3 (16 bits).
	ld a,e
	sub +( _jsp_zx_row_list + 4 * RD_DJ_MAX + 3 ) & 0xFF
	ld a,d
	sbc a,+( _jsp_zx_row_list + 4 * RD_DJ_MAX + 3 ) / 256
	jr nc,rd_list_shared
	;; two to RD_DJ_MAX records: does a record share a column with one before it?
	;; Records i and j share one iff (a_j - a_i) & 0xFF < ncols_i or
	;; (a_i - a_j) & 0xFF < ncols_j, a = the first byte (cmin | L0 base, the
	;; same base in both).  In the alternate set: HL' -> record i,
	;; DE' -> record j (j < i), B' = a_i, C' = ncols_i.
	;;
	;;     for ( i = 1; list[ i ].ncols != 0xFF; i++ )
	;;         for ( j = 0; j < i; j++ )
	;;             if ( (uint8_t)( list[ j ].a - list[ i ].a ) < list[ i ].ncols ||
	;;                  (uint8_t)( list[ i ].a - list[ j ].a ) < list[ j ].ncols )
	;;                 goto shared;
	;;     loop = rd_sprd_bits;            // no shared column
	exx
	ld hl,_jsp_zx_row_list + 4	; record 1
rd_dj_i:
	ld b,(hl)			; B' = a_i
	inc hl
	ld a,(hl)			; ncols_i
	dec hl
	inc a				; 0xFF: the end marker
	jr z,rd_dj_none
	dec a
	ld c,a				; C' = ncols_i
	ld de,_jsp_zx_row_list		; record 0
rd_dj_j:
	ld a,(de)
	sub b				; a_j - a_i
	cp c
	jr c,rd_dj_shared
	ld a,b
	ex de,hl
	sub (hl)			; a_i - a_j
	inc hl
	cp (hl)				; ncols_j
	inc hl
	inc hl
	inc hl				; record j + 1 (INC HL keeps the flags)
	ex de,hl
	jr c,rd_dj_shared
	ld a,e				; j + 1 == i?
	cp l
	jr nz,rd_dj_j
	ld a,d
	cp h
	jr nz,rd_dj_j
	inc hl				; next i
	inc hl
	inc hl
	inc hl
	jr rd_dj_i
rd_dj_none:
	exx
	ld de,rd_splitd
	ld (rd_byte_mode+1),de
	ld de,rd_sprd_bits
	ld (rd_bg_tail+1),de
	jp rd_row_bytes
rd_dj_shared:
	exx
rd_list_shared:
	ld de,rd_splitn
	ld (rd_byte_mode+1),de
	ld de,rd_sprn_bits
	ld (rd_bg_tail+1),de
	jp rd_row_bytes
rd_list_bg:
	ld de,rd_bg_bits
	ld (rd_byte_mode+1),de
	ld (rd_bg_tail+1),de

rd_row_bytes:
	;; the row's 4 DTT bytes; a clean one costs 25 T
	dec l
	dec l
	dec l				; HL -> the row's first DTT byte
	ld a,(hl)
	or a
	call nz,rd_byte			; columns 0-7
	inc l
	ld a,(hl)
	or a
	call nz,rd_byte			; columns 8-15
	inc l
	ld a,(hl)
	or a
	call nz,rd_byte			; columns 16-23
	inc l
	ld a,(hl)
	or a
	call nz,rd_byte			; columns 24-31
	jp rd_walk_next

;; ---- dirty row right below a listed one, with the same records ----
;; No frame entry starts or ends between the two rows: the list of the row
;; above holds the records of this one, in the same order.  Each record
;; moves one row down: its first byte gets the next L0 base (+ 0x20, which
;; wraps to 0 at a multiple of 8 rows), and its frame entry's rowgraph one
;; row of graphic (+ 16 MASK2, + 8 LOAD1).  The end marker's first byte is
;; stepped too.  The mode of the dirty bytes (rd_byte_mode, rd_bg_tail) is
;; the one of the row above, already set.
;;
;;     for ( rec = jsp_zx_row_list; ; rec += 4 ) {
;;         rec[ 0 ] += 0x20;
;;         if ( rec[ 1 ] == 0xFF ) break;
;;         e = (struct jsp_zx_frame *)( rec[ 2 ] << 8 | rec[ 3 ] - 6 );
;;         e->rowgraph += ( e->kind & 0x80 ) ? 16 : 8;
;;     }
;;     if ( --left ) next = L + 4; else next = 0;
	public rd_list_reuse
rd_list_reuse:
	exx
	ld hl,_jsp_zx_row_list
rd_reuse_rec:
	ld a,(hl)
	add a,0x20			; the L0 base of this row
	ld (hl),a
	inc hl
	ld a,(hl)
	inc a				; 0xFF columns: the end marker
	jr z,rd_reuse_end
	inc hl
	ld d,(hl)
	inc hl
	ld e,(hl)			; DE -> the cell part of the frame entry
	inc hl
	inc de
	inc de
	ld a,(de)			; kind
	inc de				; DE -> rowgraph
	add a,a				; carry = MASK2
	ld a,8
	jr nc,rd_reuse_cs
	ld a,16
rd_reuse_cs:
	ex de,hl
	add a,(hl)
	ld (hl),a
	jr nc,rd_reuse_nc
	inc hl
	inc (hl)
rd_reuse_nc:
	ex de,hl
	jp rd_reuse_rec
rd_reuse_end:
	exx
	ld a,l
	add a,4				; L of the row below
	ld (rd_smc_next+1),a
	jp rd_row_bytes

;; ---- the change map: built by the first row of a redraw that could reuse
;; the list of the row above ----
;; rd_chg[ r ] == gen iff a frame entry starts at row r or ends at row r - 1:
;; the records of rows r - 1 and r differ.  Every map has a new gen, so the
;; map is never cleared: a byte left by an older map differs from gen (no
;; change, which is right: every row that changes is written with gen) or,
;; 256 maps later, equals it (a change: the list is built, which is always
;; right).  Index rmin + nrows is 24 at most.
;;
;;     gen++;
;;     for ( e = jsp_zx_frames; e < jsp_zx_frames + jsp_frame_count; e++ )
;;         rd_chg[ e->rmin ] = rd_chg[ e->rmin + e->nrows ] = gen;
;;     look = rd_map_look;
;;
;; and for every dirty row r right below a listed or reused one:
;;
;;     if ( rd_chg[ r ] == gen ) build the list; else reuse it;
	public rd_map_build
rd_map_build:
	exx
	ld hl,rd_smc_gen+1
	inc (hl)
	ld c,(hl)			; C' = gen
	ld a,(_jsp_frame_count)
	ld b,a				; B' = entries (1 at least)
	ld hl,_jsp_zx_frames
rd_map_entry:
	ld a,(hl)			; rmin
	add a,rd_chg & 0xFF
	ld e,a
	adc a,rd_chg / 256
	sub e
	ld d,a				; DE = &rd_chg[ rmin ]
	ld a,c
	ld (de),a
	inc hl
	ld a,(hl)			; nrows
	add a,e
	ld e,a
	jr nc,rd_map_nc
	inc d				; DE = &rd_chg[ rmin + nrows ]
rd_map_nc:
	ld a,c
	ld (de),a
	ld a,l				; next entry (16 bits: a C array)
	add a,ZXF_SIZE - 1
	ld l,a
	jr nc,rd_map_step
	inc h
rd_map_step:
	djnz rd_map_entry
	exx
	ld de,rd_map_look
	ld (rd_smc_map+1),de
rd_map_look:
	ld a,l
	rrca
	rrca
	and 0x3F			; L >> 2 = row + RD_DTT_LO / 4
	add a,+( rd_chg - ( RD_DTT_LO >> 2 ) ) & 0xFF
	ld e,a
	adc a,+( rd_chg - ( RD_DTT_LO >> 2 ) ) / 256
	sub e
	ld d,a				; DE = &rd_chg[ row ]
	ld a,(de)
rd_smc_gen:
	cp 0				; patched: the gen of the map
	jp nz,rd_list_reuse		; the records of the row above: reuse its list
	jp rd_list_build

;; ---- one dirty DTT byte, and the background loop over its cells ----
;; In: A = the dirty bits (not 0), HL -> the DTT byte.  Preserves HL.
;;
;; A bit loop keeps its state in two registers:
;;   B = L0 of the cell being looked at.  For the byte's first cell that is
;;       the low byte of the DTT byte's address times 8: RD_DTT_LO is a
;;       multiple of 32, so (L << 3) & 0xFF = ((row & 7) << 5) | (8 * k)
;;   C = dirty bits not yet looked at (SRL per cell, bit 0 = cell B)
;; It leaves as soon as C is 0: the cells above the last dirty one cost
;; nothing.  It must never be entered with C == 0 (it would not end).
;;
;; Self-modifying code (section smc_user), each patch is one store:
;;   - rd_byte_mode: where a dirty byte goes (patched once per redraw in a
;;     frame without entries, else per dirty row)
;;   - the four row-dependent address high bytes of the background cell
;;     (patched by rd_walk_dirty)
;;   - rd_bg_tail: the loop a finished background cell goes back to
;;     (as rd_byte_mode, and by rd_split_fg around its foreground cells)
	section smc_user
	public rd_byte
rd_byte:
	ld (hl),0			; consumed: the DTT is cleared as it is walked
	push hl				; DTT pointer: the cell code uses HL
	ld c,a
	ld a,l
	add a,a
	add a,a
	add a,a
	ld b,a				; B = L0 of the byte's first cell
rd_byte_mode:
	jp rd_bg_bits			; patched: rd_bg_bits, rd_split1 or rd_splitn

	public rd_bg_next
rd_bg_next:
	inc b
rd_bg_bits:
	srl c				; CY = dirty?
	jp nc,rd_bg_next		; 22 T per clean cell

;; background cell: BTT tile + BAT attribute, straight to the screen
;;
;;     tile = jsp_btt[ cell ];                       // BTT entry: BTT_HI, 2 * L0
;;     for ( n = 0; n < 8; n++ )
;;         screen[ ( SCR_HI + n ) << 8 | L0 ] = tile[ n ];
;;     attr_ram[ ATTR_HI << 8 | L0 ] = jsp_bat[ cell ];   // BAT_HI, L0 + RD_BAT_LO
;;
;; 273 T; uses A, DE and HL only, B = L0 on entry and stays.
rd_bg_cell:
	ld a,b
	add a,a
	ld l,a				; BTT entries are 2 bytes: low byte 2 * L0 (even)
rd_smc_btt_hi:
	ld h,0				; BTT_HI
	ld e,(hl)
	inc l				; no carry: the BTT is 256-aligned
	ld d,(hl)			; DE = jsp_btt[cell] (tile gfx ptr)
	ld l,b
rd_smc_scr_hi:
	ld h,0				; SCR_HI: HL = pixel address of line 0
	REPT 7
	ld a,(de)
	ld (hl),a
	inc de				; a tile may straddle a page
	inc h				; next pixel line
	ENDR
	ld a,(de)
	ld (hl),a
rd_smc_attr_hi:
	ld h,0				; ATTR_HI: HL = attribute address
	ld a,b
	add a,RD_BAT_LO
	ld e,a
rd_smc_bat_hi:
	ld d,0				; BAT_HI: DE = &jsp_bat[cell]
	ld a,(de)
	ld (hl),a			; store attribute

	inc b				; next cell
	ld a,c
	or a
rd_bg_tail:
	jp nz,rd_bg_bits		; dirty cells left; patched: rd_bg_bits,
					; rd_spr1_bits or rd_sprn_bits
	pop hl				; HL -> the DTT byte
	ret

	section code_compiler

;; ---- one dirty DTT byte of a row with sprites ----
;; In: B = L0 of the byte's first cell, C = the dirty bits (not 0),
;; HL -> the DTT byte, which is also on the stack.
;;
;; The byte is split once with the FTT byte of the same 8 cells, which lies
;; a fixed distance below in the same page (asserted in lib/jsp_data.c): the
;; dirty foreground cells (dirty & ftt) are background cells whatever the
;; sprites do and go through the background loop; the other dirty cells
;; (dirty & ~ftt) go through the row's sprite loop.  Each half is tested
;; for 0 before its loop, and B restarts from the first cell for the second
;; one.  Two entries, one per sprite loop: rd_split1 for a row with one
;; record in its list, rd_splitn for a row with more.
	public rd_split1
rd_split1:
	ld a,l
	sub _jsp_dtt - _jsp_ftt
	ld l,a				; HL -> the FTT byte
	ld a,(hl)
	and c				; A = the dirty foreground cells
	jp z,rd_spr1_bits		; none: the whole byte through the sprite loop
	ld hl,rd_spr1_bits
	jp rd_split_fg
	public rd_splitn
rd_splitn:
	ld a,l
	sub _jsp_dtt - _jsp_ftt
	ld l,a				; HL -> the FTT byte
	ld a,(hl)
	and c				; A = the dirty foreground cells
	jp z,rd_sprn_bits		; none: the whole byte through the sprite loop
	ld hl,rd_sprn_bits
	jp rd_split_fg
rd_splitd:
	ld a,l
	sub _jsp_dtt - _jsp_ftt
	ld l,a				; HL -> the FTT byte
	ld a,(hl)
	and c				; A = the dirty foreground cells
	jp z,rd_sprd_bits		; none: the whole byte through the sprite loop
	ld hl,rd_sprd_bits

;; In: A = the dirty foreground cells (not 0), C = the dirty cells,
;; HL = the row's sprite loop
rd_split_fg:
	push hl
	ld e,a
	xor c
	ld c,a				; C = the dirty cells that are not foreground
	ld hl,rd_bg_bits
	ld (rd_bg_tail+1),hl		; a background cell goes back to the background loop
	call rd_split_fgloop
	;; the foreground cells are done.  The loop left through its POP HL /
	;; RET, and that POP took the BC saved by rd_split_fgloop
	ld b,h				; B = L0 of the byte's first cell
	ld c,l				; C = the dirty cells that are not foreground
	pop hl				; the row's sprite loop
	ld (rd_bg_tail+1),hl		; a background cell goes back to it
	ld a,c
	or a
	jr z,rd_split_end
	jp (hl)
rd_split_end:
	pop hl				; HL -> the DTT byte
	ret

rd_split_fgloop:
	push bc				; where the second loop starts; popped by the loop's exit
	ld c,e				; C = the dirty foreground cells (not 0)
	jp rd_bg_bits


;; ---- sprite loop of a row whose records share no column ----
;; As rd_sprn_bits (lib/zx/jsp_covered.asm) up to the first record that holds
;; the cell's column: no other record holds it, so the cell is that sprite's
;; alone (the cell with one sprite, lib/zx/jsp_draw_direct.asm) or, for the
;; end marker, a background cell.
;;
;;     rec = jsp_zx_row_list;
;;     while ( (uint8_t)( L0 - rec[ 0 ] ) >= rec[ 1 ] ) rec += 4;
;;     if ( rec[ 2 ] == 0 ) background_cell( row, col );         // end marker
;;     else single_sprite_cell( row, col, rec[ 2 ] << 8 | rec[ 3 ], L0 - rec[ 0 ] );
rd_sprd_next:
	inc b
	public rd_sprd_bits
rd_sprd_bits:
	srl c				; CY = dirty?
	jp nc,rd_sprd_next
	ld hl,_jsp_zx_row_list
	ld a,b
	sub (hl)			; L0 - (cmin | L0 base) = col - cmin
	inc hl
	cp (hl)				; below ncols?
	jp c,rd_sprd_rec
rd_sprd_find:
	inc hl				; 16-bit steps: the list is a C array
	inc hl
	inc hl
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jp nc,rd_sprd_find
rd_sprd_rec:
	inc hl
	ld d,(hl)			; high byte of the record's pointer
	inc d
	dec d
	jp z,rd_bg_cell			; end marker: no sprite covers the cell
	inc hl
	ld e,(hl)			; DE -> the cell part of the sprite's frame entry
	ld ixl,a			; col - cmin
	jp dc_single_ixl

	section bss_compiler
rd_saved_ix:	ds 2			; the caller's IX
rd_chg:		ds 25			; the change map (rd_map_build)
