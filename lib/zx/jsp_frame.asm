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
;; struct jsp_zx_frame (16 bytes, include/jsp.h):
;;   +0 rmin  +1 nrows  +2 cmin  +3 ncols  +4 gv(w)  +6 kind
;;   +7 rowgraph(w)  +9 dj  +10 cm  +11 pre  +12 page  +13 cols
;;   +14 rowstride(w)
;; Rows rmin .. rmin+nrows-1 and columns cmin .. cmin+ncols-1 are the VISIBLE
;; rectangle: the footprint [r0,r1] x [c0,c1] cut to the screen and to the
;; sprite's clip rectangle, so no per-cell clip test is left.  A sprite with
;; nothing visible gets no entry.  rowgraph is not written here: jsp_redraw
;; sets it for each row it redraws.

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
	push ix				; preserve the C caller's frame pointer

	xor a				; n = 0
	ld (rb_n),a

	ld a,(_jsp_sprite_registry_count)
	or a
	jp z,rb_finish			; no registered sprites
	ld (rb_count),a

	ld hl,_jsp_sprite_registry
	ld (rb_regptr),hl
	ld hl,_jsp_zx_frames		; HL = running frame-entry write pointer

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
	ld a,(ix+4)
	and 0x03			; bits 0,1 = initialized, active
	cp 0x03
	jp nz,rb_skip

	;; --- precompute the cross-field values ---
	ld a,(ix+3)			; r0 = ypos >> 3
	rrca
	rrca
	rrca
	and 0x1F
	ld (rb_r0),a
	ld a,(ix+2)			; c0 = xpos >> 3
	rrca
	rrca
	rrca
	and 0x1F
	ld (rb_c0),a
	ld a,(ix+2)			; xrot = xpos & 7
	and 7
	ld (rb_xrot),a
	ld a,(ix+3)			; yrot = ypos & 7
	and 7
	ld (rb_yrot),a
	ld a,(ix+1)			; cols
	ld (rb_cols),a
	ld bc,_JSP_TYPE_MASK2		; ismask2 = (type_ptr == JSP_TYPE_MASK2)
	ld a,(ix+7)
	cp c
	jr nz,rb_notmask
	ld a,(ix+8)
	cp b
	jr nz,rb_notmask
	ld a,1
	jr rb_setmask
rb_notmask:
	xor a
rb_setmask:
	ld (rb_ismask2),a

	;; --- footprint: last row r1 and last column c1 (8-bit, may wrap) ---
	;; r1 = r0 + (yrot ? rows : rows-1).  Vertical analog of the c1/xrot
	;; rule below: when yrot==0 the sprite is cell-aligned and spans exactly
	;; `rows` rows, so the extra bottom row must NOT be composited (it would
	;; render a spurious row reading past the column's trailing pad -> a
	;; stale-pixel artifact one cell below the sprite).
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
	ld (rb_rmax),a			; r1
	ld a,(rb_xrot)			; c1 = c0 + (xrot ? cols : cols-1)
	or a
	ld a,(rb_cols)			; (ld a,(nn) does not affect flags)
	jr nz,rb_c1
	dec a
rb_c1:
	ld c,a
	ld a,(rb_c0)
	add a,c
	ld (rb_cmax),a			; c1

	;; --- visible rectangle: footprint cut to the clip rectangle and the screen ---
	push hl				; save frame-entry pointer
	;; rows
	ld a,(rb_r0)
	ld b,a				; B = first row
	ld a,(rb_rmax)
	ld c,a				; C = last row
	ld l,(ix+11)
	ld h,(ix+12)			; HL = sp->clip (+0 row +1 col +2 width +3 height)
	ld a,h
	or l
	jr z,rb_rows_screen		; no clip rectangle
	ld d,(hl)			; clip->row
	inc hl
	inc hl
	inc hl
	ld e,(hl)			; clip->height
	call rb_clip_axis
	jp c,rb_invisible
rb_rows_screen:
	ld a,23
	call rb_screen_axis
	jp c,rb_invisible
	ld a,b
	ld (rb_rmin),a
	ld a,c
	ld (rb_rmax),a
	;; columns
	ld a,(rb_c0)
	ld b,a				; B = first column
	ld a,(rb_cmax)
	ld c,a				; C = last column
	ld l,(ix+11)
	ld h,(ix+12)
	ld a,h
	or l
	jr z,rb_cols_screen
	inc hl
	ld d,(hl)			; clip->col
	inc hl
	ld e,(hl)			; clip->width
	call rb_clip_axis
	jp c,rb_invisible
