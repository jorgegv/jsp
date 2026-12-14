;; CPC jsp_covered — sprite loop of a dirty byte and covered-cell compositor
;; (assembly).
;;
;; CPC port of lib/zx/jsp_covered.asm (before its direct-to-screen kernels).
;; The second half of the redraw of a row that sprites cross (the walk is
;; lib/cpc/jsp_redraw.asm): the dirty cells of a DTT byte that are not
;; foreground are looked up in the row's sprite list (the frame entries whose
;; visible rows hold the row, linked by jsp_redraw from rd_smc_head through
;; their next field, ended by rd_list_end).  A cell that no entry of the list
;; holds is a background cell (rd_bg_cell, in jsp_redraw.asm).  A covered
;; cell is composited here:
;;
;;   - seed a scratch with the BTT background tile (8 * COLBYTES bytes)
;;   - composite every covering sprite in z-order (the order of the list),
;;     calling the jsp_draw_* kernels at their register entry points
;;   - copy the scratch to the screen (rd_bg_blit, in jsp_redraw.asm)
;;
;; The CPC has no attribute RAM: no colour merge, no attribute store.
;;
;; Frame entry fields (lib/cpc/jsp_frame.asm), offsets used here:
;;   +4 cmin  +5 ncols  +6 next(w)  +8 kind  +9 rowgraph(w)
;;   +11 dj (byte cell) / c0 (pixel cell)  +12 w  +13 page  +14 rowstride(w)
;;
;; C reference of the loop (B = column of the cell, C = the dirty bits not
;; yet looked at, bit 0 = cell B; never entered with C == 0):
;;
;;   void sprite_row_cell( row, col ) {          // one iteration of rd_spr_bits
;;       covered = 0;
;;       for ( f = head; ; f = f->next ) {
;;           if ( (uint8_t)( col - f->cmin ) >= f->ncols )
;;               continue;                       // column not in the entry
;;           if ( f == rd_list_end )             // ncols 0xFF
;;               break;
;;           if ( !covered++ )
;;               memcpy( cc_scratch, jsp_btt[ cell ], 8 * COLBYTES );
;;           // byte cell: one byte column, j = col - cmin + dj, dst cc_scratch
;;           // pixel cell: every byte column bc = B0 .. B0 + COLBYTES - 1 of
;;           // the cell (B0 = col << CELLSHIFT) with 0 <= j = bc - c0 <= w,
;;           // dst = cc_scratch + 8 * ( bc - B0 )
;;           if ( !( f->kind & 0x40 ) )          // x-aligned (and FAST)
;;               draw_nr( dst, f->rowgraph + j * f->rowstride );
;;           else if ( j == 0 )                  // left border
;;               draw_lb( dst, f->rowgraph, f->page );
;;           else if ( j == f->w )               // right border: last column,
;;               draw_rb( dst, f->rowgraph + ( j - 1 ) * f->rowstride, f->page );
;;           else {                              // middle
;;               left = f->rowgraph + ( j - 1 ) * f->rowstride;
;;               draw( dst, left + f->rowstride, left, f->page );
;;           }
;;       }
;;       if ( !covered )
;;           background_cell( row, col );        // rd_bg_cell
;;       else
;;           copy cc_scratch to the cell's screen address
;;   }

	IFDEF JSP_TARGET_CPC
	IFNDEF CPC_MODE1_MONO		; MONO uses lib/cpc/jsp_covered_mono.asm instead

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLS / COLBYTES / CELLSHIFT

	extern _jsp_btt
	;; lib/cpc/jsp_redraw.asm: the row's first cell, the background cell and
	;; its end, the copy to the screen
	extern rd_row_cell
	extern rd_bg_cell
	extern rd_bg_blit
	extern dc_single		; a cell one sprite covers (lib/cpc/jsp_draw_direct.asm)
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

	public rd_spr_bits
	public rd_smc_head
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

;; CB_DRAW_ROT <prefix>: the rotated cases of one kernel family, pixel cell.
;; In: HL = G (the graph of sprite column j), BC = dst, IX -> the entry's +4.
;; Ends with a jump to cb_done.
	MACRO CB_DRAW_ROT kmid, klb, imask
	LOCAL cb_rot_lb, cb_rot_rb
	ld a,(cb_j)
	or a
	jr z,cb_rot_lb			; j == 0: left border
	cp (ix+8)
	push af				; Z: j == w, right border
	ld e,(ix+10)
	ld d,(ix+11)
	ld a,l
	sub e
	ld e,a
	ld a,h
	sbc a,d
	ld d,a				; DE = G - rowstride: the column on the left
	pop af
	ld a,(ix+9)			; A = rotation page (the flags stay)
	jr z,cb_rot_rb
	call kmid			; middle: HL = this column, DE = the left one
	jp cb_done
