;; CPC jsp_redraw — DTT-walk recompositing for the CPC screen.
;;
;; jsp_redraw_begin() first precomputes jsp_frame_sprites[] for the frame.
;; The dirty table (DTT, JSP_GEOM_DTT_ROWBYTES bytes per cell row, 25 rows)
;; is then walked a row at a time.  For a dirty row, the frame entries whose
;; visible rows hold it are first linked into the row's sprite list (through
;; their next field), and each gets its graphic pointer for the row.  Then,
;; for every dirty cell:
;;
;;   - foreground, or no sprite of the row's list covers it: the BTT tile
;;     straight to the screen.  A cell's line-0 address is
;;     0xC000 + (cell << CELLSHIFT) (= 0xC000 + row * 80 + col * COLBYTES),
;;     its 8 lines step +0x800.  No attribute on the CPC.
;;   - covered: drawn by the sprite loop (rd_spr_bits,
;;     lib/cpc/jsp_covered.asm)
;;
;; The walk state lives in registers; the walk knows its row, so the cell
;; index and the column come from a per-row constant (rd_row_cell), the BTT
;; entry and the screen address from the cell index, and the background cell
;; is drawn inline.  Each dirty DTT byte is cleared when it is read.
;;
;; IX is saved at entry and restored at exit (the covered-cell code uses
;; it, the row list counts its entries in IXL); IY is not preserved.  The DTT must lie inside one 256-byte page and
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
;;           // the list of the row above (its graphics one row down,
;;           // rd_reuse) if that row had one and no entry starts at this
;;           // row or ended at the row above (the change map rd_chg)
;;           nrec = build_row_list( row );   // rd_list
;;           for ( k = 0; k < ROWBYTES; k++ ) {
;;               dirty = d[ k ];
;;               if ( !dirty )
;;                   continue;
;;               d[ k ] = 0;                 // consumed: the DTT ends all 0
;;               // the FTT is not read in a row that no sprite crosses
;;               fg = nrec ? jsp_ftt[ ROWBYTES * row + k ] : 0xFF;
;;               // each loop ends at its last dirty bit
;;               for ( b = 0, bits = dirty & fg; bits; b++, bits >>= 1 )
;;                   if ( bits & 1 )             // the foreground cells first
;;                       background_cell( row, 8 * k + b );
;;               for ( b = 0, bits = dirty & ~fg; bits; b++, bits >>= 1 )
;;                   if ( bits & 1 )             // then the other ones:
;;                       sprite_row_cell( row, 8 * k + b );  // rd_spr_bits
;;           }
;;       }
;;   }
;;
;;   // The frame entries whose visible rows hold the row, in registry order
;;   // (= z-order), linked through their next field from rd_smc_head; the
;;   // last link is the end marker rd_list_end, whose cmin = 0 and ncols =
;;   // 0xFF hold every column of a row.  Each listed entry also gets its
;;   // graphic pointer for this row.
;;   uint8_t build_row_list( row ) {
;;       uint8_t **link = &head, n = 0;
;;       for ( i = 0; i < jsp_frame_count; i++ ) {
;;           f = &jsp_frame_sprites[ i ];
;;           if ( (uint8_t)( row - f->rmin ) < f->nrows ) {
;;               *link = &f->cmin; link = &f->next; n++;
;;               // cs = 16 for MASK2 (kind bit 7; IMASK: 8), 8 for LOAD1
;;               f->rowgraph = f->gv + row * cs;
;;           }
;;       }
;;       *link = rd_list_end;
;;       // n == 1, or n == 2 and the two share no column: a covered cell
;;       // of the row has one sprite (rd_smc_one)
;;       return n;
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
	extern _jsp_frame_sprites
	IFDEF JSP_LONE_SPRITES
	extern lo_pass			; lib/cpc/jsp_lone.asm
	ENDIF
	extern rd_spr_bits		; sprite loop of a dirty byte (lib/cpc/jsp_covered.asm)

	public _jsp_redraw
	;; for the sprite loop: the row's first cell, the background cell, the
	;; end of a cell, the row list
	public rd_row_cell
	public rd_bg_cell
	public rd_byte_done
	extern rd_smc_head		; (lib/cpc/jsp_covered.asm)
	extern rd_smc_one
	extern cc_second_go
	extern dc_single		; (lib/cpc/jsp_draw_direct.asm; MONO: jsp_draw_mono.asm)
	public rd_list_end
	;; and, declared at their labels, the hot internal entry points: map-based
	;; profilers book an address under the public label at or below it

;; RD_BG_COLUMN: the 8 bytes at DE to the 8 lines of the byte column whose
;; line 0 is HL (DE, HL end at line 7).  Pixel model: BC = 0x800.
	MACRO RD_BG_COLUMN
	REPT 7
	ld a,(de)
	ld (hl),a
	inc de				; a tile may straddle a page
	IF JSP_GEOM_COLBYTES > 1
	add hl,bc			; next pixel line: + 0x800
	ELSE
	ld a,h
	add a,8
	ld h,a				; next pixel line: + 0x800
	ENDIF
	ENDR
	ld a,(de)
	ld (hl),a
	ENDM

;; COLS = 5 << RD_COLS_SHIFT (80 / 40 / 20): row * COLS = (5 * row) << RD_COLS_SHIFT
	defc RD_COLS_SHIFT = 4 - JSP_GEOM_CELLSHIFT

;; The whole routine is in section smc_user: it holds the self-modified
;; operands (each patch is one store), and the relative jumps stay in one
;; section.
	section smc_user

; void jsp_redraw( void );
_jsp_redraw:
	ld (rd_saved_ix),ix		; the pixel-cell sprite loop uses IX
	IFDEF JSP_LONE_SPRITES
	call lo_pass			; the sprites nothing else touches
	jr nz,rd_begin
	ld ix,(rd_saved_ix)		; no cell for the walk
	ret
rd_begin:
	ENDIF
	call _jsp_redraw_begin		; fill frame data, set _jsp_frame_count

	;; A row without sprites runs the background loop for every dirty cell
	;; and never reads the FTT; in a row with sprites every dirty byte is
	;; split with its FTT byte (rd_split) and the cells that are not
	;; foreground go through the sprite loop (rd_spr_bits).  The mode is
	;; patched into the code that starts a dirty byte and into the jump that
	;; ends a background cell: here for a frame without entries, and by
	;; rd_list for each dirty row of a frame with entries.
	ld hl,rd_bg_bits
	ld (rd_byte_mode+1),hl
	ld (rd_bg_tail+1),hl

	;; ---- the change map (stage C6): a row's list is the one of the row
	;; above unless an entry starts on the row or ended on the row above.
	;; rd_chg[ r ] = the redraw's generation number if an entry starts at
	;; row r or ends at row r - 1 (rmin + nrows = r, 25 at most); the map is
	;; never cleared: a byte left from an earlier redraw can only equal the
	;; generation after it wraps, and then reads as a change (the list is
	;; built again), never as no change ----
	ld a,0xFE
	ld (rd_last),a			; no row list yet in this redraw (0xFE + 1 is
					; no row)
	ld a,(_jsp_frame_count)
	or a
	jr z,rd_chg_done
	ld b,a				; B = entries
	ld hl,rd_gen
	inc (hl)
	ld c,(hl)			; C = this redraw's generation
	ld hl,_jsp_frame_sprites
	ld d,0
rd_chg_entry:				; HL -> an entry's +0
	ld a,(hl)			; rmin
	inc hl
	ld e,a
	add a,(hl)			; rmin + nrows
	push hl
	ld hl,rd_chg
	add hl,de
	ld (hl),c			; an entry starts at rmin
	ld e,a
	ld hl,rd_chg
	add hl,de
	ld (hl),c			; ... and ends at rmin + nrows - 1
	pop hl
	ld a,l
	add a,15			; the next entry (16-bit step)
	ld l,a
	jr nc,rd_chg_next
	inc h
rd_chg_next:
	djnz rd_chg_entry
rd_chg_done:

	ld hl,_jsp_dtt
	ld b,25				; B = rows left

;; ---- per-row loop: 25 rows of JSP_GEOM_DTT_ROWBYTES DTT bytes ----
;; HL -> the row's first DTT byte, B = rows left (25 - row).  A row with no
;; dirty cell costs one OR of its bytes.  The DTT lies in one page (asserted
;; in lib/jsp_data.c): HL is stepped with INC L.
	public rd_walk
rd_walk:
	ld a,(hl)
	REPT JSP_GEOM_DTT_ROWBYTES-1
	inc l
	or (hl)
	ENDR
	jr nz,rd_walk_dirty		; some cell of this row is dirty
	inc l				; HL -> the next row's first DTT byte
rd_walk_row:
	djnz rd_walk

	;; the DTT is all 0 again: every dirty byte was cleared when it was read
	ld ix,(rd_saved_ix)
	ret

;; ---- dirty row: HL -> its last DTT byte, B = rows left ----
;; The row's constants (the rows left, its first cell index) are patched
;; into the operands of the code that uses them.
	public rd_walk_dirty
rd_walk_dirty:
	ld a,b
	ld (rd_smc_rows+1),a		; rows left, to resume the walk
	ld a,l
	sub JSP_GEOM_DTT_ROWBYTES-1
	ld l,a
	push hl				; HL -> it
	ld a,25
	sub b				; A = row
	ld c,a				; C = row
	add a,a
	add a,a
	add a,c				; A = 5 * row (120 at most)
	ld l,a
	ld h,0
	REPT RD_COLS_SHIFT
	add hl,hl
	ENDR				; HL = row * COLS = the row's first cell
	ld (rd_row_cell),hl

	;; ---- the row's sprite list (frame with entries only) ----
	;; Main set: HL = the entry, B = entries left, C = row, DE = the link to
	;; set.  Alternate set: BC' = row * 8, DE' = row * 16, HL' = rowgraph.
	ld a,(_jsp_frame_count)
	or a
	jp z,rd_row_go			; no entries: background mode, set once per redraw
	ld b,a				; B = entries

	;; ---- the list of the row above, if nothing changed between them ----
	ld a,(rd_last)
	inc a
	cp c
	jr nz,rd_list_new		; the row above has no list
	ld e,c
	ld d,0
	ld hl,rd_chg
	add hl,de
	ld a,(rd_gen)
	cp (hl)
	jr z,rd_list_new		; an entry starts here, or ended on the row above
	ld a,c
	ld (rd_last),a
	;; the same entries, the same rd_smc_one and modes: each listed entry's
	;; graphic one row down, rowgraph + cs
	ld hl,(rd_smc_head+1)
	public rd_reuse
rd_reuse:				; HL -> an entry's +4, or the end marker
	inc hl
	ld a,(hl)
	inc a				; ncols 0xFF: the end marker
	jp z,rd_row_go
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE -> the next entry's +4
	inc hl				; HL -> +8 kind
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	inc hl				; HL -> +9 rowgraph
	ld a,8				; cs = 8 always
	ELSE
	ld a,(hl)
	inc hl				; HL -> +9 rowgraph
	add a,a				; carry: MASK2, cs = 16
	ld a,8
	jr nc,rd_reuse_cs
	add a,a
rd_reuse_cs:
	ENDIF
	add a,(hl)
	ld (hl),a
	jr nc,rd_reuse_next
	inc hl
	inc (hl)			; rowgraph + cs
rd_reuse_next:
	ex de,hl
	jr rd_reuse

	public rd_list_new
rd_list_new:
	ld a,c
	ld (rd_last),a			; the row of the last list
	add a,a
	add a,a
	add a,a				; A = row * 8 (192 at most)
	exx
	ld c,a
	ld b,0				; BC' = row * 8
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ELSE
	ld l,a
	ld h,b
	add hl,hl
	ex de,hl			; DE' = row * 16 (MASK2)
	ENDIF
	exx
	ld ixl,1			; IXL = 1 - entries linked (IX is free here)
	ld hl,_jsp_frame_sprites
	ld de,rd_smc_head+1
rd_list_entry:
	ld a,c
	sub (hl)			; row - rmin
	inc hl
	cp (hl)				; below nrows?
	jr c,rd_list_add
	ld a,l				; no: next entry (16-bit step: the entries are
	add a,15			; a C array, of any alignment)
	ld l,a
	jr nc,rd_list_skip
	inc h
rd_list_skip:
	djnz rd_list_entry
	jp rd_list_end_mark
rd_list_add:				; HL -> +1
	dec ixl				; one more entry linked
	inc hl
	ld a,(hl)
	inc hl
	exx
	ld l,a
	exx
	ld a,(hl)
	inc hl				; HL -> +4 cmin
	exx
	ld h,a				; HL' = gv
	exx
	ex de,hl			; HL = the link, DE -> +4
	ld (hl),e
	inc hl
	ld (hl),d			; link = &entry.cmin
	ex de,hl			; HL -> +4
	inc hl
	inc hl				; HL -> +6, the entry's next field
	ld e,l
	ld d,h				; DE = the next link to set
	inc hl
	inc hl				; HL -> +8 kind
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	inc hl				; HL -> +9 rowgraph
	exx
	add hl,bc			; cs = 8 always: rowgraph = gv + row * 8
	ELSE
	ld a,(hl)
	inc hl				; HL -> +9 rowgraph
	exx
	add a,a				; carry: MASK2, cs = 16
	jr c,rd_list_cs16
	add hl,bc			; rowgraph = gv + row * 8
	jr rd_list_cs
rd_list_cs16:
	add hl,de			; rowgraph = gv + row * 16
rd_list_cs:
	ENDIF
	ld a,l
	exx
	ld (hl),a
	inc hl
	exx
	ld a,h
	exx
	ld (hl),a			; HL -> +10
	ld a,l
	add a,6
	ld l,a
	jr nc,rd_list_step
	inc h				; HL -> the next entry
rd_list_step:
	djnz rd_list_entry
rd_list_end_mark:
	;; the last link: the end marker.  Z: no entry was linked
	ld hl,rd_smc_head+1
	or a
	sbc hl,de
	ex de,hl			; HL = the last link
	ld bc,rd_list_end
	ld (hl),c
	inc hl
	ld (hl),b
	ld hl,rd_bg_bits		; no sprite on the row: background mode
	ld de,rd_bg_bits
	jr z,rd_list_mode
	;; one entry on the row, or two that share no column: a covered cell
	;; is a single-sprite cell, the sprite loop does not look for a second
	;; entry (rd_smc_one)
	ld a,ixl
	or a
	jr z,rd_list_one		; IXL = 0: one entry
	inc a
	jr nz,rd_list_more		; IXL = 0xFF: two entries, else more
	ld hl,(rd_smc_head+1)		; HL -> the first entry's +4
	ld b,(hl)			; B = cmin1
	inc hl
	ld c,(hl)			; C = ncols1
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE -> the second entry's +4
	ld a,(de)
	sub b				; cmin2 - cmin1
	cp c
	jr c,rd_list_more		; cmin2 is a column of the first one
	ld a,b
	ex de,hl
	sub (hl)			; cmin1 - cmin2
	inc hl
	cp (hl)
	jr c,rd_list_more		; cmin1 is a column of the second one
rd_list_one:
	ld hl,dc_single
	jr rd_list_set
rd_list_more:
	ld hl,cc_second_go
rd_list_set:
	ld (rd_smc_one+1),hl
	ld hl,rd_split			; else split with the FTT, then the sprite loop
	ld de,rd_spr_bits
rd_list_mode:
	ld (rd_byte_mode+1),hl
	ld (rd_bg_tail+1),de
rd_row_go:
	pop hl				; HL -> the row's first DTT byte

	;; the row's DTT bytes, unrolled: byte k calls its own entry of
	;; rd_byte_k, which sets the column of its first cell
	public rd_scan
rd_scan:
	REPTI k, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9
	IF k < JSP_GEOM_DTT_ROWBYTES
	ld a,(hl)
	or a
	call nz,rd_byte_k + RD_BYTE_K_SIZE * k	; 8 cells (preserves HL)
	inc l
	ENDIF
	ENDR				; HL -> the next row's first DTT byte
rd_smc_rows:
	ld b,0				; patched: rows left
	jp rd_walk_row

;; ---- one dirty DTT byte ----
;; In: A = the dirty bits (not 0), HL -> the DTT byte, k = the byte's place
;; in its row (the entry of rd_byte_k called).  Preserves HL.
;;
;; A bit loop keeps its state in two registers:
;;   B = column of the cell being looked at: 8 * k for the byte's first cell
;;   C = dirty bits not yet looked at (SRL per cell, bit 0 = cell B)
;; It leaves as soon as C is 0: the cells above the last dirty one cost
;; nothing.  It must never be entered with C == 0 (it would not end).
;; There are two bit loops: the background loop (rd_bg_bits) and the
;; sprite loop (rd_spr_bits, lib/cpc/jsp_covered.asm), which sends the cells
;; no sprite covers to the background cell.  Both leave through
;; rd_byte_done.
;;
;; Self-modified operands:
;;   rd_smc_rows: the rows left (patched by rd_walk_dirty)
;;   rd_smc_head: the row's sprite list (lib/cpc/jsp_covered.asm, patched by
;;     rd_walk_dirty)
;;   rd_smc_one: where a covered cell goes once its first entry is found:
;;     dc_single when the row's list has one entry, else cc_second_go
;;     (lib/cpc/jsp_covered.asm, patched by rd_walk_dirty)
;;   rd_byte_mode: where a dirty byte goes: rd_bg_bits or rd_split (patched
;;     once per redraw in a frame without entries, else per dirty row)
;;   rd_bg_tail: the loop a finished background cell goes back to: as
;;     rd_byte_mode, and by rd_split around the foreground cells
;;   rd_smc_l: HL, restored at the end
;;   rd_smc_rest: B and C of the cells left after the foreground ones
	public rd_byte_k
