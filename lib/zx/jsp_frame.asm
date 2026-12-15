;; jsp_frame — per-frame sprite precompute (assembly, Task 4.2)
;;
;; Assembly rewrite of the C jsp_redraw_begin() formerly in
;; lib/jsp_composite.c.  Run once per frame at the start of jsp_redraw():
;; for every active registered sprite it fills one jsp_zx_frames[] entry
;; with the constants the row list build and the per-cell compositor need,
;; so those paths never recompute per-sprite values.
;;
;; The two 16-bit multiplies the C version compiled to __mulint calls are
;; gone: cs is a power of two (8 for load1, 16 for mask2), so
;;   rowstride = (rows+1)*cs  ->  (rows+1)<<3, or (rows+1)<<4 for mask2
;;   gv = pixels - ypos*(cs>>3)  ->  pixels - ypos, or - (ypos<<1) for mask2
;;
;; struct jsp_sprite_s (13 bytes):
;;   +0 rows  +1 cols  +2 xpos  +3 ypos  +4 flags  +5 pixels(w)
;;   +7 type_ptr(w)  +9 color  +10 color_mask  +11 clip(w)
;; struct jsp_rect (the clip rectangle): +0 row  +1 col  +2 width  +3 height
;; struct jsp_zx_frame (16 bytes, include/jsp.h):
;;   +0 rmin  +1 nrows  +2 cmin  +3 ncols  +4 gv(w)  +6 cm  +7 pre
;;   +8 kind  +9 rowgraph(w)  +11 dj  +12 cols  +13 page
;;   +14 rowstride(w)
;; Rows rmin .. rmin+nrows-1 and columns cmin .. cmin+ncols-1 are the VISIBLE
;; rectangle: the footprint [r0,r1] x [c0,c1] cut to the screen and to the
;; sprite's clip rectangle, so no per-cell clip test is left.  A sprite with
;; nothing visible gets no entry.  rowgraph is not written here: jsp_redraw
;; sets it for each row it redraws.
;;
;; One pass, everything in registers: IY = the sprite, HL = the entry being
;; written (in field order), and in the alternate set HL' = registry slot,
;; B' = slots left, C' = entries so far.  IX is not used.

	section code_compiler

	extern _jsp_sprite_registry
	extern _jsp_sprite_registry_count
	extern _jsp_zx_frames
	extern _jsp_frame_count
	extern _jsp_rottbl
	extern _JSP_TYPE_MASK2

	public _jsp_redraw_begin

;; ====================================================================
;; jsp_redraw_begin — fill jsp_zx_frames[] for the frame
;; ====================================================================
;;
;; void jsp_redraw_begin( void ) {
;;     uint8_t i, n = 0;
;;
;;     for ( i = 0; i < jsp_sprite_registry_count; i++ ) {
;;         struct jsp_sprite_s *sp = jsp_sprite_registry[ i ];
;;         struct jsp_zx_frame *fs;
;;         uint8_t xrot, yrot, ismask2, cs;
;;         uint8_t r0, c0, r1, c1;             // footprint: first and last cell
;;         uint8_t rmin, rmax, cmin, cmax;     // visible rectangle
;;
;;         if ( !sp->flags.initialized || !sp->flags.active )
;;             continue;
;;
;;         fs = &jsp_zx_frames[ n ];
;;
;;         r0 = sp->ypos >> 3;
;;         c0 = sp->xpos >> 3;
;;
;;         xrot = sp->xpos & 0x07;
;;         yrot = sp->ypos & 0x07;
;;         // footprint is rows+1 / cols+1 when pixel-shifted, rows / cols when
;;         // aligned (the +1 covers the sub-cell shift spill into the next cell)
;;         // uint8_t: a footprint that wraps past 255 is empty (r1 < r0)
;;         r1 = r0 + ( yrot ? sp->rows : (uint8_t)( sp->rows - 1 ) );
;;         c1 = c0 + ( xrot ? sp->cols : (uint8_t)( sp->cols - 1 ) );
;;
;;         // visible rectangle: the footprint cut to the 24x32 screen and to
;;         // the clip rectangle, in the 8-bit arithmetic of the per-cell clip
;;         // test this replaces (a cell was inside the rectangle iff
;;         // clip->row <= row < (uint8_t)( clip->row + clip->height ), same
;;         // for the columns)
;;         rmin = r0; rmax = r1; cmin = c0; cmax = c1;
;;         if ( sp->clip ) {
;;             uint8_t er = sp->clip->row + sp->clip->height;
;;             uint8_t ec = sp->clip->col + sp->clip->width;
;;             if ( er <= sp->clip->row || ec <= sp->clip->col )
;;                 continue;                       // empty clip rectangle
;;             if ( sp->clip->row > rmin ) rmin = sp->clip->row;
;;             if ( er - 1 < rmax )        rmax = er - 1;
;;             if ( sp->clip->col > cmin ) cmin = sp->clip->col;
;;             if ( ec - 1 < cmax )        cmax = ec - 1;
;;         }
;;         if ( rmax > 23 ) rmax = 23;
;;         if ( cmax > 31 ) cmax = 31;
;;         if ( rmax < rmin || cmax < cmin )
;;             continue;                           // nothing visible: no entry
;;         n++;
;;         fs->rmin = rmin; fs->nrows = rmax - rmin + 1;
;;         fs->cmin = cmin; fs->ncols = cmax - cmin + 1;
;;         fs->dj = cmin - c0;     // sprite column of a cell: col - cmin + dj
;;
;;         ismask2  = ( sp->type_ptr == JSP_TYPE_MASK2 );
;;         cs       = ismask2 ? 16 : 8;
;;         fs->kind = ( ismask2 ? 0x80 : 0 ) | ( xrot ? 0x40 : 0 );
;;         fs->cols = sp->cols;
;;
;;         // for xrot == 0 this is not a table page: never used for a lookup
;;         fs->page =
;;             (uint8_t)( ( (uint16_t)jsp_rottbl >> 8 ) + 2 * xrot - 2 );
;;         // graphic of screen row r, sprite column 0: gv + r * cs
;;         fs->gv        = sp->pixels - (uint16_t)sp->ypos * ( cs >> 3 );
;;         fs->rowstride = (uint16_t)(uint8_t)( sp->rows + 1 ) * cs;
;;
;;         // colour, merged once: attr = ( attr & cm ) | pre.  color == 0
;;         // leaves the attribute alone
;;         if ( sp->color ) {
;;             fs->cm  = sp->color_mask;
;;             fs->pre = sp->color & ~sp->color_mask;
;;         } else {
;;             fs->cm = 0xFF; fs->pre = 0;
;;         }
;;     }
;;     jsp_frame_count = n;
;; }

