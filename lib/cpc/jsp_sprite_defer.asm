;; CPC jsp_sprite_defer — deferred sprite move/draw/park + DTT rect-mark (asm)
;;
;; CPC port of lib/zx/jsp_sprite_defer.asm.  These never touch the screen: they
;; update the sprite descriptor and OR the cell's footprint into the DTT bitmap;
;; compositing happens in jsp_redraw().
;;
;; Differences from the ZX version are the grid and the X coordinate:
;;   - the grid is COLS = 80 (byte model, and pixel model Mode 2), 40 (pixel
;;     Mode 1) or 20 (pixel Mode 0) cells wide and 25 rows high; a DTT row is
;;     ROWBYTES = 10, 5 or 3 bytes (Mode 0 pixel: 20 cells in 24 bits, 4 dead),
;;     bit b of a row's byte k is column 8k+b
;;   - X is 16-bit (jsp_xcoord_t); a sprite's first byte column is the LOW BYTE
;;     of xpos >> PPB_SHIFT (ppb = 8/4/2 pixels per byte in Mode 2/1/0), so a
;;     position past column 255 wraps, as it always has
;;   - MONO doubles the footprint width (a 1bpp column spans 2 Mode-1 cells)
;;   - pixel model: the byte columns of the footprint are converted to cells
;;     (>> CELLSHIFT) before the clip
;;
;; struct jsp_sprite_s (CPC layout, 14 bytes), offsets used here:
;;   +0 rows  +1 cols  +2..+3 xpos(16b)  +4 ypos  +5 flags  +12..+13 clip(w)
;;   flags bits: 0 initialized, 1 active, 2 registered
;; struct jsp_rect: +0 row  +1 col  +2 width  +3 height
;;
;; Everything here works in A, BC, DE and HL and has no memory variables: this
;; code never touches IX (the frame pointer of the C callers), IY, the
;; alternate registers or AF'.  Its only outside call is the C function
;; jsp_register_sprite, which preserves IX and destroys A, BC, DE, HL, IY.
;;
;; The DTT must lie inside one 256-byte page (lib/jsp_data.c checks it): the
;; marking steps its pointer inside a row with INC L.

	IFDEF JSP_TARGET_CPC

	section code_compiler

	;; Per-mode horizontal split + MONO doubling, shared with jsp_frame.asm so
	;; the cells a sprite renders into and the cells marked dirty for it agree.
	include "lib/cpc/jsp_cpc_geom.inc"

	extern _jsp_dtt
	extern _jsp_register_sprite

	public _jsp_dtt_mark_rect
	public _jsp_move_sprite
	public _jsp_draw_sprite
	IFDEF JSP_LONE_SPRITES
	public _jsp_sprite_flush
	ENDIF
	public _jsp_sprite_park

;; xpos bits that make the first byte column (low byte of xpos >> PPB_SHIFT)
	defc XB_MASK = ( 0xFF << JSP_PPB_SHIFT )
;; xpos bits that make the first cell column: in the pixel model the byte
;; column's low CELLSHIFT bits (xpos bits PPB_SHIFT..2) are not part of it
;; (XSUB_MASK: those low bits, xpos bits PPB_SHIFT..2; 0 where a cell is a byte)
	IFDEF JSP_CELL_MODEL_PIXEL
	defc XC_MASK = XB_MASK & 0xFFF8
	defc XSUB_MASK = XB_MASK & 0x07
	ELSE
	defc XC_MASK = XB_MASK
	defc XSUB_MASK = 0
	ENDIF
;; The single mark of an unchanged footprint (move, T13b) is left out where a
;; cell is 2 pixels wide (byte model, Mode 0): there a sprite moving 2 pixels
;; or more per frame never keeps its footprint, and the test only costs time
;; and bytes (measured: +340 T per benchmark iteration, +55 bytes)
	IFDEF JSP_CELL_MODEL_PIXEL
	defc DEFER_SAME = 1
	ELSE
	defc DEFER_SAME = JSP_PPB_SHIFT > 1
	ENDIF

