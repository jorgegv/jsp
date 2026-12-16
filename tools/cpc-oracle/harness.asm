;; Differential-oracle harness for the CPC library (tools/cpc-oracle/diff.py).
;;
;; The CPC counterpart of the ZX oracle's harness: the lib/cpc assembly of one
;; configuration is linked at 0x1200 with this file, and z88dk-ticks runs ONE
;; library call from a 64K memory image that cpco.py builds.  This file gives:
;;   - the entry points (entry_*), which set SP, IX and AF' to known values,
;;     every other register (A, F, BC, DE, HL unless it is an argument, IY,
;;     BC', DE', HL') to the scenario's random values at reg_*, make the call
;;     with the arguments found at arg_*, and save IX, SP and AF' at the end
;;     (end_*) before stopping at entry_halt; with arg_ei != 0 a deferred
;;     operation runs with the interrupts on, as entry_redraw_ei does
;;   - stand-ins for what C provides in the real library: the variables and
;;     tables sized by the registry (each across a page boundary, at an address
;;     set by the build: -DREG_ADDR, -DFS_ADDR, -DCRA_ADDR, the oracle's layouts;
;;     no code may assume a C array is page-aligned), the sprite types and
;;     jsp_register_sprite (C semantics, preserves IX)
;;   - -DCODE_PAD=n bytes after the harness code, which move the library's code
;;     and data by n bytes
;;   - the JSP table addresses of lib/jsp_data.c (CPC layout)
;;   - a legal user interrupt routine (entry_redraw_ei, diff.py --ints) that
;;     takes AF with EX AF,AF' and scribbles below the interrupted SP
;; -DREGSIZE=n is JSP_SPRITE_REGISTRY_SIZE (default 16).  -DROTTBL_PHASES=n is
;; JSP_SHIFT_PHASES of the mode (for the _IMASK LUT address).
;; New work tables of an optimized library: give them a fixed address here
;; (off a page boundary on purpose) and their size to cpco.py (WORK_TABLES).

	section code_compiler
	section smc_user
	section data_compiler
	section bss_compiler

	section code_compiler

	public _jsp_register_sprite
	public _jsp_dtt
	public _jsp_ftt
	public _jsp_btt
	public _jsp_rottbl
	public _jsp_imask_tbl
	public _jsp_frame_sprites
	public _jsp_frame_count
	public _jsp_cc_row_active		; OLD library (467b30b) only
	public _jsp_sprite_registry
	public _jsp_sprite_registry_count
	public _JSP_TYPE_MASK2
	public _JSP_TYPE_LOAD1
	public _JSP_TYPE_IMASK
	public _jsp_current_rottbl_msb		; OLD library (467b30b) only
	public entry_redraw
	public entry_redraw_ei
	public isr
	public isr_count
	public entry_move
	public entry_draw
	public entry_park
	public entry_markrect
	public entry_end
	public entry_halt
	public arg_sp
	public arg_x
	public arg_y
	public arg_r0
	public arg_c0
	public arg_r1
	public arg_c1
	public arg_ei
	public reg_af
	public reg_bc
	public reg_de
	public reg_hl
	public reg_iy
	public reg_bc2
	public reg_de2
	public reg_hl2
	public ret_l
	public end_ix
	public end_sp
	public end_af2
	public REGSIZE

	extern _jsp_redraw
	extern _jsp_move_sprite
	extern _jsp_draw_sprite
	extern _jsp_sprite_park
	extern _jsp_dtt_mark_rect

IFNDEF REGSIZE
	defc REGSIZE = 16
ENDIF
IFNDEF ROTTBL_PHASES
	defc ROTTBL_PHASES = 7
ENDIF
IFNDEF REG_ADDR
	defc REG_ADDR = 0x30F1		; REGSIZE*2 bytes, crosses 0x3100
ENDIF
IFNDEF FS_ADDR
	defc FS_ADDR = 0x31F3		; REGSIZE*16 bytes, crosses 0x3200 inside an entry
ENDIF
IFNDEF CRA_ADDR
	defc CRA_ADDR = 0x42F5		; REGSIZE*2 bytes, crosses 0x4300
ENDIF
IFNDEF CODE_PAD
	defc CODE_PAD = 0
ENDIF

;; lib/jsp_data.c, CPC layout of the configuration: build.sh passes the
;; JSP_CPC_*_ADDR of include/jsp_config.h (the block packed per mode and
;; cell model; cpco.Config computes the same and checks it against the map)
	defc _jsp_rottbl = HARNESS_ROTTBL
	defc _jsp_btt    = HARNESS_BTT
	defc _jsp_dtt    = HARNESS_DTT
	defc _jsp_ftt    = HARNESS_FTT
	defc _jsp_imask_tbl = HARNESS_ROTTBL + ROTTBL_PHASES * 512

;; C-owned variables at fixed addresses (cpco.py reads them from the map)
	defc _jsp_sprite_registry       = REG_ADDR	; 0x3100 - 15 .. 0x3100 - 1
	defc _jsp_sprite_registry_count = 0x3140
	defc _JSP_TYPE_MASK2            = 0x3141
	defc _JSP_TYPE_LOAD1            = 0x3142
	defc _JSP_TYPE_IMASK            = 0x3143
	defc _jsp_frame_count           = 0x3144
	defc _jsp_current_rottbl_msb    = 0x3145
	defc _jsp_frame_sprites         = FS_ADDR	; 0x3200 - 15 .. 0x3200 - 1
	defc _jsp_cc_row_active         = CRA_ADDR	; 0x4300 - 15 .. 0x4300 - 1
	defc arg_sp    = 0x4500
	defc arg_x     = 0x4502			; 16-bit
	defc arg_y     = 0x4504
	defc arg_r0    = 0x4505
	defc arg_c0    = 0x4506
	defc arg_r1    = 0x4507
	defc arg_c1    = 0x4508
	defc ret_l     = 0x4509
	defc end_ix    = 0x450A
	defc end_sp    = 0x450C
	defc end_af2   = 0x450E
	defc isr_count = 0x4510
	defc arg_ei    = 0x4512			; != 0: a deferred operation with the interrupts on
	defc reg_af    = 0x4520			; the scenario's random entry registers
	defc reg_bc    = 0x4522
	defc reg_de    = 0x4524
	defc reg_hl    = 0x4526
	defc reg_iy    = 0x4528
	defc reg_bc2   = 0x452A
	defc reg_de2   = 0x452C
	defc reg_hl2   = 0x452E

	defc STACK_TOP = 0x5000

;; AF = (reg_af), HL kept
LOAD_AF	MACRO
	push hl
	ld hl,(reg_af)
	ex (sp),hl
	pop af
	ENDM

entry_redraw:
	ld sp,STACK_TOP
redraw_go:
	call set_af2		; AF' = 0x5AA5: the library must not touch it
	ld ix,0x1234
	call load_regs
	ld hl,(reg_hl)
	LOAD_AF
	call _jsp_redraw
	di
	jp entry_end

;; jsp_redraw with interrupts enabled: IM 1, JP isr at 0x0038, z88dk-ticks -int
entry_redraw_ei:
	ld sp,STACK_TOP
	call ints_on
	jr redraw_go

;; A legal user interrupt routine: EX AF,AF' quick save (whatever the library
;; kept in AF' is lost), the other registers it uses saved on the stack, 12 more
;; bytes scribbled below the interrupted SP; BC'/DE'/HL', IX and IY untouched.
isr:
	ex af,af'
	push hl
	push de
	push bc
	ld hl,(isr_count)
	inc hl
	ld (isr_count),hl
	ld a,l
	xor 0x5A
	add a,h
	ld bc,0xDEAD
	ld de,0xBEEF
	push bc
	push de
	push bc
	pop hl
	pop hl
	pop hl
	pop bc
	pop de
	pop hl
	ex af,af'
	ei
	ret

;; IM 1 with the JP to isr at 0x0038, interrupts on
ints_on:
	ld a,0xC3
	ld (0x0038),a
	ld hl,isr
	ld (0x0039),hl
	im 1
	ei
	ret

;; deferred operations: interrupts on if arg_ei != 0, AF' = 0x5AA5, IX = 0x1234
defer_setup:
	ld a,(arg_ei)
	or a
	call nz,ints_on
	call set_af2
	ld ix,0x1234
	ret

;; BC', DE', HL', IY, BC, DE = the scenario's random values (HL and AF: the caller)
load_regs:
	exx
	ld bc,(reg_bc2)
	ld de,(reg_de2)
	ld hl,(reg_hl2)
	exx
	ld iy,(reg_iy)
	ld bc,(reg_bc)
	ld de,(reg_de)
	ret

;; uint8_t jsp_move_sprite( sp, uint16_t xpos, uint8_t ypos ) __smallc __z88dk_callee
entry_move:
	ld sp,STACK_TOP
	call defer_setup
	ld hl,(arg_sp)
	push hl
	ld hl,(arg_x)
	push hl
	ld a,(arg_y)
	ld l,a
	ld h,0x55		; garbage high byte, as SDCC leaves
	push hl
	call load_regs
	ld hl,(reg_hl)
	LOAD_AF
	call _jsp_move_sprite
	di
	ld a,l
	ld (ret_l),a
	jp entry_end

entry_draw:
	ld sp,STACK_TOP
	call defer_setup
	ld hl,(arg_sp)
	push hl
	ld hl,(arg_x)
	push hl
	ld a,(arg_y)
	ld l,a
	ld h,0x55
	push hl
	call load_regs
	ld hl,(reg_hl)
	LOAD_AF
	call _jsp_draw_sprite
	di
	ld a,l
	ld (ret_l),a
	jp entry_end

;; void jsp_sprite_park( sp ) __z88dk_fastcall
entry_park:
	ld sp,STACK_TOP
	call defer_setup
	call load_regs
	ld hl,(arg_sp)
	LOAD_AF
	call _jsp_sprite_park
	di
	jp entry_end

;; void jsp_dtt_mark_rect( r0, c0, r1, c1 ) __smallc __z88dk_callee
entry_markrect:
	ld sp,STACK_TOP
	call defer_setup
	ld a,(arg_r0)
	ld l,a
	ld h,0x11
	push hl
	ld a,(arg_c0)
	ld l,a
	push hl
	ld a,(arg_r1)
	ld l,a
	push hl
	ld a,(arg_c1)
	ld l,a
	push hl
	call load_regs
	ld hl,(reg_hl)
	LOAD_AF
	call _jsp_dtt_mark_rect
	di
	jp entry_end

;; AF' = 0x5AA5: the library must not touch it
set_af2:
	ld hl,0x5AA5
	push hl
	pop af
	ex af,af'
	ret

entry_end:
	ld (end_ix),ix
	ld (end_sp),sp
	ex af,af'
	push af
	pop hl
	ld (end_af2),hl
entry_halt:
	jr entry_halt

;; void jsp_register_sprite( struct jsp_sprite_s *sp ) __z88dk_fastcall
;; (C semantics of lib/jsp_sprite_c.c; CPC flags at +5; preserves IX)
_jsp_register_sprite:
	ex de,hl		; DE = sp
	ld hl,5
	add hl,de		; HL -> flags
	bit 2,(hl)
	ret nz
	ld a,(_jsp_sprite_registry_count)
	cp REGSIZE
	ret nc
	set 2,(hl)
	ld l,a
	ld h,0
	add hl,hl
	ld bc,_jsp_sprite_registry
	add hl,bc
	ld (hl),e
	inc hl
	ld (hl),d
	inc a
	ld (_jsp_sprite_registry_count),a
	ret

;; the library starts CODE_PAD bytes further on
	defs CODE_PAD
