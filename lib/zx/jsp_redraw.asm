;; jsp_redraw — flicker-free single-pass recompositing (assembly)
;;
;; jsp_redraw_begin() first precomputes jsp_frame_sprites[] for the frame.
;; The dirty table (DTT, 4 bytes per character row) is then walked a row at
;; a time: a row with no dirty cell is skipped with one test of its 4 bytes.
;; For every dirty cell:
;;
;;   - foreground cell, or no active sprite covers it  -> blit the BTT
;;     tile and the BAT attribute straight to the screen (the common
;;     case: the whole initial redraw and every sprite trail)
;;   - covered by a sprite -> hand the cell to the helper
;;     jsp_redraw_covered_cell(), which composites and draws it
;;
;; One store per cell => flicker-free.  See jsp_composite.c / ENGINE.md.
;;
;; The walk state lives in registers and, around the cell code, on the
;; stack; nothing relies on IX/IY here.
;;
;; C reference of what the routine computes:
;;
;;   void jsp_redraw( void ) {
;;       jsp_redraw_begin();                 // jsp_frame_sprites[], jsp_frame_count
;;       for ( row = 0; row < 24; row++ ) {
;;           uint8_t *d = &jsp_dtt[ 4 * row ];
;;           if ( !( d[ 0 ] | d[ 1 ] | d[ 2 ] | d[ 3 ] ) )
;;               continue;                   // clean row
;;           for ( k = 0; k < 4; k++ ) {
;;               dirty = d[ k ];
;;               if ( !dirty )
;;                   continue;
;;               d[ k ] = 0;                 // consumed: the DTT ends all 0
;;               // the FTT is not read in a frame without sprites
;;               fg = jsp_frame_count ? jsp_ftt[ 4 * row + k ] : 0xFF;
;;               for ( b = 0; b < 8; b++ )   // the foreground cells first
;;                   if ( dirty & fg & ( 1 << b ) )
;;                       background_cell( row, 8 * k + b );
;;               for ( b = 0; b < 8; b++ )   // then the other ones
;;                   if ( dirty & ~fg & ( 1 << b ) ) {
;;                       if ( is_covered( row, 8 * k + b ) )   // rd_is_covered
;;                           jsp_redraw_covered_cell( row, 8 * k + b );
;;                       else
;;                           background_cell( row, 8 * k + b );
;;                   }
;;           }
;;       }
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
	extern _jsp_frame_sprites
	extern _jsp_dtt
	extern _jsp_ftt
	extern _jsp_btt
	extern _jsp_bat
	extern _jsp_redraw_covered_cell
	extern cc_cell			; cell-index input to jsp_redraw_covered_cell

	public _jsp_redraw

;; Layout facts this file relies on, asserted at compile time in
;; lib/jsp_data.c (the table addresses themselves are link-time symbols):
	defc RD_DTT_LO = 0xA0		; low byte of _jsp_dtt: its 96 bytes end their page
	defc RD_BAT_LO = 0x40		; low byte of _jsp_bat
					; and _jsp_btt is 256-aligned

; void jsp_redraw( void );
_jsp_redraw:
	;; jsp_redraw_covered_cell clobbers IX: preserve the C caller's frame
	;; pointer.  In memory, not on the stack: the covered-cell path takes
	;; 8 bytes of stack below the 8 this walk holds when it calls it.
	ld (rd_ix),ix
	call _jsp_redraw_begin		; fill jsp_frame_sprites[], set _jsp_frame_count

	;; A frame without sprites runs the background loop for every dirty
	;; cell and never reads the FTT; with sprites, every dirty byte is split
	;; with its FTT byte (rd_split).  The choice is patched into the code
	;; that starts a dirty byte and into the jump that ends a background cell.
	ld hl,rd_bg_bits
	ld d,h
	ld e,l
	ld a,(_jsp_frame_count)
	or a
	jr z,rd_set_mode
	ld hl,rd_split
	ld de,rd_spr_bits
rd_set_mode:
	ld (rd_byte_mode+1),hl
	ld (rd_bg_tail+1),de

	ld hl,_jsp_dtt

;; ---- per-row loop: 24 rows of 4 DTT bytes ----
;; The DTT is 96 bytes that end at the last byte of their page (asserted in
;; lib/jsp_data.c): HL is stepped with INC L, and the INC L that leaves the
;; last row wraps L to 0, which ends the walk.
rd_walk:
	ld a,(hl)
	inc l
	or (hl)
	inc l
	or (hl)
	inc l
	or (hl)
	jr nz,rd_walk_dirty		; some cell of this row is dirty
rd_walk_next:
	inc l
	jp nz,rd_walk

	;; the DTT is all 0 again: every dirty byte was cleared when it was read
	ld ix,(rd_ix)			; restore the C caller's frame pointer
	ret

;; ---- dirty row: its 4 DTT bytes of 8 cells ----
;; HL -> the row's last DTT byte: L = RD_DTT_LO + 4 * row + 3.
;;
;; A cell's addresses all share the low byte L0 = ((row & 7) << 5) | col (the
;; BTT entry: 2 * L0, the BAT entry: L0 + RD_BAT_LO), and their high bytes
;; depend on the row only.  They are computed here, once per dirty row, and
;; patched into the operands of the background cell code (rd_bg_cell):
;;
;;     ATTR_HI = 0x58 | ( row >> 3 )                // attribute RAM
;;     SCR_HI  = 0x40 | ( row & 0x18 )              // pixel line 0
;;     BTT_HI  = ( jsp_btt >> 8 ) + ( row >> 2 )
;;     BAT_HI  = ( jsp_bat >> 8 ) + ( ( row + 2 ) >> 3 )
;;
;; Each one is derived straight from L (no row counter is kept), using
;; L >> 5 = 5 + (row >> 3), L >> 4 = 10 + (row >> 2) and
;; (L - 0x98) >> 5 = (4 * row + 11) >> 5 = (row + 2) >> 3.
rd_walk_dirty:
	ld a,l
	rlca
	rlca
	rlca
	and 0x07			; A = L >> 5 = 5 + (row >> 3)
	add a,0x58 - ( RD_DTT_LO >> 5 )
	ld (rd_smc_attr_hi+1),a		; ATTR_HI = 0x58 | (row >> 3)
	add a,a
	add a,a
	add a,a				; low byte of ATTR_HI * 8 = 0xC0 | (row & 0x18)
	xor 0x80
	ld (rd_smc_scr_hi+1),a		; SCR_HI = 0x40 | (row & 0x18)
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

	ld a,l
	sub RD_DTT_LO + 3		; A = 4 * row
	rrca
	rrca
	ld (rd_row),a			; row, for the cells that may be under a sprite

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
;;   - rd_byte_mode: where a dirty byte goes (patched once per redraw)
;;   - the four row-dependent address high bytes of the background cell
;;     (patched by rd_walk_dirty)
;;   - rd_bg_tail: the loop a finished background cell goes back to
;;     (per redraw, and by rd_split around its foreground cells)
	section smc_user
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
	jp rd_bg_bits			; patched: rd_bg_bits or rd_split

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
	jp nz,rd_bg_bits		; dirty cells left; patched: rd_bg_bits or rd_spr_bits
	pop hl				; HL -> the DTT byte
	ret

	section code_compiler