cb_rot_rb:
	ex de,hl			; HL = the last column (j - 1 = w - 1)
	IF imask
	call _JSP_DRAW_IMASKRB		; A = page (it takes the next one itself)
	ELSE
	inc a				; the next rotation page
	ld d,a
	call klb
	ENDIF
	jp cb_done
cb_rot_lb:
	ld a,(ix+9)			; A = rotation page
	IF imask
	call klb
	ELSE
	ld d,a
	call klb
	ENDIF
	jp cb_done
	ENDM

;; BC = dst for the kernel
	MACRO CC_LOAD_DST
	IF JSP_GEOM_COLBYTES > 1
	ld bc,(cc_dst)
	ELSE
	ld bc,cc_scratch
	ENDIF
	ENDM

;; ---- sprite loop: the dirty cells of a byte that are not foreground ----
;; Same B and C as the background loop of jsp_redraw.asm, whose cell comes
;; back here (rd_bg_tail); leaves as that loop does, through rd_byte_done.
;; In section smc_user: it holds the patched operand rd_smc_head, and the
;; relative jumps stay in one section.
	section smc_user
rd_spr_next:
	inc b
rd_spr_bits:
	srl c				; CY = dirty?
	jp nc,rd_spr_next

	;; first entry of the row list that holds the cell's column
rd_smc_head:
	ld hl,0				; patched: the row's first entry (its +4), or rd_list_end
cc_first:
	ld a,b
	sub (hl)			; col - cmin
	inc hl
	cp (hl)				; below ncols?
	jr c,cc_first_found
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> the next entry's +4
	jp cc_first
cc_first_found:
	ld e,a
	ld a,(hl)
	inc a				; ncols 0xFF: the end marker
	jp z,rd_bg_cell			; no sprite covers the cell

	;; ---- does another entry of the list hold the column? ----
	push hl				; HL -> the first one's ncols (+5)
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> the next entry's +4
cc_second:
	ld a,b
	sub (hl)			; col - cmin
	inc hl
	cp (hl)				; below ncols?
	jr c,cc_second_found
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> the next entry's +4
	jp cc_second
cc_second_found:
	ld a,(hl)
	inc a				; ncols 0xFF: the end marker, no other one
	pop hl				; HL -> the first one's ncols
	ld a,e				; A = col - cmin (the flags stay)
	jp z,dc_single			; one sprite: straight to the screen
					; (lib/cpc/jsp_draw_direct.asm)

	;; ---- two or more sprites: the scratch starts as the BTT tile ----
	;; The kernels destroy BC: the loop's B and C wait on the stack.
	push bc
	IF JSP_GEOM_COLBYTES > 1
	ld a,b				; B0 = col << CELLSHIFT
	REPT JSP_GEOM_CELLSHIFT
	add a,a
	ENDR
	ld (cc_bcol),a
	ENDIF
	push hl
	ld hl,(rd_row_cell)		; the row's first cell index
	ld c,b
	ld b,0
	add hl,bc			; HL = cell = row * COLS + col
	add hl,hl
	ld bc,_jsp_btt
	add hl,bc			; HL = &jsp_btt[ cell ]
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = the tile
	ld a,e				; A = col - cmin
	ld de,cc_scratch
	;; contiguous copy: LDIs (16 T a byte) beat LDIR (21 T)
	REPT JSP_GEOM_COLBYTES*8
	ldi
	ENDR
	pop hl				; HL -> the entry's ncols (+5)

