;; CPC jsp_mono_pens — JSP_MONO_PENS: MONO sprites in pen 1, 2 or 3.  Included
;; by lib/cpc/jsp_draw_mono.asm, in the place of its kernels.
;;
;; The graphics stay 1bpp; the pen is the sprite's color & 3 (0: pen 1), bits
;; 1-0 of the frame entry's kind.  Tiles stay in pen 1.
;;
;; A cell is drawn whole.  A line of it is one 1bpp byte per bit plane of the
;; pens, P0 (bit 0: pens 1, 3) and P1 (bit 1: pens 2, 3); the tile is P0 = its
;; byte, P1 = 0.  A sprite with mask M and graph g, shifted to the cell, gives
;;
;;   P0 = ( P0 & M ) | g, then ^ g if the pen is 2
;;   P1 = ( P1 & M ) | g, then ^ g if the pen is 1
;;
;; A Mode-1 byte has bit 0 of its 4 pixels' pens in the high nibble and bit 1
;; in the low one: the two screen bytes of a line are
;;
;;   ( P0 & 0xF0 ) | ( P1 >> 4 )   and   ( P0 << 4 ) | ( P1 & 0x0F )
;;
;; The cell shows the source columns p (this) and p - 1 (left), a column
;; outside the sprite being a transparent dummy.  With IN / CARRY of xrot
;; (IN( v ) = v, CARRY( v ) = 0 if it is 0: no table):
;;
;;   pixel cell: p = col - ( c0 >> 1 ), odd = c0 & 1 (4 pixels more)
;;     even:  R = IN( this ) | CARRY( left )
;;     odd:   R, its nibbles exchanged = ( ( IN( this ) | CARRY( left ) ) & 0xF0 )
;;                                       | ( IN( left ) & 0x0F )
;;   byte cell: j = col - c0, p = j >> 1, odd = j & 1; the cell shows one
;;   nibble of R = IN( this ) | CARRY( left ): the high one, odd: the low one
;;
;; An odd kernel works with the nibbles exchanged up to the screen bytes.
;; Precondition: sprites of fewer than 128 graphic columns.
;;
;; JSP_MONO_SECOND_PEN: a pixel of a MASK2 sprite with mask 1 and graph 1 is
;; drawn in the second pen, one for all the sprites (jsp_mono_second_pen).  In each
;; plane, with A = the sprite's pen's bit and B = the second pen's,
;;
;;   P = ( P | g ), then  & M, | g  if A and B are 1    & M, ^ g  if only A
;;                        & M       if only B is        ^ g, & M  if none
;;
;; and the two instructions are patched in the code (mp_ops): C = M, L = g.
;;
;; Registers: the alternate BC, DE and HL are used (BC' = the tile, HL' = the
;; screen, DE' = the step to its next line).

	extern cc_start			; (lib/cpc/jsp_covered.asm)
	extern cc_cnt

	public dc_single
	public mp_cell			; (lib/cpc/jsp_covered.asm)

	defc MP_PIXEL = JSP_GEOM_COLBYTES - 1	; 1: pixel cell, 0: byte cell

;; lines per turn of a kernel's loop: 1, 2 or 4 (more: faster and longer).
;; JSP_LONE_SPRITES: few cells come here
	IFDEF JSP_LONE_SPRITES
	defc MP_LINES = 1
	ELSE
	defc MP_LINES = 2
	ENDIF

	defc MP_XOR_L = 0xAD		; opcodes to patch: XOR L ( ^ g ),
	defc MP_LD_L_B = 0x68		; LD L,B ( B = 0 ), NOP
	defc MP_NOP = 0

	IFDEF JSP_MONO_SECOND_PEN
	public mp_pens			; (lib/cpc/jsp_lone.asm)
	public mp_ops
	public _jsp_mono_second_pen

	section data_compiler
_jsp_mono_second_pen:
	defb 1

	section code_compiler
;; ---- A = the pen A (0: 1) and, in bits 3-2, the second.  Uses L ----
mp_pens:
	and 3
	jr nz,mp_pens_go
	inc a
mp_pens_go:
	ld l,a
	ld a,(_jsp_mono_second_pen)
	add a,a
	add a,a
	or l
	ret

;; ---- the instructions for the pens A: HL = plane 0's, DE = plane 1's.  Keeps
;; BC ----
mp_ops:
	push af
	rrca
	call mp_op
	ex de,hl
	pop af
mp_op:					; bit 0: the sprite's pen's bit, 2: the second's
	and 5
	ld hl,mp_optab
	add a,l
	ld l,a
	adc a,h
	sub l
	ld h,a
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a
	ret
mp_optab:
	xor l				; 0: XOR L, AND C
	and c				; 1: AND C, XOR L
	xor l
	nop				; (no entry)
	nop				; 4: NOP, AND C
	and c				; 5: AND C, OR L
	or l
	ENDIF

	section smc_user

	MACRO NIB_SWAP
	rrca
	rrca
	rrca
	rrca
	ENDM

;; ---- A = R of the bytes at DE (this; stepped) and IX + ofs (left).  H =
;; rotation page.  Uses L ----
	MACRO MP_FETCH rot, odd, ofs
	ld a,(de)
	inc de
	IF rot
	ld l,a
	ld a,(hl)			; IN( this )
	inc h
	ld l,(ix+ofs)
	or (hl)				; | CARRY( left )
	dec h
	IF odd && MP_PIXEL
	xor (hl)
	and 0xF0
	xor (hl)			; the low nibble of IN( left )
	ENDIF
	ELSE
	IF odd && MP_PIXEL
	xor (ix+ofs)
	and 0xF0
	xor (ix+ofs)
	ENDIF
	ENDIF
	ENDM

;; ---- a line to the screen.  hi, lo, mask: c, l, 0x0F (C = P0, L = P1);
;; odd: l, c, 0xF0 (both with their nibbles exchanged).  step: added to IX,
;; if not 0 (B = 0).  Leaves the alternate set in, HL' on the next line ----
	MACRO MP_OUT hi, lo, mask, step
	ld a,lo
	NIB_SWAP
	xor hi
	and mask
	xor hi				; the first byte
	IF MP_PIXEL
	exx
	ld (hl),a
	inc l
	exx
	xor hi
	NIB_SWAP
	xor lo				; the second
	ENDIF
	IF step
	IFDEF JSP_MONO_SECOND_PEN
	ld bc,step
	ELSE
	ld c,step
	ENDIF
	add ix,bc
	ENDIF
	exx
	ld (hl),a
	add hl,de
	ENDM

;; ---- a cell under one MASK2 sprite, straight to the screen.  In: A = the
;; opcode of the pen, DE = this, IX = left, H = rotation page, BC' = the tile,
;; HL', DE' ----
	IFNDEF JSP_MONO_SECOND_PEN
	MACRO MP_KERNEL rot, odd, loop, op, op2
	REPTI n, 0, 1, 2, 3
	IF n = 0
	ld (op),a
	ELSE
	IF n < MP_LINES
	ld (op + n * ( op2 - op )),a
	ENDIF
	ENDIF
	ENDR
	ld iyl,8 / MP_LINES
	ld b,0
	exx
loop:
	REPTI n, 0, 1, 2, 3
	IF n < MP_LINES
	ld a,(bc)
	inc bc
	exx
	IF odd && MP_PIXEL
	NIB_SWAP
	ENDIF
	ld c,a				; the tile
	MP_FETCH rot, odd, 2*n		; M
	and c
	ld c,a
	MP_FETCH rot, odd, 2*n+1	; g
	ld l,a				; P1
	or c
	IF n = 0
op:
	ENDIF
	IF n = 1
op2:
	ENDIF
	nop				; patched: the pen
	ld c,a				; P0
	IF odd
	MP_OUT l, c, 0xF0, ( n = MP_LINES - 1 ) * 2 * MP_LINES
	ELSE
	MP_OUT c, l, 0x0F, ( n = MP_LINES - 1 ) * 2 * MP_LINES
	ENDIF
	ENDIF
	ENDR
	dec iyl
	jp nz,loop
	jp mp_done
	ENDM

	ELSE
;; ---- the same with the second pen.  The instructions of the pens are patched
;; before (mp_patch), so A is not used ----
	MACRO MP_KERNEL rot, odd, loop, op, op2
	ld iyl,8 / MP_LINES
loop:
	REPTI n, 0, 1, 2, 3
	IF n < MP_LINES
	MP_FETCH rot, odd, 2*n		; M
	ld c,a
	MP_FETCH rot, odd, 2*n+1	; g
	ld l,a
	IF n = 0
op:
	ENDIF
	IF n = 1
op2:
	ENDIF
	defb 0, 0			; patched: plane 1
	ld b,a				; P1
	exx
	ld a,(bc)			; the tile
	inc bc
	exx
	IF odd && MP_PIXEL
	NIB_SWAP
	ENDIF
	or l
	defb 0, 0			; patched: plane 0
	ld c,a				; P0
	IF odd
	MP_OUT b, c, 0xF0, ( n = MP_LINES - 1 ) * 2 * MP_LINES
	ELSE
	MP_OUT c, b, 0x0F, ( n = MP_LINES - 1 ) * 2 * MP_LINES
	ENDIF
	exx
	ENDIF
	ENDR
	dec iyl
	jp nz,loop
	jp mp_done_exx
	ENDM

;; ---- HL, DE = the instructions of planes 0 and 1, to a kernel ----
	MACRO MP_PATCH odd, op, op2
	ld (op),de
	ld (op + 8 + 4 * odd * MP_PIXEL),hl
	IF MP_LINES > 1
	ld (op2),de
	ld (op2 + 8 + 4 * odd * MP_PIXEL),hl
	ENDIF
	ENDM
	ENDIF

;; ====================================================================
;; dc_single: a cell only one sprite covers.  In: HL -> the entry's ncols
;; (+5), B = col, C = the dirty bits not yet looked at
;; ====================================================================
dc_single:
	push bc				; the loop's B and C
	dec hl
	push hl
	pop ix				; IX -> +4
	call mp_tile
	bit 7,(ix+4)
	jp z,mp_load1
	IF MP_PIXEL = 0
	ld a,(ix+7)
	sub (ix+0)
	rra				; carry: odd columns, j and col, differ
	call c,mp_tile_swap
	ENDIF
	IFDEF JSP_MONO_SECOND_PEN
	ld a,(ix+4)
	call mp_pens
	ld hl,mp_last
	cp (hl)
	call nz,mp_patch
	call mp_cols
	ELSE
	call mp_cols
	ld a,c
	rra
	ld a,MP_XOR_L
	jr nc,mp_go			; pen 2
	bit 1,c
	ld a,MP_NOP
	jr nz,mp_go			; pen 3
	ld a,MP_LD_L_B			; pen 1
mp_go:
	ENDIF
	bit 6,c
	jp z,mp_nr
	bit 5,c
	jp nz,mp_ro
	MP_KERNEL 1, 0, mp_re_line, mp_re_op, mp_re_op2
	public mp_ro
mp_ro:
	MP_KERNEL 1, 1, mp_ro_line, mp_ro_op, mp_ro_op2
	public mp_nr
mp_nr:
	bit 5,c
	jp nz,mp_no
	MP_KERNEL 0, 0, mp_ne_line, mp_ne_op, mp_ne_op2
	public mp_no
mp_no:
	MP_KERNEL 0, 1, mp_no_line, mp_no_op, mp_no_op2

	IFDEF JSP_MONO_SECOND_PEN
mp_last:	defb 0			; the pens in the kernels
mp_patch:				; A = other pens, HL -> mp_last
	ld (hl),a
	call mp_ops
	MP_PATCH 0, mp_re_op, mp_re_op2
	MP_PATCH 1, mp_ro_op, mp_ro_op2
	MP_PATCH 0, mp_ne_op, mp_ne_op2
	MP_PATCH 1, mp_no_op, mp_no_op2
	ret
	ENDIF

mp_load1:				; LOAD1: as a cell of one entry
	push ix
	pop hl
	ld d,0
	jr mp_cell_1

;; ====================================================================
;; mp_cell: a cell under several sprites.  In: (cc_start) -> the first
;; entry's +5, D = the entries after it, B = col; the loop's B and C on the
;; stack.  Every sprite is composited in the planes mp_p0, mp_p1, then they
;; are copied to the screen.
;; ====================================================================
mp_cell:
	push de
	call mp_tile
	pop de
	ld hl,(cc_start)
	dec hl				; HL -> +4
mp_cell_1:
	inc d
	ld a,d
	ld (cc_cnt),a
	push hl
	push bc
	IF MP_PIXEL = 0
	bit 0,b
	call nz,mp_tile_swap		; the cell's nibble: to the high one
	ENDIF
	exx
	push bc
	exx
	pop hl				; the tile
	ld de,mp_p0
	ld bc,8
	ldir				; P0 = the tile
	ld h,d
	ld l,e
	ld (hl),b
	inc de
	ld c,7
	ldir				; P1 = 0
	pop bc
	pop hl
mp_entry:				; HL -> an entry's +4, B = col
	push hl
	push bc
	push hl
	pop ix
	call mp_sprite
	pop bc
	pop hl
	ld a,(cc_cnt)
	dec a
	jr z,mp_show
	ld (cc_cnt),a
mp_scan:				; the next entry of the list that holds col
	inc hl
	inc hl
	ld a,(hl)
	inc hl
	ld h,(hl)
	ld l,a				; HL -> its +4
	ld a,b
	sub (hl)
	inc hl
	cp (hl)				; col - cmin below ncols?
	dec hl
	jr nc,mp_scan
	jr mp_entry

mp_show:
	ld iy,mp_p0
	ld b,8
mp_show_line:
	ld c,(iy+0)
	ld l,(iy+8)
	MP_OUT c, l, 0x0F, 0
	exx
	inc iy
	djnz mp_show_line
	exx
mp_done:				; (the alternate set is in)
	exx
	IFDEF JSP_MONO_SECOND_PEN
mp_done_exx:
	ENDIF
	pop bc				; the loop's B and C
	inc b				; next cell
	ld a,c
	or a
	jp nz,rd_spr_bits		; dirty cells left in this byte
	jp rd_byte_done

;; ---- mp_sprite: a sprite composited in the planes.  In: IX -> its entry's
;; +4, B = col ----
	public mp_sprite
mp_sprite:
	IF MP_PIXEL
	;; LOAD1: M = 0 in the byte columns of the footprint
	ld a,b
	add a,a
	sub (ix+7)			; j0 = B0 - c0, or 0xFF
	ld l,0xF0
	inc a
	jr z,mp_sprite_m		; it starts in byte column B0 + 1
	dec a
	ld l,0x0F
	cp (ix+8)
	jr z,mp_sprite_m		; it ends in byte column B0
	ld l,0
mp_sprite_m:
	ld a,l
	ld (mp_smc_m+1),a
	ENDIF
	call mp_cols
	IFDEF JSP_MONO_SECOND_PEN
	push hl
	push de
	ld a,c
	call mp_pens
	call mp_ops
	ld (mp_op0),hl
	ld (mp_op1),de
	pop de
	pop hl
	ld iy,mp_p0
	ld b,8
mp_sprite_line:
	bit 7,c
mp_smc_m:
	ld a,0				; patched (pixel cell): LOAD1's M
	call nz,mp_fetch
	ld (mp_smc_c+1),a
	call mp_fetch
	ld l,a
	push bc
mp_smc_c:
	ld c,0				; patched: M
	ld a,(iy+0)
	or l
mp_op0:	defb 0, 0			; patched: plane 0
	ld (iy+0),a
	ld a,(iy+8)
	or l
mp_op1:	defb 0, 0			; patched: plane 1
	ld (iy+8),a
	pop bc
	ELSE
	ld a,c
	rra
	ld a,MP_NOP
	jr c,mp_sprite_p0
	ld a,MP_XOR_L			; pen 2: not in P0
mp_sprite_p0:
	ld (mp_op0),a
	ld a,MP_NOP
	bit 1,c
	jr nz,mp_sprite_p1
	ld a,MP_XOR_L			; pen 1: not in P1
mp_sprite_p1:
	ld (mp_op1),a
	ld iy,mp_p0
	ld b,8
mp_sprite_line:
	bit 7,c
mp_smc_m:
	ld a,0				; patched (pixel cell): LOAD1's M
	call nz,mp_fetch
	ld l,a
	and (iy+0)
	ld (iy+0),a
	ld a,l
	and (iy+8)
	ld (iy+8),a
	call mp_fetch
	ld l,a
	or (iy+0)
mp_op0:	nop				; patched: XOR L, NOP
	ld (iy+0),a
	ld a,l
	or (iy+8)
mp_op1:	nop				; patched: XOR L, NOP
	ld (iy+8),a
	ENDIF
	inc iy
	djnz mp_sprite_line
	ret

;; A = R of the next bytes.  C: mp_cols's flags
mp_fetch:
	bit 6,c
	jr z,mp_fetch_nr
	bit 5,c
	jr nz,mp_fetch_ro
	MP_FETCH 1, 0, 0
	inc ix
	ret
mp_fetch_ro:
	MP_FETCH 1, 1, 0
	jr mp_fetch_odd
mp_fetch_nr:
	bit 5,c
	jr nz,mp_fetch_no
	MP_FETCH 0, 0, 0
	ret
mp_fetch_no:
	MP_FETCH 0, 1, 0
mp_fetch_odd:
	inc ix
	NIB_SWAP
	ret

;; ---- mp_tile: BC' = the tile of the cell, HL' = its screen line 0, DE' =
;; the step to its next line.  In: B = col.  Uses A, DE, HL ----
mp_tile:
	ld hl,(rd_row_cell)
	ld e,b
	ld d,0
	add hl,de			; HL = cell
	push hl
	add hl,hl
	ld de,_jsp_btt
	add hl,de
	ld e,(hl)
	inc hl
	ld d,(hl)			; DE = the tile
	pop hl
	IF MP_PIXEL
	add hl,hl			; cell << 1 = row * 80 + B0
	ENDIF
	ld a,h
	or JSP_CPC_SCREEN_BASE / 256
	ld h,a
	push hl
	push de
	exx
	pop bc
	pop hl
	ld de,0x0800 - MP_PIXEL
	exx
	ret

	IF MP_PIXEL = 0
;; ---- mp_tile_swap: BC' = a copy (mp_p0) of the tile, its nibbles
;; exchanged.  Uses A ----
mp_tile_swap:
	exx
	push hl
	push de
	ld hl,mp_p0
	ld e,8
mp_swap_line:
	ld a,(bc)
	inc bc
	NIB_SWAP
	ld (hl),a
	inc hl
	dec e
	jr nz,mp_swap_line
	ld bc,mp_p0
	pop de
	pop hl
	exx
	ret
	ENDIF

;; ---- mp_cols: the source columns of the cell: DE = this, IX = left, H =
;; rotation page, C = kind, bit 5: odd.  In: IX -> the entry's +4, B = col.
;; Uses A, B, L ----
mp_cols:
	ld c,(ix+4)
	IF MP_PIXEL
	ld a,(ix+7)
	srl a				; c0 >> 1
	jr nc,mp_cols_even
	set 5,c
mp_cols_even:
	neg
	add a,b				; A = p = col - ( c0 >> 1 )
	ELSE
	ld a,b
	sub (ix+0)
	add a,(ix+7)			; j
	srl a				; A = p = j >> 1
	jr nc,mp_cols_even
	set 5,c				; (the flags stay)
mp_cols_even:
	ENDIF
	ld l,(ix+5)
	ld h,(ix+6)			; HL = rowgraph
	jr z,mp_cols_0
	ld e,(ix+10)
	ld d,(ix+11)			; DE = rowstride
	ld b,(ix+8)
	inc b
	srl b				; cols = ( w + 1 ) >> 1
	cp b
	push af				; Z: p == cols, this = the dummy column
	jr mp_cols_next
mp_cols_mul:
	add hl,de
mp_cols_next:
	dec a
	jr nz,mp_cols_mul		; HL = left = rowgraph + ( p - 1 ) * rowstride
	pop af
	push hl
	add hl,de			; HL = this
	call z,mp_dummy			; (ADD HL and CALL keep Z)
	jr mp_cols_end
mp_cols_0:
	push hl
	call mp_dummy			; left = the dummy column
	ex (sp),hl			; HL = this = rowgraph
mp_cols_end:
	ex de,hl			; DE = this
	ld h,(ix+9)			; H = rotation page
	pop ix				; IX = left
	ret

;; HL = the dummy column of the type (C bit 7: MASK2)
mp_dummy:
	ld hl,mono_dummy_m2
	bit 7,c
	ret nz
	ld hl,mono_dummy_l1
	ret

	section bss_compiler
mp_p0:	ds 8				; the planes of a cell under several sprites
mp_p1:	ds 8				; (byte cell: mp_p0, a tile's copy too)