;; ---- one dirty DTT byte of a frame with sprites ----
;; In: B = L0 of the byte's first cell, C = the dirty bits (not 0),
;; HL -> the DTT byte, which is also on the stack.
;;
;; The byte is split once with the FTT byte of the same 8 cells, which lies
;; a fixed distance below in the same page (asserted in lib/jsp_data.c): the
;; dirty foreground cells (dirty & ftt) are background cells whatever the
;; sprites do and go through the background loop; the other dirty cells
;; (dirty & ~ftt) go through the sprite loop (rd_spr_bits).  Each half is
;; tested for 0 before its loop, and B restarts from the first cell for the
;; second one.
rd_split:
	ld a,l
	sub _jsp_dtt - _jsp_ftt
	ld l,a				; HL -> the FTT byte
	ld a,(hl)
	and c				; A = the dirty foreground cells
	jp z,rd_spr_bits		; none: the whole byte through the sprite loop

	ld e,a
	xor c
	ld c,a				; C = the dirty cells that are not foreground
	ld hl,rd_bg_bits
	ld (rd_bg_tail+1),hl		; a background cell goes back to the background loop
	call rd_split_fg
	;; the foreground cells are done.  The loop left through its POP HL /
	;; RET, and that POP took the BC saved by rd_split_fg
	ld b,h				; B = L0 of the byte's first cell
	ld c,l				; C = the dirty cells that are not foreground
	ld hl,rd_spr_bits
	ld (rd_bg_tail+1),hl		; a background cell goes back to the sprite loop
	ld a,c
	or a
	jp nz,rd_spr_bits
	pop hl				; HL -> the DTT byte
	ret

