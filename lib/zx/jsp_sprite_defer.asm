;; jsp_sprite_defer — deferred sprite move/draw/park + DTT rect-mark (asm)
;;
;; Task 4.1: assembly rewrite of the deferred-operation hot path, formerly
;; the C jsp_dtt_mark_rect / mark_footprint_dirty / jsp_move_sprite /
;; jsp_draw_sprite / jsp_sprite_park in lib/jsp_sprite_c.c.  These never
;; touch the screen: they update the sprite descriptor and OR the cell's
;; footprint into the DTT bitmap; compositing happens in jsp_redraw().
;;
;; A C reference of what each routine computes is kept as a comment block
;; above its assembly (per the CLAUDE.md conversion guideline).
;;
;; struct jsp_sprite_s (13 bytes), offsets used here:
;;   +0 rows  +1 cols  +2 xpos  +3 ypos  +4 flags  +11 clip(w)
;;   flags bits: 0 initialized, 1 active, 2 registered
;; struct jsp_rect: +0 row  +1 col  +2 width  +3 height
;;
;; Everything here works in A, BC, DE and HL and has no memory variables:
;; this code never touches IX (the frame pointer of the C callers), IY, the
;; alternate registers or AF'.  Its only outside call is the C function
;; jsp_register_sprite, which preserves IX and destroys A, BC, DE, HL, IY.

	section code_compiler

	extern _jsp_dtt
	extern _jsp_register_sprite

	public _jsp_dtt_mark_rect
	public _jsp_move_sprite
	public _jsp_draw_sprite
	public _jsp_sprite_park

