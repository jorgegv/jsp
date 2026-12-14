;; CPC jsp_redraw — DTT-walk recompositing for the CPC screen.
;;
;; jsp_redraw_begin() first precomputes jsp_frame_sprites[] for the frame.
;; The dirty table (DTT, JSP_GEOM_DTT_ROWBYTES bytes per cell row, 25 rows)
;; is then walked a row at a time, and every dirty cell is drawn:
;;
;;   - foreground, or no active sprite (frame_count == 0): the BTT tile
;;     straight to the screen.  A cell's line-0 address is
;;     0xC000 + (cell << CELLSHIFT) (= 0xC000 + row * 80 + col * COLBYTES),
;;     its 8 lines step +0x800.  No attribute on the CPC.
;;   - otherwise: jsp_redraw_covered_cell (lib/cpc/jsp_covered*.asm), with
;;     the cell in cc_cell and HL, its row and column in cc_row / cc_col.
;;
;; The walk state lives in registers; the walk knows its row, so the cell
;; index, the column, the BTT entry and the screen address come from
;; per-row constants, and the background cell is drawn inline.  Each dirty DTT byte
;; is cleared when it is read.
;;
;; IX is saved at entry and restored at exit (the covered-cell code uses
;; it); IY is not preserved.  The DTT must lie inside one 256-byte page and
;; the FTT must have the DTT's low byte (asserted in lib/jsp_data.c).
;;
;; C reference of what the routine computes:
;;
;;   void jsp_redraw( void ) {
;;       jsp_redraw_begin();                 // jsp_frame_sprites[], jsp_frame_count
;;       for ( row = 0; row < 25; row++ ) {
;;           uint8_t *d = &jsp_dtt[ ROWBYTES * row ];
;;           if ( !( d[ 0 ] | d[ 1 ] | ... | d[ ROWBYTES - 1 ] ) )
;;               continue;                   // clean row
;;           for ( k = 0; k < ROWBYTES; k++ ) {
;;               dirty = d[ k ];
;;               if ( !dirty )
;;                   continue;
;;               d[ k ] = 0;                 // consumed: the DTT ends all 0
;;               // the FTT is not read in a frame without sprites
;;               fg = jsp_frame_count ? jsp_ftt[ ROWBYTES * row + k ] : 0xFF;
;;               // each loop ends at its last dirty bit
;;               for ( b = 0, bits = dirty & fg; bits; b++, bits >>= 1 )
;;                   if ( bits & 1 )             // the foreground cells first
;;                       background_cell( row, 8 * k + b );
;;               for ( b = 0, bits = dirty & ~fg; bits; b++, bits >>= 1 )
;;                   if ( bits & 1 ) {           // then the other ones
;;                       cc_row = row; cc_col = 8 * k + b;
;;                       cc_cell = row * COLS + cc_col;
;;                       jsp_redraw_covered_cell( cc_cell );
;;                   }
;;           }
;;       }
;;   }
;;
;;   void background_cell( row, col ) {      // rd_bg_cell
;;       cell = row * COLS + col;
;;       copy jsp_btt[ cell ] to 0xC000 + row * 80 + col * COLBYTES (+ 0x800 per line)
;;   }

	IFDEF JSP_TARGET_CPC

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_* grid geometry

	extern _jsp_redraw_begin
	extern _jsp_frame_count
	extern _jsp_dtt
	extern _jsp_ftt
	extern _jsp_btt
	extern _jsp_redraw_covered_cell
	extern cc_cell
	extern cc_row			; row/col passed to the covered-cell compositor
	extern cc_col

	public _jsp_redraw

;; COLS = 5 << RD_COLS_SHIFT (80 / 40 / 20): row * COLS = (5 * row) << RD_COLS_SHIFT
	defc RD_COLS_SHIFT = 4 - JSP_GEOM_CELLSHIFT

;; The whole routine is in section smc_user: it holds the self-modified
;; operands (each patch is one store), and the relative jumps stay in one
;; section.
	section smc_user

; void jsp_redraw( void );
_jsp_redraw:
	ld (rd_saved_ix),ix		; jsp_redraw_covered_cell uses IX
	call _jsp_redraw_begin		; fill frame data, set _jsp_frame_count


	ld hl,_jsp_dtt
	ld b,25				; B = rows left

;; ---- per-row loop: 25 rows of JSP_GEOM_DTT_ROWBYTES DTT bytes ----
;; HL -> the row's first DTT byte, B = rows left (25 - row).  A row with no
;; dirty cell costs one OR of its bytes.  The DTT lies in one page (asserted
;; in lib/jsp_data.c): HL is stepped with INC L.
rd_walk:
	ld a,(hl)
	REPT JSP_GEOM_DTT_ROWBYTES-1
	inc l
	or (hl)
	ENDR
	jr nz,rd_walk_dirty		; some cell of this row is dirty
rd_walk_next:
	inc l				; HL -> the next row's first DTT byte