_jsp_redraw_begin:
	ld a,(_jsp_sprite_registry_count)
	or a
	jp z,rb_count			; no registered sprites: jsp_frame_count = 0
	ld hl,_jsp_zx_frames		; HL = the entry of the next visible sprite
	exx
	ld b,a				; B' = registry slots left
	ld c,0				; C' = n
	ld hl,_jsp_sprite_registry

rb_sprite:				; (the alternate set is the current one here)
	ld e,(hl)
	inc hl
	ld d,(hl)
	inc hl
	ld iyl,e
	ld iyh,d			; IY = sp
	exx

	;; if ( !initialized || !active ) continue;
	ld a,(iy+4)
	and 0x03			; bits 0,1 = initialized, active
	cp 0x03
	jp nz,rb_skip

	;; ---- rows: B = first, C = last ----
	ld a,(iy+3)			; ypos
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

	ld e,(iy+11)
	ld d,(iy+12)			; DE = sp->clip
	ld a,d
	or e
	jr z,rb_rows_screen		; no clip rectangle: D = E = 0 from here on
	push hl
	ex de,hl			; HL = clip
	ld d,(hl)			; clip->row
	inc hl
	inc hl
	inc hl
	ld a,(hl)
	add a,d				; er = clip->row + clip->height (8 bits)
	cp d
	jp z,rb_skip_clip		; er == clip->row
	jp c,rb_skip_clip		; er < clip->row
	dec a
	cp c
	jr nc,rb_rmax
	ld c,a				; rmax = er - 1
rb_rmax:
	ld a,b
	cp d
	jr nc,rb_rmin
	ld b,d				; rmin = clip->row
rb_rmin:
	;; the clip columns wait in D (col) and E (width) for the column part,
	;; where E == 0 means "no clip rectangle": a rectangle without width
	;; shows nothing (ec == clip->col)
	dec hl
	ld e,(hl)			; clip->width
	dec hl
	ld d,(hl)			; clip->col
	pop hl
	inc e
	dec e
	jp z,rb_skip
rb_rows_screen:
	ld a,23
	cp c
	jr nc,rb_rows
	ld c,a				; rmax = 23
rb_rows:
	ld a,c
	sub b
	jp c,rb_skip			; rmax < rmin: nothing visible
	inc a
	ld (hl),b			; +0 rmin
	inc hl
	ld (hl),a			; +1 nrows = rmax - rmin + 1
	inc hl

	;; ---- columns: B = first, C = last ----
	ld a,(iy+2)			; xpos
	ld c,a
	rrca
	rrca
	rrca
	and 0x1F
	ld b,a				; c0 = xpos >> 3
	ld a,c
	and 0x07			; xrot
	ld a,(iy+1)			; cols (the flags stay)
	jr nz,rb_c1
	dec a				; aligned (xrot == 0): cols - 1