;; ====================================================================
;; jsp_dtt_mark_rect — mark an inclusive cell rectangle dirty
;; ====================================================================
;;
;; The set of cells it marks:
;;
;; void jsp_dtt_mark_rect( uint8_t r0, uint8_t c0, uint8_t r1, uint8_t c1 ) {
;;     uint8_t  r, c, mask;
;;     uint16_t byte;
;;
;;     if ( r1 > 24 ) r1 = 24;
;;     if ( c1 > COLS - 1 ) c1 = COLS - 1;
;;     for ( r = r0; r <= r1; r++ ) {
;;         byte = r * ROWBYTES + ( c0 >> 3 );
;;         mask = 1 << ( c0 & 7 );
;;         for ( c = c0; c <= c1; c++ ) {
;;             jsp_dtt[ byte ] |= mask;
;;             mask <<= 1;
;;             if ( mask == 0 ) { mask = 1; byte++; }
;;         }
;;     }
;; }
;;
;; The marking is done by mark_rect_core (further down), by row masks.
;;
;; void jsp_dtt_mark_rect(...) __smallc __z88dk_callee;
;; __smallc pushes left-to-right, so the stack top->down is: ret,c1,r1,c0,r0.
;; Only the low byte of each argument is used (the high byte is garbage).

_jsp_dtt_mark_rect:
	pop hl				; return address
	pop bc				; C = c1
	pop de				; E = r1
	ld b,e				; B = r1
	pop de				; E = c0
	ex (sp),hl			; L = r0; the return address goes back on the stack
	ld d,l				; D = r0
	jr mark_rect_core

;; ====================================================================
;; mark_footprint_dirty — mark a sprite's footprint dirty (clipped)
;; ====================================================================
;;
;; static void mark_footprint_dirty( struct jsp_sprite_s *sp,
;;                                   struct jsp_rect *clip ) {
;;     uint8_t r0 = sp->ypos >> 3;
;;     uint8_t c0 = sp->xpos >> PPB_SHIFT;  // low byte: byte column
;;     uint8_t yrot = sp->ypos & 7;
;;     uint8_t r1 = r0 + ( yrot ? sp->rows : sp->rows - 1 );  // no extra row when aligned
;;     uint8_t c1 = c0 + ( sp->cols << MONO_DBL );   // +1 column: the shift spill
;;
;;     c0 >>= CELLSHIFT;                    // pixel model: byte column -> cell
;;     c1 >>= CELLSHIFT;                    // (0 in the byte model)
;;     if ( clip ) {
;;         uint8_t cr1 = clip->row + clip->height - 1;
;;         uint8_t cc1 = clip->col + clip->width  - 1;
;;         if ( r0 < clip->row ) r0 = clip->row;
;;         if ( c0 < clip->col ) c0 = clip->col;
;;         if ( r1 > cr1 )       r1 = cr1;
;;         if ( c1 > cc1 )       c1 = cc1;
;;         if ( r0 > r1 || c0 > c1 )
;;             return;                      // footprint outside the clip
;;     }
;;     jsp_dtt_mark_rect( r0, c0, r1, c1 );
;; }
;;
;; The assembly has no 'footprint outside the clip' test of its own:
;; mark_rect_core only lowers r1 and c1 before its own empty tests, so a
;; rectangle that is empty here is still empty there, and marks nothing.
;;
;; asm entry mark_fp: B = sp->rows, C = sp->cols, D = ypos, E = first byte
;; column (low byte of xpos >> PPB_SHIFT; the position is a parameter: it is
;; not read from the sprite), HL = clip rect pointer (0 = no clip).
;; call/ret; trashes A,BC,DE,HL.

mf_clip:				; HL = clip; D = r0, E = c0, B = r1, C = c1
	ld a,(hl)			; if ( r0 < clip->row ) r0 = clip->row;
	cp d
	jr c,mf_r0ok
	ld d,a
mf_r0ok:
	inc hl
	inc hl
	inc hl
	add a,(hl)			; cr1 = clip->row + clip->height - 1
	dec a
	cp b				; if ( r1 > cr1 ) r1 = cr1;
	jr nc,mf_r1ok
	ld b,a
mf_r1ok:
	dec hl
	dec hl
	ld a,(hl)			; if ( c0 < clip->col ) c0 = clip->col;
	cp e
	jr c,mf_c0ok
	ld e,a
mf_c0ok:
	inc hl
	add a,(hl)			; cc1 = clip->col + clip->width - 1
	dec a
	cp c				; if ( c1 > cc1 ) c1 = cc1;
	jr nc,mark_rect_core
	ld c,a
	jr mark_rect_core