;; ---- one covering entry: composite its sprite's slice into the scratch ----
;; In: HL -> the entry's ncols (+5), A = col - cmin; the loop's BC on the stack
cc_record:
	inc hl
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = next
	inc hl				; HL -> +8 kind
	push de				; the next entry of the list

	IF JSP_GEOM_COLBYTES > 1	; pixel model, M1 / M0 (M2 pixel has the byte model's geometry)
;; ============================================================
;; Pixel-cell model: the cell spans COLBYTES screen byte columns
;; [B0 .. B0+COLBYTES-1], B0 = col << CELLSHIFT; the sprite's footprint
;; covers byte columns c0 .. c0 + w.  The byte columns of the cell in it are
;; one range, found once: from lo = max( B0, c0 ) (sprite column j0 =
;; lo - c0, scratch slot lo - B0), n = min( B0 + COLBYTES - 1 - lo, w - j0 )
;; + 1 of them (the cell is covered, so lo <= c0 + w).  Each is composited,
;; sprite column j, graph G = rowgraph + j * rowstride, into its slot.
;; ============================================================
	dec hl
	dec hl
	dec hl
	dec hl
	push hl
	pop ix				; IX -> +4: (ix+4) kind, (ix+5) rowgraph,
					; (ix+7) c0, (ix+8) w, (ix+9) page,
					; (ix+10) rowstride (the kernels preserve IX)
	ld a,(cc_bcol)
	sub (ix+7)			; B0 - c0
	jr nc,cb_lo_b0
	neg				; B0 < c0: lo = c0, the slot c0 - B0
	ld e,a
	xor a				; j0 = 0
	jr cb_lo
cb_lo_b0:
	ld e,0				; lo = B0: slot 0, j0 = B0 - c0
cb_lo:
	ld (cb_j),a
	ld c,a				; C = j0
	ld a,(ix+8)
	sub c
	ld d,a				; D = w - j0
	ld a,JSP_GEOM_COLBYTES-1
	sub e				; A = COLBYTES - 1 - slot
	cp d
	jr c,cb_nset
	ld a,d
cb_nset:
	inc a
	ld (cb_n),a			; n
	ld a,e				; dst = cc_scratch + slot * 8
	add a,a
	add a,a
	add a,a
	ld e,a
	ld d,0
	ld hl,cc_scratch
	add hl,de
	ld (cc_dst),hl
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	ld a,c
	or a
	jr z,cb_col
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
cb_g0:
	add hl,de
	dec c
	jr nz,cb_g0			; HL = G = rowgraph + j0 * rowstride
cb_col:
	ld (cb_g),hl
	ld bc,(cc_dst)			; BC = dst
	ld a,(ix+4)			; kind
	add a,a				; carry = MASK2 / IMASK, sign = rotated
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	jr c,cb_mask_nr
	call _JSP_DRAW_LOAD1NR
	jp cb_done
cb_mask_nr:
	call _JSP_DRAW_MASK2NR
	ELSE
	jp c,cb_mask
	jp p,cb_load1_nr
	CB_DRAW_ROT _JSP_DRAW_LOAD1, _JSP_DRAW_LOAD1LB_ALT, 0
cb_load1_nr:
	call _JSP_DRAW_LOAD1NR
	jp cb_done
cb_mask:
	jp p,cb_mask_nr
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	CB_DRAW_ROT _JSP_DRAW_IMASK, _JSP_DRAW_IMASKLB, 1
cb_mask_nr:
	call _JSP_DRAW_IMASKNR
	ELSE
	CB_DRAW_ROT _JSP_DRAW_MASK2, _JSP_DRAW_MASK2LB_ALT, 0
cb_mask_nr:
	call _JSP_DRAW_MASK2NR
	ENDIF
	ENDIF
cb_done:
	ld hl,cb_n
	dec (hl)
	jp z,cc_kernel_done		; the range is done
	ld hl,cb_j
	inc (hl)			; j + 1
	ld hl,(cc_dst)
	ld de,8
	add hl,de
	ld (cc_dst),hl			; the next slot
	ld hl,(cb_g)
	ld e,(ix+10)
	ld d,(ix+11)
	add hl,de			; G + rowstride
	jp cb_col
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

	ENDIF			; JSP_GEOM_COLBYTES > 1

cc_kernel_done:

	;; ---- the other entries of the list that hold the cell's column ----
	pop hl				; HL -> the next entry's +4
	pop bc
	push bc				; B = col
cc_more:
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jr c,cc_more_found
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	jp cc_more
cc_more_found:
	ld e,a
	ld a,(hl)
	inc a				; ncols 0xFF: the end marker
	ld a,e
	jp nz,cc_record

	;; ---- end marker: copy the scratch to the screen ----
	pop bc				; the loop's B and C
	ld hl,(rd_row_cell)
	ld e,b
	ld d,0
	add hl,de			; HL = cell
	ld de,cc_scratch
	jp rd_bg_blit			; then the next dirty cell (rd_bg_done)

	section data_compiler
	IF JSP_GEOM_COLBYTES > 1
cc_bcol:		db 0		; B0 = first screen byte-column of the cell
cb_j:			db 0		; sprite column of the byte column
cb_n:			db 0		; byte columns left in the range
cb_g:			dw 0		; G: graph of sprite column j for the row
cc_dst:			dw 0		; the byte column's scratch slot (kernel dst)
	ENDIF
;; Wide enough for the cell: COLBYTES*8 = 8 (Model A/M2) or 16/32 (Model B M1/M0).
cc_scratch:		ds JSP_GEOM_COLBYTES*8

	ENDIF			; IFNDEF CPC_MODE1_MONO
	ENDIF			; JSP_TARGET_CPC