rd_split_fg:
	push bc				; where the second loop starts; popped by the loop's exit
	ld c,e				; C = the dirty foreground cells (not 0)
	jp rd_bg_bits

;; ---- sprite loop: dirty cells that are not foreground, frame with sprites ----
;; Same B and C as the background loop.  A cell inside the rectangle of some
;; frame sprite is composited by jsp_redraw_covered_cell; any other one is a
;; background cell (rd_bg_cell comes back here: rd_bg_tail).
rd_spr_next:
	inc b
rd_spr_bits:
	srl c				; CY = dirty?
	jp nc,rd_spr_next

	;; is this cell inside some sprite's footprint rectangle?
	;; rd_is_covered uses A/BC/DE/HL as scratch: exx parks the loop state
	;; in the alternate set around the call.  exx does not affect flags, so
	;; the returned Z survives.
	ld a,b
	and 31
	ld (rd_col),a			; col = L0 & 31 (rd_row is set per row)
	exx
	call rd_is_covered		; Z = not covered
	exx
	jp z,rd_bg_cell

	;; covered cell: jsp_redraw_covered_cell clobbers every register (both
	;; sets), so the loop state waits on the stack
	push bc
	ld a,(rd_smc_attr_hi+1)		; ATTR_HI = 0x58 | (row >> 3)
	and 0x03
	ld h,a
	ld l,b				; HL = cell index = ((row >> 3) << 8) | L0
	ld (cc_cell),hl			; pass cell index to jsp_redraw_covered_cell
	ld a,(rd_row)
	ld h,a
	ld a,(rd_col)
	ld l,a				; HL = (row << 8) | col
	call _jsp_redraw_covered_cell	; __z88dk_fastcall
	pop bc

	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_spr_bits		; dirty cells left in this byte
	pop hl				; HL -> the DTT byte
	ret

;; ---- rd_is_covered -------------------------------------------------
;; Returns NZ if cell (rd_row,rd_col) lies inside some frame sprite's
;; [r0,r1] x [c0,c1] rectangle, Z otherwise.  Caller guarantees
;; _jsp_frame_count > 0.  Each jsp_sprite_frame is 16 bytes; the
;; rectangle is at offsets +0 r0, +1 c0, +2 r1, +3 c1.
;; Trashes A,BC,DE,HL.
rd_is_covered:
	ld a,(_jsp_frame_count)
	ld b,a				; B = sprite counter
	ld hl,_jsp_frame_sprites
rd_cov_loop:
	;; row >= r0 ?
	ld a,(rd_row)
	cp (hl)				; CF if row < r0
	jr c,rd_cov_skip
	;; row <= r1 ?
	inc hl
	inc hl				; HL -> r1
	cp (hl)				; A=row ; CF if row<r1, Z if row==r1
	dec hl
	dec hl				; HL -> base (dec hl does not touch flags)
	jr c,rd_cov_row_ok		; row < r1
	jr nz,rd_cov_skip		; row > r1
rd_cov_row_ok:
	;; col >= c0 ?
	inc hl				; HL -> c0
	ld a,(rd_col)
	cp (hl)				; CF if col < c0
	dec hl				; HL -> base
	jr c,rd_cov_skip
	;; col <= c1 ?
	inc hl
	inc hl
	inc hl				; HL -> c1
	ld c,(hl)
	dec hl
	dec hl
	dec hl				; HL -> base
	ld a,(rd_col)
	cp c				; CF if col<c1, Z if col==c1
	jr c,rd_cov_hit
	jr z,rd_cov_hit
	jr rd_cov_skip			; col > c1
rd_cov_hit:
	ld a,1
	or a				; NZ: covered
	ret
rd_cov_skip:
	ld de,16			; sizeof(struct jsp_sprite_frame)
	add hl,de			; next frame sprite
	djnz rd_cov_loop
	xor a				; Z: not covered
	ret

	section data_compiler
rd_ix:		dw 0
rd_row:		db 0
rd_col:		db 0
