;; CPC jsp_frame — per-frame sprite precompute (assembly).
;;
;; CPC port of lib/zx/jsp_frame.asm.  Run once per frame at the start of
;; jsp_redraw(); for every active registered sprite with a visible cell it
;; fills one jsp_frame_sprites[] entry with the constants the row lists and
;; the covered-cell code need.
;;
;; The only per-mode difference is the horizontal coordinate split: the byte
;; column is c0 = xpos / ppb and the sub-byte phase is xrot = xpos % ppb, with
;; ppb = 8/4/2 for Mode 2/1/0 (plan §3).  That is parametrised below by
;; JSP_PPB_SHIFT (= log2(ppb): 3/2/1) and JSP_XROT_MASK (= ppb-1: 7/3/1; FAST
;; modes force 0 -> always byte-aligned).  Everything else (the rotation page
;; rottbl>>8 + 2*xrot - 2, cs 8/16, gv, rowstride and the vertical split r0 =
;; ypos>>3, yrot = ypos&7, always 8 lines/cell) is the same in every mode: the
;; in-byte shift mechanics are encoded in jsp_rottbl, not here.
;;
;; X is 16-bit (jsp_xcoord_t) on CPC: c0 = xpos>>JSP_PPB_SHIFT is a 16-bit shift
;; whose low byte is kept (no 0x1F cap); xrot = xpos & JSP_XROT_MASK.  Y stays
;; 8-bit.
;;
;; struct jsp_sprite_s (CPC layout, 14 bytes):
;;   +0 rows  +1 cols  +2..+3 xpos(16b)  +4 ypos  +5 flags  +6 pixels(w)
;;   +8 type_ptr(w)  +10 color  +11 color_mask  +12 clip(w)
;; struct jsp_rect (the clip rectangle): +0 row  +1 col  +2 width  +3 height
;;
;; A frame entry is the 16 bytes of an include/jsp.h struct jsp_sprite_frame
;; (only lib/cpc reads or writes them; the C struct gives their size), laid
;; out for the code that reads them, in the order it reads them:
;;   +0 rmin  +1 nrows      visible rows rmin .. rmin + nrows - 1
;;   +2 gv(w)               pixels - ypos * (cs >> 3): the graphic of screen
;;                          row r, sprite column 0, is gv + r * cs
;;   +4 cmin  +5 ncols      visible cell columns cmin .. cmin + ncols - 1
;;   +6 next(w)             (the row list's link, set by the redraw)
;;   +8 kind                bit 7: MASK2 / IMASK (else LOAD1); bit 6: rotated
;;                          (xrot != 0; MONO: and 2 * cols < 256, so the
;;                          column j == w is a transparent spill column)
;;   +9 rowgraph(w)         gv + row * cs: set by the redraw for its row
;;   +11 dj / c0            byte-cell model: cmin - c0, so the sprite column of
;;                          a cell is col - cmin + dj; pixel-cell model: c0,
;;                          the footprint's first byte column
;;   +12 w                  c1 - c0: the footprint's byte columns are c0 ..
;;                          c0 + w (w = cols when rotated, the right border)
;;   +13 page               rotation table page: rottbl >> 8 + 2 * xrot - 2
;;                          (not a table page when xrot == 0)
;;   +14 rowstride(w)       (uint8_t)( rows + 1 ) * cs  (8-line column pad)
;; The visible rectangle is the footprint (rows r0 .. r1, byte columns c0 ..
;; c1) cut to the clip rectangle and to the screen; a sprite with nothing
;; visible gets no entry.

	IFDEF JSP_TARGET_CPC

	section code_compiler

	extern _jsp_sprite_registry
	extern _jsp_sprite_registry_count
	extern _jsp_frame_sprites
	extern _jsp_frame_count
	extern _jsp_rottbl
	; The transparent sprite type is MASK2 normally, IMASK in _IMASK builds.
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	extern _JSP_TYPE_IMASK
	ELSE
	extern _JSP_TYPE_MASK2
	ENDIF
	extern _jsp_cc_row_active_row

	public _jsp_redraw_begin

;; Per-mode horizontal split + MONO doubling (shared with jsp_sprite_defer.asm
;; so render cells and dirtied cells agree).
	include "lib/cpc/jsp_cpc_geom.inc"

;; ====================================================================
;; jsp_redraw_begin — fill jsp_frame_sprites[] for the frame
;; ====================================================================
;;
;; void jsp_redraw_begin( void ) {
;;     uint8_t i, n = 0;
;;
;;     for ( i = 0; i < jsp_sprite_registry_count; i++ ) {
;;         struct jsp_sprite_s *sp = jsp_sprite_registry[ i ];
;;         uint8_t *fs = (uint8_t *)&jsp_frame_sprites[ n ];
;;         uint8_t xrot, yrot, ismask, cs, w;
;;         uint8_t r0, r1, c0, c1;             // footprint
;;         uint8_t vr0, vr1, vc0, vc1;         // visible rectangle
;;
;;         if ( !sp->flags.initialized || !sp->flags.active )
;;             continue;
;;
;;         r0 = sp->ypos >> 3;
;;         c0 = sp->xpos >> PPB_SHIFT;         // low byte of the 16-bit shift
;;         xrot = sp->xpos & XROT_MASK;
;;         yrot = sp->ypos & 0x07;
;;         // footprint is rows+1 / W+1 when pixel-shifted, rows / W when
;;         // aligned (the +1 covers the sub-cell shift spill into the next
;;         // cell); W = cols, 2 * cols in MONO (a 1bpp column spans 2 Mode-1
;;         // bytes).  8-bit: a footprint that wraps past 255 is empty
;;         r1 = r0 + ( yrot ? sp->rows : (uint8_t)( sp->rows - 1 ) );
;;         w  = (uint8_t)( ( MONO ? 2 : 1 ) * sp->cols ) - ( xrot ? 0 : 1 );
;;         c1 = c0 + w;
;;
;;         // visible rectangle: the footprint cut to the clip rectangle, in
;;         // the 8-bit arithmetic of the per-cell clip test it replaces (a
;;         // cell was inside iff clip->row <= row < (uint8_t)( clip->row +
;;         // clip->height ), the same for the columns), and to the screen.
;;         // Columns are cells: byte columns c0 .. c1 cover the cells
;;         // c0 >> CELLSHIFT .. c1 >> CELLSHIFT (none if c1 < c0; CELLSHIFT
;;         // is 0 in the byte-cell model)
;;         vr0 = r0; vr1 = r1;
;;         vc0 = c0 >> CELLSHIFT; vc1 = c1 >> CELLSHIFT;
;;         if ( CELLSHIFT && c1 < c0 ) continue;
;;         if ( sp->clip ) {
;;             uint8_t er = sp->clip->row + sp->clip->height;
;;             uint8_t ec = sp->clip->col + sp->clip->width;
;;             if ( er <= sp->clip->row || ec <= sp->clip->col ) continue;
;;             vr0 = max( vr0, sp->clip->row ); vr1 = min( vr1, er - 1 );
;;             vc0 = max( vc0, sp->clip->col ); vc1 = min( vc1, ec - 1 );
;;         }
;;         vr1 = min( vr1, 24 ); vc1 = min( vc1, COLS - 1 );
;;         if ( vr1 < vr0 || vc1 < vc0 )
;;             continue;                       // nothing visible: no entry
;;         n++;
;;
;;         ismask = ( sp->type_ptr == JSP_TYPE_MASK2 );    // IMASK: _IMASK
;;         cs = ( ismask && !IMASK ) ? 16 : 8;
;;         fs[ 0 ] = vr0; fs[ 1 ] = vr1 - vr0 + 1;
;;         *(uint16_t *)&fs[ 2 ] = sp->pixels - (uint16_t)sp->ypos * ( cs >> 3 );
;;         fs[ 4 ] = vc0; fs[ 5 ] = vc1 - vc0 + 1;
;;         fs[ 8 ] = ( ismask ? 0x80 : 0 ) |
;;                   ( xrot && !( MONO && sp->cols >= 128 ) ? 0x40 : 0 );
;;         fs[ 11 ] = CELLSHIFT ? c0 : (uint8_t)( vc0 - c0 );
;;         fs[ 12 ] = w;
;;         fs[ 13 ] = (uint8_t)( ( (uint16_t)jsp_rottbl >> 8 ) + 2 * xrot - 2 );
;;         *(uint16_t *)&fs[ 14 ] = (uint16_t)(uint8_t)( sp->rows + 1 ) * cs;
;;     }
;;     jsp_frame_count = n;
;;
;;     // invalidate the row-sweep set so the first covered cell rebuilds it
;;     jsp_cc_row_active_row = 0xFF;
;; }

_jsp_redraw_begin:
	push ix				; preserve the C caller's frame pointer

	xor a				; n = 0
	ld (rb_n),a

	ld a,(_jsp_sprite_registry_count)
	or a
	jp z,rb_finish			; no registered sprites
	ld (rb_count),a

	ld hl,_jsp_sprite_registry
	ld (rb_regptr),hl
	ld hl,_jsp_frame_sprites	; HL = running frame-entry write pointer

rb_loop:
	;; sp = *rb_regptr ; advance rb_regptr
	push hl				; save frame-entry pointer
	ld hl,(rb_regptr)
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = sp
	inc hl
	ld (rb_regptr),hl
	pop hl				; restore frame-entry pointer
	push de
	pop ix				; IX = sp

	;; if ( !initialized || !active ) continue;
	ld a,(ix+5)			; CPC flags @ +5
	and 0x03			; bits 0,1 = initialized, active
	cp 0x03
	jp nz,rb_skip

	ld a,(ix+4)			; r0 = ypos >> 3   (ypos 8-bit)
	rrca
	rrca
	rrca
	and 0x1F
	ld (rb_r0),a
	ld e,(ix+2)			; c0 = xpos >> JSP_PPB_SHIFT (xpos 16-bit)
	ld d,(ix+3)			; (use DE, not HL: HL is the frame write ptr)
	REPT JSP_PPB_SHIFT		; ppb=8 -> 3, ppb=4 -> 2, ppb=2 -> 1
	srl d
	rr e
	ENDR
	ld a,e				; its low byte: no cap
	ld (rb_c0),a
	ld a,(ix+2)			; xrot = xpos & JSP_XROT_MASK (low byte; FAST forces 0)
	and JSP_XROT_MASK
	ld (rb_xrot),a
	ld a,(ix+4)			; yrot = ypos & 7
	and 7
	ld (rb_yrot),a
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ld bc,_JSP_TYPE_IMASK		; ismask2 = (type_ptr == JSP_TYPE_IMASK)
	ELSE
	ld bc,_JSP_TYPE_MASK2		; ismask2 = (type_ptr == JSP_TYPE_MASK2)
	ENDIF
	ld a,(ix+8)
	cp c
	jr nz,rb_notmask
	ld a,(ix+9)
	cp b
	jr nz,rb_notmask
	ld a,1
	jr rb_setmask
rb_notmask:
	xor a
rb_setmask:
	ld (rb_ismask2),a

	;; r1 = r0 + (yrot ? rows : rows-1).  When yrot==0 the sprite is
	;; cell-aligned and spans exactly `rows` cell-rows, so the extra bottom
	;; row must NOT be composited (its lines would read past the column's
	;; 8-line trailing pad).
	ld a,(ix+0)			; rows
	ld c,a
	ld a,(rb_yrot)
	or a
	ld a,c				; A = rows (ld a,c does not affect flags)
	jr nz,rb_r1
	dec a				; aligned (yrot==0): rows-1
rb_r1:
	ld c,a
	ld a,(rb_r0)
	add a,c
	ld d,a				; D = r1
	;; w = c1 - c0 = xrot ? W : W-1.  W = cols normally; in MONO each 1bpp
	;; source column spans 2 Mode-1 screen cells, so W = 2*cols (8 bits).
	ld a,(ix+1)			; cols
	REPT JSP_MONO_DBL		; MONO: W = 2*cols (1bpp col -> 2 Mode-1 cells)
	add a,a
	ENDR
	ld c,a				; C = W
	ld a,(rb_xrot)
	or a
	ld a,c				; A = W  (does not affect flags)
	jr nz,rb_wset
	dec a				; aligned: W-1
rb_wset:
	ld (rb_w),a
	ld c,a
	ld a,(rb_c0)
	add a,c
	ld e,a				; E = c1
	call rb_visible			; the visible rectangle
	jp c,rb_skip			; nothing visible: no entry

	;; --- write the 16-byte frame entry sequentially (HL = fs) ---
	ld a,(rb_vr0)			; +0 rmin
	ld (hl),a
	inc hl
	ld c,a
	ld a,(rb_vr1)			; +1 nrows = vr1 - vr0 + 1
	sub c
	inc a
	ld (hl),a
	inc hl
	ld c,(ix+4)			; +2/3 gv = pixels - ypos*(cs>>3)
	ld b,0				; BC = ypos (cs>>3 == 1: load1 / imask)
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	; _IMASK cs=8 -> ypos (no doubling)
	ELSE
	ld a,(rb_ismask2)
	or a
	jr z,rb_gv
	sla c				; mask2: ypos * 2
	rl b
rb_gv:
	ENDIF
	ld a,(ix+6)			; pixels lo
	sub c
	ld (hl),a
	inc hl
	ld a,(ix+7)			; pixels hi - borrow
	sbc a,b
	ld (hl),a
	inc hl
	ld a,(rb_vc0)			; +4 cmin
	ld (hl),a
	inc hl
	ld c,a
	ld a,(rb_vc1)			; +5 ncols = vc1 - vc0 + 1
	sub c
	inc a
	ld (hl),a
	inc hl
	inc hl				; +6/7 next: set by the redraw
	inc hl
	ld a,(rb_ismask2)		; +8 kind: bit 7 = mask, bit 6 = rotated
	rrca				; 1 -> 0x80
	ld c,a
	ld a,(rb_xrot)
	or a
	jr z,rb_kind
	IF JSP_MONO_DBL
	bit 7,(ix+1)			; MONO: 2 * cols >= 256 has no spill column
	jr nz,rb_kind
	ENDIF
	set 6,c
rb_kind:
	ld (hl),c
	inc hl
	inc hl				; +9/10 rowgraph: set by the redraw
	inc hl
	IFDEF JSP_CELL_MODEL_PIXEL
	ld a,(rb_c0)			; +11 c0
	ELSE
	ld a,(rb_c0)			; +11 dj = cmin - c0
	ld c,a
	ld a,(rb_vc0)
	sub c
	ENDIF
	ld (hl),a
	inc hl
	ld a,(rb_w)			; +12 w = c1 - c0
	ld (hl),a
	inc hl
	ld a,(rb_xrot)			; +13 page = jsp_rottbl>>8 + 2*xrot - 2
	add a,a
	add a,_jsp_rottbl/256 - 2
	ld (hl),a
	inc hl
	ld a,(ix+0)			; +14/15 rowstride = (rows+1)*cs
	inc a				; rows + 1 (8 bits)
	ld c,a
	ld b,0				; BC = rows + 1
	sla c
	rl b				; * 2
	sla c
	rl b				; * 4
	sla c
	rl b				; * 8
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	; _IMASK cs=8 -> rowstride = (rows+1)*8 (no *16)
	ELSE
	ld a,(rb_ismask2)
	or a
	jr z,rb_rowstride
	sla c
	rl b				; * 16 for mask2
rb_rowstride:
	ENDIF
	;; columns sit a full 8-line cell apart, so the stride is exactly
	;; (rows+1)*cs (no correction).  The matching 8-line trailing pad per
	;; column is emitted by tools/gfxgen.pl --platform cpc (RAGE1-compatible layout).
	ld (hl),c
	inc hl
	ld (hl),b
	inc hl				; HL now -> next frame entry

	ld a,(rb_n)			; n++
	inc a
	ld (rb_n),a

rb_skip:
	ld a,(rb_count)
	dec a
	ld (rb_count),a
	jp nz,rb_loop

rb_finish:
	ld a,(rb_n)			; jsp_frame_count = n
	ld (_jsp_frame_count),a
	ld a,0xFF			; jsp_cc_row_active_row = 0xFF
	ld (_jsp_cc_row_active_row),a
	pop ix
	ret

;; ---- rb_visible: the sprite's visible rectangle ----
;; In: IX = sprite, (rb_r0) = r0, D = r1, (rb_c0) = c0, E = c1 (byte columns).
;; Out: rb_vr0 / rb_vr1 (rows), rb_vc0 / rb_vc1 (cell columns), CY if the
;; rectangle is empty (see the C reference above).  Preserves HL, IX.
rb_visible:
	ld a,(rb_r0)
	ld (rb_vr0),a
	ld a,d
	ld (rb_vr1),a
	ld a,e
	ld b,a				; B = c1
	ld a,(rb_c0)
	IF JSP_GEOM_CELLSHIFT > 0
	cp b
	jr z,rb_vis_c
	ccf
	ret c				; c1 < c0: no byte column (8-bit wrap)
rb_vis_c:
	ENDIF
	REPT JSP_GEOM_CELLSHIFT
	srl a
	srl b
	ENDR
	ld (rb_vc0),a
	ld a,b
	ld (rb_vc1),a
	ld c,(ix+12)
	ld b,(ix+13)			; BC = sp->clip
	ld a,b
	or c
	jr z,rb_vis_screen		; no clip rect
	push hl
	ld h,b
	ld l,c				; HL = rect (+0 row +1 col +2 width +3 height)
	ld b,(hl)			; B = clip->row
	inc hl
	inc hl
	inc hl
	ld a,(hl)
	add a,b				; er = row + height (8 bits)
	cp b
	jr z,rb_vis_empty_pop		; er <= clip->row: no row inside
	jr c,rb_vis_empty_pop
	dec a
	ld c,a				; C = er - 1
	ld a,(rb_vr1)
	cp c
	jr c,rb_vis_r1
	ld a,c
	ld (rb_vr1),a			; vr1 = min( r1, er - 1 )
rb_vis_r1:
	ld a,(rb_vr0)
	cp b
	jr nc,rb_vis_r0
	ld a,b
	ld (rb_vr0),a			; vr0 = max( r0, clip->row )
rb_vis_r0:
	dec hl
	dec hl				; HL -> col
	ld b,(hl)			; B = clip->col
	inc hl
	ld a,(hl)
	add a,b				; ec = col + width (8 bits)
	cp b
	jr z,rb_vis_empty_pop
	jr c,rb_vis_empty_pop
	dec a
	ld c,a				; C = ec - 1
	ld a,(rb_vc1)
	cp c
	jr c,rb_vis_c1
	ld a,c
	ld (rb_vc1),a			; vc1 = min( c1 cell, ec - 1 )
rb_vis_c1:
	ld a,(rb_vc0)
	cp b
	jr nc,rb_vis_c0
	ld a,b
	ld (rb_vc0),a			; vc0 = max( c0 cell, clip->col )
rb_vis_c0:
	pop hl
rb_vis_screen:
	ld a,(rb_vr1)			; vr1 = min( vr1, 24 )
	cp 25
	jr c,rb_vis_rows
	ld a,24
	ld (rb_vr1),a
rb_vis_rows:
	ld a,(rb_vc1)			; vc1 = min( vc1, COLS - 1 )
	cp JSP_GEOM_COLS
	jr c,rb_vis_cols
	ld a,JSP_GEOM_COLS - 1
	ld (rb_vc1),a
rb_vis_cols:
	ld a,(rb_vr0)
	ld c,a
	ld a,(rb_vr1)
	cp c				; CY if vr1 < vr0
	ret c
	ld a,(rb_vc0)
	ld c,a
	ld a,(rb_vc1)
	cp c				; CY if vc1 < vc0
	ret
rb_vis_empty_pop:
	pop hl
	scf
	ret

	section data_compiler
rb_vr0:		db 0
rb_vr1:		db 0
rb_vc0:		db 0
rb_vc1:		db 0
rb_w:		db 0
rb_count:	db 0
rb_regptr:	dw 0
rb_n:		db 0
rb_r0:		db 0
rb_c0:		db 0
rb_xrot:	db 0
rb_yrot:	db 0
rb_ismask2:	db 0

	ENDIF			; JSP_TARGET_CPC