rb_cols_screen:
	ld a,31
	call rb_screen_axis
	jp c,rb_invisible
	pop hl				; restore frame-entry pointer

	;; --- write the 16-byte frame entry sequentially (HL = fs) ---
	ld a,(rb_rmin)			; +0 rmin
	ld (hl),a
	inc hl
	ld e,a
	ld a,(rb_rmax)			; +1 nrows = rmax - rmin + 1
	sub e
	inc a
	ld (hl),a
	inc hl
	ld (hl),b			; +2 cmin
	inc hl
	ld a,c				; +3 ncols = cmax - cmin + 1
	sub b
	inc a
	ld (hl),a
	inc hl
	ld e,(ix+3)			; +4/5 gv = pixels - ypos*(cs>>3)
	ld d,0				; DE = disp = ypos (load1)
	ld a,(rb_ismask2)
	or a
	jr z,rb_gv
	sla e
	rl d				; mask2: disp = ypos * 2
rb_gv:
	ld a,(ix+5)			; pixels lo - disp lo
	sub e
	ld (hl),a
	inc hl
	ld a,(ix+6)			; pixels hi - disp hi - borrow
	sbc a,d
	ld (hl),a
	inc hl
	ld a,(rb_ismask2)		; +6 kind: bit 7 = mask2, bit 6 = xrot != 0
	rrca				; 0 or 0x80
	ld e,a
	ld a,(rb_xrot)
	or a
	jr z,rb_kind
	set 6,e
rb_kind:
	ld (hl),e
	inc hl
	inc hl				; +7/8 rowgraph: set by jsp_redraw, row by row
	inc hl
	ld a,(rb_c0)			; +9 dj = cmin - c0
	ld e,a
	ld a,b
	sub e
	ld (hl),a
	inc hl
	ld a,(ix+9)			; +10 cm, +11 pre: the sprite's colour, merged
	or a
	jr nz,rb_color
	ld (hl),0xFF			; color == 0: the attribute stays as it is
	inc hl
	ld (hl),a
	jr rb_colored
rb_color:
	ld e,a				; E = color
	ld a,(ix+10)
	ld (hl),a			; cm = color_mask
	inc hl
	cpl
	and e
	ld (hl),a			; pre = color & ~color_mask
rb_colored:
	inc hl
	ld a,(rb_xrot)			; +12 page = jsp_rottbl>>8 + 2*xrot - 2
	add a,a
	add a,_jsp_rottbl/256 - 2
	ld (hl),a
	inc hl
	ld a,(rb_cols)			; +13 cols
	ld (hl),a
	inc hl
	ld a,(ix+0)			; +14/15 rowstride = (rows+1)*cs
	inc a				; rows + 1
	ld c,a
	ld b,0				; BC = rows + 1
	sla c
	rl b				; * 2
	sla c
	rl b				; * 4
	sla c
	rl b				; * 8
	ld a,(rb_ismask2)
	or a
	jr z,rb_rowstride
	sla c
	rl b				; * 16 for mask2
rb_rowstride:
	;; columns sit a full 8-line cell apart, so the stride is exactly
	;; (rows+1)*cs (no correction).  The matching 8-line trailing pad per
	;; column is emitted by tools/gfxgen.pl (RAGE1-compatible layout).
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
	pop ix
	ret

rb_invisible:
	pop hl				; frame-entry pointer: nothing was written
	jr rb_skip

;; rb_clip_axis: cut one axis of the footprint to the clip rectangle.
;; In:  B = first cell, C = last cell, D = clip start, E = clip size
;; Out: CF set if the clip rectangle is empty on this axis (its end
;;      (start + size) & 0xFF is not above its start); otherwise CF clear,
;;      B = max( B, start ), C = min( C, end - 1 ).  Uses A.
rb_clip_axis:
	ld a,d
	add a,e				; A = end = (start + size) & 0xFF
	cp d
	jr z,rb_clip_empty		; end == start
	ret c				; end < start (CF set)
	dec a				; A = end - 1 (end >= 1 here)
	cp c
	jr nc,rb_clip_last
	ld c,a				; last = end - 1
rb_clip_last:
	ld a,b
	cp d
	jr nc,rb_clip_first
	ld b,d				; first = start
rb_clip_first:
	or a				; CF clear
	ret
rb_clip_empty:
	scf
	ret

;; rb_screen_axis: cut one axis to the screen.
;; In:  B = first cell, C = last cell, A = last cell of the screen
;; Out: C = min( C, A ); CF set if nothing is left (C < B).  Uses A.
rb_screen_axis:
	cp c
	jr nc,rb_screen_last
	ld c,a				; last = last cell of the screen
rb_screen_last:
	ld a,c
	cp b				; CF if last < first
	ret

	section data_compiler
rb_count:	db 0
rb_regptr:	dw 0
rb_n:		db 0
rb_r0:		db 0
rb_c0:		db 0
rb_xrot:	db 0
rb_yrot:	db 0
rb_cols:	db 0
rb_ismask2:	db 0
rb_rmin:	db 0
rb_rmax:	db 0
rb_cmax:	db 0
