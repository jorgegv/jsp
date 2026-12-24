;; CPC jsp_covered — sprite loop of a dirty byte and covered-cell compositor
;; (assembly).
;;
;; CPC port of lib/zx/jsp_covered.asm.
;; The second half of the redraw of a row that sprites cross (the walk is
;; lib/cpc/jsp_redraw.asm): the dirty cells of a DTT byte that are not
;; foreground are looked up in the row's sprite list (the frame entries whose
;; visible rows hold the row, linked by jsp_redraw from rd_smc_head through
;; their next field, ended by rd_list_end).  A cell that no entry of the list
;; holds is a background cell (rd_bg_cell, in jsp_redraw.asm).  A cell that
;; one entry holds is drawn straight to the screen (dc_single, in
;; lib/cpc/jsp_draw_direct.asm).  A cell that two or more hold (T11):
;;
;;   - the top sprite (the last covering entry) is drawn straight to the
;;     screen by the kernels of lib/cpc/jsp_draw_direct.asm, with a scratch
;;     as its background (dc_top / dc_single_bg)
;;   - the sprites below it are composited first, in z-order (the order of
;;     the list), into that scratch (8 * COLBYTES bytes), calling the
;;     jsp_draw_* kernels at their register entry points; the scratch starts
;;     as the BTT tile, unless a LOAD1 sprite below the top one fills the
;;     cell: compositing then starts at the topmost such sprite, which hides
;;     everything below it
;;   - a LOAD1 top sprite that fills the cell is drawn alone (dc_single)
;;
;; The CPC has no attribute RAM: no colour merge, no attribute store.
;;
;; MONO (CPC_MODE1_MONO, stage C5, X5): the same, with MONO's kernels
;; (lib/cpc/jsp_draw_mono.asm: dc_single, dc_top, dc_single_bg, and mc_col
;; for the sprites below the top one); the scratch holds Mode-1 bytes and
;; starts as the 1bpp tile expanded (its high half in an even column, its
;; low half in an odd one; both, one per slot, in the pixel model).
;;
;; Frame entry fields (lib/cpc/jsp_frame.asm), offsets used here:
;;   +4 cmin  +5 ncols  +6 next(w)  +8 kind  +9 rowgraph(w)
;;   +11 dj (byte cell) / c0 (pixel cell)  +12 w  +13 page  +14 rowstride(w)
;;
;; C reference of the loop (B = column of the cell, C = the dirty bits not
;; yet looked at, bit 0 = cell B; never entered with C == 0):
;;
;;   void sprite_row_cell( row, col ) {          // one iteration of rd_spr_bits
;;       n = the entries of the list that hold the column, in list order:
;;           (uint8_t)( col - f->cmin ) < f->ncols, the end marker aside
;;           (a list of one entry: the scan stops at the first one found,
;;           rd_smc_one)
;;       if ( n == 0 )
;;           background_cell( row, col );        // rd_bg_cell
;;       else if ( n == 1 )
;;           single_sprite_cell( f, screen, jsp_btt[ cell ] );   // dc_single
;;       else {
;;           top = the last of them;
;;           start = the last of them that is LOAD1 and fills the cell
;;               (pixel cell: c0 <= B0 && c0 + w >= B0 + COLBYTES - 1), or
;;               the first of them if there is none
;;           if ( start == top )                 // LOAD1 on top
;;               single_sprite_cell( top, screen, jsp_btt[ cell ] );
;;           else {
;;               if ( start is not LOAD1 )
;;                   memcpy( cc_scratch, jsp_btt[ cell ], 8 * COLBYTES );
;;               for ( f = start .. the one below top, covering only )
;;                   composite( f, cc_scratch );         // cc_record
;;               single_sprite_cell( top, screen, cc_scratch );
;;           }
;;       }
;;   }
;;
;;   // composite: the cell's byte columns in the sprite into the scratch
;;   void composite( f, dst ) {
;;       // byte cell: one byte column, j = col - cmin + dj, dst cc_scratch
;;       // pixel cell: every byte column bc = B0 .. B0 + COLBYTES - 1 of
;;       // the cell (B0 = col << CELLSHIFT) with 0 <= j = bc - c0 <= w,
;;       // dst = cc_scratch + 8 * ( bc - B0 )
;;       if ( !( f->kind & 0x40 ) )              // x-aligned (and FAST)
;;           draw_nr( dst, f->rowgraph + j * f->rowstride );
;;       else if ( j == 0 )                      // left border
;;           draw( dst, f->rowgraph, dummy, f->page );
;;       else if ( j == f->w )                   // right border: last column
;;           draw( dst, dummy, f->rowgraph + ( j - 1 ) * f->rowstride, f->page );
;;       else {                                  // middle
;;           left = f->rowgraph + ( j - 1 ) * f->rowstride;
;;           draw( dst, left + f->rowstride, left, f->page );
;;       }
;;   }

	IFDEF JSP_TARGET_CPC

	INCLUDE "jsp_cpc_geom.inc"	; JSP_GEOM_COLS / COLBYTES / CELLSHIFT

	extern _jsp_btt
	;; lib/cpc/jsp_redraw.asm: the row's first cell, the background cell and
	;; its end, the copy to the screen
	extern rd_row_cell
	extern rd_bg_cell
	;; a cell one sprite covers, and the top sprite of a cell with more
	;; (lib/cpc/jsp_draw_direct.asm; MONO: lib/cpc/jsp_draw_mono.asm)
	extern dc_single
	IF JSP_GEOM_COLBYTES > 1
	extern dc_single_bg
	ELSE
	extern dc_top
	ENDIF
	IFDEF CPC_MODE1_MONO
	;; MONO: a sprite's byte column composited into a Mode-1 scratch slot
	;; (lib/cpc/jsp_draw_mono.asm)
	extern mc_col
	IFDEF JSP_MONO_PENS
	extern mp_cell			; (lib/cpc/jsp_mono_pens.inc)
	public cc_start
	public cc_cnt
	ENDIF
	ELSE
	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST
	; FAST (byte-aligned): only the no-rotate kernels exist; the rotating
	; kernels are not assembled (see lib/cpc/jsp_draw_*.asm).
	extern _JSP_DRAW_LOAD1NR
	extern _JSP_DRAW_MASK2NR
	ELSE
	extern _JSP_DRAW_LOAD1
	extern _JSP_DRAW_LOAD1NR
	; The transparent kernel family is MASK2 normally, or IMASK (graph-only,
	; LUT-derived mask) in _IMASK builds.
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	extern _JSP_DRAW_IMASK
	extern _JSP_DRAW_IMASKNR
	ELSE
	extern _JSP_DRAW_MASK2
	extern _JSP_DRAW_MASK2NR
	ENDIF
	ENDIF
	ENDIF

	public rd_spr_bits
	public rd_smc_head
	public rd_smc_one
	public cc_second_go
	IFNDEF JSP_MONO_PENS
	public cc_scratch		; compositing buffer; the scratch kernels get
					; it (or a slot of it) in BC
	ENDIF
	;; and, declared at their labels, the hot internal entry points: map-based
	;; profilers book an address under the public label at or below it