mark_fp:
	ld a,d				; A = ( yrot << 5 ) | ( ypos >> 3 )
	rrca
	rrca
	rrca
	cp 0x20				; yrot == 0 ?
	jr nc,mf_rows
	dec b				; aligned: rows - 1 (no extra bottom row,
mf_rows:				; see lib/cpc/jsp_frame.asm)
	and 0x1F
	ld d,a				; D = r0 = ypos >> 3
	add a,b
	ld b,a				; B = r1 = r0 + ( yrot ? rows : rows - 1 )
	ld a,c
	REPT JSP_MONO_DBL
	add a,a				; MONO: a 1bpp column spans 2 cells
	ENDR
	add a,e				; c1 = c0 + W (byte columns)
	IF JSP_GEOM_CELLSHIFT
	REPT JSP_GEOM_CELLSHIFT
	srl a
	ENDR
	ld c,a				; C = c1 cell
	ld a,e
	REPT JSP_GEOM_CELLSHIFT
	srl a
	ENDR
	ld e,a				; E = c0 cell
	ELSE
	ld c,a				; C = c1
	ENDIF
	ld a,h				; clip == NULL ?
	or l
	jr nz,mf_clip
	;; no clip: falls into mark_rect_core

;; mark_rect_core — mark the cells of rows r0..r1, columns c0..c1, after
;; r1 is clamped to 24 and c1 to COLS-1; an empty rectangle marks nothing.
;; In: D = r0, E = c0, B = r1, C = c1.  call/ret; trashes A,BC,DE,HL.
;;
;; It marks by row masks.  A DTT row is ROWBYTES bytes (bit b of byte k =
;; column 8k+b), and the column span c0..c1 is the same in every row, so its
;; byte masks are derived once and ORed into rows r0..r1:
;;
;;     if ( c1 > COLS - 1 ) c1 = COLS - 1;      // BEFORE any mask is built: a span
;;     if ( c1 < c0 ) return;                   // past the last column would reach
;;     if ( r1 > 24 ) r1 = 24;                  // the next row's first byte (or a
;;     if ( r1 < r0 ) return;                   // dead bit of the Mode 0 pixel row)
;;     p     = &jsp_dtt[ r0 * ROWBYTES + ( c0 >> 3 ) ];  // first byte of the first row
;;     first = c0 & 7;                          // first bit in that byte
;;     last  = first + ( c1 - c0 );             // last bit, counted from its bit 0
;;     n     = last >> 3;                       // bytes after the first one: 0..9
;;     m0    = 0xFF << first;                   // mask of the first byte
;;     m1    = ~( 0xFF << ( ( last & 7 ) + 1 ) );  // mask of the last byte
;;     if ( n == 0 ) m0 &= m1;                  // (asm: m0 ^ ( 0xFF << ( last + 1 ) ))
;;     for ( r = r0; r <= r1; r++, p += ROWBYTES ) {
;;         p[ 0 ] |= m0;
;;         for ( k = 1; k < n; k++ ) p[ k ] = 0xFF;
;;         if ( n ) p[ n ] |= m1;
;;     }
;;
;; 0xFF << i comes from the 9-entry table mark_mask_tbl (i = 0..8).  The row
;; index r0 * ROWBYTES is a shift-and-add (no repeated addition).
mark_rect_core:
	ld a,c				; if ( c1 > COLS-1 ) c1 = COLS-1;
	cp JSP_GEOM_COLS
	jr c,mrc_c1ok
	ld a,JSP_GEOM_COLS-1
mrc_c1ok:
	sub e
	ret c				; c1 < c0 -> empty
	ld c,a				; C = c1 - c0
	ld a,b				; if ( r1 > 24 ) r1 = 24;
	cp 25
	jr c,mrc_r1ok
	ld a,24