;; ====================================================================
;; jsp_dtt_mark_rect — mark an inclusive cell rectangle dirty
;; ====================================================================
;;
;; The set of cells it marks:
;;
;; void jsp_dtt_mark_rect( uint8_t r0, uint8_t c0, uint8_t r1, uint8_t c1 ) {
;;     uint8_t  r, c, mask;
;;     uint16_t cell, byte;
;;
;;     if ( r1 > 23 ) r1 = 23;
;;     if ( c1 > 31 ) c1 = 31;
;;     for ( r = r0; r <= r1; r++ ) {
;;         cell = (uint16_t)r * 32 + c0;
;;         byte = cell >> 3;
;;         mask = 1 << ( cell & 7 );        // one variable shift per row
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
;;     uint8_t c0 = sp->xpos >> 3;
;;     uint8_t yrot = sp->ypos & 7;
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
;; The assembly has no 'footprint outside the clip' test of its own:
;; mark_rect_core only lowers r1 and c1 before its own empty tests, so a
;; rectangle that is empty here is still empty there, and marks nothing.
;;
;; asm entry mark_fp: B = sp->rows, C = sp->cols, D = ypos, E = xpos (the
;; position is a parameter: it is not read from the sprite), HL = clip rect
;; pointer (0 = no clip).  call/ret; trashes A,BC,DE,HL.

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
mf_rows:				; see lib/zx/jsp_frame.asm)
	and 0x1F
	ld d,a				; D = r0 = ypos >> 3
	add a,b
	ld b,a				; B = r1 = r0 + ( yrot ? rows : rows - 1 )
	ld a,e
	rrca
	rrca
	rrca
	and 0x1F
	ld e,a				; E = c0 = xpos >> 3
	add a,c
	ld c,a				; C = c1 = c0 + cols
	ld a,h				; clip == NULL ?
	or l
	jr nz,mf_clip
	;; no clip: falls into mark_rect_core

;; mark_rect_core — mark the cells of rows r0..r1, columns c0..c1, after
;; r1 is clamped to 23 and c1 to 31; an empty rectangle marks nothing.
;; In: D = r0, E = c0, B = r1, C = c1.  call/ret; trashes A,BC,DE,HL.
;;
;; It marks by row masks.  A DTT row is 4 bytes (bit b of byte k = column
;; 8k+b), and the column span c0..c1 is the same in every row, so its byte
;; masks are derived once and ORed into rows r0..r1:
;;
;;     if ( c1 > 31 ) c1 = 31;                  // BEFORE any mask is built: a span
;;     if ( c1 < c0 ) return;                   // past column 31 would reach the
;;     if ( r1 > 23 ) r1 = 23;                  // next row's first byte and, in
;;     if ( r1 < r0 ) return;                   // row 23, the first byte of the BTT
;;     p     = &jsp_dtt[ r0 * 4 + ( c0 >> 3 ) ];   // first byte of the first row
;;     first = c0 & 7;                          // first bit in that byte
;;     last  = first + ( c1 - c0 );             // last bit, counted from its bit 0
;;     n     = last >> 3;                       // bytes after the first one: 0..3
;;     m0    = 0xFF << first;                   // mask of the first byte
;;     m1    = ~( 0xFF << ( ( last & 7 ) + 1 ) );  // mask of the last byte
;;     if ( n == 0 ) m0 &= m1;                  // (asm: m0 ^ ( 0xFF << ( last + 1 ) ))
;;     for ( r = r0; r <= r1; r++, p += 4 ) {
;;         p[ 0 ] |= m0;
;;         for ( k = 1; k < n; k++ ) p[ k ] = 0xFF;
;;         if ( n ) p[ n ] |= m1;
;;     }
;;
;; 0xFF << i comes from the 9-entry table mark_mask_tbl (i = 0..8).  The DTT
;; pointer is stepped inside a row with INC L: the 96-byte DTT lies inside
;; one page in both JSP data layouts (0x..A0-0x..FF).
mark_rect_core:
	ld a,c				; if ( c1 > 31 ) c1 = 31;
	cp 32
	jr c,mrc_c1ok
	ld a,31
mrc_c1ok:
	sub e
	ret c				; c1 < c0 -> empty
	ld c,a				; C = c1 - c0
	ld a,b				; if ( r1 > 23 ) r1 = 23;
	cp 24
	jr c,mrc_r1ok
	ld a,23
mrc_r1ok:
	sub d
	ret c				; r1 < r0 -> empty
	inc a
	ld b,a				; B = rows to mark = r1 - r0 + 1
	ld a,e				; p = jsp_dtt + r0*4 + (c0>>3)
	rrca
	rrca
	rrca
	and 3
	add a,d
	add a,d
	add a,d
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
	ld de,4
mrc_one:
	ld a,(hl)
	or c
	ld (hl),a
	add hl,de			; next char row = +4 DTT bytes
	djnz mrc_one
	ret

	;; ---- two to four DTT bytes per row
mrc_wide:
	ld c,a				; C = last (8..31)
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
	and 3				; n = last >> 3 (1..3)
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
	inc l
	inc l
	inc l				; next char row
	djnz mrc_two
	ret
mrc_wrow:				; n == 2 or 3: three or four bytes per row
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
	ld a,3
	sub c
	add a,l
	ld l,a				; next char row: p + 4
	djnz mrc_wrow
	ret

;; 0xFF << i, i = 0..8
mark_mask_tbl:
	defb 0xFF,0xFE,0xFC,0xF8,0xF0,0xE0,0xC0,0x80,0x00

;; ====================================================================
;; jsp_move_sprite / jsp_draw_sprite — deferred reposition
;; ====================================================================
;;
;; uint8_t jsp_draw_sprite( struct jsp_sprite_s *sp, uint8_t xpos, uint8_t ypos ) {
;;     if ( !sp->flags.initialized )
;;         return sp->flags.registered;
;;     if ( !sp->flags.registered )         // (jsp_register_sprite() tests it too:
;;         jsp_register_sprite( sp );       //  the call is skipped, nothing else)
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
;;     if ( !sp->flags.registered )
;;         jsp_register_sprite( sp );
;;     same = 0;
;;     if ( sp->flags.active ) {
;;         mark_footprint_dirty( sp, 0 );      // old position, unclipped
;;         same = ( xpos >> 3 ) == ( sp->xpos >> 3 ) &&
;;                ( ypos >> 3 ) == ( sp->ypos >> 3 ) &&
;;                ( ( ypos & 7 ) != 0 ) == ( ( sp->ypos & 7 ) != 0 );
;;     }
;;     sp->xpos = xpos;
;;     sp->ypos = ypos;
;;     sp->flags.active = 1;
;;     if ( !same )
;;         mark_footprint_dirty( sp, sp->clip );   // new position, clipped
;;     return sp->flags.registered;     // 0: registry full, sprite not composited
;; }
;;
;; 'same': the footprint depends on the position only through xpos >> 3,
;; ypos >> 3 and ( ypos & 7 ) != 0, so the old mark, which is unclipped,
;; already holds every cell that the clipped new mark would set.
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
	xor a				; A = 0: there is no old footprint to mark
	jr defer_common
_jsp_move_sprite:
	ld a,2				; A = the 'active' flag: mark the old footprint if set
defer_common:
	pop hl				; return address
	pop bc				; C = ypos
	pop de				; E = xpos
	ld d,c				; D = ypos
	ex (sp),hl			; HL = sp; the return address goes back on the stack
	ld b,(hl)			; B = sp->rows
	inc hl
	ld c,(hl)			; C = sp->cols
	inc hl
	inc hl
	inc hl				; HL = &sp->flags
	bit 0,(hl)			; if ( !sp->flags.initialized )
	jr z,defer_return		;     return sp->flags.registered;
	bit 2,(hl)			; if ( !sp->flags.registered )
	call z,defer_register		;     jsp_register_sprite( sp );
	and (hl)			; a move of an active sprite ?
	jr z,defer_place		; no: there is only the new footprint
	dec hl
	dec hl				; HL = &sp->xpos
	ld a,e
	ld e,(hl)			; E = old xpos
	ld (hl),a			; sp->xpos = xpos
	xor e
	and 0xF8			; NZ: xpos >> 3 changes
	inc hl				; (INC HL and LD keep the flags)
	ld a,d
	ld d,(hl)			; D = old ypos
	ld (hl),a			; sp->ypos = ypos
	jr nz,defer_two
	xor d
	and 0xF8
	jr nz,defer_two			; ypos >> 3 changes
	dec d				; with the same ypos >> 3, ( ypos & 7 ) != 0
	ld a,(hl)			; changes if and only if ( ypos - 1 ) >> 3 does
	dec a
	xor d
	inc d
	and 0xF8
	jr nz,defer_two
	inc hl				; same footprint: mark it once, unclipped
	push hl				; (&sp->flags, for the return value)
	ld hl,0
	jr defer_mark
defer_two:
	inc hl				; HL = &sp->flags
	push hl
	push bc
	ld hl,0				; clip = NULL (old position unclipped)
	call mark_fp			; mark the OLD footprint
	pop bc				; B = rows, C = cols
	pop hl
	push hl				; HL = &sp->flags
	dec hl
	ld d,(hl)			; D = ypos
	dec hl
	ld e,(hl)			; E = xpos
defer_new:				; HL = &sp->xpos, &sp->flags on the stack
	ld a,l
	add a,9
	ld l,a
	jr nc,defer_clip
	inc h
defer_clip:				; HL = &sp->clip
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = sp->clip
defer_mark:
	call mark_fp			; mark the NEW footprint (clipped), or the only one
	pop hl				; HL = &sp->flags
defer_return:
	ld a,(hl)			; return sp->flags.registered (bit 2)
	and 4
	ld l,a				; L = 0: sprite not in the registry
	ret

defer_place:				; a draw, or a move of a sprite that is not active
	set 1,(hl)			; sp->flags.active = 1
	push hl
	dec hl
	ld (hl),d			; sp->ypos = ypos
	dec hl
	ld (hl),e			; sp->xpos = xpos
	jr defer_new

;; jsp_register_sprite( sp ) with the registers of defer_common kept: the C
;; function destroys A, BC, DE, HL and IY (it preserves IX only).
;; In: HL = &sp->flags.  Preserves AF, BC, DE, HL.
defer_register:
	push af
	push bc
	push de
	push hl
	dec hl
	dec hl
	dec hl
	dec hl				; HL = sp
	call _jsp_register_sprite	; C (__z88dk_fastcall)
	pop hl
	pop de
	pop bc
	pop af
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
	ld b,(hl)			; B = sp->rows
	inc hl
	ld c,(hl)			; C = sp->cols
	inc hl
	ld e,(hl)			; E = sp->xpos
	inc hl
	ld d,(hl)			; D = sp->ypos
	inc hl				; HL = &sp->flags
	bit 1,(hl)			; active?
	ret z
	res 1,(hl)			; sp->flags.active = 0
	ld hl,0				; clip = NULL
	jp mark_fp