;; The kernels, at their register entry points (no arguments on the stack):
;;   mid       A = rotation page, HL = graph, DE = graph of the column on the
;;             left, BC = dst
;;   nr        HL = graph, BC = dst
;; dst is cc_scratch (byte cell) or the byte column's slot of it (pixel
;; cell).  The kernels destroy A, BC, DE, HL (and IY in some): nothing is
;; kept in them.
;;
;; A border column is drawn by the middle kernel next to a dummy column
;; (cc_dummy_m2: (mask 0xFF, graph 0) pairs; cc_dummy_0: graph 0): the left
;; border is ( this, left = dummy ), the right border ( this = dummy, left =
;; the last column ).  That is what the border kernels drew, because every
;; CPC rotation page pair has CARRY( p, 0xFF ) = ~IN( p, 0xFF ) and
;; IN( p, 0 ) = CARRY( p, 0 ) = 0 (a rotation moves every pixel either into
;; the byte or out of it).

;; CC_DRAW_ROT <middle kernel>, <dummy column>: a rotated sprite.
;; In: HL -> w (+12), DE = rowgraph, C = j, BC is reloaded.  Ends with a jump
;; to cc_kernel_done.
	MACRO CC_DRAW_ROT kmid, dummy
	LOCAL cc_rot_lb, cc_rot_mul, cc_rot_left, cc_rot_go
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
	ex de,hl			; HL = rowgraph, DE = rowstride
	push af				; Z: right border
	dec c
	jr z,cc_rot_left