mrc_r1ok:
	sub d
	ret c				; r1 < r0 -> empty
	inc a
	ld b,a				; B = rows to mark = r1 - r0 + 1
	ld a,d				; A = r0 (0..24)
	IF JSP_GEOM_DTT_ROWBYTES = 10
	add a,a				; 2*r0
	ld d,a
	add a,a
	add a,a				; 8*r0
	add a,d				; 10*r0
	ENDIF
	IF JSP_GEOM_DTT_ROWBYTES = 5
	ld d,a
	add a,a
	add a,a				; 4*r0
	add a,d				; 5*r0
	ENDIF
	IF JSP_GEOM_DTT_ROWBYTES = 3
	ld d,a
	add a,a				; 2*r0
	add a,d				; 3*r0
	ENDIF
	ld d,a				; D = r0 * ROWBYTES (0..240)
	ld a,e				; p = jsp_dtt + r0*ROWBYTES + (c0>>3)
	rrca
	rrca
	rrca
	and 0x1F
	add a,d
	add a,_jsp_dtt % 256		; (the DTT lies inside one page)
	ld d,a				; D = low byte of p
	ld a,e
	and 7
	ld e,a				; E = first = c0 & 7
	add a,c				; A = last = first + (c1 - c0)
	cp 8
	jr nc,mrc_wide			; last > 7: the span leaves the first byte

	;; ---- one DTT byte per row: m0 = (0xFF << first) ^ (0xFF << (last+1))
	ld a,e
	add a,mark_mask_tbl % 256
	ld l,a
	adc a,mark_mask_tbl / 256
	sub l
	ld h,a				; HL = &mark_mask_tbl[ first ]
	ld e,(hl)			; E = 0xFF << first
	ld a,c
	inc a				; (last + 1) - first = c1 - c0 + 1
	add a,l
	ld l,a
	jr nc,mrc_nocarry
	inc h
mrc_nocarry:				; HL = &mark_mask_tbl[ last + 1 ]
	ld a,(hl)
	xor e
	ld c,a				; C = m0
	ld l,d
	ld h,_jsp_dtt / 256		; HL = p
	ld de,JSP_GEOM_DTT_ROWBYTES
mrc_one:
	ld a,(hl)
	or c
	ld (hl),a
	add hl,de			; next cell row = +ROWBYTES DTT bytes
	djnz mrc_one
	ret

	;; ---- two or more DTT bytes per row
mrc_wide:
	ld c,a				; C = last (8..79)
	ld a,e
	add a,mark_mask_tbl % 256
	ld l,a
	adc a,mark_mask_tbl / 256
	sub l
	ld h,a
	ld e,(hl)			; E = m0 = 0xFF << first
	ld a,c
	and 7
	add a,(mark_mask_tbl+1) % 256
	ld l,a
	adc a,(mark_mask_tbl+1) / 256
	sub l
	ld h,a
	ld a,(hl)			; 0xFF << ((last & 7) + 1)
	cpl
	ld l,d
	ld h,_jsp_dtt / 256		; HL = p
	ld d,a				; D = m1
	ld a,c
	rrca
	rrca
	rrca
	and 0x1F			; n = last >> 3 (1..9)
	dec a
	ld c,a				; C = n - 1: the 0xFF bytes between first and last
	jr nz,mrc_wrow
mrc_two:				; n == 1: two bytes per row
	ld a,(hl)
	or e
	ld (hl),a
	inc l
	ld a,(hl)
	or d
	ld (hl),a
	IF JSP_GEOM_DTT_ROWBYTES > 4
	ld a,l
	add a,JSP_GEOM_DTT_ROWBYTES-1
	ld l,a				; next cell row
	ELSE
	REPT JSP_GEOM_DTT_ROWBYTES-1
	inc l				; next cell row
	ENDR
	ENDIF
	djnz mrc_two
	ret
mrc_wrow:				; n >= 2: three or more bytes per row
	ld a,(hl)
	or e
	ld (hl),a
	inc l
	ld a,c
mrc_wfill:
	ld (hl),0xFF
	inc l
	dec a
	jr nz,mrc_wfill
	ld a,(hl)
	or d
	ld (hl),a
	ld a,JSP_GEOM_DTT_ROWBYTES-1
	sub c
	add a,l
	ld l,a				; next cell row: p + ROWBYTES
	djnz mrc_wrow
	ret

;; 0xFF << i, i = 0..8
mark_mask_tbl:
	defb 0xFF,0xFE,0xFC,0xF8,0xF0,0xE0,0xC0,0x80,0x00

