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
;;   - covered by a sprite -> hand the cell to the C helper
;;     jsp_redraw_covered_cell(), which composites and draws it
;;
;; One store per cell => flicker-free.  See jsp_composite.c / ENGINE.md.
;;
;; All loop state lives in memory, so the C calls (which trash the
;; registers) are harmless; nothing relies on IX/IY here.
;;
;; Per-cell dispatch is kept lean: the per-bit mask is rotated (not
;; recomputed with a shift loop), and the cell index / column are
;; running counters advanced once per bit instead of recomputed.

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
	push ix				; jsp_redraw_covered_cell clobbers IX;
					; preserve the C caller's frame pointer
	call _jsp_redraw_begin		; fill jsp_frame_sprites[], set _jsp_frame_count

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
	pop ix				; restore the C caller's frame pointer
	ret

;; ---- dirty row: its 4 groups of 8 cells ----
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
	push hl				; DTT pointer: the cell code destroys every register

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
	sub RD_DTT_LO + 3
	ld (rd_g),a			; g = 4 * row: the row's first group
	rrca
	rrca
	ld (rd_row),a			; row (in memory for rd_is_covered)

;; ---- per-group loop: the 4 groups of 8 cells of a dirty row ----
;; The per-bit loop holds its state in the MAIN register set:
;;   B = bit counter (8 -> 0, djnz)   C = dtt byte (rrc per bit, CY=dirty)
;;   D = ftt byte (rrc per bit, CY=fg) HL = cell index (inc per bit)
;; row is row-constant in memory; col = cell & 31.  The background path
;; and rd_is_covered would clobber these MAIN registers, so they exx to
;; PARK the loop state in the alternate set while they run, then exx back.
;; The rare sprite-covered path spills to memory around the C helper instead.
rd_group:
	ld a,(rd_g)
	ld e,a
	ld d,0				; DE = g

	ld hl,_jsp_dtt
	add hl,de
	ld a,(hl)			; A = jsp_dtt[g]
	or a
	jp z,rd_group_next		; clean group: skip fast
	ld (hl),0			; consumed: the DTT is cleared as it is walked

	ld c,a				; C = dtt (rrc per bit, CY = dirty)
	ld hl,_jsp_ftt
	add hl,de
	ld a,(hl)
	ld d,a				; D = ftt (rrc per bit, CY = foreground)

	;; cellbase = g << 3  (HL = cell index, inc per bit)
	ld a,(rd_g)
	ld l,a
	ld h,0
	add hl,hl
	add hl,hl
	add hl,hl			; HL = cellbase

	ld b,8				; B = bit counter

;; ---- per-bit loop: 8 cells in the group (loop state in MAIN) ----
;; The hot loop is kept tight: the common clean/advance path falls
;; straight through to rd_advance so the djnz back-branch stays in JR
;; range.  Dirty-cell handling (foreground/covered/background) is
;; out-of-line below the ret, reached by long jp.
rd_bit_loop:
	rrc d				; CY = ftt bit (foreground?)
	sbc a,a				; A = 0xFF if fg else 0x00
	rrc c				; CY = dtt bit (dirty?)
	jp c,rd_dirty			; dirty cell -> out-of-line handler

rd_advance:				; loop state in MAIN
	inc hl				; cell++
	djnz rd_bit_loop		; in JR range: rd_bit_loop is just above
	;; fall through to rd_group_next

rd_group_next:
	ld a,(rd_g)
	inc a
	ld (rd_g),a
	and 3
	jp nz,rd_group			; next group of the same row
	pop hl				; HL -> the row's last DTT byte
	jp rd_walk_next

;; ---- dirty cell (out-of-line; loop state in MAIN) ------------------
rd_dirty:
	or a				; A==0xFF -> foreground cell?
	jp nz,rd_bg_cell		; foreground -> background path

	;; any active sprite at all?
	ld a,(_jsp_frame_count)
	or a
	jp z,rd_bg_cell

	;; is this cell inside some sprite's footprint rectangle?
	;; rd_is_covered uses A/BC/DE/HL as scratch — those are our live loop
	;; registers, so exx to park the loop state in the alternate set around
	;; the call (the alternate set is untouched while MAIN is active).  exx
	;; does not affect flags, so the returned Z survives.
	ld a,l				; col = cell & 31 -> rd_col
	and 31
	ld (rd_col),a			; (rd_row already set per group)
	exx				; park loop state in alt set
	call rd_is_covered		; Z = not covered
	exx				; restore loop state to MAIN
	jp z,rd_bg_cell

	;; covered cell: spill loop state to memory, composite via the C helper,
	;; reload (the C helper clobbers all registers).
	ld (rd_cell),hl			; spill cell
	ld (cc_cell),hl			; pass cell index to jsp_redraw_covered_cell
	ld a,c
	ld (rd_dtt),a			; spill (rotated) dtt
	ld a,d
	ld (rd_ftt),a			; spill (rotated) ftt
	ld a,b
	ld (rd_bitc),a			; spill bit counter
	ld a,(rd_row)
	ld h,a
	ld a,(rd_col)
	ld l,a				; HL = (row << 8) | col
	call _jsp_redraw_covered_cell	; __z88dk_fastcall (clobbers MAIN; reloaded below)
	ld a,(rd_bitc)
	ld b,a
	ld a,(rd_dtt)
	ld c,a
	ld a,(rd_ftt)
	ld d,a
	ld hl,(rd_cell)
	jp rd_advance

;; ---- background-only cell: BTT tile + BAT attribute, straight to the screen ----
;; Self-modifying code (section smc_user): the four row-dependent address
;; high bytes are operands patched by rd_walk_dirty, each with one store.
;;
;;     tile = jsp_btt[ cell ];                       // BTT entry: BTT_HI, 2 * L0
;;     for ( n = 0; n < 8; n++ )
;;         screen[ ( SCR_HI + n ) << 8 | L0 ] = tile[ n ];
;;     attr_ram[ ATTR_HI << 8 | L0 ] = jsp_bat[ cell ];   // BAT_HI, L0 + RD_BAT_LO
;;
;; The cell itself uses A, DE and HL only; B = L0 on entry and stays.
	section smc_user
rd_bg_cell:				; loop state ACTIVE in MAIN, HL = cell
	ld a,l				; low byte of the cell index = L0
	exx				; park loop state in alt set; MAIN = scratch
	ld b,a				; B = L0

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

	exx				; restore loop state to MAIN
	jp rd_advance

	section code_compiler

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
rd_g:		db 0
rd_row:		db 0
rd_col:		db 0
rd_dtt:		db 0
rd_ftt:		db 0
rd_bitc:	db 0
rd_cell:	dw 0