cc_rot_mul:
	add hl,de
	dec c
	jr nz,cc_rot_mul		; HL = left = rowgraph + (j - 1) * rowstride
cc_rot_left:
	pop af
	ld a,b				; A = rotation page
	ex de,hl			; DE = left, HL = rowstride
	add hl,de			; HL = this = left + rowstride
	jr nz,cc_rot_go
	ld hl,dummy			; right border: this = the dummy column
	jr cc_rot_go
cc_rot_lb:
	inc hl
	ld a,(hl)			; A = rotation page
	ex de,hl			; HL = this = rowgraph
	ld de,dummy			; left border: left = the dummy column
cc_rot_go:
	CC_LOAD_DST
	call kmid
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

;; CB_DRAW_ROT <middle kernel>, <dummy column>: a rotated sprite, pixel cell.
;; In: HL = G (the graph of sprite column j), BC = dst, IX -> the entry's +4.
;; Ends with a jump to cb_done.
	MACRO CB_DRAW_ROT kmid, dummy
	LOCAL cb_rot_lb, cb_rot_go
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
	jr nz,cb_rot_go
	ld hl,dummy			; right border: this = the dummy column
	jr cb_rot_go
cb_rot_lb:
	ld a,(ix+9)			; A = rotation page
	ld de,dummy			; left border: left = the dummy column
cb_rot_go:
	call kmid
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
	public cc_first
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
	ld a,e				; A = col - cmin
	;; a row list of one entry (stage C6): no other entry can hold the
	;; column, the cell is a single-sprite cell
rd_smc_one:
	jp cc_second_go			; patched: dc_single (the row's list has one
					; entry) or cc_second_go (more)

	;; ---- does another entry of the list hold the column? ----
cc_second_go:
	push hl				; HL -> the first one's ncols (+5)
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> the next entry's +4
	public cc_second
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

	;; ---- two or more sprites (T11) ----
	;; In: HL -> the first covering entry's ncols (+5), A = its col - cmin.
	;; First pass over the covering entries: the top one (the last of the
	;; list) and start, the topmost LOAD1 entry that fills the cell (a
	;; LOAD1 sprite writes every byte of its byte columns: nothing below it
	;; shows), or the first entry if there is none.  D counts the entries
	;; from start to the top.  The kernels destroy BC: the loop's B and C
	;; wait on the stack.
	push bc
	IF JSP_GEOM_COLBYTES > 1
	ld a,b				; B0 = col << CELLSHIFT
	REPT JSP_GEOM_CELLSHIFT
	add a,a
	ENDR
	ld (cc_bcol),a
	ENDIF
	ld a,e
	ld (cc_start),hl
	ld (cc_starta),a
	ld d,0
	ld c,1				; C = 1: the scratch is seeded with the tile
	public cc_m_entry
cc_m_entry:				; HL -> a covering entry's ncols (+5), A = col - cmin
	push hl
	pop ix				; IX -> +5: the top one so far
	ld iyl,a			; IYL = its col - cmin
	bit 7,(ix+3)			; kind: MASK2 / IMASK?
	jr nz,cc_m_count
	IF JSP_GEOM_COLBYTES > 1
	ld a,(cc_bcol)
	sub (ix+6)			; j0 = B0 - c0
	jr c,cc_m_count			; the sprite starts right of the cell's first byte column
	neg
	add a,(ix+7)			; w - j0 (the cell is covered: j0 <= w)
	cp JSP_GEOM_COLBYTES-1
	jr c,cc_m_count			; ... or ends left of its last one
	ENDIF
	ld (cc_start),hl		; a LOAD1 sprite that fills the cell
	ld a,iyl
	ld (cc_starta),a
	ld d,0
	ld c,d				; C = 0: no seed
cc_m_count:
	inc d
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> the next entry's +4
cc_m_scan:
	ld a,b
	sub (hl)			; col - cmin
	inc hl
	cp (hl)				; below ncols?
	jr c,cc_m_found
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> the next entry's +4
	jp cc_m_scan