rd_walk_row:
	djnz rd_walk

	;; the DTT is all 0 again: every dirty byte was cleared when it was read
	ld ix,(rd_saved_ix)
	ret

;; ---- dirty row: HL -> its last DTT byte, B = rows left ----
;; The row's constants (the rows left, its first cell index) are patched
;; into the operands of the code that uses them.
rd_walk_dirty:
	ld a,b
	ld (rd_smc_rows+1),a		; rows left, to resume the walk
	ld a,l
	sub JSP_GEOM_DTT_ROWBYTES-1
	ld l,a
	push hl				; HL -> it
	ld a,25
	sub b				; A = row
	ld (cc_row),a
	ld c,a
	add a,a
	add a,a
	add a,c				; A = 5 * row (120 at most)
	ld l,a
	ld h,0
	REPT RD_COLS_SHIFT
	add hl,hl
	ENDR				; HL = row * COLS = the row's first cell
	ld (rd_smc_cell+1),hl
	pop hl				; HL -> the row's first DTT byte

	ld b,JSP_GEOM_DTT_ROWBYTES	; B = the row's DTT bytes left
rd_scan:
	ld a,(hl)
	or a
	call nz,rd_byte			; 8 cells (preserves B and HL)
	inc l
	djnz rd_scan			; HL -> the next row's first DTT byte
rd_smc_rows:
	ld b,0				; patched: rows left
	jr rd_walk_row

