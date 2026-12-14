;; CPC jsp_covered — covered-cell compositor (assembly).
;;
;; CPC port of lib/zx/jsp_covered.asm (byte-cell model, and the pixel-cell
;; model's per-byte-column loop).  Called by the CPC jsp_redraw for every
;; dirty cell that is not foreground, with the cell in cc_cell and its row and
;; column in cc_row / cc_col:
;;
;;   - the frame entries whose visible rows hold the row are collected in
;;     jsp_cc_row_active[] (pointers to their +4 field), once per row, and
;;     each gets its graphic pointer for the row (rowgraph)
;;   - every listed sprite whose visible cell columns hold the column is
;;     composited, in z-order, into a scratch that starts as the BTT tile, by
;;     the CPC jsp_draw_* kernels entered at their register entry points
;;   - the scratch (or the BTT tile, if no sprite covers the cell) is copied
;;     to the screen at 0xC000 + ( cell << CELLSHIFT ), 8 lines + 0x800 apart
;;
;; The CPC has no attribute RAM: no colour merge, no attribute store.
;;
;; Frame entry fields (lib/cpc/jsp_frame.asm), offsets used here:
;;   +0 rmin  +1 nrows  +2 gv(w)  +4 cmin  +5 ncols  +8 kind  +9 rowgraph(w)
;;   +11 dj (byte cell) / c0 (pixel cell)  +12 w  +13 page  +14 rowstride(w)
;;
;; C reference (byte-cell model; B0 / the byte-column loop: pixel-cell model):
;;
;;   void jsp_redraw_covered_cell( cell ) {
;;       if ( cc_row != jsp_cc_row_active_row ) {        // row sweep
;;           jsp_cc_row_active_row = cc_row; n = 0;
;;           for ( each frame entry f )
;;               if ( (uint8_t)( cc_row - f->rmin ) < f->nrows ) {
;;                   jsp_cc_row_active[ n++ ] = &f->cmin;
;;                   f->rowgraph = f->gv + cc_row * ( MASK2 kind ? 16 : 8 );
;;               }
;;       }
;;       covered = 0;
;;       for ( each listed f, in order )
;;           if ( (uint8_t)( cc_col - f->cmin ) < f->ncols ) {
;;               if ( !covered++ ) memcpy( cc_scratch, jsp_btt[ cell ], 8 * COLBYTES );
;;               // byte cell: one byte column, j = cc_col - cmin + dj
;;               // pixel cell: every byte column bc = B0 .. B0 + COLBYTES - 1
;;               // of the cell with 0 <= j = bc - c0 <= w, into slot bc - B0
;;               if ( !rotated )                     // x-aligned (and FAST)
;;                   draw_nr( dst, f->rowgraph + j * f->rowstride );
;;               else if ( j == 0 )                  // left border
;;                   draw_lb( dst, f->rowgraph, f->page );
;;               else if ( j == f->w )               // right border: last column,
;;                   draw_rb( dst, f->rowgraph + ( j - 1 ) * f->rowstride, f->page );
;;               else {                              // middle
;;                   left = f->rowgraph + ( j - 1 ) * f->rowstride;
;;                   draw( dst, left + f->rowstride, left, f->page );
;;               }
;;           }
;;       blit( covered ? cc_scratch : jsp_btt[ cell ] );
;;   }

	IFDEF JSP_TARGET_CPC
	IFNDEF CPC_MODE1_MONO		; MONO uses lib/cpc/jsp_covered_mono.asm instead

	section code_compiler

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLS / COLBYTES / CELLSHIFT

	extern _jsp_frame_count
	extern _jsp_frame_sprites
	extern _jsp_cc_row_active	; row-sweep set, sized in C (lib/jsp_composite.c)
	extern _jsp_btt
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	; FAST (byte-aligned): only the no-rotate kernels exist; the rotating
	; kernels are not assembled (see lib/cpc/jsp_draw_*.asm).
	extern _JSP_DRAW_LOAD1NR
	extern _JSP_DRAW_MASK2NR
	ELSE
	extern _JSP_DRAW_LOAD1
	extern _JSP_DRAW_LOAD1LB_ALT
	extern _JSP_DRAW_LOAD1NR
	; The transparent kernel family is MASK2 normally, or IMASK (graph-only,
	; LUT-derived mask) in _IMASK builds.
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	extern _JSP_DRAW_IMASK
	extern _JSP_DRAW_IMASKLB
	extern _JSP_DRAW_IMASKRB
	extern _JSP_DRAW_IMASKNR
	ELSE
	extern _JSP_DRAW_MASK2
	extern _JSP_DRAW_MASK2LB_ALT
	extern _JSP_DRAW_MASK2NR
	ENDIF
	ENDIF
	extern jsp_draw_screen_tile_saddr

	public _jsp_redraw_covered_cell
	public _jsp_cc_row_active_row
	public cc_cell			; cell-index input, written by jsp_redraw
	public cc_row			; (row,col) also supplied by jsp_redraw
	public cc_col
	public cc_scratch		; compositing buffer; the jsp_draw_* kernels
					; address it absolutely (see those files)

;; The kernels, at their register entry points (no arguments on the stack):
;;   mid       A = rotation page, HL = graph, DE = graph of the column on the
;;             left, BC = dst
;;   lb (_ALT) D = rotation page, HL = graph, BC = dst
;;   rb        the lb kernel with D = the next page, HL = the last column
;;   IMASK lb / rb: A = rotation page (rb: the page of the column), HL, BC
;;   nr        HL = graph, BC = dst
;; dst is the byte column's scratch slot (pixel cell) or cc_scratch (byte
;; cell, where the rotating kernels write cc_scratch directly).  The kernels
;; destroy A, BC, DE, HL (and IY, B' in some): nothing is kept in them.

;; CC_DRAW_ROT <prefix>: the rotated cases of one kernel family.
;; In: HL -> w (+12), DE = rowgraph, C = j, BC is reloaded (pixel cell:
;; from cc_dst).  Ends with a jump to cc_kernel_done.
	MACRO CC_DRAW_ROT kmid, klb, imask
	LOCAL cc_rot_lb, cc_rot_rb, cc_rot_mid, cc_rot_mid_mul, cc_rot_rb_mul, cc_rot_rb_last
	ld a,c
	or a
	jr z,cc_rot_lb			; j == 0: left border
	sub (hl)			; Z: j == w, right border
	inc hl
	ld b,(hl)			; B = rotation page (the flags stay)
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride (the flags stay)
	ld a,b				; A = rotation page
	jr z,cc_rot_rb
	;; middle: left = rowgraph + (j - 1) * rowstride, this = left + rowstride
	dec c
	jr z,cc_rot_mid
	ex de,hl
cc_rot_mid_mul:
	add hl,de
	dec c
	jr nz,cc_rot_mid_mul
	ex de,hl
cc_rot_mid:
	add hl,de			; HL = this column, DE = the one on its left
	CC_LOAD_DST
	call kmid
	jp cc_kernel_done
cc_rot_lb:
	inc hl
	ld a,(hl)			; rotation page
	ex de,hl			; HL = rowgraph
	CC_LOAD_DST
	IF imask
	call klb			; A = page
	ELSE
	ld d,a
	call klb			; D = page
	ENDIF
	jp cc_kernel_done
cc_rot_rb:
	ex de,hl			; HL = rowgraph, DE = rowstride
	dec c
	jr z,cc_rot_rb_last
cc_rot_rb_mul:
	add hl,de
	dec c
	jr nz,cc_rot_rb_mul
cc_rot_rb_last:				; HL = rowgraph + (w - 1) * rowstride
	CC_LOAD_DST
	IF imask
	call _JSP_DRAW_IMASKRB		; A = page (it takes the next one itself)
	ELSE
	inc a				; the next rotation page
	ld d,a
	call klb
	ENDIF
	jp cc_kernel_done
	ENDM

;; CC_DRAW_NR <kernel>: an x-aligned sprite: graph = rowgraph + j * rowstride.
;; In: HL -> w (+12), DE = rowgraph, C = j
	MACRO CC_DRAW_NR knr
	LOCAL cc_nr_mul, cc_nr_col
	inc hl
	inc hl				; (w and page are not needed)
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = rowstride
	ex de,hl			; HL = rowgraph, DE = rowstride
	ld a,c
	or a
	jr z,cc_nr_col
cc_nr_mul:
	add hl,de
	dec c
	jr nz,cc_nr_mul
cc_nr_col:
	CC_LOAD_DST
	call knr
	jp cc_kernel_done
	ENDM

;; BC = dst for the kernel
	MACRO CC_LOAD_DST
	IFDEF JSP_CELL_MODEL_PIXEL
	ld bc,(cc_dst)
	ELSE
	ld bc,cc_scratch
	ENDIF
	ENDM

;; void jsp_redraw_covered_cell( uint16_t cell ) __z88dk_fastcall;
;; The caller (jsp_redraw) stores the cell index (row * COLS + col) in
;; cc_cell and its row and column in cc_row / cc_col before the call.
;; (Internal helper — only jsp_redraw calls it.)
_jsp_redraw_covered_cell:
	xor a
	ld (cc_covered),a

;; ---- row sweep: rebuild jsp_cc_row_active[] when the row changes ----
	ld a,(cc_row)
	ld hl,_jsp_cc_row_active_row
	cp (hl)
	jp z,cc_row_ready
	ld (hl),a			; row_active_row = row
	xor a
	ld (cc_row_active_n),a
	ld a,(_jsp_frame_count)
	or a
	jp z,cc_row_ready
	ld b,a				; B = frame entries
	ld a,(cc_row)			; row * 8 and row * 16 (row <= 24)
	ld l,a
	ld h,0
	add hl,hl
	add hl,hl
	add hl,hl
	ld (cc_r8),hl
	add hl,hl
	ld (cc_r16),hl
	ld hl,_jsp_frame_sprites
	ld iy,_jsp_cc_row_active	; IY = write pointer
cc_sweep:
	ld a,(cc_row)
	sub (hl)			; row - rmin
	inc hl
	cp (hl)				; below nrows?
	jr c,cc_sweep_hit
	ld de,15
	add hl,de			; HL -> the next entry
	djnz cc_sweep
	jp cc_row_ready
cc_sweep_hit:
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = gv
	inc hl				; HL -> +4 cmin
	ld (iy+0),l
	ld (iy+1),h
	inc iy
	inc iy
	ld a,(cc_row_active_n)
	inc a
	ld (cc_row_active_n),a
	push bc
	ld bc,4
	add hl,bc			; HL -> +8 kind
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	inc hl				; HL -> +9 rowgraph
	push hl
	ld hl,(cc_r8)			; cs = 8 always
	ELSE
	ld a,(hl)
	inc hl				; HL -> +9 rowgraph
	push hl
	ld hl,(cc_r8)
	add a,a				; carry: MASK2, cs = 16
	jr nc,cc_sweep_cs
	ld hl,(cc_r16)
cc_sweep_cs:
	ENDIF
	add hl,de			; rowgraph = gv + row * cs
	ex de,hl
	pop hl
	ld (hl),e
	inc hl
	ld (hl),d			; HL -> +10
	ld bc,6
	add hl,bc			; HL -> the next entry
	pop bc
	djnz cc_sweep
cc_row_ready:

;; ---- composite every row-active sprite that also covers this col ----
	ld a,(cc_row_active_n)
	or a
	jp z,cc_draw			; nothing -> draw background
	ld (cc_loop_n),a
	ld hl,_jsp_cc_row_active
	ld (cc_slot),hl

cc_comp_loop:
	ld hl,(cc_slot)
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE -> the entry's cmin (+4)
	inc hl
	ld (cc_slot),hl			; advance to next slot
	ex de,hl
	ld a,(cc_col)
	sub (hl)			; col - cmin
	inc hl
	cp (hl)				; below ncols?
	jp nc,cc_comp_next
	;; the sprite covers the cell: HL -> +5, A = col - cmin
	ld c,a
	ld a,(cc_covered)
	or a
	call z,cc_seed			; first covering sprite: scratch = BTT tile
	inc hl
	inc hl
	inc hl				; HL -> +8 kind (+6/7 are not used here)
	ld a,c				; A = col - cmin

	IFDEF JSP_CELL_MODEL_PIXEL
;; ============================================================
;; Pixel-cell model: the cell spans COLBYTES screen byte columns
;; [B0 .. B0+COLBYTES-1], B0 = cc_col << CELLSHIFT; the sprite's footprint
;; covers byte columns c0 .. c0 + w.  Every byte column of the cell in it is
;; composited, sprite column j = bc - c0, into the scratch slot (bc-B0)*8.
;; ============================================================
	dec hl
	dec hl
	dec hl
	dec hl
	push hl
	pop ix				; IX -> +4: (ix+4) kind, (ix+5) rowgraph,
					; (ix+7) c0, (ix+8) w, (ix+9) page,
					; (ix+10) rowstride (the kernels preserve IX)
	ld a,(cc_col)			; B0 = cc_col << CELLSHIFT
	REPT JSP_GEOM_CELLSHIFT
	add a,a
	ENDR
	ld (cc_bcol),a
	xor a				; k = 0
	ld (cc_k),a
cb_kloop:
	ld hl,cc_k
	ld a,(cc_bcol)
	add a,(hl)			; A = bc = B0 + k
	sub (ix+7)			; j = bc - c0
	jp c,cb_knext			; bc < c0 -> column not covered
	cp (ix+8)			; j vs w
	jr z,cb_kin
	jp nc,cb_knext			; j > w: bc > c1 -> not covered
cb_kin:
	ld c,a				; C = j
	ld a,(cc_k)			; dst = cc_scratch + k*8
	add a,a
	add a,a
	add a,a
	ld e,a
	ld d,0
	ld hl,cc_scratch
	add hl,de
	ld (cc_dst),hl
	ld e,(ix+5)
	ld d,(ix+6)			; DE = rowgraph
	push ix
	pop hl
	ld a,l
	add a,8
	ld l,a
	jr nc,cb_w
	inc h				; HL -> w (+12)
cb_w:
	ld a,(ix+4)			; kind
	ELSE
;; ===== byte-cell model: one byte column per cell =====
	ld c,a				; C = col - cmin
	ld b,(hl)			; B = kind
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = rowgraph
	inc hl
	ld a,c
	add a,(hl)			; + dj
	inc hl				; HL -> +12 w
	ld c,a				; C = j, the sprite column of the cell
	ld a,b				; A = kind
	ENDIF

	;; ---- the kernel: A = kind, HL -> w, DE = rowgraph, C = j ----
	add a,a				; carry = MASK2 / IMASK, sign = rotated
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	jp c,cc_mask_nr
	CC_DRAW_NR _JSP_DRAW_LOAD1NR
cc_mask_nr:
	CC_DRAW_NR _JSP_DRAW_MASK2NR
	ELSE
	jp c,cc_mask
	jp p,cc_load1_nr
	CC_DRAW_ROT _JSP_DRAW_LOAD1, _JSP_DRAW_LOAD1LB_ALT, 0
cc_load1_nr:
	CC_DRAW_NR _JSP_DRAW_LOAD1NR
cc_mask:
	jp p,cc_mask_nr
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	CC_DRAW_ROT _JSP_DRAW_IMASK, _JSP_DRAW_IMASKLB, 1
cc_mask_nr:
	CC_DRAW_NR _JSP_DRAW_IMASKNR
	ELSE
	CC_DRAW_ROT _JSP_DRAW_MASK2, _JSP_DRAW_MASK2LB_ALT, 0
cc_mask_nr:
	CC_DRAW_NR _JSP_DRAW_MASK2NR
	ENDIF
	ENDIF

cc_kernel_done:
	IFDEF JSP_CELL_MODEL_PIXEL
cb_knext:
	ld hl,cc_k
	inc (hl)
	ld a,(hl)
	cp JSP_GEOM_COLBYTES
	jp c,cb_kloop
	ENDIF

cc_comp_next:
	ld hl,cc_loop_n
	dec (hl)
	jp nz,cc_comp_loop

;; ---- blit the cell at 0xC000 + cell (no attribute on CPC) ----
cc_draw:
	ld a,(cc_covered)
	or a
	ld de,cc_scratch
	jr nz,cc_do_draw		; composited -> draw scratch
	;; uncovered (every covering sprite clipped out): draw BTT tile
	ld hl,(cc_cell)
	add hl,hl
	ld bc,_jsp_btt
	add hl,bc
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = jsp_btt[cell] tile pointer
cc_do_draw:
	;; jsp_draw_screen_tile_saddr: HL = line-0 screen addr, DE = src
	;; (JSP_CELL_BYTES, column-major).  Screen offset = cell << CELLSHIFT
	;; (CELLSHIFT = 0 Model A -> 0xC000 + cell; 1/2 for Model B M1/M0).
	ld hl,(cc_cell)
	REPT JSP_GEOM_CELLSHIFT
	add hl,hl
	ENDR
	ld bc,0xC000
	add hl,bc			; HL = cell line-0 screen address
	call jsp_draw_screen_tile_saddr
	ret

;; ---- cc_seed: cc_scratch = the cell's BTT tile (COLBYTES * 8 bytes) ----
;; Sets cc_covered.  Preserves HL and C.
cc_seed:
	ld a,1
	ld (cc_covered),a
	push hl
	push bc
	ld hl,(cc_cell)
	add hl,hl
	ld de,_jsp_btt
	add hl,de
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = the BTT tile
	ld de,cc_scratch
	;; contiguous copy: LDIs (16 T a byte) beat LDIR (21 T)
	REPT JSP_GEOM_COLBYTES*8
	ldi
	ENDR
	pop bc
	pop hl
	ret

	section data_compiler
cc_row:			db 0
cc_col:			db 0
cc_cell:		dw 0
cc_covered:		db 0
cc_loop_n:		db 0
cc_slot:		dw 0
cc_row_active_n:	db 0
cc_r8:			dw 0		; row * 8 and row * 16, for the rowgraphs of the row
cc_r16:			dw 0
	IFDEF JSP_CELL_MODEL_PIXEL
cc_bcol:		db 0		; B0 = first screen byte-column of the cell
cc_k:			db 0		; byte-column loop index 0..COLBYTES-1
cc_dst:			dw 0		; cc_scratch + k*8 (kernel dst slot)
	ENDIF
;; Wide enough for the cell: COLBYTES*8 = 8 (Model A/M2) or 16/32 (Model B M1/M0).
cc_scratch:		ds JSP_GEOM_COLBYTES*8

;; Reset to 0xFF by jsp_redraw_begin() so the first covered cell of each
;; frame rebuilds the row-sweep set.
_jsp_cc_row_active_row:	db 0xFF

	ENDIF			; IFNDEF CPC_MODE1_MONO
	ENDIF			; JSP_TARGET_CPC
