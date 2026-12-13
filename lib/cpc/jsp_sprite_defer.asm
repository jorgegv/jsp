;; CPC jsp_sprite_defer — deferred sprite move/draw/park + DTT rect-mark (asm)
;;
;; Phase 3 (doc/CPC-TARGET-PLAN.md §2/§7): CPC Model-A port of lib/zx/
;; jsp_sprite_defer.asm.  These never touch the screen: they update the sprite
;; descriptor and OR the cell's footprint into the DTT bitmap; compositing
;; happens in jsp_redraw().
;;
;; The grid is COLS = 80 (byte model, and pixel model Mode 2), 40 (pixel
;; Mode 1) or 20 (pixel Mode 0) cells wide and 25 rows high; a DTT row is
;; ROWBYTES = 10, 5 or 3 bytes (Mode 0 pixel: 20 cells in 24 bits, 4 dead), bit
;; b of a row's byte k is column 8k+b.  mark_rect_core marks by row masks.
;; The DTT must lie inside one 256-byte page (lib/jsp_data.c checks it).
;;
;; X is 16-bit (jsp_xcoord_t) on CPC so a sprite can span the full 640px Mode-2
;; screen (80 cells); Y stays 8-bit.  c0 = xpos>>3 is a 16-bit shift (0..79, no
;; cap); xrot = xpos&7 (low byte).  (plan §3.)
;;
;; struct jsp_sprite_s (CPC layout, 14 bytes), offsets used here:
;;   +0 rows  +1 cols  +2..+3 xpos(16b)  +4 ypos  +5 flags  +12..+13 clip(w)
;;   flags bits: 0 initialized, 1 active, 2 registered
;; struct jsp_rect: +0 row  +1 col  +2 width  +3 height
;;
;; The C entry points are called from C, which uses IX as its frame pointer —
;; so every entry that clobbers IX saves and restores it.

	IFDEF JSP_TARGET_CPC

	section code_compiler

	;; Per-mode horizontal split + MONO doubling, shared with jsp_frame.asm so
	;; the cells a sprite renders into and the cells marked dirty for it agree.
	include "lib/cpc/jsp_cpc_geom.inc"

	extern _jsp_dtt
	extern _jsp_register_sprite
	IFDEF JSP_CELL_MODEL_PIXEL
	extern jsp_rowcolindex_dtt	; row-aligned DTT byte index (Model B mark)
	ENDIF

	public _jsp_dtt_mark_rect
	public _jsp_move_sprite
	public _jsp_draw_sprite
	public _jsp_sprite_park

;; ====================================================================
;; jsp_dtt_mark_rect — mark an inclusive cell rectangle dirty
;; ====================================================================
;;
;; void jsp_dtt_mark_rect( uint8_t r0, uint8_t c0, uint8_t r1, uint8_t c1 ) {
;;     uint8_t  r, c, mask;
;;     uint16_t cell, byte;
;;
;;     if ( r1 > 24 ) r1 = 24;
;;     if ( c1 > 79 ) c1 = 79;
;;     for ( r = r0; r <= r1; r++ ) {
;;         cell = (uint16_t)r * 80 + c0;
;;         byte = cell >> 3;                // = r*10 + c0/8
;;         mask = 1 << ( cell & 7 );        // one variable shift per row
;;         for ( c = c0; c <= c1; c++ ) {
;;             jsp_dtt[ byte ] |= mask;
;;             mask <<= 1;
;;             if ( mask == 0 ) { mask = 1; byte++; }
;;         }
;;     }
;; }
;;
;; Implementation note: cell&7 = c0&7 (row*80 is a multiple of 8), so the
;; bit mask is constant for every row; the row's first DTT byte is
;; r0*10 + (c0>>3).  Does not touch IX.
;;
;; void jsp_dtt_mark_rect(...) __smallc __z88dk_callee;
;; __smallc pushes left-to-right, so the stack top->down is: ret,c1,r1,c0,r0.

_jsp_dtt_mark_rect:
	pop hl
	ld (defer_ret),hl
	pop hl
	ld a,l
	ld (mr_c1),a
	pop hl
	ld a,l
	ld (mr_r1),a
	pop hl
	ld a,l
	ld (mr_c0),a
	pop hl
	ld a,l
	ld (mr_r0),a
	call mrc_vars
	ld hl,(defer_ret)
	jp (hl)