cc_m_found:
	ld e,a
	ld a,(hl)
	inc a				; ncols 0xFF: the end marker
	ld a,e
	jr nz,cc_m_entry

	;; IX -> the top entry's ncols (+5), IYL = its col - cmin
	dec d
	jr nz,cc_m_below
	;; the top one is a LOAD1 sprite that fills the cell: drawn alone,
	;; straight to the screen
	ld a,iyl
	pop bc				; the loop's B and C
	push ix
	pop hl
	jp dc_single

	;; D sprites below the top one, from start, are composited in the
	;; scratch; the top one is then drawn straight to the screen with the
	;; scratch as its background (cc_top_draw)
cc_m_below:
	IFDEF JSP_MONO_PENS
	jp mp_cell			; (lib/cpc/jsp_mono_pens.inc)
	ELSE
	ld (cc_top),ix
	ld a,iyl
	ld (cc_topa),a
	ld a,d
	ld (cc_cnt),a
	dec c
	jr nz,cc_m_noseed		; start is a LOAD1 sprite: no seed
	;; the scratch starts as the BTT tile
	ld hl,(rd_row_cell)		; the row's first cell index
	ld c,b
	ld b,0
	add hl,bc			; HL = cell = row * COLS + col
	add hl,hl
	ld de,_jsp_btt
	add hl,de			; HL = &jsp_btt[ cell ] (C = col stays)
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL = the tile
	IFDEF CPC_MODE1_MONO
	;; MONO: the 1bpp tile expanded to Mode-1 bytes (its high nibble):
	;; the tile's high half in an even column (pixel cell: slot 0), its
	;; low half in an odd one (slot 1)
	ld de,cc_scratch
	ld b,8
	IF JSP_GEOM_COLBYTES > 1
cc_m_seed:
	ld a,(hl)
	and 0xF0
	ld (de),a			; slot 0
	ld a,(hl)
	add a,a
	add a,a
	add a,a
	add a,a
	push hl
	ld hl,8
	add hl,de
	ld (hl),a			; slot 1
	pop hl
	inc hl
	inc de
	djnz cc_m_seed
	ELSE
	bit 0,c				; C = col
	jr nz,cc_m_seed_odd
cc_m_seed_even:
	ld a,(hl)
	and 0xF0
	ld (de),a
	inc hl
	inc de
	djnz cc_m_seed_even
	jr cc_m_noseed
cc_m_seed_odd:
	ld a,(hl)
	add a,a
	add a,a
	add a,a
	add a,a
	ld (de),a
	inc hl
	inc de
	djnz cc_m_seed_odd
	ENDIF
	ELSE
	ld de,cc_scratch
	;; contiguous copy: LDIs (16 T a byte) beat LDIR (21 T)
	REPT JSP_GEOM_COLBYTES*8
	ldi
	ENDR
	ENDIF
cc_m_noseed:
	ld hl,(cc_start)		; HL -> start's ncols (+5)
	ld a,(cc_starta)		; A = its col - cmin