rd_byte_k:				; entry k: B = 8 * k
	REPTI k, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9
	IF k < JSP_GEOM_DTT_ROWBYTES
	ld b,8*k			; B = column of the byte's first cell
	IF k < JSP_GEOM_DTT_ROWBYTES - 1
	jr rd_byte			; (the last entry falls through)
	ENDIF
	ENDIF
	ENDR
	defc RD_BYTE_K_SIZE = 4		; bytes per entry (ld b,n / jr)
	public rd_byte
rd_byte:
	ld (hl),0			; consumed: the DTT is cleared as it is walked
	ld (rd_smc_l+1),hl		; HL is restored at the end
	ld c,a				; C = dirty bits
rd_byte_mode:
	jp rd_bg_bits			; patched: rd_bg_bits or rd_split

;; ---- a dirty byte of a row with sprites ----
;; The byte is split once with the FTT byte of the same 8 cells: the dirty
;; foreground cells (dirty & ftt) are background cells whatever the sprites
;; do and go through the background loop first; the other dirty cells
;; (dirty & ~ftt) go through the sprite loop.  Each half is tested for 0
;; before its loop.
	public rd_split
rd_split:
	ld h,_jsp_ftt/256		; the FTT byte of the same 8 cells (same low byte)
	ld a,(hl)
	and c				; A = the dirty foreground cells
	jp z,rd_spr_bits		; none: the whole byte through the sprite loop
	ld e,a
	xor c
	ld c,a				; C = the dirty cells that are not foreground
	ld (rd_smc_rest+1),bc		; ... and B, for after the foreground ones
	ld c,e				; C = the dirty foreground cells (not 0)
	ld hl,rd_bg_bits
	ld (rd_bg_tail+1),hl		; a background cell goes back to the background loop
	call rd_bg_bits			; the foreground cells; back through rd_byte_done
	ld hl,rd_spr_bits
	ld (rd_bg_tail+1),hl		; a background cell goes back to the sprite loop