;; ====================================================================
;; jsp_move_sprite / jsp_draw_sprite — deferred reposition
;; ====================================================================
;;
;; uint8_t jsp_draw_sprite( struct jsp_sprite_s *sp, uint16_t xpos, uint8_t ypos ) {
;;     if ( !sp->flags.initialized )
;;         return sp->flags.registered;
;;     sp->xpos = xpos;
;;     sp->ypos = ypos;
;;     sp->flags.active = 1;
;;     mark_footprint_dirty( sp, sp->clip );
;;     if ( !sp->flags.registered )         // (jsp_register_sprite() tests it too:
;;         jsp_register_sprite( sp );       //  the call is skipped, nothing else)
;;     return sp->flags.registered;     // 0: registry full, sprite not composited
;; }
;;
;; uint8_t jsp_move_sprite( struct jsp_sprite_s *sp, uint16_t xpos, uint8_t ypos ) {
;;     if ( !sp->flags.initialized )
;;         return sp->flags.registered;
;;     same = 0;
;;     if ( sp->flags.active ) {
;;         mark_footprint_dirty( sp, 0 );      // old position, unclipped
;;         same = footprint( xpos, ypos ) == footprint( sp->xpos, sp->ypos );
;;     }
;;     sp->xpos = xpos;
;;     sp->ypos = ypos;
;;     sp->flags.active = 1;
;;     if ( !same )
;;         mark_footprint_dirty( sp, sp->clip );   // new position, clipped
;;     if ( !sp->flags.registered )
;;         jsp_register_sprite( sp );
;;     return sp->flags.registered;     // 0: registry full, sprite not composited
;; }
;;
;; The registration comes last: it only sets the 'registered' flag and fills a
;; registry slot, which the marking neither reads nor changes.
;;
;; 'same': the unclipped footprint depends on the position only through
;; ypos >> 3, ( ypos & 7 ) != 0, the first cell column and the last one, so if
;; they do not change, the old mark, which is unclipped, already holds every
;; cell that the clipped new mark would set.  The test used is
;;
;;     ( ypos >> 3 ) == ( sp->ypos >> 3 ) &&
;;     ( ( ypos & 7 ) != 0 ) == ( ( sp->ypos & 7 ) != 0 ) &&
;;     ( xpos & XC_MASK ) == ( sp->xpos & XC_MASK ) &&   // same first cell column
;;     (    ( xpos & XSUB_MASK ) == ( sp->xpos & XSUB_MASK )  // same first byte column
;;       || ( ( sp->cols << MONO_DBL ) & ( COLBYTES - 1 ) ) == 0 )
;;
;; The last line is the pixel model's (Mode 1 and 0; elsewhere a cell is a
;; byte, XSUB_MASK is 0 and the line is true): with the first cell column the
;; same, the last one, ( ( c0 + W ) & 0xFF ) >> CELLSHIFT, is the same too
;; if the first byte column is, or if W is a whole number of cells.  In the
;; byte model's Mode 0 there is no test: same = 0 (DEFER_SAME).
;;
;; The assembly stores the new position before it marks the old footprint,
;; which it computes from the old position, kept in registers.
;;
;; uint8_t jsp_move_sprite(...) __smallc __z88dk_callee;  (jsp_draw_sprite too)
;; __smallc stack top->down: ret, ypos, xpos, sp.
;; Returns L = sp->flags.registered (bit 2 of flags): nonzero if the sprite
;; is in the registry, 0 if the registry was full.  For a sprite that is not
;; initialized nothing is done and the value is undefined (whatever bit 2 holds).

_jsp_draw_sprite:
	pop hl				; return address
	pop bc				; C = ypos
	pop de				; DE = xpos
	ex (sp),hl			; HL = sp; the return address goes back on the stack
	ld a,l
	add a,5
	ld l,a
	jr nc,dr_flags
	inc h
dr_flags:				; HL = &sp->flags
	bit 0,(hl)			; if ( !sp->flags.initialized )
	IFDEF JSP_LONE_SPRITES
	jr z,defer_uninit		;     return sp->flags.registered;
	bit 3,(hl)
	call nz,defer_flush		; a move not drawn yet: its marks first
	jp defer_place
	ELSE
	jp nz,defer_place		;     return sp->flags.registered;
	ENDIF
defer_uninit:				; HL = &sp->flags
	ld a,(hl)			; return sp->flags.registered (bit 2)
	and 4
	ld l,a
	ret

_jsp_move_sprite:
	pop hl				; return address
	pop bc				; C = ypos
	pop de				; DE = xpos
	ex (sp),hl			; HL = sp; the return address goes back on the stack
	ld a,l
	add a,5
	ld l,a
	jr nc,mv_flags
	inc h
