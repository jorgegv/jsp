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
;;                          column j == w is a transparent spill column).
;;                          JSP_MONO_PENS: bits 1-0: the pen, 1 .. 3
;;   +9 rowgraph(w)         gv + row * cs: set by the redraw for its row
;;   +11 dj / c0            byte-cell model and Mode 2 pixel (one byte column
;;                          per cell): cmin - c0, so the sprite column of a
;;                          cell is col - cmin + dj; pixel-cell model in M1 /
;;                          M0: c0, the footprint's first byte column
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
;; }

_jsp_redraw_begin:
	ld a,(_jsp_sprite_registry_count)
	or a
	jp z,rb_count			; no registered sprites: jsp_frame_count = 0
	ld hl,_jsp_frame_sprites	; HL = the entry of the next visible sprite
	exx
	ld b,a				; B' = registry slots left
	ld c,0				; C' = n
	ld hl,_jsp_sprite_registry

;; One pass, everything in registers: IY = the sprite, HL = the entry being
;; written (in field order); in the alternate set HL' = registry slot,
;; B' = slots left, C' = entries so far, E' = kind, D' = page.  IX is not used.
rb_sprite:				; (the alternate set is the current one here)
	ld e,(hl)
	inc hl
	ld d,(hl)
	inc hl
	ld iyl,e
	ld iyh,d			; IY = sp

	;; if ( !initialized || !active ) continue;
	ld a,(iy+5)			; CPC flags @ +5
	and 0x03			; bits 0,1 = initialized, active
	cp 0x03
	jp nz,rb_skip_alt

	;; kind bit 7: ismask = ( type_ptr == JSP_TYPE_MASK2 / _IMASK )
	ld e,0
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ld a,(iy+8)
	cp _JSP_TYPE_IMASK % 256
	jr nz,rb_kind0
	ld a,(iy+9)
	cp _JSP_TYPE_IMASK / 256
	ELSE
	ld a,(iy+8)
	cp _JSP_TYPE_MASK2 % 256
	jr nz,rb_kind0
	ld a,(iy+9)
	cp _JSP_TYPE_MASK2 / 256
	ENDIF
	jr nz,rb_kind0
	ld e,0x80			; E' = kind
rb_kind0:
	exx
	IFDEF JSP_MONO_PENS
	ld a,(iy+10)			; color: the sprite's pen
	and 0x03
	jr nz,rb_pen
	inc a				; 0: pen 1
rb_pen:
	exx
	or e
	ld e,a
	exx
	ENDIF

	;; ---- rows: B = first, C = last ----
	ld a,(iy+4)			; ypos
	ld c,a
	rrca
	rrca
	rrca
	and 0x1F
	ld b,a				; r0 = ypos >> 3
	ld a,c
	and 0x07			; yrot
	ld a,(iy+0)			; rows (the flags stay)
	jr nz,rb_r1
	dec a				; aligned (yrot == 0): rows - 1.  The sprite spans
