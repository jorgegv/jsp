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
;;               fg = jsp_frame_count ? jsp_ftt[ ROWBYTES * row + k ] : 0xFF;
;;               for ( b = 0; dirty; b++, dirty >>= 1, fg >>= 1 )  // ends at the last dirty bit
;;                   if ( dirty & 1 ) {
;;                       col = 8 * k + b;
;;                       if ( fg & 1 )
;;                           background_cell( row, col );
;;                       else {
;;                           cc_row = row; cc_col = col;
;;                           cc_cell = row * COLS + col;
;;                           jsp_redraw_covered_cell( cc_cell );
;;                       }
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

	section code_compiler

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

; void jsp_redraw( void );
_jsp_redraw:
	ld (rd_saved_ix),ix		; jsp_redraw_covered_cell uses IX
	call _jsp_redraw_begin		; fill frame data, set _jsp_frame_count

	ld hl,_jsp_dtt
	ld b,25				; B = rows left
	jp rd_walk

;; The walk, the dirty row and the dirty byte code are in section smc_user:
;; they hold the self-modified operands (each patch is one store), and the
;; relative jumps between them stay in one section.
	section smc_user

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
	djnz rd_walk

	;; the DTT is all 0 again: every dirty byte was cleared when it was read
	ld ix,(rd_saved_ix)
	ret

;; ---- dirty row: HL -> its last DTT byte, B = rows left ----
;; The row's constants (the rows left, its first DTT byte, its first cell
;; index, the address of its first BTT entry and of its screen line 0) are
;; patched into the operands of the code that uses them.
rd_walk_dirty:
	ld a,b
	ld (rd_smc_rows+1),a		; rows left, to resume the walk
	ld a,l
	sub JSP_GEOM_DTT_ROWBYTES-1
	ld (rd_smc_rowl+1),a		; the row's first DTT byte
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
	ld d,h
	ld e,l
	REPT JSP_GEOM_CELLSHIFT
	add hl,hl
	ENDR				; HL = row * 80 (1920 at most)
	ld a,l
	ld (rd_smc_scr_lo+1),a
	ld a,h
	add a,0xC0
	ld (rd_smc_scr_hi+1),a		; SCR = 0xC000 + row * 80: the row's screen line 0
	ex de,hl
	add hl,hl
	ld de,_jsp_btt
	add hl,de			; BTT = &jsp_btt[ row * COLS ]
	ld a,l
	ld (rd_smc_btt_lo+1),a
	ld a,h
	ld (rd_smc_btt_hi+1),a
	ld a,(rd_smc_rowl+1)
	ld l,a
	ld h,_jsp_dtt/256		; HL -> the row's first DTT byte

	REPT JSP_GEOM_DTT_ROWBYTES-1
	ld a,(hl)
	or a
	call nz,rd_byte			; 8 cells
	inc l
	ENDR
	ld a,(hl)
	or a
	call nz,rd_byte			; the row's last 8 cells (HL stays on its last byte)
rd_smc_rows:
	ld b,0				; patched: rows left
	jp rd_walk_next