rd_smc_rest:
	ld bc,0				; patched: B = the byte's first column, C = the rest
	ld a,c
	or a
	jp nz,rd_spr_bits		; the other dirty cells
rd_byte_done:
rd_smc_l:
	ld hl,0				; patched: HL -> the DTT byte
	ret

;; ---- background loop ----
	public rd_bg_next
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
;; B = column, preserved; C preserved; uses A, DE, HL.
;; A cell never straddles a 256-byte page of the screen (it starts at a
;; multiple of COLBYTES), so the byte columns step with INC L.
rd_bg_cell:
	ld hl,(rd_row_cell)		; the row's first cell index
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
	or JSP_CPC_SCREEN_BASE / 256
	ld h,a				; HL = the cell's screen line 0 (below 0xC800)

	IFDEF CPC_MODE1_MONO
	;; unrolled (X5): the line step is + 0x800 (ld a,h / add a,8 / ld h,a)
	IFDEF JSP_LONE_SPRITES
rd_bg_line:				; looped, to be shorter
	ld a,(de)
	and 0xF0
	ld (hl),a
	inc l
	ld a,(de)
	inc de
	add a,a
	add a,a
	add a,a
	add a,a
	ld (hl),a
	dec l
	ld a,h
	add a,8
	ld h,a				; next pixel line: + 0x800
	and 0x38
	jr nz,rd_bg_line
	ELSE
	IFDEF JSP_CELL_MODEL_PIXEL
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7	; 2 byte columns: the tile's two halves
	ld a,(de)
	and 0xF0
	ld (hl),a
	inc l
	ld a,(de)
	add a,a
	add a,a
	add a,a
	add a,a
	ld (hl),a
	IF n < 7
	dec l
	inc de
	ld a,h
	add a,8
	ld h,a				; next pixel line: + 0x800
	ENDIF
	ENDR
	ELSE
	bit 0,b
	jr nz,rd_bg_mono_odd
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7	; even column: the tile's left half
	ld a,(de)
	and 0xF0
	ld (hl),a
	IF n < 7
	inc de
	ld a,h
	add a,8
	ld h,a
	ENDIF
	ENDR
	jr rd_bg_done