rb_c1:
	add a,b
	ld c,a				; c1 (may wrap, as r1)
	ld a,e
	or a
	jr z,rb_cols_screen		; no clip rectangle, and D = 0 = dj
	add a,d				; ec = clip->col + clip->width (8 bits).  The
	jp c,rb_cols_none		; width is not 0: ec <= clip->col iff it wrapped
	dec a
	cp c
	jr nc,rb_cmax
	ld c,a				; cmax = ec - 1
rb_cmax:
	ld a,d
	sub b				; clip->col - c0
	jr c,rb_cmin_c0
	ld b,d				; cmin = clip->col
	ld d,a				; dj = cmin - c0
	jp rb_cols_screen
rb_cmin_c0:
	ld d,0				; cmin = c0, dj = 0
rb_cols_screen:
	ld a,31
	cp c
	jr nc,rb_cols
	ld c,a				; cmax = 31
rb_cols:
	ld a,c
	sub b
	jp c,rb_cols_none		; cmax < cmin: nothing visible
	inc a
	ld (hl),b			; +2 cmin
	inc hl
	ld (hl),a			; +3 ncols = cmax - cmin + 1
	inc hl

	;; ---- the sprite is visible: the rest of its entry.  D = dj ----
	ld bc,_JSP_TYPE_MASK2		; ismask2 = (type_ptr == JSP_TYPE_MASK2)
	ld a,(iy+7)
	cp c
	jr nz,rb_load1
	ld a,(iy+8)
	cp b
	jr nz,rb_load1
	ld a,(iy+3)			; mask2: 2 bytes per pixel line
	add a,a
	ld c,a
	ld a,0
	rla
	ld b,a				; BC = ypos * 2
	ld e,0x80			; E = kind
	jp rb_gv
rb_load1:
	ld c,(iy+3)			; load1: 1 byte per pixel line
	ld b,0				; BC = ypos
	ld e,b
rb_gv:
	ld a,(iy+5)			; +4/5 gv = pixels - ypos*(cs>>3)
	sub c
	ld (hl),a
	inc hl
	ld a,(iy+6)
	sbc a,b
	ld (hl),a
	inc hl
	ld a,(iy+9)			; +6 cm, +7 pre: the sprite's colour, merged
	or a
	jr nz,rb_color
	ld (hl),0xFF			; color == 0: the attribute stays as it is
	inc hl
	ld (hl),a
	jp rb_kind
rb_color:
	ld b,a				; B = color
	ld a,(iy+10)
	ld (hl),a			; cm = color_mask
	inc hl
	cpl
	and b
	ld (hl),a			; pre = color & ~color_mask
rb_kind:
	inc hl
	ld a,(iy+2)
	and 0x07
	ld c,a				; C = xrot
	jr z,rb_kind_aligned
	set 6,e
rb_kind_aligned:
	ld (hl),e			; +8 kind: bit 7 = mask2, bit 6 = xrot != 0
	inc hl
	inc hl				; +9/10 rowgraph: set by jsp_redraw, row by row
	inc hl
	ld (hl),d			; +11 dj
	inc hl
	ld a,(iy+1)			; +12 cols
	ld (hl),a
	inc hl
	ld a,c				; +13 page = jsp_rottbl>>8 + 2*xrot - 2
	add a,a
	add a,_jsp_rottbl/256 - 2
	ld (hl),a
	inc hl
	;; +14/15 rowstride = (rows+1)*cs.  Columns sit a full 8-line cell apart,
	;; so the stride is exactly that (no correction); the matching 8-line
	;; trailing pad per column is emitted by tools/gfxgen.pl (RAGE1-compatible
	;; layout).  v = (rows + 1) & 0xFF rotated left 3 times holds the two
	;; bytes of v * 8: its bits 7-3 are the low byte, bits 2-0 the high one
	;; (4 times and bits 7-4, 3-0 for v * 16).
	ld a,(iy+0)
	inc a
	rlca
	rlca
	rlca
	bit 7,e
	jr z,rb_stride8
	rlca				; mask2: * 16
	ld c,a
	and 0xF0
	ld (hl),a
	inc hl
	ld a,c
	and 0x0F
	jp rb_stride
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

rb_cols_none:
	dec hl				; rmin and nrows are stored, but the entry is
	dec hl				; not taken: HL back to its start
	jp rb_skip
rb_skip_clip:
	pop hl
rb_skip:
	exx
	dec b
	jp nz,rb_sprite
rb_done:
	ld a,c				; jsp_frame_count = n
					; (returns with the two register sets swapped:
					; no caller keeps anything in BC, DE, HL or in
					; the alternate set across the call)
rb_count:
	ld (_jsp_frame_count),a
	ret