mv_flags:				; HL = &sp->flags
	bit 0,(hl)			; if ( !sp->flags.initialized )
	jr z,defer_uninit		;     return sp->flags.registered;
	bit 1,(hl)			; a move of an active sprite ?
	jp z,defer_place		; no: there is only the new footprint
	IFDEF JSP_LONE_SPRITES
	;; no marks now: the position the sprite was drawn at is kept, for
	;; jsp_redraw (lib/cpc/jsp_lone.asm)
	bit 3,(hl)			; moved already since it was drawn?
	jr nz,mv_again
	set 3,(hl)
	push hl
	dec hl
	ld b,(hl)			; the old position: B, DE; the new one stored
	ld (hl),c
	dec hl
	ld a,(hl)
	ld (hl),d
	ld d,a
	dec hl
	ld a,(hl)
	ld (hl),e
	ld e,a
	ld a,l
	add a,12
	ld l,a
	jr nc,mv_old
	inc h
mv_old:					; HL = &sp->oldx
	ld (hl),e
	inc hl
	ld (hl),d
	inc hl
	ld (hl),b
	pop hl
	bit 2,(hl)			; registered?
	ld a,4
	jr nz,mv_ret
	call defer_flush		; no: the redraw would not see it
	jr defer_tail
mv_again:
	dec hl
	ld (hl),c
	dec hl
	ld (hl),d
	dec hl
	ld (hl),e
	ld a,4
mv_ret:
	ld l,a				; return sp->flags.registered (bit 2)
	ret

;; the marks of a move that is not drawn yet.  In: HL = &sp->flags.  Keeps
;; BC, DE, HL
defer_flush:
	push hl
	push de
	push bc
	ld de,-5
	add hl,de
	call _jsp_sprite_flush
	pop bc
	pop de
	pop hl
	ret

;; void jsp_sprite_flush( struct jsp_sprite_s *sp ) __z88dk_fastcall {
;;     if ( !sp->flags.moved ) return;
;;     sp->flags.moved = 0;
;;     mark_footprint_dirty( sp at ( oldx, oldy ), 0 );
;;     mark_footprint_dirty( sp, sp->clip );
;; }
_jsp_sprite_flush:
	push hl
	ld de,5
	add hl,de
	bit 3,(hl)
	res 3,(hl)
	ld de,9
	add hl,de			; HL = &sp->oldx (the flags of BIT: only Z is
	pop bc				; needed, and ADD HL keeps it)
	ret z
	push bc
	ld e,(hl)
	inc hl
	ld d,(hl)
	inc hl
	ld a,(hl)			; A = oldy
	pop hl
	push hl
	ld b,(hl)
	inc hl
	ld c,(hl)
	REPT JSP_PPB_SHIFT
	srl d
	rr e
	ENDR
	ld d,a
	ld hl,0
	call mark_fp
	pop hl
	;; falls into defer_new
	ELSE
	dec hl				; HL = &sp->ypos
	ld a,(hl)
	ld (hl),c			; sp->ypos = ypos
	ld b,a				; B = old ypos
	IF DEFER_SAME
	xor c
	and 0xF8
	jr nz,mv_ydiff			; ypos >> 3 changes
	dec b				; with the same ypos >> 3, ( ypos & 7 ) != 0
	ld a,c				; changes if and only if ( ypos - 1 ) >> 3 does
	dec a
	xor b
	inc b
	and 0xF8
	jr nz,mv_ydiff
	dec hl				; HL = &sp->xpos + 1
	ld a,(hl)
	ld (hl),d			; sp->xpos = xpos (high byte)
	ld d,a
	xor (hl)
	and XC_MASK / 256
	ld c,a				; C = changed bits of the first cell column (high)
	dec hl				; HL = &sp->xpos
	ld a,(hl)
	ld (hl),e			; (low byte)
	ld e,a				; DE = old xpos
	xor (hl)
	and XC_MASK % 256
	or c
	jr nz,mv_two			; the first cell column changes
	IF XSUB_MASK
	ld a,(hl)
	xor e
	and XSUB_MASK
	jr z,mv_same			; the first byte column is the same too
	dec hl
	ld a,(hl)			; A = cols
	inc hl
	REPT JSP_MONO_DBL
	add a,a
	ENDR
	and JSP_GEOM_COLBYTES-1
	jr nz,mv_two			; W is not a whole number of cells
	ENDIF