rd_bg_mono_odd:
	REPTI n, 0, 1, 2, 3, 4, 5, 6, 7	; odd column: the tile's right half
	ld a,(de)
	add a,a
	add a,a
	add a,a
	add a,a
	ld (hl),a
	IF n < 7
	inc de
	ld a,h
	add a,8
	ld h,a
	ENDIF
	ENDR
	ENDIF
	ENDIF				; JSP_LONE_SPRITES
	ELSE
	;; unrolled (X4): 8 lines per byte column; in the pixel model the line
	;; step is ADD HL,BC with BC = 0x800, and line 7 goes back to line 0
	;; of the next byte column with SUB 0x38 / INC L
	IF JSP_GEOM_COLBYTES > 1
	push bc
	ld bc,0x0800
	REPT JSP_GEOM_COLBYTES-1
	RD_BG_COLUMN
	inc de
	ld a,h
	sub 0x38
	ld h,a				; back to line 0
	inc l				; next byte column
	ENDR
	RD_BG_COLUMN
	pop bc
	ELSE
	RD_BG_COLUMN
	ENDIF
	ENDIF
rd_bg_done:
	inc b				; next cell
	ld a,c
	or a
rd_bg_tail:
	jp nz,rd_bg_bits		; dirty cells left; patched: rd_bg_bits or rd_spr_bits
	jp rd_byte_done

	section bss_compiler
rd_saved_ix:	ds 2			; the caller's IX
rd_row_cell:	ds 2			; the dirty row's first cell index (row * COLS)
rd_last:	ds 1			; the row of the last row list (0xFE: none)
rd_gen:		ds 1			; the redraw's generation number (wraps)
rd_chg:		ds 26			; the change map: rd_chg[ r ] == rd_gen if an
					; entry starts at row r or ends at row r - 1

	section code_compiler
;; the end marker of a row list: cmin = 0, ncols = 0xFF hold every column
rd_list_end:	db 0, 0xFF

	ENDIF			; JSP_TARGET_CPC