rb_r1:					; exactly `rows` rows: the extra bottom row must
	add a,b				; NOT be composited (it would read past the
	ld c,a				; column's trailing pad).  r1 may wrap: 8 bits
	ld e,(iy+12)
	ld d,(iy+13)			; DE = sp->clip
	ld a,d
	or e
	jr z,rb_rows_screen		; no clip rectangle
	ex de,hl			; HL = clip, DE = the entry
	ld a,(hl)			; clip->row
	inc hl
	inc hl
	inc hl
	add a,(hl)			; er = clip->row + clip->height (8 bits)
	dec hl
	dec hl
	dec hl
	cp (hl)
	jp z,rb_rows_none		; er == clip->row
	jp c,rb_rows_none		; er < clip->row
	dec a
	cp c
	jr nc,rb_rmax
	ld c,a				; rmax = er - 1
rb_rmax:
	ld a,b
	cp (hl)
	jr nc,rb_rmin
	ld b,(hl)			; rmin = clip->row
rb_rmin:
	ex de,hl			; HL = the entry
rb_rows_screen:
	ld a,24
	cp c
	jr nc,rb_rows
	ld c,a				; rmax = 24
rb_rows:
	ld a,c
	sub b
	jp c,rb_skip			; rmax < rmin: nothing visible
	inc a
	ld (hl),b			; +0 rmin
	inc hl
	ld (hl),a			; +1 nrows = rmax - rmin + 1
	inc hl

	;; ---- +2/3 gv = pixels - ypos * ( cs >> 3 ) ----
	ld c,(iy+4)
	ld b,0				; BC = ypos (LOAD1, IMASK: 1 byte per line)
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ELSE
	exx
	bit 7,e				; MASK2: 2 bytes per line
	exx
	jr z,rb_gv
	sla c
	rl b				; BC = ypos * 2
rb_gv:
	ENDIF
	ld a,(iy+6)
	sub c
	ld (hl),a
	inc hl
	ld a,(iy+7)
	sbc a,b
	ld (hl),a
	inc hl

	;; ---- columns: E = c0, D = w, then B = first cell, C = last ----
	ld e,(iy+2)
	ld d,(iy+3)
	REPT JSP_PPB_SHIFT		; c0 = xpos >> PPB_SHIFT (16 bits), low byte
	srl d
	rr e
	ENDR
	ld a,(iy+2)
	and JSP_XROT_MASK		; xrot (FAST: 0)
	ld b,a
	add a,a
	add a,_jsp_rottbl/256 - 2	; page = jsp_rottbl>>8 + 2*xrot - 2
	exx
	ld d,a				; D' = page
	exx
	ld a,(iy+1)			; cols
	REPT JSP_MONO_DBL		; MONO: W = 2*cols (1bpp col -> 2 Mode-1 cells)
	add a,a
	ENDR
	inc b
	dec b
	jr nz,rb_rot
	dec a				; aligned: w = W - 1
	jr rb_w
rb_rot:					; rotated: w = W, kind bit 6
	IF JSP_MONO_DBL
	bit 7,(iy+1)			; MONO: 2 * cols >= 256 has no spill column
	jr nz,rb_w
	ENDIF
	exx
	set 6,e
	exx
rb_w:
	ld d,a				; D = w
	add a,e
	ld c,a				; C = c1 = c0 + w (8 bits)
	ld b,e				; B = c0
	IF JSP_GEOM_CELLSHIFT > 0
	cp b
	jp c,rb_cols_none		; c1 < c0: no byte column (8-bit wrap)
	REPT JSP_GEOM_CELLSHIFT		; byte columns -> cell columns
	srl b
	srl c
	ENDR
	ENDIF
	push de				; D = w, E = c0
	ld e,(iy+12)
	ld d,(iy+13)			; DE = sp->clip
	ld a,d
	or e
	jr z,rb_cols_screen		; no clip rectangle
	ex de,hl			; HL = clip, DE = the entry
	inc hl
	ld a,(hl)			; clip->col
	inc hl
	add a,(hl)			; ec = clip->col + clip->width (8 bits)
	dec hl
	cp (hl)
	jp z,rb_cols_none_clip		; ec == clip->col
	jp c,rb_cols_none_clip		; ec < clip->col
	dec a
	cp c
	jr nc,rb_cmax
	ld c,a				; cmax = ec - 1
rb_cmax:
	ld a,b
	cp (hl)
	jr nc,rb_cmin
	ld b,(hl)			; cmin = clip->col
rb_cmin:
	ex de,hl			; HL = the entry
rb_cols_screen:
	pop de				; D = w, E = c0
	ld a,JSP_GEOM_COLS - 1
	cp c
	jr nc,rb_cols
	ld c,a				; cmax = COLS - 1
rb_cols:
	ld a,c
	sub b
	jp c,rb_cols_none		; cmax < cmin: nothing visible
	inc a
	ld (hl),b			; +4 cmin
	inc hl
	ld (hl),a			; +5 ncols = cmax - cmin + 1
	inc hl
	inc hl				; +6/7 next: set by the redraw
	inc hl
	exx
	ld a,e
	exx
	ld (hl),a			; +8 kind
	inc hl
	inc hl				; +9/10 rowgraph: set by the redraw
	inc hl
	IF JSP_GEOM_COLBYTES > 1	; pixel model M1 / M0 (M2 pixel: the byte model's dj)
	ld (hl),e			; +11 c0
	ELSE
	ld a,b
	sub e
	ld (hl),a			; +11 dj = cmin - c0
	ENDIF
	inc hl
	ld (hl),d			; +12 w
	inc hl
	exx
	ld a,d
	exx
	ld (hl),a			; +13 page
	inc hl
	;; +14/15 rowstride = (rows+1)*cs.  Columns sit a full 8-line cell apart,
	;; so the stride is exactly that (no correction); the matching 8-line
	;; trailing pad per column is emitted by tools/gfxgen.pl --platform cpc.
	;; v = (rows + 1) & 0xFF rotated left 3 times holds the two bytes of
	;; v * 8: its bits 7-3 are the low byte, bits 2-0 the high one (4 times
	;; and bits 7-4, 3-0 for v * 16).
	ld a,(iy+0)
	inc a
	rlca
	rlca
	rlca
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ELSE
	exx
	bit 7,e
	exx
	jr z,rb_stride8
	rlca				; mask2: * 16
	ld c,a
	and 0xF0
	ld (hl),a
	inc hl
	ld a,c
	and 0x0F
	jp rb_stride
	ENDIF
rb_stride8:
	ld c,a
	and 0xF8
	ld (hl),a
	inc hl
	ld a,c
	and 0x07
rb_stride:
	ld (hl),a
	inc hl				; HL -> the entry of the next visible sprite

	exx
	inc c				; n++
	dec b
	jp nz,rb_sprite
	jp rb_done

rb_rows_none:
	ex de,hl			; HL = the entry
	jp rb_skip
rb_cols_none_clip:
	ex de,hl			; HL = the entry
	pop de
rb_cols_none:
	dec hl				; rmin, nrows and gv are stored, but the entry
	dec hl				; is not taken: HL back to its start
	dec hl
	dec hl
rb_skip:
	exx
rb_skip_alt:
	dec b
	jp nz,rb_sprite
rb_done:
	ld a,c				; jsp_frame_count = n
	exx				; return in the register set of the caller
rb_count:
	ld (_jsp_frame_count),a
	ret

	ENDIF			; JSP_TARGET_CPC