;; mrc_vars — mark_rect_core with its inputs in mr_r0/mr_c0/mr_r1/mr_c1
mrc_vars:
	ld hl,(mr_r0)			; L = r0, H = c0
	ld d,l
	ld e,h
	ld hl,(mr_r1)			; L = r1, H = c1
	ld b,l
	ld c,h
	;; falls into mark_rect_core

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
;; 0xFF << i comes from the 9-entry table mark_mask_tbl (i = 0..8).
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
	IFDEF JSP_CELL_MODEL_PIXEL
	push bc
	push de
	call jsp_rowcolindex_dtt	; HL = r0 * ROWBYTES + (c0 >> 3)
	pop de
	pop bc
	ld a,l
	add a,_jsp_dtt % 256		; (the DTT lies inside one page)
	ld d,a				; D = low byte of p
	ELSE
	ld a,d				; A = r0 (0..24)
	add a,a				; 2*r0
	ld d,a
	add a,a
	add a,a				; 8*r0
	add a,d				; 10*r0
	ld d,a				; D = r0 * ROWBYTES (0..240)
	ld a,e				; p = jsp_dtt + r0*ROWBYTES + (c0>>3)
	rrca
	rrca
	rrca
	and 0x1F
	add a,d
	add a,_jsp_dtt % 256		; (the DTT lies inside one page)
	ld d,a				; D = low byte of p
	ENDIF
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
;; mark_footprint_dirty — mark a sprite's footprint dirty (clipped)
;; ====================================================================
;;
;; static void mark_footprint_dirty( struct jsp_sprite_s *sp,
;;                                   struct jsp_rect *clip ) {
;;     uint8_t r0 = sp->ypos >> 3;
;;     uint8_t c0 = sp->xpos >> 3;
;;     uint8_t yrot = sp->ypos & 7, xrot = sp->xpos & 7;
;;     uint8_t r1 = r0 + ( yrot ? sp->rows : sp->rows - 1 );  // no extra row when aligned
;;     uint8_t c1 = c0 + sp->cols;
;;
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
;; asm entry: IX = sprite, DE = clip rect pointer (0 = no clip).
;; call/ret; preserves IX; trashes A,BC,DE,HL,IY.
mark_footprint:
	ld a,(ix+4)			; r0 = ypos >> 3   (CPC ypos @ +4, 8-bit)
	rrca
	rrca
	rrca
	and 0x1F
	ld (mr_r0),a
	;; r1 = r0 + (yrot ? rows : rows-1) — match the frame's vertical footprint
	;; (no extra bottom row when cell-aligned, see lib/cpc/jsp_frame.asm), so
	;; render-cells and dirtied-cells agree and the aligned case marks no spurious row.
	ld c,(ix+0)			; C = rows
	ld a,(ix+4)			; yrot = ypos & 7
	and 7
	jr nz,mf_vr1
	dec c				; aligned (yrot==0): rows-1
mf_vr1:
	ld a,(mr_r0)
	add a,c
	ld (mr_r1),a
	ld l,(ix+2)			; c0 = xpos >> JSP_PPB_SHIFT (xpos @ +2..+3, 16-bit)
	ld h,(ix+3)
	REPT JSP_PPB_SHIFT		; ppb=8/4/2 -> 3/2/1 shifts
	srl h
	rr l
	ENDR
	ld a,l				; no 0x1F cap (80-col grid, c0 up to 79)
	ld (mr_c0),a
	;; c1 = c0 + W, W = cols (full) or 2*cols (MONO: 1bpp col spans 2 cells).
	;; mark_rect marks the inclusive c0..c1, i.e. W+1 columns — the +1 covers
	;; the sub-cell shift spill (matches the frame's xrot footprint widening).
	ld a,(ix+1)			; cols
	REPT JSP_MONO_DBL
	add a,a
	ENDR
	ld c,a				; C = W
	ld a,(mr_c0)
	add a,c
	ld (mr_c1),a
	IFDEF JSP_CELL_MODEL_PIXEL
	;; Model B: mr_c0/mr_c1 are BYTE columns; convert to CELL columns
	;; (cell = COLBYTES bytes) so the DTT marks cells, matching the compositor's
	;; cell coverage (floor(c0/COLBYTES) .. floor(c1/COLBYTES)).  Over-marking by
	;; at most one cell (the +1 shift-spill column) is safe — it just repaints bg.
	ld a,(mr_c0)
	REPT JSP_GEOM_CELLSHIFT
	srl a
	ENDR
	ld (mr_c0),a
	ld a,(mr_c1)
	REPT JSP_GEOM_CELLSHIFT
	srl a
	ENDR
	ld (mr_c1),a
	ENDIF
	ld a,d				; clip == NULL ?
	or e
	jp z,mrc_vars		; no clip -> mark straight away
	push de
	pop iy				; IY = clip rect
	ld a,(mr_r0)			; if ( r0 < clip->row ) r0 = clip->row;
	cp (iy+0)
	jr nc,mf_r0ok
	ld a,(iy+0)
	ld (mr_r0),a
mf_r0ok:
	ld a,(mr_c0)			; if ( c0 < clip->col ) c0 = clip->col;
	cp (iy+1)
	jr nc,mf_c0ok
	ld a,(iy+1)
	ld (mr_c0),a
mf_c0ok:
	ld a,(iy+0)			; cr1 = clip->row + clip->height - 1
	add a,(iy+3)
	dec a
	ld c,a
	ld a,(mr_r1)			; if ( r1 > cr1 ) r1 = cr1;
	cp c
	jr c,mf_r1ok
	jr z,mf_r1ok
	ld a,c
	ld (mr_r1),a
mf_r1ok:
	ld a,(iy+1)			; cc1 = clip->col + clip->width - 1
	add a,(iy+2)
	dec a
	ld c,a
	ld a,(mr_c1)			; if ( c1 > cc1 ) c1 = cc1;
	cp c
	jr c,mf_c1ok
	jr z,mf_c1ok
	ld a,c
	ld (mr_c1),a
mf_c1ok:
	ld a,(mr_r0)			; if ( r0 > r1 || c0 > c1 ) return;
	ld hl,mr_r1
	cp (hl)
	jr z,mf_chkc
	jr nc,mf_empty
mf_chkc:
	ld a,(mr_c0)
	ld hl,mr_c1
	cp (hl)
	jp z,mrc_vars
	jr nc,mf_empty
	jp mrc_vars
mf_empty:
	ret

;; ====================================================================
;; jsp_move_sprite / jsp_draw_sprite — deferred reposition
;; ====================================================================
;;
;; uint8_t jsp_draw_sprite( struct jsp_sprite_s *sp, uint8_t xpos, uint8_t ypos ) {
;;     if ( !sp->flags.initialized )
;;         return sp->flags.registered;
;;     jsp_register_sprite( sp );
;;     sp->xpos = xpos;
;;     sp->ypos = ypos;
;;     sp->flags.active = 1;
;;     mark_footprint_dirty( sp, sp->clip );
;;     return sp->flags.registered;     // 0: registry full, sprite not composited
;; }
;;
;; uint8_t jsp_move_sprite( struct jsp_sprite_s *sp, uint8_t xpos, uint8_t ypos ) {
;;     if ( !sp->flags.initialized )
;;         return sp->flags.registered;
;;     jsp_register_sprite( sp );
;;     if ( sp->flags.active )
;;         mark_footprint_dirty( sp, 0 );      // old position, unclipped
;;     sp->xpos = xpos;
;;     sp->ypos = ypos;
;;     sp->flags.active = 1;
;;     mark_footprint_dirty( sp, sp->clip );   // new position, clipped
;;     return sp->flags.registered;     // 0: registry full, sprite not composited
;; }
;;
;; uint8_t jsp_move_sprite(...) __smallc __z88dk_callee;  (jsp_draw_sprite too)
;; __smallc stack top->down: ret, ypos, xpos, sp.
;; Returns L = sp->flags.registered (bit 2 of flags): nonzero if the sprite
;; is in the registry, 0 if the registry was full.  For a sprite that is not
;; initialized nothing is done and the value is undefined (whatever bit 2 holds).

_jsp_move_sprite:
	pop hl
	ld (defer_ret),hl
	pop hl
	ld a,l
	ld (defer_ypos),a
	pop hl
	ld (defer_xpos),hl		; 16-bit xpos
	pop hl
	ld (defer_sp),hl
	push ix				; preserve caller's SDCC frame pointer
	ld a,1
	ld (defer_ismove),a
	jr defer_body

_jsp_draw_sprite:
	pop hl
	ld (defer_ret),hl
	pop hl
	ld a,l
	ld (defer_ypos),a
	pop hl
	ld (defer_xpos),hl		; 16-bit xpos
	pop hl
	ld (defer_sp),hl
	push ix				; preserve caller's SDCC frame pointer
	xor a
	ld (defer_ismove),a

defer_body:
	ld ix,(defer_sp)
	bit 0,(ix+5)			; initialized?  (CPC flags @ +5)
	jr z,defer_done
	ld hl,(defer_sp)		; jsp_register_sprite(sp)
	call _jsp_register_sprite	; C (__z88dk_fastcall); preserves IX
	ld a,(defer_ismove)
	or a
	jr z,defer_reposition		; draw: no old footprint
	bit 1,(ix+5)			; move: mark OLD footprint if active
	jr z,defer_reposition
	ld de,0				; clip = NULL (old position unclipped)
	call mark_footprint
defer_reposition:
	ld hl,(defer_xpos)		; sp->xpos = xpos (16-bit @ +2..+3)
	ld (ix+2),l
	ld (ix+3),h
	ld a,(defer_ypos)		; sp->ypos = ypos (8-bit @ +4)
	ld (ix+4),a
	set 1,(ix+5)			; sp->flags.active = 1
	ld e,(ix+12)			; DE = sp->clip (CPC clip @ +12..+13)
	ld d,(ix+13)
	call mark_footprint		; mark NEW footprint (clipped)
defer_done:
	ld a,(ix+5)			; return sp->flags.registered (bit 2)
	and 4
	pop ix				; restore caller's frame pointer
	ld hl,(defer_ret)
	push hl
	ld l,a				; L = 0: sprite not in the registry
	ret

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
	push ix				; preserve caller's frame pointer
	push hl
	pop ix				; IX = sprite
	bit 1,(ix+5)			; active?  (CPC flags @ +5)
	jr z,park_done
	ld de,0				; clip = NULL
	call mark_footprint
park_done:
	res 1,(ix+5)			; sp->flags.active = 0
	pop ix
	ret

	section data_compiler
defer_ret:	dw 0
defer_sp:	dw 0
defer_xpos:	dw 0		; 16-bit X (CPC)
defer_ypos:	db 0
defer_ismove:	db 0
mr_r0:		db 0
mr_c0:		db 0
mr_r1:		db 0
mr_c1:		db 0

	ENDIF			; JSP_TARGET_CPC