;; ---- one dirty DTT byte ----
;; In: A = the dirty bits (not 0), HL -> the DTT byte, B = the row's DTT
;; bytes left.  Preserves HL and B.
;;
;; A bit loop keeps its state in two registers:
;;   B = column of the cell being looked at: 8 * k for the byte's first cell,
;;       k = ROWBYTES - (the row's DTT bytes left) = the byte's place in its row
;;   C = dirty bits not yet looked at (SRL per cell, bit 0 = cell B)
;; It leaves as soon as C is 0: the cells above the last dirty one cost
;; nothing.  It must never be entered with C == 0 (it would not end).
;; There are two bit loops: the background loop (rd_bg_bits) and the
;; covered-cell loop (rd_cov_bits).
;;
;; Self-modified operands:
;;   rd_smc_rows: the rows left (patched by rd_walk_dirty)
;;   rd_smc_cell: the row's first cell index (patched by rd_walk_dirty)
;;   rd_bg_tail: where the background loop ends: rd_byte_done, or
;;     rd_split_rest around the foreground cells of a split byte (patched by
;;     rd_split, and back by rd_split_rest)
;;   rd_smc_l, rd_smc_scan: HL and B, restored at the end
;;   rd_smc_rest: B and C of the cells left after the foreground ones
;;   rd_smc_bc: B and C across the covered-cell call
rd_byte:
	ld (hl),0			; consumed: the DTT is cleared as it is walked
	ld (rd_smc_l+1),hl		; HL and B are restored at the end
	ld c,a				; C = dirty bits
	ld a,b
	ld (rd_smc_scan+1),a
	ld a,JSP_GEOM_DTT_ROWBYTES
	sub b				; A = k, the byte's place in its row
	add a,a
	add a,a
	add a,a
	ld b,a				; B = column of the byte's first cell
	;; a frame without sprites sends every dirty cell to the background
	;; loop and never reads the FTT
	ld a,(_jsp_frame_count)
	or a
	jr z,rd_bg_bits

;; ---- a dirty byte of a frame with sprites ----
;; The byte is split once with the FTT byte of the same 8 cells: the dirty
;; foreground cells (dirty & ftt) are background cells whatever the sprites
;; do and go through the background loop first; the other dirty cells
;; (dirty & ~ftt) go through the covered-cell loop.  Each half is tested
;; for 0 before its loop.
rd_split:
	ld h,_jsp_ftt/256		; the FTT byte of the same 8 cells (same low byte)
	ld a,(hl)
	and c				; A = the dirty foreground cells
	jr z,rd_cov_bits		; none: the whole byte through the covered loop
	ld e,a
	xor c
	ld c,a				; C = the dirty cells that are not foreground
	ld (rd_smc_rest+1),bc		; ... and B, for after the foreground ones
	ld c,e				; C = the dirty foreground cells (not 0)
	ld hl,rd_split_rest
	ld (rd_bg_tail+1),hl		; the background loop ends at rd_split_rest
	jr rd_bg_bits
rd_split_rest:
	ld hl,rd_byte_done
	ld (rd_bg_tail+1),hl		; back to the normal end
rd_smc_rest:
	ld bc,0				; patched: B = the byte's first column, C = the rest
	ld a,c
	or a
	jr z,rd_byte_done		; no other dirty cell
	jr rd_cov_bits

;; ---- covered-cell loop: jsp_redraw_covered_cell for every dirty cell ----
rd_cov_next:
	inc b
rd_cov_bits:
	srl c				; CY = dirty?
	jp nc,rd_cov_next		; 22 T per clean cell
	ld a,b
	ld (cc_col),a
	ld (rd_smc_bc+1),bc		; B and C across the call (no stack)
	ld e,a
	ld d,0
rd_smc_cell:
	ld hl,0				; patched: the row's first cell index
	add hl,de			; HL = cell = row * COLS + col
	ld (cc_cell),hl
	call _jsp_redraw_covered_cell	; HL = cell (__z88dk_fastcall)
rd_smc_bc:
	ld bc,0				; patched: B = column, C = dirty bits left
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_cov_bits		; dirty cells left
rd_byte_done:
rd_smc_l:
	ld hl,0				; patched: HL -> the DTT byte
rd_smc_scan:
	ld b,0				; patched: B = the row's DTT bytes left
	ret

;; ---- background loop ----
rd_bg_next:
	inc b
rd_bg_bits:
	srl c				; CY = dirty?
	jp nc,rd_bg_next		; 22 T per clean cell

;; ---- background cell: the BTT tile straight to the screen ----
;;
;;     tile = jsp_btt[ cell ];
;;     for ( k = 0; k < COLBYTES; k++ )          // byte columns, column-major tile
;;         for ( n = 0; n < 8; n++ )
;;             screen[ 0xC000 + ( cell << CELLSHIFT ) + k + 0x800 * n ] = *tile++;
;;
;; MONO: the tile is 1bpp, a Mode-1 byte shows 4 of its pixels in its high
;; nibble: the left half (and 0xF0) for an even column, the right half
;; ((t << 4) & 0xF0) for an odd one (Model A); both halves, one per byte
;; column, in the pixel model.
;;
;; B = column, preserved; C preserved; uses A, DE, HL and (Model B) IYL.
;; A cell never straddles a 256-byte page of the screen (it starts at a
;; multiple of COLBYTES), so the byte columns step with INC L.
rd_bg_cell:
	ld hl,(rd_smc_cell+1)		; the row's first cell index
	ld e,b
	ld d,0
	add hl,de			; HL = cell = row * COLS + col (1999 at most)
	push hl
	add hl,hl
	ld de,_jsp_btt
	add hl,de			; HL = &jsp_btt[ cell ]
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = the tile
	pop hl
	REPT JSP_GEOM_CELLSHIFT
	add hl,hl
	ENDR				; cell << CELLSHIFT = row * 80 + col * COLBYTES
	ld a,h
	or 0xC0
	ld h,a				; HL = the cell's screen line 0 (below 0xC800)

	;; The 8 lines of a byte column end when the line step carries out of
	;; H: line 0 is in 0xC0-0xC7 (the screen starts at 0xC000 and a row's
	;; line 0 ends below 0xC800), line 7 in 0xF8-0xFF.
	IFDEF CPC_MODE1_MONO
	IFDEF JSP_CELL_MODEL_PIXEL
rd_bg_mono:				; 2 byte columns: the tile's two halves
	ld a,(de)
	and 0xF0
	ld (hl),a
	inc l
	ld a,(de)
	rlca
	rlca
	rlca
	rlca
	and 0xF0
	ld (hl),a
	dec l
	inc de
	ld a,h
	add a,8
	ld h,a				; next pixel line: + 0x800
	jr nc,rd_bg_mono
	ELSE
	bit 0,b
	jr nz,rd_bg_mono_odd
rd_bg_mono_even:			; even column: the tile's left half
	ld a,(de)
	and 0xF0
	ld (hl),a
	inc de
	ld a,h
	add a,8
	ld h,a
	jr nc,rd_bg_mono_even
	jr rd_bg_done
rd_bg_mono_odd:				; odd column: the tile's right half
	ld a,(de)
	rlca
	rlca
	rlca
	rlca
	and 0xF0
	ld (hl),a
	inc de
	ld a,h
	add a,8
	ld h,a
	jr nc,rd_bg_mono_odd
	ENDIF
	ELSE
	IF JSP_GEOM_COLBYTES > 1
	ld iyl,JSP_GEOM_COLBYTES	; byte columns
rd_bg_col:
	ENDIF
rd_bg_lines:				; 2 lines per pass
	ld a,(de)
	ld (hl),a
	inc de				; a tile may straddle a page
	ld a,h
	add a,8
	ld h,a				; next pixel line: + 0x800 (no carry here)
	ld a,(de)
	ld (hl),a
	inc de
	ld a,h
	add a,8
	ld h,a
	jr nc,rd_bg_lines		; carry: past line 7
	IF JSP_GEOM_COLBYTES > 1
	or 0xC0
	ld h,a				; back to line 0
	inc l				; next byte column
	dec iyl
	jr nz,rd_bg_col
	ENDIF
	ENDIF
rd_bg_done:
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_bg_bits		; dirty cells left
rd_bg_tail:
	jp rd_byte_done			; patched: rd_byte_done or rd_split_rest

	section bss_compiler
rd_saved_ix:	ds 2			; the caller's IX

	ENDIF			; JSP_TARGET_CPC