;; ---- one covering entry: composite its sprite's slice into the scratch ----
;; In: HL -> the entry's ncols (+5), A = col - cmin; the loop's BC on the stack
	public cc_record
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
	IFNDEF CPC_MODE1_MONO		; (MONO's mc_col finds its graphic from j)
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
	ENDIF
cb_col:
	IFDEF CPC_MODE1_MONO
	ld a,(cb_j)
	ld e,a				; E = j
	ld iy,(cc_dst)			; IY = the slot
	call mc_col
	ELSE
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
	CB_DRAW_ROT _JSP_DRAW_LOAD1, cc_dummy_0
cb_load1_nr:
	call _JSP_DRAW_LOAD1NR
	jp cb_done
cb_mask:
	jp p,cb_mask_nr
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	CB_DRAW_ROT _JSP_DRAW_IMASK, cc_dummy_0
cb_mask_nr:
	call _JSP_DRAW_IMASKNR
	ELSE
	CB_DRAW_ROT _JSP_DRAW_MASK2, cc_dummy_m2
cb_mask_nr:
	call _JSP_DRAW_MASK2NR
	ENDIF
	ENDIF
	ENDIF				; MONO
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
	IFNDEF CPC_MODE1_MONO
	ld hl,(cb_g)
	ld e,(ix+10)
	ld d,(ix+11)
	add hl,de			; G + rowstride
	ENDIF
	jp cb_col
	ELSE
;; ===== byte-cell model: one byte column per cell =====
	IFDEF CPC_MODE1_MONO
	dec hl
	dec hl
	dec hl
	dec hl
	push hl
	pop ix				; IX -> +4
	add a,(ix+7)
	ld e,a				; E = j = col - cmin + dj
	ld iy,cc_scratch
	call mc_col
	jp cc_kernel_done
	ELSE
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
	CC_DRAW_ROT _JSP_DRAW_LOAD1, cc_dummy_0
cc_load1_nr:
	CC_DRAW_NR _JSP_DRAW_LOAD1NR
cc_mask:
	jp p,cc_mask_nr
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	CC_DRAW_ROT _JSP_DRAW_IMASK, cc_dummy_0
cc_mask_nr:
	CC_DRAW_NR _JSP_DRAW_IMASKNR
	ELSE
	CC_DRAW_ROT _JSP_DRAW_MASK2, cc_dummy_m2
cc_mask_nr:
	CC_DRAW_NR _JSP_DRAW_MASK2NR
	ENDIF
	ENDIF
	ENDIF				; MONO

	ENDIF			; JSP_GEOM_COLBYTES > 1

cc_kernel_done:

	;; ---- the next entry of the list that holds the cell's column, up to
	;; the top one (which is always further: no end marker is met) ----
	pop hl				; HL -> the next entry's +4
	pop bc
	push bc				; B = col
	ld a,(cc_cnt)
	dec a
	jr z,cc_top_draw		; the sprites below the top one are done
	ld (cc_cnt),a
cc_more:
	ld a,b
	sub (hl)
	inc hl
	cp (hl)
	jp c,cc_record			; A = col - cmin, HL -> its ncols
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	jp cc_more

	;; ---- the top sprite, straight to the screen over the scratch ----
	public cc_top_draw
cc_top_draw:
	IF JSP_GEOM_COLBYTES > 1
	ld hl,(cc_top)
	dec hl
	push hl
	pop ix				; IX -> the top entry's +4
	ld hl,(rd_row_cell)
	ld e,b
	ld d,0
	add hl,de			; HL = cell
	ld de,cc_scratch		; its background
	jp dc_single_bg
	ELSE
	ld hl,(cc_top)			; HL -> the top entry's ncols (+5)
	ld a,(cc_topa)			; A = its col - cmin
	jp dc_top
	ENDIF
	ENDIF				; JSP_MONO_PENS

	IF CPC_MODE0_FAST || CPC_MODE1_FAST || CPC_MODE2_FAST || CPC_MODE1_MONO
	ELSE
	section code_compiler
;; the dummy columns of a border (read only)
cc_dummy_0:		defs 8, 0	; LOAD1 / IMASK: no graph
	IF CPC_MODE0_IMASK || CPC_MODE1_IMASK
	ELSE
cc_dummy_m2:		defb 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0	; MASK2: transparent
			defb 0xFF, 0, 0xFF, 0, 0xFF, 0, 0xFF, 0
	ENDIF
	ENDIF

	section data_compiler
cc_start:		dw 0		; start: the first entry composited (its +5)
cc_starta:		db 0		; its col - cmin
	IFNDEF JSP_MONO_PENS
cc_top:			dw 0		; the top entry (its +5)
cc_topa:		db 0		; its col - cmin
	ENDIF
cc_cnt:			db 0		; entries below the top one left to composite
	IF JSP_GEOM_COLBYTES > 1
cc_bcol:		db 0		; B0 = first screen byte-column of the cell
	ENDIF
	IFNDEF JSP_MONO_PENS
	IF JSP_GEOM_COLBYTES > 1
cb_j:			db 0		; sprite column of the byte column
cb_n:			db 0		; byte columns left in the range
cb_g:			dw 0		; G: graph of sprite column j for the row
					; (not used by MONO)
cc_dst:			dw 0		; the byte column's scratch slot (kernel dst)
	ENDIF
;; Wide enough for the cell: COLBYTES*8 = 8 (Model A/M2) or 16/32 (Model B M1/M0).
cc_scratch:		ds JSP_GEOM_COLBYTES*8
	ENDIF				; JSP_MONO_PENS

	ENDIF			; JSP_TARGET_CPC