mv_same:				; same footprint: mark it once, unclipped
	REPT JSP_PPB_SHIFT
	srl d
	rr e
	ENDR				; E = old first byte column
	ld d,b				; D = old ypos
	dec hl
	ld c,(hl)			; C = cols
	dec hl
	ld b,(hl)			; B = rows; HL = sp
	push hl
	ld hl,0				; clip = NULL
	call mark_fp
	pop hl
	ld de,5
	add hl,de			; HL = &sp->flags
	jr defer_tail
	ENDIF				; DEFER_SAME

mv_ydiff:				; HL = &sp->ypos: store xpos, old one to DE
	dec hl
	ld a,(hl)
	ld (hl),d
	ld d,a
	dec hl
	ld a,(hl)
	ld (hl),e
	ld e,a				; DE = old xpos, HL = &sp->xpos
mv_two:					; B = old ypos, DE = old xpos, HL = &sp->xpos
	REPT JSP_PPB_SHIFT
	srl d
	rr e
	ENDR				; E = old first byte column
	ld d,b				; D = old ypos
	dec hl
	ld c,(hl)			; C = cols
	dec hl
	ld b,(hl)			; B = rows; HL = sp
	push hl
	ld hl,0				; clip = NULL (old position unclipped)
	call mark_fp			; mark the OLD footprint
	pop hl				; HL = sp
	;; falls into defer_new
	ENDIF				; JSP_LONE_SPRITES

;; mark the footprint at the position stored in the sprite, clipped by
;; sp->clip; then the tail.  In: HL = sp.
defer_new:
	ld b,(hl)			; B = rows
	inc hl
	ld c,(hl)			; C = cols
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = xpos
	inc hl
	REPT JSP_PPB_SHIFT
	srl d
	rr e
	ENDR				; E = first byte column
	ld d,(hl)			; D = ypos
	inc hl				; HL = &sp->flags
	push hl
	ld a,l
	add a,7
	ld l,a
	jr nc,dn_clip
	inc h
dn_clip:				; HL = &sp->clip
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = sp->clip
	call mark_fp			; mark the NEW footprint (clipped)
	pop hl				; HL = &sp->flags

defer_tail:				; HL = &sp->flags
	bit 2,(hl)			; if ( !sp->flags.registered )
	jr z,defer_register		;     jsp_register_sprite( sp );
	ld l,4				; return sp->flags.registered (bit 2)
	ret

defer_register:
	push hl
	ld de,-5
	add hl,de			; HL = sp
	call _jsp_register_sprite	; C (__z88dk_fastcall); preserves IX
	pop hl
defer_retval:				; HL = &sp->flags
	ld a,(hl)			; return sp->flags.registered (bit 2)
	and 4
	ld l,a				; L = 0: sprite not in the registry
	ret

defer_place:				; a draw, or a move of a sprite that is not active
	set 1,(hl)			; sp->flags.active = 1
	dec hl
	ld (hl),c			; sp->ypos = ypos
	dec hl
	ld (hl),d			; xpos high
	dec hl
	ld (hl),e			; sp->xpos = xpos
	dec hl
	dec hl				; HL = sp
	jr defer_new


;; ====================================================================
;; jsp_sprite_park — deactivate a sprite, mark its footprint dirty
;; ====================================================================
;;
;; void jsp_sprite_park( struct jsp_sprite_s *sp ) __z88dk_fastcall {
;;     if ( sp->flags.active )
;;         mark_footprint_dirty( sp, 0 );
;;     sp->flags.active = 0;
;; }
;;
;; __z88dk_fastcall: HL = sprite pointer.

_jsp_sprite_park:
	ld b,(hl)			; B = rows
	inc hl
	ld c,(hl)			; C = cols
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = xpos
	inc hl
	ld a,(hl)			; A = ypos
	inc hl				; HL = &sp->flags
	bit 1,(hl)			; active?
	ret z
	res 1,(hl)			; sp->flags.active = 0
	IFDEF JSP_LONE_SPRITES
	bit 3,(hl)			; a move not drawn yet: its marks (it is not
	jp nz,defer_flush		; on the screen anywhere else)
	ENDIF
	REPT JSP_PPB_SHIFT
	srl d
	rr e
	ENDR				; E = first byte column
	ld d,a				; D = ypos
	ld hl,0				; clip = NULL
	jp mark_fp

	ENDIF			; JSP_TARGET_CPC
