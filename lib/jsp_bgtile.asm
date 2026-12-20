;; jsp_bgtile — background tile placement: one cell, and a rectangle (asm, both platforms)
;;
;; jsp_draw_background_tile(), jsp_tile_put() and jsp_clear_rect(), formerly C
;; in lib/jsp_tile.c and lib/jsp_tiles.c, where each cell took three calls (the
;; BTT store, then jsp_ftt_mark_bg and jsp_dtt_mark_dirty, each computing the
;; cell's FTT/DTT byte again) and jsp_clear_rect() did that for every cell of
;; its rect (jorgegv/jsp#33).  Here:
;;   - one cell: its BTT entry, FTT bit and DTT bit in one pass, from one cell
;;     index, one FTT/DTT byte offset (the two tables have the same layout)
;;     and one bit mask;
;;   - a rectangle: a row at a time, BTT (and BAT) entries by runs, FTT bits by
;;     byte masks, DTT bits by jsp_dtt_mark_rect().
;; Nothing is drawn: jsp_redraw() paints the cells.
;;
;; The cell index and the FTT/DTT byte offset come from the platform layer
;; (lib/<platform>/jsp_rowcolindex.asm): row*32 + col and row*4 + col/8 on the
;; ZX, row*COLS + col and row*ROWBYTES + col/8 on the CPC.  The bit of a cell
;; in its FTT/DTT byte is col & 7 on every platform.
;;
;; The three functions keep the standard sdcc calling convention of their
;; jsp.h declarations (programs call them from asm too: RAGE1's
;; gfx_jsp_print_string calls jsp_tile_put): the caller pushes the arguments
;; right to left, one byte for each uint8_t, and removes them.
;;
;; No IX, IY or alternate registers.

	section code_compiler

	extern _jsp_btt
	extern _jsp_dtt
	extern _jsp_ftt
	extern _jsp_tile_table
	extern _jsp_dtt_mark_rect
	extern jsp_rowcolindex
	extern jsp_rowcolindex_dtt
  IFDEF JSP_TARGET_CPC
	INCLUDE "cpc/jsp_cpc_geom.inc"	; JSP_GEOM_COLS / JSP_GEOM_DTT_ROWBYTES
	defc CR_ROWS     = 25
	defc CR_COLS     = JSP_GEOM_COLS
	defc CR_ROWBYTES = JSP_GEOM_DTT_ROWBYTES
  ELSE
	extern _jsp_bat
	defc CR_ROWS     = 24
	defc CR_COLS     = 32
	defc CR_ROWBYTES = 4
  ENDIF

	public _jsp_draw_background_tile
	public _jsp_tile_put
	public _jsp_clear_rect

;; ====================================================================
;; jsp_draw_background_tile
;; ====================================================================
;;
;; void jsp_draw_background_tile( uint8_t row, uint8_t col, uint8_t *pix ) {
;;     jsp_btt[ JSP_CELL_INDEX( row, col ) ] = pix;
;;     jsp_ftt_mark_bg( row, col );
;;     jsp_dtt_mark_dirty( row, col );
;; }
;;
;; Stack top->down: ret, row, col, pix (2).

_jsp_draw_background_tile:
	ld hl,2
	add hl,sp
	ld d,(hl)			; D = row
	inc hl
	ld e,(hl)			; E = col
	inc hl
	ld c,(hl)
	inc hl
	ld b,(hl)			; BC = pix
	;; falls into bg_cell

;; bg_cell — BTT entry of cell (D, E) = BC, then bg_mark
;; In: D = row, E = col, BC = tile graphic.  Trashes AF, BC, DE, HL.
bg_cell:
	push de
	call jsp_rowcolindex		; HL = cell index (keeps BC)
	add hl,hl
	ld de,_jsp_btt
	add hl,de			; HL = &jsp_btt[ cell ]
	ld (hl),c
	inc hl
	ld (hl),b
	pop de

;; bg_mark — cell (D, E): FTT bit cleared (background), DTT bit set (dirty)
;; In: D = row, E = col.  Trashes AF, BC, DE, HL.
bg_mark:
	ld a,e
	and 7
	ld b,a				; B = col & 7: the cell's bit (jsp_rowcolindex_dtt keeps B)
	call jsp_rowcolindex_dtt	; HL = FTT/DTT byte offset
	ex de,hl			; DE = byte offset
	ld hl,ff_shl_tbl
	ld c,b
	ld b,0
	add hl,bc
	ld a,(hl)
	inc hl
	xor (hl)			; A = mask = ( 0xFF << bit ) ^ ( 0xFF << ( bit + 1 ) )
	ld c,a				; C = mask
	ld hl,_jsp_dtt
	add hl,de
	or (hl)
	ld (hl),a			; jsp_dtt[ byte ] |= mask
	ld hl,_jsp_ftt
	add hl,de
	ld a,c
	cpl
	and (hl)
	ld (hl),a			; jsp_ftt[ byte ] &= ~mask
	ret

;; ====================================================================
;; jsp_tile_put
;; ====================================================================
;;
;; void jsp_tile_put( uint8_t row, uint8_t col, uint8_t attr, uint16_t tile ) {
;;     uint8_t  *pix;
;; #ifdef JSP_TARGET_ZX
;;     uint16_t  idx = JSP_CELL_INDEX( row, col );
;; #endif
;;
;;     if ( tile < 256 )
;;         pix = jsp_tile_table[(uint8_t)tile];
;;     else
;;         pix = (uint8_t *)tile;
;;
;; #ifdef JSP_TARGET_ZX
;;     jsp_bat[idx] = attr;
;; #else
;;     (void) attr;                        // no attributes on the CPC
;; #endif
;;     jsp_draw_background_tile( row, col, pix );  // updates BTT, marks dirty
;; }
;;
;; Stack top->down: ret, row, col, attr, tile (2).

_jsp_tile_put:
	ld hl,2
	add hl,sp
	ld d,(hl)			; D = row
	inc hl
	ld e,(hl)			; E = col
	inc hl
	ld a,(hl)			; A = attr
	inc hl
	ld c,(hl)
	inc hl
	ld b,(hl)			; BC = tile
	inc b
	dec b
	jr nz,tp_pix			; tile >= 256: a graphic pointer
	ld hl,_jsp_tile_table
	add hl,bc
	add hl,bc			; HL = &jsp_tile_table[ tile ]
	ld c,(hl)
	inc hl
	ld b,(hl)			; BC = jsp_tile_table[ tile ]
tp_pix:
  IFDEF JSP_TARGET_CPC
	jr bg_cell			; no attributes on the CPC
  ELSE
	push de
	push af
	call jsp_rowcolindex		; HL = cell index (keeps BC)
	pop af
	ld de,_jsp_bat
	ex de,hl
	add hl,de
	ld (hl),a			; jsp_bat[ cell ] = attr
	ex de,hl			; HL = cell index
	add hl,hl
	ld de,_jsp_btt
	add hl,de			; HL = &jsp_btt[ cell ]
	ld (hl),c
	inc hl
	ld (hl),b
	pop de
	jr bg_mark
  ENDIF

;; ====================================================================
;; jsp_clear_rect
;; ====================================================================
;;
;; void jsp_clear_rect( struct jsp_rect *rect, uint8_t attr,
;;                      uint8_t ch, uint8_t flags ) {
;;     uint8_t r0 = rect->row, c0 = rect->col;
;;     uint8_t r, n, k, first, last, m0, m1;
;;     uint8_t **pb;
;;     uint8_t *p;
;;
;;     if ( !( flags & ( JSP_RFLAG_TILE | JSP_RFLAG_COLOUR ) ) )
;;         return;
;;     if ( r0 >= JSP_GRID_ROWS || c0 >= JSP_GRID_COLS )
;;         return;
;;     cr_h = rect->height;                // the rect is cut to the cell grid
;;     if ( cr_h > JSP_GRID_ROWS - r0 )
;;         cr_h = JSP_GRID_ROWS - r0;
;;     cr_w = rect->width;
;;     if ( cr_w > JSP_GRID_COLS - c0 )
;;         cr_w = JSP_GRID_COLS - c0;
;;     if ( !cr_h || !cr_w )
;;         return;
;;
;; #ifdef JSP_TARGET_ZX
;;     if ( flags & JSP_RFLAG_COLOUR ) {
;;         p = &jsp_bat[ JSP_CELL_INDEX( r0, c0 ) ];
;;         for ( r = cr_h; r; r-- ) {
;;             for ( n = cr_w; n; n-- )
;;                 *p++ = attr;
;;             p += JSP_GRID_COLS - cr_w;
;;         }
;;     }
;; #endif
;;
;;     if ( flags & JSP_RFLAG_TILE ) {
;;         // BTT: the tile pointer in every cell
;;         uint8_t *tile_ptr = jsp_tile_table[ch];
;;         pb = &jsp_btt[ JSP_CELL_INDEX( r0, c0 ) ];
;;         for ( r = cr_h; r; r-- ) {
;;             for ( n = cr_w; n; n-- )
;;                 *pb++ = tile_ptr;
;;             pb += JSP_GRID_COLS - cr_w;
;;         }
;;         // FTT: clear the bits of columns c0 .. c0 + w - 1 in every row.  Bit
;;         // b of row byte k is column 8k + b: the first byte's mask is m0, the
;;         // last one's m1, any byte between them is cleared whole.
;;         first = c0 & 7;
;;         last  = first + cr_w - 1;       // last bit, counted from bit 0 of the first byte
;;         n     = last >> 3;              // bytes after the first one
;;         m0    = (uint8_t)( 0xFF << first );
;;         m1    = (uint8_t)~( 0xFF << ( ( last & 7 ) + 1 ) );
;;         if ( !n )
;;             m0 &= m1;
;;         m0 = ~m0;
;;         m1 = ~m1;
;;         p = &jsp_ftt[ (uint16_t)r0 * JSP_DTT_ROWBYTES + ( c0 >> 3 ) ];
;;         for ( r = cr_h; r; r-- ) {
;;             p[ 0 ] &= m0;
;;             if ( n ) {
;;                 for ( k = 1; k < n; k++ )
;;                     p[ k ] = 0;
;;                 p[ n ] &= m1;
;;             }
;;             p += JSP_DTT_ROWBYTES;
;;         }
;;     }
;;
;;     // DTT: every cell dirty (a colour-only clear too: the attribute needs a redraw)
;;     jsp_dtt_mark_rect( r0, c0, r0 + cr_h - 1, c0 + cr_w - 1 );
;; }
;;
;; Stack top->down: ret, rect (2), attr, ch, flags.  The rect's fields:
;; +0 row, +1 col, +2 width, +3 height.

_jsp_clear_rect:
	ld hl,2
	add hl,sp
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rect
	inc hl
  IFNDEF JSP_TARGET_CPC
	ld a,(hl)
	ld (cr_attr),a
  ENDIF
	inc hl
	ld c,(hl)			; C = ch
	inc hl
	ld a,(hl)
	and 3				; JSP_RFLAG_TILE | JSP_RFLAG_COLOUR
	ret z
	ld (cr_flags),a
	ld b,0
	ld hl,_jsp_tile_table
	add hl,bc
	add hl,bc
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	ld (cr_tile),hl			; jsp_tile_table[ ch ]

	ex de,hl			; HL = rect
	ld a,(hl)			; r0
	cp CR_ROWS
	ret nc
	ld d,a				; D = r0
	inc hl
	ld a,(hl)			; c0
	cp CR_COLS
	ret nc
	ld e,a				; E = c0
	ld (cr_rc),de
	inc hl
	ld a,CR_COLS
	sub e				; COLS - c0
	cp (hl)
	jr c,cr_wcut			; COLS - c0 < width: cut
	ld a,(hl)			; width
cr_wcut:
	or a
	ret z
	ld (cr_w),a
	inc hl
	ld a,CR_ROWS
	sub d				; ROWS - r0
	cp (hl)
	jr c,cr_hcut			; ROWS - r0 < height: cut
	ld a,(hl)			; height
cr_hcut:
	or a
	ret z
	ld (cr_h),a

  IFNDEF JSP_TARGET_CPC
	;; ---- BAT: attr in every cell (JSP_RFLAG_COLOUR)
	ld a,(cr_flags)
	and 2				; JSP_RFLAG_COLOUR
	jr z,cr_nobat
	call jsp_rowcolindex		; HL = r0 * 32 + c0
	ld de,_jsp_bat
	add hl,de
	call cr_stride			; BC = 32 - w
	ld a,(cr_attr)
	ld d,a				; D = attr
	ld a,(cr_h)
cr_batrow:
	push af
	ld a,(cr_w)
cr_batcell:
	ld (hl),d
	inc hl
	dec a
	jr nz,cr_batcell
	add hl,bc			; next row
	pop af
	dec a
	jr nz,cr_batrow
cr_nobat:
  ENDIF

	ld a,(cr_flags)
	rrca				; JSP_RFLAG_TILE
	jp nc,cr_dtt

	;; ---- BTT: the tile pointer in every cell (JSP_RFLAG_TILE)
	ld de,(cr_rc)
	call jsp_rowcolindex		; HL = r0 * COLS + c0
	add hl,hl
	ld de,_jsp_btt
	add hl,de
	call cr_stride
	sla c				; BC = 2 * ( COLS - w ) (158 at most)
	ld de,(cr_tile)
	ld a,(cr_h)
cr_bttrow:
	push af
	ld a,(cr_w)
cr_bttcell:
	ld (hl),e
	inc hl
	ld (hl),d
	inc hl
	dec a
	jr nz,cr_bttcell
	add hl,bc			; next row
	pop af
	dec a
	jr nz,cr_bttrow

	;; ---- FTT: clear the rect's bits (JSP_RFLAG_TILE), by byte masks
	ld de,(cr_rc)
	call jsp_rowcolindex_dtt	; HL = FTT/DTT byte offset of (r0, c0)
	ld de,_jsp_ftt
	add hl,de
	push hl				; first FTT byte of the first row
	ld a,(cr_rc)			; c0
	and 7
	ld e,a				; E = first
	ld d,0
	ld hl,ff_shl_tbl
	add hl,de
	ld b,(hl)			; B = m0 = 0xFF << first
	ld a,(cr_w)
	dec a
	add a,e				; A = last = first + w - 1 (86 at most)
	ld c,a				; C = last
	and 7
	inc a
	ld e,a
	ld hl,ff_shl_tbl
	add hl,de
	ld a,(hl)			; 0xFF << ( ( last & 7 ) + 1 )
	ld d,a				; D = ~m1
	cpl
	ld e,a				; E = m1
	ld a,c
	rrca
	rrca
	rrca
	and 0x1F
	ld c,a				; C = n = last >> 3: bytes after the first one
	jr nz,cr_fm0
	ld a,b
	and e
	ld b,a				; n == 0: m0 &= m1
cr_fm0:
	ld a,b
	cpl
	ld b,a				; B = ~m0
	pop hl
	ld a,(cr_h)
cr_frow:
	push af
	push hl
	ld a,(hl)
	and b
	ld (hl),a			; p[ 0 ] &= ~m0
	ld a,c
	or a
	jr z,cr_fnext			; n == 0
	dec a
	jr z,cr_flast			; n == 1: no whole byte
cr_fmid:
	inc hl
	ld (hl),0			; p[ 1 .. n-1 ] = 0
	dec a
	jr nz,cr_fmid
cr_flast:
	inc hl
	ld a,(hl)
	and d
	ld (hl),a			; p[ n ] &= ~m1
cr_fnext:
	pop hl
	ld a,l
	add a,CR_ROWBYTES
	ld l,a
	adc a,h
	sub l
	ld h,a				; next row
	pop af
	dec a
	jr nz,cr_frow

	;; ---- DTT: every cell dirty (a colour-only clear too)
cr_dtt:
	ld de,(cr_rc)			; D = r0, E = c0
	ld l,d
	push hl				; r0
	push de				; c0
	ld a,(cr_h)
	dec a
	add a,d
	ld l,a
	push hl				; r1 = r0 + h - 1
	ld a,(cr_w)
	dec a
	add a,e
	ld l,a
	push hl				; c1 = c0 + w - 1
	call _jsp_dtt_mark_rect		; __smallc __z88dk_callee: removes its arguments
	ret

;; cr_stride — BC = COLS - w: the step from the end of a row's run to the
;; start of the next row's.  Trashes A.
cr_stride:
	ld a,(cr_w)
	cpl
	add a,CR_COLS + 1		; COLS - w
	ld c,a
	ld b,0
	ret

;; 0xFF << i, i = 0..8
ff_shl_tbl:
	defb 0xFF,0xFE,0xFC,0xF8,0xF0,0xE0,0xC0,0x80,0x00

	section bss_compiler

cr_rc:		defs 2			; c0 (low byte), r0 (high byte)
cr_w:		defs 1			; width, cut to the grid
cr_h:		defs 1			; height, cut to the grid
cr_flags:	defs 1
cr_tile:	defs 2			; jsp_tile_table[ ch ]
  IFNDEF JSP_TARGET_CPC
cr_attr:	defs 1
  ENDIF
