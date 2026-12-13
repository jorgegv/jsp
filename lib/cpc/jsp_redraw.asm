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
;; index and the column come from per-row constants.  Then the DTT is
;; cleared.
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
;;           for ( k = 0; k < ROWBYTES; k++ ) {
;;               dirty = d[ k ];
;;               if ( !dirty )
;;                   continue;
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
;;       memset( jsp_dtt, 0, DTT_BYTES );
;;   }
;;
;;   void background_cell( row, col ) {      // rd_bg_cell
;;       cell = row * COLS + col;
;;       blit jsp_btt[ cell ] to 0xC000 + ( cell << CELLSHIFT )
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
	extern jsp_draw_screen_tile_saddr

	IFDEF CPC_MODE1_MONO			; MONO tiles are 1bpp -> expand at blit
	extern cc_scratch
	extern mono_tile_expand
	ENDIF

	public _jsp_redraw

;; COLS = 5 << RD_COLS_SHIFT (80 / 40 / 20): row * COLS = (5 * row) << RD_COLS_SHIFT
	defc RD_COLS_SHIFT = 4 - JSP_GEOM_CELLSHIFT

; void jsp_redraw( void );
_jsp_redraw:
	ld (rd_saved_ix),ix		; jsp_redraw_covered_cell uses IX
	call _jsp_redraw_begin		; fill frame data, set _jsp_frame_count

	ld hl,_jsp_dtt
	xor a				; A = row 0

;; ---- per-row loop: 25 rows of JSP_GEOM_DTT_ROWBYTES DTT bytes ----
;; HL -> the row's first DTT byte, A = row.  The row's constants (its
;; number, its first DTT byte, its first cell index) are kept in the
;; operands of the code that uses them.
rd_row:
	ld (rd_smc_row+1),a		; row, for the next iteration
	ld (cc_row),a
	ld c,a
	ld a,l
	ld (rd_smc_rowl+1),a		; the row's first DTT byte (low)
	ld a,c
	add a,a
	add a,a
	add a,c				; A = 5 * row (120 at most)
	ld e,a
	ld d,0
	ex de,hl
	REPT RD_COLS_SHIFT
	add hl,hl
	ENDR				; HL = row * COLS = the row's first cell
	ld (rd_smc_cell+1),hl
	ex de,hl			; HL -> the row's first DTT byte

	REPT JSP_GEOM_DTT_ROWBYTES
	ld a,(hl)
	or a
	call nz,rd_byte			; 8 cells
	inc l				; the DTT lies in one page
	ENDR
	jp rd_row_next

	section smc_user
rd_row_next:
rd_smc_row:
	ld a,0				; patched: the row just walked
	inc a
	cp 25
	jp c,rd_row

	;; clear the DTT (JSP_GEOM_DTT_BYTES) for the next frame
	ld hl,_jsp_dtt
	ld d,h
	ld e,l
	inc de
	ld (hl),0
	ld bc,JSP_GEOM_DTT_BYTES-1
	ldir
	ld ix,(rd_saved_ix)
	ret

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
;; Self-modifying code (section smc_user), each patch is one store:
;;   rd_smc_rowl, rd_smc_cell: the row constants (patched by rd_row)
;;   rd_smc_l: the DTT byte's low address byte, to restore HL
;;   rd_smc_bc, rd_smc_d: B, C and D across the covered-cell call
	section smc_user
rd_byte:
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

;; ---- background cell: blit BTT tile at 0xC000 + (cell << CELLSHIFT) ----
rd_bg_cell:				; B = column ; preserve B, C, D
	push bc
	push de
	ld e,b
	ld d,0
	ld hl,(rd_smc_cell+1)
	add hl,de			; HL = cell
	push hl
	add hl,hl			; cell * 2
	ld de,_jsp_btt
	add hl,de
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = jsp_btt[cell] tile pointer

	IFDEF CPC_MODE1_MONO
	;; MONO: the BTT tile is 1bpp -> expand into cc_scratch and blit that.
	ex de,hl			; HL = 1bpp tile ptr
	IFDEF JSP_CELL_MODEL_PIXEL
	;; pixel: the 8-px cell is 2 Mode-1 byte-cols = high nibble (col0) + low
	;; nibble (col1); expand both into cc_scratch[0..7] / [8..15].
	push hl
	xor a
	ld de,cc_scratch
	call mono_tile_expand
	pop hl
	ld a,1
	ld de,cc_scratch+8
	call mono_tile_expand
	ELSE
	ld a,b				; parity = col & 1 (B = column)
	and 1
	ld de,cc_scratch
	call mono_tile_expand		; cc_scratch <- 8 Mode-1 bytes
	ENDIF
	ld de,cc_scratch
	ENDIF

	pop hl				; HL = cell
  IFDEF JSP_CELL_MODEL_PIXEL
	REPT JSP_GEOM_CELLSHIFT
	add hl,hl			; cell index << log2(COLBYTES) = screen byte offset
	ENDR
  ENDIF
	ld bc,0xC000
	add hl,bc			; HL = cell line-0 screen address
	call jsp_draw_screen_tile_saddr	; blit DE -> screen (trashes A,B,D,HL)

	pop de
	pop bc
	jp rd_cell_done

	section bss_compiler
rd_saved_ix:	ds 2			; the caller's IX

	ENDIF			; JSP_TARGET_CPC