;; ---- one dirty DTT byte ----
;; In: A = the dirty bits (not 0), HL -> the DTT byte.  Preserves HL.
;;
;; The bit loop keeps its state in registers:
;;   B = column of the cell being looked at: (L - the row's first DTT byte) * 8
;;       for the byte's first cell
;;   C = dirty bits not yet looked at (SRL per cell, bit 0 = cell B)
;;   D = foreground bits, shifted with C (0xFF in a frame without sprites)
;; It leaves as soon as C is 0: the cells above the last dirty one cost
;; nothing.  It must never be entered with C == 0 (it would not end).
;;
;; Self-modified operands:
;;   rd_smc_rows: the rows left (patched by rd_walk_dirty)
;;   rd_smc_rowl, rd_smc_cell, rd_smc_btt_lo/hi, rd_smc_scr_lo/hi: the row
;;   constants (patched by rd_walk_dirty)
;;   rd_smc_l: the DTT byte's low address byte, to restore HL
;;   rd_smc_bc, rd_smc_d: B, C and D across the covered-cell call
rd_byte:
	ld (hl),0			; consumed: the DTT is cleared as it is walked
	ld c,a				; C = dirty bits
	ld a,l
	ld (rd_smc_l+1),a		; HL is restored from it at the end
rd_smc_rowl:
	sub 0				; patched: the row's first DTT byte
	add a,a
	add a,a
	add a,a
	ld b,a				; B = column of the byte's first cell
	ld d,0xFF			; every cell is background ...
	ld a,(_jsp_frame_count)
	or a
	jr z,rd_bits			; ... in a frame without sprites
	ld h,_jsp_ftt/256		; the FTT byte of the same 8 cells (same low byte)
	ld d,(hl)			; D = foreground bits
	jr rd_bits

rd_bits_next:
	inc b
	srl d
rd_bits:
	srl c				; CY = dirty?
	jp nc,rd_bits_next

	bit 0,d				; foreground (or no sprite)?
	jr nz,rd_bg_cell

;; ---- covered cell: B = column ----
	ld a,b
	ld (cc_col),a
	ld (rd_smc_bc+1),bc		; B, C and D across the call (no stack)
	ld e,a
	ld a,d
	ld (rd_smc_d+1),a
	ld d,0
rd_smc_cell:
	ld hl,0				; patched: the row's first cell index
	add hl,de			; HL = cell = row * COLS + col
	ld (cc_cell),hl
	call _jsp_redraw_covered_cell	; HL = cell (__z88dk_fastcall)
rd_smc_bc:
	ld bc,0				; patched: B = column, C = dirty bits left
rd_smc_d:
	ld d,0				; patched: D = foreground bits

rd_cell_done:
	inc b				; next cell
	srl d
	ld a,c
	or a
	jp nz,rd_bits			; dirty cells left
rd_smc_l:
	ld l,0				; patched: HL -> the DTT byte
	ld h,_jsp_dtt/256
	ret

;; ---- background cell: the BTT tile straight to the screen ----
;;
;;     tile = jsp_btt[ cell ];                   // BTT + 2 * col
;;     for ( k = 0; k < COLBYTES; k++ )          // byte columns, column-major tile
;;         for ( n = 0; n < 8; n++ )
;;             screen[ SCR + col * COLBYTES + k + 0x800 * n ] = *tile++;
;;
;; MONO: the tile is 1bpp, a Mode-1 byte shows 4 of its pixels in its high
;; nibble: the left half (and 0xF0) for an even column, the right half
;; ((t << 4) & 0xF0) for an odd one (Model A); both halves, one per byte
;; column, in the pixel model.
;;
;; B = column, preserved; C and D preserved; uses A, E, HL and (Model B,
;; MONO) IYL.  BTT and SCR are the row constants patched by rd_walk_dirty;
;; a cell never straddles a 256-byte page of the screen (it starts at a
;; multiple of COLBYTES), so the byte columns step with INC L.
rd_bg_cell:
	push de				; D = foreground bits
	ld a,b
	add a,a				; 2 * col (158 at most)
rd_smc_btt_lo:
	add a,0				; patched: BTT low byte
	ld l,a
rd_smc_btt_hi:
	adc a,0				; patched: BTT high byte
	sub l
	ld h,a				; HL = &jsp_btt[ cell ]
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = the tile
	ld a,b
	REPT JSP_GEOM_CELLSHIFT
	add a,a
	ENDR				; col * COLBYTES (79 at most)
rd_smc_scr_lo:
	add a,0				; patched: SCR low byte
	ld l,a
rd_smc_scr_hi:
	adc a,0				; patched: SCR high byte
	sub l
	ld h,a				; HL = the cell's screen line 0

	IFDEF CPC_MODE1_MONO
	ld iyl,8			; 8 lines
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
	dec iyl
	jr nz,rd_bg_mono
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
	dec iyl
	jr nz,rd_bg_mono_even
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
	dec iyl
	jr nz,rd_bg_mono_odd
	ENDIF
	ELSE
	IF JSP_GEOM_COLBYTES > 1
	ld iyl,JSP_GEOM_COLBYTES	; byte columns
rd_bg_col:
	ENDIF
	REPT 7
	ld a,(de)
	ld (hl),a
	inc de				; a tile may straddle a page
	ld a,h
	add a,8
	ld h,a				; next pixel line: + 0x800
	ENDR
	ld a,(de)
	ld (hl),a
	IF JSP_GEOM_COLBYTES > 1
	inc de
	ld a,h
	sub 0x38
	ld h,a				; back to line 0
	inc l				; next byte column
	dec iyl
	jr nz,rd_bg_col
	ENDIF
	ENDIF
rd_bg_done:
	pop de
	jp rd_cell_done

	section bss_compiler
rd_saved_ix:	ds 2			; the caller's IX

	ENDIF			; JSP_TARGET_CPC
